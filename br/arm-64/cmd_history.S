// cmd_history.S (arm64): `br history` (`list`, `diff`, `restore`, `prune`).
// Rules: beads_rust v0.7.6 src/cli/commands/history.rs, src/sync/history.rs, src/sync/path.rs,
//        beads_rattle specs/History.antt, shell/src/history.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "hold.h"
#include "line.h"
#include "panel.h"
#include "db.h"

#define S_IFMT   0xF000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000

#define E_ISDIR  21
#define E_INVAL  22
#ifdef OS_MAC
#define E_LOOP   62
#else
#define E_LOOP   40
#endif

#define DIR_BUF          16384
#define MAX_DEPTH        64
#define MAX_DIFF_BYTES   8388608     // 8 * 1024 * 1024
#define MAX_SAFE_DAYS    365000      // 365 * 1000
#define MAX_TEMP_TRIES   64
#define MAX_RB_TRIES     1024
#define DAYS_TO_1970     865565      // days_to(1970, 1, 1) from 1 March -400

// JSONV constants (match api.h)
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
#define JERR_MSG  0
#define JERR_LINE 16
#define JERR_COL  24
#define JERR_SIZE 32

// YAML_NODE constants (match api.h)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YN_KIND     0
#define YN_DATA     8
#define YN_LEN      16
#define YN_SIZE     32
#define YKV_KEY     0
#define YKV_VAL     16
#define YKV_SIZE    32

// Arena byte buffer (HS_BUF, 32 bytes)
#define HB_P      0
#define HB_N      8
#define HB_CAP    16
#define HB_SIZE   32

// Parsed backup filename (HP, 64 bytes)
#define HP_STEM       0              // STR
#define HP_DATE_RFC   16             // STR
#define HP_DATE_TXT   32             // STR
#define HP_SEC        48             // i64 (signed UTC seconds since 1970-01-01)
#define HP_NS         56             // u32 (literal 0..999_999_999)
#define HP_SIZE       64

// Parsed sidecar metadata (HM, 80 bytes)
#define HM_TARGET     0              // STR (NUL-terminated)
#define HM_TKEY       16             // STR (NUL-terminated)
#define HM_RAW_PATH   32             // STR (NUL-terminated)
#define HM_FLAGS      48             // u64: HEF_*
#define HM_ERR_KIND   56             // u64: 0=ok, 1=json syntax, 2=bad rel path, 3=schema
#define HM_JERR       64             // STR (jerr.msg on syntax err)
#define HM_SIZE       80

// Backup entry (HE, 144 bytes)
#define HE_NAME       0              // STR (NUL-terminated)
#define HE_FULL_PATH  16             // STR (NUL-terminated)
#define HE_TARGET     32             // STR (NUL-terminated)
#define HE_TKEY       48             // STR (NUL-terminated)
#define HE_DATE_RFC   64             // STR
#define HE_DATE_TXT   80             // STR
#define HE_SEC        96             // i64
#define HE_FSIZE      104            // u64 (backup file size)
#define HE_META_SIZE  112            // u64 (sidecar size)
#define HE_NS         120            // u32
#define HE_FLAGS      124            // u32: HEF_*
#define HE_RAW_PATH   128            // STR
#define HE_STRUCT_SZ  144

#define HEF_PROTECTED 1
#define HEF_VERIFIED  2
#define HEF_IS_REL    4
#define HEF_PRUNED    8

// History command context (HX, 256 bytes)
#define HX_CMD          0            // u64: CMD_HISTORY*
#define HX_MODE         8            // u64: 0=plain, 1=rich_mono, 2=rich_col, 3=json/toon, 4=quiet
#define HX_SETUP        16           // SETUP (128 bytes: 16..143)
#define HX_HIST_DIR     144          // STR (NUL-terminated <beads_dir>/.br_history)
#define HX_CANON_DIR    160          // STR (NUL-terminated canonical beads_dir)
#define HX_LINE         176          // LINE (32 bytes: 176..207)
#define HX_LOCK_TO      208          // u64
#define HX_HAS_LOCK_TO  216          // u64
#define HX_HAS_CLI_DB   224          // u64
#define HX_STRUCT_SZ    256

#define HMODE_PLAIN     0
#define HMODE_RICH_MONO 1
#define HMODE_RICH_COL  2
#define HMODE_JSON      3
#define HMODE_QUIET     4

// Diff line entry (DL, 32 bytes)
#define DL_P          0              // const uint8_t *
#define DL_N          8              // u64
#define DL_HASH       16             // u32
#define DL_EOL        20             // u32 (1 if ends with \n or \r)
#define DL_SIZE       32

// DiffOp (DO, 32 bytes)
#define DO_TAG        0              // u32: 0=Equal, 1=Delete, 2=Insert
#define DO_OS         4              // u32: old_start
#define DO_OL         8              // u32: old_len
#define DO_NS         12             // u32: new_start
#define DO_NL         16             // u32: new_len
#define DO_SIZE       32

// Growable DiffOp vector (DOV, 24 bytes)
#define DOV_PTR       0
#define DOV_LEN       8
#define DOV_CAP       16
#define DOV_SIZE      24

// Diff context (DC, 80 bytes)
#define DC_OLD        0              // DL *
#define DC_NOLD       8              // u64
#define DC_NEW        16             // DL *
#define DC_NNEW       24             // u64
#define DC_VF         32             // u32 *
#define DC_VB         40             // u32 *
#define DC_RAW        48             // DV (24B: 48..71)
#define DC_SIZE       80

// Conquer work stack item (DT, 32 bytes)
#define DT_KIND       0              // u32: 0=conquer, 1=emit_equal
#define DT_O0         4              // u32
#define DT_O1         8              // u32
#define DT_N0         12             // u32
#define DT_N1         16             // u32
#define DT_SIZE       32

// Target-key counter entry for prune Phase 1 (KC, 24 bytes -> 32 aligned)
#define KC_KEY        0              // STR (16B)
#define KC_COUNT      16             // u64
#define KC_SIZE       32

.macro HS_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro HS_OUT label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
.p2align 3
hs_const_days1970:  .quad DAYS_TO_1970
hs_const_86400:     .quad 86400
hs_const_1048576:   .quad 1048576
hs_const_1000000:   .quad 1000000
hs_const_maxdiff:   .quad MAX_DIFF_BYTES
hs_const_maxdays:   .quad MAX_SAFE_DAYS
hs_const_u64_div10: .quad 1844674407370955161

hs_env_rust_log:    .asciz "RUST_LOG="
hs_env_beads_dir:   .asciz "BEADS_DIR="
hs_env_bd_db:       .asciz "BD_DB="
hs_env_bd_database: .asciz "BD_DATABASE="
hs_env_beads_db:    .asciz "BEADS_DB="
hs_env_beads_jsonl: .asciz "BEADS_JSONL="
hs_env_beads_cache: .asciz "BEADS_CACHE_DIR="

hs_s_dot:           .asciz "."
hs_s_dotdot:        .asciz ".."
hs_s_slash:         .asciz "/"
hs_s_beads:         .asciz ".beads"
hs_s_ubeads:        .asciz "_beads"
hs_s_git:           .asciz ".git"
hs_s_redirect:      .asciz "redirect"
hs_s_recovery:      .asciz ".br_recovery"
hs_s_hist_dir:      .asciz ".br_history"
hs_s_meta_json:     .asciz "metadata.json"
hs_s_beads_db:      .asciz "beads.db"
hs_s_issues_jsonl:  .asciz "issues.jsonl"
hs_s_beads_jsonl:   .asciz "beads.jsonl"
hs_s_dot_jsonl:     .asciz ".jsonl"
hs_s_dot_meta:      .asciz ".meta.json"
hs_s_dot_tmp:       .asciz ".tmp"
hs_s_relative:      .asciz "relative"
hs_s_absolute:      .asciz "absolute"
hs_s_target:        .asciz "target"
hs_s_kind:          .asciz "kind"
hs_s_path:          .asciz "path"
hs_s_protected:     .asciz "protected"
hs_s_raw_sha256:    .asciz "raw_sha256"
hs_s_database:      .asciz "database"
hs_s_jsonl_export:  .asciz "jsonl_export"
hs_s_pend1:         .ascii "sync_merge_pending_v1"
hs_s_pend2:         .ascii "sync_merge_pending_v2"

// Excluded jsonl names (same as setup.S)
hs_exj_1:           .asciz "beads.base.jsonl"
hs_exj_2:           .asciz "deletions.jsonl"
hs_exj_3:           .asciz "interactions.jsonl"
hs_exj_4:           .asciz "routes.jsonl"
hs_exj_5:           .asciz "last-touched"
hs_exj_6:           .asciz "beads.left.jsonl"
hs_exj_7:           .asciz "beads.right.jsonl"
hs_exj_8:           .asciz "merge-artifacts.jsonl"

// Allowed exact sync filenames
hs_alw_exact_1:     .asciz ".manifest.json"
hs_alw_exact_2:     .asciz "metadata.json"

// Allowed sync extensions (with leading '.')
hs_alw_ext_1:       .asciz ".jsonl"
hs_alw_ext_2:       .asciz ".jsonl.tmp"
hs_alw_ext_3:       .asciz ".db"
hs_alw_ext_4:       .asciz ".db-wal"
hs_alw_ext_5:       .asciz ".db-wal-cert"
hs_alw_ext_6:       .asciz ".db-wal-cert-head"
hs_alw_ext_7:       .asciz ".db-shm"
hs_alw_ext_8:       .asciz ".db-journal"
hs_alw_ext_9:       .asciz ".db-fsqlite-ns-gate"
hs_alw_ext_10:      .asciz ".db-fsqlite-ns-use"

TEXT_LIT hs_t_nl,           "\n"
TEXT_LIT hs_t_sp,           " "
TEXT_LIT hs_t_comma,        ","
TEXT_LIT hs_t_rbrace_nl,    "}\n"
TEXT_LIT hs_t_utc,          " UTC"
TEXT_LIT hs_t_plus0000,     "+00:00"
TEXT_LIT hs_t_unit_b,       " B"
TEXT_LIT hs_t_unit_kb,      " KB"
TEXT_LIT hs_t_unit_mb,      " MB"
TEXT_LIT hs_t_rel_pfx,      "relative:"
TEXT_LIT hs_t_abs_pfx,      "absolute:"
TEXT_LIT hs_t_inv_pfx,      "<invalid metadata: "
TEXT_LIT hs_t_inv_key,      "invalid-metadata:"

// List strings
TEXT_LIT hs_l_no_bak,       "No backups found in "
TEXT_LIT hs_l_no_bak_rich,  "No backups found."
TEXT_LIT hs_l_bak_in,       "Backups in "
TEXT_LIT hs_l_col_nl,       ":\n"
TEXT_LIT hs_l_hdr_line,     "FILENAME                       TARGET                               SIZE       TIMESTAMP           \n----------------------------------------------------------------------------------------------------\n"
TEXT_LIT hs_l_title,        "History Backups"
TEXT_LIT hs_l_col0,         "Filename"
TEXT_LIT hs_l_col1,         "Target"
TEXT_LIT hs_l_col2,         "Size"
TEXT_LIT hs_l_col3,         "Timestamp"
TEXT_LIT hs_l_j_dir,        "{\"directory\":"
TEXT_LIT hs_l_j_cnt,        ",\"count\":"
TEXT_LIT hs_l_j_baks,       ",\"backups\":["
TEXT_LIT hs_l_j_end,        "]}\n"
TEXT_LIT hs_l_j_fn,         "{\"filename\":"
TEXT_LIT hs_l_j_tgt,        ",\"target\":"
TEXT_LIT hs_l_j_sb,         ",\"size_bytes\":"
TEXT_LIT hs_l_j_sz,         ",\"size\":"
TEXT_LIT hs_l_j_ts,         ",\"timestamp\":"
TEXT_LIT hs_l_j_obj_end,    "}"

// Diff strings
TEXT_LIT hs_d_j_act,        "{\"action\":\"diff\",\"backup\":"
TEXT_LIT hs_d_j_cur,        ",\"current\":"
TEXT_LIT hs_d_j_st_id,      ",\"status\":\"identical\""
TEXT_LIT hs_d_j_st_df,      ",\"status\":\"different\""
TEXT_LIT hs_d_j_av_t,       ",\"diff_available\":true,\"current_size_bytes\":null,\"backup_size_bytes\":null}\n"
TEXT_LIT hs_d_j_av_f,       ",\"diff_available\":false,\"current_size_bytes\":"
TEXT_LIT hs_d_j_bsz,        ",\"backup_size_bytes\":"
TEXT_LIT hs_d_hdr1,         "Diffing current "
TEXT_LIT hs_d_hdr2,         " vs "
TEXT_LIT hs_d_hdr3,         "...\n"
TEXT_LIT hs_d_title,        "History Diff"
TEXT_LIT hs_d_rich_c,       "Current: "
TEXT_LIT hs_d_rich_b,       "\nBackup: "
TEXT_LIT hs_d_ident,        "Files are identical.\n"
TEXT_LIT hs_d_fb_id,        "Files are byte-identical."
TEXT_LIT hs_d_fb_df,        "Files differ."
TEXT_LIT hs_d_fb_mid,       " Text diff unavailable: "
TEXT_LIT hs_d_fb_utf8,      "one or both files are not valid UTF-8"
TEXT_LIT hs_d_fb_big,       "one or both files exceed the text diff size limit"
TEXT_LIT hs_d_fb_csz,       ". Current size: "
TEXT_LIT hs_d_fb_bsz,       "; backup size: "
TEXT_LIT hs_d_fb_dot,       "."
TEXT_LIT hs_d_warn_icon,    "\342\232\240"   // ⚠
TEXT_LIT hs_d_minus3,       "--- "
TEXT_LIT hs_d_plus3,        "+++ "
TEXT_LIT hs_d_at1,          "@@ -"
TEXT_LIT hs_d_at2,          " +"
TEXT_LIT hs_d_at3,          " @@\n"
TEXT_LIT hs_d_comma0,       ",0"
TEXT_LIT hs_d_noeol,        "\n\\ No newline at end of file\n"

// Restore strings
TEXT_LIT hs_r_title,        "History Restore"
TEXT_LIT hs_r_j_act,        "{\"action\":\"restore\",\"backup\":"
TEXT_LIT hs_r_j_tgt,        ",\"target\":"
TEXT_LIT hs_r_j_rest,       ",\"restored\":true,\"next_step\":"
TEXT_LIT hs_r_j_notes,      ",\"notes\":[\"SQLite is unchanged until you run the import step.\",\"Tombstone protection remains active; deleted issues are not resurrected by import.\"]}\n"
TEXT_LIT hs_r_txt1,         "Restored "
TEXT_LIT hs_r_txt2,         " to "
TEXT_LIT hs_r_txt_rich_dot, ".\nNext: "
TEXT_LIT hs_r_txt_next,     "\nNext: "
TEXT_LIT hs_r_txt_notes,    "\nNote: SQLite is unchanged until you run the import step.\nNote: Tombstone protection remains active; deleted issues are not resurrected by import."
TEXT_LIT hs_r_ns_env,       "BEADS_JSONL="
TEXT_LIT hs_r_ns_cmd,       "br sync --import-only --force"
TEXT_LIT hs_r_ns_ext,       " --allow-external-jsonl"
TEXT_LIT hs_r_sq_esc,       "'\"'\"'"

// Prune strings
TEXT_LIT hs_p_title,        "History Prune"
TEXT_LIT hs_p_j_act,        "{\"action\":\"prune\",\"deleted\":"
TEXT_LIT hs_p_j_keep,       ",\"keep\":"
TEXT_LIT hs_p_j_old,        ",\"older_than_days\":"
TEXT_LIT hs_p_j_mb,         ",\"max_bytes\":"
TEXT_LIT hs_p_j_null,       "null"
TEXT_LIT hs_p_txt1,         "Pruned "
TEXT_LIT hs_p_txt2,         " backup(s)."
TEXT_LIT hs_p_crit1,        "\nCriteria: keep "
TEXT_LIT hs_p_crit_new,     " newest backups"
TEXT_LIT hs_p_crit_old1,    ", delete older than "
TEXT_LIT hs_p_crit_old2,    " days"
TEXT_LIT hs_p_budg1,        "\nGlobal logical-byte budget: "
TEXT_LIT hs_p_budg2,        " bytes"

// Error message fragments (matching beads_rust v0.7.6 byte-for-byte)
TEXT_LIT hs_e_hdir_1,       "History directory '"
TEXT_LIT hs_e_hdir_sym,     "' must not be a symlink"
TEXT_LIT hs_e_hdir_dir,     "' must be a directory"
TEXT_LIT hs_e_bad_fmt,      "Invalid backup filename format: "
TEXT_LIT hs_e_not_found,    "Backup file not found: "
TEXT_LIT hs_e_hbak_1,       "History backup '"
TEXT_LIT hs_e_hbak_reg,     "' must be a regular file"
TEXT_LIT hs_e_hbak_nometa,  "' is missing target metadata and cannot be safely restored or diffed"
TEXT_LIT hs_e_hmeta_1,      "History backup metadata '"
TEXT_LIT hs_e_meta_parse1,  "Failed to parse history backup metadata '"
TEXT_LIT hs_e_meta_parse2,  "': "
TEXT_LIT hs_e_bad_rel,      "Invalid relative backup target metadata path: "
TEXT_LIT hs_e_ext_mis1,     "Backup target '"
TEXT_LIT hs_e_ext_mis2,     "' does not match the active JSONL path '"
TEXT_LIT hs_e_squote,       "'"
TEXT_LIT hs_e_cur_nf1,      "Current "
TEXT_LIT hs_e_cur_nf2,      " not found"
TEXT_LIT hs_e_cur_ex2,      " exists. Use --force to overwrite."
TEXT_LIT hs_e_path_1,       "Path '"
TEXT_LIT hs_e_path_git,     "' targets git internals - sync never accesses .git/ (safety invariant NGI-3)"
TEXT_LIT hs_e_sym_esc1,     "Symlink '"
TEXT_LIT hs_e_sym_esc2,     "' points outside beads directory to '"
TEXT_LIT hs_e_ext_desc1,    "<external-path sha256="
TEXT_LIT hs_e_ext_desc2,    ">"
TEXT_LIT hs_e_ext_git,      " targets git internals; sync never accesses .git/"
TEXT_LIT hs_e_ext_jsonl,    " must be a .jsonl file"
TEXT_LIT hs_e_denied, "Permission denied (os error 13)"
TEXT_LIT hs_e_ext_trav,     " contains traversal sequences"
TEXT_LIT hs_e_ext_sym,      " must not be a symlink"
TEXT_LIT hs_e_ext_reg,      " must be a regular file"
TEXT_LIT hs_e_tmp_ex,       "Temporary restore file already exists: "
TEXT_LIT hs_e_tmp_alloc,    "Failed to allocate temporary restore file for '"
TEXT_LIT hs_e_rb_alloc,     "Failed to allocate rollback snapshot path for '"
TEXT_LIT hs_e_del_1,        "Failed to delete backup '"
TEXT_LIT hs_e_del_cfg,      "': Configuration error: "
TEXT_LIT hs_e_del_io,       "': I/O error: "
TEXT_LIT hs_e_hfile_1,      "History backup file '"
TEXT_LIT hs_e_rep_1,        "Failed to replace '"
TEXT_LIT hs_e_rep_2,        "' with the restored backup: "
TEXT_LIT hs_e_rep_restored, ". The original target was restored."
TEXT_LIT hs_e_rep_rb_fail1, ". Restoring the original target from '"
TEXT_LIT hs_e_rep_rb_fail2, "' also failed: "
TEXT_LIT hs_e_rep_kept1,    ". The original target snapshot was preserved at '"
TEXT_LIT hs_e_rep_kept2,    "'."

RELRO
.p2align 3
hs_excluded_jsonl_tbl:
    .quad hs_exj_1, hs_exj_2, hs_exj_3, hs_exj_4
    .quad hs_exj_5, hs_exj_6, hs_exj_7, hs_exj_8, 0

hs_allowed_exact_tbl:
    .quad hs_alw_exact_1, hs_alw_exact_2, 0

hs_allowed_ext_tbl:
    .quad hs_alw_ext_1, hs_alw_ext_2, hs_alw_ext_3, hs_alw_ext_4
    .quad hs_alw_ext_5, hs_alw_ext_6, hs_alw_ext_7, hs_alw_ext_8
    .quad hs_alw_ext_9, hs_alw_ext_10, 0

// Table columns for rich `history list` (4 * COL_SIZE = 128 bytes)
.p2align 3
hs_rich_cols:
    .quad hs_l_col0, hs_l_col0_len
    .long 0, 20, 40, 0
    .quad hs_l_col1, hs_l_col1_len
    .long 0, 24, 56, 0
    .quad hs_l_col2, hs_l_col2_len
    .long 0, 8, 12, 0
    .quad hs_l_col3, hs_l_col3_len
    .long 0, 20, 26, 0

TEXT

// ============================================================================
// Section 1: Basic string, buffer, path, stat, date, size & error helpers
// ============================================================================

