// cmd_delete.S (arm64): `br delete` (SPEC.md S29.11, S29.12, DISC-052; Deleting.antt; fta-fyk.5.5).
// Uses write_run (write.S), change_issue (tables.S), link_kind (cmd_ready.S), id_resolve / id_emit_error / id_is_external (ids.S),
// errors.S, line.S, setup.S, store.S, rt.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "panel.h"

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0       // SET *
#define WC_CHANGE       8       // CHANGE (64 bytes)
#define WC_CH_PAGER     8
#define WC_CH_DB        16
#define WC_CH_SETUP     24
#define WC_CH_ACTOR     32      // STR
#define WC_CH_NOW       48      // DATE
#define WC_CH_WISH      64      // WISH *
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88      // const ISSUE **
#define WC_NCHANGED     96
#define WC_TOUCHED      104     // STR
#define WC_NO_FLUSH     120

// ID_RES offsets (matching ids.S)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48

// Output modes in DL_MODE
#define DL_MODE_PREVIEW     1
#define DL_MODE_DRY         2
#define DL_MODE_PURGE_DRY   3
#define DL_MODE_PURGE_EMPTY 4
#define DL_MODE_SOFT        5
#define DL_MODE_HARD        6
#define DL_MODE_PURGE       7

#define DL_MAX_FROM_FILE    (16 * 1024 * 1024)

// DL_CTX: context for `delete` (all fields < 504 bytes)
#define DL_IS_JSON      0       // u64
#define DL_IS_QUIET     8       // u64
#define DL_FORCE        16      // u64
#define DL_CASCADE      24      // u64
#define DL_HARD         32      // u64
#define DL_DRY          40      // u64
#define DL_REASON       48      // STR
#define DL_FROM_FILE    64      // const char * (0 if absent)
#define DL_MODE         72      // u64 (DL_MODE_*)
#define DL_CLEAR_LT     80      // u64 (1 if clear_last_touched should run after write_run)
#define DL_IDS          88      // STR * (sorted resolved input IDs)
#define DL_NIDS         96      // u64
#define DL_DRY_TITLES   104     // STR * (unescaped titles parallel to DL_IDS, for dry-run text)
#define DL_BLOCKED      112     // STR * (direct dependents)
#define DL_NBLOCKED     120     // u64
#define DL_CASC         128     // STR * (cascade dependents)
#define DL_NCASC        136     // u64
#define DL_ORPHANS      144     // STR *
#define DL_NORPHANS     152     // u64
#define DL_FINAL        160     // STR * (final deleted IDs / dry-purge tombs)
#define DL_NFINAL       168     // u64
#define DL_DEPS_REM     176     // u64
#define DL_LINE         184     // LINE (32 bytes)
#define DL_SETUP        216     // SETUP (128 bytes)
#define DL_PRECHECK     344     // u64 (1 during pre-lock read-only capability check)
#define DL_LABELS_REM   352     // u64
#define DL_EVENTS_REM   360     // u64
#define DL_IS_RICH      368     // u64 (0 plain, 1 rich TTY)
#define DL_SET          376     // SET * (arena copy of WC_SET for rich titles)
#define DL_SIZE         384

RODATA
dl_env_rust_log:    .asciz "RUST_LOG="
dl_env_no_color:    .asciz "NO_COLOR="
dl_env_term:        .asciz "TERM="
dl_env_agent:       .asciz "BR_AGENT_NAME="
dl_env_harness:     .asciz "BR_HARNESS="
dl_env_model:       .asciz "BR_MODEL="
dl_env_session:     .asciz "BR_SESSION="
dl_lit_dumb:        .asciz "dumb"
dl_lit_default_rsn: .ascii "delete"
dl_lit_tombstone:   .ascii "tombstone"
dl_lit_closed:      .ascii "closed"

// Error fields & messages
dl_f_ids:           .asciz "ids"
TEXT_LIT dl_e_no_ids,   "no issue IDs provided"
TEXT_LIT dl_e_bad_utf8, "stream did not contain valid UTF-8"

// JSON literals
TEXT_LIT dl_j_prev_open,    "{\"preview\":true,\"would_delete\":["
TEXT_LIT dl_j_casc,         "],\"cascade_delete\":["
TEXT_LIT dl_j_blocked,      "],\"blocked_dependents\":["
TEXT_LIT dl_j_orphans,      "],\"orphaned_issues\":["
TEXT_LIT dl_j_arr_end,      "]}\n"
TEXT_LIT dl_j_res_open,     "{\"deleted\":["
TEXT_LIT dl_j_del_cnt,      "],\"deleted_count\":"
TEXT_LIT dl_j_deps_rem,     ",\"dependencies_removed\":"
TEXT_LIT dl_j_lbl_rem,      ",\"labels_removed\":"
TEXT_LIT dl_j_ev_rem,       ",\"events_removed\":"
TEXT_LIT dl_j_ref_orph,     ",\"references_updated\":0,\"orphaned_issues\":["
TEXT_LIT dl_j_comma,        ","

// Plain text literals
TEXT_LIT dl_t_bullet,       "  - "
TEXT_LIT dl_t_colsp,        ": "
TEXT_LIT dl_t_nl,           "\n"
TEXT_LIT dl_t_prev_hdr,     "The following issues depend on issues being deleted:\n"
TEXT_LIT dl_t_prev_ext,     " additional issue(s) would be transitively affected by --cascade:\n"
TEXT_LIT dl_t_prev_foot1,   "\nUse --force to orphan these dependents, or --cascade to delete them recursively.\n--cascade would delete "
TEXT_LIT dl_t_prev_foot2,   " total dependent(s).\nNo changes made (preview mode).\n"
TEXT_LIT dl_t_dry_hdr1,     "Dry-run: Would delete "
TEXT_LIT dl_t_dry_hdr2,     " issue(s):\n"
TEXT_LIT dl_t_dry_casc1,    "Would also cascade delete "
TEXT_LIT dl_t_dry_casc2,    " dependent(s):\n"
TEXT_LIT dl_t_dry_orph1,    "Would orphan "
TEXT_LIT dl_t_dry_orph2,    " dependent(s):\n"
TEXT_LIT dl_t_res_hdr1,     "Deleted "
TEXT_LIT dl_t_res_hdr2,     " issue(s):\n"
TEXT_LIT dl_t_res_deps1,    "Removed "
TEXT_LIT dl_t_res_deps2,    " dependency link(s)\n"
TEXT_LIT dl_t_res_orph1,    "Orphaned "
TEXT_LIT dl_t_res_orph2,    " issue(s):\n"
TEXT_LIT dl_t_pdry_none,    "Dry-run: no tombstones to purge.\n"
TEXT_LIT dl_t_pdry_hdr1,    "Dry-run: Would purge "
TEXT_LIT dl_t_pdry_hdr2,    " tombstone(s):\n"
TEXT_LIT dl_t_p_none,       "\xe2\x9c\x93 No tombstones to purge.\n"
TEXT_LIT dl_t_p_hdr1,       "\xe2\x9c\x93 Purged "
TEXT_LIT dl_t_p_hdr2,       " tombstone(s)\n"
TEXT_LIT dl_t_p_none_body,  "No tombstones to purge.\n"
TEXT_LIT dl_t_p_hdr1_body,  "Purged "
// Rich panel literals
TEXT_LIT dl_r_nl2,          "\n\n"
TEXT_LIT dl_r_prev_hdr,     "The following issues depend on issues being deleted:\n\n"
TEXT_LIT dl_r_prev_bul,     "  \xe2\x80\xa2 "
TEXT_LIT dl_r_prev_ext,     " additional issue(s) transitively affected by --cascade:\n\n"
TEXT_LIT dl_r_arrow,        "  \xe2\x86\xb3 "
TEXT_LIT dl_r_prev_hint,    "Use --force to orphan these dependents, or --cascade to delete them recursively.\n"
TEXT_LIT dl_r_prev_c1,      "--cascade would delete "
TEXT_LIT dl_r_prev_c2,      " total dependent(s).\n"
TEXT_LIT dl_r_prev_no,      "No changes made (preview mode)."
TEXT_LIT dl_r_prev_title,   "\xe2\x9a\xa0 Blocked by Dependents"
TEXT_LIT dl_r_dry_hdr1,     "Would delete "
TEXT_LIT dl_r_dry_hdr2,     " issue(s):\n\n"
TEXT_LIT dl_r_dry_x,        "  \xe2\x9c\x97 "
TEXT_LIT dl_r_dry_c1,       "Would cascade delete "
TEXT_LIT dl_r_dry_c2,       " dependent(s):\n\n"
TEXT_LIT dl_r_dry_o1,       "Would orphan "
TEXT_LIT dl_r_warn_bul,     "  \xe2\x9a\xa0 "
TEXT_LIT dl_r_dry_title,    "\xf0\x9f\x93\x8b Dry Run Preview"
TEXT_LIT dl_r_res_hdr1,     "Deleted "
TEXT_LIT dl_r_res_chk,      "  \xe2\x9c\x93 "
TEXT_LIT dl_r_res_d1,       "Removed "
TEXT_LIT dl_r_res_d2,       " dependency link(s)"
TEXT_LIT dl_r_res_o1,       "Orphaned "
TEXT_LIT dl_r_res_title,    "\xf0\x9f\x97\x91 Delete Complete"
dl_lit_routes_suf:          .ascii SEP_S "routes.jsonl"
// Where the issues are another tracker's, br says it in other words
TEXT_LIT dl_e_prev_hdr,     "The following issues depend on issues being deleted:"
TEXT_LIT dl_e_use,          "Use --force to orphan these dependents, or --cascade to delete them recursively.\n"
TEXT_LIT dl_e_would,        "--cascade would delete "
TEXT_LIT dl_e_total,        " total dependent(s).\n"
TEXT_LIT dl_e_none,         "No changes made (preview mode).\n"
TEXT_LIT dl_e_dependents,   " dependent(s):"
TEXT_LIT dl_e_issues,       " issue(s):"
TEXT_LIT dl_e_issues_nl,    " issue(s)\n"
TEXT_LIT dl_e_warning,      "Warning: "
#define DL_LINES_FIT 82     // columns that the longest of these lines needs on a terminal

.macro LPUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

TEXT

// ============================================================================
// SECTION 1: String, sort, issue, and file helpers
// ============================================================================

// dl_c_len(x0 = const char *s) -> x0 = length. Leaf.
.p2align 2
dl_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// dl_str_eq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> x0 = 1 if equal, else 0.
.p2align 2
dl_str_eq:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
    mov x3, x1
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dl_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading and trailing Unicode White_Space.
.p2align 2
dl_trim_utf8:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    cbz x1, 5f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  cmp x19, x20
    b.hs 5f
    sub x9, x20, x19
    cmp x9, #3
    b.lo 2f
    sub x0, x20, #3
    mov x1, x20
    bl SYM(white)
    cmp x0, #3
    b.ne 2f
    sub x20, x20, #3
    b 1b
2:  sub x9, x20, x19
    cmp x9, #2
    b.lo 3f
    sub x0, x20, #2
    mov x1, x20
    bl SYM(white)
    cmp x0, #2
    b.ne 3f
    sub x20, x20, #2
    b 1b
3:  sub x0, x20, #1
    mov x1, x20
    bl SYM(white)
    cmp x0, #1
    b.ne 5f
    sub x20, x20, #1
    b 1b
5:  sub x9, x20, x19
    stp x19, x9, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dl_sort_strs(x0 = STR *arr, x1 = count): bottom-up mergesort using k_compare (byte lexicographic order).
