// cmd_config.S (arm64): `br config set` and `br config delete` / `unset` (SPEC.md S24.12-S24.13; lane 6, fta-fyk.5.8).
// Mutates project (.beads/config.yaml) or user (~/.config/beads/config.yaml, ~/.config/bd/config.yaml,
// ~/.beads/config.yaml) YAML via setup.S yaml_parse + exact IndexMap/serde_norway swap-remove & formatting,
// and deletes matching rows from SQLite `config` table (+ `idx_config_key`) on `config delete`.
// `config list`, `get`, `schema`, `path`, `edit` return NOT_MINE until wired.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

#define S_IFMT   0xF000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000

// YAML_NODE / YAML_ENTRY offsets from setup.S (api.h)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YN_KIND     0
#define YN_DATA     8
#define YN_LEN      16
#define YN_FLAGS    24
#define YN_SIZE     32

#define YE_KEY_P    0
#define YE_KEY_N    8
#define YE_IS_STR   16
#define YE_VAL      32
#define YE_SIZE     64

// Mutable config YAML tree node (CN_NODE, 32 bytes)
#define CN_NULL     0
#define CN_BOOL     1
#define CN_NUM      2
#define CN_STR      3
#define CN_SEQ      4
#define CN_MAP      5
#define CN_KIND     0       // u64
#define CN_DATA     8       // u64 (bool 0/1, str ptr, CN_NODE*, or CN_KV*)
#define CN_LEN      16      // u64 (str len, seq count, or map count)
#define CN_CAP      24      // u64 (allocated capacity for mutable map)
#define CN_SIZE     32

// Map entry (CN_KV, 48 bytes)
#define CK_KEY      0       // STR (16)
#define CK_VAL      16      // CN_NODE (32)
#define CK_SIZE     48

// Growable byte buffer (CF_BUF, 24 bytes -> 32 aligned)
#define CB_PTR      0
#define CB_LEN      8
#define CB_CAP      16
#define CB_SIZE     32

// External-project delete target record (16 bytes: parent CN_NODE*, entry key STR* or index)
#define DT_PARENT   0       // CN_NODE *
#define DT_KEY      8       // STR (16 bytes)
#define DT_SIZE     24

// DB matching row entry (24 bytes: rowid + key STR)
#define DR_DEL_ID   0       // i64 rowid
#define DR_DEL_KEY  8       // STR (16 bytes)
#define DR_DEL_SIZE 24

// DB walk context for config delete (48 bytes)
#define DW_TARGET   0       // STR (16)
#define DW_ITEMS    16      // DR_DEL *
#define DW_COUNT    24      // u64
#define DW_CAP      32      // u64
#define DW_SIZE     48

RODATA
cf_env_rust_log:  .asciz "RUST_LOG="
cf_env_home:      .asciz "HOME="
cf_env_beads_dir: .asciz "BEADS_DIR="
cf_env_bd_db:     .asciz "BD_DB="
cf_env_bd_db2:    .asciz "BD_DATABASE="
cf_env_beads_db:  .asciz "BEADS_DB="

cf_s_dot:         .asciz "."
cf_s_beads:       .ascii ".beads"
cf_s_ubeads:      .ascii "_beads"
cf_s_git:         .ascii ".git"
cf_s_cfg_yaml:    .ascii "config.yaml"
cf_s_dot_cfg:     .ascii ".config"
cf_s_cfg_beads:   .ascii ".config" SEP_S "beads"
cf_s_usr_beads:   .ascii ".config" SEP_S "beads" SEP_S "config.yaml"
cf_s_usr_bd:      .ascii ".config" SEP_S "bd" SEP_S "config.yaml"
cf_s_usr_legacy:  .ascii ".beads" SEP_S "config.yaml"

cf_s_ext_u:       .ascii "external_projects"
cf_s_ext_h:       .ascii "external-projects"
cf_s_ext_u_dot:   .ascii "external_projects."
cf_s_ext_h_dot:   .ascii "external-projects."
cf_s_issue_pfx:   .ascii "issue_prefix"
cf_s_true:        .ascii "true"
cf_s_false:       .ascii "false"
cf_s_null:        .ascii "null"
cf_s_Null:        .ascii "Null"
cf_s_NULL:        .ascii "NULL"
cf_s_True:        .ascii "True"
cf_s_TRUE:        .ascii "TRUE"
cf_s_False:       .ascii "False"
cf_s_FALSE:       .ascii "FALSE"
cf_s_tilde:       .ascii "~"
cf_s_dash3:       .ascii "---"
cf_s_dot3:        .ascii "..."
cf_s_dinf:        .ascii ".inf"
cf_s_dnan:        .ascii ".nan"
cf_s_inf:         .ascii "inf"
cf_s_infinity:    .ascii "infinity"
cf_s_nan:         .ascii "nan"
cf_s_zero:        .ascii "0"
cf_s_empty_map:   .ascii "{}\n"

cf_f_config:      .asciz "config"
TEXT_LIT cf_e_nargs,     "Invalid number of arguments"
TEXT_LIT cf_e_fmt,       "Invalid format. Use: --set key=value or --set key value"
TEXT_LIT cf_e_pfx1,      "issue_prefix "
TEXT_LIT cf_e_pfx2,      " contains no usable ASCII letters, digits, or separators"
TEXT_LIT cf_e_sym,       "Refusing to edit config through symbolic link: "
TEXT_LIT cf_e_nonreg,    "Config path is not a regular file: "
TEXT_LIT cf_e_home,      "HOME environment variable not set"
TEXT_LIT cf_e_quote,     "Invalid EDITOR/VISUAL command: missing closing quote"
TEXT_LIT cf_e_no_ed,     "EDITOR/VISUAL command cannot be empty"
TEXT_LIT cf_e_ed1,       "Unsupported editor '"
TEXT_LIT cf_e_ed2,       "'. Set EDITOR or VISUAL to one of: code, code-insiders, codium, cursor, cursor-insiders, emacs, emacsclient, helix, hx, neovide, nvim, mate, micro, nano, notepad, notepad++, pico, subl, true, vi, vim, vscodium, zed"
#ifdef OS_WIN
TEXT_LIT cf_t_ed_ended,  "Editor exited with status: exit code: "
#else
TEXT_LIT cf_t_ed_ended,  "Editor exited with status: exit status: "
#endif
TEXT_LIT cf_t_ed_sig,    "Editor exited with status: signal: "
TEXT_LIT cf_t_ed_open,   " ("
TEXT_LIT cf_t_ed_close,  ")"
TEXT_LIT cf_t_ed_core,   " (core dumped)"
TEXT_LIT cf_y_default,   "# br configuration\n# See `br config list` for available options\n\n# Issue ID prefix\n# issue_prefix: br\n\n# Default priority for new issues (0-4)\n# default_priority: 2\n\n# Default issue type\n# default_type: task\n"
cf_env_editor:    .asciz "EDITOR="
cf_env_visual:    .asciz "VISUAL="
cf_ed_vi:         .asciz "vi"
cf_editors:                         // the only programs that `br` takes for an editor. One behind the other, and an empty one
    .asciz "code"
    .asciz "code-insiders"
    .asciz "codium"
    .asciz "cursor"
    .asciz "cursor-insiders"
    .asciz "emacs"
    .asciz "emacsclient"
    .asciz "helix"
    .asciz "hx"
    .asciz "nvim"
    .asciz "neovide"
    .asciz "mate"
    .asciz "micro"
    .asciz "nano"
    .asciz "notepad"
    .asciz "notepad++"
    .asciz "pico"
    .asciz "subl"
    .asciz "true"
    .asciz "vi"
    .asciz "vim"
    .asciz "vscodium"
    .asciz "zed"
    .byte 0
cf_signals:                         // their names, from 1 to 31
    .asciz "SIGHUP"
    .asciz "SIGINT"
    .asciz "SIGQUIT"
    .asciz "SIGILL"
    .asciz "SIGTRAP"
    .asciz "SIGABRT"
#ifdef OS_MAC
    .asciz "SIGEMT"
    .asciz "SIGFPE"
    .asciz "SIGKILL"
    .asciz "SIGBUS"
    .asciz "SIGSEGV"
    .asciz "SIGSYS"
    .asciz "SIGPIPE"
    .asciz "SIGALRM"
    .asciz "SIGTERM"
    .asciz "SIGURG"
    .asciz "SIGSTOP"
    .asciz "SIGTSTP"
    .asciz "SIGCONT"
    .asciz "SIGCHLD"
    .asciz "SIGTTIN"
    .asciz "SIGTTOU"
    .asciz "SIGIO"
    .asciz "SIGXCPU"
    .asciz "SIGXFSZ"
    .asciz "SIGVTALRM"
    .asciz "SIGPROF"
    .asciz "SIGWINCH"
    .asciz "SIGINFO"
    .asciz "SIGUSR1"
    .asciz "SIGUSR2"
#else
    .asciz "SIGBUS"
    .asciz "SIGFPE"
    .asciz "SIGKILL"
    .asciz "SIGUSR1"
    .asciz "SIGSEGV"
    .asciz "SIGUSR2"
    .asciz "SIGPIPE"
    .asciz "SIGALRM"
    .asciz "SIGTERM"
    .asciz "SIGSTKFLT"
    .asciz "SIGCHLD"
    .asciz "SIGCONT"
    .asciz "SIGSTOP"
    .asciz "SIGTSTP"
    .asciz "SIGTTIN"
    .asciz "SIGTTOU"
    .asciz "SIGURG"
    .asciz "SIGXCPU"
    .asciz "SIGXFSZ"
    .asciz "SIGVTALRM"
    .asciz "SIGPROF"
    .asciz "SIGWINCH"
    .asciz "SIGIO"
    .asciz "SIGPWR"
    .asciz "SIGSYS"
#endif

TEXT_LIT cf_w_pre,       "warning: "
TEXT_LIT cf_w_uk1,       "unknown config key '"
TEXT_LIT cf_w_uk2,       "': br does not read it; "
TEXT_LIT cf_w_schema,    "run `br config schema` to list the keys br reads"
TEXT_LIT cf_w_near,      "nearest known keys: "
TEXT_LIT cf_s_cspace,    ", "

TEXT_LIT cf_j_key,       "{\"key\":"
TEXT_LIT cf_j_val,       ",\"value\":"
TEXT_LIT cf_j_path,      ",\"path\":"
TEXT_LIT cf_j_scope_p,   ",\"scope\":\"project\""
TEXT_LIT cf_j_scope_u,   ",\"scope\":\"user\""
TEXT_LIT cf_j_warn,      ",\"warning\":"
TEXT_LIT cf_j_end,       "}\n"

TEXT_LIT cf_t_set1,      "Set "
TEXT_LIT cf_t_eq,        "="
TEXT_LIT cf_t_in,        " in "
TEXT_LIT cf_t_nl,        "\n"

TEXT_LIT cf_j_del_db,    ",\"deleted_from_db\":"
TEXT_LIT cf_j_del_proj,  ",\"deleted_from_project\":"
TEXT_LIT cf_j_del_user,  ",\"deleted_from_user\":"
TEXT_LIT cf_t_del1,      "Deleted config key: "
TEXT_LIT cf_t_del2,      " (from "
TEXT_LIT cf_t_del3,      ")\n"
TEXT_LIT cf_t_nf,        "Config key not found: "
TEXT_LIT cf_t_src_db,    "DB"
TEXT_LIT cf_t_src_proj,  "Project"
TEXT_LIT cf_t_src_user,  "User"

TEXT_LIT cf_y_null_nl,   ": null\n"
TEXT_LIT cf_y_true_nl,   ": true\n"
TEXT_LIT cf_y_false_nl,  ": false\n"
TEXT_LIT cf_y_col_sp,    ": "
TEXT_LIT cf_y_col_nl,    ":\n"
TEXT_LIT cf_y_seq_emp,   ": []\n"
TEXT_LIT cf_y_map_emp,   ": {}\n"
TEXT_LIT cf_y_dash_sp,   "- "
TEXT_LIT cf_y_pipe_p,    "|+\n"
TEXT_LIT cf_y_pipe,      "|\n"
TEXT_LIT cf_y_pipe_m,    "|-\n"

// Rich TTY panel literals & YAML parse error strings
TEXT_LIT cf_p_set_title,  "Config Set"
TEXT_LIT cf_p_del_title,  "Config Delete"
TEXT_LIT cf_p_updated,    "Configuration updated\n"
TEXT_LIT cf_p_deleted,    "Configuration deleted\n"
TEXT_LIT cf_p_l_key,      "Key: "
TEXT_LIT cf_p_l_val,      "Value: "
TEXT_LIT cf_p_l_prev,     "Previous: "
TEXT_LIT cf_p_l_scope,    "Scope: "
TEXT_LIT cf_p_l_path,     "Path: "
TEXT_LIT cf_p_l_srcs,     "Sources: "
TEXT_LIT cf_p_proj,       "project"
TEXT_LIT cf_p_user,       "user"
TEXT_LIT cf_p_empty_q,    "\"\""
TEXT_LIT cf_ye_pfx,       "Failed to parse YAML config "
TEXT_LIT cf_ye_colon_sp,  ": "
TEXT_LIT cf_ye_mapval1,   "mapping values are not allowed in this context at line "
TEXT_LIT cf_ye_col,       " column "

// Known config key names (16 entries, in exact setting.rt order)
cf_kn_0:  .asciz "issue_prefix"
cf_kn_1:  .asciz "min_hash_length"
cf_kn_2:  .asciz "max_hash_length"
cf_kn_3:  .asciz "max_collision_prob"
cf_kn_4:  .asciz "default_priority"
cf_kn_5:  .asciz "default_type"
cf_kn_6:  .asciz "display.color"
cf_kn_7:  .asciz "sync.auto_flush"
cf_kn_8:  .asciz "sync.auto_import"
cf_kn_9:  .asciz "sync.history_enabled"
cf_kn_10: .asciz "no_db"
cf_kn_11: .asciz "db"
cf_kn_12: .asciz "actor"
cf_kn_13: .asciz "claim_exclusive"
cf_kn_14: .asciz "lock_timeout"
cf_kn_15: .asciz "external_projects.<name>"

// Known exact/alias strings compared against `under` (hyphen->underscore) or `low`
cf_ka_prefix:      .asciz "prefix"
cf_ka_database:    .asciz "database"
cf_ka_disp_col:    .asciz "display_color"
cf_ka_saf_d:       .asciz "sync.auto.flush"
cf_ka_naf:         .asciz "no_auto_flush"
cf_ka_naf_d:       .asciz "no.auto.flush"
cf_ka_sai_d:       .asciz "sync.auto.import"
cf_ka_nai:         .asciz "no_auto_import"
cf_ka_nai_d:       .asciz "no.auto.import"
cf_ka_she_d:       .asciz "sync.history.enabled"
cf_ka_nh:          .asciz "no_history"
cf_ka_nh_d:        .asciz "no.history"
cf_ka_ndb_d:       .asciz "no.db"
cf_ka_ce_d:        .asciz "claim.exclusive"

// Startup key prefixes (compared against hyphenated lowercase `norm`)
cf_sp_0: .asciz "git."
cf_sp_1: .asciz "routing."
cf_sp_2: .asciz "validation."
cf_sp_3: .asciz "directory."
cf_sp_4: .asciz "sync."
cf_sp_5: .asciz "display."
cf_sp_6: .asciz "external-projects."

// Startup key exact matches (compared against hyphenated lowercase `norm`)
cf_se_0:  .asciz "no-db"
cf_se_1:  .asciz "no-daemon"
cf_se_2:  .asciz "no-auto-flush"
cf_se_3:  .asciz "no-auto-import"
cf_se_4:  .asciz "no-history"
cf_se_5:  .asciz "json"
cf_se_6:  .asciz "db"
cf_se_7:  .asciz "actor"
cf_se_8:  .asciz "identity"
cf_se_9:  .asciz "flush-debounce"
cf_se_10: .asciz "lock-timeout"
cf_se_11: .asciz "remote-sync-interval"
cf_se_12: .asciz "no-git-ops"
cf_se_13: .asciz "no-push"
cf_se_14: .asciz "sync-branch"
cf_se_15: .asciz "sync.branch"
cf_se_16: .asciz "external-projects"
cf_se_17: .asciz "hierarchy.max-depth"

RELRO
.p2align 3
cf_known_tbl:
    .quad cf_kn_0, cf_kn_1, cf_kn_2, cf_kn_3
    .quad cf_kn_4, cf_kn_5, cf_kn_6, cf_kn_7
    .quad cf_kn_8, cf_kn_9, cf_kn_10, cf_kn_11
    .quad cf_kn_12, cf_kn_13, cf_kn_14, cf_kn_15
    .quad 0

// Table of known `under` forms (all 15 scalar canonical names + display_color + no_auto_flush + no_auto_import + no_history + prefix + database)
cf_known_under_tbl:
    .quad cf_kn_0, cf_kn_1, cf_kn_2, cf_kn_3
    .quad cf_kn_4, cf_kn_5, cf_kn_6, cf_kn_7
    .quad cf_kn_8, cf_kn_9, cf_kn_10, cf_kn_11
    .quad cf_kn_12, cf_kn_13, cf_kn_14
    .quad cf_ka_prefix, cf_ka_database, cf_ka_disp_col
    .quad cf_ka_naf, cf_ka_nai, cf_ka_nh
    .quad 0

// Table of known dot-alias `low` forms
cf_known_low_tbl:
    .quad cf_ka_saf_d, cf_ka_naf_d, cf_ka_sai_d, cf_ka_nai_d
    .quad cf_ka_she_d, cf_ka_nh_d, cf_ka_ndb_d, cf_ka_ce_d
    .quad 0

cf_startup_pfx_tbl:
    .quad cf_sp_0, cf_sp_1, cf_sp_2, cf_sp_3
    .quad cf_sp_4, cf_sp_5, cf_sp_6, 0

cf_startup_exact_tbl:
    .quad cf_se_0, cf_se_1, cf_se_2, cf_se_3
    .quad cf_se_4, cf_se_5, cf_se_6, cf_se_7
    .quad cf_se_8, cf_se_9, cf_se_10, cf_se_11
    .quad cf_se_12, cf_se_13, cf_se_14, cf_se_15
    .quad cf_se_16, cf_se_17, 0

TEXT

// ============================================================================
// Basic byte / string / buffer helpers
// ============================================================================

// cf_c_len(x0 = const char *) -> x0 = len. Clobbers x1, w2.
.p2align 2
cf_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// cf_eq_lit(x0 = p, x1 = n, x2 = lit_p, x3 = lit_n) -> x0 = 1 if equal, else 0. Leaf.
.p2align 2
cf_eq_lit:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_eq_c(x0 = p, x1 = n, x2 = cstr) -> x0 = 1 if equal, else 0. Leaf.
.p2align 2
cf_eq_c:
    mov x4, #0