// hs_c_len(const char *s) -> len
.p2align 2
hs_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// hs_copy_n(dst, src, n) -> dst + n
.p2align 2
hs_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// hs_str_eq_c(p, n, cstr) -> 1 if equal, else 0
.p2align 2
hs_str_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// hs_str_ends_c(p, n, suf_cstr) -> 1 if ends with suf, else 0
.p2align 2
hs_str_ends_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl hs_c_len
    cmp x20, x0
    b.lo 8f
    sub x9, x20, x0
    add x0, x19, x9
    mov x1, x21
    sub x2, x20, x9
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_dup_z(p, n) -> arena NUL-terminated copy ptr (x0), len (x1)
.p2align 2
hs_dup_z:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x20
    bl hs_copy_n
    strb wzr, [x0]
    sub x0, x0, x20
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_buf_init(HS_BUF *b, uint64_t cap)
.p2align 2
hs_buf_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #64
    mov x9, #64
    csel x20, x20, x9, hs
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #HB_P]
    str xzr, [x19, #HB_N]
    str x20, [x19, #HB_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_buf_ensure(HS_BUF *b, uint64_t extra)
.p2align 2
hs_buf_ensure:
    ldr x9, [x0, #HB_N]
    add x10, x9, x1
    add x10, x10, #1                 // room for NUL
    ldr x11, [x0, #HB_CAP]
    cmp x10, x11
    b.ls 9f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    lsl x20, x11, #1
    cmp x20, x10
    csel x20, x20, x10, hs
    mov x0, x20
    bl SYM(arena_alloc)
    ldr x1, [x19, #HB_P]
    ldr x2, [x19, #HB_N]
    str x0, [x19, #HB_P]
    str x20, [x19, #HB_CAP]
    bl hs_copy_n
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
9:  ret

// hs_buf_put(HS_BUF *b, const uint8_t *p, uint64_t n)
.p2align 2
hs_buf_put:
    cbz x2, 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x1, x21
    bl hs_buf_ensure
    ldr x0, [x19, #HB_P]
    ldr x9, [x19, #HB_N]
    add x0, x0, x9
    mov x1, x20
    mov x2, x21
    bl hs_copy_n
    ldr x9, [x19, #HB_N]
    add x9, x9, x21
    str x9, [x19, #HB_N]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
9:  ret

// hs_buf_put_c(HS_BUF *b, const char *cstr)
.p2align 2
hs_buf_put_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl hs_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl hs_buf_put
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_buf_put_byte(HS_BUF *b, uint8_t ch)
.p2align 2
hs_buf_put_byte:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #1
    bl hs_buf_ensure
    ldr x9, [x19, #HB_P]
    ldr x10, [x19, #HB_N]
    strb w20, [x9, x10]
    add x10, x10, #1
    str x10, [x19, #HB_N]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_buf_put_u64(HS_BUF *b, uint64_t val)
.p2align 2
hs_buf_put_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..63]: 32-byte digit buffer
    mov x19, x0
    add x9, sp, #63
    mov x10, x9
    mov x11, #10
    cbnz x1, 1f
    mov w12, #'0'
    strb w12, [x10]
    sub x10, x10, #1
    b 2f
1:  cbz x1, 2f
    udiv x12, x1, x11
    msub x13, x12, x11, x1
    add w13, w13, #'0'
    strb w13, [x10]
    sub x10, x10, #1
    mov x1, x12
    b 1b
2:  add x1, x10, #1
    sub x2, x9, x10
    mov x0, x19
    bl hs_buf_put
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hs_buf_put_clean(HS_BUF *b, const uint8_t *p, uint64_t n): appends sanitize_terminal_inline(p[0..n))
.p2align 2
hs_buf_put_clean:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: STR
    mov x19, x0
    stp x1, x2, [sp, #32]
    add x0, sp, #32
    bl SYM(text_clean)
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl hs_buf_put
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_buf_finish_z(HS_BUF *b, STR *out): NUL-terminates buffer and writes STR to *out
.p2align 2
hs_buf_finish_z:
    ldp x9, x10, [x0, #HB_P]
    strb wzr, [x9, x10]
    stp x9, x10, [x1]
    ret

// hs_path_join(const uint8_t *a, uint64_t an, const uint8_t *b, uint64_t bn, STR *out):
// Joins a + "/" + b (avoiding double slash if a ends in '/'), NUL-terminated in arena.
// If an == 0 -> dup(b); if bn == 0 -> dup(a).
.p2align 2
hs_path_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // a
    mov x20, x1                     // an
    mov x21, x2                     // b
    mov x22, x3                     // bn
    mov x23, x4                     // out
    cbz x20, 1f
    cbz x22, 2f
    // Check if a ends with '/'
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    cset x24, ne                    // need_slash = (last != '/')
    add x0, x20, x24
    add x0, x0, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl hs_copy_n
    cbz x24, 3f
    mov w10, #SEP
    strb w10, [x0], #1
3:  mov x1, x21
    mov x2, x22
    bl hs_copy_n
    strb wzr, [x0]
    add x10, x20, x24
    add x10, x10, x22
    sub x0, x0, x10
    stp x0, x10, [x23]
    b 9f
1:  mov x0, x21
    mov x1, x22
    bl hs_dup_z
    stp x0, x1, [x23]
    b 9f
2:  mov x0, x19
    mov x1, x20
    bl hs_dup_z
    stp x0, x1, [x23]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hs_path_join_c(const STR *dir, const char *cstr, STR *out)
.p2align 2
hs_path_join_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x20
    bl hs_c_len
    mov x3, x0
    ldp x0, x1, [x19]
    mov x2, x20
    mov x4, x21
    bl hs_path_join
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_basename(const uint8_t *p, uint64_t n, STR *out): filename component (like Path::file_name, ignoring trailing '/')
.p2align 2
hs_basename:
    // Strip trailing '/' (unless all slashes)
1:  cbz x1, 2f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    CMP_SEP w10
    b.ne 2f
    mov x1, x9
    b 1b
2:  mov x9, x1
3:  cbz x9, 4f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    CMP_SEP w10
    b.ne 3b
    add x9, x9, #1
    add x10, x0, x9
    sub x11, x1, x9
    stp x10, x11, [x2]
    ret
4:  stp x0, x1, [x2]
    ret

// hs_dirname(const uint8_t *p, uint64_t n, STR *out): parent directory (NUL-terminated in arena), returns 1 if has parent, 0 if root/none
.p2align 2
hs_dirname:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    // Strip trailing '/'
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  // Find last '/'
    mov x9, x20
3:  cbz x9, 7f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 3b
    // Found '/' at x9
    cbnz x9, 4f
    // Root "/": if original was just "/", no parent
    cmp x20, #1
    b.eq 7f
    ADDR x0, hs_s_slash
    mov x1, #1
    bl hs_dup_z
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
4:  mov x0, x19
    mov x1, x9
    bl hs_dup_z
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
7:  stp xzr, xzr, [x21]
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_open_retry(path, flags, mode) -> fd or -errno
.p2align 2
hs_open_retry:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_fsync_retry(fd) -> 0 or -errno
.p2align 2
hs_fsync_retry:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  mov x0, x19
    bl SYM(sys_fsync)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_sync_parent_dir(const char *file_path, uint64_t len) -> 0 or -errno
.p2align 2
hs_sync_parent_dir:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: parent STR
    add x2, sp, #32
    bl hs_dirname
    cbz x0, 8f
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    mov x2, #0
    bl hs_open_retry
    tbnz x0, #63, 9f
    mov x19, x0
    bl hs_fsync_retry
    mov x9, x0
    mov x0, x19
    str x9, [sp, #32]
    bl SYM(sys_close)
    ldr x0, [sp, #32]
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_ensure_dirs(const uint8_t *dir_p, uint64_t dir_n) -> 0 or -errno (mkdir -p with mode 0755)
.p2align 2
hs_ensure_dirs:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: copy STR
    // [sp, #64..]: stat buf
    cbz x1, .hed_ok
    bl hs_dup_z
    stp x0, x1, [sp, #48]
    mov x19, x0                     // buf (mutable copy)
    mov x20, x1                     // len
    // Fast check: already exists as dir?
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    add x9, sp, #64
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq .hed_ok
    mov x0, #-E_EXIST
    b .hed_ret
1:  mov x21, #0                     // cursor
    ldrb w9, [x19]
    CMP_SEP w9
    b.ne 2f
    mov x21, #1
2:  cmp x21, x20
    b.hs .hed_last
    ldrb w9, [x19, x21]
    CMP_SEP w9
    b.ne 3f
    strb wzr, [x19, x21]
    mov x0, x19
    mov x1, #0755
    bl SYM(sys_mkdir)
    mov w9, #SEP
    strb w9, [x19, x21]
    cbz x0, 3f
    cmn x0, #E_EXIST
    b.eq 3f
    b .hed_ret
3:  add x21, x21, #1
    b 2b
.hed_last:
    mov x0, x19
    mov x1, #0755
    bl SYM(sys_mkdir)
    cbz x0, .hed_ok
    cmn x0, #E_EXIST
    b.ne .hed_ret
    // Verify it is a dir
    mov x0, x19
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, .hed_ret
    add x9, sp, #64
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq .hed_ok
    mov x0, #-E_NOTDIR
    b .hed_ret
.hed_ok:
    mov x0, #0
.hed_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// hs_read_file_all(const char *path, STR *out) -> 0 or -errno
// Reads regular file into arena (handles 0-byte files cleanly; never reads past EOF).
.p2align 2
hs_read_file_all:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // out
    stp xzr, xzr, [x19]
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl hs_open_retry
    tbnz x0, #63, .hrf_ret
    mov x20, x0                     // fd
    add x1, sp, #64
    bl SYM(sys_fstat)
    tbnz x0, #63, .hrf_close_err
    add x9, sp, #64
    ldr x21, [x9, #STAT_SIZE_OFF]   // size
    cbnz x21, 1f
    mov x0, #1
    bl SYM(arena_alloc)
    strb wzr, [x0]
    stp x0, xzr, [x19]
    mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b .hrf_ret
1:  add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // buf
    mov x23, #0                     // got
2:  cmp x23, x21
    b.hs 3f
    mov x0, x20
    add x1, x22, x23
    sub x2, x21, x23
    bl SYM(sys_read)
    cmn x0, #E_INTR
    b.eq 2b
    tbnz x0, #63, .hrf_close_err
    cbz x0, 3f
    add x23, x23, x0
    b 2b
3:  strb wzr, [x22, x23]
    mov x0, x20
    bl SYM(sys_close)
    stp x22, x23, [x19]
    mov x0, #0
    b .hrf_ret
.hrf_close_err:
    mov x24, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x24
.hrf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// hs_format_size(uint64_t bytes, STR *out): formats "N B", "X.Y KB", or "X.Y MB" (round half to even) into arena
.p2align 2
hs_format_size:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: HS_BUF
    mov x19, x0                     // bytes
    mov x20, x1                     // out
    add x0, sp, #48
    mov x1, #32
    bl hs_buf_init
    cmp x19, #1024
    b.hs 1f
    add x0, sp, #48
    mov x1, x19
    bl hs_buf_put_u64
    add x0, sp, #48
    ADDR x1, hs_t_unit_b
    mov x2, #hs_t_unit_b_len
    bl hs_buf_put
    b 8f
1:  ADDR x9, hs_const_1048576
    ldr x21, [x9]                   // 1048576
    cmp x19, x21
    b.hs 2f
    mov x21, #1024                  // denom = 1024
    ADDR x22, hs_t_unit_kb
    b 3f
2:  ADDR x22, hs_t_unit_mb
3:  // round_tenths(x19, x21):
    // q = bytes / denom, r = bytes % denom
    // r10 = r * 10; frac = r10 / denom; rem2 = (r10 % denom) * 2
    // whole = q * 10 + frac; if rem2 > denom || (rem2 == denom && (whole & 1)) whole++
    udiv x9, x19, x21               // q
    msub x10, x9, x21, x19          // r (< 1048576)
    mov x11, #10
    mul x12, x10, x11               // r * 10
    udiv x13, x12, x21              // frac (0..9)
    msub x14, x13, x21, x12         // (r * 10) % denom
    lsl x14, x14, #1                // rem2
    madd x15, x9, x11, x13          // whole = q * 10 + frac
    cmp x14, x21
    b.hi 4f
    b.lo 5f
    tbz x15, #0, 5f
4:  add x15, x15, #1
5:  // Split whole into int_part = whole / 10, dec_part = whole % 10
    udiv x21, x15, x11
    msub x19, x21, x11, x15         // dec_part in x19
    add x0, sp, #48
    mov x1, x21
    bl hs_buf_put_u64
    add x0, sp, #48
    mov w1, #'.'
    bl hs_buf_put_byte
    add x0, sp, #48
    add w1, w19, #'0'
    bl hs_buf_put_byte
    add x0, sp, #48
    mov x1, x22
    mov x2, #3                      // " KB" or " MB"
    bl hs_buf_put
8:  add x0, sp, #48
    mov x1, x20
    bl hs_buf_finish_z
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hs_utf8_chars(const uint8_t *p, uint64_t n) -> codepoint count (counts non-continuation bytes)
.p2align 2
hs_utf8_chars:
    mov x2, #0
1:  cbz x1, 2f
    ldrb w3, [x0], #1
    sub x1, x1, #1
    and w3, w3, #0xC0
    cmp w3, #0x80
    cinc x2, x2, ne
    b 1b
2:  mov x0, x2
    ret

// hs_out_pad_right(const uint8_t *p, uint64_t n, uint64_t width): outputs p[0..n) + max(0, width - chars(p)) spaces
.p2align 2
hs_out_pad_right:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl hs_utf8_chars
    subs x0, x21, x0
    b.ls 1f
    bl SYM(out_spaces)
1:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_emit_io_errno(int64_t neg_errno) -> br exit status or NOT_MINE
.p2align 2
hs_emit_io_errno:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16..31]: STR
    add x1, sp, #16
    bl SYM(error_os)
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl SYM(error_io)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #32
    ret

// hs_parse_u64_exact(const uint8_t *p, uint64_t n, uint64_t *out) -> 0 ok, -1 err
.p2align 2
hs_parse_u64_exact:
    cbz x1, 9f
    mov x3, #0
    mov x4, #10
    ADDR x9, hs_const_u64_div10
    ldr x5, [x9]
1:  cbz x1, 8f
    ldrb w6, [x0], #1
    sub x1, x1, #1
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    cmp x3, x5
    b.hi 9f
    b.lo 2f
    cmp w6, #5
    b.hi 9f
2:  madd x3, x3, x4, x6
    b 1b
8:  str x3, [x2]
    mov x0, #0
    ret
9:  mov x0, #-1
    ret

// hs_trim_ascii(const uint8_t *p, uint64_t n, STR *out)
.p2align 2
hs_trim_ascii:
    add x9, x0, x1
1:  cmp x0, x9
    b.hs 2f
    ldrb w10, [x0]
    cmp w10, #' '
    b.eq 11f
    sub w11, w10, #9
    cmp w11, #4
    b.hi 2f
11: add x0, x0, #1
    b 1b
2:  cmp x0, x9
    b.hs 3f
    sub x11, x9, #1
    ldrb w10, [x11]
    cmp w10, #' '
    b.eq 21f
    sub w12, w10, #9
    cmp w12, #4
    b.hi 3f
21: mov x9, x11
    b 2b
3:  sub x1, x9, x0
    stp x0, x1, [x2]
    ret

// ============================================================================
// Section 2: Tracker discovery & active JSONL path resolution (hs_discover)
// ============================================================================

// uint64_t jsonl_excluded(const uint8_t *p, uint64_t n): 1 if br never takes a file of that name for issues.jsonl
FN(jsonl_excluded)
    b hs_is_excluded_jsonl
END(jsonl_excluded)

// hs_is_excluded_jsonl(const uint8_t *p, uint64_t n) -> 1 if excluded, else 0
.p2align 2
hs_is_excluded_jsonl:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, hs_excluded_jsonl_tbl
1:  ldr x2, [x21], #8
    cbz x2, 8f
    mov x0, x19
    mov x1, x20
    bl hs_str_eq_c
    cbnz x0, 9f
    b 1b
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_stat_dir_follow(const char *path) -> 1 if existing dir (following symlinks), else 0
.p2align 2
hs_stat_dir_follow:
    sub sp, sp, #(16 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #16
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(16 + STAT_STRUCT)
    ret

// hs_stat_reg_follow(const char *path) -> 1 if existing regular file (following symlinks), else 0
.p2align 2
hs_stat_reg_follow:
    sub sp, sp, #(16 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #16
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(16 + STAT_STRUCT)
    ret

// hs_follow_redirect(const STR *dir, STR *out) -> 0 ok, NOT_MINE if redirect exists/complex
// If <dir>/redirect exists (regular file or symlink), returns NOT_MINE so complex redirect chains are safe; 1 if the folder may not be entered.
// Otherwise copies *dir into *out and returns 0.
.p2align 2
hs_check_no_redirect:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: redir path STR
    mov x19, x0
    mov x20, x1
    ADDR x1, hs_s_redirect
    add x2, sp, #32
    bl hs_path_join_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #48
    bl SYM(sys_statat)
    mov x9, x0
    mov x0, #1
    cmn x9, #E_ACCES
    b.eq 9f
    cmn x9, #E_NOENT
    b.ne 8f
    ldp x9, x10, [x19]
    stp x9, x10, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// hs_needs_db(HX *) -> 1 if the command takes the locks of the database, 0 if it only reads the folder of the backups
.p2align 2
hs_needs_db:
    ldr x9, [x0, #HX_CMD]
    mov x0, #1
    cmp x9, #CMD_HISTORY_RESTORE
    b.eq 1f
    cmp x9, #CMD_HISTORY_PRUNE
    b.eq 1f
    mov x0, #0
1:  ret

// hs_discover(HX *hx) -> 0 ok, NOT_MINE if unsupported env/db, or br exit status (2/7) after error
.p2align 2
hs_discover:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   cwd / cur STR
    // [sp, #80..95]:   cand STR
    // [sp, #96..111]:  tmp1 STR
    // [sp, #112..127]: tmp2 STR
    // [sp, #128..151]: JSONV (24B)
    // [sp, #152..183]: JSONV_ERR (32B) / YAML_NODE (32B)
    // [sp, #184..199]: meta_db STR
    // [sp, #200..215]: meta_jsonl STR
    // [sp, #216..223]: ykv_ptr
    // [sp, #224..]:    STAT_STRUCT
    mov x19, x0                     // hx

    // Check env overrides: if CLI --db, BEADS_DIR, BD_DB, BD_DATABASE, BEADS_DB, BEADS_CACHE_DIR are set
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .hd_other
    ADDR x0, hs_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    mov x20, x0
    bl hs_c_len
    mov x1, x0
    mov x0, x20
    add x2, sp, #80
    bl hs_trim_ascii
    ldr x9, [sp, #88]
    cbnz x9, .hd_other
1:  ADDR x0, hs_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .hd_other
2:  ADDR x0, hs_env_bd_database
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .hd_other
3:  ADDR x0, hs_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .hd_other
4:  ADDR x0, hs_env_beads_cache
    bl SYM(env_find)
    cbz x0, 5f
    ldrb w9, [x0]
    cbz w9, 5f
    mov x0, x19
    bl hs_needs_db                  // that folder is the database's alone
    cbnz x0, .hd_other

5:  // Canonicalize "." -> absolute cwd in [sp, #64..79]
    ADDR x0, hs_s_dot
    add x1, sp, #64
    bl SYM(file_canon_dir)
    tbnz x0, #63, .hd_not_mine

    // Walk up from cur looking for <cur>/.beads or <cur>/_beads (matching discover_beads_dir_with_cli)
    mov x21, #0                     // depth
.hd_walk:
    // Check <cur>/.beads is a dir (following symlinks)
    add x0, sp, #64
    ADDR x1, hs_s_beads
    add x2, sp, #80
    bl hs_path_join_c
    ldr x0, [sp, #80]
    bl hs_stat_dir_follow
    cbz x0, .hd_try_under
    // Check if <cur>/.git is a regular file (linked git worktree -> NOT_MINE)
    add x0, sp, #64
    ADDR x1, hs_s_git
    add x2, sp, #96
    bl hs_path_join_c
    ldr x0, [sp, #96]
    bl hs_stat_reg_follow
    cbnz x0, .hd_other
    b .hd_found_dir

.hd_try_under:
    add x0, sp, #64
    ADDR x1, hs_s_ubeads
    add x2, sp, #80
    bl hs_path_join_c
    ldr x0, [sp, #80]
    bl hs_stat_dir_follow
    cbnz x0, .hd_found_dir
    // Check if <cur>/.git is a regular file (worktree fallback -> NOT_MINE)
    add x0, sp, #64
    ADDR x1, hs_s_git
    add x2, sp, #96
    bl hs_path_join_c
    ldr x0, [sp, #96]
    bl hs_stat_reg_follow
    cbnz x0, .hd_other

    // Step up to parent
    cmp x21, #MAX_DEPTH
    b.hs .hd_not_init
    ldp x0, x1, [sp, #64]
    add x2, sp, #96
    bl hs_dirname
    cbz x0, .hd_not_init
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #64]
    add x21, x21, #1
    b .hd_walk

.hd_not_init:
    bl SYM(error_not_initialized)
    b .hd_ret

.hd_found_dir:
    // Reject if redirect file exists (delegate safely)
    add x0, sp, #80
    add x1, x19, #(HX_SETUP + SU_DIR)
    bl hs_check_no_redirect
    cmp x0, #1
    b.eq .hd_shut
    cbnz x0, .hd_other
    // Canonicalize beads_dir into HX_CANON_DIR
    ldr x0, [x19, #(HX_SETUP + SU_DIR)]
    add x1, x19, #HX_CANON_DIR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .hd_not_mine
    // Build HX_HIST_DIR = "<SU_DIR>/.br_history"
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_hist_dir
    add x2, x19, #HX_HIST_DIR
    bl hs_path_join_c

    // Default metadata values: database="beads.db", jsonl_export=""
    ADDR x9, hs_s_beads_db
    mov x10, #8
    stp x9, x10, [sp, #184]
    stp xzr, xzr, [sp, #200]

    // Read <SU_DIR>/metadata.json if present
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_meta_json
    add x2, sp, #96
    bl hs_path_join_c
    ldr x0, [sp, #96]
    add x1, sp, #112
    bl hs_read_file_all
    cmn x0, #E_NOENT
    b.eq .hd_read_cfg
    tbnz x0, #63, .hd_not_mine
    ldp x0, x1, [sp, #112]
    add x2, sp, #128                // JSONV
    add x3, sp, #152                // JSONV_ERR
    bl SYM(jsonv_parse)
    cbnz x0, .hd_not_mine
    ldr x9, [sp, #(128 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .hd_not_mine
    // database field
    add x0, sp, #128
    ADDR x1, hs_s_database
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 10f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 10f
    ldp x9, x10, [x0, #JV_A]
    cbz x10, 10f
    mov x0, x9
    mov x1, x10
    bl hs_dup_z
    stp x0, x1, [sp, #184]
10: // jsonl_export field
    add x0, sp, #128
    ADDR x1, hs_s_jsonl_export
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, .hd_read_cfg
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .hd_read_cfg
    ldp x9, x10, [x0, #JV_A]
    cbz x10, .hd_read_cfg
    mov x0, x9
    mov x1, x10
    bl hs_dup_z
    stp x0, x1, [sp, #200]

.hd_read_cfg:
    // The settings. What they say of the output isn't for this command
    ADDR x24, SYM(g_ctx)
    ldr x20, [x24, #CTX_OUT_LEN]
    ldr x21, [x24, #CTX_FLAGS]
    ldp x22, x23, [x24, #CTX_NOTE]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    ldr x1, [x19, #(HX_SETUP + SU_DIR)]
    bl SYM(setup_settings_of)
    str x20, [x24, #CTX_OUT_LEN]
    str x21, [x24, #CTX_FLAGS]
    stp x22, x23, [x24, #CTX_NOTE]
    cbnz x0, .hd_not_mine
    mov x0, x19
    bl hs_needs_db
    cbz x0, 11f
    add x0, sp, #96
    bl SYM(setup_db_name)
    tbnz x0, #63, .hd_not_mine
    cbz x0, 11f
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #184]
11:
    add x0, x19, #HX_LOCK_TO
    bl SYM(setup_lock_timeout)
    str x0, [x19, #HX_HAS_LOCK_TO]

.hd_paths:
    // Resolve SU_DB: if meta_db starts with '/', use directly; else <SU_DIR>/<meta_db>
    ldp x0, x1, [sp, #184]
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 13f
    stp x0, x1, [x19, #(HX_SETUP + SU_DB)]
    b 14f
13: ldp x0, x1, [x19, #(HX_SETUP + SU_DIR)]
    ldp x2, x3, [sp, #184]
    add x4, x19, #(HX_SETUP + SU_DB)
    bl hs_path_join

14: // Resolve SU_JSONL (active JSONL path):
    // Priority 1: BEADS_JSONL env (if trimmed non-empty -> raw env value!)
    ADDR x0, hs_env_beads_jsonl
    bl SYM(env_find)
    cbz x0, 15f
    mov x20, x0
    bl hs_c_len
    mov x21, x0
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl hs_trim_ascii
    ldr x9, [sp, #104]
    cbz x9, 15f
    mov x0, x20
    mov x1, x21
    bl hs_dup_z
    stp x0, x1, [x19, #(HX_SETUP + SU_JSONL)]
    b .hd_ok

15: // Priority 2: metadata.jsonl_export (if non-empty, != "issues.jsonl", and not excluded)
    ldp x20, x21, [sp, #200]
    cbz x21, 16f
    mov x0, x20
    mov x1, x21
    ADDR x2, hs_s_issues_jsonl
    bl hs_str_eq_c
    cbnz x0, 16f
    mov x0, x20
    mov x1, x21
    bl hs_is_excluded_jsonl
    cbnz x0, 16f
    ldrb w9, [x20]
    CMP_ABS x20, w9
    b.ne 155f
    stp x20, x21, [x19, #(HX_SETUP + SU_JSONL)]
    b .hd_ok
155: ldp x0, x1, [x19, #(HX_SETUP + SU_DIR)]
    mov x2, x20
    mov x3, x21
    add x4, x19, #(HX_SETUP + SU_JSONL)
    bl hs_path_join
    b .hd_ok

16: // Priority 3: <SU_DIR>/issues.jsonl if exists, else <SU_DIR>/beads.jsonl if exists, else <SU_DIR>/issues.jsonl
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_issues_jsonl
    add x2, sp, #96
    bl hs_path_join_c
    ldr x0, [sp, #96]
    add x1, sp, #224
    bl SYM(sys_stat)
    tbz x0, #63, 17f
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_beads_jsonl
    add x2, sp, #112
    bl hs_path_join_c
    ldr x0, [sp, #112]
    add x1, sp, #224
    bl SYM(sys_stat)
    tbnz x0, #63, 17f
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x19, #(HX_SETUP + SU_JSONL)]
    b .hd_ok
17: ldp x9, x10, [sp, #96]
    stp x9, x10, [x19, #(HX_SETUP + SU_JSONL)]

.hd_ok:
    mov x0, #0
    b .hd_ret
.hd_shut:                           // nothing in it can be looked at
    ADDR x0, hs_e_denied
    mov x1, #hs_e_denied_len
    bl SYM(error_io)
    b .hd_ret
.hd_other:
    // Somebody names the tracker or its database: found as for every other command, which says nothing
    ADDR x24, SYM(g_ctx)
    ldr x20, [x24, #CTX_OUT_LEN]
    ldr x21, [x24, #CTX_FLAGS]
    ldp x22, x23, [x24, #CTX_NOTE]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #216]
    bl SYM(setup_open_base)
    str x20, [x24, #CTX_OUT_LEN]
    str x21, [x24, #CTX_FLAGS]
    stp x22, x23, [x24, #CTX_NOTE]
    cbz x0, 1f
    bl SYM(setup_says_why)
    cbz x0, .hd_not_mine
    ldr x0, [sp, #216]
    bl SYM(setup_open_fault)        // the same again, with br's words
    b .hd_not_mine
1:
    ldr x20, [sp, #216]
    ldp x9, x10, [x20, #SU_DIR]
    stp x9, x10, [x19, #(HX_SETUP + SU_DIR)]
    ldp x9, x10, [x20, #SU_DB]
    stp x9, x10, [x19, #(HX_SETUP + SU_DB)]
    ldp x9, x10, [x20, #SU_JSONL]
    stp x9, x10, [x19, #(HX_SETUP + SU_JSONL)]
    ldr x0, [x19, #(HX_SETUP + SU_DIR)]
    add x1, x19, #HX_CANON_DIR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .hd_not_mine
    // `br` goes on with the folder's real path; a file inside it is named by that, too
    ldp x20, x21, [x19, #(HX_SETUP + SU_DIR)]
    ldp x9, x10, [x19, #HX_CANON_DIR]
    stp x9, x10, [x19, #(HX_SETUP + SU_DIR)]
    ldp x22, x23, [x19, #(HX_SETUP + SU_JSONL)]
    cmp x23, x21
    b.ls 12f
    ldrb w9, [x22, x21]
    CMP_SEP w9
    b.ne 12f
    mov x9, #0
11: ldrb w10, [x22, x9]
    ldrb w11, [x20, x9]
    cmp w10, w11
    b.ne 12f
    add x9, x9, #1
    cmp x9, x21
    b.lo 11b
    ldp x0, x1, [x19, #HX_CANON_DIR]
    add x2, x22, x21
    add x2, x2, #1
    sub x3, x23, x21
    sub x3, x3, #1
    add x4, x19, #(HX_SETUP + SU_JSONL)
    bl hs_path_join
    b 13f
12: ldrb w9, [x22]
    CMP_ABS x22, w9
    b.ne .hd_not_mine
13:
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_hist_dir
    add x2, x19, #HX_HIST_DIR
    bl hs_path_join_c
    add x0, x19, #HX_LOCK_TO
    bl SYM(setup_lock_timeout)
    str x0, [x19, #HX_HAS_LOCK_TO]
    b .hd_ok
.hd_not_mine:
    mov x0, #NOT_MINE
.hd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// ============================================================================
// Section 3: History dir validation, filename & sidecar parsing, scanning
// ============================================================================

// hs_validate_hist_dir(const STR *hist_dir) -> 0 (not found), 1 (valid dir), or >=2 / NOT_MINE (emitted error)
.p2align 2
hs_validate_hist_dir:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63]: HS_BUF
    // [sp, #64..79]: msg STR
    // [sp, #80..]:   STAT_STRUCT
    mov x19, x0                     // hist_dir STR*
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hvd_missing
    tbnz x0, #63, .hvd_io_err
    add x9, sp, #80
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq .hvd_is_dir
    mov x20, #0                     // 0=not dir, 1=symlink
    cmp w10, #S_IFLNK
    cset x20, eq
    add x0, sp, #32
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #32
    ADDR x1, hs_e_hdir_1
    mov x2, #hs_e_hdir_1_len
    bl hs_buf_put
    add x0, sp, #32
    ldp x1, x2, [x19]
    bl hs_buf_put
    add x0, sp, #32
    cbz x20, 1f
    ADDR x1, hs_e_hdir_sym
    mov x2, #hs_e_hdir_sym_len
    b 2f
1:  ADDR x1, hs_e_hdir_dir
    mov x2, #hs_e_hdir_dir_len
2:  bl hs_buf_put
    add x0, sp, #32
    add x1, sp, #64
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #64]
    bl SYM(error_config)
    b .hvd_ret
.hvd_io_err:
    bl hs_emit_io_errno
    b .hvd_ret
.hvd_missing:
    mov x0, #0
    b .hvd_ret
.hvd_is_dir:
    mov x0, #1
.hvd_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// hs_is_single_component(const uint8_t *p, uint64_t n) -> 1 if single normal filename, else 0
.p2align 2
hs_is_single_component:
    cbz x1, 8f
    // Reject "." and ".."
    cmp x1, #1
    b.ne 1f
    ldrb w2, [x0]
    cmp w2, #'.'
    b.eq 8f
1:  cmp x1, #2
    b.ne 2f
    ldrb w2, [x0]
    cmp w2, #'.'
    b.ne 2f
    ldrb w2, [x0, #1]
    cmp w2, #'.'
    b.eq 8f
2:  mov x2, #0
3:  cmp x2, x1
    b.hs 7f
    ldrb w3, [x0, x2]
    cbz w3, 8f
    CMP_SEP w3
    b.eq 8f
    add x2, x2, #1
    b 3b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hs_count_digits(p, n) -> leading ASCII digit count
.p2align 2
hs_count_digits:
    mov x2, #0
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    sub w3, w3, #'0'
    cmp w3, #9
    b.hi 2f
    add x2, x2, #1
    b 1b
2:  mov x0, x2
    ret

// hs_put_2d(dst, val) -> dst + 2
.p2align 2
hs_put_2d:
    mov w9, #10
    udiv w10, w1, w9
    msub w11, w10, w9, w1
    add w10, w10, #'0'
    add w11, w11, #'0'
    strb w10, [x0], #1
    strb w11, [x0], #1
    ret

// hs_put_3d(dst, val) -> dst + 3
.p2align 2
hs_put_3d:
    mov w9, #100
    udiv w10, w1, w9
    msub w1, w10, w9, w1
    add w10, w10, #'0'
    strb w10, [x0], #1
    b hs_put_2d

// hs_put_4d(dst, val) -> dst + 4
.p2align 2
hs_put_4d:
    mov w9, #1000
    udiv w10, w1, w9
    msub w1, w10, w9, w1
    add w10, w10, #'0'
    strb w10, [x0], #1
    b hs_put_3d

// hs_days_in_month(w0 = year, w1 = month) -> w0 days
.p2align 2
hs_days_in_month:
    cmp w1, #2
    b.ne 1f
    tst w0, #3
    b.ne 28f
    mov w9, #100
    udiv w10, w0, w9
    msub w11, w10, w9, w0
    cbnz w11, 29f
    mov w9, #400
    udiv w10, w0, w9
    msub w11, w10, w9, w0
    cbz w11, 29f
28: mov w0, #28
    ret
29: mov w0, #29
    ret
1:  cmp w1, #4
    b.eq 30f
    cmp w1, #6
    b.eq 30f
    cmp w1, #9
    b.eq 30f
    cmp w1, #11
    b.eq 30f
    mov w0, #31
    ret
30: mov w0, #30
    ret

// hs_parse_when(const uint8_t *rest, uint64_t len, HP *out) -> 0 ok, -1 bad
// Validates YYYYMMDD_HHMMSS[_nanos(1..9)][.digits] and fills HP_SEC, HP_NS, HP_DATE_RFC, HP_DATE_TXT.
.p2align 2
hs_parse_when:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // rest
    mov x20, x1                     // len
    mov x21, x2                     // out
    cmp x20, #15
    b.lo .hpw_bad
    // First 8 bytes must be digits
    mov x0, x19
    mov x1, #8
    bl hs_count_digits
    cmp x0, #8
    b.ne .hpw_bad
    ldrb w9, [x19, #8]
    cmp w9, #'_'
    b.ne .hpw_bad
    // Bytes 9..14 must be 6 digits
    add x0, x19, #9
    mov x1, #6
    bl hs_count_digits
    cmp x0, #6
    b.ne .hpw_bad

    // Parse optional _nanos(1..9) and optional .collision(1+)
    mov x22, #15                    // pos
    mov x23, #0                     // nanos
    cmp x22, x20
    b.hs .hpw_tail_ok
    ldrb w9, [x19, x22]
    cmp w9, #'_'
    b.ne .hpw_chk_col
    add x0, x19, #16
    sub x1, x20, #16
    bl hs_count_digits
    cbz x0, .hpw_bad
    cmp x0, #9
    b.hi .hpw_bad
    // Parse x0 digits into x23 (literal integer)
    mov x9, #0
    mov x10, #10
    mov x11, #0
1:  cmp x11, x0
    b.hs 2f
    add x12, x11, #16
    ldrb w13, [x19, x12]
    sub w13, w13, #'0'
    madd x9, x9, x10, x13
    add x11, x11, #1
    b 1b
2:  mov x23, x9
    add x22, x0, #16
.hpw_chk_col:
    cmp x22, x20
    b.hs .hpw_tail_ok
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.ne .hpw_bad
    add x22, x22, #1
    add x0, x19, x22
    sub x1, x20, x22
    bl hs_count_digits
    cbz x0, .hpw_bad
    add x22, x22, x0
    cmp x22, x20
    b.ne .hpw_bad

.hpw_tail_ok:
    // Decode year (x24), month (x25), day (x26), hour (x27), min (x28), sec (x22)
    ldrb w9, [x19, #0]
    sub w9, w9, #'0'
    mov w10, #1000
    mul w24, w9, w10
    ldrb w9, [x19, #1]
    sub w9, w9, #'0'
    mov w10, #100
    madd w24, w9, w10, w24
    ldrb w9, [x19, #2]
    sub w9, w9, #'0'
    mov w10, #10
    madd w24, w9, w10, w24
    ldrb w9, [x19, #3]
    sub w9, w9, #'0'
    add w24, w24, w9                // year

    ldrb w9, [x19, #4]
    sub w9, w9, #'0'
    ldrb w11, [x19, #5]
    sub w11, w11, #'0'
    madd w25, w9, w10, w11          // month

    ldrb w9, [x19, #6]
    sub w9, w9, #'0'
    ldrb w11, [x19, #7]
    sub w11, w11, #'0'
    madd w26, w9, w10, w11          // day

    ldrb w9, [x19, #9]
    sub w9, w9, #'0'
    ldrb w11, [x19, #10]
    sub w11, w11, #'0'
    madd w27, w9, w10, w11          // hour

    ldrb w9, [x19, #11]
    sub w9, w9, #'0'
    ldrb w11, [x19, #12]
    sub w11, w11, #'0'
    madd w28, w9, w10, w11          // minute

    ldrb w9, [x19, #13]
    sub w9, w9, #'0'
    ldrb w11, [x19, #14]
    sub w11, w11, #'0'
    madd w22, w9, w10, w11          // second

    // Validate calendar and clock ranges
    cmp w25, #1
    b.lo .hpw_bad
    cmp w25, #12
    b.hi .hpw_bad
    cmp w26, #1
    b.lo .hpw_bad
    mov w0, w24
    mov w1, w25
    bl hs_days_in_month
    cmp w26, w0
    b.hi .hpw_bad
    cmp w27, #23
    b.hi .hpw_bad
    cmp w28, #59
    b.hi .hpw_bad
    cmp w22, #59
    b.hi .hpw_bad

    // Compute signed UTC epoch seconds:
    // y = (month < 3) ? year + 399 : year + 400
    add x9, x24, #400
    add x10, x24, #399
    cmp w25, #3
    csel x9, x10, x9, lo            // y
    mov x10, #365
    mul x11, x9, x10
    lsr x12, x9, #2
    add x11, x11, x12
    mov x12, #100
    udiv x13, x9, x12
    sub x11, x11, x13
    mov x12, #400
    udiv x13, x9, x12
    add x11, x11, x13               // year_days
    // month offset: (153 * ((month + 9) % 12) + 2) / 5
    add x12, x25, #9
    cmp x12, #12
    sub x13, x12, #12
    csel x12, x13, x12, hs
    mov x13, #153
    mul x12, x12, x13
    add x12, x12, #2
    mov x13, #5
    udiv x12, x12, x13
    add x11, x11, x12
    sub x12, x26, #1
    add x11, x11, x12               // days_to(y,m,d)
    ADDR x13, hs_const_days1970
    ldr x13, [x13]
    sub x11, x11, x13               // signed days since 1970-01-01
    ADDR x13, hs_const_86400
    ldr x13, [x13]
    mul x11, x11, x13
    mov x13, #3600
    madd x11, x27, x13, x11
    mov x13, #60
    madd x11, x28, x13, x11
    add x11, x11, x22               // epoch sec (signed)
    str x11, [x21, #HP_SEC]
    str w23, [x21, #HP_NS]

    // Format date_rfc (at most 36 bytes) and date_txt (23 bytes) in one 64-byte arena block
    mov x0, #64
    bl SYM(arena_alloc)
    mov x19, x0                     // rfc start
    mov w1, w24
    bl hs_put_4d
    mov w9, #'-'
    strb w9, [x0], #1
    mov w1, w25
    bl hs_put_2d
    mov w9, #'-'
    strb w9, [x0], #1
    mov w1, w26
    bl hs_put_2d
    mov w9, #'T'
    strb w9, [x0], #1
    mov w1, w27
    bl hs_put_2d
    mov w9, #':'
    strb w9, [x0], #1
    mov w1, w28
    bl hs_put_2d
    mov w9, #':'
    strb w9, [x0], #1
    mov w1, w22
    bl hs_put_2d
    // Fractional seconds: 0 -> none; %1e6==0 -> 3d; %1e3==0 -> 6d; else -> 9d
    cbz x23, .hpw_rfc_tz
    mov w9, #'.'
    strb w9, [x0], #1
    mov x20, x0                     // cursor
    ADDR x10, hs_const_1000000
    ldr x10, [x10]
    udiv x1, x23, x10
    msub x23, x1, x10, x23          // rem_ms
    mov x0, x20
    bl hs_put_3d
    cbz x23, .hpw_rfc_tz
    mov x20, x0
    mov x10, #1000
    udiv x1, x23, x10
    msub x23, x1, x10, x23          // rem_us
    mov x0, x20
    bl hs_put_3d
    cbz x23, .hpw_rfc_tz
    mov x1, x23
    bl hs_put_3d
.hpw_rfc_tz:
    ADDR x1, hs_t_plus0000
    mov x2, #hs_t_plus0000_len
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x19
    stp x19, x9, [x21, #HP_DATE_RFC]

    // Format date_txt at rfc_start + 36: "YYYY-MM-DD HH:MM:SS UTC" (23 bytes)
    add x20, x19, #36
    mov x0, x20
    mov w1, w24
    bl hs_put_4d
    mov w9, #'-'
    strb w9, [x0], #1
    mov w1, w25
    bl hs_put_2d
    mov w9, #'-'
    strb w9, [x0], #1
    mov w1, w26
    bl hs_put_2d
    mov w9, #' '
    strb w9, [x0], #1
    mov w1, w27
    bl hs_put_2d
    mov w9, #':'
    strb w9, [x0], #1
    mov w1, w28
    bl hs_put_2d
    mov w9, #':'
    strb w9, [x0], #1
    mov w1, w22
    bl hs_put_2d
    ADDR x1, hs_t_utc
    mov x2, #hs_t_utc_len
    bl hs_copy_n
    strb wzr, [x0]
    mov x9, #23
    stp x20, x9, [x21, #HP_DATE_TXT]

    mov x0, #0
    b .hpw_ret
.hpw_bad:
    mov x0, #-1
.hpw_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hs_parse_backup_name(const uint8_t *name_p, uint64_t name_n, HP *out) -> 0 ok, -1 bad
.p2align 2
hs_parse_backup_name:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x20, #7
    b.lo 9f
    ADDR x2, hs_s_dot_jsonl
    bl hs_str_ends_c
    cbz x0, 9f
    sub x20, x20, #6                // base_len (without ".jsonl")
    mov x22, #1                     // dot index (non-greedy: leftmost valid dot wins)
1:  cmp x22, x20
    b.hs 9f
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.ne 2f
    add x0, x19, x22
    add x0, x0, #1
    sub x1, x20, x22
    sub x1, x1, #1
    mov x2, x21
    bl hs_parse_when
    cbz x0, 3f
2:  add x22, x22, #1
    b 1b
3:  stp x19, x22, [x21, #HP_STEM]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hs_is_safe_rel_path(const uint8_t *p, uint64_t n) -> 1 if safe relative path (not abs, no ".."), else 0
.p2align 2
hs_is_safe_rel_path:
    cbz x1, 7f                      // empty relative path is allowed by Path::components
    ldrb w2, [x0]
    CMP_SEP w2
    b.eq 8f
    mov x2, #0                      // start of current component
1:  cmp x2, x1
    b.hs 7f
    // Find next '/' or end
    mov x3, x2
2:  cmp x3, x1
    b.hs 3f
    ldrb w4, [x0, x3]
    CMP_SEP w4
    b.eq 3f
    add x3, x3, #1
    b 2b
3:  sub x4, x3, x2                  // comp len
    cmp x4, #2
    b.ne 4f
    ldrb w5, [x0, x2]
    cmp w5, #'.'
    b.ne 4f
    add x6, x2, #1
    ldrb w5, [x0, x6]
    cmp w5, #'.'
    b.eq 8f
4:  add x2, x3, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hs_parse_meta_json(const STR *beads_dir, const uint8_t *data_p, uint64_t data_n, HM *out) -> 0 ok, -1 err (details in HM_ERR_KIND)
.p2align 2
hs_parse_meta_json:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:   root JSONV (24B)
    // [sp, #88..119]:  JSONV_ERR (32B)
    // [sp, #120..143]: HS_BUF (24B? no, 32B -> use arena or just hs_buf on stack with bigger frame!)
    mov x19, x0                     // beads_dir STR*
    mov x20, x3                     // hm out
    // Zero HM (80 bytes)
    mov x9, #0
1:  str xzr, [x20, x9]
    add x9, x9, #8
    cmp x9, #HM_SIZE
    b.lo 1b

    mov x0, x1
    mov x1, x2
    add x2, sp, #64
    add x3, sp, #88
    bl SYM(jsonv_parse)
    cbz x0, 2f
    mov x9, #1
    str x9, [x20, #HM_ERR_KIND]
    ldp x9, x10, [sp, #(88 + JERR_MSG)]
    stp x9, x10, [x20, #HM_JERR]
    b .hpm_err

2:  ldr x9, [sp, #(64 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .hpm_schema_err

    // Validate optional "protected" (absent or JV_BOOL)
    mov x23, #0                     // flags
    add x0, sp, #64
    ADDR x1, hs_s_protected
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 3f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne .hpm_schema_err
    ldr x9, [x0, #JV_A]
    cbz x9, 3f
    orr x23, x23, #HEF_PROTECTED

3:  // Validate optional "raw_sha256" (absent, JV_NULL, or JV_STR)
    add x0, sp, #64
    ADDR x1, hs_s_raw_sha256
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 4f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 4f
    cmp x9, #JV_STR
    b.ne .hpm_schema_err

4:  // Required "target" object -> "kind" (JV_STR) and "path" (JV_STR)
    add x0, sp, #64
    ADDR x1, hs_s_target
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, .hpm_schema_err
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne .hpm_schema_err
    mov x21, x0                     // target JSONV*

    mov x0, x21
    ADDR x1, hs_s_kind
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, .hpm_schema_err
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .hpm_schema_err
    mov x22, x0                     // kind JSONV*

    mov x0, x21
    ADDR x1, hs_s_path
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, .hpm_schema_err
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .hpm_schema_err
    mov x24, x0                     // path JSONV*
    // Duplicate raw_path with NUL into HM_RAW_PATH
    ldp x0, x1, [x24, #JV_A]
    bl hs_dup_z
    stp x0, x1, [x20, #HM_RAW_PATH]

    // Check kind == "relative"
    ldp x0, x1, [x22, #JV_A]
    ADDR x2, hs_s_relative
    bl hs_str_eq_c
    cbz x0, 5f
    // Relative: check safe
    ldp x0, x1, [x20, #HM_RAW_PATH]
    bl hs_is_safe_rel_path
    cbnz x0, 45f
    mov x9, #2
    str x9, [x20, #HM_ERR_KIND]
    b .hpm_err
45: orr x23, x23, #(HEF_VERIFIED | HEF_IS_REL)
    str x23, [x20, #HM_FLAGS]
    // target_path = join(beads_dir, raw_path)
    ldp x0, x1, [x19]
    ldp x2, x3, [x20, #HM_RAW_PATH]
    add x4, x20, #HM_TARGET
    bl hs_path_join
    // target_key = "relative:" + raw_path
    ldr x9, [x20, #(HM_RAW_PATH + 8)]
    add x0, x9, #(hs_t_rel_pfx_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, hs_t_rel_pfx
    mov x2, #hs_t_rel_pfx_len
    bl hs_copy_n
    ldp x1, x2, [x20, #HM_RAW_PATH]
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x21
    stp x21, x9, [x20, #HM_TKEY]
    mov x0, #0
    b .hpm_ret

5:  // Check kind == "absolute"
    ldp x0, x1, [x22, #JV_A]
    ADDR x2, hs_s_absolute
    bl hs_str_eq_c
    cbz x0, .hpm_schema_err
    orr x23, x23, #HEF_VERIFIED
    str x23, [x20, #HM_FLAGS]
    ldp x9, x10, [x20, #HM_RAW_PATH]
    stp x9, x10, [x20, #HM_TARGET]
    // target_key = "absolute:" + raw_path
    add x0, x10, #(hs_t_abs_pfx_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, hs_t_abs_pfx
    mov x2, #hs_t_abs_pfx_len
    bl hs_copy_n
    ldp x1, x2, [x20, #HM_RAW_PATH]
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x21
    stp x21, x9, [x20, #HM_TKEY]
    mov x0, #0
    b .hpm_ret

.hpm_schema_err:
    mov x9, #3
    str x9, [x20, #HM_ERR_KIND]
.hpm_err:
    mov x0, #-1
.hpm_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// hs_entry_newer(const HE *a, const HE *b) -> 1 if a is newer than b (for newest-first sort: sec DESC, ns DESC, name DESC)
.p2align 2
hs_entry_newer:
    ldr x9, [x0, #HE_SEC]
    ldr x10, [x1, #HE_SEC]
    cmp x9, x10
    b.gt 7f
    b.lt 8f
    ldr w9, [x0, #HE_NS]
    ldr w10, [x1, #HE_NS]
    cmp w9, w10
    b.hi 7f
    b.lo 8f
    // Tiebreak: name DESC (b.name < a.name)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    // HE_NAME is at offset 0 of both a and b!
    bl SYM(k_compare)
    cmp x0, #0
    cset x0, gt
    ldp x29, x30, [sp], #16
    ret
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hs_sort_entries_newest(HE *arr, uint64_t count): insertion sort newest-first (HE_STRUCT_SZ = 144 bytes)
.p2align 2
hs_sort_entries_newest:
    cmp x1, #2
    b.lo 99f
    sub sp, sp, #(48 + HE_STRUCT_SZ)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // arr
    mov x20, x1                     // count
    mov x21, #1                     // i
1:  cmp x21, x20
    b.hs 9f
    // Copy arr[i] into key at [sp, #48]
    mov x9, #HE_STRUCT_SZ
    mul x10, x21, x9
    add x1, x19, x10
    add x0, sp, #48
    mov x2, #HE_STRUCT_SZ
    bl hs_copy_n
    mov x22, x21                    // j = i
2:  cbz x22, 3f
    sub x9, x22, #1
    mov x10, #HE_STRUCT_SZ
    mul x10, x9, x10
    add x1, x19, x10                // &arr[j-1]
    add x0, sp, #48                 // &key
    bl hs_entry_newer
    cbz x0, 3f
    // arr[j] = arr[j-1]
    mov x10, #HE_STRUCT_SZ
    mul x11, x22, x10
    add x0, x19, x11
    sub x1, x0, x10
    mov x2, #HE_STRUCT_SZ
    bl hs_copy_n
    sub x22, x22, #1
    b 2b
3:  // arr[j] = key
    mov x10, #HE_STRUCT_SZ
    mul x11, x22, x10
    add x0, x19, x11
    add x1, sp, #48
    mov x2, #HE_STRUCT_SZ
    bl hs_copy_n
    add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + HE_STRUCT_SZ)
99: ret

// hs_scan_backups(const STR *beads_dir, const STR *hist_dir, HE **out_arr, uint64_t *out_cnt)
// -> 0 ok, or br exit status / NOT_MINE on error (e.g. symlink/file hist_dir or unreadable dir)
.p2align 2
hs_scan_backups:
    sub sp, sp, #(288 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  out_arr
    // [sp, #104]: out_cnt
    // [sp, #112]: cap
    // [sp, #120]: next dirent ptr
    // [sp, #128]: end dirent ptr
    // [sp, #136]: name_len
    // [sp, #144..207]: HP (64B)
    // [sp, #208..287]: HM (80B)
    // [sp, #288..]:    STAT_STRUCT
    mov x19, x0                     // beads_dir STR*
    mov x20, x1                     // hist_dir STR*
    str x2, [sp, #96]
    str x3, [sp, #104]
    str xzr, [x2]
    str xzr, [x3]

    mov x0, x20
    bl hs_validate_hist_dir
    cbz x0, .hsb_empty              // ENOENT -> empty list
    cmp x0, #1
    b.ne .hsb_ret                   // error status or NOT_MINE

    // Open hist_dir
    ldr x0, [x20]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl hs_open_retry
    tbnz x0, #63, .hsb_open_err
    mov x21, x0                     // dir_fd

    mov x0, #DIR_BUF
    bl SYM(arena_alloc)
    mov x22, x0                     // dirent buf
    mov x9, #64
    str x9, [sp, #112]              // cap = 64
    mov x0, #(64 * HE_STRUCT_SZ)
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
    mov x24, #0                     // count

.hsb_read:
    mov x0, x21
    mov x1, x22
    mov x2, #DIR_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, .hsb_read_err
    cbz x0, .hsb_done_dir
    mov x25, x22                    // cur
    add x9, x22, x0
    str x9, [sp, #128]              // end

.hsb_ent:
    ldr x9, [sp, #128]
    cmp x25, x9
    b.hs .hsb_read
    ldrh w10, [x25, #DE_LENGTH]
    cbz w10, .hsb_read
    add x11, x25, x10
    str x11, [sp, #120]             // next
    add x26, x25, #DE_NAME          // name C-str
    mov x0, x26
    bl hs_c_len
    cmp x0, #7
    b.lo .hsb_next
    str x0, [sp, #136]              // name_len
    // Valid UTF-8?
    mov x1, x0
    mov x0, x26
    bl SYM(k_utf8)
    cbz x0, .hsb_next
    // Parse backup name
    mov x0, x26
    ldr x1, [sp, #136]
    add x2, sp, #144                // HP
    bl hs_parse_backup_name
    cbnz x0, .hsb_next
    // lstat entry via dir_fd: must be regular file (not symlink, not dir)
    mov x0, x21
    mov x1, x26
    add x2, sp, #288
    bl SYM(sys_statat)
    tbnz x0, #63, .hsb_next
    add x9, sp, #288
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .hsb_next
    ldr x27, [x9, #STAT_SIZE_OFF]   // file size

    // Grow arr if count == cap
    ldr x9, [sp, #112]
    cmp x24, x9
    b.lo 1f
    lsl x9, x9, #1
    str x9, [sp, #112]
    mov x10, #HE_STRUCT_SZ
    mul x0, x9, x10
    bl SYM(arena_alloc)
    mov x1, x23
    mov x23, x0
    mov x10, #HE_STRUCT_SZ
    mul x2, x24, x10
    bl hs_copy_n
1:  // Entry pointer x28 = &arr[count]
    mov x9, #HE_STRUCT_SZ
    mul x10, x24, x9
    add x28, x23, x10
    // Copy name (NUL-terminated)
    mov x0, x26
    ldr x1, [sp, #136]
    bl hs_dup_z
    stp x0, x1, [x28, #HE_NAME]
    // Build full_path = hist_dir + "/" + name
    ldp x0, x1, [x20]
    ldp x2, x3, [x28, #HE_NAME]
    add x4, x28, #HE_FULL_PATH
    bl hs_path_join
    // Copy timestamp fields & size from HP
    ldp x9, x10, [sp, #(144 + HP_DATE_RFC)]
    stp x9, x10, [x28, #HE_DATE_RFC]
    ldp x9, x10, [sp, #(144 + HP_DATE_TXT)]
    stp x9, x10, [x28, #HE_DATE_TXT]
    ldr x9, [sp, #(144 + HP_SEC)]
    str x9, [x28, #HE_SEC]
    ldr w9, [sp, #(144 + HP_NS)]
    str w9, [x28, #HE_NS]
    str x27, [x28, #HE_FSIZE]
    str xzr, [x28, #HE_META_SIZE]
    str wzr, [x28, #HE_FLAGS]
    stp xzr, xzr, [x28, #HE_RAW_PATH]

    // Build sidecar name "<name>.meta.json" and lstat via dir_fd
    ldp x25, x26, [x28, #HE_NAME]
    add x0, x26, #11
    bl SYM(arena_alloc)
    mov x27, x0                     // meta_fname
    mov x1, x25
    mov x2, x26
    bl hs_copy_n
    ADDR x1, hs_s_dot_meta
    mov x2, #10
    bl hs_copy_n
    strb wzr, [x0]
    mov x0, x21
    mov x1, x27
    add x2, sp, #288
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hsb_legacy_meta
    tbnz x0, #63, .hsb_invalid_meta
    add x9, sp, #288
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .hsb_invalid_meta
    ldr x25, [x9, #STAT_SIZE_OFF]   // sidecar size
    // Build full sidecar path and read
    ldp x0, x1, [x20]
    mov x2, x27
    add x3, x26, #10
    add x4, sp, #208                // reuse HM slot temporarily for path STR
    bl hs_path_join
    ldr x0, [sp, #208]
    add x1, sp, #224                // file data STR
    bl hs_read_file_all
    tbnz x0, #63, .hsb_invalid_meta
    // Parse sidecar JSON into HM at [sp, #208]
    ldp x1, x2, [sp, #224]
    mov x0, x19                     // beads_dir
    add x3, sp, #208                // HM (overwrite temp path STR safely since we copied data ptr/len)
    bl hs_parse_meta_json
    cbnz x0, .hsb_invalid_meta
    // Valid verified sidecar!
    ldp x9, x10, [sp, #(208 + HM_TARGET)]
    stp x9, x10, [x28, #HE_TARGET]
    ldp x9, x10, [sp, #(208 + HM_TKEY)]
    stp x9, x10, [x28, #HE_TKEY]
    ldp x9, x10, [sp, #(208 + HM_RAW_PATH)]
    stp x9, x10, [x28, #HE_RAW_PATH]
    ldr x9, [sp, #(208 + HM_FLAGS)]
    str w9, [x28, #HE_FLAGS]
    str x25, [x28, #HE_META_SIZE]
    b .hsb_keep

.hsb_legacy_meta:
    // No sidecar: raw = "<stem>.jsonl", target = beads_dir + "/" + raw, key = "relative:" + raw, flags = HEF_IS_REL
    ldp x25, x26, [sp, #(144 + HP_STEM)]
    add x0, x26, #7
    bl SYM(arena_alloc)
    mov x27, x0                     // raw = "<stem>.jsonl"
    mov x1, x25
    mov x2, x26
    bl hs_copy_n
    ADDR x1, hs_s_dot_jsonl
    mov x2, #6
    bl hs_copy_n
    strb wzr, [x0]
    add x26, x26, #6                // raw_len
    stp x27, x26, [x28, #HE_RAW_PATH]
    ldp x0, x1, [x19]
    mov x2, x27
    mov x3, x26
    add x4, x28, #HE_TARGET
    bl hs_path_join
    // key = "relative:" + raw
    add x0, x26, #(hs_t_rel_pfx_len + 1)
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x1, hs_t_rel_pfx
    mov x2, #hs_t_rel_pfx_len
    bl hs_copy_n
    mov x1, x27
    mov x2, x26
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x25
    stp x25, x9, [x28, #HE_TKEY]
    mov w9, #HEF_IS_REL
    str w9, [x28, #HE_FLAGS]
    b .hsb_keep

.hsb_invalid_meta:
    // target = "<invalid metadata: NAME>", key = "invalid-metadata:NAME", flags = 0
    ldp x25, x26, [x28, #HE_NAME]
    add x0, x26, #(hs_t_inv_pfx_len + 2)
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x1, hs_t_inv_pfx
    mov x2, #hs_t_inv_pfx_len
    bl hs_copy_n
    mov x1, x25
    mov x2, x26
    bl hs_copy_n
    mov w9, #'>'
    strb w9, [x0], #1
    strb wzr, [x0]
    sub x9, x0, x27
    stp x27, x9, [x28, #HE_TARGET]
    add x0, x26, #(hs_t_inv_key_len + 1)
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x1, hs_t_inv_key
    mov x2, #hs_t_inv_key_len
    bl hs_copy_n
    mov x1, x25
    mov x2, x26
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x27
    stp x27, x9, [x28, #HE_TKEY]

.hsb_keep:
    add x24, x24, #1
.hsb_next:
    ldr x25, [sp, #120]
    b .hsb_ent

.hsb_done_dir:
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x23
    mov x1, x24
    bl hs_sort_entries_newest
    ldr x9, [sp, #96]
    str x23, [x9]
    ldr x9, [sp, #104]
    str x24, [x9]
.hsb_empty:
    mov x0, #0
    b .hsb_ret
.hsb_read_err:
    mov x25, x0
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x25
.hsb_open_err:
    bl hs_emit_io_errno
.hsb_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(288 + STAT_STRUCT)
    ret

// hs_path_within(const STR *path, const STR *dir) -> 1 if path == dir or path starts with dir + "/", else 0
.p2align 2
hs_path_within:
    ldp x2, x3, [x0]                // p, pn
    ldp x4, x5, [x1]                // d, dn
    // Strip trailing '/' from d (unless "/")
1:  cmp x5, #1
    b.ls 2f
    sub x9, x5, #1
    ldrb w10, [x4, x9]
    CMP_SEP w10
    b.ne 2f
    mov x5, x9
    b 1b
2:  cmp x3, x5
    b.lo 8f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    mov x20, x3
    mov x21, x5
    mov x0, x2
    mov x1, x4
    mov x2, x5
    bl SYM(k_equal)
    cbz x0, 7f
    cmp x20, x21
    b.eq 6f
    // If d == "/", any absolute path is within it
    cmp x21, #1
    b.ne 5f
    ldrb w9, [x19]
    CMP_ABS x19, w9
    b.eq 6f
5:  ldrb w9, [x19, x21]
    CMP_SEP w9
    cset x0, eq
    b 7f
6:  mov x0, #1
7:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
8:  mov x0, #0
    ret

// hs_has_git_comp(const uint8_t *p, uint64_t n) -> 1 if any path component is ".git", else 0
.p2align 2
hs_has_git_comp:
    mov x2, #0
1:  cmp x2, x1
    b.hs 8f
    mov x3, x2
2:  cmp x3, x1
    b.hs 3f
    ldrb w4, [x0, x3]
    CMP_SEP w4
    b.eq 3f
    add x3, x3, #1
    b 2b
3:  sub x4, x3, x2
    cmp x4, #4
    b.ne 4f
    ldrb w5, [x0, x2]
    cmp w5, #'.'
    b.ne 4f
    add x6, x2, #1
    ldrb w5, [x0, x6]
    cmp w5, #'g'
    b.ne 4f
    add x6, x2, #2
    ldrb w5, [x0, x6]
    cmp w5, #'i'
    b.ne 4f
    add x6, x2, #3
    ldrb w5, [x0, x6]
    cmp w5, #'t'
    b.eq 7f
4:  add x2, x3, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hs_buf_put_ext_desc(HS_BUF *b, const uint8_t *p, uint64_t n): appends "<external-path sha256=<hex64>>"
.p2align 2
hs_buf_put_ext_desc:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..63]: sha256 raw (32B)
    // [sp, #64..127]: hex64 (64B)
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #32
    bl SYM(sha256)
    add x0, sp, #32
    add x1, sp, #64
    bl SYM(hex32)
    mov x0, x19
    ADDR x1, hs_e_ext_desc1
    mov x2, #hs_e_ext_desc1_len
    bl hs_buf_put
    mov x0, x19
    add x1, sp, #64
    mov x2, #64
    bl hs_buf_put
    mov x0, x19
    ADDR x1, hs_e_ext_desc2
    mov x2, #hs_e_ext_desc2_len
    bl hs_buf_put
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// path_lexical(const STR *in, STR *out): lexically normalizes '.' and '..' in absolute paths (NUL-terminated in arena).
// 0, or 1 if a '..' stood above the root (`br` then takes the path as it is)
FN(path_lexical)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]: HS_BUF (32B)
    stp x25, x26, [sp, #96]
    mov x25, #0
    ldp x19, x20, [x0]              // in_p, in_n
    mov x21, x1                     // out STR*
    cbz x20, 8f
    ldrb w9, [x19]
    CMP_ABS x19, w9
    b.ne 8f

    // Allocate segment stack: (in_n/2 + 2) * 16 bytes
    lsr x0, x20, #1
    add x0, x0, #2
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // segs STR[]
    mov x23, #0                     // nsegs
    mov x24, #0                     // i = 0

1:  cmp x24, x20
    b.hs 4f
    // Skip leading '/'
    ldrb w9, [x19, x24]
    CMP_SEP w9
    b.ne 2f
    add x24, x24, #1
    b 1b
2:  mov x10, x24                    // seg start
3:  cmp x24, x20
    b.hs 31f
    ldrb w9, [x19, x24]
    CMP_SEP w9
    b.eq 31f
    add x24, x24, #1
    b 3b
31: sub x11, x24, x10               // seg len
    cbz x11, 1b
    // Check "."
    cmp x11, #1
    b.ne 32f
    ldrb w9, [x19, x10]
    cmp w9, #'.'
    b.eq 1b
32: // Check ".."
    cmp x11, #2
    b.ne 33f
    ldrb w9, [x19, x10]
    cmp w9, #'.'
    b.ne 33f
    add x12, x10, #1
    ldrb w9, [x19, x12]
    cmp w9, #'.'
    b.ne 33f
    cbnz x23, 325f
    mov x25, #1
    b 1b
325: sub x23, x23, #1
    b 1b
33: // Push (in_p + x10, x11)
    add x12, x19, x10
    add x13, x22, x23, lsl #4
    stp x12, x11, [x13]
    add x23, x23, #1
    b 1b

4:  // Rebuild "/" or "/seg0/seg1..."
    add x0, sp, #64
    add x1, x20, #2
    bl hs_buf_init
    cbnz x23, 5f
    add x0, sp, #64
    mov w1, #SEP
    bl hs_buf_put_byte
    b 7f
5:  mov x24, #0
6:  cmp x24, x23
    b.hs 7f
    add x0, sp, #64
    mov w1, #SEP
    bl hs_buf_put_byte
    add x9, x22, x24, lsl #4
    add x0, sp, #64
    ldp x1, x2, [x9]
    bl hs_buf_put
    add x24, x24, #1
    b 6b
7:  add x0, sp, #64
    mov x1, x21
    bl hs_buf_finish_z
    b 9f

8:  mov x0, x19
    mov x1, x20
    bl hs_dup_z
    stp x0, x1, [x21]
9:  mov x0, x25
    ldp x25, x26, [sp, #96]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(path_lexical)

// hs_canon_file_or_self(const STR *path, STR *out): lexically normalizes and canonicalizes (dir or parent+base), alias-safe
.p2align 2
hs_canon_file_or_self:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]:  norm STR
    // [sp, #48..63]:  parent STR
    // [sp, #64..79]:  base STR
    // [sp, #80..95]:  cparent STR
    // [sp, #96..111]: tmp STR
    mov x20, x1                     // out STR*
    add x1, sp, #32
    bl SYM(path_lexical)
    // If norm itself is a dir, file_canon_dir succeeds into tmp
    ldr x0, [sp, #32]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, 1f
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x20]
    b 9f
1:  // Otherwise canonicalize parent dir and join basename
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl hs_dirname
    cbz x0, 8f
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    ldp x0, x1, [sp, #32]
    add x2, sp, #64
    bl hs_basename
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [sp, #64]
    mov x4, x20
    bl hs_path_join
    b 9f
8:  ldp x9, x10, [sp, #32]
    stp x9, x10, [x20]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// hs_is_allowed_sync_name(const uint8_t *base_p, uint64_t base_n) -> 1 if allowed in .beads, else 0
.p2align 2
hs_is_allowed_sync_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    // Check exact matches
    ADDR x21, hs_allowed_exact_tbl
1:  ldr x2, [x21], #8
    cbz x2, 2f
    mov x0, x19
    mov x1, x20
    bl hs_str_eq_c
    cbnz x0, 9f
    b 1b
2:  // Check extensions
    ADDR x21, hs_allowed_ext_tbl
3:  ldr x2, [x21], #8
    cbz x2, 4f
    mov x0, x19
    mov x1, x20
    bl hs_str_ends_c
    cbnz x0, 9f
    b 3b
4:  // Check pid-scoped *.jsonl.<digits>.tmp
    mov x0, x19
    mov x1, x20
    ADDR x2, hs_s_dot_tmp
    bl hs_str_ends_c
    cbz x0, 8f
    // Find ".jsonl." before digits
    sub x21, x20, #4                // end before ".tmp"
    mov x9, x21
5:  cbz x9, 8f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #9
    b.ls 5b
    cmp w10, #'.'
    b.ne 8f
    // Need at least 1 digit: x9 + 1 < x21
    add x10, x9, #1
    cmp x10, x21
    b.hs 8f
    // Prefix [0..x9) must end with ".jsonl" and have non-empty base (x9 > 6)
    cmp x9, #7
    b.lo 8f
    mov x0, x19
    mov x1, x9
    ADDR x2, hs_s_dot_jsonl
    bl hs_str_ends_c
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_validate_target_path(HX *hx, const STR *target_path, uint64_t is_rel, const STR *raw_path)
// Validates target path per validate_sync_path_with_external(target, beads_dir, true).
// Returns 0 ok, or br exit status / NOT_MINE after emitting error.
.p2align 2
hs_validate_target_path:
    sub sp, sp, #(176 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]:   HS_BUF
    // [sp, #96..111]:  msg / tmp1 STR
    // [sp, #112..127]: cur_anc STR
    // [sp, #128..143]: canon_tgt STR
    // [sp, #144..159]: base STR
    // [sp, #160..175]: link_buf STR
    // [sp, #176..]:    STAT_STRUCT
    mov x19, x0                     // hx
    mov x20, x1                     // target_path STR*
    mov x21, x2                     // is_rel
    mov x22, x3                     // raw_path STR*

    // Determine is_internal: target_path within SU_DIR or HX_CANON_DIR
    mov x0, x20
    add x1, x19, #(HX_SETUP + SU_DIR)
    bl hs_path_within
    cbnz x0, 1f
    mov x0, x20
    add x1, x19, #HX_CANON_DIR
    bl hs_path_within
1:  mov x23, x0                     // is_internal

    // CRITICAL: Check .git component
    ldp x0, x1, [x20]
    bl hs_has_git_comp
    cbz x0, 2f
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    cbz x23, 15f
    add x0, sp, #64
    ADDR x1, hs_e_path_1
    mov x2, #hs_e_path_1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_path_git
    mov x2, #hs_e_path_git_len
    bl hs_buf_put
    b .hvt_emit_cfg
15: add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put_ext_desc
    add x0, sp, #64
    ADDR x1, hs_e_ext_git
    mov x2, #hs_e_ext_git_len
    bl hs_buf_put
    b .hvt_emit_cfg

2:  cbz x23, .hvt_external

    // ---- Internal path validation ----
    // Check each existing ancestor (and target itself) under beads_dir for symlink escape!
    // Walk slashes inside target_path starting past beads_dir length
    ldp x9, x10, [x20]              // t_p, t_n
    ldr x24, [x19, #(HX_SETUP + SU_DIR + 8)] // start index = len(SU_DIR)
    cmp x24, x10
    b.hs .hvt_chk_self
.hvt_anc_loop:
    ldp x9, x10, [x20]
    // Skip '/'
    cmp x24, x10
    b.hs .hvt_chk_self
    ldrb w11, [x9, x24]
    CMP_SEP w11
    b.ne 21f
    add x24, x24, #1
21: // Advance to next '/' or end
    cmp x24, x10
    b.hs .hvt_chk_self
22: cmp x24, x10
    b.hs 23f
    ldrb w11, [x9, x24]
    CMP_SEP w11
    b.eq 23f
    add x24, x24, #1
    b 22b
23: // Prefix [0..x24) is an ancestor (or self when x24 == x10)
    mov x0, x9
    mov x1, x24
    bl hs_dup_z
    stp x0, x1, [sp, #112]          // cur_anc
    mov x0, #AT_FDCWD
    ldr x1, [sp, #112]
    add x2, sp, #176
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hvt_chk_self              // does not exist from here down
    tbnz x0, #63, .hvt_chk_self
    add x9, sp, #176
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne .hvt_anc_loop
    // cur_anc IS a symlink! Canonicalize where it points and check if inside HX_CANON_DIR
    // If cur_anc is a dir symlink -> file_canon_dir(cur_anc) succeeds
    ldr x0, [sp, #112]
    add x1, sp, #128
    bl SYM(file_canon_dir)
    cbz x0, 24f
    // Otherwise readlink and resolve against parent of cur_anc
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [sp, #160]
    mov x1, x0
    ldr x0, [sp, #112]
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .hvt_anc_loop
    ldr x9, [sp, #160]
    strb wzr, [x9, x0]
    str x0, [sp, #168]
    ldrb w10, [x9]
    CMP_ABS x9, w10
    b.eq 235f
    // Relative symlink: join parent(cur_anc) + link_target
    ldp x0, x1, [sp, #112]
    add x2, sp, #96
    bl hs_dirname
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #160]
    add x4, sp, #128
    bl hs_path_join
    add x0, sp, #128
    add x1, sp, #128
    bl hs_canon_file_or_self
    b 24f
235: add x0, sp, #160
    add x1, sp, #128
    bl hs_canon_file_or_self
24: // Check if canon_tgt is within HX_CANON_DIR
    add x0, sp, #128
    add x1, x19, #HX_CANON_DIR
    bl hs_path_within
    cbnz x0, .hvt_anc_loop
    // Symlink escape! Emit: Symlink '<cur_anc>' points outside beads directory to '<canon_tgt>'
    add x0, sp, #64
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_sym_esc1
    mov x2, #hs_e_sym_esc1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [sp, #112]
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_sym_esc2
    mov x2, #hs_e_sym_esc2_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [sp, #128]
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_squote
    mov x2, #1
    bl hs_buf_put
    b .hvt_emit_cfg

.hvt_chk_self:
    // If target_path exists (via stat or lstat): must be regular non-symlink file!
    mov x0, #AT_FDCWD
    ldr x1, [x20]
    add x2, sp, #176
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hvt_chk_ext
    tbnz x0, #63, .hvt_chk_ext
    add x9, sp, #176
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq .hvt_chk_ext
    cmp w10, #S_IFLNK               // a link that leads nowhere is no file at all for br: it isn't there
    b.ne 41f
    ldr x0, [x20]
    add x1, sp, #176
    bl SYM(sys_stat)
    tbnz x0, #63, .hvt_chk_ext
41: // NonRegularFile (including symlink pointing inside .beads, or dir!)
    add x0, sp, #64
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_path_1
    mov x2, #hs_e_path_1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_hbak_reg
    mov x2, #hs_e_hbak_reg_len
    bl hs_buf_put
    b .hvt_emit_cfg

.hvt_chk_ext:
    ldp x0, x1, [x20]
    add x2, sp, #144
    bl hs_basename
    ldp x0, x1, [sp, #144]
    bl hs_is_allowed_sync_name
    cbnz x0, .hvt_ok
    mov x0, #NOT_MINE               // rare disallowed extension error message
    b .hvt_ret

.hvt_external:
    // External path validation (allow_external = true):
    // 1. Must end with .jsonl (or pid temp)
    ldp x0, x1, [x20]
    add x2, sp, #144
    bl hs_basename
    ldp x0, x1, [sp, #144]
    ADDR x2, hs_s_dot_jsonl
    bl hs_str_ends_c
    cbnz x0, 31f
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put_ext_desc
    add x0, sp, #64
    ADDR x1, hs_e_ext_jsonl
    mov x2, #hs_e_ext_jsonl_len
    bl hs_buf_put
    b .hvt_emit_cfg
31: // 2. Must not contain ".." component
    ldp x0, x1, [x20]
    // Check components for ".."
    mov x9, #0
32: cmp x9, x1
    b.hs 35f
    mov x10, x9
33: cmp x10, x1
    b.hs 34f
    ldrb w11, [x0, x10]
    CMP_SEP w11
    b.eq 34f
    add x10, x10, #1
    b 33b
34: sub x11, x10, x9
    cmp x11, #2
    b.ne 345f
    ldrb w12, [x0, x9]
    cmp w12, #'.'
    b.ne 345f
    add x13, x9, #1
    ldrb w12, [x0, x13]
    cmp w12, #'.'
    b.ne 345f
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put_ext_desc
    add x0, sp, #64
    ADDR x1, hs_e_ext_trav
    mov x2, #hs_e_ext_trav_len
    bl hs_buf_put
    b .hvt_emit_cfg
345: add x9, x10, #1
    b 32b
35: // 3. If exists via lstat: must not be symlink, must be regular file
    mov x0, #AT_FDCWD
    ldr x1, [x20]
    add x2, sp, #176
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hvt_ok
    tbnz x0, #63, .hvt_ok
    add x9, sp, #176
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq .hvt_ok
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put_ext_desc
    add x0, sp, #64
    cmp w10, #S_IFLNK
    b.ne 36f
    ADDR x1, hs_e_ext_sym
    mov x2, #hs_e_ext_sym_len
    b 37f
36: ADDR x1, hs_e_ext_reg
    mov x2, #hs_e_ext_reg_len
37: bl hs_buf_put
    b .hvt_emit_cfg

.hvt_emit_cfg:
    add x0, sp, #64
    add x1, sp, #96
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .hvt_ret

.hvt_ok:
    mov x0, #0
.hvt_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT)
    ret

// hs_load_verified_backup(HX *hx, const uint8_t *fname_p, uint64_t fname_n, STR *bak_path_out, HM *hm_out)
// Exact validation order of beads_rust diff_backup / restore_backup -> 0 ok, or br exit status / NOT_MINE.
.p2align 2
hs_load_verified_backup:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]:   HS_BUF (32B)
    // [sp, #96..111]:  msg / meta_path STR
    // [sp, #112..127]: meta_data STR
    // [sp, #128..143]: canon_target STR
    // [sp, #144..159]: canon_active STR
    // [sp, #160..223]: HP (64B)
    // [sp, #224..239]: tmp STR
    // [sp, #240..]:    STAT_STRUCT
    mov x19, x0                     // hx
    mov x20, x1                     // fname_p
    mov x21, x2                     // fname_n
    mov x22, x3                     // bak_path_out STR*
    mov x23, x4                     // hm_out HM*

    // 1. validated_backup_filename: single normal component
    mov x0, x20
    mov x1, x21
    bl hs_is_single_component
    cbnz x0, 1f
.hlv_bad_fmt:
    add x0, sp, #64
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_bad_fmt
    mov x2, #hs_e_bad_fmt_len
    bl hs_buf_put
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl hs_buf_put_clean
    b .hlv_emit_cfg

1:  // 2. Build bak_path = hist_dir + "/" + fname; ensure_regular_backup_file
    ldp x0, x1, [x19, #HX_HIST_DIR]
    mov x2, x20
    mov x3, x21
    mov x4, x22
    bl hs_path_join
    mov x0, #AT_FDCWD
    ldr x1, [x22]
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 12f
    add x0, sp, #64
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_not_found
    mov x2, #hs_e_not_found_len
    bl hs_buf_put
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl hs_buf_put_clean
    b .hlv_emit_cfg
12: tbnz x0, #63, .hlv_io_err
    add x9, sp, #240
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 2f
    mov x24, #0
    cmp w10, #S_IFLNK
    cset x24, eq
    add x0, sp, #64
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_hbak_1
    mov x2, #hs_e_hbak_1_len
    bl hs_buf_put
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl hs_buf_put_clean
    add x0, sp, #64
    cbz x24, 13f
    ADDR x1, hs_e_hdir_sym
    mov x2, #hs_e_hdir_sym_len
    b 14f
13: ADDR x1, hs_e_hbak_reg
    mov x2, #hs_e_hbak_reg_len
14: bl hs_buf_put
    b .hlv_emit_cfg

2:  // 3. parse_backup_name
    mov x0, x20
    mov x1, x21
    add x2, sp, #160
    bl hs_parse_backup_name
    cbnz x0, .hlv_bad_fmt

    // 4. Build meta_path = bak_path + ".meta.json" and check lstat
    ldp x9, x10, [x22]
    add x0, x10, #11
    bl SYM(arena_alloc)
    mov x24, x0
    ldp x1, x2, [x22]
    bl hs_copy_n
    ADDR x1, hs_s_dot_meta
    mov x2, #10
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x24
    stp x24, x9, [sp, #96]          // meta_path STR

    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 22f
    // Missing metadata sidecar
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_hbak_1
    mov x2, #hs_e_hbak_1_len
    bl hs_buf_put
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_hbak_nometa
    mov x2, #hs_e_hbak_nometa_len
    bl hs_buf_put
    b .hlv_emit_cfg
22: tbnz x0, #63, .hlv_io_err
    add x9, sp, #240
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 3f
    mov x24, #0
    cmp w10, #S_IFLNK
    cset x24, eq
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_hmeta_1
    mov x2, #hs_e_hmeta_1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [sp, #96]
    bl hs_buf_put
    add x0, sp, #64
    cbz x24, 23f
    ADDR x1, hs_e_hdir_sym
    mov x2, #hs_e_hdir_sym_len
    b 24f
23: ADDR x1, hs_e_hbak_reg
    mov x2, #hs_e_hbak_reg_len
24: bl hs_buf_put
    b .hlv_emit_cfg

3:  // 5. Read and parse sidecar metadata
    ldr x0, [sp, #96]
    add x1, sp, #112
    bl hs_read_file_all
    tbnz x0, #63, .hlv_io_err
    add x0, x19, #(HX_SETUP + SU_DIR)
    ldp x1, x2, [sp, #112]
    mov x3, x23                     // hm_out
    bl hs_parse_meta_json
    cbz x0, 4f
    ldr x9, [x23, #HM_ERR_KIND]
    cmp x9, #1
    b.eq 31f
    cmp x9, #2
    b.eq 32f
    // Schema mismatch (rare serde wording) -> NOT_MINE
    mov x0, #NOT_MINE
    b .hlv_ret
31: // JSON syntax error: "Failed to parse history backup metadata '<meta_path>': <jerr>"
    add x0, sp, #64
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_meta_parse1
    mov x2, #hs_e_meta_parse1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [sp, #96]
    bl hs_buf_put
    add x0, sp, #64
    ADDR x1, hs_e_meta_parse2
    mov x2, #hs_e_meta_parse2_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x23, #HM_JERR]
    bl hs_buf_put
    b .hlv_emit_cfg
32: // Invalid relative target path
    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_bad_rel
    mov x2, #hs_e_bad_rel_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x23, #HM_RAW_PATH]
    bl hs_buf_put
    b .hlv_emit_cfg

4:  // 6. validate_sync_path_with_external(&target_path, &beads_dir, true)
    mov x0, x19
    add x1, x23, #HM_TARGET
    ldr x2, [x23, #HM_FLAGS]
    and x2, x2, #HEF_IS_REL
    add x3, x23, #HM_RAW_PATH
    bl hs_validate_target_path
    cbnz x0, .hlv_ret

    // 7. If target is external (!within SU_DIR && !within HX_CANON_DIR), must match active_jsonl_path
    add x0, x23, #HM_TARGET
    add x1, x19, #(HX_SETUP + SU_DIR)
    bl hs_path_within
    cbnz x0, .hlv_ok
    add x0, x23, #HM_TARGET
    add x1, x19, #HX_CANON_DIR
    bl hs_path_within
    cbnz x0, .hlv_ok
    // Canonicalize target and active JSONL and compare
    add x0, x23, #HM_TARGET
    add x1, sp, #128
    bl hs_canon_file_or_self
    add x0, x19, #(HX_SETUP + SU_JSONL)
    add x1, sp, #144
    bl hs_canon_file_or_self
    ldp x9, x10, [sp, #128]
    ldp x11, x12, [sp, #144]
    cmp x10, x12
    b.ne 41f
    mov x0, x9
    mov x1, x11
    mov x2, x10
    bl SYM(k_equal)
    cbnz x0, .hlv_ok
41: // External target mismatch
    add x0, sp, #64
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_e_ext_mis1
    mov x2, #hs_e_ext_mis1_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x23, #HM_TARGET]
    bl hs_buf_put_clean
    add x0, sp, #64
    ADDR x1, hs_e_ext_mis2
    mov x2, #hs_e_ext_mis2_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x19, #(HX_SETUP + SU_JSONL)]
    bl hs_buf_put_clean
    add x0, sp, #64
    ADDR x1, hs_e_squote
    mov x2, #1
    bl hs_buf_put
    b .hlv_emit_cfg

.hlv_io_err:
    bl hs_emit_io_errno
    b .hlv_ret
.hlv_emit_cfg:
    add x0, sp, #64
    add x1, sp, #224
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #224]
    bl SYM(error_config)
    b .hlv_ret
.hlv_ok:
    mov x0, #0
.hlv_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// ============================================================================
// Section 4: `history` / `history list`
// ============================================================================

// hs_cmd_list(HX *hx) -> exit status or NOT_MINE
.p2align 2
hs_cmd_list:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]:       arr HE*
    // [sp, #72]:       count u64
    // [sp, #80..95]:   size STR
    // [sp, #96..111]:  clean1 STR
    // [sp, #112..127]: clean2 STR
    // [sp, #128]:      table ptr
    mov x19, x0                     // hx

    add x0, x19, #(HX_SETUP + SU_DIR)
    add x1, x19, #HX_HIST_DIR
    add x2, sp, #64
    add x3, sp, #72
    bl hs_scan_backups
    cbnz x0, .hl_ret

    ldr x20, [sp, #64]              // arr
    ldr x21, [sp, #72]              // count
    ldr x22, [x19, #HX_MODE]

    // ---- JSON / TOON ----
    cmp x22, #HMODE_JSON
    b.ne .hl_not_json
    HS_OUT hs_l_j_dir
    ldp x0, x1, [x19, #HX_HIST_DIR]
    bl SYM(out_quoted)
    HS_OUT hs_l_j_cnt
    mov x0, x21
    bl SYM(out_u64)
    HS_OUT hs_l_j_baks
    mov x23, #0
1:  cmp x23, x21
    b.hs 2f
    cbz x23, 11f
    HS_OUT hs_t_comma
11: mov x9, #HE_STRUCT_SZ
    mul x10, x23, x9
    add x24, x20, x10               // entry
    HS_OUT hs_l_j_fn
    ldp x0, x1, [x24, #HE_NAME]
    bl SYM(out_quoted)
    HS_OUT hs_l_j_tgt
    ldp x0, x1, [x24, #HE_TARGET]
    bl SYM(out_quoted)
    HS_OUT hs_l_j_sb
    ldr x0, [x24, #HE_FSIZE]
    bl SYM(out_u64)
    HS_OUT hs_l_j_sz
    ldr x0, [x24, #HE_FSIZE]
    add x1, sp, #80
    bl hs_format_size
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    HS_OUT hs_l_j_ts
    ldp x0, x1, [x24, #HE_DATE_RFC]
    bl SYM(out_quoted)
    HS_OUT hs_l_j_obj_end
    add x23, x23, #1
    b 1b
2:  HS_OUT hs_l_j_end
    mov x0, #0
    b .hl_ret

.hl_not_json:
    cmp x22, #HMODE_QUIET
    b.eq .hl_ok

    // ---- Rich TTY ----
    cmp x22, #HMODE_PLAIN
    b.eq .hl_plain
    cbnz x21, .hl_rich_table
    // Empty rich panel
    mov x0, #ST_NONE
    ADDR x1, hs_l_no_bak_rich
    mov x2, #hs_l_no_bak_rich_len
    bl SYM(txt_of)
    mov x23, x0                     // body
    mov x0, #ST_BOLD
    ADDR x1, hs_l_title
    mov x2, #hs_l_title_len
    bl SYM(txt_styled)
    mov x1, x0                      // title
    mov x0, x23
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    b .hl_ret

.hl_rich_table:
    mov x0, #ST_BOLD
    ADDR x1, hs_l_title
    mov x2, #hs_l_title_len
    bl SYM(txt_styled)
    ADDR x1, hs_rich_cols
    mov x2, #4
    bl SYM(table_new)
    str x0, [sp, #128]              // tb
    mov x23, #0
3:  cmp x23, x21
    b.hs 4f
    mov x9, #HE_STRUCT_SZ
    mul x10, x23, x9
    add x24, x20, x10               // entry
    // Col 0: filename (sanitized, ST_BOLD)
    ldp x9, x10, [x24, #HE_NAME]
    stp x9, x10, [sp, #96]
    add x0, sp, #96
    bl SYM(text_clean)
    mov x0, #ST_BOLD
    ldp x1, x2, [sp, #96]
    bl SYM(txt_styled)
    mov x1, x0
    ldr x0, [sp, #128]
    bl SYM(table_cell)
    // Col 1: target (sanitized, ST_NONE)
    ldp x9, x10, [x24, #HE_TARGET]
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    bl SYM(text_clean)
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #112]
    bl SYM(txt_of)
    mov x1, x0
    ldr x0, [sp, #128]
    bl SYM(table_cell)
    // Col 2: size (ST_NONE)
    ldr x0, [x24, #HE_FSIZE]
    add x1, sp, #80
    bl hs_format_size
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #80]
    bl SYM(txt_of)
    mov x1, x0
    ldr x0, [sp, #128]
    bl SYM(table_cell)
    // Col 3: timestamp (ST_MUTED)
    mov x0, #ST_MUTED
    ldp x1, x2, [x24, #HE_DATE_TXT]
    bl SYM(txt_styled)
    mov x1, x0
    ldr x0, [sp, #128]
    bl SYM(table_cell)
    add x23, x23, #1
    b 3b
4:  ldr x0, [sp, #128]
    bl SYM(table_out)
    b .hl_ret

.hl_plain:
    cbnz x21, 5f
    HS_OUT hs_l_no_bak
    ldp x0, x1, [x19, #HX_HIST_DIR]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_t_nl
    b .hl_ok
5:  HS_OUT hs_l_bak_in
    ldp x0, x1, [x19, #HX_HIST_DIR]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_l_col_nl
    HS_OUT hs_l_hdr_line
    mov x23, #0
6:  cmp x23, x21
    b.hs .hl_ok
    mov x9, #HE_STRUCT_SZ
    mul x10, x23, x9
    add x24, x20, x10
    // filename padded to 30
    ldp x9, x10, [x24, #HE_NAME]
    stp x9, x10, [sp, #96]
    add x0, sp, #96
    bl SYM(text_clean)
    ldp x0, x1, [sp, #96]
    mov x2, #30
    bl hs_out_pad_right
    HS_OUT hs_t_sp
    // target padded to 36
    ldp x9, x10, [x24, #HE_TARGET]
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    bl SYM(text_clean)
    ldp x0, x1, [sp, #112]
    mov x2, #36
    bl hs_out_pad_right
    HS_OUT hs_t_sp
    // size padded to 10
    ldr x0, [x24, #HE_FSIZE]
    add x1, sp, #80
    bl hs_format_size
    ldp x0, x1, [sp, #80]
    mov x2, #10
    bl hs_out_pad_right
    HS_OUT hs_t_sp
    // timestamp padded to 20 (always 23 chars, printed verbatim)
    ldp x0, x1, [x24, #HE_DATE_TXT]
    mov x2, #20
    bl hs_out_pad_right
    HS_OUT hs_t_nl
    add x23, x23, #1
    b 6b

.hl_ok:
    mov x0, #0
.hl_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// Section 5: `history diff` (streaming compare, Myers + compact + unified diff)
// ============================================================================

// hs_files_identical(const char *p1, const char *p2, uint64_t sz1, uint64_t sz2) -> 1 identical, 0 different, <0 -errno
.p2align 2
hs_files_identical:
    cmp x2, x3
    b.ne 80f
    cbz x2, 81f
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p1
    mov x20, x1                     // p2
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl hs_open_retry
    tbnz x0, #63, .hfi_ret
    mov x21, x0                     // fd1
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl hs_open_retry
    tbnz x0, #63, .hfi_err1
    mov x22, x0                     // fd2
    // Allocate two 16 KiB buffers in arena
    mov x0, #32768
    bl SYM(arena_alloc)
    mov x23, x0                     // buf1
    add x24, x0, #16384             // buf2
.hfi_loop:
    mov x0, x21
    mov x1, x23
    mov x2, #16384
    bl SYM(sys_read)
    cmn x0, #E_INTR
    b.eq .hfi_loop
    tbnz x0, #63, .hfi_err2
    mov x25, x0                     // n1
    cbz x25, .hfi_eof
    // Read exactly n1 bytes from fd2
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    mov x0, x22
    add x1, x24, x26
    sub x2, x25, x26
    bl SYM(sys_read)
    cmn x0, #E_INTR
    b.eq 1b
    tbnz x0, #63, .hfi_err2
    cbz x0, .hfi_diff
    add x26, x26, x0
    b 1b
2:  mov x0, x23
    mov x1, x24
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, .hfi_diff
    b .hfi_loop
.hfi_eof:
    // Check fd2 also at EOF
    mov x0, x22
    mov x1, x24
    mov x2, #1
    bl SYM(sys_read)
    cmn x0, #E_INTR
    b.eq .hfi_eof
    tbnz x0, #63, .hfi_err2
    cbnz x0, .hfi_diff
    mov x25, #1
    b .hfi_close
.hfi_diff:
    mov x25, #0
    b .hfi_close
.hfi_err2:
    mov x25, x0
.hfi_close:
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x25
    b .hfi_ret
.hfi_err1:
    mov x25, x0
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x25
.hfi_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
80: mov x0, #0
    ret
81: mov x0, #1
    ret

// hs_split_lines(const uint8_t *p, uint64_t n, DL **out_arr, uint64_t *out_cnt):
// Splits text into lines keeping \n, \r\n, or lone \r terminators (matching similar::TextDiff::from_lines).
.p2align 2
hs_split_lines:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: out_arr
    // [sp, #88]: out_cnt
    mov x19, x0                     // p
    mov x20, x1                     // n
    str x2, [sp, #80]
    str x3, [sp, #88]
    str xzr, [x2]
    str xzr, [x3]
    cbz x20, .hsl_ret

    // Pass 1: count lines so we allocate exact DL array once
    mov x9, #0                      // pos
    mov x21, #0                     // count
    mov x10, #0                     // line_start
1:  cmp x9, x20
    b.hs 2f
    ldrb w11, [x19, x9]
    add x9, x9, #1
    cmp w11, #10
    b.eq 11f
    cmp w11, #13
    b.ne 1b
    cmp x9, x20
    b.hs 11f
    ldrb w12, [x19, x9]
    cmp w12, #10
    cinc x9, x9, eq
11: add x21, x21, #1
    mov x10, x9
    b 1b
2:  cmp x10, x20
    cinc x21, x21, lo

    lsl x0, x21, #5                 // count * DL_SIZE (32)
    bl SYM(arena_alloc)
    mov x22, x0                     // arr
    mov x23, #0                     // pos
    mov x24, #0                     // idx
3:  cmp x23, x20
    b.hs 6f
    mov x25, x23                    // line_start
    mov x26, #0                     // has_eol
4:  cmp x23, x20
    b.hs 5f
    ldrb w11, [x19, x23]
    add x23, x23, #1
    cmp w11, #10
    b.eq 41f
    cmp w11, #13
    b.ne 4b
    cmp x23, x20
    b.hs 41f
    ldrb w12, [x19, x23]
    cmp w12, #10
    cinc x23, x23, eq
41: mov x26, #1
5:  // Fill arr[idx]
    add x0, x19, x25
    sub x1, x23, x25
    lsl x9, x24, #5
    add x9, x22, x9
    stp x0, x1, [x9, #DL_P]
    str w26, [x9, #DL_EOL]
    bl SYM(k_hash)
    lsl x9, x24, #5
    add x9, x22, x9
    str w0, [x9, #DL_HASH]
    add x24, x24, #1
    b 3b
6:  ldr x9, [sp, #80]
    str x22, [x9]
    ldr x9, [sp, #88]
    str x24, [x9]
.hsl_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hs_line_eq(const DL *a, const DL *b) -> 1 if equal, else 0
.p2align 2
hs_line_eq:
    ldr x2, [x0, #DL_N]
    ldr x3, [x1, #DL_N]
    cmp x2, x3
    b.ne 8f
    ldr w4, [x0, #DL_HASH]
    ldr w5, [x1, #DL_HASH]
    cmp w4, w5
    b.ne 8f
    ldr x0, [x0, #DL_P]
    ldr x1, [x1, #DL_P]
    b SYM(k_equal)
8:  mov x0, #0
    ret

// hs_dv_init(DV *dv, uint64_t cap)
.p2align 2
hs_dv_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #32
    mov x9, #32
    csel x20, x20, x9, hs
    lsl x0, x20, #5                 // * DO_SIZE (32)
    bl SYM(arena_alloc)
    str x0, [x19, #DOV_PTR]
    str xzr, [x19, #DOV_LEN]
    str x20, [x19, #DOV_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hs_dv_push(DV *dv, const DO *op)
.p2align 2
hs_dv_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DOV_LEN]
    ldr x10, [x19, #DOV_CAP]
    cmp x9, x10
    b.lo 1f
    lsl x21, x10, #1
    cmp x21, #32
    mov x11, #32
    csel x21, x21, x11, hs
    lsl x0, x21, #5
    bl SYM(arena_alloc)
    ldr x1, [x19, #DOV_PTR]
    ldr x2, [x19, #DOV_LEN]
    lsl x2, x2, #5
    str x0, [x19, #DOV_PTR]
    str x21, [x19, #DOV_CAP]
    bl hs_copy_n
1:  ldr x9, [x19, #DOV_PTR]
    ldr x10, [x19, #DOV_LEN]
    add x0, x9, x10, lsl #5
    mov x1, x20
    mov x2, #DO_SIZE
    bl hs_copy_n
    ldr x10, [x19, #DOV_LEN]
    add x10, x10, #1
    str x10, [x19, #DOV_LEN]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_dv_push5(DV *dv, uint32_t tag, uint32_t os, uint32_t ol, uint32_t ns, uint32_t nl) -> pass via stack? No, 5 args:
// Better: hs_dv_push_vals(DV *dv, uint64_t tag_os, uint64_t ol_ns, uint64_t nl) - only 4 regs!
// Actually even simpler: callers store a 32-byte DO on stack and call hs_dv_push(dv, &op).

// hs_find_middle_snake(DC *dc, const uint32_t bounds[4], uint32_t out_xy[2]) -> 1 found, 0 none
// bounds = {o0, o1, n0, n1}. Matches History.antt find_middle_snake / myers_fwd / myers_bwd exactly.
.p2align 2
hs_find_middle_snake:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  o0 (u64)
    // [sp, #104]: o1 (u64)
    // [sp, #112]: n0 (u64)
    // [sp, #120]: n1 (u64)
    // [sp, #128]: out_xy ptr
    // [sp, #136]: odd (u32) | d (u32)
    mov x19, x0                     // dc
    str x2, [sp, #128]              // out_xy
    ldr w9, [x1, #0]
    ldr w10, [x1, #4]
    ldr w11, [x1, #8]
    ldr w12, [x1, #12]
    str x9, [sp, #96]               // o0
    str x10, [sp, #104]             // o1
    str x11, [sp, #112]             // n0
    str x12, [sp, #120]             // n1
    sub x20, x10, x9                // o_len
    sub x21, x12, x11               // n_len
    add x9, x20, x21
    and w10, w9, #1
    str w10, [sp, #136]             // odd
    add x9, x9, #1
    lsr x22, x9, #1
    add x22, x22, #1                // off = (o_len + n_len + 1)/2 + 1

    // Zero vf[0 .. 2*off] and vb[0 .. 2*off] (2*off + 1 u32s each)
    lsl x9, x22, #1
    add x9, x9, #1                  // vlen
    ldr x10, [x19, #DC_VF]
    ldr x11, [x19, #DC_VB]
    mov x12, #0
1:  cmp x12, x9
    b.hs 2f
    str wzr, [x10, x12, lsl #2]
    str wzr, [x11, x12, lsl #2]
    add x12, x12, #1
    b 1b

2:  mov x23, #0                     // d = 0 .. off-1
.hfms_d_loop:
    cmp x23, x22
    b.hs .hfms_none

    // ---- Forward pass: steps = d + 1, idx = off + d ----
    add x24, x23, #1                // steps
    add x25, x22, x23               // idx
.hfms_fwd:
    cbz x24, .hfms_bwd_start
    sub x24, x24, #1
    ldr x9, [x19, #DC_VF]
    // prev = (idx > 0) ? vf[idx-1] : 0; next = vf[idx+1] (guarded by vlen = 2*off+1)
    mov w10, #0
    cbz x25, 10f
    sub x11, x25, #1
    ldr w10, [x9, x11, lsl #2]      // prev
10: add x11, x25, #1
    lsl x12, x22, #1
    mov w13, #0
    cmp x11, x12
    b.hi 11f
    ldr w13, [x9, x11, lsl #2]      // next
11: // pick x0: if steps == 0 || (idx != off + d && prev < next) -> next else prev + 1
    cbz x24, 12f
    add x14, x22, x23
    cmp x25, x14
    b.eq 13f
    cmp x10, x13
    b.lo 12f
13: add x26, x10, #1                // x = prev + 1
    b 14f
12: mov x26, x13                    // x = next
14: // y = (x + off).saturating_sub(idx)
    add x9, x26, x22
    subs x27, x9, x25
    csel x27, x27, xzr, hs          // y
    // snake_fwd
.hfms_sf:
    cmp x26, x20
    b.hs .hfms_sf_done
    cmp x27, x21
    b.hs .hfms_sf_done
    ldr x9, [sp, #96]               // o0
    add x9, x9, x26
    ldr x0, [x19, #DC_OLD]
    add x0, x0, x9, lsl #5
    ldr x10, [sp, #112]             // n0
    add x10, x10, x27
    ldr x1, [x19, #DC_NEW]
    add x1, x1, x10, lsl #5
    bl hs_line_eq
    cbz x0, .hfms_sf_done
    add x26, x26, #1
    add x27, x27, #1
    b .hfms_sf
.hfms_sf_done:
    // Check forward overlap if odd && d > 0
    ldr w9, [sp, #136]
    cbz w9, 15f
    cbz x23, 15f
    // o_len + off + 1 <= n_len + idx + d
    add x10, x20, x22
    add x10, x10, #1
    add x11, x21, x25
    add x12, x11, x23
    cmp x10, x12
    b.hi 15f
    // n_len + idx <= o_len + off + d - 1
    add x13, x20, x22
    add x13, x13, x23
    sub x13, x13, #1
    cmp x11, x13
    b.hi 15f
    // rk = 2*off + o_len - (n_len + idx)
    lsl x14, x22, #1
    add x14, x14, x20
    subs x14, x14, x11
    csel x14, x14, xzr, hs
    ldr x15, [x19, #DC_VB]
    lsl x9, x22, #1
    mov w10, #0
    cmp x14, x9
    b.hi 145f
    ldr w10, [x15, x14, lsl #2]     // vb[rk]
145: add x10, x10, x26              // vb[rk] + x1
    cmp x20, x10
    b.hi 15f
    // Found! sx = x1, sy = (x1 + off).saturating_sub(idx)
    ldr x9, [sp, #128]
    str w26, [x9, #0]
    add x10, x26, x22
    subs x10, x10, x25
    csel x10, x10, xzr, hs
    str w10, [x9, #4]
    mov x0, #1
    b .hfms_ret
15: // vf[idx] = x1
    ldr x9, [x19, #DC_VF]
    str w26, [x9, x25, lsl #2]
    subs x25, x25, #2
    csel x25, x25, xzr, hs
    b .hfms_fwd

    // ---- Backward pass: steps = d + 1, idx = off + d ----
.hfms_bwd_start:
    add x24, x23, #1                // steps
    add x25, x22, x23               // idx
.hfms_bwd:
    cbz x24, .hfms_next_d
    sub x24, x24, #1
    ldr x9, [x19, #DC_VB]
    mov w10, #0
    cbz x25, 20f
    sub x11, x25, #1
    ldr w10, [x9, x11, lsl #2]      // prev
20: add x11, x25, #1
    lsl x12, x22, #1
    mov w13, #0
    cmp x11, x12
    b.hi 21f
    ldr w13, [x9, x11, lsl #2]      // next
21: cbz x24, 22f
    add x14, x22, x23
    cmp x25, x14
    b.eq 23f
    cmp x10, x13
    b.lo 22f
23: add x26, x10, #1
    b 24f
22: mov x26, x13
24: add x9, x26, x22
    subs x27, x9, x25
    csel x27, x27, xzr, hs
    // snake_bwd
.hfms_sb:
    cmp x26, x20
    b.hs .hfms_sb_done
    cmp x27, x21
    b.hs .hfms_sb_done
    ldr x9, [sp, #104]              // o1
    sub x9, x9, #1
    sub x9, x9, x26
    ldr x0, [x19, #DC_OLD]
    add x0, x0, x9, lsl #5
    ldr x10, [sp, #120]             // n1
    sub x10, x10, #1
    sub x10, x10, x27
    ldr x1, [x19, #DC_NEW]
    add x1, x1, x10, lsl #5
    bl hs_line_eq
    cbz x0, .hfms_sb_done
    add x26, x26, #1
    add x27, x27, #1
    b .hfms_sb
.hfms_sb_done:
    // Check backward overlap if !odd
    ldr w9, [sp, #136]
    cbnz w9, 25f
    // o_len + off <= n_len + idx + d
    add x10, x20, x22
    add x11, x21, x25
    add x12, x11, x23
    cmp x10, x12
    b.hi 25f
    // n_len + idx <= o_len + off + d
    add x13, x20, x22
    add x13, x13, x23
    cmp x11, x13
    b.hi 25f
    // rk = 2*off + o_len - (n_len + idx)
    lsl x14, x22, #1
    add x14, x14, x20
    subs x14, x14, x11
    csel x14, x14, xzr, hs
    ldr x15, [x19, #DC_VF]
    lsl x9, x22, #1
    mov w10, #0
    cmp x14, x9
    b.hi 245f
    ldr w10, [x15, x14, lsl #2]     // vx = vf[rk]
245: add x11, x10, x26              // vx + x1
    cmp x20, x11
    b.hi 25f
    // Found! sx = vx, sy = (vx + off).saturating_sub(rk)
    ldr x9, [sp, #128]
    str w10, [x9, #0]
    add x12, x10, x22
    subs x12, x12, x14
    csel x12, x12, xzr, hs
    str w12, [x9, #4]
    mov x0, #1
    b .hfms_ret
25: ldr x9, [x19, #DC_VB]
    str w26, [x9, x25, lsl #2]
    subs x25, x25, #2
    csel x25, x25, xzr, hs
    b .hfms_bwd

.hfms_next_d:
    add x23, x23, #1
    b .hfms_d_loop

.hfms_none:
    mov x0, #0
.hfms_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// hs_conquer(DC *dc): non-recursive divide-and-conquer populating DC_RAW
.p2align 2
hs_conquer:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]:  tmp DO (32B)
    // [sp, #128..143]: bounds[4] (16B) / out_xy[2] (8B at #128 when bounds done, or wait: use [sp, #96] for out_xy!)
    // Actually: bounds[4] at [sp, #128..143], out_xy[2] at [sp, #96..103] (before DO is built!)
    mov x19, x0                     // dc

    // Work stack in arena: initial cap = 64 tasks
    mov x20, #64                    // stack cap
    lsl x0, x20, #5                 // * DT_SIZE (32)
    bl SYM(arena_alloc)
    mov x21, x0                     // stack ptr
    mov x22, #1                     // sp_top = 1
    // Initial task: kind=0, o0=0, o1=NOLD, n0=0, n1=NNEW
    str wzr, [x21, #DT_KIND]
    str wzr, [x21, #DT_O0]
    ldr x9, [x19, #DC_NOLD]
    str w9, [x21, #DT_O1]
    str wzr, [x21, #DT_N0]
    ldr x9, [x19, #DC_NNEW]
    str w9, [x21, #DT_N1]

.hcq_loop:
    cbz x22, .hcq_done
    sub x22, x22, #1
    add x9, x21, x22, lsl #5
    ldr w10, [x9, #DT_KIND]
    ldr w23, [x9, #DT_O0]           // o0
    ldr w24, [x9, #DT_O1]           // o1
    ldr w25, [x9, #DT_N0]           // n0
    ldr w26, [x9, #DT_N1]           // n1
    cbz w10, .hcq_sub
    // kind == 1: emit Equal(o0, o1-o0, n0, n1-n0)
    str wzr, [sp, #(96 + DO_TAG)]
    str w23, [sp, #(96 + DO_OS)]
    sub w11, w24, w23
    str w11, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    sub w11, w26, w25
    str w11, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    b .hcq_loop

.hcq_sub:
    // Strip common prefix
    mov x27, #0                     // pref
1:  add x9, x23, x27
    cmp x9, x24
    b.hs 2f
    add x10, x25, x27
    cmp x10, x26
    b.hs 2f
    ldr x0, [x19, #DC_OLD]
    add x0, x0, x9, lsl #5
    ldr x1, [x19, #DC_NEW]
    add x1, x1, x10, lsl #5
    bl hs_line_eq
    cbz x0, 2f
    add x27, x27, #1
    b 1b
2:  cbz x27, 3f
    str wzr, [sp, #(96 + DO_TAG)]
    str w23, [sp, #(96 + DO_OS)]
    str w27, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    str w27, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    add x23, x23, x27               // po0
    add x25, x25, x27               // pn0

3:  // Strip common suffix
    mov x28, #0                     // suff
4:  sub x9, x24, x28
    cmp x23, x9
    b.hs 5f
    sub x10, x26, x28
    cmp x25, x10
    b.hs 5f
    sub x9, x9, #1
    sub x10, x10, #1
    ldr x0, [x19, #DC_OLD]
    add x0, x0, x9, lsl #5
    ldr x1, [x19, #DC_NEW]
    add x1, x1, x10, lsl #5
    bl hs_line_eq
    cbz x0, 5f
    add x28, x28, #1
    b 4b
5:  // Ensure space for up to 3 pushes on work stack
    add x9, x22, #4
    cmp x9, x20
    b.ls 55f
    lsl x20, x20, #1
    lsl x0, x20, #5
    bl SYM(arena_alloc)
    mov x1, x21
    mov x21, x0
    lsl x2, x22, #5
    bl hs_copy_n
55: cbz x28, 6f
    // Push suffix emit_equal task (runs AFTER middle)
    sub x9, x24, x28                // so1
    sub x10, x26, x28               // sn1
    add x11, x21, x22, lsl #5
    mov w12, #1
    str w12, [x11, #DT_KIND]
    str w9, [x11, #DT_O0]
    str w24, [x11, #DT_O1]
    str w10, [x11, #DT_N0]
    str w26, [x11, #DT_N1]
    add x22, x22, #1
    mov x24, x9                     // o1 = so1
    mov x26, x10                    // n1 = sn1

6:  // Middle: po0=x23, so1=x24, pn0=x25, sn1=x26
    cmp x23, x24
    b.ne 7f
    cmp x25, x26
    b.hs .hcq_loop
    // Pure insert
    mov w9, #2
    str w9, [sp, #(96 + DO_TAG)]
    str w23, [sp, #(96 + DO_OS)]
    str wzr, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    sub w9, w26, w25
    str w9, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    b .hcq_loop

7:  cmp x25, x26
    b.ne 8f
    // Pure delete
    mov w9, #1
    str w9, [sp, #(96 + DO_TAG)]
    str w23, [sp, #(96 + DO_OS)]
    sub w9, w24, w23
    str w9, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    str wzr, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    b .hcq_loop

8:  // Both non-empty: find_middle_snake
    str w23, [sp, #128]
    str w24, [sp, #132]
    str w25, [sp, #136]
    str w26, [sp, #140]
    mov x0, x19
    add x1, sp, #128
    add x2, sp, #96                 // out_xy[2]
    bl hs_find_middle_snake
    cbz x0, .hcq_fallback
    ldr w27, [sp, #96]              // dx
    ldr w28, [sp, #100]             // dy
    sub w9, w24, w23
    cmp w27, w9
    csel w27, w27, w9, lo
    sub w10, w26, w25
    cmp w28, w10
    csel w28, w28, w10, lo
    add x27, x23, x27               // sx
    add x28, x25, x28               // sy
    // Safety guard against degenerate non-shrinking split
    cmp x27, x23
    b.ne 81f
    cmp x28, x25
    b.eq .hcq_fallback
81: cmp x27, x24
    b.ne 82f
    cmp x28, x26
    b.eq .hcq_fallback
82: // Push right task (sx, so1, sy, sn1), then left task (po0, sx, pn0, sy)
    add x9, x21, x22, lsl #5
    str wzr, [x9, #DT_KIND]
    str w27, [x9, #DT_O0]
    str w24, [x9, #DT_O1]
    str w28, [x9, #DT_N0]
    str w26, [x9, #DT_N1]
    add x22, x22, #1
    add x9, x21, x22, lsl #5
    str wzr, [x9, #DT_KIND]
    str w23, [x9, #DT_O0]
    str w27, [x9, #DT_O1]
    str w25, [x9, #DT_N0]
    str w28, [x9, #DT_N1]
    add x22, x22, #1
    b .hcq_loop

.hcq_fallback:
    mov w9, #1
    str w9, [sp, #(96 + DO_TAG)]
    str w23, [sp, #(96 + DO_OS)]
    sub w9, w24, w23
    str w9, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    str wzr, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    mov w9, #2
    str w9, [sp, #(96 + DO_TAG)]
    str w24, [sp, #(96 + DO_OS)]
    str wzr, [sp, #(96 + DO_OL)]
    str w25, [sp, #(96 + DO_NS)]
    sub w9, w26, w25
    str w9, [sp, #(96 + DO_NL)]
    add x0, x19, #DC_RAW
    add x1, sp, #96
    bl hs_dv_push
    b .hcq_loop

.hcq_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// hs_coalesce_ops(const DV *in, DV *out): matches History.antt coalesce_ops
.p2align 2
hs_coalesce_ops:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]: tmp DO
    mov x19, x0                     // in
    mov x20, x1                     // out
    ldr x1, [x19, #DOV_LEN]
    mov x0, x20
    bl hs_dv_init
    ldr x21, [x19, #DOV_PTR]
    ldr x22, [x19, #DOV_LEN]
    mov x23, #0                     // idx
    mov x24, #1                     // in_eq = true
    mov x25, #0                     // os
    mov x26, #0                     // ol
    mov x27, #0                     // ns
    mov x28, #0                     // nl
1:  cmp x23, x22
    b.hs .hco_flush
    add x9, x21, x23, lsl #5
    ldr w10, [x9, #DO_TAG]
    ldr w11, [x9, #DO_OS]
    ldr w12, [x9, #DO_OL]
    ldr w13, [x9, #DO_NS]
    ldr w14, [x9, #DO_NL]
    cbnz w10, 2f
    // op is Equal
    cbz x24, 11f
    cmp x26, #0
    csel x25, x11, x25, eq
    add x26, x26, x12
    cmp x28, #0
    csel x27, x13, x27, eq
    add x28, x28, x14
    b .hco_next
11: // Flush replace (Delete then Insert), start Equal
    // Save new op fields across calls? Just re-read from x21[x23]!
    cbz x26, 12f
    mov w9, #1
    str w9, [sp, #(96 + DO_TAG)]
    str w25, [sp, #(96 + DO_OS)]
    str w26, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str wzr, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
12: cbz x28, 13f
    mov w9, #2
    str w9, [sp, #(96 + DO_TAG)]
    add w10, w25, w26
    str w10, [sp, #(96 + DO_OS)]
    str wzr, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str w28, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
13: add x9, x21, x23, lsl #5
    mov x24, #1
    ldr w25, [x9, #DO_OS]
    ldr w26, [x9, #DO_OL]
    ldr w27, [x9, #DO_NS]
    ldr w28, [x9, #DO_NL]
    b .hco_next

2:  // op is Delete or Insert
    cbz x24, 22f
    cbz x26, 21f
    str wzr, [sp, #(96 + DO_TAG)]
    str w25, [sp, #(96 + DO_OS)]
    str w26, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str w28, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
21: add x9, x21, x23, lsl #5
    mov x24, #0
    ldr w25, [x9, #DO_OS]
    ldr w26, [x9, #DO_OL]
    ldr w27, [x9, #DO_NS]
    ldr w28, [x9, #DO_NL]
    b .hco_next
22: add x26, x26, x12
    add x28, x28, x14
.hco_next:
    add x23, x23, #1
    b 1b

.hco_flush:
    cbz x24, 3f
    cbz x26, .hco_ret
    str wzr, [sp, #(96 + DO_TAG)]
    str w25, [sp, #(96 + DO_OS)]
    str w26, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str w28, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
    b .hco_ret
3:  cbz x26, 31f
    mov w9, #1
    str w9, [sp, #(96 + DO_TAG)]
    str w25, [sp, #(96 + DO_OS)]
    str w26, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str wzr, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
31: cbz x28, .hco_ret
    mov w9, #2
    str w9, [sp, #(96 + DO_TAG)]
    add w10, w25, w26
    str w10, [sp, #(96 + DO_OS)]
    str wzr, [sp, #(96 + DO_OL)]
    str w27, [sp, #(96 + DO_NS)]
    str w28, [sp, #(96 + DO_NL)]
    mov x0, x20
    add x1, sp, #96
    bl hs_dv_push
.hco_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// hs_shift_up_eq(const DL *lines, uint64_t nlines, uint64_t fuel, uint64_t eq_end, uint64_t op_end) -> count
.p2align 2
hs_shift_up_eq:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // lines
    mov x20, x1                     // nlines
    mov x21, x2                     // fuel
    mov x22, x3                     // eq_end
    mov x23, x4                     // op_end
    mov x24, #0                     // acc
1:  cbz x21, 9f
    cbz x22, 9f
    cbz x23, 9f
    sub x9, x22, #1
    cmp x9, x20
    b.hs 9f
    sub x10, x23, #1
    cmp x10, x20
    b.hs 9f
    add x0, x19, x9, lsl #5
    add x1, x19, x10, lsl #5
    bl hs_line_eq
    cbz x0, 9f
    sub x22, x22, #1
    sub x23, x23, #1
    add x24, x24, #1
    sub x21, x21, #1
    b 1b
9:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hs_shift_down_ins(const DL *new_lines, uint64_t nnew, uint64_t ns, uint64_t nl, uint64_t eq_len) -> count
.p2align 2
hs_shift_down_ins:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // new_lines
    mov x20, x1                     // nnew
    mov x21, x2                     // ns
    mov x22, x3                     // nl
    mov x23, x4                     // eq_len
    mov x24, #0                     // acc
1:  cbz x23, 9f
    cmp x21, x20
    b.hs 9f
    add x9, x21, x22
    cmp x9, x20
    b.hs 9f
    add x0, x19, x21, lsl #5
    add x1, x19, x9, lsl #5
    bl hs_line_eq
    cbz x0, 9f
    add x21, x21, #1
    sub x23, x23, #1
    add x24, x24, #1
    b 1b
9:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hs_compact_up(const DC *dc, const DV *in, DV *out): O(N) 4-op window matching History.antt compact_up
.p2align 2
hs_compact_up:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..207]: window w[0..3] (4 * 32 = 128B)
    mov x19, x0                     // dc
    mov x20, x1                     // in
    mov x21, x2                     // out
    ldr x1, [x20, #DOV_LEN]
    mov x0, x21
    bl hs_dv_init
    ldr x22, [x20, #DOV_PTR]         // src ptr
    ldr x23, [x20, #DOV_LEN]         // src len
    mov x24, #0                     // src pos
    mov x25, #0                     // wlen (0..4)
    lsl x26, x23, #1
    add x26, x26, #1                // fuel = 2*len + 1

.hcu_loop:
    // Refill window up to 4
1:  cmp x25, #4
    b.hs 2f
    cmp x24, x23
    b.hs 2f
    add x9, sp, #80
    add x0, x9, x25, lsl #5
    add x1, x22, x24, lsl #5
    mov x2, #DO_SIZE
    bl hs_copy_n
    add x24, x24, #1
    add x25, x25, #1
    b 1b
2:  cbz x25, .hcu_ret
    cbz x26, .hcu_drain
    cmp x25, #3
    b.lo .hcu_drain
    sub x26, x26, #1

    // Load tags of w[0..2] (and w[3] if wlen == 4)
    // w0 at sp+80, w1 at sp+112, w2 at sp+144, w3 at sp+176
    ldr w9, [sp, #(80 + DO_TAG)]
    ldr w10, [sp, #(112 + DO_TAG)]
    ldr w11, [sp, #(144 + DO_TAG)]

    // Pattern 1: Del(0), Eq(1), Del(2)
    cmp w9, #1
    b.ne .hcu_p2
    cmp w10, #0
    b.ne .hcu_p2
    cmp w11, #1
    b.ne .hcu_p2
    ldr w2, [sp, #(112 + DO_OL)]
    ldr w3, [sp, #(112 + DO_OS)]
    add w3, w3, w2
    ldr w4, [sp, #(144 + DO_OS)]
    ldr w12, [sp, #(144 + DO_OL)]
    add w4, w4, w12
    ldp x0, x1, [x19, #DC_OLD]
    bl hs_shift_up_eq
    ldr w12, [sp, #(112 + DO_OL)]
    cmp x0, x12
    b.ne .hcu_p2
    // Match P1: w0.ol += w2.ol; w1.os = w0.os + w0.ol; drop w2 (shift w3 -> w2)
    ldr w9, [sp, #(80 + DO_OL)]
    ldr w10, [sp, #(144 + DO_OL)]
    add w9, w9, w10
    str w9, [sp, #(80 + DO_OL)]
    ldr w11, [sp, #(80 + DO_OS)]
    add w11, w11, w9
    str w11, [sp, #(112 + DO_OS)]
    cmp x25, #4
    b.ne 11f
    add x0, sp, #144
    add x1, sp, #176
    mov x2, #DO_SIZE
    bl hs_copy_n
11: sub x25, x25, #1
    b .hcu_loop

.hcu_p2:
    // Pattern 2 (wlen == 4): Del(0), Ins(1), Eq(2), Del(3)
    cmp x25, #4
    b.lo .hcu_p3
    ldr w9, [sp, #(80 + DO_TAG)]
    ldr w10, [sp, #(112 + DO_TAG)]
    ldr w11, [sp, #(144 + DO_TAG)]
    ldr w12, [sp, #(176 + DO_TAG)]
    cmp w9, #1
    b.ne .hcu_p3
    cmp w10, #2
    b.ne .hcu_p3
    cmp w11, #0
    b.ne .hcu_p3
    cmp w12, #1
    b.ne .hcu_p3
    ldr w2, [sp, #(144 + DO_OL)]
    ldr w3, [sp, #(144 + DO_OS)]
    add w3, w3, w2
    ldr w4, [sp, #(176 + DO_OS)]
    ldr w13, [sp, #(176 + DO_OL)]
    add w4, w4, w13
    ldp x0, x1, [x19, #DC_OLD]
    bl hs_shift_up_eq
    ldr w12, [sp, #(144 + DO_OL)]
    cmp x0, x12
    b.ne .hcu_p3
    // Match P2: w0.ol += w3.ol; w1.os = w0.os + w0.ol; w2.os = w0.os + w0.ol; wlen = 3
    ldr w9, [sp, #(80 + DO_OL)]
    ldr w10, [sp, #(176 + DO_OL)]
    add w9, w9, w10
    str w9, [sp, #(80 + DO_OL)]
    ldr w11, [sp, #(80 + DO_OS)]
    add w11, w11, w9
    str w11, [sp, #(112 + DO_OS)]
    str w11, [sp, #(144 + DO_OS)]
    mov x25, #3
    b .hcu_loop

.hcu_p3:
    // Pattern 3: Ins(0), Eq(1), Ins(2)
    ldr w9, [sp, #(80 + DO_TAG)]
    ldr w10, [sp, #(112 + DO_TAG)]
    ldr w11, [sp, #(144 + DO_TAG)]
    cmp w9, #2
    b.ne .hcu_p4
    cmp w10, #0
    b.ne .hcu_p4
    cmp w11, #2
    b.ne .hcu_p4
    ldr w2, [sp, #(112 + DO_NL)]
    ldr w3, [sp, #(112 + DO_NS)]
    add w3, w3, w2
    ldr w4, [sp, #(144 + DO_NS)]
    ldr w12, [sp, #(144 + DO_NL)]
    add w4, w4, w12
    ldp x0, x1, [x19, #DC_NEW]
    bl hs_shift_up_eq
    ldr w12, [sp, #(112 + DO_NL)]
    cmp x0, x12
    b.ne .hcu_p4
    // Match P3: w0.nl += w2.nl; w1.ns = w0.ns + w0.nl; drop w2
    ldr w9, [sp, #(80 + DO_NL)]
    ldr w10, [sp, #(144 + DO_NL)]
    add w9, w9, w10
    str w9, [sp, #(80 + DO_NL)]
    ldr w11, [sp, #(80 + DO_NS)]
    add w11, w11, w9
    str w11, [sp, #(112 + DO_NS)]
    cmp x25, #4
    b.ne 31f
    add x0, sp, #144
    add x1, sp, #176
    mov x2, #DO_SIZE
    bl hs_copy_n
31: sub x25, x25, #1
    b .hcu_loop

.hcu_p4:
    // Pattern 4 (wlen == 4): Ins(0), Eq(1), Del(2), Ins(3)
    cmp x25, #4
    b.lo .hcu_emit0
    ldr w9, [sp, #(80 + DO_TAG)]
    ldr w10, [sp, #(112 + DO_TAG)]
    ldr w11, [sp, #(144 + DO_TAG)]
    ldr w12, [sp, #(176 + DO_TAG)]
    cmp w9, #2
    b.ne .hcu_emit0
    cmp w10, #0
    b.ne .hcu_emit0
    cmp w11, #1
    b.ne .hcu_emit0
    cmp w12, #2
    b.ne .hcu_emit0
    ldr w2, [sp, #(112 + DO_NL)]
    ldr w3, [sp, #(112 + DO_NS)]
    add w3, w3, w2
    ldr w4, [sp, #(176 + DO_NS)]
    ldr w13, [sp, #(176 + DO_NL)]
    add w4, w4, w13
    ldp x0, x1, [x19, #DC_NEW]
    bl hs_shift_up_eq
    ldr w12, [sp, #(112 + DO_NL)]
    cmp x0, x12
    b.ne .hcu_emit0
    // Match P4: w0.nl += w3.nl; w1.ns = w0.ns + w0.nl; w2.ns = w1.ns + w1.nl; wlen = 3
    ldr w9, [sp, #(80 + DO_NL)]
    ldr w10, [sp, #(176 + DO_NL)]
    add w9, w9, w10
    str w9, [sp, #(80 + DO_NL)]
    ldr w11, [sp, #(80 + DO_NS)]
    add w11, w11, w9
    str w11, [sp, #(112 + DO_NS)]
    ldr w12, [sp, #(112 + DO_NL)]
    add w11, w11, w12
    str w11, [sp, #(144 + DO_NS)]
    mov x25, #3
    b .hcu_loop

.hcu_emit0:
    // Emit w0, shift window left by 1
    mov x0, x21
    add x1, sp, #80
    bl hs_dv_push
    add x0, sp, #80
    add x1, sp, #112
    mov x2, #(DO_SIZE * 3)
    bl hs_copy_n
    sub x25, x25, #1
    b .hcu_loop

.hcu_drain:
    // Emit remaining w[0..wlen) then remaining src[pos..len)
    mov x9, #0
4:  cmp x9, x25
    b.hs 5f
    str x9, [sp, #208]
    mov x0, x21
    add x10, sp, #80
    add x1, x10, x9, lsl #5
    bl hs_dv_push
    ldr x9, [sp, #208]
    add x9, x9, #1
    b 4b
5:  cmp x24, x23
    b.hs .hcu_ret
    mov x0, x21
    add x1, x22, x24, lsl #5
    bl hs_dv_push
    add x24, x24, #1
    b 5b

.hcu_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// hs_compact_pass(const DC *dc, const DV *in, DV *out): O(N) 2-op window matching History.antt compact_pass
.p2align 2
hs_compact_pass:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..143]:  window w[0..1] (2 * 32 = 64B)
    // [sp, #144..175]: tmp DO (32B)
    mov x19, x0                     // dc
    mov x20, x1                     // in
    mov x21, x2                     // out
    ldr x1, [x20, #DOV_LEN]
    mov x0, x21
    bl hs_dv_init
    ldr x22, [x20, #DOV_PTR]
    ldr x23, [x20, #DOV_LEN]
    mov x24, #0                     // src pos
    mov x25, #0                     // wlen (0..2)
    lsl x26, x23, #1
    add x26, x26, #1                // fuel

.hcp_loop:
1:  cmp x25, #2
    b.hs 2f
    cmp x24, x23
    b.hs 2f
    add x9, sp, #80
    add x0, x9, x25, lsl #5
    add x1, x22, x24, lsl #5
    mov x2, #DO_SIZE
    bl hs_copy_n
    add x24, x24, #1
    add x25, x25, #1
    b 1b
2:  cbz x25, .hcp_ret
    cbz x26, .hcp_drain
    cmp x25, #2
    b.lo .hcp_drain
    sub x26, x26, #1

    ldr w9, [sp, #(80 + DO_TAG)]
    ldr w10, [sp, #(112 + DO_TAG)]
    cmp w9, #2
    b.ne .hcp_emit0
    cmp w10, #0
    b.ne .hcp_emit0
    ldp x0, x1, [x19, #DC_NEW]
    ldr w2, [sp, #(80 + DO_NS)]
    ldr w3, [sp, #(80 + DO_NL)]
    ldr w4, [sp, #(112 + DO_NL)]
    bl hs_shift_down_ins
    cbz x0, .hcp_emit0
    // s = x0 > 0: emit Equal(w0.os, s, w0.ns, s)
    str wzr, [sp, #(144 + DO_TAG)]
    ldr w9, [sp, #(80 + DO_OS)]
    str w9, [sp, #(144 + DO_OS)]
    str w0, [sp, #(144 + DO_OL)]
    ldr w10, [sp, #(80 + DO_NS)]
    str w10, [sp, #(144 + DO_NS)]
    str w0, [sp, #(144 + DO_NL)]
    // Advance w0 by s
    add w9, w9, w0
    str w9, [sp, #(80 + DO_OS)]
    add w10, w10, w0
    str w10, [sp, #(80 + DO_NS)]
    // Update or drop w1
    ldr w11, [sp, #(112 + DO_OL)]
    cmp w0, w11
    b.hs 21f
    ldr w12, [sp, #(112 + DO_OS)]
    add w12, w12, w0
    str w12, [sp, #(112 + DO_OS)]
    sub w11, w11, w0
    str w11, [sp, #(112 + DO_OL)]
    ldr w12, [sp, #(112 + DO_NS)]
    add w12, w12, w0
    str w12, [sp, #(112 + DO_NS)]
    ldr w11, [sp, #(112 + DO_NL)]
    subs w11, w11, w0
    csel w11, w11, wzr, hs
    str w11, [sp, #(112 + DO_NL)]
    b 22f
21: mov x25, #1
22: mov x0, x21
    add x1, sp, #144
    bl hs_dv_push
    b .hcp_loop

.hcp_emit0:
    mov x0, x21
    add x1, sp, #80
    bl hs_dv_push
    add x0, sp, #80
    add x1, sp, #112
    mov x2, #DO_SIZE
    bl hs_copy_n
    mov x25, #1
    b .hcp_loop

.hcp_drain:
    mov x9, #0
3:  cmp x9, x25
    b.hs 4f
    str x9, [sp, #176]
    mov x0, x21
    add x10, sp, #80
    add x1, x10, x9, lsl #5
    bl hs_dv_push
    ldr x9, [sp, #176]
    add x9, x9, #1
    b 3b
4:  cmp x24, x23
    b.hs .hcp_ret
    mov x0, x21
    add x1, x22, x24, lsl #5
    bl hs_dv_push
    add x24, x24, #1
    b 4b

.hcp_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// hs_buf_put_range(HS_BUF *b, uint64_t start, uint64_t len): unified diff range
.p2align 2
hs_buf_put_range:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x21, 1f
    mov x0, x19
    mov x1, x20
    bl hs_buf_put_u64
    mov x0, x19
    ADDR x1, hs_d_comma0
    mov x2, #2
    bl hs_buf_put
    b 9f
1:  mov x0, x19
    add x1, x20, #1
    bl hs_buf_put_u64
    cmp x21, #1
    b.eq 9f
    mov x0, x19
    mov w1, #','
    bl hs_buf_put_byte
    mov x0, x19
    mov x1, x21
    bl hs_buf_put_u64
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_flush_hunk(HS_BUF *b, const DC *dc, const DV *hunk): formats one unified hunk into b
.p2align 2
hs_flush_hunk:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // buf
    mov x20, x1                     // dc
    ldr x21, [x2, #DOV_PTR]          // ops
    ldr x22, [x2, #DOV_LEN]          // nops
    cbz x22, .hfh_ret

    // Compute old_start, old_len, new_start, new_len
    ldr w23, [x21, #DO_OS]
    ldr w24, [x21, #DO_NS]
    mov x25, #0                     // sum_ol
    mov x26, #0                     // sum_nl
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    add x10, x21, x9, lsl #5
    ldr w11, [x10, #DO_OL]
    ldr w12, [x10, #DO_NL]
    add x25, x25, x11
    add x26, x26, x12
    add x9, x9, #1
    b 1b
2:  mov x0, x19
    ADDR x1, hs_d_at1
    mov x2, #hs_d_at1_len
    bl hs_buf_put
    mov x0, x19
    mov x1, x23
    mov x2, x25
    bl hs_buf_put_range
    mov x0, x19
    ADDR x1, hs_d_at2
    mov x2, #hs_d_at2_len
    bl hs_buf_put
    mov x0, x19
    mov x1, x24
    mov x2, x26
    bl hs_buf_put_range
    mov x0, x19
    ADDR x1, hs_d_at3
    mov x2, #hs_d_at3_len
    bl hs_buf_put

    // Format each op's lines
    mov x23, #0                     // op idx
3:  cmp x23, x22
    b.hs .hfh_ret
    add x9, x21, x23, lsl #5
    ldr w10, [x9, #DO_TAG]
    cmp w10, #2
    b.eq 32f
    ldr x24, [x20, #DC_OLD]         // lines = old
    ldr w25, [x9, #DO_OS]           // start
    ldr w26, [x9, #DO_OL]           // count
    mov w27, #' '
    cmp w10, #1
    mov w11, #'-'
    csel w27, w11, w27, eq
    b 33f
32: ldr x24, [x20, #DC_NEW]         // lines = new
    ldr w25, [x9, #DO_NS]
    ldr w26, [x9, #DO_NL]
    mov w27, #'+'
33: cbz x26, 39f
    add x28, x24, x25, lsl #5       // &lines[start]
    mov x0, x19
    mov w1, w27
    bl hs_buf_put_byte
    mov x0, x19
    ldp x1, x2, [x28, #DL_P]
    bl hs_buf_put
    ldr w9, [x28, #DL_EOL]
    cbnz w9, 34f
    mov x0, x19
    ADDR x1, hs_d_noeol
    mov x2, #hs_d_noeol_len
    bl hs_buf_put
34: add x25, x25, #1
    sub x26, x26, #1
    b 33b
39: add x23, x23, #1
    b 3b
.hfh_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hs_unified_diff(const STR *cur_path, const STR *bak_path, const STR *cur_data, const STR *bak_data, STR *out_raw)
// Runs Myers + coalesce + compact_up + coalesce + compact_pass + coalesce + unified diff (raw; caller sanitizes with out_clean(..., 1)).
.p2align 2
hs_unified_diff:
    sub sp, sp, #(368 + DC_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]:   HS_BUF (32B)
    // [sp, #96..119]:  dv1 (24B)
    // [sp, #120..143]: dv2 (24B)
    // [sp, #144..167]: dv3 (24B)
    // [sp, #168..191]: dv4 (24B)
    // [sp, #192..215]: dv5 (24B)
    // [sp, #216..239]: hunk DV (24B)
    // [sp, #240..271]: tmp DO (32B)
    // [sp, #272..287]: cur_path STR* / bak_path STR*
    // [sp, #288]:      out_raw STR*
    // [sp, #368..]:    DC (80B)
    stp x0, x1, [sp, #272]
    str x4, [sp, #288]
    stp xzr, xzr, [x4]
    mov x19, x2                     // cur_data STR*
    mov x20, x3                     // bak_data STR*
    add x21, sp, #368               // dc

    // Split lines
    ldp x0, x1, [x19]
    add x2, x21, #DC_OLD
    add x3, x21, #DC_NOLD
    bl hs_split_lines
    ldp x0, x1, [x20]
    add x2, x21, #DC_NEW
    add x3, x21, #DC_NNEW
    bl hs_split_lines

    // Allocate VF and VB once: max_off = (nold + nnew + 1)/2 + 1; vlen = 2*max_off + 2
    ldr x9, [x21, #DC_NOLD]
    ldr x10, [x21, #DC_NNEW]
    add x11, x9, x10
    add x11, x11, #1
    lsr x11, x11, #1
    add x11, x11, #2
    lsl x22, x11, #1                // vlen
    lsl x0, x22, #3                 // 2 * vlen * 4 bytes
    bl SYM(arena_alloc)
    str x0, [x21, #DC_VF]
    add x0, x0, x22, lsl #2
    str x0, [x21, #DC_VB]
    add x0, x21, #DC_RAW
    mov x1, #64
    bl hs_dv_init

    // Conquer -> coalesce -> compact_up -> coalesce -> compact_pass -> coalesce
    mov x0, x21
    bl hs_conquer
    add x0, x21, #DC_RAW
    add x1, sp, #96                 // dv1
    bl hs_coalesce_ops
    mov x0, x21
    add x1, sp, #96
    add x2, sp, #120                // dv2
    bl hs_compact_up
    add x0, sp, #120
    add x1, sp, #144                // dv3
    bl hs_coalesce_ops
    mov x0, x21
    add x1, sp, #144
    add x2, sp, #168                // dv4
    bl hs_compact_pass
    add x0, sp, #168
    add x1, sp, #192                // dv5 (final ops!)
    bl hs_coalesce_ops

    // Check has_changes(dv5)
    ldr x22, [sp, #(192 + DOV_PTR)]
    ldr x23, [sp, #(192 + DOV_LEN)]
    mov x9, #0
1:  cmp x9, x23
    b.hs .hud_ret                   // no changes -> out_raw remains empty
    add x10, x22, x9, lsl #5
    ldr w11, [x10, #DO_TAG]
    cbnz w11, 2f
    add x9, x9, #1
    b 1b

2:  // Initialize output buffer and write headers: --- <clean(cur_path)>\n+++ <clean(bak_path)>\n
    add x0, sp, #64
    mov x1, #4096
    bl hs_buf_init
    add x0, sp, #64
    ADDR x1, hs_d_minus3
    mov x2, #4
    bl hs_buf_put
    ldr x9, [sp, #272]              // cur_path STR*
    add x0, sp, #64
    ldp x1, x2, [x9]
    bl hs_buf_put_clean
    add x0, sp, #64
    mov w1, #10
    bl hs_buf_put_byte
    add x0, sp, #64
    ADDR x1, hs_d_plus3
    mov x2, #4
    bl hs_buf_put
    ldr x9, [sp, #280]              // bak_path STR*
    add x0, sp, #64
    ldp x1, x2, [x9]
    bl hs_buf_put_clean
    add x0, sp, #64
    mov w1, #10
    bl hs_buf_put_byte

    // Group hunks (context radius = 3)
    add x0, sp, #216                // hunk DV
    mov x1, #32
    bl hs_dv_init
    mov x24, #0                     // i = 0
    // trim_lead: if ops[0].tag == 0 && ops[0].ol > 3, push trimmed ops[0] and start at i = 1
    ldr w9, [x22, #DO_TAG]
    cbnz w9, 3f
    ldr w10, [x22, #DO_OL]
    cmp w10, #3
    b.ls 3f
    sub w11, w10, #3
    str wzr, [sp, #(240 + DO_TAG)]
    ldr w12, [x22, #DO_OS]
    add w12, w12, w11
    str w12, [sp, #(240 + DO_OS)]
    mov w12, #3
    str w12, [sp, #(240 + DO_OL)]
    ldr w13, [x22, #DO_NS]
    add w13, w13, w11
    str w13, [sp, #(240 + DO_NS)]
    str w12, [sp, #(240 + DO_NL)]
    add x0, sp, #216
    add x1, sp, #240
    bl hs_dv_push
    mov x24, #1

3:  cmp x24, x23
    b.hs 5f
    add x9, x22, x24, lsl #5        // &ops[i]
    ldr w10, [x9, #DO_TAG]
    cbnz w10, 35f                   // non-Equal -> push to hunk
    // Equal op: is it the last op?
    add x11, x24, #1
    cmp x11, x23
    b.hs 4f
    // Middle Equal: if ol > 6, split hunk!
    ldr w12, [x9, #DO_OL]
    cmp w12, #6
    b.ls 35f
    // Append trailing 3 lines to current hunk & flush
    str wzr, [sp, #(240 + DO_TAG)]
    ldr w13, [x9, #DO_OS]
    str w13, [sp, #(240 + DO_OS)]
    mov w14, #3
    str w14, [sp, #(240 + DO_OL)]
    ldr w13, [x9, #DO_NS]
    str w13, [sp, #(240 + DO_NS)]
    str w14, [sp, #(240 + DO_NL)]
    add x0, sp, #216
    add x1, sp, #240
    bl hs_dv_push
    add x0, sp, #64
    mov x1, x21
    add x2, sp, #216
    bl hs_flush_hunk
    // Reset hunk with leading 3 lines of next hunk
    str xzr, [sp, #(216 + DOV_LEN)]
    add x9, x22, x24, lsl #5
    ldr w12, [x9, #DO_OL]
    sub w11, w12, #3
    str wzr, [sp, #(240 + DO_TAG)]
    ldr w13, [x9, #DO_OS]
    add w13, w13, w11
    str w13, [sp, #(240 + DO_OS)]
    mov w14, #3
    str w14, [sp, #(240 + DO_OL)]
    ldr w13, [x9, #DO_NS]
    add w13, w13, w11
    str w13, [sp, #(240 + DO_NS)]
    str w14, [sp, #(240 + DO_NL)]
    add x0, sp, #216
    add x1, sp, #240
    bl hs_dv_push
    add x24, x24, #1
    b 3b

35: add x0, sp, #216
    add x1, x22, x24, lsl #5
    bl hs_dv_push
    add x24, x24, #1
    b 3b

4:  // Last op is Equal: keep min(ol, 3) and finish
    ldr x11, [sp, #(216 + DOV_LEN)]
    cbz x11, 5f
    ldr w12, [x9, #DO_OL]
    mov w13, #3
    cmp w12, w13
    csel w12, w12, w13, lo
    str wzr, [sp, #(240 + DO_TAG)]
    ldr w13, [x9, #DO_OS]
    str w13, [sp, #(240 + DO_OS)]
    str w12, [sp, #(240 + DO_OL)]
    ldr w13, [x9, #DO_NS]
    str w13, [sp, #(240 + DO_NS)]
    str w12, [sp, #(240 + DO_NL)]
    add x0, sp, #216
    add x1, sp, #240
    bl hs_dv_push

5:  add x0, sp, #64
    mov x1, x21
    add x2, sp, #216
    bl hs_flush_hunk
    add x0, sp, #64
    ldr x1, [sp, #288]
    bl hs_buf_finish_z

.hud_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + DC_SIZE)
    ret

// hs_cmd_diff(HX *hx) -> exit status or NOT_MINE
.p2align 2
hs_cmd_diff:
    sub sp, sp, #(304 + HM_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  fname STR
    // [sp, #112..127]: bak_path STR
    // [sp, #128..143]: cur_name STR
    // [sp, #144..159]: cur_data STR
    // [sp, #160..175]: bak_data STR
    // [sp, #176..191]: diff_raw / msg STR
    // [sp, #192..223]: HS_BUF (32B)
    // [sp, #224..239]: sz1 STR
    // [sp, #240..255]: sz2 STR
    // [sp, #256]:      cur_size u64
    // [sp, #264]:      bak_size u64
    // [sp, #272]:      identical u64
    // [sp, #280]:      too_large u64
    // [sp, #288]:      diff_avail u64
    // [sp, #304..]:    HM (80B), then STAT_STRUCT
    mov x19, x0                     // hx

    // Validate hist_dir first (matches execute() in history.rs)
    add x0, x19, #HX_HIST_DIR
    bl hs_validate_hist_dir
    cmp x0, #1
    b.hi .hdif_ret
    tbnz x0, #63, .hdif_ret

    // Get <FILE> from line.words[0]
    ldr w9, [x19, #(HX_LINE + L_NWORDS)]
    cbz w9, .hdif_not_mine
    ldr x10, [x19, #(HX_LINE + L_WORDS)]
    ldr x20, [x10]                  // fname C-str
    mov x0, x20
    bl hs_c_len
    stp x20, x0, [sp, #96]          // fname STR

    // Load & verify backup + sidecar + target
    mov x0, x19
    ldp x1, x2, [sp, #96]
    add x3, sp, #112                // bak_path
    add x4, sp, #304                // hm
    bl hs_load_verified_backup
    cbnz x0, .hdif_ret

    // cur_name = basename(hm.target)
    ldp x0, x1, [sp, #(304 + HM_TARGET)]
    add x2, sp, #128
    bl hs_basename

    // stat(cur_path) (follows symlinks as Path::exists + fs::metadata do)
    ldr x0, [sp, #(304 + HM_TARGET)]
    add x1, sp, #(304 + HM_SIZE)
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.ne 1f
    // Current <cur_name> not found
    add x0, sp, #192
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #192
    ADDR x1, hs_e_cur_nf1
    mov x2, #hs_e_cur_nf1_len
    bl hs_buf_put
    add x0, sp, #192
    ldp x1, x2, [sp, #128]
    bl hs_buf_put_clean
    add x0, sp, #192
    ADDR x1, hs_e_cur_nf2
    mov x2, #hs_e_cur_nf2_len
    bl hs_buf_put
    add x0, sp, #192
    add x1, sp, #176
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #176]
    bl SYM(error_config)
    b .hdif_ret
1:  tbnz x0, #63, .hdif_io_err
    add x9, sp, #(304 + HM_SIZE)
    ldr x21, [x9, #STAT_SIZE_OFF]   // cur_size
    str x21, [sp, #256]

    // stat(bak_path) -> bak_size
    ldr x0, [sp, #112]
    add x1, sp, #(304 + HM_SIZE)
    bl SYM(sys_stat)
    tbnz x0, #63, .hdif_io_err
    add x9, sp, #(304 + HM_SIZE)
    ldr x22, [x9, #STAT_SIZE_OFF]   // bak_size
    str x22, [sp, #264]

    // Quiet mode: still validate files exist/readable? Wait: in history.rs:
    // JSON/TOON run diff_status_for_json; Quiet returns Ok(()) RIGHT AFTER checking current_path.exists()!
    ldr x23, [x19, #HX_MODE]
    cmp x23, #HMODE_QUIET
    b.eq .hdif_ok

    // Byte-identical check (streaming, safe for >8 MiB)
    ldr x0, [sp, #(304 + HM_TARGET)]
    ldr x1, [sp, #112]
    mov x2, x21
    mov x3, x22
    bl hs_files_identical
    tbnz x0, #63, .hdif_unread
    str x0, [sp, #272]              // identical

    // Size limit check
    ADDR x9, hs_const_maxdiff
    ldr x9, [x9]
    cmp x21, x9
    b.hi 2f
    cmp x22, x9
    b.ls 3f
2:  mov x9, #1
    str x9, [sp, #280]              // too_large = 1
    str xzr, [sp, #288]             // diff_avail = 0
    b 4f
3:  str xzr, [sp, #280]             // too_large = 0
    // Read both files and check UTF-8
    ldr x0, [sp, #(304 + HM_TARGET)]
    add x1, sp, #144
    bl hs_read_file_all
    tbnz x0, #63, .hdif_unread
    ldr x0, [sp, #112]
    add x1, sp, #160
    bl hs_read_file_all
    tbnz x0, #63, .hdif_unread
    ldp x0, x1, [sp, #144]
    bl SYM(k_utf8)
    cbz x0, 35f
    ldp x0, x1, [sp, #160]
    bl SYM(k_utf8)
35: str x0, [sp, #288]              // diff_avail

4:  // ---- JSON / TOON ----
    cmp x23, #HMODE_JSON
    b.ne .hdif_text
    HS_OUT hs_d_j_act
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    HS_OUT hs_d_j_cur
    ldp x0, x1, [sp, #(304 + HM_TARGET)]
    bl SYM(out_quoted)
    ldr x9, [sp, #272]
    cbz x9, 41f
    HS_OUT hs_d_j_st_id
    b 42f
41: HS_OUT hs_d_j_st_df
42: ldr x9, [sp, #288]
    cbz x9, 43f
    HS_OUT hs_d_j_av_t
    b .hdif_ok
43: HS_OUT hs_d_j_av_f
    ldr x0, [sp, #256]
    bl SYM(out_u64)
    HS_OUT hs_d_j_bsz
    ldr x0, [sp, #264]
    bl SYM(out_u64)
    HS_OUT hs_t_rbrace_nl
    b .hdif_ok

.hdif_text:
    // Header: rich panel or plain "Diffing current ... vs ...\n"
    cmp x23, #HMODE_PLAIN
    b.eq 5f
    // Rich header panel
    add x0, sp, #192
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #192
    ADDR x1, hs_d_rich_c
    mov x2, #hs_d_rich_c_len
    bl hs_buf_put
    add x0, sp, #192
    ldp x1, x2, [sp, #128]
    bl hs_buf_put_clean
    add x0, sp, #192
    ADDR x1, hs_d_rich_b
    mov x2, #hs_d_rich_b_len
    bl hs_buf_put
    add x0, sp, #192
    ldp x1, x2, [sp, #96]
    bl hs_buf_put_clean
    add x0, sp, #192
    add x1, sp, #176
    bl hs_buf_finish_z
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #176]
    bl SYM(txt_of)
    mov x24, x0
    mov x0, #ST_BOLD
    ADDR x1, hs_d_title
    mov x2, #hs_d_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x24
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    cbnz x0, .hdif_ret
    b 6f
5:  HS_OUT hs_d_hdr1
    ldp x0, x1, [sp, #128]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_d_hdr2
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_d_hdr3

6:  // Body: fallback vs unified text diff
    ldr x9, [sp, #288]
    cbnz x9, .hdif_run_diff
    // Build fallback message
    ldr x0, [sp, #256]
    add x1, sp, #224
    bl hs_format_size
    ldr x0, [sp, #264]
    add x1, sp, #240
    bl hs_format_size
    add x0, sp, #192
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #192
    ldr x9, [sp, #272]
    cbz x9, 61f
    ADDR x1, hs_d_fb_id
    mov x2, #hs_d_fb_id_len
    b 62f
61: ADDR x1, hs_d_fb_df
    mov x2, #hs_d_fb_df_len
62: bl hs_buf_put
    add x0, sp, #192
    ADDR x1, hs_d_fb_mid
    mov x2, #hs_d_fb_mid_len
    bl hs_buf_put
    add x0, sp, #192
    ldr x9, [sp, #280]
    cbz x9, 63f
    ADDR x1, hs_d_fb_big
    mov x2, #hs_d_fb_big_len
    b 64f
63: ADDR x1, hs_d_fb_utf8
    mov x2, #hs_d_fb_utf8_len
64: bl hs_buf_put
    add x0, sp, #192
    ADDR x1, hs_d_fb_csz
    mov x2, #hs_d_fb_csz_len
    bl hs_buf_put
    add x0, sp, #192
    ldp x1, x2, [sp, #224]
    bl hs_buf_put
    add x0, sp, #192
    ADDR x1, hs_d_fb_bsz
    mov x2, #hs_d_fb_bsz_len
    bl hs_buf_put
    add x0, sp, #192
    ldp x1, x2, [sp, #240]
    bl hs_buf_put
    add x0, sp, #192
    ADDR x1, hs_d_fb_dot
    mov x2, #1
    bl hs_buf_put
    add x0, sp, #192
    add x1, sp, #176
    bl hs_buf_finish_z
    cmp x23, #HMODE_PLAIN
    b.eq 65f
    // Rich warning: ⚠ <msg>\n (both ST_WARNING)
    mov x0, #ST_WARNING
    ADDR x1, hs_d_warn_icon
    mov x2, #hs_d_warn_icon_len
    bl SYM(out_styled)
    mov x0, #1
    bl SYM(out_spaces)
    mov x0, #ST_WARNING
    ldp x1, x2, [sp, #176]
    bl SYM(out_styled)
    HS_OUT hs_t_nl
    b .hdif_ok
65: ldp x0, x1, [sp, #176]
    bl SYM(out_bytes)
    HS_OUT hs_t_nl
    b .hdif_ok

.hdif_run_diff:
    // Fast path: byte-identical -> empty diff
    ldr x9, [sp, #272]
    cbnz x9, .hdif_ident
    add x0, sp, #(304 + HM_TARGET)
    add x1, sp, #112
    add x2, sp, #144
    add x3, sp, #160
    add x4, sp, #176
    bl hs_unified_diff
    ldp x0, x1, [sp, #176]
    cbz x1, .hdif_ident
    mov x2, #1                      // sanitize_terminal_text (preserve \t, \n)
    bl SYM(out_clean)
    b .hdif_ok

.hdif_ident:
    cmp x23, #HMODE_PLAIN
    b.eq 7f
    bl SYM(out_success)
7:  HS_OUT hs_d_ident
    b .hdif_ok

.hdif_unread:                       // br has said by then what it is about to compare
    cmp x23, #HMODE_JSON
    b.eq .hdif_io_err
    cmp x23, #HMODE_PLAIN
    b.ne .hdif_not_mine
    bl hs_emit_io_errno             // an error empties what was put out, so its text comes first
    mov x24, x0
    cmn x24, #1
    b.eq .hdif_ret
    HS_OUT hs_d_hdr1
    ldp x0, x1, [sp, #128]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_d_hdr2
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_d_hdr3
    mov x0, x24
    b .hdif_ret
.hdif_io_err:
    bl hs_emit_io_errno
    b .hdif_ret
.hdif_not_mine:
    mov x0, #NOT_MINE
    b .hdif_ret
.hdif_ok:
    mov x0, #0
.hdif_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(304 + HM_SIZE + STAT_STRUCT)
    ret

// ============================================================================
// Section 6: `history restore`
// ============================================================================

// hs_with_extension(const STR *path, const uint8_t *ext_p, uint64_t ext_n, STR *out)
// Exact Rust Path::with_extension: replaces last extension in basename (not leading dot) with ".<ext>", NUL-terminated.
.p2align 2
hs_with_extension:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldp x19, x20, [x0]              // path_p, path_n
    mov x21, x1                     // ext_p
    mov x22, x2                     // ext_n
    mov x23, x3                     // out STR*

    // Find name_start = last '/' + 1 (or 0)
    mov x24, #0                     // name_start
    mov x9, x20
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 1b
    add x24, x9, #1

2:  // Scan backward from path_n - 1 down to name_start + 1 for '.'
    mov x25, x20                    // prefix_len (default: whole path)
    mov x9, x20
3:  cmp x9, x24
    b.ls 4f
    sub x9, x9, #1
    cmp x9, x24
    b.ls 4f                         // leading dot at name_start is NOT an extension
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.ne 3b
    mov x25, x9                     // found extension dot

4:  // Allocate prefix_len + 1 + ext_n + 1
    add x26, x25, x22
    add x26, x26, #1                // total_len
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // dst base
    mov x1, x19
    mov x2, x25
    bl hs_copy_n
    mov w9, #'.'
    strb w9, [x0], #1
    mov x1, x21
    mov x2, x22
    bl hs_copy_n
    strb wzr, [x0]
    stp x24, x26, [x23]

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hs_make_restore_tmp_path(const STR *target_path, uint64_t suffix_num, STR *out)
// Builds target_path.with_extension("jsonl.<suffix_num>.tmp").
.p2align 2
hs_make_restore_tmp_path:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79]:  HS_BUF
    // [sp, #80..95]:  ext STR
    mov x19, x0                     // target_path
    mov x20, x1                     // suffix_num
    mov x21, x2                     // out
    add x0, sp, #48
    mov x1, #48
    bl hs_buf_init
    add x0, sp, #48
    ADDR x1, hs_s_dot_jsonl
    add x1, x1, #1                  // "jsonl"
    mov x2, #5
    bl hs_buf_put
    add x0, sp, #48
    mov w1, #'.'
    bl hs_buf_put_byte
    add x0, sp, #48
    mov x1, x20
    bl hs_buf_put_u64
    add x0, sp, #48
    ADDR x1, hs_s_dot_tmp           // ".tmp"
    mov x2, #4
    bl hs_buf_put
    add x0, sp, #48
    add x1, sp, #80
    bl hs_buf_finish_z
    mov x0, x19
    ldp x1, x2, [sp, #80]
    mov x3, x21
    bl hs_with_extension
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// hs_buf_put_shell_quote(HS_BUF *b, const uint8_t *p, uint64_t n)
// Appends POSIX single-quoted string: '...', replacing ' with '"'"'.
.p2align 2
hs_buf_put_shell_quote:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // buf
    mov x20, x1                     // p
    mov x21, x2                     // n
    mov x0, x19
    mov w1, #'\''
    bl hs_buf_put_byte
    mov x22, #0
1:  cmp x22, x21
    b.hs 3f
    ldrb w1, [x20, x22]
    cmp w1, #'\''
    b.eq 2f
    mov x0, x19
    bl hs_buf_put_byte
    add x22, x22, #1
    b 1b
2:  mov x0, x19
    ADDR x1, hs_r_sq_esc
    mov x2, #hs_r_sq_esc_len
    bl hs_buf_put
    add x22, x22, #1
    b 1b
3:  mov x0, x19
    mov w1, #'\''
    bl hs_buf_put_byte
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hs_build_next_step(HX *hx, const STR *target_path, STR *out)
.p2align 2
hs_build_next_step:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..95]:   HS_BUF
    // [sp, #96..111]:  def_path STR
    // [sp, #112..127]: c_tgt STR
    // [sp, #128..143]: c_def STR
    mov x19, x0                     // hx
    mov x20, x1                     // target_path STR*
    mov x21, x2                     // out STR*

    // is_default = (target_path == beads_dir/issues.jsonl) || (canon(target_path) == canon(def_path))
    add x0, x19, #(HX_SETUP + SU_DIR)
    ADDR x1, hs_s_issues_jsonl
    add x2, sp, #96
    bl hs_path_join_c
    mov x22, #0                     // is_default
    ldr x9, [x20, #8]
    ldr x10, [sp, #104]
    cmp x9, x10
    b.ne 1f
    ldr x0, [x20]
    ldr x1, [sp, #96]
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, 2f
1:  mov x0, x20
    add x1, sp, #112
    bl hs_canon_file_or_self
    add x0, sp, #96
    add x1, sp, #128
    bl hs_canon_file_or_self
    ldr x9, [sp, #120]
    ldr x10, [sp, #136]
    cmp x9, x10
    b.ne 3f
    ldr x0, [sp, #112]
    ldr x1, [sp, #128]
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 3f
2:  mov x22, #1

3:  // is_external = !path_within(target_path, SU_DIR) && !path_within(target_path, HX_CANON_DIR)
    mov x0, x20
    add x1, x19, #(HX_SETUP + SU_DIR)
    bl hs_path_within
    cbnz x0, 4f
    mov x0, x20
    add x1, x19, #HX_CANON_DIR
    bl hs_path_within
4:  eor x23, x0, #1                 // is_external

    add x0, sp, #64
    mov x1, #192
    bl hs_buf_init
    cbnz x22, 5f
    add x0, sp, #64
    ADDR x1, hs_r_ns_env
    mov x2, #hs_r_ns_env_len
    bl hs_buf_put
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl hs_buf_put_shell_quote
    add x0, sp, #64
    mov w1, #' '
    bl hs_buf_put_byte
5:  add x0, sp, #64
    ADDR x1, hs_r_ns_cmd
    mov x2, #hs_r_ns_cmd_len
    bl hs_buf_put
    cbz x23, 6f
    add x0, sp, #64
    ADDR x1, hs_r_ns_ext
    mov x2, #hs_r_ns_ext_len
    bl hs_buf_put
6:  add x0, sp, #64
    mov x1, x21
    bl hs_buf_finish_z

    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// hs_meta_pend_cb(const uint8_t *row, uint64_t *has_pend): tree_walk callback checking sync_merge_pending_v1/v2
.p2align 2
hs_meta_pend_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL (24B)
    mov x19, x1                     // has_pend ptr
    mov x1, #0                      // col 0 = key
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #21
    b.ne 8f
    mov x0, x20
    ADDR x1, hs_s_pend1
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 7f
    mov x0, x20
    ADDR x1, hs_s_pend2
    mov x2, #21
    bl SYM(k_equal)
    cbz x0, 8f
7:  mov x9, #1
    str x9, [x19]
    mov x0, #1                      // stop walk
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hs_take_write_locks(HX *hx, HOLD *hold) -> 0 ok, or status / NOT_MINE (never leaves locks held on non-zero)
// Pre-checks existing DB (healthy, current schema, no sync_merge_pending_v1/v2) and rich_width before taking locks.
.p2align 2
hs_take_write_locks:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: has_pend u64
    // [sp, #64..]: STAT_STRUCT
    mov x19, x0                     // hx
    mov x20, x1                     // hold
    add x0, x19, #HX_SETUP
    mov x1, #0
    bl SYM(recover_startup)

    // If SU_DB exists, verify it is a healthy current-schema DB with no pending sync-merge receipt
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(HX_SETUP + SU_DB)]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 10f                        // no DB -> no pending merge / schema recovery
    tbnz x0, #63, .htwl_not_mine
    add x9, sp, #64
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .htwl_not_mine             // symlink/dir DB -> SyncConflict in br
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_LINKS_OFF]
#endif
    cmp w10, #1
    b.ne .htwl_not_mine
    mov w9, #1
    str w9, [x19, #(HX_SETUP + SU_HAS_DB)]
    add x0, x19, #HX_SETUP
    bl SYM(refused_of)
    add x0, x19, #HX_SETUP
    add x1, sp, #48
    bl SYM(file_db_shut)            // br opens it to write together with the locks: its words come behind them
    cbz x0, 9f
    mov x21, #1
    b 11f
9:  ldr x0, [x19, #(HX_SETUP + SU_DB)]
    bl SYM(file_is_foreign)
    cbnz x0, 10f                    // .. nor in a file that is no database
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x0, [x19, #(HX_SETUP + SU_DB)]
    mov x1, x21
    bl SYM(db_open)
    cbz x0, 05f
    // An older schema? The tracker found as other commands find it, which brings that up to date
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    str x9, [sp, #40]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    bl SYM(setup_open_said)
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #40]
    str x10, [x9, #CTX_FLAGS]
    cbnz x0, .htwl_not_mine
    ldr x0, [x19, #(HX_SETUP + SU_DB)]
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, .htwl_not_mine
05: mov x0, x21
    ldr w1, [x21, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, .htwl_not_mine
    str xzr, [sp, #48]
    mov x0, x21                     // zeros in the place of those keys: `br` can't tell whether a merge waits
    ldr w1, [x21, #DB_ROOT_IDX_METADATA_KEY]
    bl SYM(damage_is_zero_page)
    cbnz x0, .htwl_says
    mov x0, x21
    ldr w1, [x21, #DB_ROOT_METADATA]
    bl SYM(damage_is_zero_page)
    cbnz x0, .htwl_says
    mov x0, x21
    ldr w1, [x21, #DB_ROOT_METADATA]
    ADDR x2, hs_meta_pend_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    tbnz x0, #63, .htwl_not_mine
    ldr x9, [sp, #48]
    cbnz x9, .htwl_not_mine

10: mov x21, #0
11: // If rich mode, validate rich_width() BEFORE touching lock files
    ldr x9, [x19, #HX_MODE]
    cmp x9, #HMODE_RICH_MONO
    b.eq 1f
    cmp x9, #HMODE_RICH_COL
    b.ne 2f
1:  bl SYM(rich_width)
    tbnz x0, #63, .htwl_not_mine

2:  // Acquire HOLD_TWO (HOLD_WRITE | HOLD_DB), passing config lock_timeout if CLI didn't set one
    mov x0, #OPT_LOCK_TIMEOUT
    bl SYM(line_global)
    mov x1, #HOLD_TWO
    cbnz x0, 3f
    ldr x9, [x19, #HX_HAS_LOCK_TO]
    cbz x9, 3f
    ldr x10, [x19, #HX_LOCK_TO]
    str x10, [x20, #H_TIMEOUT_MS]
    orr x1, x1, #HOLD_USE_TIMEOUT
3:  add x0, x19, #HX_SETUP
    mov x2, x20
    bl SYM(hold_take)
    cbnz x0, .htwl_ret
    cbnz x21, 4f
    add x0, x19, #HX_SETUP          // the lease that br has next stays there as a file
    bl SYM(file_lease_left)
    mov x0, #0
    b .htwl_ret
4:
    mov x0, x20
    bl SYM(hold_drop)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    b .htwl_ret

.htwl_says:
    bl SYM(setup_no_db)
    lsl x1, x0, #1                  // DMG_NO_DB
    add x0, x19, #HX_SETUP
    bl SYM(damage_open_failed)
.htwl_not_mine:
    mov x0, #NOT_MINE
.htwl_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// hs_cmd_restore(HX *hx) -> exit status or NOT_MINE
.p2align 2
hs_cmd_restore:
    sub sp, sp, #(384 + HM_SIZE + H_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  fname STR
    // [sp, #112..127]: bak_path STR
    // [sp, #128..143]: target_name STR
    // [sp, #144..159]: parent STR
    // [sp, #160..175]: bak_data STR
    // [sp, #176..191]: cur_data STR
    // [sp, #192..207]: tmp_path STR
    // [sp, #208..223]: rb_path STR
    // [sp, #224..239]: next_step STR
    // [sp, #240..255]: msg / os_err STR
    // [sp, #256..271]: os_err2 STR
    // [sp, #272..303]: HS_BUF (32B)
    // [sp, #304]:      force u64
    // [sp, #312]:      target_exists u64
    // [sp, #320]:      has_rb u64
    // [sp, #328]:      pid u64
    // [sp, #336]:      tmp_fd i64
    // [sp, #344]:      rb_fd i64
    // [sp, #352]:      saved_err i64
    // [sp, #384..]:    HM (80B), HOLD (128B), STAT_STRUCT
    mov x19, x0                     // hx

    // Parse <FILE> and --force BEFORE acquiring locks
    ldr w9, [x19, #(HX_LINE + L_NWORDS)]
    cbz w9, .hres_not_mine
    ldr x10, [x19, #(HX_LINE + L_WORDS)]
    ldr x20, [x10]
    mov x0, x20
    bl hs_c_len
    stp x20, x0, [sp, #96]          // fname STR

    add x0, x19, #HX_LINE
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #304]              // force
    str xzr, [sp, #312]             // target_exists = 0
    str xzr, [sp, #320]             // has_rb = 0

    // Acquire HOLD_TWO locks (matching beads_rust startup lock)
    mov x0, x19
    add x1, sp, #(384 + HM_SIZE)
    bl hs_take_write_locks
    cbnz x0, .hres_ret

    // From here on, HOLD is active -> all exits must go via .hres_drop_ret!
    // 1. Validate .br_history dir
    add x0, x19, #HX_HIST_DIR
    bl hs_validate_hist_dir
    cmp x0, #1
    b.hi .hres_drop_ret
    tbnz x0, #63, .hres_drop_ret

    // 2. Load & verify backup + sidecar + target
    mov x0, x19
    ldp x1, x2, [sp, #96]
    add x3, sp, #112                // bak_path
    add x4, sp, #384                // hm
    bl hs_load_verified_backup
    cbnz x0, .hres_drop_ret

    // target_name = basename(hm.target)
    ldp x0, x1, [sp, #(384 + HM_TARGET)]
    add x2, sp, #128
    bl hs_basename

    // 3. Check target existence (follows symlinks like Path::exists)
    ldr x0, [sp, #(384 + HM_TARGET)]
    add x1, sp, #(384 + HM_SIZE + H_SIZE)
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    mov x9, #1
    str x9, [sp, #312]              // target_exists = 1
    ldr x10, [sp, #304]             // force
    cbnz x10, 1f
    // Current <target_name> exists. Use --force to overwrite.
    add x0, sp, #272
    mov x1, #128
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_e_cur_nf1
    mov x2, #hs_e_cur_nf1_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #128]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_cur_ex2
    mov x2, #hs_e_cur_ex2_len
    bl hs_buf_put
    b .hres_emit_cfg_drop

1:  // 4. Validate attempt-0 temp path before creating dirs or opening files
    bl SYM(sys_getpid)
    str x0, [sp, #328]              // pid
    add x0, sp, #(384 + HM_TARGET)
    ldr x1, [sp, #328]
    add x2, sp, #192                // tmp_path
    bl hs_make_restore_tmp_path
    mov x0, x19
    add x1, sp, #192
    ldr x9, [sp, #(384 + HM_FLAGS)]
    ubfx x2, x9, #2, #1             // HEF_IS_REL
    add x3, sp, #192
    bl hs_validate_target_path
    cbnz x0, .hres_drop_ret

    // 5. Ensure parent directory of target_path exists
    ldp x0, x1, [sp, #(384 + HM_TARGET)]
    add x2, sp, #144                // parent
    bl hs_dirname
    cbz x0, 2f
    ldp x0, x1, [sp, #144]
    bl hs_ensure_dirs
    tbnz x0, #63, .hres_io_drop

2:  // 6. Read backup file bytes
    ldr x0, [sp, #112]
    add x1, sp, #160                // bak_data
    bl hs_read_file_all
    tbnz x0, #63, .hres_io_drop

    // 7. Create unique temp restore file (up to MAX_TEMP_TRIES)
    mov x21, #0                     // attempt
.hres_tmp_loop:
    cmp x21, #MAX_TEMP_TRIES
    b.hs .hres_tmp_exhausted
    ldr x22, [sp, #328]             // pid
    cbz x21, 31f
    mov x9, #100
    mul x22, x22, x9
    add x22, x22, x21
31: add x0, sp, #(384 + HM_TARGET)
    mov x1, x22
    add x2, sp, #192
    bl hs_make_restore_tmp_path
    cbz x21, 32f                    // attempt 0 already validated
    mov x0, x19
    add x1, sp, #192
    ldr x9, [sp, #(384 + HM_FLAGS)]
    ubfx x2, x9, #2, #1
    add x3, sp, #192
    bl hs_validate_target_path
    cbnz x0, .hres_drop_ret
32: ldr x0, [sp, #192]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC)
    mov x2, #0666
    bl hs_open_retry
    tbz x0, #63, .hres_tmp_opened
    cmn x0, #E_EXIST
    b.ne .hres_io_drop
    // Check if existing temp path is a symlink -> Config error
    mov x0, #AT_FDCWD
    ldr x1, [sp, #192]
    add x2, sp, #(384 + HM_SIZE + H_SIZE)
    bl SYM(sys_statat)
    tbnz x0, #63, 33f
    add x9, sp, #(384 + HM_SIZE + H_SIZE)
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 33f
    add x0, sp, #272
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_e_tmp_ex
    mov x2, #hs_e_tmp_ex_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #192]
    bl hs_buf_put_clean
    b .hres_emit_cfg_drop
33: add x21, x21, #1
    b .hres_tmp_loop

.hres_tmp_exhausted:
    add x0, sp, #272
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_e_tmp_alloc
    mov x2, #hs_e_tmp_alloc_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #(384 + HM_TARGET)]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_squote
    mov x2, #1
    bl hs_buf_put
    b .hres_emit_cfg_drop

.hres_tmp_opened:
    str x0, [sp, #336]              // tmp_fd
    // Write backup bytes and fsync
    ldp x1, x2, [sp, #160]
    bl SYM(write_all)
    tbnz x0, #63, .hres_tmp_fail
    ldr x0, [sp, #336]
    bl hs_fsync_retry
    tbnz x0, #63, .hres_tmp_fail
    ldr x0, [sp, #336]
    bl SYM(sys_close)

    // 8. If force && target_exists: create rollback safety snapshot
    ldr x9, [sp, #304]
    cbz x9, .hres_commit
    ldr x9, [sp, #312]
    cbz x9, .hres_commit

    // Read current target bytes
    ldr x0, [sp, #(384 + HM_TARGET)]
    add x1, sp, #176                // cur_data
    bl hs_read_file_all
    tbnz x0, #63, .hres_unlink_tmp_io

    mov x21, #1                     // offset 1..=MAX_RB_TRIES
.hres_rb_loop:
    cmp x21, #MAX_RB_TRIES
    b.hi .hres_rb_exhausted
    ldr x22, [sp, #328]
    add x22, x22, x21
    add x0, sp, #(384 + HM_TARGET)
    mov x1, x22
    add x2, sp, #208                // rb_path
    bl hs_make_restore_tmp_path
    ldr x0, [sp, #208]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC)
    mov x2, #0666
    bl hs_open_retry
    tbz x0, #63, .hres_rb_opened
    cmn x0, #E_EXIST
    b.ne .hres_unlink_tmp_io
    add x21, x21, #1
    b .hres_rb_loop

.hres_rb_exhausted:
    ldr x0, [sp, #192]
    bl SYM(sys_unlink)
    add x0, sp, #272
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_e_rb_alloc
    mov x2, #hs_e_rb_alloc_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #(384 + HM_TARGET)]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_squote
    mov x2, #1
    bl hs_buf_put
    b .hres_emit_cfg_drop

.hres_rb_opened:
    str x0, [sp, #344]              // rb_fd
    ldp x1, x2, [sp, #176]
    bl SYM(write_all)
    tbnz x0, #63, .hres_rb_fail
    ldr x0, [sp, #344]
    bl hs_fsync_retry
    tbnz x0, #63, .hres_rb_fail
    ldr x0, [sp, #344]
    bl SYM(sys_close)
    ldp x0, x1, [sp, #208]
    bl hs_sync_parent_dir
    tbnz x0, #63, .hres_rb_sync_fail
    mov x9, #1
    str x9, [sp, #320]              // has_rb = 1

.hres_commit:
    // 9. Durable rename tmp_path -> target_path
    ldr x0, [sp, #192]
    ldr x1, [sp, #(384 + HM_TARGET)]
    bl SYM(sys_rename)
    tbnz x0, #63, .hres_rename_fail
    ldp x0, x1, [sp, #(384 + HM_TARGET)]
    bl hs_sync_parent_dir
    tbnz x0, #63, .hres_rename_fail

    // Success! Remove rollback snapshot if created, release locks
    ldr x9, [sp, #320]
    cbz x9, 4f
    ldr x0, [sp, #208]
    bl SYM(sys_unlink)
4:  add x0, sp, #(384 + HM_SIZE)
    bl SYM(hold_drop)

    // Build next_step and render output
    mov x0, x19
    add x1, sp, #(384 + HM_TARGET)
    add x2, sp, #224                // next_step
    bl hs_build_next_step

    ldr x23, [x19, #HX_MODE]
    cmp x23, #HMODE_JSON
    b.ne .hres_not_json
    HS_OUT hs_r_j_act
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    HS_OUT hs_r_j_tgt
    ldp x0, x1, [sp, #(384 + HM_TARGET)]
    bl SYM(out_quoted)
    HS_OUT hs_r_j_rest
    ldp x0, x1, [sp, #224]
    bl SYM(out_quoted)
    HS_OUT hs_r_j_notes
    mov x0, #0
    b .hres_ret

.hres_not_json:
    cmp x23, #HMODE_QUIET
    b.eq .hres_ok
    cmp x23, #HMODE_PLAIN
    b.eq .hres_plain

    // Rich panel
    add x0, sp, #272
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_r_txt1
    mov x2, #hs_r_txt1_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #96]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_r_txt2
    mov x2, #hs_r_txt2_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #128]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_r_txt_rich_dot
    mov x2, #hs_r_txt_rich_dot_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #224]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_r_txt_notes
    mov x2, #hs_r_txt_notes_len
    bl hs_buf_put
    add x0, sp, #272
    add x1, sp, #240
    bl hs_buf_finish_z
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #240]
    bl SYM(txt_of)
    mov x24, x0
    mov x0, #ST_BOLD
    ADDR x1, hs_r_title
    mov x2, #hs_r_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x24
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    b .hres_ret

.hres_plain:
    HS_OUT hs_r_txt1
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_r_txt2
    ldp x0, x1, [sp, #128]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_r_txt_next
    ldp x0, x1, [sp, #224]
    mov x2, #0
    bl SYM(out_clean)
    HS_OUT hs_r_txt_notes
    HS_OUT hs_t_nl
    b .hres_ok

.hres_tmp_fail:
    str x0, [sp, #352]
    ldr x0, [sp, #336]
    bl SYM(sys_close)
    ldr x0, [sp, #192]
    bl SYM(sys_unlink)
    ldr x0, [sp, #352]
    b .hres_io_drop

.hres_rb_fail:
    str x0, [sp, #352]
    ldr x0, [sp, #344]
    bl SYM(sys_close)
    ldr x0, [sp, #352]
.hres_rb_sync_fail:
    str x0, [sp, #352]
    ldr x0, [sp, #208]
    bl SYM(sys_unlink)
    ldr x0, [sp, #352]
.hres_unlink_tmp_io:
    str x0, [sp, #352]
    ldr x0, [sp, #192]
    bl SYM(sys_unlink)
    ldr x0, [sp, #352]
    b .hres_io_drop

.hres_rename_fail:
    str x0, [sp, #352]
    ldr x0, [sp, #192]
    bl SYM(sys_unlink)
    ldr x9, [sp, #320]              // has_rb
    cbnz x9, 5f
    ldr x0, [sp, #352]
    b .hres_io_drop
5:  // Format rename_err via error_os
    ldr x0, [sp, #352]
    add x1, sp, #240                // os_err
    bl SYM(error_os)
    tbnz x0, #63, .hres_drop_ret
    // Start message: "Failed to replace '<target>' with the restored backup: <os_err>"
    add x0, sp, #272
    mov x1, #256
    bl hs_buf_init
    add x0, sp, #272
    ADDR x1, hs_e_rep_1
    mov x2, #hs_e_rep_1_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #(384 + HM_TARGET)]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_rep_2
    mov x2, #hs_e_rep_2_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #240]
    bl hs_buf_put
    // Check if target still exists
    ldr x0, [sp, #(384 + HM_TARGET)]
    add x1, sp, #(384 + HM_SIZE + H_SIZE)
    bl SYM(sys_stat)
    tbz x0, #63, 52f
    // Target missing -> attempt rollback rename
    ldr x0, [sp, #208]
    ldr x1, [sp, #(384 + HM_TARGET)]
    bl SYM(sys_rename)
    tbnz x0, #63, 51f
    ldp x0, x1, [sp, #(384 + HM_TARGET)]
    bl hs_sync_parent_dir
    tbnz x0, #63, 51f
    add x0, sp, #272
    ADDR x1, hs_e_rep_restored
    mov x2, #hs_e_rep_restored_len
    bl hs_buf_put
    b .hres_emit_cfg_drop
51: add x1, sp, #256                // os_err2
    bl SYM(error_os)
    tbnz x0, #63, .hres_drop_ret
    add x0, sp, #272
    ADDR x1, hs_e_rep_rb_fail1
    mov x2, #hs_e_rep_rb_fail1_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #208]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_rep_rb_fail2
    mov x2, #hs_e_rep_rb_fail2_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #256]
    bl hs_buf_put
    b .hres_emit_cfg_drop
52: add x0, sp, #272
    ADDR x1, hs_e_rep_kept1
    mov x2, #hs_e_rep_kept1_len
    bl hs_buf_put
    add x0, sp, #272
    ldp x1, x2, [sp, #208]
    bl hs_buf_put_clean
    add x0, sp, #272
    ADDR x1, hs_e_rep_kept2
    mov x2, #hs_e_rep_kept2_len
    bl hs_buf_put
    b .hres_emit_cfg_drop

.hres_emit_cfg_drop:
    add x0, sp, #272
    add x1, sp, #240
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #240]
    bl SYM(error_config)
    b .hres_drop_ret

.hres_io_drop:
    bl hs_emit_io_errno
.hres_drop_ret:
    mov x28, x0
    add x0, sp, #(384 + HM_SIZE)
    bl SYM(hold_drop)
    mov x0, x28
    b .hres_ret

.hres_not_mine:
    mov x0, #NOT_MINE
    b .hres_ret
.hres_ok:
    mov x0, #0
.hres_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(384 + HM_SIZE + H_SIZE + STAT_STRUCT)
    ret

// ============================================================================
// Section 7: `history prune`
// ============================================================================

// hs_remove_backup_artifacts(const STR *bak_path, uint64_t wrap_err) -> 0 ok, or br exit status / NOT_MINE
// Deletes bak_path (.jsonl) then bak_path + ".meta.json" (files or symlinks only).
// If wrap_err == 1, wraps inner Config/Io error in "Failed to delete backup '<bak_path>': <inner>" (Phase 1).
.p2align 2
hs_remove_backup_artifacts:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]:   HS_BUF
    // [sp, #80..95]:   meta_path STR
    // [sp, #96..111]:  msg STR
    // [sp, #112..127]: os_err STR
    // [sp, #160..]:    STAT_STRUCT
    mov x19, x0                     // bak_path STR*
    mov x20, x1                     // wrap_err

    // 1. Delete bak_path if present
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #160
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, .hrba_io
    add x9, sp, #160
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 11f
    cmp w10, #S_IFLNK
    b.eq 11f
    // Non-regular backup file
    mov x21, #0                     // 0 = backup file
    mov x22, x19                    // offending path STR*
    b .hrba_nonreg
11: ldr x0, [x19]
    bl SYM(sys_unlink)
    cbz x0, 2f
    cmn x0, #E_NOENT
    b.ne .hrba_io

2:  // 2. Build meta_path = bak_path + ".meta.json" and delete if present
    ldp x9, x10, [x19]
    add x0, x10, #11
    bl SYM(arena_alloc)
    mov x21, x0
    ldp x1, x2, [x19]
    bl hs_copy_n
    ADDR x1, hs_s_dot_meta
    mov x2, #10
    bl hs_copy_n
    strb wzr, [x0]
    sub x9, x0, x21
    stp x21, x9, [sp, #80]          // meta_path STR

    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #160
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .hrba_ok
    tbnz x0, #63, .hrba_io
    add x9, sp, #160
    HS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 21f
    cmp w10, #S_IFLNK
    b.eq 21f
    // Non-regular metadata file
    mov x21, #1                     // 1 = backup metadata
    add x22, sp, #80
    b .hrba_nonreg
21: ldr x0, [sp, #80]
    bl SYM(sys_unlink)
    cbz x0, .hrba_ok
    cmn x0, #E_NOENT
    b.eq .hrba_ok

.hrba_io:
    cbz x20, 31f
    add x1, sp, #112
    bl SYM(error_os)
    tbnz x0, #63, .hrba_ret
    add x0, sp, #48
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #48
    ADDR x1, hs_e_del_1
    mov x2, #hs_e_del_1_len
    bl hs_buf_put
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl hs_buf_put
    add x0, sp, #48
    ADDR x1, hs_e_del_io
    mov x2, #hs_e_del_io_len
    bl hs_buf_put
    add x0, sp, #48
    ldp x1, x2, [sp, #112]
    bl hs_buf_put
    add x0, sp, #48
    add x1, sp, #96
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .hrba_ret
31: bl hs_emit_io_errno
    b .hrba_ret

.hrba_nonreg:
    add x0, sp, #48
    mov x1, #256
    bl hs_buf_init
    cbz x20, 41f
    add x0, sp, #48
    ADDR x1, hs_e_del_1
    mov x2, #hs_e_del_1_len
    bl hs_buf_put
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl hs_buf_put
    add x0, sp, #48
    ADDR x1, hs_e_del_cfg
    mov x2, #hs_e_del_cfg_len
    bl hs_buf_put
41: add x0, sp, #48
    cbnz x21, 42f
    ADDR x1, hs_e_hfile_1
    mov x2, #hs_e_hfile_1_len
    b 43f
42: ADDR x1, hs_e_hmeta_1
    mov x2, #hs_e_hmeta_1_len
43: bl hs_buf_put
    add x0, sp, #48
    ldp x1, x2, [x22]
    bl hs_buf_put
    add x0, sp, #48
    ADDR x1, hs_e_hbak_reg
    mov x2, #hs_e_hbak_reg_len
    bl hs_buf_put
    add x0, sp, #48
    add x1, sp, #96
    bl hs_buf_finish_z
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .hrba_ret

.hrba_ok:
    mov x0, #0
.hrba_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// hs_entry_older_path(const HE *a, const HE *b) -> 1 if a comes before b in oldest-first (sec ASC, ns ASC, full_path ASC)
.p2align 2
hs_entry_older_path:
    ldr x2, [x0, #HE_SEC]
    ldr x3, [x1, #HE_SEC]
    cmp x2, x3
    b.lt 7f
    b.gt 8f
    ldr w2, [x0, #HE_NS]
    ldr w3, [x1, #HE_NS]
    cmp w2, w3
    b.lo 7f
    b.hi 8f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x0, #HE_FULL_PATH
    add x1, x1, #HE_FULL_PATH
    bl SYM(k_compare)
    cmp x0, #0
    cset x0, lt
    ldp x29, x30, [sp], #16
    ret
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hs_sort_ptrs_oldest(HE **ptrs, uint64_t count): insertion sort ascending by (sec, ns, full_path)
.p2align 2
hs_sort_ptrs_oldest:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ptrs
    mov x20, x1                     // count
    mov x21, #1                     // i = 1
1:  cmp x21, x20
    b.hs 8f
    ldr x22, [x19, x21, lsl #3]     // key = ptrs[i]
    mov x23, x21                    // j = i
2:  cbz x23, 3f
    sub x9, x23, #1
    mov x0, x22
    ldr x1, [x19, x9, lsl #3]
    bl hs_entry_older_path
    cbz x0, 3f
    sub x9, x23, #1
    ldr x10, [x19, x9, lsl #3]
    str x10, [x19, x23, lsl #3]
    mov x23, x9
    b 2b
3:  str x22, [x19, x23, lsl #3]
    add x21, x21, #1
    b 1b
8:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
9:  ret

// hs_cmd_prune(HX *hx) -> exit status or NOT_MINE
.p2align 2
hs_cmd_prune:
    sub sp, sp, #(256 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:       keep u64 (default 100)
    // [sp, #104]:      has_older u64
    // [sp, #112]:      older_days u64
    // [sp, #120]:      has_max_bytes u64
    // [sp, #128]:      max_bytes u64
    // [sp, #136]:      arr HE*
    // [sp, #144]:      count u64
    // [sp, #152]:      cut_sec i64
    // [sp, #160]:      cut_ns u64
    // [sp, #168]:      deleted u64
    // [sp, #176]:      kc_arr KC*
    // [sp, #184]:      kc_len u64
    // [sp, #192..223]: HS_BUF (32B)
    // [sp, #224..239]: body STR
    // [sp, #256..]:    HOLD (128B)
    mov x19, x0                     // hx

    // Parse options BEFORE taking locks
    mov x9, #100
    str x9, [sp, #96]               // keep = 100
    str xzr, [sp, #104]             // has_older = 0
    str xzr, [sp, #112]
    str xzr, [sp, #120]             // has_max_bytes = 0
    str xzr, [sp, #128]
    str xzr, [sp, #168]             // deleted = 0

    add x0, x19, #HX_LINE
    mov w1, #OPT_KEEP
    bl SYM(line_value)
    cbz x0, 1f
    mov x20, x0
    bl hs_c_len
    mov x1, x0
    mov x0, x20
    add x2, sp, #96
    bl hs_parse_u64_exact
    cbnz x0, .hpr_not_mine

1:  add x0, x19, #HX_LINE
    mov w1, #OPT_OLDER_THAN
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    bl hs_c_len
    mov x1, x0
    mov x0, x20
    add x2, sp, #112
    bl hs_parse_u64_exact
    cbnz x0, .hpr_not_mine
    mov x9, #1
    str x9, [sp, #104]

2:  add x0, x19, #HX_LINE
    mov w1, #OPT_MAX_BYTES
    bl SYM(line_value)
    cbz x0, 3f
    mov x20, x0
    bl hs_c_len
    mov x1, x0
    mov x0, x20
    add x2, sp, #128
    bl hs_parse_u64_exact
    cbnz x0, .hpr_not_mine
    mov x9, #1
    str x9, [sp, #120]

3:  // Acquire HOLD_TWO locks
    mov x0, x19
    add x1, sp, #256
    bl hs_take_write_locks
    cbnz x0, .hpr_ret

    // Scan backups (validates .br_history dir too)
    add x0, x19, #(HX_SETUP + SU_DIR)
    add x1, x19, #HX_HIST_DIR
    add x2, sp, #136
    add x3, sp, #144
    bl hs_scan_backups
    cbnz x0, .hpr_drop_ret

    ldr x20, [sp, #136]             // arr
    ldr x21, [sp, #144]             // count
    cbz x21, .hpr_done_io

    // Compute cutoff for --older-than
    ldr x9, [sp, #104]
    cbz x9, 4f
    ADDR x10, SYM(g_ctx)
    ldr x11, [x10, #CTX_NOW_SEC]
    ldr x12, [x10, #CTX_NOW_NSEC]
    ldr x13, [sp, #112]             // older_days
    ADDR x14, hs_const_maxdays
    ldr x14, [x14]
    cmp x13, x14
    csel x13, x13, x14, ls
    ADDR x14, hs_const_86400
    ldr x14, [x14]
    mul x13, x13, x14
    sub x11, x11, x13
    str x11, [sp, #152]             // cut_sec
    str x12, [sp, #160]             // cut_ns

4:  // Allocate per-target_key counter table (count * KC_SIZE)
    lsl x0, x21, #5
    bl SYM(arena_alloc)
    str x0, [sp, #176]              // kc_arr
    str xzr, [sp, #184]             // kc_len

    // ---- Phase 1: per-target_key keep count + age cutoff ----
    mov x22, #0                     // i = 0
.hpr_p1:
    cmp x22, x21
    b.hs .hpr_p2
    mov x9, #HE_STRUCT_SZ
    mul x10, x22, x9
    add x23, x20, x10               // entry

    // Lookup entry.tkey in kc_arr[0..kc_len)
    ldr x24, [sp, #176]
    ldr x25, [sp, #184]
    mov x26, #0                     // k
    mov x27, #0                     // group idx for this entry
41: cmp x26, x25
    b.hs 42f
    add x28, x24, x26, lsl #5       // &kc[k]
    ldr x9, [x28, #(KC_KEY + 8)]
    ldr x10, [x23, #(HE_TKEY + 8)]
    cmp x9, x10
    b.ne 415f
    ldr x0, [x28, #KC_KEY]
    ldr x1, [x23, #HE_TKEY]
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, 43f
415: add x26, x26, #1
    b 41b
42: // Insert new target_key with count = 1, idx = 0
    add x28, x24, x25, lsl #5
    ldp x9, x10, [x23, #HE_TKEY]
    stp x9, x10, [x28, #KC_KEY]
    mov x11, #1
    str x11, [x28, #KC_COUNT]
    add x25, x25, #1
    str x25, [sp, #184]
    mov x27, #0
    b 44f
43: ldr x27, [x28, #KC_COUNT]
    add x9, x27, #1
    str x9, [x28, #KC_COUNT]

44: // Prune if idx >= keep || (has_older && entry < cutoff)
    ldr x9, [sp, #96]               // keep
    cmp x27, x9
    b.hs 45f
    ldr x9, [sp, #104]              // has_older
    cbz x9, 49f
    ldr x10, [x23, #HE_SEC]
    ldr x11, [sp, #152]             // cut_sec
    cmp x10, x11
    b.lt 45f
    b.gt 49f
    ldr w10, [x23, #HE_NS]
    ldr x11, [sp, #160]             // cut_ns
    cmp x10, x11
    b.hs 49f

45: // Delete backup artifacts (Phase 1 wraps errors)
    ldr w9, [x23, #HE_FLAGS]
    orr w9, w9, #HEF_PRUNED
    str w9, [x23, #HE_FLAGS]
    add x0, x23, #HE_FULL_PATH
    mov x1, #1
    bl hs_remove_backup_artifacts
    cbnz x0, .hpr_drop_ret
    ldr x9, [sp, #168]
    add x9, x9, #1
    str x9, [sp, #168]

49: add x22, x22, #1
    b .hpr_p1

.hpr_p2:
    // ---- Phase 2: global logical-byte budget (verified backups, including protected) ----
    ldr x9, [sp, #120]              // has_max_bytes
    cbz x9, .hpr_done_io

    // Allocate pointer array surv[count]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // surv ptrs
    mov x25, #0                     // nsurv
    mov x26, #0                     // total_bytes (saturating)
    mov x22, #0                     // i = 0
51: cmp x22, x21
    b.hs 53f
    mov x9, #HE_STRUCT_SZ
    mul x10, x22, x9
    add x23, x20, x10
    ldr w11, [x23, #HE_FLAGS]
    mov w12, #(HEF_PRUNED | HEF_VERIFIED)
    and w11, w11, w12
    cmp w11, #HEF_VERIFIED
    b.ne 52f
    str x23, [x24, x25, lsl #3]
    add x25, x25, #1
    // pair_size = saturating_add(fsize, meta_size)
    ldr x12, [x23, #HE_FSIZE]
    ldr x13, [x23, #HE_META_SIZE]
    adds x12, x12, x13
    b.cc 515f
    mov x12, #-1
515: adds x26, x26, x12
    b.cc 52f
    mov x26, #-1
52: add x22, x22, #1
    b 51b

53: cmp x25, #2
    b.lo .hpr_done_io
    mov x0, x24
    mov x1, x25
    bl hs_sort_ptrs_oldest

    ldr x27, [sp, #128]             // max_bytes
    mov x22, #0                     // k = 0 (delete oldest first)
54: cmp x26, x27
    b.ls .hpr_done_io
    sub x9, x25, x22                // remaining
    cmp x9, #1
    b.ls .hpr_done_io
    ldr x23, [x24, x22, lsl #3]     // entry to delete
    add x0, x23, #HE_FULL_PATH
    mov x1, #0                      // Phase 2 does NOT wrap in "Failed to delete backup"
    bl hs_remove_backup_artifacts
    cbnz x0, .hpr_drop_ret
    // total_bytes = saturating_sub(total_bytes, pair_size)
    ldr x12, [x23, #HE_FSIZE]
    ldr x13, [x23, #HE_META_SIZE]
    adds x12, x12, x13
    b.cc 545f
    mov x12, #-1
545: subs x26, x26, x12
    csel x26, x26, xzr, hs
    ldr x9, [sp, #168]
    add x9, x9, #1
    str x9, [sp, #168]
    add x22, x22, #1
    b 54b

.hpr_done_io:
    add x0, sp, #256
    bl SYM(hold_drop)

    // Render output
    ldr x22, [x19, #HX_MODE]
    cmp x22, #HMODE_JSON
    b.ne .hpr_not_json
    HS_OUT hs_p_j_act
    ldr x0, [sp, #168]
    bl SYM(out_u64)
    HS_OUT hs_p_j_keep
    ldr x0, [sp, #96]
    bl SYM(out_u64)
    HS_OUT hs_p_j_old
    ldr x9, [sp, #104]
    cbz x9, 61f
    ldr x0, [sp, #112]
    bl SYM(out_u64)
    b 62f
61: HS_OUT hs_p_j_null
62: HS_OUT hs_p_j_mb
    ldr x9, [sp, #120]
    cbz x9, 63f
    ldr x0, [sp, #128]
    bl SYM(out_u64)
    b 64f
63: HS_OUT hs_p_j_null
64: HS_OUT hs_t_rbrace_nl
    mov x0, #0
    b .hpr_ret

.hpr_not_json:
    cmp x22, #HMODE_QUIET
    b.eq .hpr_ok
    cmp x22, #HMODE_PLAIN
    b.eq .hpr_plain

    // Rich panel
    add x0, sp, #192
    mov x1, #192
    bl hs_buf_init
    add x0, sp, #192
    ADDR x1, hs_p_txt1
    mov x2, #hs_p_txt1_len
    bl hs_buf_put
    add x0, sp, #192
    ldr x1, [sp, #168]
    bl hs_buf_put_u64
    add x0, sp, #192
    ADDR x1, hs_p_txt2
    mov x2, #hs_p_txt2_len
    bl hs_buf_put
    add x0, sp, #192
    ADDR x1, hs_p_crit1
    mov x2, #hs_p_crit1_len
    bl hs_buf_put
    add x0, sp, #192
    ldr x1, [sp, #96]
    bl hs_buf_put_u64
    ldr x9, [sp, #104]
    cbz x9, 71f
    add x0, sp, #192
    ADDR x1, hs_p_crit_old1
    mov x2, #hs_p_crit_old1_len
    bl hs_buf_put
    add x0, sp, #192
    ldr x1, [sp, #112]
    bl hs_buf_put_u64
    add x0, sp, #192
    ADDR x1, hs_p_crit_old2
    mov x2, #hs_p_crit_old2_len
    bl hs_buf_put
    b 72f
71: add x0, sp, #192
    ADDR x1, hs_p_crit_new
    mov x2, #hs_p_crit_new_len
    bl hs_buf_put
72: ldr x9, [sp, #120]
    cbz x9, 73f
    add x0, sp, #192
    ADDR x1, hs_p_budg1
    mov x2, #hs_p_budg1_len
    bl hs_buf_put
    add x0, sp, #192
    ldr x1, [sp, #128]
    bl hs_buf_put_u64
    add x0, sp, #192
    ADDR x1, hs_p_budg2
    mov x2, #hs_p_budg2_len
    bl hs_buf_put
73: add x0, sp, #192
    add x1, sp, #224
    bl hs_buf_finish_z
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #224]
    bl SYM(txt_of)
    mov x24, x0
    mov x0, #ST_BOLD
    ADDR x1, hs_p_title
    mov x2, #hs_p_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x24
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    b .hpr_ret

.hpr_plain:
    HS_OUT hs_p_txt1
    ldr x0, [sp, #168]
    bl SYM(out_u64)
    HS_OUT hs_p_txt2
    HS_OUT hs_t_nl
    b .hpr_ok

.hpr_drop_ret:
    mov x28, x0
    add x0, sp, #256
    bl SYM(hold_drop)
    mov x0, x28
    b .hpr_ret

.hpr_not_mine:
    mov x0, #NOT_MINE
    b .hpr_ret
.hpr_ok:
    mov x0, #0
.hpr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(256 + H_SIZE)
    ret

// ============================================================================
// Section 8: Public entry point `cmd_history`
// ============================================================================

// int64_t cmd_history(void): handles `br history`, `history list`, `history diff`, `history restore`, `history prune`.
// Returns 0 on success, br's exit status (1..8) after emitting br's error, or NOT_MINE before any side effect.
FN(cmd_history)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    // 1. Refuse if RUST_LOG is set and non-empty
    ADDR x0, hs_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .ch_not_mine

1:  // 2. Refuse if port-only --jsonl was passed
    mov x0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .ch_not_mine

    // 3. Verify command ID is one of CMD_HISTORY*
    bl SYM(line_cmd_id)
    mov x20, x0
    cmp x20, #CMD_HISTORY
    b.eq 2f
    cmp x20, #CMD_HISTORY_LIST
    b.eq 2f
    cmp x20, #CMD_HISTORY_DIFF
    b.eq 2f
    cmp x20, #CMD_HISTORY_RESTORE
    b.eq 2f
    cmp x20, #CMD_HISTORY_PRUNE
    b.ne .ch_not_mine

2:  // 4. Allocate zeroed HX context in arena
    mov x0, #HX_STRUCT_SZ
    bl SYM(arena_alloc)
    mov x19, x0
    str x20, [x19, #HX_CMD]

    // 5. Parse command options/words into hx->line
    mov x0, x20
    add x1, x19, #HX_LINE
    bl SYM(line_command)
    cbnz x0, .ch_not_mine

    // 6. Determine output mode: JSON/TOON > QUIET > RICH/PLAIN
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tst x10, #F_JSON
    b.eq 3f
    mov x11, #HMODE_JSON
    str x11, [x19, #HX_MODE]
    b 5f
3:  tst x10, #F_QUIET
    b.eq 4f
    mov x11, #HMODE_QUIET
    str x11, [x19, #HX_MODE]
    b 5f
4:  bl SYM(rich_mode)
    tbnz x0, #63, .ch_not_mine
    str x0, [x19, #HX_MODE]

5:  // 7. Discover .beads directory and resolve DB/JSONL paths
    mov x0, x19
    bl hs_discover
    cbnz x0, .ch_ret

    // 8. Dispatch to subcommand handler
    cmp x20, #CMD_HISTORY_DIFF
    b.eq 6f
    cmp x20, #CMD_HISTORY_RESTORE
    b.eq 7f
    cmp x20, #CMD_HISTORY_PRUNE
    b.eq 8f
    mov x0, x19
    bl hs_cmd_list
    b .ch_ret
6:  mov x0, x19
    bl hs_cmd_diff
    b .ch_ret
7:                                  // both change something
8:  sub sp, sp, #16
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 9f
    add x0, x19, #HX_SETUP           // with --no-db it asks first what stands in the database's place. Without, that was at the start
    mov x1, sp
    bl SYM(file_check_db_leaf_err)
    cbz x0, 9f
    ldp x0, x1, [sp]
    add sp, sp, #16
    bl SYM(error_config)
    b .ch_ret
9:  add x0, x19, #HX_SETUP
    mov x1, sp
    bl SYM(file_db_shut)
    cbz x0, 95f
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    mov x0, x19
    bl hs_take_write_locks          // .. which says why not
    add sp, sp, #16
    cbnz x0, .ch_ret
    b .ch_not_mine
95: add x0, x19, #HX_SETUP           // it opens the database before it deletes or looks for anything
    mov x1, sp
    bl SYM(file_lease_refused)
    add sp, sp, #16
    cbz x0, 97f
    mov w9, #1                      // of version 19, so it is there
    str w9, [x19, #(HX_SETUP + SU_HAS_DB)]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_NO_DB          // that makes no difference here
    str x10, [x9, #CTX_FLAGS]
    add x0, x19, #HX_SETUP
    bl SYM(file_change_refused)
    b .ch_ret
97: cmp x20, #CMD_HISTORY_RESTORE
    b.eq 10f
    mov x0, x19
    bl hs_cmd_prune
    b .ch_ret
10: mov x0, x19
    bl hs_cmd_restore
    b .ch_ret

.ch_not_mine:
    mov x0, #NOT_MINE
.ch_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(cmd_history)

NOTE_STACK