.p2align 2
dl_sort_strs:
    cmp x1, #2
    b.lo .Lss_done
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = orig_arr
    // [sp, #104] = width
    mov x19, x0                     // src
    mov x20, x1                     // n
    str x0, [sp, #96]
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // dst
    mov x9, #1
    str x9, [sp, #104]              // width = 1

1:  ldr x22, [sp, #104]             // width
    cmp x22, x20
    b.hs 9f
    mov x23, #0                     // left = 0
2:  cmp x23, x20
    b.hs 8f
    add x24, x23, x22               // mid = min(left + width, n)
    cmp x24, x20
    csel x24, x20, x24, hi
    add x25, x24, x22               // right = min(mid + width, n)
    cmp x25, x20
    csel x25, x20, x25, hi
    mov x26, x23                    // i = left
    mov x27, x24                    // j = mid
    mov x28, x23                    // k = left
3:  cmp x26, x24
    b.hs 5f
    cmp x27, x25
    b.hs 4f
    add x0, x19, x26, lsl #4
    add x1, x19, x27, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.gt 35f
    add x9, x19, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x21, x28, lsl #4
    stp x10, x11, [x12]
    add x26, x26, #1
    add x28, x28, #1
    b 3b
35: add x9, x19, x27, lsl #4
    ldp x10, x11, [x9]
    add x12, x21, x28, lsl #4
    stp x10, x11, [x12]
    add x27, x27, #1
    add x28, x28, #1
    b 3b
4:  cmp x26, x24
    b.hs 6f
    add x9, x19, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x21, x28, lsl #4
    stp x10, x11, [x12]
    add x26, x26, #1
    add x28, x28, #1
    b 4b
5:  cmp x27, x25
    b.hs 6f
    add x9, x19, x27, lsl #4
    ldp x10, x11, [x9]
    add x12, x21, x28, lsl #4
    stp x10, x11, [x12]
    add x27, x27, #1
    add x28, x28, #1
    b 5b
6:  mov x23, x25
    b 2b
8:  // Swap src and dst, double width
    mov x9, x19
    mov x19, x21
    mov x21, x9
    lsl x22, x22, #1
    str x22, [sp, #104]
    b 1b

9:  // If final data is in scratch (x19 != orig_arr), copy back
    ldr x9, [sp, #96]
    cmp x19, x9
    b.eq 10f
    mov x10, #0
95: cmp x10, x20
    b.hs 10f
    add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    add x14, x9, x10, lsl #4
    stp x12, x13, [x14]
    add x10, x10, #1
    b 95b
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
.Lss_done:
    ret

// dl_dedup_strs(x0 = STR *sorted_arr, x1 = count) -> x0 = new_count (in-place deduplication).
.p2align 2
dl_dedup_strs:
    cmp x1, #2
    b.lo .Lds_ret_n
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, #1                     // out_n
    mov x22, #1                     // i
1:  cmp x22, x20
    b.hs 5f
    sub x9, x21, #1
    add x0, x19, x9, lsl #4
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cbz x0, 2f
    add x9, x19, x22, lsl #4
    ldp x10, x11, [x9]
    add x12, x19, x21, lsl #4
    stp x10, x11, [x12]
    add x21, x21, #1
2:  add x22, x22, #1
    b 1b
5:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
.Lds_ret_n:
    mov x0, x1
    ret

// dl_strs_has(x0 = const STR *arr, x1 = count, x2 = p, x3 = n) -> x0 = 1 if present, else 0.
.p2align 2
dl_strs_has:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x9, x19, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, x21
    mov x3, x22
    bl dl_str_eq
    cbnz x0, 9f
    add x23, x23, #1
    b 1b
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dl_copy_issue(x0 = const ISSUE *src, x1 = ISSUE *dst). Leaf.
.p2align 2
dl_copy_issue:
    mov x2, #0
1:  add x3, x0, x2
    ldp q0, q1, [x3]
    add x4, x1, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// dl_load_full_issue(x0 = WRITE_CTX *wc, x1 = u64 set_idx, x2 = ISSUE *out) -> 0 or NOT_MINE.
.p2align 2
dl_load_full_issue:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x20, x10, x9
    ldr x10, [x19, #WC_IS_NO_DB]
    cbz x10, 1f
    mov x0, x9
    mov x1, x21
    bl dl_copy_issue
    mov x0, #0
    b 9f
1:  ldr x0, [x19, #WC_CH_SETUP]
    ldp x1, x2, [x9, #I_ID]
    mov x3, x21
    bl SYM(issue_one)
    cbz x0, 9f
    mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dl_set_updated_now(x0 = ISSUE *iss, x1 = const DATE *now).
.p2align 2
dl_set_updated_now:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    add x1, x19, #I_UPDATED_AT
    bl SYM(write_date_str)
    ldr x9, [x19, #I_RAW]
    mov x10, #(1 << 13)
    bic x9, x9, x10
    str x9, [x19, #I_RAW]
    ldr x9, [x20]
    ldr w10, [x20, #8]
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dl_is_rich_tty(void) -> x0 = 1 if rich TTY panel would be printed, else 0.
.p2align 2
dl_is_rich_tty:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, 8f                 // F_NO_COLOR
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 8f
    ADDR x0, dl_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ADDR x0, dl_env_term
    bl SYM(env_find)
    cbz x0, 2f
    ADDR x1, dl_lit_dumb
    bl SYM(c_equal)
    cbnz x0, 8f
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// dl_read_file_text(x0 = const char *path, x1 = STR *out) -> 0 ok, NOT_MINE, or emitted IO_ERROR status (8).
.p2align 2
dl_read_file_text:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR err_msg
    mov x19, x1                     // out

    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lrft_errno
    mov x20, x0                     // fd

    mov x21, #4096                  // cap
    mov x0, x21
    bl SYM(arena_alloc)
    mov x22, x0                     // buf
    mov x23, #0                     // len

1:  cmp x23, x21
    b.lo 2f
    lsl x24, x21, #1                // new_cap
    mov x9, #DL_MAX_FROM_FILE
    cmp x24, x9
    b.hi .Lrft_too_big
    mov x0, x24
    bl SYM(arena_alloc)
    mov x9, #0
15: cmp x9, x23
    b.hs 16f
    ldrb w10, [x22, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 15b
16: mov x22, x0
    mov x21, x24

2:  mov x0, x20
    add x1, x22, x23
    sub x2, x21, x23
    bl SYM(sys_read)
    cbz x0, 5f                      // EOF
    tbnz x0, #63, 3f
    add x23, x23, x0
    b 1b
3:  cmn x0, #E_INTR
    b.eq 2b
    mov x24, x0                     // save -errno
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x24
    b .Lrft_errno

5:  mov x0, x20
    bl SYM(sys_close)
    // Validate UTF-8 (matching fs::read_to_string)
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbnz x0, 6f
    ADDR x0, dl_e_bad_utf8
    mov x1, #dl_e_bad_utf8_len
    bl SYM(error_io)
    b .Lrft_ret

6:  stp x22, x23, [x19]
    mov x0, #0
    b .Lrft_ret

.Lrft_too_big:
    mov x0, x20
    bl SYM(sys_close)
    mov x0, #NOT_MINE
    b .Lrft_ret

.Lrft_errno:
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, .Lrft_nm
    ldp x0, x1, [sp, #64]
    bl SYM(error_io)
    b .Lrft_ret
.Lrft_nm:
    mov x0, #NOT_MINE
.Lrft_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dl_clear_last_touched(x0 = const SETUP *setup, x1 = const STR *deleted, x2 = ndeleted):
// Removes last-touched if its first line is in deleted[] (errors ignored).
.p2align 2
dl_clear_last_touched:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR id, then the path. [sp, #64]: STR actor
    cbz x2, 9f
    mov x19, x1                     // deleted
    mov x20, x2                     // ndeleted
    mov x21, x0
    add x1, sp, #48
    add x2, sp, #64
    bl SYM(touched_read_there)
    ldp x2, x3, [sp, #48]
    cbz x3, 1f
    mov x0, x19
    mov x1, x20
    bl dl_strs_has
    cbz x0, 1f
    mov x0, x21
    add x1, sp, #48
    bl SYM(touched_path)
    ldr x0, [sp, #48]
    bl SYM(sys_unlink)
1:  add x0, sp, #48                 // and the line's own, if that is another tracker
    add x1, sp, #64
    bl SYM(elsewhere_touched)
    cbz x0, 9f
    ldp x2, x3, [sp, #48]
    cbz x3, 9f
    mov x0, x19
    mov x1, x20
    bl dl_strs_has
    cbz x0, 9f
    add x0, sp, #48
    add x1, sp, #64
    bl SYM(elsewhere_place)
    ldr x0, [sp, #48]
    bl SYM(sys_unlink)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 2: Graph helpers (direct_deps, full_cascade, valid bond checks)
// ============================================================================

// dl_is_valid_target(x0 = const SET *set, x1 = p, x2 = n) -> x0 = 1 if in set or external: (in a database, any), else 0.
.p2align 2
dl_is_valid_target:
    ldr x9, [x0, #S_FROM_DB]
    cbz x9, 1f
    mov x0, #1
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    bl SYM(set_find)
    tbz x0, #63, 8f                 // >= 0 -> in set
    mov x0, x19
    mov x1, x20
    bl SYM(id_is_external)
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dl_direct_deps_mark(x0 = const SET *set, x1 = const uint8_t *in_targets, x2 = uint8_t *mark_out):
// Sets mark_out[i] = 1 for every non-target issue i that directly depends on in_targets
// (blocking edge i -> target, OR parent-child edge target -> i; S29.11 / Deleting.antt). 0, or NOT_MINE: also where a link to a target has
// lost its own issue. `br` names that one, too, and a mark has no place for it.
.p2align 2
dl_direct_deps_mark:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // set
    mov x20, x1                     // in_targets
    mov x21, x2                     // mark_out
    ldp x22, x23, [x19, #S_ISSUES]  // issues, count

    // Zero mark_out[0..count-1]
    mov x9, #0
1:  cmp x9, x23
    b.hs 2f
    strb wzr, [x21, x9]
    add x9, x9, #1
    b 1b

2:  ldr x9, [x19, #S_LOST]
    cbz x9, 29f
    ldp x27, x28, [x9, #LO_DEPS]
21: cbz x28, 29f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1
    b.ne 22f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 22f
    ldrb w9, [x20, x0]
    cbnz w9, 66f
22: add x27, x27, #DEP_SIZE
    sub x28, x28, #1
    b 21b
29: mov x24, #0                     // u = 0..count-1
3:  cmp x24, x23
    b.hs 9f
    mov x9, #ISSUE_SIZE
    madd x25, x24, x9, x22          // const ISSUE *u_iss
    ldrb w26, [x20, x24]            // u_in_targets
    ldr x27, [x25, #I_DEPS]
    ldr w28, [x25, #I_NDEPS]
    mov x9, #0
4:  cbz w28, 8f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1
    b.eq 5f
    cmp x0, #2
    b.eq 6f
    b 7f
5:  // Blocking edge u -> v: if !u_in_targets && v in_targets -> mark_out[u] = 1
    cbnz w26, 7f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 7f
    ldrb w9, [x20, x0]
    cbz w9, 7f
    mov w9, #1
    strb w9, [x21, x24]
    b 7f
6:  // parent-child edge u -> p: if u_in_targets && !p_in_targets -> mark_out[p] = 1
    cbz w26, 7f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 65f
    ldrb w9, [x20, x0]
    cbnz w9, 7f
    mov w9, #1
    strb w9, [x21, x0]
    b 7f
65: ldr x9, [x19, #S_FROM_DB]       // a parent outside, or one that isn't there: `br` counts it, too, and a mark has no place for it
    cbnz x9, 66f
    ldp x0, x1, [x27, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 7f
66: mov x0, #NOT_MINE
    b 95f
7:  add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 4b
8:  add x24, x24, #1
    b 3b

9:  mov x0, #0
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dl_collect_marked_ids(x0 = const SET *set, x1 = const uint8_t *mark, x2 = STR **out_ptr, x3 = u64 *out_cnt):
// Collects unescaped IDs of all i with mark[i] != 0 into arena and sorts them with dl_sort_strs. Returns 0 or NOT_MINE.
.p2align 2
dl_collect_marked_ids:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // set
    mov x20, x1                     // mark
    mov x21, x2                     // out_ptr
    mov x22, x3                     // out_cnt
    ldp x23, x24, [x19, #S_ISSUES]

    mov x25, #0                     // cnt
    mov x9, #0
1:  cmp x9, x24
    b.hs 2f
    ldrb w10, [x20, x9]
    cbz w10, 15f
    add x25, x25, #1
15: add x9, x9, #1
    b 1b

2:  cbnz x25, 3f
    str xzr, [x21]
    str xzr, [x22]
    mov x0, #0
    b 9f

3:  lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x26, x0                     // arr
    str x26, [x21]
    str x25, [x22]
    mov x25, #0                     // out_idx
    mov x19, #0                     // i (reuse x19)
4:  cmp x19, x24
    b.hs 5f
    ldrb w10, [x20, x19]
    cbz w10, 45f
    mov x9, #ISSUE_SIZE
    madd x0, x19, x9, x23
    mov x1, #I_ID
    add x2, x26, x25, lsl #4
    bl SYM(issue_text)
    cbnz x0, 8f
    add x25, x25, #1
45: add x19, x19, #1
    b 4b
5:  mov x0, x26
    mov x1, x25
    bl dl_sort_strs
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 3: write_run callback for `delete`
// ============================================================================

// dl_collect_nbrs(x0 = SET *, x1 = uint64_t u_idx, x2 = STR **out_arr, x3 = uint64_t *out_cnt):
// Collects deduplicated valid neighbor IDs (outgoing valid targets + incoming valid sources) of issue u_idx,
// matching deleting.rt::neighbors_of.
.p2align 2
dl_collect_nbrs:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = out_arr ptr
    // [sp, #104] = out_cnt ptr
    mov x19, x0                     // set
    mov x20, x1                     // u_idx
    stp x2, x3, [sp, #96]

    // Allocate capacity = 32 initially (grow if needed)
    mov x21, #32                    // cap
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // arr
    mov x23, #0                     // cnt

    // Target u_id = issues[u_idx].I_ID
    ldr x24, [x19, #S_ISSUES]
    mov x9, #ISSUE_SIZE
    madd x25, x20, x9, x24          // u_iss

    // 1. Outgoing valid targets of u_iss
    ldr x26, [x25, #I_DEPS]
    ldr w27, [x25, #I_NDEPS]
1:  cbz w27, 10f
    mov x0, x19
    ldp x1, x2, [x26, #D_TARGET]
    bl dl_is_valid_target
    cbz x0, 2f
    mov x0, x22
    mov x1, x23
    ldp x2, x3, [x26, #D_TARGET]
    bl dl_strs_has
    cbnz x0, 2f
    cmp x23, x21
    b.lo 15f
    lsl x21, x21, #1
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x9, #0
14: cmp x9, x23
    b.hs 145f
    add x10, x22, x9, lsl #4
    ldp x11, x12, [x10]
    add x10, x0, x9, lsl #4
    stp x11, x12, [x10]
    add x9, x9, #1
    b 14b
145:
    mov x22, x0
15: add x9, x22, x23, lsl #4
    ldp x10, x11, [x26, #D_TARGET]
    stp x10, x11, [x9]
    add x23, x23, #1
2:  add x26, x26, #DEP_SIZE
    sub w27, w27, #1
    b 1b

10: // 2. Incoming valid sources pointing to u_iss->I_ID
    ldr x28, [x19, #S_COUNT]
    mov x27, #0                     // w = 0..S_COUNT-1
11: cmp x27, x28
    b.hs 30f
    mov x9, #ISSUE_SIZE
    madd x9, x27, x9, x24           // w_iss
    ldr x26, [x9, #I_DEPS]
    ldr w10, [x9, #I_NDEPS]
    cbz w10, 19f
13: cbz w10, 19f
    // Compare dep.target == u_iss->I_ID (inline loop? Use dl_str_eq -> save w10? Use callee-saved? We have no free callee-saved!)
    // Check length & bytes inline (pure leaf, no bl!):
    ldp x11, x12, [x26, #D_TARGET]
    ldp x13, x14, [x25, #I_ID]
    cmp x12, x14
    b.ne 135f
    mov x15, #0
131:
    cmp x15, x12
    b.hs 136f
    ldrb w0, [x11, x15]
    ldrb w1, [x13, x15]
    cmp w0, w1
    b.ne 135f
    add x15, x15, #1
    b 131b
135:
    add x26, x26, #DEP_SIZE
    sub w10, w10, #1
    b 13b
136:
    // Matched! w_iss has a valid link to u_iss (since u_iss is in set). Add w_iss->I_ID if not in arr.
    mov x9, #ISSUE_SIZE
    madd x26, x27, x9, x24          // w_iss
    mov x0, x22
    mov x1, x23
    ldp x2, x3, [x26, #I_ID]
    bl dl_strs_has
    cbnz x0, 19f
    cmp x23, x21
    b.lo 17f
    lsl x21, x21, #1
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x9, #0
16: cmp x9, x23
    b.hs 165f
    add x10, x22, x9, lsl #4
    ldp x11, x12, [x10]
    add x10, x0, x9, lsl #4
    stp x11, x12, [x10]
    add x9, x9, #1
    b 16b
165:
    mov x22, x0
17: add x9, x22, x23, lsl #4
    ldp x10, x11, [x26, #I_ID]
    stp x10, x11, [x9]
    add x23, x23, #1
19: add x27, x27, #1
    b 11b

30: ldp x9, x10, [sp, #96]
    str x22, [x9]
    str x23, [x10]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dl_hard_events_est(x0 = SET *, x1 = const uint8_t *in_final, x2 = const uint64_t *final_idxs,
//                    x3 = uint64_t nfinal, x4 = uint64_t *out_est) -> 0 deterministic (*out_est set), -1 non-deterministic (DISC-052).
.p2align 2
dl_hard_events_est:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = out_est
    // [sp, #104] = nbrs_arr
    // [sp, #112] = nbrs_cnt
    // [sp, #120] = back_arr
    // [sp, #128] = back_cnt
    mov x19, x0                     // set
    mov x20, x1                     // in_final
    mov x21, x2                     // final_idxs
    mov x22, x3                     // nfinal
    str x4, [sp, #96]
    mov x23, #0                     // count = 0
    mov x24, #0                     // k = 0..nfinal-1

1:  cmp x24, x22
    b.hs 8f
    ldr x25, [x21, x24, lsl #3]     // u = final_idxs[k]
    mov x0, x19
    mov x1, x25
    add x2, sp, #104
    add x3, sp, #112
    bl dl_collect_nbrs
    ldp x26, x27, [sp, #104]        // nbrs, nnbrs
    cbz x27, 7f                     // 0 neighbors -> +0

    // Check if all neighbors are outside in_final
    mov x28, #0                     // i = 0..nnbrs-1
2:  cmp x28, x27
    b.hs 3f                         // all outside -> +1!
    mov x0, x19
    add x9, x26, x28, lsl #4
    ldp x1, x2, [x9]
    bl SYM(set_find)
    tbnz x0, #63, 25f               // external -> outside
    ldrb w9, [x20, x0]
    cbnz w9, 4f                     // inside in_final!
25: add x28, x28, #1
    b 2b
3:  add x23, x23, #1
    b 7f

4:  // Has neighbor inside in_final: deterministic iff isolated 2-node pair!
    cmp x27, #1
    b.ne 9f                         // >=2 neighbors with >=1 inside -> non-deterministic
    // Single neighbor other = nbrs[0]; must be in in_final and != u
    mov x0, x19
    ldp x1, x2, [x26]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    mov x28, x0                     // other_idx
    ldrb w9, [x20, x28]
    cbz w9, 9f
    cmp x28, x25
    b.eq 9f                         // self-loop -> non-deterministic
    // Collect other's neighbors: must have len == 1 and equal u's ID
    mov x0, x19
    mov x1, x28
    add x2, sp, #120
    add x3, sp, #128
    bl dl_collect_nbrs
    ldp x9, x10, [sp, #120]
    cmp x10, #1
    b.ne 9f
    mov x0, x19
    ldp x1, x2, [x9]
    bl SYM(set_find)
    cmp x0, x25
    b.ne 9f
    // Isolated pair {u, other}: count +1 iff index_in(u) < index_in(other)
    mov x9, #0
5:  cmp x9, x22
    b.hs 9f
    ldr x10, [x21, x9, lsl #3]
    cmp x10, x28
    b.eq 6f
    add x9, x9, #1
    b 5b
6:  cmp x24, x9
    b.hs 7f
    add x23, x23, #1

7:  add x24, x24, #1
    b 1b

8:  ldr x9, [sp, #96]
    cbz x9, 85f
    str x23, [x9]
85: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dl_own(x0 = SETUP *, x1 = ctx): what dl_write_cb has against the line alone (setup_words)
.p2align 2
dl_own:
    mov x0, #0
    b dl_write_cb

// dl_open_setup(x0 = DL_CTX *ctx) -> 0 ok, or NOT_MINE.
// Calls setup_open first; if refused by policy_setup_compat (CTX_FAULT == 0), falls back to setup_open_base
// and verifies routes.jsonl has no external targets for positional IDs (and refuses --from-file if routes.jsonl exists).
.p2align 2
dl_open_setup:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]      = ROUTES *rt
    // [sp, #72..87]  = STR word
    // [sp, #88..103] = STR target_dir
    // [sp, #104]     = u64 is_local
    // [sp, #112..143]= scratch
    mov x19, x0                     // ctx
    add x0, x19, #DL_SETUP
    bl SYM(setup_open)
    cbz x0, 80f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 95f
    add x0, x19, #DL_SETUP
    bl SYM(setup_open_base)
    cbnz x0, 95f
    str xzr, [sp, #64]
    add x0, x19, #DL_SETUP
    add x1, sp, #64
    bl SYM(routes_load)
    cbnz x0, 95f
    ldr x21, [sp, #64]              // rt
    cbz x21, 80f
    // If --from-file is given and local routes.jsonl exists, refuse conservatively
    ldr x9, [x19, #DL_FROM_FILE]
    cbz x9, 10f
    ldr x0, [x19, #(DL_SETUP + SU_DIR)]
    cbz x0, 95f
    mov x20, x0
    bl dl_c_len
    mov x22, x0
    add x0, x22, #15
    bl SYM(arena_alloc)
    mov x23, x0
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x23, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x10, dl_lit_routes_suf
    mov x9, #0
3:  cmp x9, #13
    b.hs 4f
    ldrb w11, [x10, x9]
    add x12, x22, x9
    strb w11, [x23, x12]
    add x9, x9, #1
    b 3b
4:  add x12, x22, #13
    strb wzr, [x23, x12]
    mov x0, #256
    bl SYM(arena_alloc)
    mov x1, x0
    mov x0, x23
    bl SYM(sys_stat)
    tbz x0, #63, 95f                // routes.jsonl exists with --from-file -> NOT_MINE
10: ldr w22, [x19, #(DL_LINE + L_NWORDS)]
    cbz w22, 80f                    // id-less purge or empty-ID validation stays local
    ldr x23, [x19, #(DL_LINE + L_WORDS)]
    mov x24, #0
11: cmp x24, x22
    b.hs 80f
    ldr x0, [x23, x24, lsl #3]
    str x0, [sp, #72]
    bl dl_c_len
    str x0, [sp, #80]
    mov x0, x21
    add x1, sp, #72
    add x2, sp, #88
    add x3, sp, #104
    bl SYM(routes_resolve_one)
    cbnz x0, 95f
    ldr x9, [sp, #104]
    cbz x9, 95f
    add x24, x24, #1
    b 11b
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dl_write_cb(x0 = WRITE_CTX *wc or 0 for the arguments alone, x1 = DL_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
dl_write_cb:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..143]  = ID_RES (48B)
    // [sp, #144..159] = STR file_text / tmp1 (16B)
    // [sp, #160..175] = STR tmp2 (16B)
    // [sp, #176..183] = STR *raw_ids
    // [sp, #184..191] = u64 nraw
    // [sp, #192..199] = u64 raw_cap
    // [sp, #200..207] = uint8_t *in_ids
    // [sp, #208..215] = uint8_t *in_blocked
    // [sp, #216..223] = uint8_t *in_all
    // [sp, #224..231] = uint8_t *in_extra
    // [sp, #232..239] = uint8_t *in_final
    // [sp, #240..247] = uint8_t *has_link (for final_ids)
    // [sp, #248..255] = uint8_t *lost_out (for survivors)
    // [sp, #256..263] = const ISSUE **changed_ptrs
    // [sp, #264..271] = u64 nchanged
    // [sp, #272..279] = u64 *final_idxs
    // [sp, #280..287] = scratch (POLICY* / ev_del)
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    str xzr, [x20, #DL_LABELS_REM]
    str xzr, [x20, #DL_EVENTS_REM]
    cbz x19, 01f                    // the look at the arguments alone (WRF_ARGS) has no WRITE_CTX
    ldr x9, [x20, #DL_PRECHECK]
    cbnz x9, 01f
    ldr x9, [x19, #WC_SET]
    cbz x9, 01f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    ldr x9, [x19, #WC_SET]
    ldp x10, x11, [x9, #0]
    stp x10, x11, [x0, #0]
    ldp x10, x11, [x9, #16]
    stp x10, x11, [x0, #16]
    ldp x10, x11, [x9, #32]
    stp x10, x11, [x0, #32]
    ldp x10, x11, [x9, #48]
    stp x10, x11, [x0, #48]
    str x0, [x20, #DL_SET]
01:

    // ---- 0. Load & validate .beads/policy.yaml (before ID resolution, emitting GH #515 warnings) ----
    cbz x19, 05f                    // WRF_ARGS
    ldr x9, [x20, #DL_PRECHECK]
    cbz x9, 02f
    ldr x0, [x19, #WC_CH_SETUP]
    add x1, sp, #280
    bl SYM(policy_load_quiet)
    cmn x0, #1
    b.eq .dlc_not_mine
    cbz x0, 05f
    // policy_load_quiet == 1 (known error): let write_run run so policy_load emits exact br error after DB/locks
    mov x0, #0
    b .dlc_ret
02: ldr x0, [x19, #WC_CH_SETUP]
    add x1, sp, #280
    bl SYM(policy_load)
    cbnz x0, .dlc_ret

05: // ---- 1. Gather raw IDs from CLI words + optional --from-file ----
    ldr w21, [x20, #(DL_LINE + L_NWORDS)]
    add x22, x21, #16               // initial cap
    str x22, [sp, #192]
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [sp, #176]              // raw_ids
    mov x23, x0
    ldr x24, [x20, #(DL_LINE + L_WORDS)]
    mov x25, #0
1:  cmp x25, x21
    b.hs 2f
    ldr x26, [x24, x25, lsl #3]
    mov x0, x26
    bl dl_c_len
    add x9, x23, x25, lsl #4
    stp x26, x0, [x9]
    add x25, x25, #1
    b 1b
2:  str x21, [sp, #184]             // nraw = L_NWORDS

    ldr x0, [x20, #DL_FROM_FILE]
    cbz x0, 10f
    add x1, sp, #144                // file_text STR
    bl dl_read_file_text
    cbnz x0, .dlc_ret

    // Split file_text on '\n', trim Unicode whitespace, skip blank and '#' lines
    ldp x21, x22, [sp, #144]        // cur, remaining_len
    add x22, x21, x22               // end
3:  cmp x21, x22
    b.hs 10f
    mov x0, x21
    sub x1, x22, x21
    bl SYM(k_line)
    mov x23, x0                     // line_len
    mov x0, x21
    mov x1, x23
    add x2, sp, #160                // trimmed STR
    bl dl_trim_utf8
    add x21, x21, x23
    cmp x21, x22
    b.hs 4f
    add x21, x21, #1                // skip '\n'
4:  ldp x24, x25, [sp, #160]
    cbz x25, 3b
    ldrb w9, [x24]
    cmp w9, #'#'
    b.eq 3b
    // Append to raw_ids (grow if needed)
    ldr x26, [sp, #184]             // nraw
    ldr x27, [sp, #192]             // raw_cap
    cmp x26, x27
    b.lo 5f
    lsl x27, x27, #1
    str x27, [sp, #192]
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    ldr x9, [sp, #176]
    mov x10, #0
45: cmp x10, x26
    b.hs 46f
    add x11, x9, x10, lsl #4
    ldp x12, x13, [x11]
    add x14, x0, x10, lsl #4
    stp x12, x13, [x14]
    add x10, x10, #1
    b 45b
46: str x0, [sp, #176]
5:  ldr x9, [sp, #176]
    add x10, x9, x26, lsl #4
    stp x24, x25, [x10]
    add x26, x26, #1
    str x26, [sp, #184]
    b 3b

10: // ---- 2. Handle empty raw_ids ----
    ldr x21, [sp, #184]             // nraw
    cbz x21, 115f
    cbnz x19, 20f
.dlc_args_ok:
    mov x0, #0
    b .dlc_ret
115:
    ldr x9, [x20, #DL_HARD]
    cbnz x9, 12f
    ADDR x0, dl_f_ids
    ADDR x1, dl_e_no_ids
    mov x2, #dl_e_no_ids_len
    bl SYM(error_validation)
    b .dlc_ret

12: // `delete --hard` with no IDs: collect all tombstone IDs
    cbz x19, .dlc_args_ok
    ldr x22, [x19, #WC_SET]
    ldp x23, x24, [x22, #S_ISSUES]  // issues, count
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x25, x0                     // mark[count]
    mov x26, #0
13: cmp x26, x24
    b.hs 15f
    mov x9, #ISSUE_SIZE
    madd x0, x26, x9, x23
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .dlc_not_mine
    ldp x0, x1, [sp, #144]
    ADDR x2, dl_lit_tombstone
    mov x3, #9
    bl dl_str_eq
    strb w0, [x25, x26]
14: add x26, x26, #1
    b 13b
15: mov x0, x22
    mov x1, x25
    add x2, x20, #DL_FINAL
    add x3, x20, #DL_NFINAL
    bl dl_collect_marked_ids
    cbnz x0, .dlc_not_mine

    ldr x9, [x20, #DL_DRY]
    cbz x9, 16f
    mov x9, #DL_MODE_PURGE_DRY
    str x9, [x20, #DL_MODE]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .dlc_ret
16: ldr x9, [x20, #DL_NFINAL]
    cbnz x9, 17f
    mov x9, #DL_MODE_PURGE_EMPTY
    str x9, [x20, #DL_MODE]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .dlc_ret

17: // Purge >= 1 tombstones: sum labels across marked tombstones
    mov x27, #0                     // labels_rem
    mov x26, #0
18: cmp x26, x24
    b.hs 19f
    ldrb w9, [x25, x26]
    cbz w9, 185f
    mov x9, #ISSUE_SIZE
    madd x10, x26, x9, x23
    ldr w11, [x10, #I_NLABELS]
    add x27, x27, x11
185:
    add x26, x26, #1
    b 18b
19: str x27, [x20, #DL_LABELS_REM]
    str xzr, [x20, #DL_DEPS_REM]
    str xzr, [x20, #DL_NORPHANS]
    str xzr, [x20, #DL_EVENTS_REM]
    ldr x9, [x20, #DL_PRECHECK]
    cbnz x9, 199f
    ldr x0, [x20, #DL_FINAL]
    ldr x1, [x20, #DL_NFINAL]
    bl SYM(write_set_purged)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 198f
    str xzr, [sp, #280]
    add x0, x19, #WC_CHANGE
    ldr x1, [x20, #DL_FINAL]
    ldr x2, [x20, #DL_NFINAL]
    add x3, sp, #280
    bl SYM(change_purge_issues)
    cbnz x0, .dlc_not_mine
    ldr x9, [sp, #280]
    str x9, [x20, #DL_EVENTS_REM]
198:
    str xzr, [x19, #WC_NCHANGED]
    mov x9, #DL_MODE_PURGE
    str x9, [x20, #DL_MODE]
    mov x9, #1
    str x9, [x20, #DL_CLEAR_LT]
199:
    mov x0, #0
    b .dlc_ret

20: // ---- 3. Sort & dedup raw_ids before resolving (matches br BTreeSet error order) ----
    ldr x0, [sp, #176]
    mov x1, x21
    bl dl_sort_strs
    ldr x0, [sp, #176]
    mov x1, x21
    bl dl_dedup_strs
    mov x21, x0                     // nraw (deduped)
    str x21, [sp, #184]

    ldr x22, [x19, #WC_SET]
    ldr x23, [x22, #S_COUNT]
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #200]              // in_ids[S_COUNT] (arena_alloc is zeroed!)

    ldr x24, [sp, #176]             // raw_ids
    mov x25, #0
21: cmp x25, x21
    b.hs 25f
    add x9, x24, x25, lsl #4
    ldp x2, x3, [x9]
    mov x0, x22
    ldr x1, [x19, #WC_CH_SETUP]
    add x1, x1, #SU_PREFIX
    add x4, sp, #96
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .dlc_not_mine
    cbz x0, 22f
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .dlc_ret
22: ldr x9, [sp, #(96 + IDR_INDEX)]
    ldr x10, [sp, #200]
    mov w11, #1
    strb w11, [x10, x9]
    add x25, x25, #1
    b 21b

25: // Collect sorted deduplicated resolved ids[]
    mov x0, x22
    ldr x1, [sp, #200]
    add x2, x20, #DL_IDS
    add x3, x20, #DL_NIDS
    bl dl_collect_marked_ids
    cbnz x0, .dlc_not_mine

    // ---- 4. Compute direct dependents (blocked) and full transitive cascade (casc) ----
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #208]              // in_blocked
    mov x0, x22
    ldr x1, [sp, #200]
    ldr x2, [sp, #208]
    bl dl_direct_deps_mark
    cbnz x0, .dlc_not_mine
    mov x0, x22
    ldr x1, [sp, #208]
    add x2, x20, #DL_BLOCKED
    add x3, x20, #DL_NBLOCKED
    bl dl_collect_marked_ids
    cbnz x0, .dlc_not_mine

    // Transitive cascade closure
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #216]              // in_all
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #224]              // in_extra
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // tmp_mark
    ldr x25, [sp, #200]             // in_ids
    ldr x26, [sp, #216]             // in_all
    mov x9, #0
26: cmp x9, x23
    b.hs 27f
    ldrb w10, [x25, x9]
    strb w10, [x26, x9]
    add x9, x9, #1
    b 26b
27: mov x0, x22
    mov x1, x26                     // in_all
    mov x2, x24                     // tmp_mark
    bl dl_direct_deps_mark
    cbnz x0, .dlc_not_mine
    ldr x27, [sp, #224]             // in_extra
    mov x28, #0                     // added = 0
    mov x9, #0
28: cmp x9, x23
    b.hs 29f
    ldrb w10, [x24, x9]
    cbz w10, 285f
    ldrb w11, [x26, x9]
    cbnz w11, 285f
    mov w11, #1
    strb w11, [x26, x9]
    strb w11, [x27, x9]
    mov x28, #1
285:
    add x9, x9, #1
    b 28b
29: cbnz x28, 27b

    mov x0, x22
    ldr x1, [sp, #224]
    add x2, x20, #DL_CASC
    add x3, x20, #DL_NCASC
    bl dl_collect_marked_ids
    cbnz x0, .dlc_not_mine

    // ---- 5. Preview mode check (takes precedence over --dry-run, matching deleting.rt!) ----
    ldr x9, [x20, #DL_NBLOCKED]
    cbz x9, 31f
    ldr x10, [x20, #DL_FORCE]
    ldr x11, [x20, #DL_CASCADE]
    orr x10, x10, x11
    cbnz x10, 31f
    mov x9, #DL_MODE_PREVIEW
    str x9, [x20, #DL_MODE]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .dlc_ret

31: // Compute orphans = (is_force && !is_cascade) ? blocked : []
    str xzr, [x20, #DL_ORPHANS]
    str xzr, [x20, #DL_NORPHANS]
    ldr x9, [x20, #DL_FORCE]
    cbz x9, 32f
    ldr x10, [x20, #DL_CASCADE]
    cbnz x10, 32f
    ldr x11, [x20, #DL_BLOCKED]
    ldr x12, [x20, #DL_NBLOCKED]
    str x11, [x20, #DL_ORPHANS]
    str x12, [x20, #DL_NORPHANS]

32: // Dry-run branch
    ldr x9, [x20, #DL_DRY]
    cbz x9, 35f
    // Populate DL_DRY_TITLES for plain dry-run output
    ldr x24, [x20, #DL_IDS]
    ldr x25, [x20, #DL_NIDS]
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    str x0, [x20, #DL_DRY_TITLES]
    mov x26, x0
    ldr x27, [x22, #S_ISSUES]
    mov x28, #0
33: cmp x28, x25
    b.hs 34f
    add x9, x24, x28, lsl #4
    mov x0, x22
    ldp x1, x2, [x9]
    bl SYM(set_find)
    tbnz x0, #63, .dlc_not_mine
    mov x9, #ISSUE_SIZE
    madd x0, x0, x9, x27
    mov x1, #I_TITLE
    add x2, x26, x28, lsl #4
    bl SYM(issue_text)
    cbnz x0, .dlc_not_mine
    add x28, x28, #1
    b 33b
34: mov x9, #DL_MODE_DRY
    str x9, [x20, #DL_MODE]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .dlc_ret

35: // ---- 6. Build final_ids (in_final = is_cascade ? in_all : in_ids) ----
    ldr x9, [x20, #DL_CASCADE]
    ldr x10, [sp, #200]             // in_ids
    ldr x11, [sp, #216]             // in_all
    cmp x9, #0
    csel x24, x11, x10, ne
    str x24, [sp, #232]             // in_final
    mov x0, x22
    mov x1, x24
    add x2, x20, #DL_FINAL
    add x3, x20, #DL_NFINAL
    bl dl_collect_marked_ids
    cbnz x0, .dlc_not_mine

    // Map final_ids[k] -> final_idxs[k]
    ldr x25, [x20, #DL_NFINAL]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    str x0, [sp, #272]              // final_idxs
    mov x26, x0
    ldr x27, [x20, #DL_FINAL]
    mov x28, #0
36: cmp x28, x25
    b.hs 38f
    add x9, x27, x28, lsl #4
    mov x0, x22
    ldp x1, x2, [x9]
    bl SYM(set_find)
    tbnz x0, #63, .dlc_not_mine
    str x0, [x26, x28, lsl #3]
    add x28, x28, #1
    b 36b

38: // ---- 7. Analyze valid dependency links touching final_ids ----
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #240]              // has_link[S_COUNT]
    add x0, x23, #1
    bl SYM(arena_alloc)
    str x0, [sp, #248]              // lost_out[S_COUNT]

    mov x24, #0                     // deps_removed
    mov x25, #0                     // u = 0..S_COUNT-1
39: cmp x25, x23
    b.hs 45f
    ldr x9, [x22, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x26, x25, x10, x9          // u_iss
    ldr x9, [sp, #232]
    ldrb w27, [x9, x25]             // u_in_final
    ldr x28, [x26, #I_DEPS]
    ldr w21, [x26, #I_NDEPS]
40: cbz w21, 44f
    mov x0, x22
    ldp x1, x2, [x28, #D_TARGET]
    bl dl_is_valid_target
    cbz x0, 43f
    mov x0, x22
    ldp x1, x2, [x28, #D_TARGET]
    bl SYM(set_find)                // x0 = v_idx (or -1 if external:)
    mov w9, #0                      // v_in_final
    tbnz x0, #63, 41f
    ldr x10, [sp, #232]
    ldrb w9, [x10, x0]
41: orr w10, w27, w9
    cbz w10, 43f
    // Valid bond touching final_ids!
    add x24, x24, #1
    mov w11, #1
    cbz w27, 42f
    ldr x10, [sp, #240]             // has_link[u] = 1
    strb w11, [x10, x25]
42: cbz w9, 425f
    ldr x10, [sp, #240]             // has_link[v] = 1
    strb w11, [x10, x0]
    cbnz w27, 43f
    ldr x10, [sp, #248]             // !u_in_final && v_in_final -> lost_out[u] = 1
    strb w11, [x10, x25]
    b 43f
425:
    // u_in_final && !v_in_final (nothing extra)
43: add x28, x28, #DEP_SIZE
    sub w21, w21, #1
    b 40b
44: add x25, x25, #1
    b 39b

45: str x24, [x20, #DL_DEPS_REM]

    // ---- 8. Hard-delete vs Soft-delete precheck & execution ----
    ldr x9, [x20, #DL_HARD]
    cbz x9, 60f

    // 8-hard: compute labels_removed across final_idxs[0..nfinal-1]
    ldr x25, [x20, #DL_NFINAL]
    ldr x26, [sp, #272]             // final_idxs
    ldr x27, [x22, #S_ISSUES]
    mov x28, #0                     // labels_rem
    mov x21, #0
46: cmp x21, x25
    b.hs 47f
    ldr x9, [x26, x21, lsl #3]
    mov x10, #ISSUE_SIZE
    madd x11, x9, x10, x27
    ldr w12, [x11, #I_NLABELS]
    add x28, x28, x12
    add x21, x21, #1
    b 46b
47: str x28, [x20, #DL_LABELS_REM]

    // Check DISC-052 determinism for --hard --json (and estimate events_removed for --no-db)
    str xzr, [sp, #280]
    mov x0, x22
    ldr x1, [sp, #232]              // in_final
    mov x2, x26                     // final_idxs
    mov x3, x25                     // nfinal
    add x4, sp, #280
    bl dl_hard_events_est
    cbz x0, 48f
    ldr x9, [x20, #DL_IS_JSON]
    cbnz x9, .dlc_not_mine          // DISC-052: non-deterministic events_removed in JSON/TOON mode
48: ldr x9, [sp, #280]
    str x9, [x20, #DL_EVENTS_REM]

    // Pre-lock check stops here for --hard
    ldr x9, [x20, #DL_PRECHECK]
    cbz x9, 49f
    mov x0, #0
    b .dlc_ret

49: // Execute hard delete!
    ldr x0, [x20, #DL_FINAL]
    ldr x1, [x20, #DL_NFINAL]
    bl SYM(write_set_purged)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 55f

    // DB mode Phase 1: remove_all_dependencies for each id in final_ids (advances events seq & bumps surviving dependents)
    ldr x25, [x20, #DL_NFINAL]
    ldr x26, [x20, #DL_FINAL]
    mov x27, #0
50: cmp x27, x25
    b.hs 51f
    add x0, x19, #WC_CHANGE
    add x1, x26, x27, lsl #4
    mov x2, #0
    bl SYM(change_unlink_all)
    cbnz x0, .dlc_not_mine
    add x27, x27, #1
    b 50b

51: // DB mode Phase 2: purge all rows across 11 tables & capture exact deleted events count
    str xzr, [sp, #280]
    add x0, x19, #WC_CHANGE
    ldr x1, [x20, #DL_FINAL]
    ldr x2, [x20, #DL_NFINAL]
    add x3, sp, #280
    bl SYM(change_purge_issues)
    cbnz x0, .dlc_not_mine
    ldr x9, [sp, #280]
    str x9, [x20, #DL_EVENTS_REM]
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x9, #DL_MODE_HARD
    str x9, [x20, #DL_MODE]
    mov x9, #1
    str x9, [x20, #DL_CLEAR_LT]
    mov x0, #0
    b .dlc_ret

55: // --no-db mode --hard: build survivor changed_ptrs via Step 9b (purged IDs omitted by write_set_purged)
    add x0, x23, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #256]
    str xzr, [sp, #264]
    b 70f

60: // Pre-lock check stops here for soft delete
    ldr x9, [x20, #DL_PRECHECK]
    cbz x9, 601f
    mov x0, #0
    b .dlc_ret
601:
    // ---- 9. Hydrate, mutate, and apply DB changes (two-phase: unlink all first, then soft-delete) ----
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 605f
    ldr x25, [x20, #DL_NFINAL]
    ldr x26, [x20, #DL_FINAL]
    mov x27, #0
602:
    cmp x27, x25
    b.hs 605f
    add x0, x19, #WC_CHANGE
    add x1, x26, x27, lsl #4
    mov x2, #0
    bl SYM(change_unlink_all)
    cbnz x0, .dlc_not_mine
    add x27, x27, #1
    b 602b

605:
    add x0, x23, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #256]              // changed_ptrs
    str xzr, [sp, #264]             // nchanged = 0

    // 9a. Process each deleted target in final_ids order
    ldr x25, [x20, #DL_NFINAL]
    ldr x26, [sp, #272]             // final_idxs
    mov x27, #0                     // k = 0..nfinal-1
61: cmp x27, x25
    b.hs 70f
    ldr x28, [x26, x27, lsl #3]     // u = final_idxs[k]

    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // before
    mov x0, x19
    mov x1, x28
    mov x2, x21
    bl dl_load_full_issue
    cbnz x0, .dlc_not_mine

    mov x0, x21
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .dlc_not_mine
    ldp x0, x1, [sp, #144]
    ADDR x2, dl_lit_tombstone
    mov x3, #9
    bl dl_str_eq
    cbnz x0, 66f

    // Non-tombstone -> soft-delete to tombstone!
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // after
    mov x0, x21
    mov x1, x24
    bl dl_copy_issue

    // Extract unescaped original_type from before->I_TYPE
    mov x0, x21
    mov x1, #I_TYPE
    add x2, sp, #160
    bl SYM(issue_text)
    cbnz x0, .dlc_not_mine

    ADDR x9, dl_lit_tombstone
    mov x10, #9
    stp x9, x10, [x24, #I_STATUS]
    ldr w9, [x24, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x24, #I_BITS]
    str xzr, [x24, #I_BYPASS]
    mov x0, x24
    add x1, x19, #WC_CH_NOW
    bl dl_set_updated_now
    add x0, x19, #WC_CH_NOW
    add x1, x24, #I_DELETED_AT
    bl SYM(write_date_str)
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x24, #I_DELETED_BY]
    ldp x9, x10, [x20, #DL_REASON]
    stp x9, x10, [x24, #I_DELETE_REASON]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x24, #I_ORIGINAL_TYPE]
    str xzr, [x24, #I_DEPS]
    str wzr, [x24, #I_NDEPS]
    // CRITICAL: zero I_LINE so export_line omits closed_at for open issues deleted in --no-db mode
    str wzr, [x24, #I_LINE]
    // Clear I_RAW bits for status(7), deleted_at(24), deleted_by(25), delete_reason(26), original_type(27)
    ldr x9, [x24, #I_RAW]
    movz x10, #0x0080
    movk x10, #0x0f00, lsl #16
    bic x9, x9, x10
    str x9, [x24, #I_RAW]

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 64f
    str xzr, [x19, #WC_CH_WISH]
    add x0, x19, #WC_CHANGE
    mov x1, x21
    mov x2, x24
    bl SYM(change_issue)
    cbnz x0, .dlc_not_mine

64: ldr x9, [sp, #256]
    ldr x10, [sp, #264]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #264]
    b 69f

66: // Already tombstone: only mutated in --no-db if it had links
    ldr x9, [sp, #240]              // has_link
    ldrb w10, [x9, x28]
    cbz w10, 69f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    mov x0, x21
    mov x1, x24
    bl dl_copy_issue
    mov x0, x24
    add x1, x19, #WC_CH_NOW
    bl dl_set_updated_now
    str xzr, [x24, #I_DEPS]
    str wzr, [x24, #I_NDEPS]
    ldr x9, [sp, #256]
    ldr x10, [sp, #264]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #264]

69: add x27, x27, #1
    b 61b

70: // 9b. Process survivors whose outgoing deps pointed to final_ids (for issues.jsonl export; DB already updated by tb_remove_all_deps)
    mov x27, #0                     // u = 0..S_COUNT-1
71: cmp x27, x23
    b.hs 80f
    ldr x9, [sp, #248]              // lost_out
    ldrb w10, [x9, x27]
    cbz w10, 79f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // surv
    mov x0, x19
    mov x1, x27
    mov x2, x24
    bl dl_load_full_issue
    cbnz x0, .dlc_not_mine
    mov x0, x24
    add x1, x19, #WC_CH_NOW
    bl dl_set_updated_now

    // Filter surv->I_DEPS: drop any dep whose target is in final_ids
    ldr w25, [x24, #I_NDEPS]
    cbz w25, 77f
    mov x9, #DEP_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // kept_deps
    ldr x28, [x24, #I_DEPS]
    mov x21, #0                     // kept_cnt
    str xzr, [sp, #192]             // idx = 0
73: ldr x9, [sp, #192]
    cmp x9, x25
    b.hs 76f
    mov x0, x22
    ldp x1, x2, [x28, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 74f               // external/missing -> keep
    ldr x10, [sp, #232]             // in_final
    ldrb w11, [x10, x0]
    cbnz w11, 75f                   // points to deleted -> drop!
74: // Copy 128-byte DEP to kept_deps[kept_cnt]
    lsl x10, x21, #7
    add x10, x26, x10
    ldp q0, q1, [x28]
    ldp q2, q3, [x28, #32]
    ldp q4, q5, [x28, #64]
    ldp q6, q7, [x28, #96]
    stp q0, q1, [x10]
    stp q2, q3, [x10, #32]
    stp q4, q5, [x10, #64]
    stp q6, q7, [x10, #96]
    add x21, x21, #1
75: add x28, x28, #DEP_SIZE
    ldr x9, [sp, #192]
    add x9, x9, #1
    str x9, [sp, #192]
    b 73b
76: str x26, [x24, #I_DEPS]
    str w21, [x24, #I_NDEPS]

77: ldr x9, [sp, #256]
    ldr x10, [sp, #264]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #264]
79: add x27, x27, #1
    b 71b

80: ldr x9, [sp, #256]
    ldr x10, [sp, #264]
    str x9, [x19, #WC_CHANGED]
    str x10, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    ldr x11, [x20, #DL_HARD]
    mov x9, #DL_MODE_SOFT
    mov x10, #DL_MODE_HARD
    cmp x11, #0
    csel x9, x10, x9, ne
    str x9, [x20, #DL_MODE]
    mov x9, #1
    str x9, [x20, #DL_CLEAR_LT]
    mov x0, #0
    b .dlc_ret

.dlc_not_mine:
    mov x0, #NOT_MINE
.dlc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// ============================================================================
// SECTION 4: Output formatting helpers and cmd_delete entry point
// ============================================================================

// dl_out_json_list(x0 = const STR *arr, x1 = count): emits `"a","b",...` (without enclosing brackets).
.p2align 2
dl_out_json_list:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 3f
    cbz x21, 2f
    LPUT dl_j_comma
2:  add x9, x19, x21, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 1b
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dl_out_bullets(x0 = const STR *arr, x1 = count): emits `  - <id>\n` for each element.
.p2align 2
dl_out_bullets:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    LPUT dl_t_bullet
    add x9, x19, x21, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    LPUT dl_t_nl
    add x21, x21, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dl_precheck(x0 = DL_CTX *ctx) -> 0 ok to enter write_run, or NOT_MINE before taking any locks.
.p2align 2
dl_precheck:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = saved CTX_NOTE (16B)
    // [sp, #80..87] = saved CTX_OUT_LEN
    // [sp, #88..95] = saved CTX_FLAGS
    mov x19, x0                     // ctx
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_FLAGS]

    // Dry-run and --no-db soft delete have no callback-only NOT_MINE paths
    ldr x9, [x19, #DL_DRY]
    cbnz x9, .dpre_ok
    ldr x9, [x19, #DL_HARD]
    cbnz x9, 2f
    tbnz x21, #1, .dpre_ok          // !hard && no_db -> always supported

2:  // Run dl_write_cb in read-only precheck mode over issue_all (no locks created)
    mov x0, #128
    bl SYM(arena_alloc)
    mov x22, x0                     // fake WRITE_CTX
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // pre_set

    ubfx x9, x21, #1, #1            // is_no_db
    str x9, [x22, #WC_IS_NO_DB]
    add x10, x19, #DL_SETUP
    str x10, [x22, #WC_CH_SETUP]
    str x23, [x22, #WC_SET]

    // For --no-db without issues.jsonl, pre_set stays empty; for --no-db with issues.jsonl,
    // map & jsonl_read directly so unset TMPDIR on macOS does not trip store.S::st_has_temp
    cbz x9, 3f
    ldr w11, [x19, #(DL_SETUP + SU_HAS_JSONL)]
    cbz w11, 4f
    ldr x0, [x19, #(DL_SETUP + SU_JSONL)]
    cbz x0, .dpre_nm
    add x1, sp, #64                 // temp STR (overwritten at 4:)
    bl SYM(file_map)
    cbnz x0, .dpre_nm
    add x0, sp, #64
    mov x1, x23
    bl SYM(jsonl_read)
    cbz x0, 4f
    b .dpre_ok                      // write_run says what's wrong with the file
3:  add x0, x19, #DL_SETUP
    mov x1, x23
    bl SYM(issue_all)
    cbnz x0, .dpre_nm

4:  // Save g_ctx output/note/flags, run read-only precheck, restore g_ctx cleanly
    ldp x9, x10, [x20, #CTX_NOTE]
    stp x9, x10, [sp, #64]
    ldr x9, [x20, #CTX_OUT_LEN]
    str x9, [sp, #80]
    str x21, [sp, #88]
    mov x9, #1
    str x9, [x19, #DL_PRECHECK]
    mov x0, x22
    mov x1, x19
    bl dl_write_cb
    mov x24, x0
    str xzr, [x19, #DL_PRECHECK]
    str xzr, [x19, #DL_MODE]
    str xzr, [x19, #DL_CLEAR_LT]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x20, #CTX_NOTE]
    ldr x9, [sp, #80]
    str x9, [x20, #CTX_OUT_LEN]
    ldr x9, [sp, #88]
    str x9, [x20, #CTX_FLAGS]
    cmn x24, #1
    b.eq .dpre_nm
.dpre_ok:
    mov x0, #0
    b .dpre_ret
.dpre_nm:
    mov x0, #NOT_MINE
.dpre_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t cmd_delete(void)
FN(cmd_delete)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    ADDR x0, dl_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cdel_not_mine

1:  mov x0, #DL_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // DL_CTX *ctx

    mov x0, #CMD_DELETE
    add x1, x19, #DL_LINE
    bl SYM(line_command)
    cbnz x0, .cdel_not_mine

    // Default reason = "delete"
    ADDR x9, dl_lit_default_rsn
    mov x10, #6
    stp x9, x10, [x19, #DL_REASON]
    add x0, x19, #DL_LINE
    mov w1, #OPT_REASON
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    bl dl_c_len
    stp x20, x0, [x19, #DL_REASON]

2:  add x0, x19, #DL_LINE
    mov w1, #OPT_FROM_FILE
    bl SYM(line_value)
    str x0, [x19, #DL_FROM_FILE]

    add x0, x19, #DL_LINE
    mov w1, #OPT_CASCADE
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    str x0, [x19, #DL_CASCADE]

    add x0, x19, #DL_LINE
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    str x0, [x19, #DL_FORCE]

    add x0, x19, #DL_LINE
    mov w1, #OPT_HARD
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    str x0, [x19, #DL_HARD]

    add x0, x19, #DL_LINE
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    str x0, [x19, #DL_DRY]

    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    ubfx x10, x20, #0, #1           // F_JSON
    str x10, [x19, #DL_IS_JSON]
    mov x11, #0
    cbnz x10, 3f
    ubfx x11, x20, #2, #1           // F_QUIET (only if not JSON)
3:  str x11, [x19, #DL_IS_QUIET]

    ADDR x0, dl_own
    mov x1, x19
    bl SYM(setup_words)
    mov x0, x19
    bl dl_open_setup
    cbnz x0, .cdel_not_mine

    // Determine rich TTY mode and terminal width before touching disk
    ldr x9, [x19, #DL_IS_JSON]
    ldr x10, [x19, #DL_IS_QUIET]
    orr x9, x9, x10
    cbnz x9, 4f
    bl SYM(rich_mode)
    tbnz x0, #63, .cdel_not_mine
    cbz x0, 4f
    bl SYM(rich_width)
    tbnz x0, #63, .cdel_not_mine
    mov x20, x0
    bl SYM(elsewhere_dir)
    cbz x0, 35f
    cmp x20, #DL_LINES_FIT
    b.lo .cdel_not_mine
35: mov x9, #1
    str x9, [x19, #DL_IS_RICH]

4:  mov x0, x19
    bl dl_precheck
    cbnz x0, .cdel_not_mine

    add x0, x19, #DL_SETUP
    mov x1, #WRF_ARGS
    ADDR x2, dl_write_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cdel_ret

    ldr x9, [x19, #DL_MODE]
    cmp x9, #DL_MODE_SOFT
    b.lo 45f
    cmp x9, #DL_MODE_HARD
    b.hi 45f
    bl SYM(elsewhere_dir)           // there br opens it to prepare, and once more to delete
    cbz x0, 45f
    bl SYM(bars_again)
45:
    // Clear last-touched if an actual deletion succeeded
    ldr x9, [x19, #DL_CLEAR_LT]
    cbz x9, 5f
    add x0, x19, #DL_SETUP
    ldr x1, [x19, #DL_FINAL]
    ldr x2, [x19, #DL_NFINAL]
    bl dl_clear_last_touched

5:  // ---- Render output ----
    ldr x9, [x19, #DL_IS_QUIET]
    cbnz x9, .cdel_ok

    ldr x20, [x19, #DL_MODE]
    ldr x9, [x19, #DL_IS_JSON]
    cbz x9, 40f

    // ==== JSON output ====
    cmp x20, #DL_MODE_PREVIEW
    b.eq 10f
    cmp x20, #DL_MODE_DRY
    b.eq 12f
    cmp x20, #DL_MODE_PURGE_DRY
    b.eq 14f
    // DL_MODE_PURGE_EMPTY, DL_MODE_SOFT, DL_MODE_HARD, DL_MODE_PURGE: result_json
    LPUT dl_j_res_open
    ldr x0, [x19, #DL_FINAL]
    ldr x1, [x19, #DL_NFINAL]
    bl dl_out_json_list
    LPUT dl_j_del_cnt
    ldr x0, [x19, #DL_NFINAL]
    bl SYM(out_u64)
    LPUT dl_j_deps_rem
    ldr x0, [x19, #DL_DEPS_REM]
    bl SYM(out_u64)
    LPUT dl_j_lbl_rem
    ldr x0, [x19, #DL_LABELS_REM]
    bl SYM(out_u64)
    LPUT dl_j_ev_rem
    ldr x0, [x19, #DL_EVENTS_REM]
    bl SYM(out_u64)
    LPUT dl_j_ref_orph
    ldr x0, [x19, #DL_ORPHANS]
    ldr x1, [x19, #DL_NORPHANS]
    bl dl_out_json_list
    LPUT dl_j_arr_end
    b .cdel_ok

10: // Preview JSON
    LPUT dl_j_prev_open
    ldr x0, [x19, #DL_IDS]
    ldr x1, [x19, #DL_NIDS]
    bl dl_out_json_list
    LPUT dl_j_casc
    ldr x0, [x19, #DL_CASC]
    ldr x1, [x19, #DL_NCASC]
    bl dl_out_json_list
    LPUT dl_j_blocked
    ldr x0, [x19, #DL_BLOCKED]
    ldr x1, [x19, #DL_NBLOCKED]
    bl dl_out_json_list
    LPUT dl_j_orphans
    LPUT dl_j_arr_end
    b .cdel_ok

12: // Dry-run JSON (explicit IDs)
    LPUT dl_j_prev_open
    ldr x0, [x19, #DL_IDS]
    ldr x1, [x19, #DL_NIDS]
    bl dl_out_json_list
    LPUT dl_j_casc
    ldr x9, [x19, #DL_CASCADE]
    cbz x9, 13f
    ldr x0, [x19, #DL_CASC]
    ldr x1, [x19, #DL_NCASC]
    bl dl_out_json_list
13: LPUT dl_j_blocked
    LPUT dl_j_orphans
    ldr x0, [x19, #DL_ORPHANS]
    ldr x1, [x19, #DL_NORPHANS]
    bl dl_out_json_list
    LPUT dl_j_arr_end
    b .cdel_ok

14: // Purge dry-run JSON
    LPUT dl_j_prev_open
    ldr x0, [x19, #DL_FINAL]
    ldr x1, [x19, #DL_NFINAL]
    bl dl_out_json_list
    LPUT dl_j_casc
    LPUT dl_j_blocked
    LPUT dl_j_orphans
    LPUT dl_j_arr_end
    b .cdel_ok

40: // ==== Human (plain or rich) output ====
    bl SYM(elsewhere_dir)
    cbz x0, 401f
    mov x0, x19
    bl dl_emit_elsewhere
    b .cdel_ok
401:
    cmp x20, #DL_MODE_PREVIEW
    b.eq 50f
    cmp x20, #DL_MODE_DRY
    b.eq 60f
    cmp x20, #DL_MODE_PURGE_DRY
    b.eq 70f
    cmp x20, #DL_MODE_PURGE_EMPTY
    b.eq 75f
    cmp x20, #DL_MODE_PURGE
    b.eq 76f

    // DL_MODE_SOFT or DL_MODE_HARD: result_text or rich panel
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 41f
    mov x0, x19
    bl dl_emit_result_rich
    b .cdel_ok
41: LPUT dl_t_res_hdr1
    ldr x0, [x19, #DL_NFINAL]
    bl SYM(out_u64)
    LPUT dl_t_res_hdr2
    ldr x0, [x19, #DL_FINAL]
    ldr x1, [x19, #DL_NFINAL]
    bl dl_out_bullets
    ldr x21, [x19, #DL_DEPS_REM]
    cbz x21, 42f
    LPUT dl_t_res_deps1
    mov x0, x21
    bl SYM(out_u64)
    LPUT dl_t_res_deps2
42: ldr x21, [x19, #DL_NORPHANS]
    cbz x21, .cdel_ok
    LPUT dl_t_res_orph1
    mov x0, x21
    bl SYM(out_u64)
    LPUT dl_t_res_orph2
    ldr x0, [x19, #DL_ORPHANS]
    mov x1, x21
    bl dl_out_bullets
    b .cdel_ok

50: // Preview text or rich panel
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 51f
    mov x0, x19
    bl dl_emit_preview_rich
    b .cdel_ok
51: LPUT dl_t_prev_hdr
    ldr x0, [x19, #DL_BLOCKED]
    ldr x1, [x19, #DL_NBLOCKED]
    bl dl_out_bullets
    ldr x21, [x19, #DL_NBLOCKED]
    ldr x22, [x19, #DL_NCASC]
    cmp x21, x22
    b.hs 55f
    LPUT dl_t_nl
    sub x0, x22, x21
    bl SYM(out_u64)
    LPUT dl_t_prev_ext
    ldr x23, [x19, #DL_CASC]
    mov x24, #0
52: cmp x24, x22
    b.hs 55f
    ldr x0, [x19, #DL_BLOCKED]
    mov x1, x21
    add x9, x23, x24, lsl #4
    ldp x2, x3, [x9]
    bl dl_strs_has
    cbnz x0, 53f
    LPUT dl_t_bullet
    add x9, x23, x24, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    LPUT dl_t_nl
53: add x24, x24, #1
    b 52b
55: LPUT dl_t_prev_foot1
    ldr x0, [x19, #DL_NCASC]
    bl SYM(out_u64)
    LPUT dl_t_prev_foot2
    b .cdel_ok

60: // Dry-run text (explicit IDs) or rich panel
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 605f
    mov x0, x19
    bl dl_emit_dry_rich
    b .cdel_ok
605:
    LPUT dl_t_dry_hdr1
    ldr x0, [x19, #DL_NIDS]
    bl SYM(out_u64)
    LPUT dl_t_dry_hdr2
    ldr x21, [x19, #DL_IDS]
    ldr x22, [x19, #DL_NIDS]
    ldr x23, [x19, #DL_DRY_TITLES]
    mov x24, #0
61: cmp x24, x22
    b.hs 62f
    LPUT dl_t_bullet
    add x9, x21, x24, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    LPUT dl_t_colsp
    add x9, x23, x24, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    LPUT dl_t_nl
    add x24, x24, #1
    b 61b
62: ldr x9, [x19, #DL_CASCADE]
    cbz x9, 63f
    ldr x21, [x19, #DL_NCASC]
    cbz x21, 63f
    LPUT dl_t_dry_casc1
    mov x0, x21
    bl SYM(out_u64)
    LPUT dl_t_dry_casc2
    ldr x0, [x19, #DL_CASC]
    mov x1, x21
    bl dl_out_bullets
63: ldr x21, [x19, #DL_NORPHANS]
    cbz x21, .cdel_ok
    LPUT dl_t_dry_orph1
    mov x0, x21
    bl SYM(out_u64)
    LPUT dl_t_dry_orph2
    ldr x0, [x19, #DL_ORPHANS]
    mov x1, x21
    bl dl_out_bullets
    b .cdel_ok

70: // Purge dry-run text
    ldr x21, [x19, #DL_NFINAL]
    cbnz x21, 71f
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 705f
    bl SYM(out_info)
705:
    LPUT dl_t_pdry_none
    b .cdel_ok
71: LPUT dl_t_pdry_hdr1
    mov x0, x21
    bl SYM(out_u64)
    LPUT dl_t_pdry_hdr2
    ldr x0, [x19, #DL_FINAL]
    mov x1, x21
    bl dl_out_bullets
    b .cdel_ok

75: // Purge empty text
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 755f
    bl SYM(out_success)
    LPUT dl_t_p_none_body
    b .cdel_ok
755:
    LPUT dl_t_p_none
    b .cdel_ok

76: // Purge non-empty text
    ldr x9, [x19, #DL_IS_RICH]
    cbz x9, 765f
    bl SYM(out_success)
    LPUT dl_t_p_hdr1_body
    ldr x0, [x19, #DL_NFINAL]
    bl SYM(out_u64)
    LPUT dl_t_p_hdr2
    b .cdel_ok
765:
    LPUT dl_t_p_hdr1
    ldr x0, [x19, #DL_NFINAL]
    bl SYM(out_u64)
    LPUT dl_t_p_hdr2
    ldr x0, [x19, #DL_FINAL]
    ldr x1, [x19, #DL_NFINAL]
    bl dl_out_bullets

.cdel_ok:
    mov x0, #0
    b .cdel_ret
.cdel_not_mine:
    mov x0, #NOT_MINE
.cdel_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_delete)

// dl_info(DL_CTX *ctx): what stands before a line of br's ctx.info
.p2align 2
dl_info:
    ldr x9, [x0, #DL_IS_RICH]
    cbz x9, 9f
    b SYM(out_info)
9:  ret

// dl_warn(DL_CTX *ctx, const STR *text): br's ctx.warning: on a terminal in the answer, else on standard error
//   x19 text
.p2align 2
dl_warn:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x9, [x0, #DL_IS_RICH]
    cbz x9, 1f
    mov x0, x19
    bl SYM(warning_rich)
    b 9f
1:  ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOTE
    ADDR x1, dl_e_warning
    mov x2, #dl_e_warning_len
    bl SYM(text_more)
    ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOTE
    ldp x1, x2, [x19]
    bl SYM(text_more)
    ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOTE
    ADDR x1, dl_t_nl
    mov x2, #1
    bl SYM(text_more)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dl_warn_of(DL_CTX *ctx, before, before_n, count, behind, behind_n): dl_warn of a text with a number in it
//   x19 ctx  x20 behind  x21 behind_n  x22 count
.p2align 2
dl_warn_of:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR  [sp, #64] = the number's digits, 20 at most
    mov x19, x0
    mov x20, x4
    mov x21, x5
    mov x22, x3
    stp xzr, xzr, [sp, #48]
    add x0, sp, #48
    bl SYM(text_more)
    add x9, sp, #88                 // the end of the digits
    mov x10, #10
1:  udiv x11, x22, x10
    msub x12, x11, x10, x22
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x22, x11
    cbnz x22, 1b
    add x0, sp, #48
    mov x1, x9
    add x2, sp, #88
    sub x2, x2, x9
    bl SYM(text_more)
    add x0, sp, #48
    mov x1, x20
    mov x2, x21
    bl SYM(text_more)
    mov x0, x19
    add x1, sp, #48
    bl dl_warn
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dl_emit_elsewhere(DL_CTX *ctx): a preview, a dry run or what was deleted, of another tracker's issues (render_routed_delete_preview, and the end of
// execute_routed)
//   x19 ctx  x20 blocked  x21 how many  x22 cascade  x23 how many  x24 i
.p2align 2
dl_emit_elsewhere:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = STR
    mov x19, x0
    ldr x9, [x19, #DL_MODE]
    cmp x9, #DL_MODE_DRY
    b.eq 5f
    cmp x9, #DL_MODE_PREVIEW
    b.ne 7f
    ADDR x9, dl_e_prev_hdr
    mov x10, #dl_e_prev_hdr_len
    stp x9, x10, [sp, #64]
    mov x0, x19
    add x1, sp, #64
    bl dl_warn
    ldr x20, [x19, #DL_BLOCKED]
    ldr x21, [x19, #DL_NBLOCKED]
    ldr x22, [x19, #DL_CASC]
    ldr x23, [x19, #DL_NCASC]
    mov x0, x20
    mov x1, x21
    bl dl_out_bullets
    cmp x23, x21
    b.ls 3f
    LPUT dl_t_nl
    mov x0, x19
    bl dl_info
    sub x0, x23, x21
    bl SYM(out_u64)
    LPUT dl_t_prev_ext
    mov x24, #0
1:  cmp x24, x23
    b.hs 3f
    add x9, x22, x24, lsl #4
    ldp x2, x3, [x9]
    mov x0, x20
    mov x1, x21
    bl dl_strs_has
    cbnz x0, 2f
    add x0, x22, x24, lsl #4
    mov x1, #1
    bl dl_out_bullets
2:  add x24, x24, #1
    b 1b
3:  LPUT dl_t_nl
    mov x0, x19
    bl dl_info
    LPUT dl_e_use
    cbz x23, 4f
    mov x0, x19
    bl dl_info
    LPUT dl_e_would
    mov x0, x23
    bl SYM(out_u64)
    LPUT dl_e_total
4:  mov x0, x19
    bl dl_info
    LPUT dl_e_none
    b 9f
5:  mov x0, x19
    bl dl_info
    LPUT dl_t_dry_hdr1
    ldr x0, [x19, #DL_NIDS]
    bl SYM(out_u64)
    LPUT dl_t_dry_hdr2
    ldr x0, [x19, #DL_IDS]
    ldr x1, [x19, #DL_NIDS]
    bl dl_out_bullets
    ldr x9, [x19, #DL_CASCADE]
    cbz x9, 6f
    ldr x23, [x19, #DL_NCASC]
    cbz x23, 6f
    mov x0, x19
    bl dl_info
    LPUT dl_t_dry_casc1
    mov x0, x23
    bl SYM(out_u64)
    LPUT dl_t_dry_casc2
    ldr x0, [x19, #DL_CASC]
    mov x1, x23
    bl dl_out_bullets
6:  ldr x23, [x19, #DL_NORPHANS]
    cbz x23, 9f
    mov x0, x19
    ADDR x1, dl_t_dry_orph1
    mov x2, #dl_t_dry_orph1_len
    mov x3, x23
    ADDR x4, dl_e_dependents
    mov x5, #dl_e_dependents_len
    bl dl_warn_of
    b 8f
7:  bl SYM(out_success)
    LPUT dl_t_res_hdr1
    ldr x0, [x19, #DL_NFINAL]
    bl SYM(out_u64)
    LPUT dl_e_issues_nl
    ldr x0, [x19, #DL_FINAL]
    ldr x1, [x19, #DL_NFINAL]
    bl dl_out_bullets
    ldr x23, [x19, #DL_DEPS_REM]
    cbz x23, 71f
    mov x0, x19
    bl dl_info
    LPUT dl_t_res_deps1
    mov x0, x23
    bl SYM(out_u64)
    LPUT dl_t_res_deps2
71: ldr x23, [x19, #DL_NORPHANS]
    cbz x23, 9f
    mov x0, x19
    ADDR x1, dl_t_res_orph1
    mov x2, #dl_t_res_orph1_len
    mov x3, x23
    ADDR x4, dl_e_issues
    mov x5, #dl_e_issues_len
    bl dl_warn_of
8:  ldr x0, [x19, #DL_ORPHANS]
    mov x1, x23
    bl dl_out_bullets
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dl_add_id_title(x0 = TXT *t, x1 = SET *set, x2 = const STR *id, x3 = show_title):
// Appends styled ID (ST_SECTION), optional ": " (ST_DIM) + cleaned title (PC_PLAIN), and "\n".
.p2align 2
dl_add_id_title:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR scratch (id)
    // [sp, #64..79] = STR title
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3

    ldp x9, x10, [x21]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl SYM(text_clean)
    mov x0, x19
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #48]
    bl SYM(txt_add)

    cbz x22, 5f
    cbz x20, 5f
    mov x0, x20
    ldp x1, x2, [x21]
    bl SYM(set_find)
    tbnz x0, #63, 5f
    ldr x9, [x20, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x0, x10, x9
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 5f
    add x0, sp, #64
    bl SYM(text_clean)
    mov x0, x19
    mov x1, #ST_DIM
    ADDR x2, dl_t_colsp
    mov x3, #dl_t_colsp_len
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #64]
    bl SYM(txt_add)

5:  mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dl_emit_preview_rich(x0 = DL_CTX *ctx): render_dependents_warning_rich (delete.rs:931)
.p2align 2
dl_emit_preview_rich:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldr x25, [x19, #DL_SET]

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0

    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_prev_hdr
    mov x3, #dl_r_prev_hdr_len
    bl SYM(txt_add)

    ldr x21, [x19, #DL_BLOCKED]
    ldr x22, [x19, #DL_NBLOCKED]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_prev_bul
    mov x3, #dl_r_prev_bul_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x25
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
    add x23, x23, #1
    b 1b

2:  ldr x24, [x19, #DL_NCASC]
    cmp x24, x22
    b.ls 5f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_WARNING
    bl SYM(txt_open)
    mov x0, x20
    sub x1, x24, x22
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, dl_r_prev_ext
    mov x2, #dl_r_prev_ext_len
    bl SYM(txt_put)
    ldr x21, [x19, #DL_CASC]
    mov x23, #0
3:  cmp x23, x24
    b.hs 5f
    ldr x0, [x19, #DL_BLOCKED]
    mov x1, x22
    add x9, x21, x23, lsl #4
    ldp x2, x3, [x9]
    bl dl_strs_has
    cbnz x0, 4f
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_arrow
    mov x3, #dl_r_arrow_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x25
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
4:  add x23, x23, #1
    b 3b

5:  mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_prev_hint
    mov x3, #dl_r_prev_hint_len
    bl SYM(txt_add)
    cbz x24, 6f
    mov x0, x20
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x20
    ADDR x1, dl_r_prev_c1
    mov x2, #dl_r_prev_c1_len
    bl SYM(txt_put)
    mov x0, x20
    mov x1, x24
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, dl_r_prev_c2
    mov x2, #dl_r_prev_c2_len
    bl SYM(txt_put)
6:  mov x0, x20
    mov x1, #ST_MUTED
    ADDR x2, dl_r_prev_no
    mov x3, #dl_r_prev_no_len
    bl SYM(txt_add)

    mov x0, #ST_WARNING
    ADDR x1, dl_r_prev_title
    mov x2, #dl_r_prev_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)

    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dl_emit_dry_rich(x0 = DL_CTX *ctx): render_dry_run_rich (delete.rs:1027)
.p2align 2
dl_emit_dry_rich:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr x24, [x19, #DL_SET]

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0

    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_hdr1
    mov x3, #dl_r_dry_hdr1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #DL_NIDS]
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_hdr2
    mov x3, #dl_r_dry_hdr2_len
    bl SYM(txt_add)

    ldr x21, [x19, #DL_IDS]
    ldr x22, [x19, #DL_NIDS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x0, x20
    mov x1, #ST_ERROR
    ADDR x2, dl_r_dry_x
    mov x3, #dl_r_dry_x_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x24
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
    add x23, x23, #1
    b 1b

2:  ldr x9, [x19, #DL_CASCADE]
    cbz x9, 4f
    ldr x22, [x19, #DL_NCASC]
    cbz x22, 4f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_c1
    mov x3, #dl_r_dry_c1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x22
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_c2
    mov x3, #dl_r_dry_c2_len
    bl SYM(txt_add)
    ldr x21, [x19, #DL_CASC]
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_arrow
    mov x3, #dl_r_arrow_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x24
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
    add x23, x23, #1
    b 3b

4:  ldr x22, [x19, #DL_NORPHANS]
    cbz x22, 6f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_o1
    mov x3, #dl_r_dry_o1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x22
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_dry_c2
    mov x3, #dl_r_dry_c2_len
    bl SYM(txt_add)
    ldr x21, [x19, #DL_ORPHANS]
    mov x23, #0
5:  cmp x23, x22
    b.hs 6f
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_warn_bul
    mov x3, #dl_r_warn_bul_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x24
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
    add x23, x23, #1
    b 5b

6:  mov x0, #ST_INFO
    ADDR x1, dl_r_dry_title
    mov x2, #dl_r_dry_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dl_emit_result_rich(x0 = DL_CTX *ctx): render_delete_result_rich (delete.rs:1116)
.p2align 2
dl_emit_result_rich:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldr x24, [x19, #DL_SET]
    ldr x9, [x19, #DL_MODE]
    cmp x9, #DL_MODE_SOFT
    cset x25, eq                    // soft delete shows titles; hard delete purged rows from storage

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0

    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, dl_r_res_hdr1
    mov x3, #dl_r_res_hdr1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #DL_NFINAL]
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, dl_r_dry_hdr2
    mov x3, #dl_r_dry_hdr2_len
    bl SYM(txt_add)

    ldr x21, [x19, #DL_FINAL]
    ldr x22, [x19, #DL_NFINAL]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, dl_r_res_chk
    mov x3, #dl_r_res_chk_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x24
    add x2, x21, x23, lsl #4
    mov x3, x25
    bl dl_add_id_title
    add x23, x23, #1
    b 1b

2:  ldr x22, [x19, #DL_DEPS_REM]
    cbz x22, 3f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_res_d1
    mov x3, #dl_r_res_d1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x22
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, dl_r_res_d2
    mov x3, #dl_r_res_d2_len
    bl SYM(txt_add)

3:  ldr x22, [x19, #DL_NORPHANS]
    cbz x22, 5f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, dl_r_nl2
    mov x3, #2
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_res_o1
    mov x3, #dl_r_res_o1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x22
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_dry_hdr2
    mov x3, #dl_r_dry_hdr2_len
    bl SYM(txt_add)
    ldr x21, [x19, #DL_ORPHANS]
    mov x23, #0
4:  cmp x23, x22
    b.hs 5f
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, dl_r_warn_bul
    mov x3, #dl_r_warn_bul_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x24
    add x2, x21, x23, lsl #4
    mov x3, #1
    bl dl_add_id_title
    add x23, x23, #1
    b 4b

5:  mov x0, #ST_SUCCESS
    ADDR x1, dl_r_res_title
    mov x2, #dl_r_res_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)

    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

NOTE_STACK