1:  ldrb w5, [x2, x4]
    cmp x4, x1
    b.hs 2f
    cbz w5, 9f
    ldrb w6, [x0, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
2:  cmp w5, #0
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// cf_starts_c(x0 = p, x1 = n, x2 = cstr) -> x0 = 1 if (p,n) starts with cstr, else 0. Leaf.
.p2align 2
cf_starts_c:
    mov x4, #0
1:  ldrb w5, [x2, x4]
    cbz w5, 8f
    cmp x4, x1
    b.hs 9f
    ldrb w6, [x0, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_contains(x0 = hay_p, x1 = hay_n, x2 = ned_p, x3 = ned_n) -> x0 = 1 if found, else 0. Leaf.
.p2align 2
cf_contains:
    cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    sub x4, x1, x3                  // max start index
    mov x5, #0
1:  cmp x5, x4
    b.hi 9f
    mov x6, #0
2:  cmp x6, x3
    b.hs 8f
    add x7, x5, x6
    ldrb w9, [x0, x7]
    ldrb w10, [x2, x6]
    cmp w9, w10
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_trim_utf8(x0 = p, x1 = n, x2 = STR *out)
.p2align 2
cf_trim_utf8:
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

// cf_ascii_lower(x0 = p, x1 = n, x2 = STR *out): ASCII-lowercased NUL-terminated copy in arena.
.p2align 2
cf_ascii_lower:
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
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_replace_byte(x0 = p, x1 = n, w2 = old_b, w3 = new_b, x4 = STR *out)
.p2align 2
cf_replace_byte:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov w21, w2
    mov w22, w3
    mov x23, x4
    add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x23]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    cmp w10, w21
    csel w10, w22, w10, eq
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  strb wzr, [x0, x20]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_dup_z(x0 = p, x1 = n, x2 = STR *out): NUL-terminated copy in arena.
.p2align 2
cf_dup_z:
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
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  strb wzr, [x0, x20]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_path_join(x0 = dir_p, x1 = dir_n, x2 = rel_p, x3 = rel_n, x4 = STR *out)
.p2align 2
cf_path_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    // Strip trailing '/' from dir if dir_n > 1
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  // Need slash unless dir == "/"
    mov x24, #1
    cmp x20, #1
    b.ne 3f
    ldrb w10, [x19]
    CMP_SEP w10
    b.ne 3f
    mov x24, #0
3:  add x25, x20, x24
    add x25, x25, x22               // total len
    add x0, x25, #1
    bl SYM(arena_alloc)
    stp x0, x25, [x23]
    mov x11, #0
4:  cmp x11, x20
    b.hs 5f
    ldrb w12, [x19, x11]
    strb w12, [x0], #1
    add x11, x11, #1
    b 4b
5:  cbz x24, 6f
    mov w12, #SEP
    strb w12, [x0], #1
6:  mov x11, #0
7:  cmp x11, x22
    b.hs 8f
    ldrb w12, [x21, x11]
    strb w12, [x0], #1
    add x11, x11, #1
    b 7b
8:  strb wzr, [x0]
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_buf_init(x0 = CF_BUF *, x1 = init_cap)
.p2align 2
cf_buf_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #CB_PTR]
    str xzr, [x19, #CB_LEN]
    str x20, [x19, #CB_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cf_buf_push(x0 = CF_BUF *, x1 = p, x2 = n)
.p2align 2
cf_buf_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 9f
    ldr x9, [x19, #CB_LEN]
    ldr x10, [x19, #CB_CAP]
    add x11, x9, x21
    add x12, x11, #1
    cmp x12, x10
    b.ls 2f
    // Grow cap until >= len + n + 1
    lsl x22, x10, #1
    cmp x22, #256
    mov x13, #256
    csel x22, x13, x22, lo
1:  cmp x22, x12
    b.hs 15f
    lsl x22, x22, #1
    b 1b
15: mov x0, x22
    bl SYM(arena_alloc)
    ldr x9, [x19, #CB_PTR]
    ldr x10, [x19, #CB_LEN]
    mov x11, #0
16: cmp x11, x10
    b.hs 17f
    ldrb w12, [x9, x11]
    strb w12, [x0, x11]
    add x11, x11, #1
    b 16b
17: str x0, [x19, #CB_PTR]
    str x22, [x19, #CB_CAP]
2:  ldr x9, [x19, #CB_PTR]
    ldr x10, [x19, #CB_LEN]
    add x9, x9, x10
    mov x11, #0
3:  cmp x11, x21
    b.hs 4f
    ldrb w12, [x20, x11]
    strb w12, [x9, x11]
    add x11, x11, #1
    b 3b
4:  add x10, x10, x21
    str x10, [x19, #CB_LEN]
    strb wzr, [x9, x21]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_buf_byte(x0 = CF_BUF *, w1 = byte)
.p2align 2
cf_buf_byte:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl cf_buf_push
    ldp x29, x30, [sp], #32
    ret

// cf_buf_spaces(x0 = CF_BUF *, x1 = count)
.p2align 2
cf_buf_spaces:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    mov x0, x19
    mov w1, #' '
    bl cf_buf_byte
    sub x20, x20, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cf_buf_u64(x0 = CF_BUF *, x1 = val): appends unsigned decimal digits.
.p2align 2
cf_buf_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x9, sp, #56                 // write backwards from [sp+56]
    mov x10, x9
    mov x11, #10
    cbnz x1, 1f
    mov w12, #'0'
    sub x10, x10, #1
    strb w12, [x10]
    b 2f
1:  cbz x1, 2f
    udiv x12, x1, x11
    msub x13, x12, x11, x1
    add w13, w13, #'0'
    sub x10, x10, #1
    strb w13, [x10]
    mov x1, x12
    b 1b
2:  mov x0, x19
    mov x1, x10
    sub x2, x9, x10
    bl cf_buf_push
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Key normalization, external-projects detection, and unknown-key warning
// ============================================================================

// cf_ext_proj_name(x0 = trimmed_p, x1 = trimmed_n, x2 = STR *out) -> x0 = 1 if external_projects.<rest>, else 0.
.p2align 2
cf_ext_proj_name:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR low
    mov x19, x0
    mov x20, x1
    mov x21, x2
    // Find first '.'
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.eq 2f
    add x22, x22, #1
    b 1b
2:  cmp x22, #17
    b.ne 9f
    mov x0, x19
    mov x1, #17
    add x2, sp, #48
    bl cf_ascii_lower
    ldp x0, x1, [sp, #48]
    ADDR x2, cf_s_ext_u
    mov x3, #17
    bl cf_eq_lit
    cbnz x0, 3f
    ldp x0, x1, [sp, #48]
    ADDR x2, cf_s_ext_h
    mov x3, #17
    bl cf_eq_lit
    cbz x0, 9f
3:  add x9, x19, x22
    add x9, x9, #1
    sub x10, x20, x22
    sub x10, x10, #1
    stp x9, x10, [x21]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_canonical_key(x0 = p, x1 = n, x2 = STR *out)
.p2align 2
cf_canonical_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = trim
    // [sp, #48..63] = ext / low
    mov x19, x2
    add x2, sp, #32
    bl cf_trim_utf8
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl cf_ext_proj_name
    cbz x0, 1f
    // "external_projects." + ext
    ldr x20, [sp, #56]              // ext.n
    add x0, x20, #19
    bl SYM(arena_alloc)
    add x9, x20, #18
    stp x0, x9, [x19]
    ADDR x10, cf_s_ext_u_dot
    mov x11, #0
11: cmp x11, #18
    b.hs 12f
    ldrb w12, [x10, x11]
    strb w12, [x0], #1
    add x11, x11, #1
    b 11b
12: ldr x10, [sp, #48]
    mov x11, #0
13: cmp x11, x20
    b.hs 14f
    ldrb w12, [x10, x11]
    strb w12, [x0], #1
    add x11, x11, #1
    b 13b
14: strb wzr, [x0]
    b 9f
1:  ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl cf_ascii_lower
    ldp x0, x1, [sp, #48]
    mov w2, #'-'
    mov w3, #'_'
    mov x4, x19
    bl cf_replace_byte
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_split_dot(x0 = p, x1 = n, x2 = STR **out_arr, x3 = uint64_t *out_cnt)
.p2align 2
cf_split_dot:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    // Count dots + 1
    mov x23, #1
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    cinc x23, x23, eq
    add x9, x9, #1
    b 1b
2:  lsl x0, x23, #4
    bl SYM(arena_alloc)
    str x0, [x21]
    str x23, [x22]
    mov x9, #0                      // seg start
    mov x10, #0                     // seg idx
    mov x11, #0                     // byte pos
3:  cmp x11, x20
    b.hs 4f
    ldrb w12, [x19, x11]
    cmp w12, #'.'
    b.ne 35f
    add x13, x19, x9
    sub x14, x11, x9
    add x15, x0, x10, lsl #4
    stp x13, x14, [x15]
    add x10, x10, #1
    add x9, x11, #1
35: add x11, x11, #1
    b 3b
4:  add x13, x19, x9
    sub x14, x20, x9
    add x15, x0, x10, lsl #4
    stp x13, x14, [x15]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_is_startup_key(x0 = p, x1 = n) -> 1 or 0.
.p2align 2
cf_is_startup_key:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = trim, [sp, #64..79] = low, [sp, #80..95] = norm (hyph)
    add x2, sp, #48
    bl cf_trim_utf8
    ldp x0, x1, [sp, #48]
    add x2, sp, #64
    bl cf_ascii_lower
    ldp x0, x1, [sp, #64]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #80
    bl cf_replace_byte
    ldp x19, x20, [sp, #80]
    ADDR x21, cf_startup_pfx_tbl
1:  ldr x2, [x21], #8
    cbz x2, 2f
    mov x0, x19
    mov x1, x20
    bl cf_starts_c
    cbnz x0, 8f
    b 1b
2:  ADDR x21, cf_startup_exact_tbl
3:  ldr x2, [x21], #8
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl cf_eq_c
    cbnz x0, 8f
    b 3b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cf_is_known_key(x0 = p, x1 = n) -> 1 or 0.
.p2align 2
cf_is_known_key:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = trim, [sp, #64..79] = low, [sp, #80..95] = under, [sp, #96..111] = hyph
    add x2, sp, #48
    bl cf_trim_utf8
    ldr x9, [sp, #56]
    cbz x9, 9f
    ldp x0, x1, [sp, #48]
    add x2, sp, #64
    bl cf_ascii_lower
    ldp x0, x1, [sp, #64]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #80
    bl cf_replace_byte
    ldp x0, x1, [sp, #64]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #96
    bl cf_replace_byte

    // external_projects. / external-projects.
    ldp x0, x1, [sp, #80]
    ADDR x2, cf_s_ext_u_dot
    cmp x1, #18
    b.lo 1f
    mov x1, #18
    mov x3, #18
    bl cf_eq_lit
    cbnz x0, 8f
1:  ldp x0, x1, [sp, #96]
    cmp x1, #18
    b.lo 2f
    ADDR x2, cf_s_ext_h_dot
    mov x1, #18
    mov x3, #18
    bl cf_eq_lit
    cbnz x0, 8f

2:  // Exact matches against under
    ldp x19, x20, [sp, #80]
    ADDR x21, cf_known_under_tbl
3:  ldr x2, [x21], #8
    cbz x2, 4f
    mov x0, x19
    mov x1, x20
    bl cf_eq_c
    cbnz x0, 8f
    b 3b

4:  // Dot aliases against low
    ldp x19, x20, [sp, #64]
    ADDR x21, cf_known_low_tbl
5:  ldr x2, [x21], #8
    cbz x2, 6f
    mov x0, x19
    mov x1, x20
    bl cf_eq_c
    cbnz x0, 8f
    b 5b

6:  ldp x0, x1, [sp, #48]
    bl cf_is_startup_key
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// cf_unknown_warning(x0 = key_p, x1 = key_n, x2 = STR *out) -> x0 = 1 if unknown (fills *out), 0 if known.
.p2align 2
cf_unknown_warning:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = trim / low
    // [sp, #112..127] = under
    // [sp, #128..159] = CF_BUF (32B)
    // [sp, #160..175] = STR *out / scratch (ti, j, arr_prev, arr_cur)
    mov x19, x0                     // key_p
    mov x20, x1                     // key_n
    str x2, [sp, #160]
    stp xzr, xzr, [x2]

    bl cf_is_known_key
    cbnz x0, .cuw_known

    // Tokenize replace('-', '_', lower(trim(key))) on '.', '_', ' ' keeping len >= 2
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl cf_trim_utf8
    ldp x0, x1, [sp, #96]
    add x2, sp, #96
    bl cf_ascii_lower
    ldp x0, x1, [sp, #96]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #112
    bl cf_replace_byte
    ldp x21, x22, [sp, #112]        // under.p, under.n

    // Worst-case tokens: under.n + 1 STRs
    add x0, x22, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // STR *tokens
    mov x24, #0                     // ntokens
    mov x9, #0                      // seg_start
    mov x10, #0                     // pos
1:  cmp x10, x22
    b.hs 2f
    ldrb w11, [x21, x10]
    cmp w11, #'.'
    b.eq 15f
    cmp w11, #'_'
    b.eq 15f
    cmp w11, #' '
    b.ne 16f
15: sub x12, x10, x9
    cmp x12, #2
    b.lo 155f
    add x13, x21, x9
    add x14, x23, x24, lsl #4
    stp x13, x12, [x14]
    add x24, x24, #1
155: add x9, x10, #1
16: add x10, x10, #1
    b 1b
2:  sub x12, x22, x9
    cmp x12, #2
    b.lo 3f
    add x13, x21, x9
    add x14, x23, x24, lsl #4
    stp x13, x12, [x14]
    add x24, x24, #1

3:  // Score all 16 known keys into arena array of { score(8), key_p(8), key_n(8) } (24B * 16 = 384B)
    mov x0, #384
    bl SYM(arena_alloc)
    mov x25, x0                     // scored array (24B each)
    mov x26, #0                     // nscored
    ADDR x27, cf_known_tbl
4:  ldr x28, [x27], #8              // known cstr
    cbz x28, 6f
    mov x0, x28
    bl cf_c_len
    mov x21, x0                     // known_len
    // Count token hits in known
    mov x22, #0                     // score
    str xzr, [sp, #168]             // ti = 0
5:  ldr x9, [sp, #168]
    cmp x9, x24
    b.hs 55f
    add x10, x23, x9, lsl #4
    ldp x2, x3, [x10]
    mov x0, x28
    mov x1, x21
    bl cf_contains
    add x22, x22, x0
    ldr x9, [sp, #168]
    add x9, x9, #1
    str x9, [sp, #168]
    b 5b
55: cbz x22, 4b
    // Insertion-sort into x25[0..x26) by score DESC, key ASC
    mov x9, #24
    madd x10, x26, x9, x25
    str x22, [x10]
    stp x28, x21, [x10, #8]
    str x26, [sp, #168]             // j = nscored
    add x26, x26, #1
56: ldr x11, [sp, #168]
    cbz x11, 4b
    sub x12, x11, #1
    mov x9, #24
    madd x13, x12, x9, x25          // &arr[j-1]
    madd x14, x11, x9, x25          // &arr[j]
    ldr x15, [x13]                  // prev.score
    ldr x16, [x14]                  // cur.score
    cmp x15, x16
    b.hi 4b
    b.lo 57f
    // Equal score: compare keys lexicographically via k_compare(&arr[j], &arr[j-1])
    stp x13, x14, [sp, #96]
    add x0, x14, #8
    add x1, x13, #8
    bl SYM(k_compare)
    ldp x13, x14, [sp, #96]
    tbz x0, #63, 4b                 // cur >= prev -> stop
57: // Swap arr[j-1] and arr[j] (24 bytes)
    ldp x0, x1, [x13]
    ldr x2, [x13, #16]
    ldp x3, x4, [x14]
    ldr x5, [x14, #16]
    stp x3, x4, [x13]
    str x5, [x13, #16]
    stp x0, x1, [x14]
    str x2, [x14, #16]
    ldr x11, [sp, #168]
    sub x11, x11, #1
    str x11, [sp, #168]
    b 56b

6:  // Format warning message in CF_BUF at [sp, #128]
    add x27, sp, #128
    mov x0, x27
    mov x1, #256
    bl cf_buf_init
    mov x0, x27
    ADDR x1, cf_w_uk1
    mov x2, #cf_w_uk1_len
    bl cf_buf_push
    mov x0, x27
    mov x1, x19
    mov x2, x20
    bl cf_buf_push
    mov x0, x27
    ADDR x1, cf_w_uk2
    mov x2, #cf_w_uk2_len
    bl cf_buf_push
    cbnz x26, 7f
    mov x0, x27
    ADDR x1, cf_w_schema
    mov x2, #cf_w_schema_len
    bl cf_buf_push
    b 8f
7:  mov x0, x27
    ADDR x1, cf_w_near
    mov x2, #cf_w_near_len
    bl cf_buf_push
    cmp x26, #3
    mov x9, #3
    csel x26, x9, x26, hi
    mov x28, #0
71: cmp x28, x26
    b.hs 8f
    cbz x28, 72f
    mov x0, x27
    ADDR x1, cf_s_cspace
    mov x2, #cf_s_cspace_len
    bl cf_buf_push
72: mov x9, #24
    madd x10, x28, x9, x25
    mov x0, x27
    ldp x1, x2, [x10, #8]
    bl cf_buf_push
    add x28, x28, #1
    b 71b
8:  ldr x9, [sp, #160]
    ldp x10, x11, [x27, #CB_PTR]
    stp x10, x11, [x9]
    mov x0, #1
    b 10f
.cuw_known:
    mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ============================================================================
// Scalar classification, YAML quoting, and YAML tree conversion
// ============================================================================

// cf_has_ctrl_ext(x0 = p, x1 = n) -> 1 if disallowed control char for YAML string, else 0. Leaf.
.p2align 2
cf_has_ctrl_ext:
    mov x2, #0
1:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #10
    b.eq 2f
    cmp w3, #32
    b.lo 8f
    cmp w3, #127
    b.eq 8f
    cmp w3, #194
    b.ne 15f
    add x4, x2, #1
    cmp x4, x1
    b.hs 2f
    ldrb w5, [x0, x4]
    sub w5, w5, #128
    cmp w5, #31
    b.ls 8f
    b 2f
15: cmp w3, #226
    b.ne 2f
    add x4, x2, #2
    cmp x4, x1
    b.hs 2f
    ldrb w5, [x0, x4]               // c
    sub x4, x4, #1
    ldrb w6, [x0, x4]               // b
    cmp w6, #128
    b.ne 2f
    cmp w5, #168
    b.eq 8f
    cmp w5, #169
    b.eq 8f
2:  add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_parse_i64(x0 = p, x1 = n, x2 = STR *out) -> x0 = 1 if valid i64 (canonical text in *out if out!=0), else 0.
.p2align 2
cf_parse_i64:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = CF_BUF
    mov x19, x2                     // out (may be 0)
    cbz x1, 9f
    mov w21, #0                     // neg = 0
    ldrb w10, [x0]
    cmp w10, #'-'
    b.ne 1f
    mov w21, #1
    add x0, x0, #1
    sub x1, x1, #1
    b 2f
1:  cmp w10, #'+'
    b.ne 2f
    add x0, x0, #1
    sub x1, x1, #1
2:  cbz x1, 9f
    // Limit: 9223372036854775808 (0x8000000000000000) if neg else 0x7fffffffffffffff
    mov x11, #0x7fffffffffffffff
    add x12, x11, #1
    cmp w21, #0
    csel x11, x12, x11, ne          // max_mag
    mov x12, #0                     // acc
    mov x13, #10
    udiv x14, x11, x13              // max_mag / 10
    msub x15, x14, x13, x11         // max_mag % 10
    mov x2, #0
3:  cmp x2, x1
    b.hs 4f
    ldrb w10, [x0, x2]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 9f
    cmp x12, x14
    b.hi 9f
    b.lo 35f
    cmp x10, x15
    b.hi 9f
35: mul x12, x12, x13
    add x12, x12, x10
    add x2, x2, #1
    b 3b
4:  cbz x19, 8f
    cbnz x12, 5f
    ADDR x9, cf_s_zero
    mov x10, #1
    stp x9, x10, [x19]
    b 8f
5:  mov x20, x12                    // save mag
    add x0, sp, #48
    mov x1, #32
    bl cf_buf_init
    cbz w21, 6f
    add x0, sp, #48
    mov w1, #'-'
    bl cf_buf_byte
6:  add x0, sp, #48
    mov x1, x20
    bl cf_buf_u64
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x19]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_is_plain_float(x0 = p, x1 = n) -> 1 or 0 (exact match of setting.rt::is_plain_float). Leaf.
.p2align 2
cf_is_plain_float:
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'-'
    b.ne 1f
    add x0, x0, #1
    sub x1, x1, #1
1:  // Find first '.'
    mov x2, #0
2:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #'.'
    b.eq 3f
    add x2, x2, #1
    b 2b
3:  // intp = [0..x2), frac = [x2+1..x1)
    cbz x2, 9f
    add x3, x2, #1
    cmp x3, x1
    b.hs 9f
    sub x4, x1, x3                  // frac_len
    add x5, x2, x4
    cmp x5, #12
    b.hi 9f
    // Check intp: len==1 -> digit; len>1 -> first in '1'..'9', rest in '0'..'9'
    ldrb w6, [x0]
    cmp x2, #1
    b.ne 4f
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    b 5f
4:  sub w6, w6, #'1'
    cmp w6, #8
    b.hi 9f
    mov x5, #1
41: cmp x5, x2
    b.hs 5f
    ldrb w6, [x0, x5]
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    add x5, x5, #1
    b 41b
5:  // Check frac: len==1 -> digit; len>1 -> all '0'..'9' and last in '1'..'9'
    add x7, x0, x3                  // frac_p
    mov x5, #0
51: cmp x5, x4
    b.hs 6f
    ldrb w6, [x7, x5]
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    add x5, x5, #1
    b 51b
6:  cmp x4, #1
    b.eq 8f
    sub x5, x4, #1
    ldrb w6, [x7, x5]
    sub w6, w6, #'1'
    cmp w6, #8
    b.hi 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_looks_like_f64(x0 = p, x1 = n) -> 1 or 0 (exact match of setting.rt::looks_like_f64).
.p2align 2
cf_looks_like_f64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = low
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.ne 2f
1:  add x0, x0, #1
    sub x1, x1, #1
2:  cbz x1, 9f
    mov x19, x0
    mov x20, x1
    add x2, sp, #32
    bl cf_ascii_lower
    ldp x0, x1, [sp, #32]
    ADDR x2, cf_s_inf
    mov x3, #3
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, cf_s_infinity
    mov x3, #8
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, cf_s_nan
    mov x3, #3
    bl cf_eq_lit
    cbnz x0, 8f

    // looks_like_float_body(x19, x20)
    // Find first 'e' or 'E'
    mov x9, #0
3:  cmp x9, x20
    b.hs 4f
    ldrb w10, [x19, x9]
    cmp w10, #'e'
    b.eq 4f
    cmp w10, #'E'
    b.eq 4f
    add x9, x9, #1
    b 3b
4:  // If epos < n, check exp part [epos+1..n)
    cmp x9, x20
    b.hs 5f
    add x10, x9, #1
    cmp x10, x20
    b.hs 9f
    ldrb w11, [x19, x10]
    cmp w11, #'+'
    b.eq 41f
    cmp w11, #'-'
    b.ne 42f
41: add x10, x10, #1
42: cmp x10, x20
    b.hs 9f
43: cmp x10, x20
    b.hs 5f
    ldrb w11, [x19, x10]
    sub w11, w11, #'0'
    cmp w11, #9
    b.hi 9f
    add x10, x10, #1
    b 43b
5:  // mant = [0..x9). Find first '.'
    mov x10, #0
51: cmp x10, x9
    b.hs 6f
    ldrb w11, [x19, x10]
    cmp w11, #'.'
    b.eq 52f
    add x10, x10, #1
    b 51b
52: // Has dot at x10: need (x10 > 0 || x10+1 < x9) and all digits before & after dot
    cbnz x10, 53f
    add x11, x10, #1
    cmp x11, x9
    b.hs 9f
53: mov x11, #0
54: cmp x11, x10
    b.hs 55f
    ldrb w12, [x19, x11]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 9f
    add x11, x11, #1
    b 54b
55: add x11, x10, #1
56: cmp x11, x9
    b.hs 8f
    ldrb w12, [x19, x11]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 9f
    add x11, x11, #1
    b 56b
6:  // No dot: need x9 > 0 and all digits
    cbz x9, 9f
    mov x11, #0
61: cmp x11, x9
    b.hs 8f
    ldrb w12, [x19, x11]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 9f
    add x11, x11, #1
    b 61b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_is_yaml_radix_int(x0 = p, x1 = n) -> 1 or 0. Leaf.
.p2align 2
cf_is_yaml_radix_int:
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'+'
    b.eq 1f
    cmp w2, #'-'
    b.ne 2f
1:  add x0, x0, #1
    sub x1, x1, #1
2:  cmp x1, #2
    b.lo 9f
    ldrb w2, [x0]
    cmp w2, #'0'
    b.ne 9f
    ldrb w3, [x0, #1]
    cmp w3, #'x'
    b.eq 8f
    cmp w3, #'o'
    b.eq 8f
    cmp w3, #'b'
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// cf_is_yaml_special_float(x0 = p, x1 = n) -> 1 or 0.
.p2align 2
cf_is_yaml_special_float:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.ne 2f
1:  add x0, x0, #1
    sub x1, x1, #1
2:  cmp x1, #4
    b.ne 9f
    add x2, sp, #16
    bl cf_ascii_lower
    ldp x0, x1, [sp, #16]
    ADDR x2, cf_s_dinf
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ADDR x2, cf_s_dnan
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x29, x30, [sp], #48
    ret

// cf_needs_yaml_quote(x0 = p, x1 = n) -> 1 or 0 (exact match of setting.rt::needs_yaml_quote).
.p2align 2
cf_needs_yaml_quote:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x20, 8f

    // Quote trigger start
    ldrb w9, [x19]
    cmp w9, #' '
    b.eq 8f
    cmp w9, #'\t'
    b.eq 8f
    cmp w9, #','
    b.eq 8f
    cmp w9, #'['
    b.eq 8f
    cmp w9, #']'
    b.eq 8f
    cmp w9, #'{'
    b.eq 8f
    cmp w9, #'}'
    b.eq 8f
    cmp w9, #'#'
    b.eq 8f
    cmp w9, #'&'
    b.eq 8f
    cmp w9, #'*'
    b.eq 8f
    cmp w9, #'!'
    b.eq 8f
    cmp w9, #'|'
    b.eq 8f
    cmp w9, #'>'
    b.eq 8f
    cmp w9, #'\''
    b.eq 8f
    cmp w9, #'"'
    b.eq 8f
    cmp w9, #'%'
    b.eq 8f
    cmp w9, #'@'
    b.eq 8f
    cmp w9, #'`'
    b.eq 8f
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'?'
    b.eq 1f
    cmp w9, #':'
    b.ne 2f
1:  cmp x20, #1
    b.eq 8f
    ldrb w10, [x19, #1]
    cmp w10, #' '
    b.eq 8f

2:  // Trailing ' ', '\t', ':'
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #' '
    b.eq 8f
    cmp w10, #'\t'
    b.eq 8f
    cmp w10, #':'
    b.eq 8f

    // Internal ": ", " #", "\t#"
    mov x9, #0
3:  add x10, x9, #1
    cmp x10, x20
    b.hs 4f
    ldrb w11, [x19, x9]
    ldrb w12, [x19, x10]
    cmp w11, #':'
    b.ne 31f
    cmp w12, #' '
    b.eq 8f
31: cmp w11, #' '
    b.eq 32f
    cmp w11, #'\t'
    b.ne 33f
32: cmp w12, #'#'
    b.eq 8f
33: add x9, x9, #1
    b 3b

4:  // Reserved words: ~, null/Null/NULL, true/True/TRUE, false/False/FALSE, ---, ...
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_tilde
    mov x3, #1
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_null
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_Null
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_NULL
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_true
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_True
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_TRUE
    mov x3, #4
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_false
    mov x3, #5
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_False
    mov x3, #5
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_FALSE
    mov x3, #5
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_dash3
    mov x3, #3
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_dot3
    mov x3, #3
    bl cf_eq_lit
    cbnz x0, 8f

    mov x0, x19
    mov x1, x20
    bl cf_is_yaml_special_float
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    bl cf_is_yaml_radix_int
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl cf_parse_i64
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    bl cf_looks_like_f64
    cbnz x0, 8f

    mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_multiline_ok(x0 = p, x1 = n) -> 1 if safe for | / |- / |+ without explicit indent indicator, 0 else. Leaf.
.p2align 2
cf_multiline_ok:
    // Find first non-empty line; if it starts with ' ', serde_norway emits |2- -> return 0 (NOT_MINE).
    mov x2, #0
1:  cmp x2, x1
    b.hs 8f
    ldrb w3, [x0, x2]
    cmp w3, #'\n'
    b.ne 2f
    add x2, x2, #1
    b 1b
2:  cmp w3, #' '
    b.eq 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_has_nl(x0 = p, x1 = n) -> 1 if contains '\n', else 0. Leaf.
.p2align 2
cf_has_nl:
    mov x2, #0
1:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #'\n'
    b.eq 8f
    add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cf_parse_set_scalar(x0 = p, x1 = n, x2 = CN_NODE *out) -> 0 ok, NOT_MINE.
.p2align 2
cf_parse_set_scalar:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR tmp
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]

    cbz x20, 5f
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl cf_has_ctrl_ext
    cbnz x0, 9f

    // "true" / "false"
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_true
    mov x3, #4
    bl cf_eq_lit
    cbz x0, 1f
    mov x9, #CN_BOOL
    mov x10, #1
    stp x9, x10, [x21, #CN_KIND]
    b 8f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_false
    mov x3, #5
    bl cf_eq_lit
    cbz x0, 2f
    mov x9, #CN_BOOL
    str x9, [x21, #CN_KIND]
    b 8f

2:  // i64
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl cf_parse_i64
    cbz x0, 3f
    mov x9, #CN_NUM
    str x9, [x21, #CN_KIND]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x21, #CN_DATA]
    b 8f

3:  // plain float vs other f64
    mov x0, x19
    mov x1, x20
    bl cf_is_plain_float
    cbz x0, 35f
    mov x9, #CN_NUM
    str x9, [x21, #CN_KIND]
    stp x19, x20, [x21, #CN_DATA]
    b 8f
35: mov x0, x19
    mov x1, x20
    bl cf_looks_like_f64
    cbnz x0, 9f

4:  // "null"
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_null
    mov x3, #4
    bl cf_eq_lit
    cbz x0, 5f
    mov x9, #CN_NULL
    str x9, [x21, #CN_KIND]
    b 8f

5:  // String (check multiline safety)
    mov x0, x19
    mov x1, x20
    bl cf_has_nl
    cbz x0, 6f
    mov x0, x19
    mov x1, x20
    bl cf_multiline_ok
    cbz x0, 9f
6:  mov x9, #CN_STR
    str x9, [x21, #CN_KIND]
    stp x19, x20, [x21, #CN_DATA]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_map_init(x0 = CN_NODE *node, x1 = init_cap)
.p2align 2
cf_map_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x9, #CK_SIZE
    mul x0, x20, x9
    bl SYM(arena_alloc)
    mov x9, #CN_MAP
    str x9, [x19, #CN_KIND]
    str x0, [x19, #CN_DATA]
    str xzr, [x19, #CN_LEN]
    str x20, [x19, #CN_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cf_map_append(x0 = CN_NODE *map, x1 = key_p, x2 = key_n, x3 = const CN_NODE *val) -> x0 = CN_KV*
.p2align 2
cf_map_append:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x9, [x19, #CN_LEN]
    ldr x10, [x19, #CN_CAP]
    cmp x9, x10
    b.lo 2f
    lsl x23, x10, #1
    cmp x23, #8
    mov x11, #8
    csel x23, x11, x23, lo
    mov x11, #CK_SIZE
    mul x0, x23, x11
    bl SYM(arena_alloc)
    ldr x9, [x19, #CN_DATA]
    ldr x10, [x19, #CN_LEN]
    mov x11, #CK_SIZE
    mul x12, x10, x11
    mov x13, #0
1:  cmp x13, x12
    b.hs 15f
    add x14, x9, x13
    ldp q0, q1, [x14]
    ldr q2, [x14, #32]
    add x15, x0, x13
    stp q0, q1, [x15]
    str q2, [x15, #32]
    add x13, x13, #CK_SIZE
    b 1b
15: str x0, [x19, #CN_DATA]
    str x23, [x19, #CN_CAP]
2:  ldr x9, [x19, #CN_DATA]
    ldr x10, [x19, #CN_LEN]
    mov x11, #CK_SIZE
    madd x0, x10, x11, x9
    stp x20, x21, [x0, #CK_KEY]
    ldp q0, q1, [x22]
    stp q0, q1, [x0, #CK_VAL]
    add x10, x10, #1
    str x10, [x19, #CN_LEN]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_conv_node(x0 = const YAML_NODE *yn, x1 = CN_NODE *out, x2 = depth) -> 0 ok, NOT_MINE.
.p2align 2
cf_conv_node:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]  = tmp CN_NODE (32B)
    // [sp, #96..111] = STR tmp (16B)
    mov x19, x0                     // yn
    mov x20, x1                     // out
    mov x21, x2                     // depth
    cmp x21, #32
    b.hi .ccn_fail
    stp xzr, xzr, [x20]
    stp xzr, xzr, [x20, #16]

    ldr x9, [x19, #YN_KIND]
    cbz x9, .ccn_ok                 // YAML_NULL -> CN_NULL
    cmp x9, #YAML_BOOL
    b.eq .ccn_bool
    cmp x9, #YAML_SCALAR
    b.eq .ccn_scalar
    cmp x9, #YAML_SEQ
    b.eq .ccn_seq
    cmp x9, #YAML_MAP
    b.eq .ccn_map
    b .ccn_fail

.ccn_bool:
    mov x9, #CN_BOOL
    ldr x10, [x19, #YN_DATA]
    stp x9, x10, [x20, #CN_KIND]
    b .ccn_ok

.ccn_scalar:
    ldp x22, x23, [x19, #YN_DATA]   // p, n
    mov x0, x22
    mov x1, x23
    bl cf_has_ctrl_ext
    cbnz x0, .ccn_fail
    ldr x9, [x19, #YN_FLAGS]
    cbnz x9, .ccn_str               // quoted string
    // Plain or block scalar: if contains '\n', treat as string
    mov x0, x22
    mov x1, x23
    bl cf_has_nl
    cbnz x0, .ccn_str
    // Check special float / radix int / int128 rejected
    mov x0, x22
    mov x1, x23
    bl cf_is_yaml_special_float
    cbnz x0, .ccn_fail
    mov x0, x22
    mov x1, x23
    bl cf_is_yaml_radix_int
    cbnz x0, .ccn_fail
    mov x0, x22
    mov x1, x23
    bl SYM(yaml_is_int128_rejected)
    cbnz x0, .ccn_fail
    mov x0, x22
    mov x1, x23
    add x2, sp, #96
    bl cf_parse_i64
    cbz x0, 1f
    mov x9, #CN_NUM
    str x9, [x20, #CN_KIND]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x20, #CN_DATA]
    b .ccn_ok
1:  mov x0, x22
    mov x1, x23
    bl cf_is_plain_float
    cbz x0, 2f
    mov x9, #CN_NUM
    str x9, [x20, #CN_KIND]
    stp x22, x23, [x20, #CN_DATA]
    b .ccn_ok
2:  mov x0, x22
    mov x1, x23
    bl cf_looks_like_f64
    cbnz x0, .ccn_fail
.ccn_str:
    mov x0, x22
    mov x1, x23
    bl cf_has_nl
    cbz x0, 3f
    mov x0, x22
    mov x1, x23
    bl cf_multiline_ok
    cbz x0, .ccn_fail
3:  mov x9, #CN_STR
    str x9, [x20, #CN_KIND]
    stp x22, x23, [x20, #CN_DATA]
    b .ccn_ok

.ccn_seq:
    ldp x22, x23, [x19, #YN_DATA]   // YAML_NODE *items, count
    mov x9, #CN_SEQ
    str x9, [x20, #CN_KIND]
    str x23, [x20, #CN_LEN]
    cbz x23, .ccn_ok
    lsl x0, x23, #5                 // count * CN_SIZE (32)
    bl SYM(arena_alloc)
    str x0, [x20, #CN_DATA]
    mov x24, #0                     // i
4:  cmp x24, x23
    b.hs .ccn_ok
    add x0, x22, x24, lsl #5
    ldr x9, [x20, #CN_DATA]
    add x1, x9, x24, lsl #5
    add x2, x21, #1
    bl cf_conv_node
    cbnz x0, .ccn_fail
    // Only scalar items allowed in sequences (no nested seq/map, no multiline string)
    ldr x9, [x20, #CN_DATA]
    add x10, x9, x24, lsl #5
    ldr x11, [x10, #CN_KIND]
    cmp x11, #CN_STR
    b.hi .ccn_fail
    b.ne 45f
    ldp x0, x1, [x10, #CN_DATA]
    bl cf_has_nl
    cbnz x0, .ccn_fail
45: add x24, x24, #1
    b 4b

.ccn_map:
    ldp x22, x23, [x19, #YN_DATA]   // YAML_ENTRY *entries, count
    add x1, x23, #4
    mov x0, x20
    bl cf_map_init
    mov x24, #0                     // i
5:  cmp x24, x23
    b.hs .ccn_ok
    add x9, x22, x24, lsl #6        // &entries[i] (YE_SIZE = 64)
    ldr x10, [x9, #YE_IS_STR]
    cbz x10, .ccn_fail              // non-string map key -> NOT_MINE
    ldp x0, x1, [x9, #YE_KEY_P]
    bl cf_has_ctrl_ext
    cbnz x0, .ccn_fail
    add x9, x22, x24, lsl #6
    ldp x0, x1, [x9, #YE_KEY_P]
    bl cf_has_nl
    cbnz x0, .ccn_fail
    add x9, x22, x24, lsl #6
    add x0, x9, #YE_VAL
    add x1, sp, #64
    add x2, x21, #1
    bl cf_conv_node
    cbnz x0, .ccn_fail
    add x9, x22, x24, lsl #6
    ldp x1, x2, [x9, #YE_KEY_P]
    mov x0, x20
    add x3, sp, #64
    bl cf_map_append
    add x24, x24, #1
    b 5b

.ccn_ok:
    mov x0, #0
    b .ccn_ret
.ccn_fail:
    mov x0, #NOT_MINE
.ccn_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cf_parse_to_map(x0 = bytes_p, x1 = bytes_n, x2 = CN_NODE *root_out) -> 0 ok, NOT_MINE.
.p2align 2
cf_parse_to_map:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = YAML_NODE ydoc (32B)
    mov x19, x2                     // root_out
    cbnz x1, 1f
    mov x0, x19
    mov x1, #8
    bl cf_map_init
    mov x0, #0
    b 10f
1:  add x2, sp, #32
    bl SYM(yaml_parse)
    cbnz x0, 9f
    bl SYM(yaml_has_tags)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + YN_KIND)]
    cbnz x9, 2f                     // YAML_NULL (empty/comments) -> empty map
    mov x0, x19
    mov x1, #8
    bl cf_map_init
    mov x0, #0
    b 10f
2:  cmp x9, #YAML_MAP
    b.ne 9f
    add x0, sp, #32
    mov x1, x19
    mov x2, #0
    bl cf_conv_node
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Tree mutation: cf_map_delete (swap_remove) & cf_map_set
// ============================================================================

// cf_seg_matches_alias(x0 = target_p, x1 = target_n, x2 = seg_p, x3 = seg_n) -> 1 or 0.
.p2align 2
cf_seg_matches_alias:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = trim, [sp, #48..63] = low, [sp, #64..79] = under, [sp, #80..95] = hyph
    mov x19, x2
    mov x20, x3
    add x2, sp, #32
    bl cf_trim_utf8
    ldp x0, x1, [sp, #32]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl cf_ascii_lower
    ldp x0, x1, [sp, #48]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #64
    bl cf_replace_byte
    ldp x0, x1, [sp, #64]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #80
    bl cf_replace_byte
    ldp x0, x1, [sp, #80]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cf_map_swap_remove(x0 = CN_NODE *map, x1 = key_p, x2 = key_n) -> 1 if removed, else 0.
.p2align 2
cf_map_swap_remove:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // map
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    ldr x22, [x19, #CN_DATA]
    ldr x23, [x19, #CN_LEN]
    mov x24, #0
1:  cmp x24, x23
    b.hs 9f
    mov x9, #CK_SIZE
    madd x10, x24, x9, x22
    ldp x0, x1, [x10, #CK_KEY]
    mov x2, x20
    mov x3, x21
    bl cf_eq_lit
    cbnz x0, 2f
    add x24, x24, #1
    b 1b
2:  sub x23, x23, #1
    str x23, [x19, #CN_LEN]
    cmp x24, x23
    b.eq 8f
    // Swap last entry [x23] into [x24] (48 bytes)
    mov x9, #CK_SIZE
    madd x10, x24, x9, x22
    madd x11, x23, x9, x22
    ldp q0, q1, [x11]
    ldr q2, [x11, #32]
    stp q0, q1, [x10]
    str q2, [x10, #32]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_ext_del_rec(x0 = CN_NODE *map, x1 = prefix_STR *, x2 = ext_canon_STR *, x3 = CF_BUF *targets)
// Collects DT_SIZE (24B) targets {parent_map, child_key} whose canonical_key(join('.', path)) == ext_canon
// and whose value is NOT an empty map.
.p2align 2
cf_ext_del_rec:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR joined
    // [sp, #96..111]  = STR canon
    // [sp, #112..135] = DT record (24B)
    mov x19, x0                     // map
    mov x20, x1                     // prefix STR* (p==0 if top level)
    mov x21, x2                     // ext_canon STR*
    mov x22, x3                     // CF_BUF *targets
    ldr x23, [x19, #CN_DATA]
    ldr x24, [x19, #CN_LEN]
    mov x25, #0
1:  cmp x25, x24
    b.hs 9f
    mov x9, #CK_SIZE
    madd x26, x25, x9, x23          // &kv[i]
    // Build joined = prefix ? (prefix + "." + kv.key) : kv.key
    ldp x9, x10, [x20]
    cbnz x10, 2f
    ldp x11, x12, [x26, #CK_KEY]
    stp x11, x12, [sp, #80]
    b 3f
2:  ldp x11, x12, [x26, #CK_KEY]
    add x0, x10, x12
    add x0, x0, #2
    bl SYM(arena_alloc)
    ldp x9, x10, [x20]
    ldp x11, x12, [x26, #CK_KEY]
    add x13, x10, x12
    add x13, x13, #1
    stp x0, x13, [sp, #80]
    mov x14, #0
21: cmp x14, x10
    b.hs 22f
    ldrb w15, [x9, x14]
    strb w15, [x0], #1
    add x14, x14, #1
    b 21b
22: mov w15, #'.'
    strb w15, [x0], #1
    mov x14, #0
23: cmp x14, x12
    b.hs 24f
    ldrb w15, [x11, x14]
    strb w15, [x0], #1
    add x14, x14, #1
    b 23b
24: strb wzr, [x0]

3:  // If val is non-empty CN_MAP: recurse into it; else check canonical_key(joined) == ext_canon (unless empty map)
    ldr x9, [x26, #(CK_VAL + CN_KIND)]
    cmp x9, #CN_MAP
    b.ne 4f
    ldr x10, [x26, #(CK_VAL + CN_LEN)]
    cbz x10, 5f                     // empty map: skip (e.kind != 4 in edge_misc.rt)
    add x0, x26, #CK_VAL
    add x1, sp, #80
    mov x2, x21
    mov x3, x22
    bl cf_ext_del_rec
    b 5f
4:  ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl cf_canonical_key
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [x21]
    bl cf_eq_lit
    cbz x0, 5f
    str x19, [sp, #112]
    ldp x9, x10, [x26, #CK_KEY]
    stp x9, x10, [sp, #120]
    mov x0, x22
    add x1, sp, #112
    mov x2, #DT_SIZE
    bl cf_buf_push
5:  add x25, x25, #1
    b 1b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cf_collect_parents(x0 = CN_NODE *map, x1 = STR *parts, x2 = depth, x3 = parent_len, x4 = CF_BUF *parents)
// Appends CN_NODE* (8B) for each map matching parts[depth..parent_len).
.p2align 2
cf_collect_parents:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = CN_NODE *tmp
    mov x19, x0                     // map
    mov x20, x1                     // parts
    mov x21, x2                     // depth
    mov x22, x3                     // parent_len
    mov x23, x4                     // parents CF_BUF*
    cmp x21, x22
    b.ne 1f
    str x19, [sp, #80]
    mov x0, x23
    add x1, sp, #80
    mov x2, #8
    bl cf_buf_push
    b 9f
1:  ldr x24, [x19, #CN_DATA]
    ldr x25, [x19, #CN_LEN]
    mov x26, #0
2:  cmp x26, x25
    b.hs 9f
    mov x9, #CK_SIZE
    madd x10, x26, x9, x24          // &kv[i]
    ldr x11, [x10, #(CK_VAL + CN_KIND)]
    cmp x11, #CN_MAP
    b.ne 3f
    add x11, x20, x21, lsl #4
    ldp x0, x1, [x11]
    ldp x2, x3, [x10, #CK_KEY]
    bl cf_seg_matches_alias
    cbz x0, 3f
    mov x9, #CK_SIZE
    madd x10, x26, x9, x24
    add x0, x10, #CK_VAL
    mov x1, x20
    add x2, x21, #1
    mov x3, x22
    mov x4, x23
    bl cf_collect_parents
3:  add x26, x26, #1
    b 2b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cf_map_delete(x0 = CN_NODE *root, x1 = key_p, x2 = key_n) -> 1 if removed, else 0.
.p2align 2
cf_map_delete:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = trim
    // [sp, #112..127] = ext_name / empty_pfx
    // [sp, #128..143] = ext_canon / parts_ptr+cnt
    // [sp, #144..175] = CF_BUF targets/parents (32B)
    // [sp, #176..239] = 4 alias STRs (64B)
    mov x19, x0                     // root
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n

    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl cf_trim_utf8
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl cf_ext_proj_name
    cbz x0, .cmd_normal

    // External project delete
    mov x0, x20
    mov x1, x21
    add x2, sp, #128
    bl cf_canonical_key
    add x0, sp, #144
    mov x1, #128
    bl cf_buf_init
    stp xzr, xzr, [sp, #112]
    mov x0, x19
    add x1, sp, #112
    add x2, sp, #128
    add x3, sp, #144
    bl cf_ext_del_rec
    ldp x22, x23, [sp, #144]        // ptr, byte_len
    mov x24, #0                     // offset
    mov x25, #0                     // removed
1:  cmp x24, x23
    b.hs 2f
    add x9, x22, x24
    ldr x0, [x9, #DT_PARENT]
    ldp x1, x2, [x9, #DT_KEY]
    bl cf_map_swap_remove
    orr x25, x25, x0
    add x24, x24, #DT_SIZE
    b 1b
2:  mov x0, x25
    b .cmd_ret

.cmd_normal:
    mov x0, x20
    mov x1, x21
    add x2, sp, #128                // &parts
    add x3, sp, #136                // &nparts
    bl cf_split_dot
    ldp x22, x23, [sp, #128]        // parts, nparts
    cbz x23, .cmd_zero
    sub x24, x23, #1                // parent_len
    add x9, x22, x24, lsl #4        // &leaf STR

    // Build 4 alias STRs at [sp, #176..239] (trim, low, under, hyph)
    ldp x0, x1, [x9]
    add x2, sp, #176
    bl cf_trim_utf8
    ldp x0, x1, [sp, #176]
    add x2, sp, #192
    bl cf_ascii_lower
    ldp x0, x1, [sp, #192]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #208
    bl cf_replace_byte
    ldp x0, x1, [sp, #192]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #224
    bl cf_replace_byte

    // Collect matching parent CN_NODE* into CF_BUF at [sp, #144]
    add x0, sp, #144
    mov x1, #64
    bl cf_buf_init
    mov x0, x19
    mov x1, x22
    mov x2, #0
    mov x3, x24
    add x4, sp, #144
    bl cf_collect_parents

    ldp x25, x26, [sp, #144]        // parents ptr, byte_len
    lsr x26, x26, #3                // nparents
    mov x27, #0                     // removed
    mov x28, #0                     // pi
3:  cmp x28, x26
    b.hs 6f
    // Try each of the 4 aliases on parent[pi] (deduping doesn't change result since 2nd swap_remove is no-op)
    mov x22, #0                     // ai = 0..3
4:  cmp x22, #4
    b.hs 5f
    ldr x0, [x25, x28, lsl #3]
    add x9, sp, #176
    add x9, x9, x22, lsl #4
    ldp x1, x2, [x9]
    bl cf_map_swap_remove
    orr x27, x27, x0
    add x22, x22, #1
    b 4b
5:  add x28, x28, #1
    b 3b
6:  mov x0, x27
    b .cmd_ret
.cmd_zero:
    mov x0, #0
.cmd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// cf_map_find_exact(x0 = CN_NODE *map, x1 = key_p, x2 = key_n) -> x0 = CN_KV* or 0.
.p2align 2
cf_map_find_exact:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    mov x20, x2
    ldr x21, [x0, #CN_DATA]
    ldr x22, [x0, #CN_LEN]
    mov x23, #0
1:  cmp x23, x22
    b.hs 9f
    mov x9, #CK_SIZE
    madd x24, x23, x9, x21
    ldp x0, x1, [x24, #CK_KEY]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    add x23, x23, #1
    b 1b
8:  mov x0, x24
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_map_set(x0 = CN_NODE *root, x1 = key_p, x2 = key_n, x3 = const CN_NODE *val)
.p2align 2
cf_map_set:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = trim
    // [sp, #96..111]  = ext / canon
    // [sp, #112..127] = parts, nparts
    // [sp, #128..159] = tmp CN_NODE (32B)
    mov x19, x0                     // root
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    mov x22, x3                     // val CN_NODE*

    mov x0, x20
    mov x1, x21
    add x2, sp, #80
    bl cf_trim_utf8
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl cf_ext_proj_name
    cbz x0, 1f

    // External project: delete existing aliases/nested first, then upsert canonical_key at root
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl cf_map_delete
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl cf_canonical_key
    mov x0, x19
    ldp x1, x2, [sp, #96]
    bl cf_map_find_exact
    cbz x0, 05f
    ldp q0, q1, [x22]
    stp q0, q1, [x0, #CK_VAL]
    b 9f
05: mov x0, x19
    ldp x1, x2, [sp, #96]
    mov x3, x22
    bl cf_map_append
    b 9f

1:  // Normal dotted key
    mov x0, x20
    mov x1, x21
    add x2, sp, #112
    add x3, sp, #120
    bl cf_split_dot
    ldp x23, x24, [sp, #112]        // parts, nparts
    mov x25, x19                    // cur = root
    mov x26, #0                     // i = 0..nparts-2
2:  sub x9, x24, #1
    cmp x26, x9
    b.hs 4f
    add x10, x23, x26, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    bl cf_map_find_exact
    cbz x0, 3f
    ldr x9, [x0, #(CK_VAL + CN_KIND)]
    cmp x9, #CN_MAP
    b.eq 25f
    // Overwrite non-map with empty CN_MAP in place
    add x25, x0, #CK_VAL
    mov x0, x25
    mov x1, #8
    bl cf_map_init
    add x26, x26, #1
    b 2b
25: add x25, x0, #CK_VAL
    add x26, x26, #1
    b 2b
3:  add x0, sp, #128
    mov x1, #8
    bl cf_map_init
    add x10, x23, x26, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    add x3, sp, #128
    bl cf_map_append
    add x25, x0, #CK_VAL
    add x26, x26, #1
    b 2b

4:  // Leaf segment at parts[nparts-1]
    sub x9, x24, #1
    add x10, x23, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    bl cf_map_find_exact
    cbz x0, 5f
    ldp q0, q1, [x22]
    stp q0, q1, [x0, #CK_VAL]
    b 9f
5:  sub x9, x24, #1
    add x10, x23, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    mov x3, x22
    bl cf_map_append

9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ============================================================================
// YAML Serialization (exact serde_norway / edge_misc.rt format_yaml_ext)
// ============================================================================

// cf_fmt_yaml_str(x0 = CF_BUF *, x1 = p, x2 = n)
.p2align 2
cf_fmt_yaml_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x20
    mov x1, x21
    bl cf_needs_yaml_quote
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl cf_buf_push
    b 9f
1:  mov x0, x19
    mov w1, #'\''
    bl cf_buf_byte
    mov x22, #0
2:  cmp x22, x21
    b.hs 3f
    ldrb w1, [x20, x22]
    cmp w1, #'\''
    b.ne 25f
    mov x0, x19
    bl cf_buf_byte
    mov w1, #'\''
25: mov x0, x19
    bl cf_buf_byte
    add x22, x22, #1
    b 2b
3:  mov x0, x19
    mov w1, #'\''
    bl cf_buf_byte
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_fmt_multiline(x0 = CF_BUF *, x1 = indent_spaces, x2 = p, x3 = n)
.p2align 2
cf_fmt_multiline:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // buf
    mov x20, x1                     // indent
    mov x21, x2                     // p
    mov x22, x3                     // n
    // Choose header: |+\n if ends "\n\n", |\n if ends "\n", else |-\n
    cmp x22, #2
    b.lo 1f
    sub x9, x22, #2
    ldrb w10, [x21, x9]
    cmp w10, #'\n'
    b.ne 1f
    add x9, x9, #1
    ldrb w10, [x21, x9]
    cmp w10, #'\n'
    b.ne 1f
    mov x0, x19
    ADDR x1, cf_y_pipe_p
    mov x2, #cf_y_pipe_p_len
    bl cf_buf_push
    sub x22, x22, #1
    b 3f
1:  cbz x22, 2f
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    cmp w10, #'\n'
    b.ne 2f
    mov x0, x19
    ADDR x1, cf_y_pipe
    mov x2, #cf_y_pipe_len
    bl cf_buf_push
    sub x22, x22, #1
    b 3f
2:  mov x0, x19
    ADDR x1, cf_y_pipe_m
    mov x2, #cf_y_pipe_m_len
    bl cf_buf_push

3:  // Split [x21..x21+x22) on '\n' and emit each line
    mov x23, #0                     // line start
4:  mov x24, x23                    // scan to next '\n' or x22
5:  cmp x24, x22
    b.hs 6f
    ldrb w9, [x21, x24]
    cmp w9, #'\n'
    b.eq 6f
    add x24, x24, #1
    b 5b
6:  sub x9, x24, x23                // line_len
    cbz x9, 65f
    mov x0, x19
    mov x1, x20
    bl cf_buf_spaces
    mov x0, x19
    add x1, x21, x23
    sub x2, x24, x23
    bl cf_buf_push
65: mov x0, x19
    mov w1, #'\n'
    bl cf_buf_byte
    cmp x24, x22
    b.hs 9f
    add x23, x24, #1
    b 4b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cf_fmt_scalar_val(x0 = CF_BUF *, x1 = const CN_NODE *node): formats non-multiline scalar value (without trailing \n).
.p2align 2
cf_fmt_scalar_val:
    ldr x9, [x1, #CN_KIND]
    cbnz x9, 1f
    ADDR x1, cf_s_null
    mov x2, #4
    b cf_buf_push
1:  cmp x9, #CN_BOOL
    b.ne 2f
    ldr x10, [x1, #CN_DATA]
    cbz x10, 15f
    ADDR x1, cf_s_true
    mov x2, #4
    b cf_buf_push
15: ADDR x1, cf_s_false
    mov x2, #5
    b cf_buf_push
2:  cmp x9, #CN_NUM
    b.ne 3f
    ldp x1, x2, [x1, #CN_DATA]
    b cf_buf_push
3:  ldp x1, x2, [x1, #CN_DATA]
    b cf_fmt_yaml_str

// cf_fmt_map_rec(x0 = CF_BUF *, x1 = const CN_NODE *map, x2 = depth)
.p2align 2
cf_fmt_map_rec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // buf
    mov x20, x2                     // depth
    ldr x21, [x1, #CN_DATA]         // CN_KV *
    ldr x22, [x1, #CN_LEN]          // count
    mov x23, #0                     // i
1:  cmp x23, x22
    b.hs 9f
    mov x9, #CK_SIZE
    madd x24, x23, x9, x21          // &kv[i]
    mov x0, x19
    lsl x1, x20, #1
    bl cf_buf_spaces
    mov x0, x19
    ldp x1, x2, [x24, #CK_KEY]
    bl cf_fmt_yaml_str

    ldr x9, [x24, #(CK_VAL + CN_KIND)]
    cbnz x9, 2f
    // CN_NULL
    mov x0, x19
    ADDR x1, cf_y_null_nl
    mov x2, #cf_y_null_nl_len
    bl cf_buf_push
    b 8f

2:  cmp x9, #CN_BOOL
    b.ne 3f
    ldr x10, [x24, #(CK_VAL + CN_DATA)]
    mov x0, x19
    cbz x10, 25f
    ADDR x1, cf_y_true_nl
    mov x2, #cf_y_true_nl_len
    bl cf_buf_push
    b 8f
25: ADDR x1, cf_y_false_nl
    mov x2, #cf_y_false_nl_len
    bl cf_buf_push
    b 8f

3:  cmp x9, #CN_NUM
    b.ne 4f
    mov x0, x19
    ADDR x1, cf_y_col_sp
    mov x2, #cf_y_col_sp_len
    bl cf_buf_push
    mov x0, x19
    ldp x1, x2, [x24, #(CK_VAL + CN_DATA)]
    bl cf_buf_push
    mov x0, x19
    mov w1, #'\n'
    bl cf_buf_byte
    b 8f

4:  cmp x9, #CN_STR
    b.ne 5f
    mov x0, x19
    ADDR x1, cf_y_col_sp
    mov x2, #cf_y_col_sp_len
    bl cf_buf_push
    ldp x0, x1, [x24, #(CK_VAL + CN_DATA)]
    bl cf_has_nl
    cbz x0, 45f
    mov x0, x19
    add x1, x20, #1
    lsl x1, x1, #1
    ldp x2, x3, [x24, #(CK_VAL + CN_DATA)]
    bl cf_fmt_multiline
    b 8f
45: mov x0, x19
    ldp x1, x2, [x24, #(CK_VAL + CN_DATA)]
    bl cf_fmt_yaml_str
    mov x0, x19
    mov w1, #'\n'
    bl cf_buf_byte
    b 8f

5:  cmp x9, #CN_SEQ
    b.ne 6f
    ldr x25, [x24, #(CK_VAL + CN_LEN)]
    cbnz x25, 51f
    mov x0, x19
    ADDR x1, cf_y_seq_emp
    mov x2, #cf_y_seq_emp_len
    bl cf_buf_push
    b 8f
51: mov x0, x19
    ADDR x1, cf_y_col_nl
    mov x2, #cf_y_col_nl_len
    bl cf_buf_push
    mov x26, #0
52: cmp x26, x25
    b.hs 8f
    mov x0, x19
    lsl x1, x20, #1
    bl cf_buf_spaces
    mov x0, x19
    ADDR x1, cf_y_dash_sp
    mov x2, #cf_y_dash_sp_len
    bl cf_buf_push
    ldr x9, [x24, #(CK_VAL + CN_DATA)]
    add x1, x9, x26, lsl #5
    mov x0, x19
    bl cf_fmt_scalar_val
    mov x0, x19
    mov w1, #'\n'
    bl cf_buf_byte
    add x26, x26, #1
    b 52b

6:  // CN_MAP
    ldr x9, [x24, #(CK_VAL + CN_LEN)]
    cbnz x9, 65f
    mov x0, x19
    ADDR x1, cf_y_map_emp
    mov x2, #cf_y_map_emp_len
    bl cf_buf_push
    b 8f
65: mov x0, x19
    ADDR x1, cf_y_col_nl
    mov x2, #cf_y_col_nl_len
    bl cf_buf_push
    mov x0, x19
    add x1, x24, #CK_VAL
    add x2, x20, #1
    bl cf_fmt_map_rec

8:  add x23, x23, #1
    b 1b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_format_map(x0 = const CN_NODE *root, x1 = STR *out)
.p2align 2
cf_format_map:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = CF_BUF
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #CN_LEN]
    cbnz x9, 1f
    ADDR x9, cf_s_empty_map
    mov x10, #3
    stp x9, x10, [x20]
    b 9f
1:  add x0, sp, #32
    mov x1, #256
    bl cf_buf_init
    add x0, sp, #32
    mov x1, x19
    mov x2, #0
    bl cf_fmt_map_rec
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Filesystem helpers: no-tracker check, user paths, target validation, atomic write
// ============================================================================

// cf_stat_mode(x0 = const void *stat_buf) -> w0 = mode. Leaf.
.p2align 2
cf_stat_mode:
#ifdef OS_MAC
    ldrh w0, [x0, #STAT_MODE_OFF]
#else
    ldr w0, [x0, #STAT_MODE_OFF]
#endif
    ret

// uint64_t tracker_missing(void): 1 if there is no tracker for sure: no .beads, _beads or .git file here or above, and none named by --db or the
// environment. Else 0
.p2align 2
FN(tracker_missing)
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = cwd STR
    // [sp, #48..63] = cand STR
    // [sp, #80..]   = STAT_STRUCT

    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .cdnt_no
    // If any env override is set and non-empty, setup_open_base failed for a real reason -> 0
    ADDR x0, cf_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
1:  ADDR x0, cf_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
2:  ADDR x0, cf_env_bd_db2
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
3:  ADDR x0, cf_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no

4:  ADDR x0, cf_s_dot
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, .cdnt_no
    ldp x19, x20, [sp, #32]         // cur_p, cur_n

.cdnt_loop:
    // Check <cur>/.beads is a directory
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_beads
    mov x3, #6
    add x4, sp, #48
    bl cf_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 5f
    add x0, sp, #80
    bl cf_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .cdnt_no

5:  // Check <cur>/_beads is a directory
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_ubeads
    mov x3, #6
    add x4, sp, #48
    bl cf_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x0, sp, #80
    bl cf_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .cdnt_no

6:  // Check <cur>/.git is a regular file (linked worktree)
    mov x0, x19
    mov x1, x20
    ADDR x2, cf_s_git
    mov x3, #4
    add x4, sp, #48
    bl cf_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #80
    bl cf_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.eq .cdnt_no

7:  // Pop one component from cur_p[0..cur_n)
    cmp x20, #1
    b.ls .cdnt_yes                  // just checked "/"
    sub x9, x20, #1
71: cbz x9, 72f
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.eq 73f
    sub x9, x9, #1
    b 71b
72: mov x20, #1
    b .cdnt_loop
73: cmp x9, #0
    mov x10, #1
    csel x20, x10, x9, eq
    b .cdnt_loop

.cdnt_yes:
    mov x0, #1
    b .cdnt_ret
.cdnt_no:
    mov x0, #0
.cdnt_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret
END(tracker_missing)

// cf_user_config_path(x0 = STR *out) -> x0 = 1 ok, 0 if HOME missing/empty.
.p2align 2
cf_user_config_path:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = beads_p STR
    // [sp, #64..79] = bd_p STR
    mov x19, x0
    stp xzr, xzr, [x19]
    ADDR x0, cf_env_home
    bl SYM(env_find)
    cbz x0, 9f
    mov x20, x0
    bl cf_c_len
    mov x21, x0
    cbz x21, 9f
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 9f

    mov x0, x20
    mov x1, x21
    ADDR x2, cf_s_usr_beads
    mov x3, #25
    add x4, sp, #48
    bl cf_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbz x0, #63, 7f

    mov x0, x20
    mov x1, x21
    ADDR x2, cf_s_usr_bd
    mov x3, #22
    add x4, sp, #64
    bl cf_path_join
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x19]
    mov x0, #1
    b 10f

7:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x19]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// cf_legacy_config_path(x0 = STR *out) -> x0 = 1 ok, 0 if HOME missing/empty.
.p2align 2
cf_legacy_config_path:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    stp xzr, xzr, [x19]
    ADDR x0, cf_env_home
    bl SYM(env_find)
    cbz x0, 9f
    mov x20, x0
    bl cf_c_len
    mov x21, x0
    cbz x21, 9f
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    ADDR x2, cf_s_usr_legacy
    mov x3, #18
    mov x4, x19
    bl cf_path_join
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_validate_target(x0 = path_cstr, x1 = uint64_t *exists_out, x2 = uint64_t *mode_out)
// Returns: 0 ok (regular file or ENOENT), 1 symlink, 2 non-regular, NOT_MINE on other stat error.
.p2align 2
cf_validate_target:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // exists_out
    mov x20, x2                     // mode_out
    str xzr, [x19]
    str xzr, [x20]
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    tbnz x0, #63, 9f
    add x0, sp, #48
    bl cf_stat_mode
    and w9, w0, #S_IFMT
    cmp w9, #S_IFLNK
    b.eq 1f
    cmp w9, #S_IFREG
    b.ne 2f
    mov x9, #1
    str x9, [x19]
    and w0, w0, #07777
    str x0, [x20]
8:  mov x0, #0
    b 10f
1:  mov x0, #1
    b 10f
2:  mov x0, #2
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// cf_emit_target_err(x0 = code (1=symlink, 2=nonreg), x1 = path_p, x2 = path_n) -> exit status 7.
.p2align 2
cf_emit_target_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = CF_BUF
    mov x21, x0
    mov x19, x1
    mov x20, x2
    add x0, sp, #48
    mov x1, #256
    bl cf_buf_init
    cmp x21, #1
    b.ne 1f
    add x0, sp, #48
    ADDR x1, cf_e_sym
    mov x2, #cf_e_sym_len
    bl cf_buf_push
    b 2f
1:  add x0, sp, #48
    ADDR x1, cf_e_nonreg
    mov x2, #cf_e_nonreg_len
    bl cf_buf_push
2:  add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl cf_buf_push
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_io_error(x0 = -errno) -> the status, with br's "I/O error"; or NOT_MINE
.p2align 2
cf_io_error:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    bl SYM(error_os)
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl SYM(error_io)
9:  ldp x29, x30, [sp], #32
    ret

// cf_detect_rich(x0 = is_json, x1 = is_quiet) -> 0 plain, 1 rich panel, NOT_MINE unsure. display.color has no say here, as in br.
// Must be called BEFORE any lock/write so rich_mode() / rich_width() never leave side effects on NOT_MINE.
.p2align 2
cf_detect_rich:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    orr x9, x0, x1
    cbnz x9, 7f                     // json or quiet -> not rich
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tst x10, #F_TOON
    b.ne 7f                         // F_TOON -> OutputMode::Toon -> plain text (never panel)
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbz x0, 7f
    bl SYM(rich_width)
    tbnz x0, #63, 9f
    mov x0, #1
    b 10f
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cf_node_to_old_str(x0 = const CN_NODE *, x1 = STR *out) -> 1 if scalar (bool/num/str), else 0.
.p2align 2
cf_node_to_old_str:
    ldr x9, [x0, #CN_KIND]
    cmp x9, #CN_BOOL
    b.eq 1f
    cmp x9, #CN_NUM
    b.eq 2f
    cmp x9, #CN_STR
    b.eq 2f
    mov x0, #0
    ret
1:  ldr x10, [x0, #CN_DATA]
    cbz x10, 11f
    ADDR x9, cf_s_true
    mov x10, #4
    stp x9, x10, [x1]
    mov x0, #1
    ret
11: ADDR x9, cf_s_false
    mov x10, #5
    stp x9, x10, [x1]
    mov x0, #1
    ret
2:  ldp x9, x10, [x0, #CN_DATA]
    stp x9, x10, [x1]
    mov x0, #1
    ret

// cf_map_get_old(x0 = CN_NODE *root, x1 = key_p, x2 = key_n, x3 = STR *old_out) -> 1 if scalar found, else 0.
.p2align 2
cf_map_get_old:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = trim
    // [sp, #96..111]  = ext / canon
    // [sp, #112..127] = parts, nparts
    mov x19, x0                     // root
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    mov x22, x3                     // old_out
    stp xzr, xzr, [x22]

    mov x0, x20
    mov x1, x21
    add x2, sp, #80
    bl cf_trim_utf8
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl cf_ext_proj_name
    cbz x0, 1f
    // External project: check canonical key at root first
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl cf_canonical_key
    mov x0, x19
    ldp x1, x2, [sp, #96]
    bl cf_map_find_exact
    cbz x0, 8f
    add x0, x0, #CK_VAL
    mov x1, x22
    bl cf_node_to_old_str
    b 9f

1:  // Normal dotted key lookup
    mov x0, x20
    mov x1, x21
    add x2, sp, #112
    add x3, sp, #120
    bl cf_split_dot
    ldp x23, x24, [sp, #112]
    cbz x24, 8f
    mov x25, x19
    mov x26, #0
2:  sub x9, x24, #1
    cmp x26, x9
    b.hs 4f
    add x10, x23, x26, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    bl cf_map_find_exact
    cbz x0, 8f
    ldr x9, [x0, #(CK_VAL + CN_KIND)]
    cmp x9, #CN_MAP
    b.ne 8f
    add x25, x0, #CK_VAL
    add x26, x26, #1
    b 2b
4:  sub x9, x24, #1
    add x10, x23, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, x25
    bl cf_map_find_exact
    cbz x0, 8f
    add x0, x0, #CK_VAL
    mov x1, x22
    bl cf_node_to_old_str
    b 9f
8:  mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cf_fmt_cfg_val(x0 = p, x1 = n, x2 = STR *out): mirrors config.rs::format_config_value.
.p2align 2
cf_fmt_cfg_val:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = trimmed STR
    // [sp, #64..95] = CN_NODE tmp (32B)
    mov x19, x2                     // out
    add x2, sp, #48
    bl cf_trim_utf8
    ldp x20, x21, [sp, #48]         // p, n
    cbnz x21, 1f
    ADDR x9, cf_p_empty_q
    mov x10, #2
    stp x9, x10, [x19]
    b 9f
1:  // Already wrapped in "..." or '...' -> return trimmed
    ldrb w9, [x20]
    sub x10, x21, #1
    ldrb w11, [x20, x10]
    cmp w9, #'"'
    b.ne 12f
    cmp w11, #'"'
    b.eq 7f
12: cmp w9, #'\''
    b.ne 2f
    cmp w11, #'\''
    b.eq 7f
2:  // Check ASCII-ci true / false / null
    cmp x21, #4
    b.ne 22f
    ldrb w9, [x20, #0]
    orr w9, w9, #0x20
    ldrb w10, [x20, #1]
    orr w10, w10, #0x20
    ldrb w11, [x20, #2]
    orr w11, w11, #0x20
    ldrb w12, [x20, #3]
    orr w12, w12, #0x20
    cmp w9, #'t'
    b.ne 21f
    cmp w10, #'r'
    b.ne 21f
    cmp w11, #'u'
    b.ne 21f
    cmp w12, #'e'
    b.eq 7f
21: cmp w9, #'n'
    b.ne 23f
    cmp w10, #'u'
    b.ne 23f
    cmp w11, #'l'
    b.ne 23f
    cmp w12, #'l'
    b.eq 7f
    b 23f
22: cmp x21, #5
    b.ne 23f
    ldrb w9, [x20, #0]
    orr w9, w9, #0x20
    cmp w9, #'f'
    b.ne 23f
    ldrb w9, [x20, #1]
    orr w9, w9, #0x20
    cmp w9, #'a'
    b.ne 23f
    ldrb w9, [x20, #2]
    orr w9, w9, #0x20
    cmp w9, #'l'
    b.ne 23f
    ldrb w9, [x20, #3]
    orr w9, w9, #0x20
    cmp w9, #'s'
    b.ne 23f
    ldrb w9, [x20, #4]
    orr w9, w9, #0x20
    cmp w9, #'e'
    b.eq 7f
23: // Check numeric via cf_parse_scalar (CN_NUM -> unquoted)
    mov x0, x20
    mov x1, x21
    add x2, sp, #64
    bl cf_parse_set_scalar
    cbnz x0, 24f
    ldr x9, [sp, #(64 + CN_KIND)]
    cmp x9, #CN_NUM
    b.eq 7f
24: // Otherwise wrap in "..."
    add x0, x21, #3
    bl SYM(arena_alloc)
    mov w9, #'"'
    strb w9, [x0]
    mov x10, #0
3:  cmp x10, x21
    b.hs 4f
    ldrb w11, [x20, x10]
    add x12, x10, #1
    strb w11, [x0, x12]
    add x10, x10, #1
    b 3b
4:  add x12, x21, #1
    strb w9, [x0, x12]
    add x12, x21, #2
    strb wzr, [x0, x12]
    stp x0, x12, [x19]
    b 9f
7:  stp x20, x21, [x19]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cf_yaml_diag_nested_colon(x0=p, x1=n, x2=STR *out_msg) -> 1 if matched, else 0.
.p2align 2
cf_yaml_diag_nested_colon:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111] = CF_BUF
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0                     // pos
    mov x23, #0                     // line_no
1:  cmp x22, x20
    b.hs 90f
    add x23, x23, #1
    mov x24, x22
2:  cmp x22, x20
    b.hs 3f
    ldrb w9, [x19, x22]
    cmp w9, #'\n'
    b.eq 25f
    add x22, x22, #1
    b 2b
25: mov x25, x22
    add x22, x22, #1
    b 4f
3:  mov x25, x22
4:  cmp x25, x24
    b.ls 1b
    sub x9, x25, #1
    ldrb w10, [x19, x9]
    cmp w10, #'\r'
    b.ne 41f
    mov x25, x9
41: mov x26, x24
42: cmp x26, x25
    b.hs 1b
    ldrb w9, [x19, x26]
    cmp w9, #' '
    b.ne 43f
    add x26, x26, #1
    b 42b
43: cmp w9, #'#'
    b.eq 1b
    cmp w9, #'-'
    b.eq 1b
    cmp w9, #'.'
    b.eq 1b
    mov x9, x26
44: cmp x9, x25
    b.hs 1b
    ldrb w10, [x19, x9]
    cmp w10, #':'
    b.eq 45f
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo 441f
    sub w11, w10, #'A'
    cmp w11, #26
    b.lo 441f
    sub w11, w10, #'0'
    cmp w11, #10
    b.lo 441f
    cmp w10, #'_'
    b.eq 441f
    cmp w10, #'-'
    b.eq 441f
    cmp w10, #'.'
    b.ne 1b
441: add x9, x9, #1
    b 44b
45: cmp x9, x26
    b.eq 1b
    add x9, x9, #1
    cmp x9, x25
    b.hs 1b
    ldrb w10, [x19, x9]
    cmp w10, #' '
    b.eq 46f
    cmp w10, #'\t'
    b.ne 1b
46: cmp x9, x25
    b.hs 1b
    ldrb w10, [x19, x9]
    cmp w10, #' '
    b.eq 461f
    cmp w10, #'\t'
    b.ne 47f
461: add x9, x9, #1
    b 46b
47: cmp w10, #'#'
    b.eq 1b
    cmp w10, #'['
    b.eq 1b
    cmp w10, #'{'
    b.eq 1b
    cmp w10, #'"'
    b.eq 1b
    cmp w10, #'\''
    b.eq 1b
    cmp w10, #'|'
    b.eq 1b
    cmp w10, #'>'
    b.eq 1b
    mov x11, x9
48: cmp x11, x25
    b.hs 1b
    ldrb w10, [x19, x11]
    cmp w10, #'#'
    b.ne 481f
    cmp x11, x9
    b.ls 481f
    sub x12, x11, #1
    ldrb w12, [x19, x12]
    cmp w12, #' '
    b.eq 1b
    cmp w12, #'\t'
    b.eq 1b
481: cmp w10, #':'
    b.ne 489f
    add x12, x11, #1
    cmp x12, x25
    b.hs 50f
    ldrb w13, [x19, x12]
    cmp w13, #' '
    b.eq 50f
    cmp w13, #'\t'
    b.eq 50f
489: add x11, x11, #1
    b 48b

50: sub x26, x11, x24
    add x26, x26, #1
    add x0, sp, #80
    mov x1, #128
    bl cf_buf_init
    add x0, sp, #80
    ADDR x1, cf_ye_mapval1
    mov x2, #cf_ye_mapval1_len
    bl cf_buf_push
    add x0, sp, #80
    mov x1, x23
    bl cf_buf_u64
    add x0, sp, #80
    ADDR x1, cf_ye_col
    mov x2, #cf_ye_col_len
    bl cf_buf_push
    add x0, sp, #80
    mov x1, x26
    bl cf_buf_u64
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x21]
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cf_emit_yaml_parse_err(x0 = path_STR *, x1 = err_STR *) -> exit status 7.
.p2align 2
cf_emit_yaml_parse_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = CF_BUF
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #256
    bl cf_buf_init
    add x0, sp, #32
    ADDR x1, cf_ye_pfx
    mov x2, #cf_ye_pfx_len
    bl cf_buf_push
    add x0, sp, #32
    ldp x1, x2, [x19]
    bl cf_buf_push
    add x0, sp, #32
    ADDR x1, cf_ye_colon_sp
    mov x2, #cf_ye_colon_sp_len
    bl cf_buf_push
    add x0, sp, #32
    ldp x1, x2, [x20]
    bl cf_buf_push
    ldp x0, x1, [sp, #32]
    bl SYM(error_config)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cf_clear_toon(): clears F_TOON in g_ctx.CTX_FLAGS so main.S toon_finish leaves our output untouched.
.p2align 2
cf_clear_toon:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ret

// cf_store_ready(const DB *, const SETUP *) -> store_ready, and 0 too where nothing but an import is due: none of these commands imports a changed issues.jsonl
.p2align 2
cf_store_ready:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(store_ready)
    cbz x0, 1f
    ADDR x9, SYM(rw_need_import)
    ldr x9, [x9]
    cmp x9, #0
    csel x0, x0, xzr, eq
1:  ldp x29, x30, [sp], #16
    ret

// int64_t db_precheck(SETUP *setup): 0 if its database can be read and no merge is pending, else NOT_MINE. For commands that lock it and change something else: br
// asks it for a waiting merge then, and for nothing more. `config delete` opens it, and there it has to be sound
.p2align 2
FN(db_precheck)
    sub sp, sp, #(32 + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0                     // setup
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CONFIG_DELETE      // it opens the storage
    b.eq 1f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #32                 // the DB's place is free until then
    bl SYM(sys_statat)
    cbnz x0, 1f
    add x9, sp, #32
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 1f
    ldr x0, [x19, #SU_DB]
    bl SYM(file_is_foreign)
    cbnz x0, 05f
1:  str xzr, [sp, #(32 + DB_PAGE_COUNT)]
    ldr x0, [x19, #SU_DB]
    add x1, sp, #32
    bl SYM(db_open)
    cbz x0, 15f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CONFIG_DELETE
    b.eq 9f
    mov x0, x19                     // does it only lack a table or an index, and not these three?
    add x1, sp, #24
    bl SYM(schema_completed)
    cbz x0, 9f
    ldr x0, [sp, #24]
    ldr x10, [sp, #(32 + DB_PAGE_COUNT)]
    ldr w9, [x0, #DB_ROOT_METADATA]
    cmp x9, x10
    b.hi 9f
    ldr w9, [x0, #DB_ROOT_SEQUENCE]
    cmp x9, x10
    b.hi 9f
    ldr w9, [x0, #DB_ROOT_IDX_METADATA_KEY]
    cmp x9, x10
    b.hi 9f
    bl SYM(db_unmerged)
    cbnz x0, 9f
    b 05f
15: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 2f                  // F_NO_DB: what follows has the words for a command that opens it
    add x0, sp, #32
    ldr w1, [x0, #DB_ROOT_METADATA]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
2:  bl SYM(line_cmd_id)
    cmp x0, #CMD_CONFIG_DELETE
    b.eq 3f
    add x0, sp, #32
    bl SYM(db_unmerged)
    cbnz x0, 9f
    b 05f
3:  add x0, sp, #32
    mov x1, x19
    bl cf_store_ready
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #32
    bl SYM(write_ready)
    cbnz x0, 9f
05: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + DB_SIZE)
    ret
END(db_precheck)

// int64_t db_lockable(SETUP *setup): 0 if a command that only locks beside the database may go on: there is none, or the file isn't one of SQLite (it
// can't hold a pending merge then, sqlite.rs inspect_pending_sync_merge_under_authority), or db_precheck finds nothing. Else NOT_MINE
FN(db_lockable)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #32
    bl SYM(sys_statat)
    cbnz x0, 1f
    add x9, sp, #32
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 1f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 8f
    ldr x0, [x19, #SU_DB]
    bl SYM(file_is_foreign)
    cbnz x0, 8f
1:  mov x0, x19
    bl SYM(db_precheck)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(db_lockable)

// ============================================================================
// DB `config` table deletion helpers (for `config delete`)
// ============================================================================

// cf_db_key_matches(x0 = target_p, x1 = target_n, x2 = row_p, x3 = row_n) -> 1 or 0.
.p2align 2
cf_db_key_matches:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]   = trim
    // [sp, #48..63]   = ext / low
    // [sp, #64..79]   = under / ext_u
    // [sp, #80..95]   = hyph / ext_h
    // [sp, #96..127]  = CF_BUF
    mov x19, x2                     // row_p
    mov x20, x3                     // row_n
    add x2, sp, #32
    bl cf_trim_utf8
    ldp x0, x1, [sp, #32]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f

    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl cf_ext_proj_name
    cbz x0, 1f

    // Match "external_projects." + ext OR "external-projects." + ext
    add x0, sp, #96
    mov x1, #64
    bl cf_buf_init
    add x0, sp, #96
    ADDR x1, cf_s_ext_u_dot
    mov x2, #18
    bl cf_buf_push
    add x0, sp, #96
    ldp x1, x2, [sp, #48]
    bl cf_buf_push
    ldp x0, x1, [sp, #96]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f

    str xzr, [sp, #(96 + CB_LEN)]
    add x0, sp, #96
    ADDR x1, cf_s_ext_h_dot
    mov x2, #18
    bl cf_buf_push
    add x0, sp, #96
    ldp x1, x2, [sp, #48]
    bl cf_buf_push
    ldp x0, x1, [sp, #96]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    b 9f

1:  // Normal: low, under, hyph
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl cf_ascii_lower
    ldp x0, x1, [sp, #48]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #64
    bl cf_replace_byte
    ldp x0, x1, [sp, #64]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #80
    bl cf_replace_byte
    ldp x0, x1, [sp, #80]
    mov x2, x19
    mov x3, x20
    bl cf_eq_lit
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cf_cfg_walk_cb(x0 = const DB_ROW *row, x1 = DW *dw) -> 0 continue, NOT_MINE err.
.p2align 2
cf_cfg_walk_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]   = DB_VAL vals[2] (48B)
    // [sp, #96..103]  = ncols
    // [sp, #104..119] = STR dup_key
    mov x19, x0                     // row
    mov x20, x1                     // dw
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #96]
    cmp x9, #1
    b.lo 8f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [x20, #DW_TARGET]
    ldp x2, x3, [sp, #(48 + DV_PTR)]
    bl cf_db_key_matches
    cbz x0, 8f
    // Dup key text into arena (stable across pager mutations!)
    ldp x0, x1, [sp, #(48 + DV_PTR)]
    add x2, sp, #104
    bl cf_dup_z
    // Append {rowid, dup_key} to dw->items
    ldr x21, [x20, #DW_COUNT]
    ldr x22, [x20, #DW_CAP]
    cmp x21, x22
    b.lo 2f
    lsl x22, x22, #1
    cmp x22, #8
    mov x9, #8
    csel x22, x9, x22, lo
    mov x9, #DR_DEL_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    ldr x9, [x20, #DW_ITEMS]
    mov x10, #DR_DEL_SIZE
    mul x11, x21, x10
    mov x12, #0
1:  cmp x12, x11
    b.hs 15f
    ldrb w13, [x9, x12]
    strb w13, [x0, x12]
    add x12, x12, #1
    b 1b
15: str x0, [x20, #DW_ITEMS]
    str x22, [x20, #DW_CAP]
2:  ldr x9, [x20, #DW_ITEMS]
    mov x10, #DR_DEL_SIZE
    madd x11, x21, x10, x9
    ldr x12, [x19, #DR_ROWID]
    str x12, [x11, #DR_DEL_ID]
    ldp x13, x14, [sp, #104]
    stp x13, x14, [x11, #DR_DEL_KEY]
    add x21, x21, #1
    str x21, [x20, #DW_COUNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cf_shut(SETUP *setup, const STR *key): the fault of a tracker that can't be opened is kept, with the warning about an unknown key in front of it
//   x19 SETUP  x20 the length of the answer  x21 the context  [sp, #32] STR the warning
.p2align 2
cf_shut:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #48]
    mov x19, x0
    ADDR x21, SYM(g_ctx)
    stp xzr, xzr, [sp, #32]
    ldp x0, x1, [x1]
    add x2, sp, #32
    bl cf_unknown_warning
    mov x0, x19
    bl SYM(setup_open_fault)        // the same again, with br's words
    ldr x9, [x21, #CTX_FAULT]
    cbz x9, 9f
    ldr x10, [sp, #40]
    cbz x10, 9f
    ldr x20, [x21, #CTX_OUT_LEN]
    ADDR x0, cf_w_pre
    mov x1, #cf_w_pre_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    ADDR x0, cf_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x21, #CTX_FAULT]
    ldp x0, x1, [x9, #FT_NOTE]
    bl SYM(out_bytes)
    ldr x9, [x21, #CTX_FAULT]
    add x1, x9, #FT_NOTE
    mov x0, x20
    bl SYM(out_taken)
9:  ldr x21, [sp, #48]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Command: `br config set`
// ============================================================================
// Frame layout (CS_FRAME = 544 + H_SIZE):
//   [sp, #0..95]     saved x29, x30, x19..x28
//   [sp, #96..127]   LINE (32)
//   [sp, #128..255]  SETUP (128)
//   [sp, #256..271]  STR key
//   [sp, #272..287]  STR val
//   [sp, #288..303]  STR target_path (NUL-terminated)
//   [sp, #304..319]  STR mapped / serialized
//   [sp, #320..335]  STR warn (p==0 if none)
//   [sp, #336..351]  STR canon_dir / tmp
//   [sp, #352..383]  CN_NODE scalar (32)
//   [sp, #384..415]  CN_NODE root_map (32)
//   [sp, #416..447]  CF_BUF msg_buf (32)
//   [sp, #448..455]  has_tracker (u64)
//   [sp, #456..463]  arg_err (0=ok, 1=nargs, 2=fmt, 3=bad_prefix)
//   [sp, #464..471]  target_err (0=ok, 1=symlink, 2=nonreg)
//   [sp, #472..479]  target_exists (u64)
//   [sp, #480..487]  target_mode (u64)
//   [sp, #488..495]  is_json (u64)
//   [sp, #496..503]  is_quiet (u64)
//   [sp, #504..511]  locks_held (u64)
//   [sp, #512..]     HOLD (H_SIZE = 128) -> total 640
#define CS_LINE     96
#define CS_SETUP    128
#define CS_KEY      256
#define CS_VAL      272
#define CS_TPATH    288
#define CS_FILE     304
#define CS_WARN     320
#define CS_TMP      336
#define CS_SCALAR   352
#define CS_ROOT     384
#define CS_BUF      416
#define CS_HAS_TRK  448
#define CS_ARG_ERR  456
#define CS_TGT_ERR  464
#define CS_TGT_EX   472
#define CS_TGT_MODE 480
#define CS_IS_JSON  488
#define CS_IS_QUIET 496
#define CS_HELD     504
#define CS_HOLD     512
#define CS_IS_RICH  640     // u64 (1 = rich TTY panel)
#define CS_HAS_OLD  648     // u64 (1 = previous scalar value present)
#define CS_OLD_VAL  656     // STR (16B)
#define CS_FMT_VAL  672     // STR (16B)
#define CS_FMT_OLD  688     // STR (16B)
#define CS_SHUT     704     // u64 (1 = there is a tracker, but the way to it is broken: br says so once it has read the key)
#define CS_FRAME    720

FN(cmd_config_set)
    sub sp, sp, #CS_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // Zero status fields
    str xzr, [sp, #CS_HAS_TRK]
    str xzr, [sp, #CS_ARG_ERR]
    str xzr, [sp, #CS_SHUT]
    str xzr, [sp, #CS_TGT_ERR]
    str xzr, [sp, #CS_TGT_EX]
    str xzr, [sp, #CS_TGT_MODE]
    str xzr, [sp, #CS_HELD]
    str xzr, [sp, #CS_IS_RICH]
    str xzr, [sp, #CS_HAS_OLD]
    stp xzr, xzr, [sp, #CS_WARN]

    // 1. Refuse non-empty RUST_LOG
    ADDR x0, cf_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .ccs_not_mine

1:  mov x0, #CMD_CONFIG_SET
    add x1, sp, #CS_LINE
    bl SYM(line_command)
    cbnz x0, .ccs_not_mine

    add x19, sp, #CS_LINE
    mov x0, x19
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .ccs_not_mine

    // Output mode: config set ignores BR_OUTPUT_FORMAT=toon (plain text unless --json / BR_OUTPUT_FORMAT=json)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    and x11, x10, #F_JSON
    tst x10, #F_TOON
    csel x11, xzr, x11, ne          // F_TOON -> NOT json
    str x11, [sp, #CS_IS_JSON]
    and x12, x10, #F_QUIET
    str x12, [sp, #CS_IS_QUIET]

2:  // 2. Discover optional workspace (setup_open_base or verified no-tracker)
    add x0, sp, #CS_SETUP
    ADDR x9, SYM(g_heal_left)
    str xzr, [x9]
    bl SYM(setup_open_base)
    cbnz x0, 21f
    mov x9, #1
    str x9, [sp, #CS_HAS_TRK]
    // Pre-check DB if it exists (pending merge / unreadable -> NOT_MINE before taking locks)
    add x0, sp, #CS_SETUP
    bl SYM(db_lockable)
    cbnz x0, .ccs_not_mine
    b 24f
21: ADDR x9, SYM(g_heal_left)       // an older schema that br would have brought up to date
    ldr x9, [x9]
    cbnz x9, 213f
    bl SYM(setup_says_why)
    cbz x0, 211f
    ldr x9, [sp, #(CS_SETUP + SU_DB)]
    cbz x9, 212f
213: add x0, sp, #CS_SETUP
    bl SYM(setup_open_fault)        // the same again, with br's words
    b .ccs_not_mine
212: mov x9, #1                     // it hasn't come as far as the database: this isn't what br's start is about
    str x9, [sp, #CS_SHUT]
    b 24f
211: bl SYM(tracker_missing)
    cbnz x0, 24f
    add x0, sp, #CS_SETUP
    bl SYM(file_change_refused)
    b .ccs_ret

24: // Detect rich TTY panel mode BEFORE taking locks or mutating files
    ldr x0, [sp, #CS_IS_JSON]
    ldr x1, [sp, #CS_IS_QUIET]
    ldr x2, [sp, #CS_HAS_TRK]
    bl cf_detect_rich
    tbnz x0, #63, .ccs_not_mine
    str x0, [sp, #CS_IS_RICH]

25: // 3. Parse arguments: 1 word ("key=val") or 2 words ("key" "val")
    ldr w20, [sp, #(CS_LINE + L_NWORDS)]
    ldr x21, [sp, #(CS_LINE + L_WORDS)]
    cmp w20, #1
    b.eq 31f
    cmp w20, #2
    b.eq 32f
    mov x9, #1                      // Invalid number of arguments
    str x9, [sp, #CS_ARG_ERR]
    b 40f

31: ldr x22, [x21]
    mov x0, x22
    bl cf_c_len
    mov x23, x0                     // len
    // Find first '='
    mov x9, #0
311: cmp x9, x23
    b.hs 312f
    ldrb w10, [x22, x9]
    cmp w10, #'='
    b.eq 313f
    add x9, x9, #1
    b 311b
312: mov x9, #2                     // Invalid format (no '=')
    str x9, [sp, #CS_ARG_ERR]
    b 40f
313: stp x22, x9, [sp, #CS_KEY]
    add x10, x22, x9
    add x10, x10, #1
    sub x11, x23, x9
    sub x11, x11, #1
    stp x10, x11, [sp, #CS_VAL]
    b 35f

32: ldr x22, [x21]
    mov x0, x22
    bl cf_c_len
    stp x22, x0, [sp, #CS_KEY]
    ldr x22, [x21, #8]
    mov x0, x22
    bl cf_c_len
    stp x22, x0, [sp, #CS_VAL]

35: // Validate UTF-8 of key and val
    ldp x0, x1, [sp, #CS_KEY]
    cbz x1, 351f
    bl SYM(k_utf8)
    cbz x0, .ccs_not_mine
351: ldp x0, x1, [sp, #CS_VAL]
    cbz x1, 36f
    bl SYM(k_utf8)
    cbz x0, .ccs_not_mine

36: // Check bad issue_prefix (canonical_key == "issue_prefix" && !yaml_is_usable_prefix(val))
    ldp x0, x1, [sp, #CS_KEY]
    add x2, sp, #CS_TMP
    bl cf_canonical_key
    ldp x0, x1, [sp, #CS_TMP]
    ADDR x2, cf_s_issue_pfx
    mov x3, #12
    bl cf_eq_lit
    cbz x0, 37f
    ldp x0, x1, [sp, #CS_VAL]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 37f
    mov x9, #3                      // bad issue_prefix
    str x9, [sp, #CS_ARG_ERR]
    b 40f

37: // Check key has no disallowed YAML control chars or newlines, and parse scalar BEFORE locking
    ldp x0, x1, [sp, #CS_KEY]
    bl cf_has_ctrl_ext
    cbnz x0, .ccs_not_mine
    ldp x0, x1, [sp, #CS_KEY]
    bl cf_has_nl
    cbnz x0, .ccs_not_mine
    ldp x0, x1, [sp, #CS_VAL]
    add x2, sp, #CS_SCALAR
    bl cf_parse_set_scalar
    cbnz x0, .ccs_not_mine

    ldr x9, [sp, #CS_SHUT]
    cbz x9, 371f
    add x0, sp, #CS_SETUP
    add x1, sp, #CS_KEY
    bl cf_shut
    b .ccs_not_mine

371: // Determine target_path
    ldr x9, [sp, #CS_HAS_TRK]
    cbz x9, 38f
    ldr x0, [sp, #(CS_SETUP + SU_DIR)]
    add x1, sp, #CS_TMP
    bl SYM(file_canon_dir)
    tbnz x0, #63, .ccs_not_mine
    ldp x0, x1, [sp, #CS_TMP]
    ADDR x2, cf_s_cfg_yaml
    mov x3, #11
    add x4, sp, #CS_TPATH
    bl cf_path_join
    b 39f
38: add x0, sp, #CS_TPATH
    bl cf_user_config_path
    cbz x0, .ccs_not_mine

39: // Pre-validate target file and existing YAML BEFORE taking any locks
    ldr x0, [sp, #CS_TPATH]
    add x1, sp, #CS_TGT_EX
    add x2, sp, #CS_TGT_MODE
    bl cf_validate_target
    tbnz x0, #63, .ccs_not_mine
    str x0, [sp, #CS_TGT_ERR]
    cbnz x0, 40f                    // symlink/nonreg -> will emit CONFIG_ERROR after locks
    ldr x9, [sp, #CS_TGT_EX]
    cbz x9, 40f
    ldr x0, [sp, #CS_TPATH]
    add x1, sp, #CS_FILE
    bl SYM(file_map)
    tbnz x0, #63, .ccs_not_mine
    ldp x0, x1, [sp, #CS_FILE]
    add x2, sp, #CS_ROOT
    bl cf_parse_to_map
    cbnz x0, .ccs_not_mine

40: // ---- Step 4: take workspace locks if inside a tracker (matches br main.rs even on arg/symlink errors) ----
    ldr x9, [sp, #CS_HAS_TRK]
    cbz x9, 45f
    add x0, sp, #CS_SETUP
    ldr w10, [sp, #(CS_SETUP + SU_HAS_DB)]
    mov x11, #HOLD_TWO
    mov x12, #(HOLD_TWO | HOLD_OPENERS_SH)
    cmp w10, #0
    csel x1, x12, x11, ne
    add x2, sp, #CS_HOLD
    bl SYM(hold_take)
    cbnz x0, .ccs_ret
    mov x9, #1
    str x9, [sp, #CS_HELD]

45: // Emit deferred argument / bad-prefix / symlink errors (under lock, then drop)
    ldr x9, [sp, #CS_ARG_ERR]
    cbz x9, 48f
    cmp x9, #1
    b.ne 46f
    ADDR x0, cf_f_config
    ADDR x1, cf_e_nargs
    mov x2, #cf_e_nargs_len
    bl SYM(error_validation)
    b .ccs_drop_ret
46: cmp x9, #2
    b.ne 47f
    ADDR x0, cf_f_config
    ADDR x1, cf_e_fmt
    mov x2, #cf_e_fmt_len
    bl SYM(error_validation)
    b .ccs_drop_ret
47: // Bad issue_prefix: issue_prefix {:?} contains no usable ASCII letters, digits, or separators
    ldp x0, x1, [sp, #CS_VAL]
    add x2, sp, #CS_TMP
    bl SYM(err_debug_quote)
    add x0, sp, #CS_BUF
    mov x1, #128
    bl cf_buf_init
    add x0, sp, #CS_BUF
    ADDR x1, cf_e_pfx1
    mov x2, #cf_e_pfx1_len
    bl cf_buf_push
    add x0, sp, #CS_BUF
    ldp x1, x2, [sp, #CS_TMP]
    bl cf_buf_push
    add x0, sp, #CS_BUF
    ADDR x1, cf_e_pfx2
    mov x2, #cf_e_pfx2_len
    bl cf_buf_push
    ldp x0, x1, [sp, #CS_BUF]
    bl SYM(error_config)
    b .ccs_drop_ret

48: ldr x0, [sp, #CS_TGT_ERR]
    cbz x0, 50f
    ldp x1, x2, [sp, #CS_TPATH]
    bl cf_emit_target_err
    b .ccs_drop_ret

50: // Re-validate & re-read target YAML under lock
    ldr x0, [sp, #CS_TPATH]
    add x1, sp, #CS_TGT_EX
    add x2, sp, #CS_TGT_MODE
    bl cf_validate_target
    tbnz x0, #63, .ccs_drop_not_mine
    cbz x0, 51f
    ldp x1, x2, [sp, #CS_TPATH]
    bl cf_emit_target_err
    b .ccs_drop_ret
51: ldr x9, [sp, #CS_TGT_EX]
    cbz x9, 52f
    ldr x0, [sp, #CS_TPATH]
    add x1, sp, #CS_FILE
    bl SYM(file_map)
    tbnz x0, #63, .ccs_drop_not_mine
    ldp x0, x1, [sp, #CS_FILE]
    add x2, sp, #CS_ROOT
    bl cf_parse_to_map
    cbnz x0, .ccs_drop_not_mine
    b 53f
52: add x0, sp, #CS_ROOT
    mov x1, #8
    bl cf_map_init

53: // Capture previous scalar value (for rich TTY panel) BEFORE mutating map
    add x0, sp, #CS_ROOT
    ldp x1, x2, [sp, #CS_KEY]
    add x3, sp, #CS_OLD_VAL
    bl cf_map_get_old
    str x0, [sp, #CS_HAS_OLD]

    // Mutate map & serialize
    add x0, sp, #CS_ROOT
    ldp x1, x2, [sp, #CS_KEY]
    add x3, sp, #CS_SCALAR
    bl cf_map_set
    add x0, sp, #CS_ROOT
    add x1, sp, #CS_FILE
    bl cf_format_map

    // Compute optional unknown-key warning
    ldp x0, x1, [sp, #CS_KEY]
    add x2, sp, #CS_WARN
    bl cf_unknown_warning

    // Create parent dirs if writing user config
    ldr x9, [sp, #CS_HAS_TRK]
    cbnz x9, 54f
    ldr x0, [sp, #CS_TPATH]
    bl SYM(file_folders)
    cbz x0, 54f
    bl cf_io_error
    b .ccs_drop_ret
54: // Write config file atomically (mode 0 = umask 0666 -> 0644 for new file, else existing mode)
    ldr x0, [sp, #CS_TPATH]
    ldp x1, x2, [sp, #CS_FILE]
    ldr x3, [sp, #CS_TGT_MODE]
    bl SYM(file_put_mode)
    tbnz x0, #63, .ccs_drop_not_mine

    // Drop locks
    ldr x9, [sp, #CS_HELD]
    cbz x9, 60f
    add x0, sp, #CS_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #CS_HELD]

60: // Emit stderr warning FIRST (even when -q!)
    ldp x20, x21, [sp, #CS_WARN]
    cbz x21, 65f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, cf_w_pre
    mov x1, #cf_w_pre_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    ADDR x0, cf_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_as_note_first)

65: // Emit stdout answer (--json wins over -q)
    ldr x9, [sp, #CS_IS_JSON]
    cbz x9, 70f
    ADDR x0, cf_j_key
    mov x1, #cf_j_key_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_KEY]
    bl SYM(out_quoted)
    ADDR x0, cf_j_val
    mov x1, #cf_j_val_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_VAL]
    bl SYM(out_quoted)
    ADDR x0, cf_j_path
    mov x1, #cf_j_path_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_TPATH]
    bl SYM(out_quoted)
    ldr x9, [sp, #CS_HAS_TRK]
    cbz x9, 66f
    ADDR x0, cf_j_scope_p
    mov x1, #cf_j_scope_p_len
    bl SYM(out_bytes)
    b 67f
66: ADDR x0, cf_j_scope_u
    mov x1, #cf_j_scope_u_len
    bl SYM(out_bytes)
67: ldp x20, x21, [sp, #CS_WARN]
    cbz x21, 68f
    ADDR x0, cf_j_warn
    mov x1, #cf_j_warn_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_quoted)
68: ADDR x0, cf_j_end
    mov x1, #cf_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .ccs_done

70: ldr x9, [sp, #CS_IS_QUIET]
    cbnz x9, 79f
    ldr x9, [sp, #CS_IS_RICH]
    cbnz x9, 75f
    ADDR x0, cf_t_set1
    mov x1, #cf_t_set1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_KEY]
    bl SYM(out_bytes)
    ADDR x0, cf_t_eq
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_VAL]
    bl SYM(out_bytes)
    ADDR x0, cf_t_in
    mov x1, #cf_t_in_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #CS_TPATH]
    bl SYM(out_bytes)
    ADDR x0, cf_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b 79f

75: // Rich TTY panel: "Config Set"
    ldp x0, x1, [sp, #CS_VAL]
    add x2, sp, #CS_FMT_VAL
    bl cf_fmt_cfg_val
    ldr x9, [sp, #CS_HAS_OLD]
    cbz x9, 751f
    add x9, sp, #CS_OLD_VAL
    ldp x0, x1, [x9]
    add x2, sp, #CS_FMT_OLD
    bl cf_fmt_cfg_val
751: mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0                     // body TXT *
    mov x1, #ST_BOLD
    ADDR x2, cf_p_updated
    mov x3, #cf_p_updated_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_key
    mov x3, #cf_p_l_key_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_BOLD
    ldp x2, x3, [sp, #CS_KEY]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_val
    mov x3, #cf_p_l_val_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    add x9, sp, #CS_FMT_VAL
    ldp x2, x3, [x9]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    ldr x9, [sp, #CS_HAS_OLD]
    cbz x9, 752f
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_prev
    mov x3, #cf_p_l_prev_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    add x9, sp, #CS_FMT_OLD
    ldp x2, x3, [x9]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
752: mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_scope
    mov x3, #cf_p_l_scope_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ldr x9, [sp, #CS_HAS_TRK]
    cbz x9, 753f
    ADDR x2, cf_p_proj
    mov x3, #cf_p_proj_len
    b 754f
753: ADDR x2, cf_p_user
    mov x3, #cf_p_user_len
754: bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_path
    mov x3, #cf_p_l_path_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #CS_TPATH]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, #ST_BOLD
    ADDR x1, cf_p_set_title
    mov x2, #cf_p_set_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_MUTED
    bl SYM(panel_out)
79: mov x0, #0
    b .ccs_done

.ccs_drop_not_mine:
    ldr x9, [sp, #CS_HELD]
    cbz x9, .ccs_not_mine
    add x0, sp, #CS_HOLD
    bl SYM(hold_drop)
.ccs_not_mine:
    mov x0, #NOT_MINE
    b .ccs_ret

.ccs_drop_ret:
    mov x19, x0
    ldr x9, [sp, #CS_HELD]
    cbz x9, 90f
    add x0, sp, #CS_HOLD
    bl SYM(hold_drop)
90: mov x0, x19
.ccs_done:
    mov x19, x0
    bl cf_clear_toon
    mov x0, x19
.ccs_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CS_FRAME
    ret
END(cmd_config_set)

// ============================================================================
// Command: `br config delete` / `br config unset`
// ============================================================================
// Context struct allocated in arena (CD_SIZE) to keep stack frame small:
#define CD_LINE       0       // LINE (32)
#define CD_SETUP      32      // SETUP (128)
#define CD_KEY        160     // STR (16)
#define CD_P_PATH     176     // STR project config.yaml
#define CD_U_PATH     192     // STR user config.yaml
#define CD_L_PATH     208     // STR legacy ~/.beads/config.yaml
#define CD_P_FILE     224     // STR serialized project (if changed)
#define CD_U_FILE     240     // STR serialized user (if changed)
#define CD_L_FILE     256     // STR serialized legacy (if changed)
#define CD_P_MODE     272     // u64
#define CD_U_MODE     280     // u64
#define CD_L_MODE     288     // u64
#define CD_P_CHG      296     // u64
#define CD_U_CHG      304     // u64
#define CD_L_CHG      312     // u64
#define CD_HAS_TRK    320     // u64
#define CD_NO_DB      328     // u64
#define CD_IS_JSON    336     // u64
#define CD_IS_QUIET   344     // u64
#define CD_FROM_DB    352     // u64
#define CD_FROM_PROJ  360     // u64
#define CD_FROM_USER  368     // u64
#define CD_ERR_CODE   376     // u64 (1=sym, 2=nonreg, 3=yaml_parse)
#define CD_ERR_PATH   384     // STR (16)
#define CD_HELD       400     // u64
#define CD_HOLD       408     // HOLD (128)
#define CD_DB         536     // DB (256)
#define CD_PAGER      792     // PAGER (PG_SIZE)
#define CD_DW         (792 + PG_SIZE)   // DW (48)
#define CD_IS_RICH    (792 + PG_SIZE + 48)   // u64
#define CD_ERR_MSG    (792 + PG_SIZE + 56)   // STR (16)
#define CD_SIZE       (792 + PG_SIZE + 80)

// cf_del_prep_one(x0 = path_STR *, x1 = key_STR *, x2 = STR *out_file, x3 = uint64_t *out_mode, x4 = uint64_t *out_chg)
// Returns: 0 ok, 1 symlink, 2 non-regular, NOT_MINE on parse/IO error.
.p2align 2
cf_del_prep_one:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..71]   = exists
    // [sp, #72..87]   = STR mapped
    // [sp, #88..119]  = CN_NODE root (32B)
    mov x19, x0                     // path STR*
    mov x20, x1                     // key STR*
    mov x21, x2                     // out_file
    mov x22, x3                     // out_mode
    mov x23, x4                     // out_chg
    str xzr, [x23]
    stp xzr, xzr, [x21]
    ldr x0, [x19]
    cbz x0, .cdpo_ok

    add x1, sp, #64
    mov x2, x22
    bl cf_validate_target
    tbnz x0, #63, .cdpo_not_mine
    cbnz x0, .cdpo_ret              // 1=symlink, 2=nonreg
    ldr x9, [sp, #64]
    cbz x9, .cdpo_ok                // file doesn't exist

    ldr x0, [x19]
    add x1, sp, #72
    bl SYM(file_map)
    tbnz x0, #63, .cdpo_not_mine
    ldp x0, x1, [sp, #72]
    add x2, sp, #88
    bl cf_parse_to_map
    cbnz x0, .cdpo_not_mine

    add x0, sp, #88
    ldp x1, x2, [x20]
    bl cf_map_delete
    cbz x0, .cdpo_ok
    mov x9, #1
    str x9, [x23]
    add x0, sp, #88
    mov x1, x21
    bl cf_format_map
.cdpo_ok:
    mov x0, #0
    b .cdpo_ret
.cdpo_not_mine:
    mov x0, #NOT_MINE
.cdpo_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

FN(cmd_config_delete)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111]  = DB_VAL vals[2] (48B)
    // [sp, #112..127] = STR idx_rec / tmp
    // [sp, #128..143] = scratch

    // 1. Refuse non-empty RUST_LOG
    ADDR x0, cf_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .ccd_not_mine

1:  mov x0, #CD_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // CD *cd

    mov x0, #CMD_CONFIG_DELETE
    add x1, x19, #CD_LINE
    bl SYM(line_command)
    cbnz x0, .ccd_not_mine

    add x20, x19, #CD_LINE
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .ccd_not_mine

    ldr w9, [x20, #L_NWORDS]
    cmp w9, #1
    b.ne .ccd_not_mine
    ldr x9, [x20, #L_WORDS]
    ldr x21, [x9]
    mov x0, x21
    bl cf_c_len
    mov x22, x0
    stp x21, x22, [x19, #CD_KEY]
    cbz x22, 15f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, .ccd_not_mine

15: // Output mode: config delete ignores BR_OUTPUT_FORMAT=toon
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    and x11, x10, #F_JSON
    tst x10, #F_TOON
    csel x11, xzr, x11, ne
    str x11, [x19, #CD_IS_JSON]
    and x12, x10, #F_QUIET
    str x12, [x19, #CD_IS_QUIET]

2:  // 2. Discover optional workspace
    add x0, x19, #CD_SETUP
    bl SYM(setup_open_said)
    cbnz x0, 21f
    mov x9, #1
    str x9, [x19, #CD_HAS_TRK]
    bl SYM(setup_no_db)
    str x0, [x19, #CD_NO_DB]
    // Resolve project config.yaml path
    ldr x0, [x19, #(CD_SETUP + SU_DIR)]
    add x1, sp, #112
    bl SYM(file_canon_dir)
    tbnz x0, #63, .ccd_not_mine
    ldp x0, x1, [sp, #112]
    ADDR x2, cf_s_cfg_yaml
    mov x3, #11
    add x4, x19, #CD_P_PATH
    bl cf_path_join
    b 24f
21: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]        // br's words
    cbnz x9, .ccd_not_mine
    bl SYM(tracker_missing)
    cbnz x0, 24f
    add x0, x19, #CD_SETUP
    bl SYM(file_change_refused)
    cmp x0, #NOT_MINE
    b.ne .ccd_ret
    // Tracker exists, but setup_open_base failed: check invalid YAML in .beads/config.yaml under --no-db
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tbz x10, #1, .ccd_not_mine      // only --no-db (zero locks taken before YAML error)
    ldr x0, [x19, #(CD_SETUP + SU_DIR)]
    cbz x0, .ccd_not_mine
    ldr x9, [x19, #(CD_SETUP + SU_JSONL)]
    cbnz x9, .ccd_not_mine
    add x1, sp, #112
    bl SYM(file_canon_dir)
    tbnz x0, #63, .ccd_not_mine
    ldp x0, x1, [sp, #112]
    ADDR x2, cf_s_cfg_yaml
    mov x3, #11
    add x4, x19, #CD_P_PATH
    bl cf_path_join
    ldr x0, [x19, #CD_P_PATH]
    add x1, sp, #112
    bl SYM(file_map)
    tbnz x0, #63, .ccd_not_mine
    ldp x0, x1, [sp, #112]
    add x2, sp, #128
    bl cf_yaml_diag_nested_colon
    cbz x0, .ccd_not_mine
    add x0, x19, #CD_P_PATH
    add x1, sp, #128
    bl cf_emit_yaml_parse_err
    b .ccd_done

24: // Detect rich TTY panel mode BEFORE taking locks or mutating files
    ldr x0, [x19, #CD_IS_JSON]
    ldr x1, [x19, #CD_IS_QUIET]
    ldr x2, [x19, #CD_HAS_TRK]
    bl cf_detect_rich
    tbnz x0, #63, .ccd_not_mine
    str x0, [x19, #CD_IS_RICH]

25: // Resolve user and legacy config paths (optional if HOME missing)
    add x0, x19, #CD_U_PATH
    bl cf_user_config_path
    add x0, x19, #CD_L_PATH
    bl cf_legacy_config_path

    // 3. Pre-validate & pre-parse all 3 YAML files BEFORE touching locks or DB
    add x0, x19, #CD_P_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_P_FILE
    add x3, x19, #CD_P_MODE
    add x4, x19, #CD_P_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_not_mine
    cbz x0, 26f
    str x0, [x19, #CD_ERR_CODE]
    ldp x9, x10, [x19, #CD_P_PATH]
    stp x9, x10, [x19, #CD_ERR_PATH]
    b 30f

26: add x0, x19, #CD_U_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_U_FILE
    add x3, x19, #CD_U_MODE
    add x4, x19, #CD_U_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_not_mine
    cbz x0, 27f
    str x0, [x19, #CD_ERR_CODE]
    ldp x9, x10, [x19, #CD_U_PATH]
    stp x9, x10, [x19, #CD_ERR_PATH]
    b 30f

27: add x0, x19, #CD_L_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_L_FILE
    add x3, x19, #CD_L_MODE
    add x4, x19, #CD_L_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_not_mine
    cbz x0, 30f
    str x0, [x19, #CD_ERR_CODE]
    ldp x9, x10, [x19, #CD_L_PATH]
    stp x9, x10, [x19, #CD_ERR_PATH]

30: // Pre-check DB state BEFORE taking any locks (zero-touched invariant)
    ldr x9, [x19, #CD_HAS_TRK]
    cbz x9, 45f
    ldr w10, [x19, #(CD_SETUP + SU_HAS_DB)]
    cbz w10, 32f
    // Existing DB: verify readable & clean (for both --no-db pending-merge check and normal delete)
    add x0, x19, #CD_SETUP
    bl SYM(db_precheck)
    cbnz x0, .ccd_not_mine
    b 40f

32: // No DB yet: if !no_db, verify write_makes_db preconditions before touching anything
    ldr x9, [x19, #CD_NO_DB]
    cbnz x9, 40f
    ldr x9, [x19, #(CD_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .ccd_not_mine
    bl SYM(setup_prefix_unusable)
    cbnz x0, .ccd_not_mine
    ldr w10, [x19, #(CD_SETUP + SU_HAS_JSONL)]
    cbz w10, 40f                    // an empty one
    add x0, x19, #CD_SETUP
    bl SYM(history_ready)
    cbnz x0, .ccd_not_mine
    // Verify issues.jsonl parses cleanly before write_makes_db touches locks
    ldr x0, [x19, #(CD_SETUP + SU_JSONL)]
    add x1, sp, #112
    bl SYM(file_map)
    tbnz x0, #63, .ccd_not_mine
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    add x0, sp, #112
    bl SYM(jsonl_read)
    cbnz x0, .ccd_not_mine

40: // ---- Step 4: bootstrap DB if needed (no existing DB & !no_db), then take workspace locks ----
    ldr x9, [x19, #CD_NO_DB]
    cbnz x9, 41f
    ldr w10, [x19, #(CD_SETUP + SU_HAS_DB)]
    cbnz w10, 41f
    // Only bootstrap if no symlink error (Wait: br bootstraps DB BEFORE checking symlink! Check:
    // if CD_ERR_CODE != 0 and !SU_HAS_DB, br would still bootstrap; to stay 100% safe, return NOT_MINE
    // if both symlink error and missing DB!)
    ldr x9, [x19, #CD_ERR_CODE]
    cbnz x9, .ccd_not_mine
    add x0, x19, #CD_SETUP
    bl SYM(write_orphans_refused)
    cbnz x0, .ccd_not_mine
    add x0, x19, #CD_SETUP
    ldr w9, [x19, #(CD_SETUP + SU_HAS_JSONL)]
    cbz w9, 401f
    bl SYM(write_makes_db)
    cbnz x0, .ccd_not_mine
    b 41f
401: bl SYM(write_make_empty_db)
    cbnz x0, .ccd_not_mine
    mov w9, #1
    str w9, [x19, #(CD_SETUP + SU_HAS_DB)]

41: add x0, x19, #CD_SETUP
    ldr x9, [x19, #CD_NO_DB]
    cbnz x9, 42f
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    b 43f
42: ldr w10, [x19, #(CD_SETUP + SU_HAS_DB)]
    mov x11, #HOLD_TWO
    mov x12, #(HOLD_TWO | HOLD_OPENERS_SH)
    cmp w10, #0
    csel x1, x12, x11, ne
43: add x2, x19, #CD_HOLD
    bl SYM(hold_take)
    cbnz x0, .ccd_ret
    mov x9, #1
    str x9, [x19, #CD_HELD]

45: // Emit deferred symlink / non-regular error
    ldr x0, [x19, #CD_ERR_CODE]
    cbz x0, 50f
    ldp x1, x2, [x19, #CD_ERR_PATH]
    bl cf_emit_target_err
    b .ccd_drop_ret

50: // Re-prepare YAML files under lock & write changed ones
    add x0, x19, #CD_P_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_P_FILE
    add x3, x19, #CD_P_MODE
    add x4, x19, #CD_P_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_drop_not_mine
    cbz x0, 51f
    ldp x1, x2, [x19, #CD_P_PATH]
    bl cf_emit_target_err
    b .ccd_drop_ret
51: add x0, x19, #CD_U_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_U_FILE
    add x3, x19, #CD_U_MODE
    add x4, x19, #CD_U_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_drop_not_mine
    cbz x0, 52f
    ldp x1, x2, [x19, #CD_U_PATH]
    bl cf_emit_target_err
    b .ccd_drop_ret
52: add x0, x19, #CD_L_PATH
    add x1, x19, #CD_KEY
    add x2, x19, #CD_L_FILE
    add x3, x19, #CD_L_MODE
    add x4, x19, #CD_L_CHG
    bl cf_del_prep_one
    tbnz x0, #63, .ccd_drop_not_mine
    cbz x0, 53f
    ldp x1, x2, [x19, #CD_L_PATH]
    bl cf_emit_target_err
    b .ccd_drop_ret

53: // Write changed YAML files atomically
    ldr x9, [x19, #CD_P_CHG]
    cbz x9, 54f
    ldr x0, [x19, #CD_P_PATH]
    ldp x1, x2, [x19, #CD_P_FILE]
    ldr x3, [x19, #CD_P_MODE]
    bl SYM(file_put_mode)
    tbnz x0, #63, .ccd_drop_not_mine
    mov x9, #1
    str x9, [x19, #CD_FROM_PROJ]

54: ldr x9, [x19, #CD_U_CHG]
    cbz x9, 55f
    ldr x0, [x19, #CD_U_PATH]
    ldp x1, x2, [x19, #CD_U_FILE]
    ldr x3, [x19, #CD_U_MODE]
    bl SYM(file_put_mode)
    tbnz x0, #63, .ccd_drop_not_mine
    mov x9, #1
    str x9, [x19, #CD_FROM_USER]

55: ldr x9, [x19, #CD_L_CHG]
    cbz x9, 60f
    ldr x0, [x19, #CD_L_PATH]
    ldp x1, x2, [x19, #CD_L_FILE]
    ldr x3, [x19, #CD_L_MODE]
    bl SYM(file_put_mode)
    tbnz x0, #63, .ccd_drop_not_mine
    mov x9, #1
    str x9, [x19, #CD_FROM_USER]

60: // DB deletion (if has_tracker && !no_db)
    ldr x9, [x19, #CD_HAS_TRK]
    cbz x9, 70f
    ldr x9, [x19, #CD_NO_DB]
    cbnz x9, 70f

    ldr x0, [x19, #(CD_SETUP + SU_DB)]
    add x1, x19, #CD_DB
    bl SYM(db_open)
    cbnz x0, .ccd_drop_not_mine
    add x0, x19, #CD_DB
    add x1, x19, #CD_SETUP
    bl cf_store_ready
    cbnz x0, .ccd_drop_not_mine
    add x0, x19, #CD_SETUP
    add x1, x19, #CD_DB
    bl SYM(write_ready)
    cbnz x0, .ccd_drop_not_mine

    // Walk DB_ROOT_CONFIG collecting matching rows
    ldr w20, [x19, #(CD_DB + DB_ROOT_CONFIG)]
    cbz w20, .ccd_drop_not_mine
    ldr w21, [x19, #(CD_DB + DB_ROOT_IDX_CONFIG_KEY)]
    cbz w21, .ccd_drop_not_mine

    add x22, x19, #CD_DW
    ldp x9, x10, [x19, #CD_KEY]
    stp x9, x10, [x22, #DW_TARGET]
    str xzr, [x22, #DW_ITEMS]
    str xzr, [x22, #DW_COUNT]
    str xzr, [x22, #DW_CAP]

    add x0, x19, #CD_DB
    mov w1, w20
    ADDR x2, cf_cfg_walk_cb
    mov x3, x22
    bl SYM(tree_walk)
    tbnz x0, #63, .ccd_drop_not_mine

    ldr x23, [x22, #DW_COUNT]
    cbnz x23, 61f
    // 0 matching rows: if g_pending is set (bootstrapped DB), commit it cleanly now
    ADDR x9, SYM(g_pending)
    ldr x10, [x9, #PN_IMAGE]
    cbz x10, 70f
    add x0, x19, #CD_DB
    add x1, x19, #CD_PAGER
    bl SYM(pager_open)
    cbnz x0, .ccd_drop_not_mine
    add x0, x19, #CD_PAGER
    add x1, x19, #CD_SETUP
    add x2, x19, #CD_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .ccd_drop_not_mine
    b 70f

61: // Delete each matching row from config table + idx_config_key
    mov x9, #1
    str x9, [x19, #CD_FROM_DB]
    add x0, x19, #CD_DB
    add x1, x19, #CD_PAGER
    bl SYM(pager_open)
    cbnz x0, .ccd_drop_not_mine

    mov x24, #0                     // i = 0..DW_COUNT-1
62: cmp x24, x23
    b.hs 64f
    ldr x9, [x22, #DW_ITEMS]
    mov x10, #DR_DEL_SIZE
    madd x11, x24, x10, x9          // &items[i]
    ldr x2, [x11, #DR_DEL_ID]       // rowid
    add x0, x19, #CD_PAGER
    mov w1, w20                     // root_config
    bl SYM(table_drop)
    tbnz x0, #63, .ccd_drop_not_mine

    // Build index key record [TEXT(key), INT(rowid)] and drop from idx_config_key
    ldr x9, [x22, #DW_ITEMS]
    mov x10, #DR_DEL_SIZE
    madd x11, x24, x10, x9
    mov x12, #DB_VAL_TEXT
    str x12, [sp, #(64 + DV_TYPE)]
    ldp x13, x14, [x11, #DR_DEL_KEY]
    stp x13, x14, [sp, #(64 + DV_PTR)]
    mov x12, #DB_VAL_INT
    str x12, [sp, #(64 + DV_SIZE + DV_TYPE)]
    ldr x13, [x11, #DR_DEL_ID]
    str x13, [sp, #(64 + DV_SIZE + DV_INT)]
    str xzr, [sp, #(64 + DV_SIZE + DV_LEN)]
    add x0, sp, #64
    mov x1, #2
    add x2, sp, #112
    bl SYM(record_make)
    add x0, x19, #CD_PAGER
    mov w1, w21                     // root_idx_config_key
    add x2, sp, #112
    bl SYM(index_drop)
    tbnz x0, #63, .ccd_drop_not_mine

    add x24, x24, #1
    b 62b

64: add x0, x19, #CD_PAGER
    add x1, x19, #CD_SETUP
    add x2, x19, #CD_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .ccd_drop_not_mine

70: // Drop locks
    ldr x9, [x19, #CD_HELD]
    cbz x9, 75f
    add x0, x19, #CD_HOLD
    bl SYM(hold_drop)
    str xzr, [x19, #CD_HELD]

75: // Emit output (--json wins over -q)
    ldr x9, [x19, #CD_IS_JSON]
    cbz x9, 80f
    ADDR x0, cf_j_key
    mov x1, #cf_j_key_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CD_KEY]
    bl SYM(out_quoted)
    ADDR x0, cf_j_del_db
    mov x1, #cf_j_del_db_len
    bl SYM(out_bytes)
    ldr x9, [x19, #CD_FROM_DB]
    cbz x9, 751f
    ADDR x0, cf_s_true
    mov x1, #4
    b 752f
751: ADDR x0, cf_s_false
    mov x1, #5
752: bl SYM(out_bytes)
    ADDR x0, cf_j_del_proj
    mov x1, #cf_j_del_proj_len
    bl SYM(out_bytes)
    ldr x9, [x19, #CD_FROM_PROJ]
    cbz x9, 753f
    ADDR x0, cf_s_true
    mov x1, #4
    b 754f
753: ADDR x0, cf_s_false
    mov x1, #5
754: bl SYM(out_bytes)
    ADDR x0, cf_j_del_user
    mov x1, #cf_j_del_user_len
    bl SYM(out_bytes)
    ldr x9, [x19, #CD_FROM_USER]
    cbz x9, 755f
    ADDR x0, cf_s_true
    mov x1, #4
    b 756f
755: ADDR x0, cf_s_false
    mov x1, #5
756: bl SYM(out_bytes)
    ADDR x0, cf_j_end
    mov x1, #cf_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .ccd_done

80: ldr x9, [x19, #CD_IS_QUIET]
    cbnz x9, 89f
    ldr x20, [x19, #CD_FROM_DB]
    ldr x21, [x19, #CD_FROM_PROJ]
    ldr x22, [x19, #CD_FROM_USER]
    orr x9, x20, x21
    orr x9, x9, x22
    cbnz x9, 81f
    ldr x9, [x19, #CD_IS_RICH]
    cbnz x9, 805f
    ADDR x0, cf_t_nf
    mov x1, #cf_t_nf_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CD_KEY]
    bl SYM(out_bytes)
    ADDR x0, cf_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, #0
    b .ccd_done

805: // Rich TTY panel: "Config Delete" (not found)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nf
    mov x3, #cf_t_nf_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ldp x2, x3, [x19, #CD_KEY]
    bl SYM(txt_add)
    mov x0, #ST_BOLD
    ADDR x1, cf_p_del_title
    mov x2, #cf_p_del_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x23
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    mov x0, #0
    b .ccd_done

81: ldr x9, [x19, #CD_IS_RICH]
    cbnz x9, 85f
    ADDR x0, cf_t_del1
    mov x1, #cf_t_del1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CD_KEY]
    bl SYM(out_bytes)
    ADDR x0, cf_t_del2
    mov x1, #cf_t_del2_len
    bl SYM(out_bytes)
    mov x23, #0                     // printed_any
    cbz x20, 82f
    ADDR x0, cf_t_src_db
    mov x1, #cf_t_src_db_len
    bl SYM(out_bytes)
    mov x23, #1
82: cbz x21, 83f
    cbz x23, 825f
    ADDR x0, cf_s_cspace
    mov x1, #cf_s_cspace_len
    bl SYM(out_bytes)
825: ADDR x0, cf_t_src_proj
    mov x1, #cf_t_src_proj_len
    bl SYM(out_bytes)
    mov x23, #1
83: cbz x22, 84f
    cbz x23, 835f
    ADDR x0, cf_s_cspace
    mov x1, #cf_s_cspace_len
    bl SYM(out_bytes)
835: ADDR x0, cf_t_src_user
    mov x1, #cf_t_src_user_len
    bl SYM(out_bytes)
84: ADDR x0, cf_t_del3
    mov x1, #cf_t_del3_len
    bl SYM(out_bytes)
    b 89f

85: // Rich TTY panel: "Config Delete" (deleted)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x24, x0
    mov x1, #ST_BOLD
    ADDR x2, cf_p_deleted
    mov x3, #cf_p_deleted_len
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_key
    mov x3, #cf_p_l_key_len
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #ST_BOLD
    ldp x2, x3, [x19, #CD_KEY]
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #ST_DIM
    ADDR x2, cf_p_l_srcs
    mov x3, #cf_p_l_srcs_len
    bl SYM(txt_add)
    mov x23, #0
    cbz x20, 86f
    mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_src_db
    mov x3, #cf_t_src_db_len
    bl SYM(txt_add)
    mov x23, #1
86: cbz x21, 87f
    cbz x23, 865f
    mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_s_cspace
    mov x3, #cf_s_cspace_len
    bl SYM(txt_add)
865: mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_src_proj
    mov x3, #cf_t_src_proj_len
    bl SYM(txt_add)
    mov x23, #1
87: cbz x22, 88f
    cbz x23, 875f
    mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_s_cspace
    mov x3, #cf_s_cspace_len
    bl SYM(txt_add)
875: mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_src_user
    mov x3, #cf_t_src_user_len
    bl SYM(txt_add)
88: mov x0, x24
    mov x1, #PC_PLAIN
    ADDR x2, cf_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, #ST_BOLD
    ADDR x1, cf_p_del_title
    mov x2, #cf_p_del_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x24
    mov x2, #ST_MUTED
    bl SYM(panel_out)
89: mov x0, #0
    b .ccd_done

.ccd_drop_not_mine:
    ldr x9, [x19, #CD_HELD]
    cbz x9, .ccd_not_mine
    add x0, x19, #CD_HOLD
    bl SYM(hold_drop)
.ccd_not_mine:
    mov x0, #NOT_MINE
    b .ccd_ret

.ccd_drop_ret:
    mov x20, x0
    ldr x9, [x19, #CD_HELD]
    cbz x9, 90f
    add x0, x19, #CD_HOLD
    bl SYM(hold_drop)
90: mov x0, x20
.ccd_done:
    mov x20, x0
    bl cf_clear_toon
    mov x0, x20
.ccd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(cmd_config_delete)

// ============================================================================
// Command: `br config edit`: the user's settings in an editor
// ============================================================================

// cf_words(x0 = const char *said, x1 = char ***words) -> how many words are in there, as the library shell-words splits them; -1 where a quote isn't
// closed. In *words they are C strings, with room for two more behind them
//   x19 said  x20 its length  x21 their bytes  x22 words  x9 where the next byte goes  x10 where this word began
.macro CF_WORD                      // a word ends here
    strb wzr, [x9], #1
    str x10, [x1, x0, lsl #3]
    add x0, x0, #1
    mov x10, x9
.endm
.p2align 2
cf_words:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x22, x1
    bl cf_c_len
    mov x20, x0
    lsl x0, x20, #1
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, x20, #3
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x22]
    mov x1, x0
    mov x0, #0
    mov x9, x21
    mov x10, x21
1:  ldrb w2, [x19], #1              // between two words
    cbz w2, 9f
    cmp w2, #39                     // '
    b.eq 5f
    cmp w2, #34                     // "
    b.eq 6f
    cmp w2, #92                     // a backslash
    b.eq 2f
    cmp w2, #32
    b.eq 1b
    cmp w2, #9
    b.eq 1b
    cmp w2, #10
    b.eq 1b
    cmp w2, #35                     // #
    b.eq 8f
    strb w2, [x9], #1
    b 3f
2:  ldrb w2, [x19], #1              // a backslash before a word
    cbz w2, 41f
    cmp w2, #10
    b.eq 1b
    strb w2, [x9], #1
3:  ldrb w2, [x19], #1              // in a word
    cbz w2, 42f
    cmp w2, #39
    b.eq 5f
    cmp w2, #34
    b.eq 6f
    cmp w2, #92
    b.eq 4f
    cmp w2, #32
    b.eq 31f
    cmp w2, #9
    b.eq 31f
    cmp w2, #10
    b.eq 31f
    strb w2, [x9], #1
    b 3b
31: CF_WORD
    b 1b
4:  ldrb w2, [x19], #1              // a backslash in a word
    cbz w2, 41f
    cmp w2, #10
    b.eq 3b
    strb w2, [x9], #1
    b 3b
41: mov w2, #92                     // one at the end stands for itself
    strb w2, [x9], #1
42: CF_WORD
    b 9f
5:  ldrb w2, [x19], #1              // between '
    cbz w2, 89f
    cmp w2, #39
    b.eq 3b
    strb w2, [x9], #1
    b 5b
6:  ldrb w2, [x19], #1              // between "
    cbz w2, 89f
    cmp w2, #34
    b.eq 3b
    cmp w2, #92
    b.eq 7f
    strb w2, [x9], #1
    b 6b
7:  ldrb w2, [x19], #1              // a backslash there
    cbz w2, 89f
    cmp w2, #10
    b.eq 6b
    cmp w2, #36                     // $
    b.eq 71f
    cmp w2, #96                     // `
    b.eq 71f
    cmp w2, #34
    b.eq 71f
    cmp w2, #92
    b.eq 71f
    mov w3, #92
    strb w3, [x9], #1
71: strb w2, [x9], #1
    b 6b
8:  ldrb w2, [x19], #1              // a comment
    cbz w2, 9f
    cmp w2, #10
    b.eq 1b
    b 8b
89: mov x0, #-1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_editor_of(x0 = const char *program) -> its name in cf_editors, or 0 if `br` doesn't take it for an editor
//   x19 the name's bytes  x20 how many
.p2align 2
cf_editor_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR
    mov x19, x0
    bl cf_c_len
    mov x20, x0
1:  cbz x20, 3f                     // Path::file_name: without separators at the end, and without "." behind one
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  cmp w10, #'.'
    b.ne 3f
    cbz x9, 3f
    sub x10, x9, #1
    ldrb w10, [x19, x10]
    CMP_SEP w10
    b.ne 3f
    mov x20, x9
    b 1b
3:  mov x9, x20
31: cbz x9, 4f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 31b
    add x9, x9, #1
    add x19, x19, x9
    sub x20, x20, x9
4:  stp x19, x20, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x19, x20, [sp, #32]
    mov x9, x20
41: cbz x9, 5f                      // `br` takes a backslash for a separator on every system
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    cmp w10, #92
    b.ne 41b
    add x9, x9, #1
    add x19, x19, x9
    sub x20, x20, x9
5:  stp x19, x20, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x19, x20, [sp, #32]
    cmp x20, #4
    b.lo 6f
    sub x9, x20, #4
    add x10, x19, x9
    ldrb w2, [x10]
    cmp w2, #'.'
    b.ne 6f
    ldrb w2, [x10, #1]
    orr w2, w2, #0x20
    cmp w2, #'e'
    b.ne 6f
    ldrb w2, [x10, #2]
    orr w2, w2, #0x20
    cmp w2, #'x'
    b.ne 6f
    ldrb w2, [x10, #3]
    orr w2, w2, #0x20
    cmp w2, #'e'
    b.ne 6f
    mov x20, x9
6:  ADDR x0, cf_editors
7:  ldrb w2, [x0]
    cbz w2, 8f
    mov x9, #0
71: ldrb w2, [x0, x9]
    cmp x9, x20
    b.hs 73f
    ldrb w3, [x19, x9]
    cmp w2, w3
    b.ne 74f
    add x9, x9, #1
    b 71b
73: cbz w2, 9f                      // all of both
74: ldrb w2, [x0], #1               // the next one
    cbnz w2, 74b
    b 7b
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_default_file(x0 = char *path, x1 = its length) -> 0 or -errno: a new file with the settings' names, nothing set, down to the disk
//   x19 path  x20 the file  x21 what went wrong  x22 the length of its folder's path
.p2align 2
cf_default_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x22, x1
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
    ADDR x1, cf_y_default
    mov x2, #cf_y_default_len
    bl SYM(write_all)
    mov x21, x0
    tbnz x0, #63, 1f
    mov x0, x20
    bl SYM(sys_fsync)
    mov x21, x0
1:  mov x0, x20
    bl SYM(sys_close)
    mov x0, x21
    tbnz x0, #63, 9f
#ifndef OS_WIN
2:  sub x22, x22, #1                // and its folder
    ldrb w9, [x19, x22]
    CMP_SEP w9
    b.ne 2b
    strb wzr, [x19, x22]
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    mov w9, #SEP
    strb w9, [x19, x22]
    tbnz x0, #63, 9f
    mov x20, x0
    bl SYM(sys_fsync)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x21
    tbnz x0, #63, 9f
#endif
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cf_editor_ended(x0 = RUN *): on standard error how the editor ended, if not well
//   x19 run  x20 the length of the answer
.p2align 2
cf_editor_ended:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #RUN_STATUS]
    cbz x9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldr x9, [x19, #RUN_STATUS]
    tbnz x9, #63, 1f
    ADDR x0, cf_t_ed_ended
    mov x1, #cf_t_ed_ended_len
    bl SYM(out_bytes)
    ldr x0, [x19, #RUN_STATUS]
    bl SYM(out_u64)
    b 8f
1:  ADDR x0, cf_t_ed_sig
    mov x1, #cf_t_ed_sig_len
    bl SYM(out_bytes)
    ldr x0, [x19, #RUN_STATUS]
    neg x0, x0
    bl SYM(out_u64)
    ldr x9, [x19, #RUN_STATUS]
    neg x9, x9
    cmp x9, #31
    b.hi 4f
    ADDR x0, cf_signals
2:  sub x9, x9, #1
    cbz x9, 3f
21: ldrb w10, [x0], #1
    cbnz w10, 21b
    b 2b
3:  str x0, [x19, #RUN_SAID]
    ADDR x0, cf_t_ed_open
    mov x1, #cf_t_ed_open_len
    bl SYM(out_bytes)
    ldr x0, [x19, #RUN_SAID]
    bl cf_c_len
    mov x1, x0
    ldr x0, [x19, #RUN_SAID]
    bl SYM(out_bytes)
    ADDR x0, cf_t_ed_close
    mov x1, #cf_t_ed_close_len
    bl SYM(out_bytes)
4:  ldr x9, [x19, #RUN_WHY]
    cbz x9, 8f
    ADDR x0, cf_t_ed_core
    mov x1, #cf_t_ed_core_len
    bl SYM(out_bytes)
8:  ADDR x0, cf_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_as_note_first)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cf_env_text(x0 = const char *name with its "=") -> the variable's value, or 0 if it isn't there or no text
.p2align 2
cf_env_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl cf_c_len
    cbz x0, 1f
    mov x1, x0
    mov x0, x19
    bl SYM(k_utf8)
    cmp x0, #0
    csel x19, xzr, x19, eq
1:  mov x0, x19
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

#define CE_PATH 32              // STR
#define CE_THERE 48             // u64
#define CE_MODE 56              // u64
#define CE_WORDS 64             // char **
#define CE_BUF 80               // CF_BUF
#define CE_LINE 112             // LINE
#define CE_HELD 144             // u64
#define CE_SETUP 160            // SETUP
#define CE_HOLD (CE_SETUP + SU_SIZE)
#define CE_FRAME (CE_HOLD + H_SIZE)
// The user's settings file is made if there is none. Then the editor of EDITOR or VISUAL gets it, as the last of its words, and our first three files.
// Inside a tracker `br` has its two locks until the editor is done, with --no-db, too; where it can't read the tracker's settings, none
//   x19 a RUN, or a status  x20 the editor's name
.p2align 2
cmd_config_edit:
    sub sp, sp, #CE_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str xzr, [sp, #CE_HELD]
    ADDR x0, cf_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cce_not_mine
1:  mov x0, #CMD_CONFIG_EDIT
    add x1, sp, #CE_LINE
    bl SYM(line_command)
    cbnz x0, .cce_not_mine
    ldr w9, [sp, #(CE_LINE + L_NWORDS)]
    cbnz w9, .cce_not_mine
    add x0, sp, #CE_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cce_not_mine

    add x0, sp, #CE_SETUP
    ADDR x9, SYM(g_heal_left)
    str xzr, [x9]
    bl SYM(setup_open_base)
    cbnz x0, 11f
    add x0, sp, #CE_SETUP
    bl SYM(db_lockable)
    cbnz x0, .cce_not_mine
    add x0, sp, #CE_SETUP
    ldr w10, [sp, #(CE_SETUP + SU_HAS_DB)]
    mov x11, #HOLD_TWO
    mov x12, #(HOLD_TWO | HOLD_OPENERS_SH)
    cmp w10, #0
    csel x1, x12, x11, ne
    add x2, sp, #CE_HOLD
    bl SYM(hold_take)
    cbnz x0, .cce_ret
    mov x9, #1
    str x9, [sp, #CE_HELD]
    b 15f
11: ADDR x9, SYM(g_heal_left)       // a database of an older schema
    ldr x9, [x9]
    cbnz x9, .cce_not_mine
    add x0, sp, #CE_SETUP           // the same again, for br's words, to be sure that it can't read the settings either
    bl SYM(setup_open_fault)
    cbz x0, .cce_not_mine
    bl SYM(setup_unreadable)
    cbnz x0, 13f
    bl SYM(setup_says_why)
    cbz x0, 12f
    ldr x9, [sp, #(CE_SETUP + SU_DB)]
    cbnz x9, .cce_not_mine          // with these words
13: ADDR x9, SYM(g_ctx)             // it hasn't come as far as the database: nothing of this matters
    str xzr, [x9, #CTX_FAULT]
    b 15f
12: ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    bl SYM(tracker_missing)
    cbnz x0, 15f
    add x0, sp, #CE_SETUP
    bl SYM(file_change_refused)
    b .cce_ret

15: add x0, sp, #CE_PATH
    bl cf_user_config_path
    cbnz x0, 2f
    ADDR x0, cf_env_home
    bl cf_env_text
    cbnz x0, .cce_not_mine          // empty: the file is somewhere below this folder then
    ADDR x0, cf_e_home
    mov x1, #cf_e_home_len
    bl SYM(error_config)
    b .cce_said
2:  ldr x0, [sp, #CE_PATH]
    bl SYM(file_folders)
    cbnz x0, .cce_io
    ldr x0, [sp, #CE_PATH]
    add x1, sp, #CE_THERE
    add x2, sp, #CE_MODE
    bl cf_validate_target
    tbnz x0, #63, .cce_not_mine
    cbz x0, 3f
21: ldp x1, x2, [sp, #CE_PATH]
    bl cf_emit_target_err
    b .cce_said
3:  ldr x9, [sp, #CE_THERE]
    cbnz x9, 4f
    ldp x0, x1, [sp, #CE_PATH]
    bl cf_default_file
    cbz x0, 4f
    cmn x0, #E_EXIST                // somebody else was faster
    b.ne .cce_io
    ldr x0, [sp, #CE_PATH]
    add x1, sp, #CE_THERE
    add x2, sp, #CE_MODE
    bl cf_validate_target
    tbnz x0, #63, .cce_not_mine
    cbnz x0, 21b

4:  ADDR x0, cf_env_editor
    bl cf_env_text
    cbnz x0, 41f
    ADDR x0, cf_env_visual
    bl cf_env_text
    cbnz x0, 41f
    ADDR x0, cf_ed_vi
41: add x1, sp, #CE_WORDS
    bl cf_words
    tbz x0, #63, 42f
    ADDR x0, cf_e_quote
    mov x1, #cf_e_quote_len
    bl SYM(error_config)
    b .cce_said
42: cbnz x0, 43f
    ADDR x0, cf_e_no_ed
    mov x1, #cf_e_no_ed_len
    bl SYM(error_config)
    b .cce_said
43: ldr x9, [sp, #CE_WORDS]
    ldr x10, [sp, #CE_PATH]
    str x10, [x9, x0, lsl #3]       // a 0 is behind it
    ldr x0, [x9]
    bl cf_editor_of
    mov x20, x0
    cbnz x0, 5f
    add x0, sp, #CE_BUF
    mov x1, #512
    bl cf_buf_init
    add x0, sp, #CE_BUF
    ADDR x1, cf_e_ed1
    mov x2, #cf_e_ed1_len
    bl cf_buf_push
    ldr x9, [sp, #CE_WORDS]
    ldr x0, [x9]
    bl cf_c_len
    mov x2, x0
    ldr x9, [sp, #CE_WORDS]
    ldr x1, [x9]
    add x0, sp, #CE_BUF
    bl cf_buf_push
    add x0, sp, #CE_BUF
    ADDR x1, cf_e_ed2
    mov x2, #cf_e_ed2_len
    bl cf_buf_push
    ldp x0, x1, [sp, #CE_BUF]
    bl SYM(error_config)
    b .cce_said

5:  ldr x9, [sp, #CE_WORDS]         // by its name alone, wherever EDITOR says that it is
    str x20, [x9]
    mov x0, #RUN_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    str x20, [x19, #RUN_NAME]
    ldr x9, [sp, #CE_WORDS]
    str x9, [x19, #RUN_ARGV]
    bl SYM(run_program)
    tbnz x0, #63, .cce_not_mine
    cbz x0, 6f
    ldr x0, [x19, #RUN_WHY]
    b .cce_io
6:  mov x0, x19
    bl cf_editor_ended
    mov x0, #0
    b .cce_ret
.cce_io:
    bl cf_io_error
.cce_said:
    mov x19, x0
    bl cf_clear_toon
    mov x0, x19
    b .cce_ret
.cce_not_mine:
    mov x0, #NOT_MINE
.cce_ret:
    mov x19, x0
    ldr x9, [sp, #CE_HELD]
    cbz x9, 1f
    add x0, sp, #CE_HOLD
    bl SYM(hold_drop)
1:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CE_FRAME
    ret

// ============================================================================
// Top-level dispatcher: cmd_config
// ============================================================================

// int64_t cmd_config(void): dispatches `br config set|delete|list|get|path|schema|edit`.
FN(cmd_config)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CONFIG_SET
    b.eq 1f
    cmp x0, #CMD_CONFIG_DELETE
    b.eq 2f
    cmp x0, #CMD_CONFIG_LIST
    b.eq 3f
    cmp x0, #CMD_CONFIG_GET
    b.eq 4f
    cmp x0, #CMD_CONFIG_PATH
    b.eq 5f
    cmp x0, #CMD_CONFIG_SCHEMA
    b.eq 6f
    cmp x0, #CMD_CONFIG_EDIT
    b.eq 7f
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
1:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_set)
2:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_delete)
3:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_list)
4:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_get)
5:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_path)
6:  ldp x29, x30, [sp], #16
    b SYM(cmd_config_schema)
7:  ldp x29, x30, [sp], #16
    b cmd_config_edit
END(cmd_config)

NOTE_STACK
