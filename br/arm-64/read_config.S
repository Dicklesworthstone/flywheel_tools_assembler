// read_config.S (arm64): `br config path|schema|list|get` (SPEC.md S24.8-S24.11, l2-reads.txt + l2.txt, lane 2).
// Exports:
//   int64_t cmd_config_path(void)
//   int64_t cmd_config_schema(void)
//   int64_t cmd_config_list(void)
//   int64_t cmd_config_get(void)
// Uses setup.S (yaml_parse, yaml_flatten, setup_open, setup_open_base, setup_follow_redirects),
// heal.S (heal_open_any_schema), jsonv.S, panel.S (table_out, panel_out, txt_*), and errors.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

#define S_IFMT   0xF000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000
#define JV_STR    5
#define JV_OBJECT 7

// OutMode constants (matching shell/src/setting.rt::OutMode)
#define OM_PLAIN  0
#define OM_JSON   1
#define OM_QUIET  2
#define OM_TOON   3
#define OM_RICH   4

// EnvFmt constants
#define EF_NONE   0
#define EF_TEXT   1
#define EF_JSON   2
#define EF_TOON   3

// Source IDs for config_rows_merged (0..7)
#define SRC_DEFAULT 0
#define SRC_JSONL   1
#define SRC_DB      2
#define SRC_LEGACY  3
#define SRC_USER    4
#define SRC_PROJECT 5
#define SRC_ENV     6
#define SRC_CLI     7

// Config KV entry (48 bytes): canonical key, value, source_id, is_raw_json
#define CKV_KEY     0       // STR (16)
#define CKV_VAL     16      // STR (16)
#define CKV_SRC     32      // u64 (SRC_*)
#define CKV_RAW     40      // u64 (0=quoted json str, 1=raw json num)
#define CKV_SIZE    48

// Growable KV list (24 bytes -> 32 aligned)
#define KVL_PTR     0       // CKV *
#define KVL_LEN     8       // u64
#define KVL_CAP     16      // u64
#define KVL_SIZE    32

// ConfigLayer: runtime KVL + startup KVL (64 bytes)
#define CL_RT       0       // KVL (32)
#define CL_ST       32      // KVL (32)
#define CL_SIZE     64

// RC_CTX: command state in arena (zeroed; small fields first so all ldp/stp offsets <= 504)
#define RC_MODE         0       // u32 (OM_*)
#define RC_EXP_JSON     4       // u32 (explicit --json)
#define RC_QUIET        8       // u32 (explicit -q)
#define RC_NO_COLOR     12      // u32 (explicit --no-color)
#define RC_NO_DB        16      // u32 (explicit --no-db)
#define RC_NO_DAEMON    20      // u32
#define RC_NO_FLUSH     24      // u32
#define RC_NO_IMPORT    28      // u32
#define RC_PROJ_ONLY    32      // u32 (--project)
#define RC_USER_ONLY    36      // u32 (--user)
#define RC_HAS_WS       40      // u32 (1 if .beads found)
#define RC_FORCED_RO    44      // u32 (1 if v20/pending merge forces sync.auto_flush/import=false)
#define RC_USER_EXISTS  48      // u32
#define RC_LEG_EXISTS   52      // u32
#define RC_PROJ_EXISTS  56      // u32
#define RC_DB_EXISTS    60      // u32
#define RC_HAS_LT       64      // u32 (explicit --lock-timeout)
#define RC_LT_VAL       72      // u64
#define RC_CLI_DB       80      // STR (--db)
#define RC_CLI_ACTOR    96      // STR (--actor)
#define RC_BEADS_DIR    112     // STR resolved .beads dir
#define RC_EFF_DB       128     // STR effective db path
#define RC_EFF_JSONL    144     // STR effective jsonl path
#define RC_USER_PATH    160     // STR
#define RC_LEG_PATH     176     // STR
#define RC_PROJ_PATH    192     // STR
#define RC_LEG_YAML     208     // STR mapped file (p=0 if absent)
#define RC_USER_YAML    224     // STR mapped file (p=0 if absent)
#define RC_PROJ_YAML    240     // STR mapped file (p=0 if absent)
#define RC_JSONL_BYTES  256     // STR mapped file (p=0 if absent)
#define RC_RAW_KEY      272     // STR (for config get)
#define RC_DB_KVS       288     // KVL (32: db config rows)
#define RC_LAYER        320     // CL_SIZE (64: merged or single layer)
#define RC_TMP_LAYER    384     // CL_SIZE (64: scratch layer)
#define RC_SETUP        448     // SETUP (128)
#define RC_LINE         576     // LINE (32)
#define RC_DB           608     // DB (256)
#define RC_SIZE         864

RODATA
rc_env_home:        .asciz "HOME="
rc_env_user:        .asciz "USER="
rc_env_beads_dir:   .asciz "BEADS_DIR="
rc_env_bd_db:       .asciz "BD_DB="
rc_env_bd_db2:      .asciz "BD_DATABASE="
rc_env_beads_db:    .asciz "BEADS_DB="
rc_env_cache_dir:   .asciz "BEADS_CACHE_DIR="
rc_env_br_fmt:      .asciz "BR_OUTPUT_FORMAT="
rc_env_toon_fmt:    .asciz "TOON_DEFAULT_FORMAT="
rc_env_no_color:    .asciz "NO_COLOR="
rc_env_term:        .asciz "TERM="

rc_s_dot:           .asciz "."
rc_s_beads:         .ascii ".beads"
rc_s_ubeads:        .ascii "_beads"
rc_s_git:           .ascii ".git"
rc_s_cfg_yaml:      .ascii "config.yaml"
rc_s_meta_json:     .ascii "metadata.json"
rc_s_beads_db:      .ascii "beads.db"
rc_s_issues_jl:     .ascii "issues.jsonl"
rc_s_usr_beads:     .ascii ".config/beads/config.yaml"
rc_s_usr_bd:        .ascii ".config/bd/config.yaml"
rc_s_usr_leg:       .ascii ".beads/config.yaml"

rc_s_json:          .ascii "json"
rc_s_toon:          .ascii "toon"
rc_s_text:          .ascii "text"
rc_s_plain:         .ascii "plain"
rc_s_csv:           .ascii "csv"
rc_s_dumb:          .ascii "dumb"
rc_s_true:          .ascii "true"
rc_s_false:         .ascii "false"
rc_s_null:          .ascii "null"
rc_s_br:            .ascii "br"
rc_s_unknown:       .ascii "unknown"
rc_s_id:            .ascii "id"
rc_s_status:        .ascii "status"
rc_s_tomb:          .ascii "tombstone"
rc_s_database:      .ascii "database"
rc_s_jsonl_export:  .ascii "jsonl_export"
rc_s_pm_v1:         .ascii "sync_merge_pending_v1"
rc_s_pm_v2:         .ascii "sync_merge_pending_v2"

// Canonical/startup key names
rc_k_issue_pfx:     .ascii "issue_prefix"
rc_k_issue_pfx_h:   .ascii "issue-prefix"
rc_k_prefix:        .ascii "prefix"
rc_k_min_hash:      .ascii "min_hash_length"
rc_k_min_hash_h:    .ascii "min-hash-length"
rc_k_max_hash:      .ascii "max_hash_length"
rc_k_max_hash_h:    .ascii "max-hash-length"
rc_k_actor:         .ascii "actor"
rc_k_db:            .ascii "db"
rc_k_json:          .ascii "json"
rc_k_disp_color:    .ascii "display.color"
rc_k_no_db:         .ascii "no-db"
rc_k_no_db_u:       .ascii "no_db"
rc_k_no_daemon:     .ascii "no-daemon"
rc_k_sync_af:       .ascii "sync.auto_flush"
rc_k_sync_ai:       .ascii "sync.auto_import"
rc_k_lock_to:       .ascii "lock-timeout"
rc_k_flush_deb:     .ascii "flush-debounce"
rc_k_identity:      .ascii "identity"
rc_k_rem_sync:      .ascii "remote-sync-interval"
rc_k_ext_u:         .ascii "external_projects."
rc_k_ext_h:         .ascii "external-projects."

// Env var names
rc_e_bd_pfx:        .ascii "BD_"
rc_e_flush_deb:     .ascii "BEADS_FLUSH_DEBOUNCE"
rc_e_identity:      .ascii "BEADS_IDENTITY"
rc_e_rem_sync:      .ascii "BEADS_REMOTE_SYNC_INTERVAL"
rc_e_auto_daemon:   .ascii "BEADS_AUTO_START_DAEMON"

// Startup key prefixes (length-prefixed list, terminated by 0)
rc_st_prefixes:
    .byte 4
    .ascii "git."
    .byte 8
    .ascii "routing."
    .byte 11
    .ascii "validation."
    .byte 10
    .ascii "directory."
    .byte 5
    .ascii "sync."
    .byte 8
    .ascii "display."
    .byte 18
    .ascii "external-projects."
    .byte 0

// Startup key exact matches (normalized: trimmed, lowercased, '_' -> '-'; terminated by 0)
rc_st_exacts:
    .byte 5
    .ascii "no-db"
    .byte 9
    .ascii "no-daemon"
    .byte 13
    .ascii "no-auto-flush"
    .byte 14
    .ascii "no-auto-import"
    .byte 10
    .ascii "no-history"
    .byte 4
    .ascii "json"
    .byte 2
    .ascii "db"
    .byte 5
    .ascii "actor"
    .byte 8
    .ascii "identity"
    .byte 14
    .ascii "flush-debounce"
    .byte 12
    .ascii "lock-timeout"
    .byte 20
    .ascii "remote-sync-interval"
    .byte 10
    .ascii "no-git-ops"
    .byte 7
    .ascii "no-push"
    .byte 11
    .ascii "sync-branch"
    .byte 11
    .ascii "sync.branch"
    .byte 17
    .ascii "external-projects"
    .byte 19
    .ascii "hierarchy.max-depth"
    .byte 0

// Source label strings for rich tables
TEXT_LIT rc_src_0, "default"
TEXT_LIT rc_src_1, "jsonl inference"
TEXT_LIT rc_src_2, "db"
TEXT_LIT rc_src_3, "legacy user"
TEXT_LIT rc_src_4, "user config"
TEXT_LIT rc_src_5, ".beads/config"
TEXT_LIT rc_src_6, "environment"
TEXT_LIT rc_src_7, "cli"

// `config path` literals
TEXT_LIT rc_pj_open,    "{\"user_config\":"
TEXT_LIT rc_pj_leg,     ",\"legacy_user_config\":"
TEXT_LIT rc_pj_proj,    ",\"project_config\":"
TEXT_LIT rc_pj_end,     "}\n"
TEXT_LIT rc_pt_user,    "User config"
TEXT_LIT rc_pt_leg,     "Legacy user config: "
TEXT_LIT rc_pt_leg_end, " (found)\n"
TEXT_LIT rc_pt_proj,    "Project config"
TEXT_LIT rc_pt_none,    ": (none)\n"
TEXT_LIT rc_pt_colsp,   ": "
TEXT_LIT rc_pt_exists,  " (exists)\n"
TEXT_LIT rc_pt_notfnd,  " (not found)\n"

// `config schema` static pages (exact byte-for-byte match to setting.rt::config_schema_page)
TEXT_LIT rc_schema_json, "{\"schema_version\":\"br.config.schema.v1\",\"keys\":[{\"key\":\"issue_prefix\",\"aliases\":[\"issue-prefix\",\"prefix\"],\"value_type\":\"string\",\"default\":\"br\",\"description\":\"Prefix for newly created issue ids (existing ids keep theirs)\"},{\"key\":\"min_hash_length\",\"aliases\":[\"min-hash-length\"],\"value_type\":\"integer\",\"default\":\"3\",\"description\":\"Shortest hash suffix tried for new ids\"},{\"key\":\"max_hash_length\",\"aliases\":[\"max-hash-length\"],\"value_type\":\"integer\",\"default\":\"8\",\"description\":\"Longest hash suffix tried for new ids\"},{\"key\":\"max_collision_prob\",\"aliases\":[\"max-collision-prob\"],\"value_type\":\"float\",\"default\":\"0.25\",\"description\":\"Collision probability above which a longer id hash is used\"},{\"key\":\"default_priority\",\"aliases\":[\"default-priority\"],\"value_type\":\"priority\",\"default\":\"2\",\"description\":\"Priority for `br create` when --priority is not given (0-4 or P0-P4)\"},{\"key\":\"default_type\",\"aliases\":[\"default-type\"],\"value_type\":\"issue_type\",\"default\":\"task\",\"description\":\"Issue type for `br create` when --type is not given\"},{\"key\":\"display.color\",\"aliases\":[\"display-color\",\"display_color\"],\"value_type\":\"bool\",\"default\":null,\"description\":\"Force colored (true) or plain (false) output; unset means auto-detect\"},{\"key\":\"sync.auto_flush\",\"aliases\":[\"sync.auto-flush\",\"sync.auto.flush\",\"no_auto_flush\",\"no-auto-flush\",\"no.auto.flush\"],\"value_type\":\"bool\",\"default\":\"true\",\"description\":\"Export issues.jsonl automatically after each successful mutation\"},{\"key\":\"sync.auto_import\",\"aliases\":[\"sync.auto-import\",\"sync.auto.import\",\"no_auto_import\",\"no-auto-import\",\"no.auto.import\"],\"value_type\":\"bool\",\"default\":\"true\",\"description\":\"Import a newer issues.jsonl automatically before commands run\"},{\"key\":\"sync.history_enabled\",\"aliases\":[\"sync.history-enabled\",\"sync.history.enabled\",\"no_history\",\"no-history\",\"no.history\"],\"value_type\":\"bool\",\"default\":\"true\",\"description\":\"Keep bounded JSONL history snapshots under .beads/.br_history\"},{\"key\":\"no_db\",\"aliases\":[\"no-db\",\"no.db\"],\"value_type\":\"bool\",\"default\":\"false\",\"description\":\"JSONL-only mode: never open the SQLite database\"},{\"key\":\"db\",\"aliases\":[\"database\"],\"value_type\":\"path\",\"default\":null,\"description\":\"Database path override (relative paths resolve from the .beads cache dir)\"},{\"key\":\"actor\",\"aliases\":[],\"value_type\":\"string\",\"default\":null,\"description\":\"Actor recorded in audit events when --actor is not given\"},{\"key\":\"claim_exclusive\",\"aliases\":[\"claim-exclusive\",\"claim.exclusive\"],\"value_type\":\"bool\",\"default\":\"false\",\"description\":\"Refuse `br update --claim` on an issue another actor already holds\"},{\"key\":\"lock_timeout\",\"aliases\":[\"lock-timeout\"],\"value_type\":\"integer\",\"default\":null,\"description\":\"SQLite busy / write-lock timeout in milliseconds when --lock-timeout is not given\"},{\"key\":\"external_projects.<name>\",\"aliases\":[\"external-projects.<name>\"],\"value_type\":\"path\",\"default\":null,\"description\":\"Workspace path for `external:<name>:<id>` dependency ids\"}],\"note\":\"Keys under external_projects.<name> are free-form; classic bd startup keys are accepted for compatibility and otherwise ignored.\"}\n"

TEXT_LIT rc_schema_text, "KEY                          TYPE       DEFAULT  DESCRIPTION\nissue_prefix                 string     br       Prefix for newly created issue ids (existing ids keep theirs)\n                             aliases: issue-prefix, prefix\nmin_hash_length              integer    3        Shortest hash suffix tried for new ids\n                             aliases: min-hash-length\nmax_hash_length              integer    8        Longest hash suffix tried for new ids\n                             aliases: max-hash-length\nmax_collision_prob           float      0.25     Collision probability above which a longer id hash is used\n                             aliases: max-collision-prob\ndefault_priority             priority   2        Priority for `br create` when --priority is not given (0-4 or P0-P4)\n                             aliases: default-priority\ndefault_type                 issue_type task     Issue type for `br create` when --type is not given\n                             aliases: default-type\ndisplay.color                bool       -        Force colored (true) or plain (false) output; unset means auto-detect\n                             aliases: display-color, display_color\nsync.auto_flush              bool       true     Export issues.jsonl automatically after each successful mutation\n                             aliases: sync.auto-flush, sync.auto.flush, no_auto_flush, no-auto-flush, no.auto.flush\nsync.auto_import             bool       true     Import a newer issues.jsonl automatically before commands run\n                             aliases: sync.auto-import, sync.auto.import, no_auto_import, no-auto-import, no.auto.import\nsync.history_enabled         bool       true     Keep bounded JSONL history snapshots under .beads/.br_history\n                             aliases: sync.history-enabled, sync.history.enabled, no_history, no-history, no.history\nno_db                        bool       false    JSONL-only mode: never open the SQLite database\n                             aliases: no-db, no.db\ndb                           path       -        Database path override (relative paths resolve from the .beads cache dir)\n                             aliases: database\nactor                        string     -        Actor recorded in audit events when --actor is not given\nclaim_exclusive              bool       false    Refuse `br update --claim` on an issue another actor already holds\n                             aliases: claim-exclusive, claim.exclusive\nlock_timeout                 integer    -        SQLite busy / write-lock timeout in milliseconds when --lock-timeout is not given\n                             aliases: lock-timeout\nexternal_projects.<name>     path       -        Workspace path for `external:<name>:<id>` dependency ids\n                             aliases: external-projects.<name>\n"

// `config list` & `config get` literals
TEXT_LIT rc_t_merged_hdr,   "Current configuration (merged):\n\n"
TEXT_LIT rc_t_rt_hdr,       "Runtime settings:\n"
TEXT_LIT rc_t_st_hdr,       "Startup settings:\n"
TEXT_LIT rc_t_comp1,        "Computed values:\n  prefix: "
TEXT_LIT rc_t_comp2,        "\n  min_hash_length: "
TEXT_LIT rc_t_comp3,        "\n  max_hash_length: "
TEXT_LIT rc_t_comp4,        "\n  actor: "
TEXT_LIT rc_t_proj_hdr,     "Project configuration:\n\n"
TEXT_LIT rc_t_user_hdr,     "User configuration:\n\n"
TEXT_LIT rc_t_empty_ind,    "  (empty)\n"
TEXT_LIT rc_t_no_proj,      "No project config (no .beads directory found)\n"
TEXT_LIT rc_t_empty_json,   "{}\n"
TEXT_LIT rc_t_sp2,          "  "
TEXT_LIT rc_t_nl,           "\n"
TEXT_LIT rc_j_lcb,          "{"
TEXT_LIT rc_j_rcb_nl,       "}\n"
TEXT_LIT rc_j_comma,        ","
TEXT_LIT rc_j_colon,        ":"
TEXT_LIT rc_j_null,         "null"
TEXT_LIT rc_j_key,          "{\"key\":"
TEXT_LIT rc_j_val,          ",\"value\":"
TEXT_LIT rc_j_eff,          ",\"effective_path\":"
TEXT_LIT rc_j_ext_t,        ",\"exists\":true"
TEXT_LIT rc_j_ext_f,        ",\"exists\":false"
TEXT_LIT rc_ck_actor,       "_computed.actor"
TEXT_LIT rc_ck_max_h,       "_computed.max_hash_length"
TEXT_LIT rc_ck_min_h,       "_computed.min_hash_length"
TEXT_LIT rc_ck_pfx,         "_computed.prefix"
TEXT_LIT rc_e_notfound,     "Config key not found: "
TEXT_LIT rc_q_empty,        "\"\""
TEXT_LIT rc_ye_mapval1,     "mapping values are not allowed in this context at line "
TEXT_LIT rc_ye_col,         " column "

// Rich table titles & column headers
TEXT_LIT rc_rt_cfg,         "Configuration"
TEXT_LIT rc_rt_proj,        "Project Configuration"
TEXT_LIT rc_rt_user,        "User Configuration"
TEXT_LIT rc_rt_comp,        "Computed Values"
TEXT_LIT rc_rt_val,         "Config Value"
TEXT_LIT rc_rt_empty_msg,   "No configuration values found."
TEXT_LIT rc_col_key,        "Key"
TEXT_LIT rc_col_val,        "Value"
TEXT_LIT rc_col_src,        "Source"

RELRO
.p2align 3
rc_src_table:
    .quad rc_src_0, rc_src_0_len
    .quad rc_src_1, rc_src_1_len
    .quad rc_src_2, rc_src_2_len
    .quad rc_src_3, rc_src_3_len
    .quad rc_src_4, rc_src_4_len
    .quad rc_src_5, rc_src_5_len
    .quad rc_src_6, rc_src_6_len
    .quad rc_src_7, rc_src_7_len

rc_cols_3:
    .quad rc_col_key, rc_col_key_len
    .word 0, 16, 30, 0
    .quad rc_col_val, rc_col_val_len
    .word 0, 12, 50, 0
    .quad rc_col_src, rc_col_src_len
    .word 0, 12, 20, 0

rc_cols_2:
    .quad rc_col_key, rc_col_key_len
    .word 0, 16, 30, 0
    .quad rc_col_val, rc_col_val_len
    .word 0, 12, 50, 0

TEXT

// ============================================================================
// Low-level helpers
// ============================================================================

.p2align 2
rc_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
rc_memcpy:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  ret

.p2align 2
rc_clear_toon:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ret

.p2align 2
rc_stat_mode:
#ifdef OS_MAC
    ldrh w0, [x0, #STAT_MODE_OFF]
#else
    ldr w0, [x0, #STAT_MODE_OFF]
#endif
    ret

// rc_str_eq(x0=STR *a, x1=STR *b) -> 1 or 0
.p2align 2
rc_str_eq:
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x3, x5
    b.ne 9f
    mov x0, x2
    mov x1, x4
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// rc_str_eq_lit(x0=STR *, x1=lit_p, x2=lit_n) -> 1 or 0
.p2align 2
rc_str_eq_lit:
    ldp x3, x4, [x0]
    cmp x4, x2
    b.ne 9f
    mov x0, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// rc_ascii_ci_eq(x0=p1, x1=n1, x2=p2, x3=n2) -> 1 or 0
.p2align 2
rc_ascii_ci_eq:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w7, w5, #'A'
    cmp w7, #25
    b.hi 2f
    add w5, w5, #32
2:  ldrb w6, [x2, x4]
    sub w7, w6, #'A'
    cmp w7, #25
    b.hi 3f
    add w6, w6, #32
3:  cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// rc_trim_ascii(x0=p, x1=n, x2=STR *out): trims ASCII ws (' ', '\t', '\r', '\n')
.p2align 2
rc_trim_ascii:
    add x3, x0, x1
1:  cmp x0, x3
    b.hs 3f
    ldrb w4, [x0]
    cmp w4, #' '
    b.eq 15f
    cmp w4, #'\t'
    b.eq 15f
    cmp w4, #'\r'
    b.eq 15f
    cmp w4, #'\n'
    b.ne 2f
15: add x0, x0, #1
    b 1b
2:  cmp x0, x3
    b.hs 3f
    ldrb w4, [x3, #-1]
    cmp w4, #' '
    b.eq 25f
    cmp w4, #'\t'
    b.eq 25f
    cmp w4, #'\r'
    b.eq 25f
    cmp w4, #'\n'
    b.ne 3f
25: sub x3, x3, #1
    b 2b
3:  sub x1, x3, x0
    stp x0, x1, [x2]
    ret

// rc_path_join(x0=dir_p, x1=dir_n, x2=sub_p, x3=sub_n, x4=STR *out):
// Joins dir + "/" + sub (if dir_n == 0 -> just sub; avoids double '/'). NUL-terminated in arena.
.p2align 2
rc_path_join:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // dir_p
    mov x20, x1                     // dir_n
    mov x21, x2                     // sub_p
    mov x22, x3                     // sub_n
    mov x23, x4                     // out STR*
    add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    mov x9, #0                      // pos
    cbz x20, 2f
    mov x0, x24
    mov x1, x19
    mov x2, x20
    bl rc_memcpy
    mov x9, x20
    // Add '/' if dir didn't end with '/'
    sub x10, x9, #1
    ldrb w11, [x24, x10]
    cmp w11, #'/'
    b.eq 2f
    mov w11, #'/'
    strb w11, [x24, x9]
    add x9, x9, #1
2:  cbz x22, 3f
    add x0, x24, x9
    mov x1, x21
    mov x2, x22
    stp x9, xzr, [sp, #-16]!
    bl rc_memcpy
    ldp x9, xzr, [sp], #16
    add x9, x9, x22
3:  strb wzr, [x24, x9]
    stp x24, x9, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_u64_to_str(x0=val, x1=STR *out): formats decimal into arena STR
.p2align 2
rc_u64_to_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0                      // buf
    add x10, x9, #31                // write backwards from buf+31
    strb wzr, [x10]
    mov x11, #10
    cbnz x19, 1f
    sub x10, x10, #1
    mov w12, #'0'
    strb w12, [x10]
    b 2f
1:  cbz x19, 2f
    udiv x12, x19, x11
    msub x13, x12, x11, x19
    add w13, w13, #'0'
    sub x10, x10, #1
    strb w13, [x10]
    mov x19, x12
    b 1b
2:  add x14, x9, #31
    sub x14, x14, x10
    stp x10, x14, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_parse_u64(x0=p, x1=n, x2=u64 *out) -> 1 if valid non-empty ASCII decimal u64, else 0
.p2align 2
rc_parse_u64:
    cbz x1, 9f
    mov x9, #0                      // acc
    mov x10, #0                     // i
    mov x11, #10
1:  cmp x10, x1
    b.hs 8f
    ldrb w12, [x0, x10]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 9f
    // Overflow check: acc <= (UINT64_MAX - d) / 10
    mov x13, #-1
    sub x13, x13, x12
    udiv x13, x13, x11
    cmp x9, x13
    b.hi 9f
    mul x9, x9, x11
    add x9, x9, x12
    add x10, x10, #1
    b 1b
8:  str x9, [x2]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// rc_env_fmt_of(x0=env_name_cstr) -> EF_* (0..3)
.p2align 2
rc_env_fmt_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    // [sp, #16..31]: STR trimmed
    bl SYM(env_find)
    cbz x0, 9f
    mov x9, x0
    bl rc_c_len
    mov x1, x0
    mov x0, x9
    add x2, sp, #16
    bl rc_trim_ascii
    ldp x0, x1, [sp, #16]
    ADDR x2, rc_s_json
    mov x3, #4
    bl rc_ascii_ci_eq
    cbz x0, 1f
    mov x0, #EF_JSON
    b 10f
1:  ldp x0, x1, [sp, #16]
    ADDR x2, rc_s_toon
    mov x3, #4
    bl rc_ascii_ci_eq
    cbz x0, 2f
    mov x0, #EF_TOON
    b 10f
2:  ldp x0, x1, [sp, #16]
    ADDR x2, rc_s_text
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, 3f
    ldp x0, x1, [sp, #16]
    ADDR x2, rc_s_plain
    mov x3, #5
    bl rc_ascii_ci_eq
    cbnz x0, 3f
    ldp x0, x1, [sp, #16]
    ADDR x2, rc_s_csv
    mov x3, #3
    bl rc_ascii_ci_eq
    cbz x0, 9f
3:  mov x0, #EF_TEXT
    b 10f
9:  mov x0, #EF_NONE
10: ldp x29, x30, [sp], #48
    ret

// rc_detect_env_fmt() -> EF_*
.p2align 2
rc_detect_env_fmt:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, rc_env_br_fmt
    bl rc_env_fmt_of
    cbnz x0, 9f
    ADDR x0, rc_env_toon_fmt
    bl rc_env_fmt_of
9:  ldp x29, x30, [sp], #16
    ret

// rc_is_tty_color(w0=no_color) -> 1 if TTY colored (also calls rich_mode to init pn_colored), else 0
.p2align 2
rc_is_tty_color:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbnz w0, 9f
    mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 9f
    ADDR x0, rc_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  ADDR x0, rc_env_term
    bl SYM(env_find)
    cbz x0, 2f
    mov x19, x0
    bl rc_c_len
    mov x1, x0
    mov x0, x19
    ADDR x2, rc_s_dumb
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, 9f
2:  bl SYM(rich_mode)
    cmp x0, #1
    cset x0, ge
    b 10f
9:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_detect_mode(x0=RC_CTX *rc) -> OM_*
.p2align 2
rc_detect_mode:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #RC_EXP_JSON]
    cbnz w9, 1f
    ldr w9, [x19, #RC_QUIET]
    cbnz w9, 2f
    bl rc_detect_env_fmt
    cmp x0, #EF_JSON
    b.eq 1f
    cmp x0, #EF_TOON
    b.eq 3f
    ldr w0, [x19, #RC_NO_COLOR]
    bl rc_is_tty_color
    cbnz x0, 4f
    mov x0, #OM_PLAIN
    b 9f
1:  mov x0, #OM_JSON
    b 9f
2:  mov x0, #OM_QUIET
    b 9f
3:  mov x0, #OM_TOON
    b 9f
4:  mov x0, #OM_RICH
9:  str w0, [x19, #RC_MODE]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// User / Legacy / Project paths & light workspace discovery
// ============================================================================

// rc_path_exists(x0=const char *path) -> 1 if stat succeeds (exists), else 0
.p2align 2
rc_path_exists:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    cmp x0, #0
    cset x0, eq
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// rc_resolve_user_paths(x0=RC_CTX *rc): sets RC_USER_PATH/RC_USER_EXISTS and RC_LEG_PATH/RC_LEG_EXISTS.
.p2align 2
rc_resolve_user_paths:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR alt bd path
    mov x19, x0
    ADDR x0, rc_env_home
    bl SYM(env_find)
    cbz x0, 9f                      // HOME unset -> both paths None
    mov x20, x0                     // home_p (may be "")
    bl rc_c_len
    mov x21, x0                     // home_n (may be 0)
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 9f

    // Legacy user config: $HOME/.beads/config.yaml
    mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_usr_leg
    mov x3, #18
    add x4, x19, #RC_LEG_PATH
    bl rc_path_join
    ldr x0, [x19, #RC_LEG_PATH]
    bl rc_path_exists
    str w0, [x19, #RC_LEG_EXISTS]

    // Primary user config: $HOME/.config/beads/config.yaml, falling back to .config/bd/config.yaml if it exists
    mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_usr_beads
    mov x3, #25
    add x4, x19, #RC_USER_PATH
    bl rc_path_join
    ldr x0, [x19, #RC_USER_PATH]
    bl rc_path_exists
    cbz x0, 1f
    mov w9, #1
    str w9, [x19, #RC_USER_EXISTS]
    b 9f
1:  mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_usr_bd
    mov x3, #22
    add x4, sp, #48
    bl rc_path_join
    ldr x0, [sp, #48]
    bl rc_path_exists
    cbz x0, 9f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x19, #RC_USER_PATH]
    mov w11, #1
    str w11, [x19, #RC_USER_EXISTS]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_detect_no_tracker(x0=RC_CTX *rc) -> 1 if definitely no .beads/_beads/.git file & no --db/env overrides
.p2align 2
rc_detect_no_tracker:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: cwd STR, [sp, #48..63]: cand STR, [sp, #80..]: STAT_STRUCT
    ldr x9, [x0, #(RC_CLI_DB + 8)]
    cbnz x9, .Ldnt_no
    ADDR x0, rc_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .Ldnt_no
1:  ADDR x0, rc_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .Ldnt_no
2:  ADDR x0, rc_env_bd_db2
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .Ldnt_no
3:  ADDR x0, rc_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .Ldnt_no
4:  ADDR x0, rc_s_dot
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Ldnt_no
    ldp x19, x20, [sp, #32]
5:  mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_beads
    mov x3, #6
    add x4, sp, #48
    bl rc_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x0, sp, #80
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .Ldnt_no
6:  mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_ubeads
    mov x3, #6
    add x4, sp, #48
    bl rc_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #80
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .Ldnt_no
7:  mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_git
    mov x3, #4
    add x4, sp, #48
    bl rc_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x0, sp, #80
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.eq .Ldnt_no
8:  cmp x20, #1
    b.ls .Ldnt_yes
    sub x9, x20, #1
81: cbz x9, 82f
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.eq 83f
    sub x9, x9, #1
    b 81b
82: mov x20, #1
    b 5b
83: cmp x9, #0
    mov x10, #1
    csel x20, x10, x9, eq
    b 5b
.Ldnt_yes:
    mov x0, #1
    b .Ldnt_ret
.Ldnt_no:
    mov x0, #0
.Ldnt_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// rc_canon_path_lossy(x0=p, x1=n, x2=STR *out):
// Canonicalizes path (or parent dir + basename if leaf doesn't exist yet), NUL-terminated.
.p2align 2
rc_canon_path_lossy:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR parent_c, [sp, #64..79]: STR tmp
    mov x19, x0                     // p (NUL-terminated)
    mov x20, x1                     // n
    mov x21, x2                     // out
    // Try direct file_canon_dir first
    mov x0, x19
    mov x1, x21
    bl SYM(file_canon_dir)
    cbz x0, 9f
    // Split at last '/'
    mov x22, x20
1:  cbz x22, 5f
    sub x22, x22, #1
    ldrb w9, [x19, x22]
    cmp w9, #'/'
    b.ne 1b
    // Copy parent [0..x22) (or "/" if x22==0)
    add x0, x22, #2
    bl SYM(arena_alloc)
    mov x9, x0
    cbnz x22, 2f
    mov w10, #'/'
    strb w10, [x9]
    strb wzr, [x9, #1]
    b 3f
2:  mov x0, x9
    mov x1, x19
    mov x2, x22
    stp x9, xzr, [sp, #-16]!
    bl rc_memcpy
    ldp x9, xzr, [sp], #16
    strb wzr, [x9, x22]
3:  mov x0, x9
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 5f
    ldp x0, x1, [sp, #48]
    add x2, x19, x22
    add x2, x2, #1
    sub x3, x20, x22
    sub x3, x3, #1
    mov x4, x21
    bl rc_path_join
    b 9f
5:  // Relative without '/' -> join cwd + p
    ADDR x0, rc_s_dot
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 6f
    ldp x0, x1, [sp, #48]
    mov x2, x19
    mov x3, x20
    mov x4, x21
    bl rc_path_join
    b 9f
6:  stp x19, x20, [x21]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_discover_light(x0=RC_CTX *rc) -> 0 ok (sets RC_HAS_WS, RC_BEADS_DIR, RC_EFF_DB, RC_EFF_JSONL), NOT_MINE err
// Lightweight .beads discovery without parsing config.yaml or opening DB (used for `config path` & fallback).
.p2align 2
rc_discover_light:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR cwd, [sp, #64..79]: STR cand, [sp, #80..95]: STR redir
    mov x19, x0
    // Reject if env overrides set (let setup_open handle complex env discovery)
    ADDR x0, rc_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .Ldl_nm
1:  ADDR x0, rc_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .Ldl_nm
2:  ADDR x0, rc_env_bd_db2
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .Ldl_nm
3:  ADDR x0, rc_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .Ldl_nm

4:  // Walk upward from cwd for .beads or _beads
    ADDR x0, rc_s_dot
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Ldl_nm
    ldp x20, x21, [sp, #48]
5:  mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_beads
    mov x3, #6
    add x4, sp, #64
    bl rc_path_join
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x0, sp, #96
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq 10f
6:  mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_ubeads
    mov x3, #6
    add x4, sp, #64
    bl rc_path_join
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #96
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq 10f
7:  // Check linked worktree .git file -> NOT_MINE (handled by setup_open_base)
    mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_git
    mov x3, #4
    add x4, sp, #64
    bl rc_path_join
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x0, sp, #96
    bl rc_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.eq .Ldl_nm
8:  cmp x21, #1
    b.ls 20f                        // reached "/" -> no tracker
    sub x9, x21, #1
81: cbz x9, 82f
    ldrb w10, [x20, x9]
    cmp w10, #'/'
    b.eq 83f
    sub x9, x9, #1
    b 81b
82: mov x21, #1
    b 5b
83: cmp x9, #0
    mov x10, #1
    csel x21, x10, x9, eq
    b 5b

10: // Found .beads/_beads dir in [sp, #64..79]; follow redirects via setup_follow_redirects
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl SYM(setup_follow_redirects)
    cbz x0, .Ldl_nm
    ldp x20, x21, [sp, #80]
    stp x20, x21, [x19, #RC_BEADS_DIR]
    mov w9, #1
    str w9, [x19, #RC_HAS_WS]
    // Resolve eff_jsonl = beads_dir/issues.jsonl
    mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_issues_jl
    mov x3, #12
    add x4, x19, #RC_EFF_JSONL
    bl rc_path_join
    // Resolve eff_db: if RC_CLI_DB set, canonicalize it; else beads_dir/beads.db
    ldp x0, x1, [x19, #RC_CLI_DB]
    cbz x1, 12f
    add x2, x19, #RC_EFF_DB
    bl rc_canon_path_lossy
    b 15f
12: mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_beads_db
    mov x3, #8
    add x4, x19, #RC_EFF_DB
    bl rc_path_join
15: mov x0, #0
    b .Ldl_ret

20: // No tracker found (unless --db was given)
    ldr x9, [x19, #(RC_CLI_DB + 8)]
    cbnz x9, .Ldl_nm
    mov x0, #0
    b .Ldl_ret

.Ldl_nm:
    mov x0, #NOT_MINE
.Ldl_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// ============================================================================
// Key canonicalization, startup classification, and 8-layer config map engine
// ============================================================================

// rc_canonical_key(x0=p, x1=n, x2=STR *out):
// Trims ASCII ws; if starts with external_projects. / external-projects. (ci) preserves rest case;
// else ASCII lowercases and replaces '-' -> '_'.
.p2align 2
rc_canonical_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR trimmed
    mov x21, x2                     // out
    add x2, sp, #48
    bl rc_trim_ascii
    ldp x19, x20, [sp, #48]
    // Check external_projects. / external-projects. (len >= 18)
    cmp x20, #18
    b.lo 5f
    mov x0, x19
    mov x1, #18
    ADDR x2, rc_k_ext_u
    mov x3, #18
    bl rc_ascii_ci_eq
    cbnz x0, 2f
    mov x0, x19
    mov x1, #18
    ADDR x2, rc_k_ext_h
    mov x3, #18
    bl rc_ascii_ci_eq
    cbz x0, 5f
2:  // "external_projects." + original suffix[18..x20)
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, rc_k_ext_u
    mov x2, #18
    bl rc_memcpy
    add x0, x22, #18
    add x1, x19, #18
    sub x2, x20, #18
    bl rc_memcpy
    strb wzr, [x22, x20]
    stp x22, x20, [x21]
    b 9f
5:  // Normal key: lowercase & '-' -> '_'
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
6:  cmp x9, x20
    b.hs 7f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 61f
    add w10, w10, #32
61: cmp w10, #'-'
    b.ne 62f
    mov w10, #'_'
62: strb w10, [x22, x9]
    add x9, x9, #1
    b 6b
7:  strb wzr, [x22, x20]
    stp x22, x20, [x21]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_normalize_key(x0=p, x1=n, x2=STR *out): trims, ASCII lowercases, replaces '_' -> '-'
.p2align 2
rc_normalize_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x21, x2
    add x2, sp, #48
    bl rc_trim_ascii
    ldp x19, x20, [sp, #48]
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 11f
    add w10, w10, #32
11: cmp w10, #'_'
    b.ne 12f
    mov w10, #'-'
12: strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:  strb wzr, [x22, x20]
    stp x22, x20, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_is_startup_key(x0=p, x1=n) -> 1 if startup key, else 0
.p2align 2
rc_is_startup_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR norm
    add x2, sp, #48
    bl rc_normalize_key
    ldp x19, x20, [sp, #48]         // norm_p, norm_n
    // 1. Check prefixes
    ADDR x21, rc_st_prefixes
1:  ldrb w22, [x21], #1
    cbz w22, 2f
    cmp x20, x22
    b.lo 15f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 7f
15: add x21, x21, x22
    b 1b
2:  // 2. Check exact matches
    ADDR x21, rc_st_exacts
3:  ldrb w22, [x21], #1
    cbz w22, 8f
    cmp x20, x22
    b.ne 35f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 7f
35: add x21, x21, x22
    b 3b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_kvl_put(x0=KVL *, x1=STR *key, x2=STR *val, x3=src_id, x4=raw_flag):
// Updates existing entry with matching exact key, or appends a new CKV.
.p2align 2
rc_kvl_put:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // kvl
    mov x20, x1                     // key STR*
    mov x21, x2                     // val STR*
    mov x22, x3                     // src
    mov x23, x4                     // raw
    ldp x24, x25, [x19, #KVL_PTR]   // ptr, len
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    mov x9, #CKV_SIZE
    madd x0, x26, x9, x24
    mov x1, x20
    bl rc_str_eq
    cbnz x0, 3f
    add x26, x26, #1
    b 1b
3:  // Update in place
    mov x9, #CKV_SIZE
    madd x10, x26, x9, x24
    ldp x11, x12, [x21]
    stp x11, x12, [x10, #CKV_VAL]
    stp x22, x23, [x10, #CKV_SRC]
    b 9f
2:  // Grow if len == cap
    ldr x9, [x19, #KVL_CAP]
    cmp x25, x9
    b.lo 4f
    mov x10, #16
    lsl x11, x9, #1
    cmp x9, #0
    csel x9, x10, x11, eq
    mov x10, #CKV_SIZE
    mul x0, x9, x10
    stp x9, xzr, [sp, #-16]!
    bl SYM(arena_alloc)
    ldp x9, xzr, [sp], #16
    mov x26, x0                     // new ptr
    cbz x25, 25f
    mov x1, x24
    mov x10, #CKV_SIZE
    mul x2, x25, x10
    bl rc_memcpy
25: mov x24, x26
    str x24, [x19, #KVL_PTR]
    str x9, [x19, #KVL_CAP]
4:  mov x9, #CKV_SIZE
    madd x10, x25, x9, x24
    ldp x11, x12, [x20]
    stp x11, x12, [x10, #CKV_KEY]
    ldp x11, x12, [x21]
    stp x11, x12, [x10, #CKV_VAL]
    stp x22, x23, [x10, #CKV_SRC]
    add x25, x25, #1
    str x25, [x19, #KVL_LEN]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rc_layer_insert(x0=CL *, x1=STR *raw_key, x2=STR *val, x3=src_id):
// Canonicalizes key, classifies startup vs runtime, inserts into CL_ST or CL_RT.
.p2align 2
rc_layer_insert:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR canon_key
    mov x19, x0                     // cl
    mov x20, x1                     // raw_key STR*
    mov x21, x2                     // val STR*
    mov x22, x3                     // src_id
    ldp x0, x1, [x20]
    add x2, sp, #48
    bl rc_canonical_key
    ldp x0, x1, [x20]
    bl rc_is_startup_key
    add x9, x19, #CL_ST
    add x10, x19, #CL_RT
    cmp x0, #0
    csel x0, x9, x10, ne
    add x1, sp, #48
    mov x2, x21
    mov x3, x22
    mov x4, #0
    bl rc_kvl_put
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_kvl_find(x0=KVL *, x1=STR *key) -> CKV * or 0
.p2align 2
rc_kvl_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #KVL_PTR]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    mov x9, #CKV_SIZE
    madd x0, x22, x9, x19
    mov x1, x21
    bl rc_str_eq
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  mov x9, #CKV_SIZE
    madd x0, x22, x9, x19
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_kvl_find_norm(x0=KVL *, x1=norm_lit_p, x2=norm_lit_n) -> CKV * or 0
.p2align 2
rc_kvl_find_norm:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR tmp norm
    ldp x19, x20, [x0, #KVL_PTR]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    mov x9, #CKV_SIZE
    madd x24, x23, x9, x19
    ldp x0, x1, [x24, #CKV_KEY]
    add x2, sp, #64
    bl rc_normalize_key
    add x0, sp, #64
    mov x1, x21
    mov x2, x22
    bl rc_str_eq_lit
    cbnz x0, 7f
    add x23, x23, #1
    b 1b
7:  mov x0, x24
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rc_kvl_sort(x0=KVL *): bottom-up stable mergesort on CKV array by CKV_KEY (k_compare).
.p2align 2
rc_kvl_sort:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    ldp x19, x20, [x0, #KVL_PTR]
    cmp x20, #1
    b.ls 9f
    mov x9, #CKV_SIZE
    mul x0, x20, x9
    bl SYM(arena_alloc)
    mov x21, x0                     // tmp
    mov x22, #1                     // width
1:  cmp x22, x20
    b.hs 9f
    mov x23, #0                     // left
2:  cmp x23, x20
    b.hs 8f
    add x24, x23, x22               // mid
    cmp x24, x20
    csel x24, x24, x20, lo
    add x25, x24, x22               // right
    cmp x25, x20
    csel x25, x25, x20, lo
    mov x26, x23                    // i
    mov x27, x24                    // j
    mov x14, x23                    // out
3:  cmp x26, x24
    b.hs 5f
    cmp x27, x25
    b.hs 4f
    stp x14, xzr, [sp, #-16]!
    mov x9, #CKV_SIZE
    madd x0, x26, x9, x19
    madd x1, x27, x9, x19
    bl SYM(k_compare)
    ldp x14, xzr, [sp], #16
    cmp x0, #0
    b.gt 35f
    mov x9, #CKV_SIZE
    madd x0, x14, x9, x21
    madd x1, x26, x9, x19
    mov x2, #CKV_SIZE
    bl rc_memcpy
    add x26, x26, #1
    add x14, x14, #1
    b 3b
35: mov x9, #CKV_SIZE
    madd x0, x14, x9, x21
    madd x1, x27, x9, x19
    mov x2, #CKV_SIZE
    bl rc_memcpy
    add x27, x27, #1
    add x14, x14, #1
    b 3b
4:  cmp x26, x24
    b.hs 6f
    mov x9, #CKV_SIZE
    madd x0, x14, x9, x21
    madd x1, x26, x9, x19
    mov x2, #CKV_SIZE
    bl rc_memcpy
    add x26, x26, #1
    add x14, x14, #1
    b 4b
5:  cmp x27, x25
    b.hs 6f
    mov x9, #CKV_SIZE
    madd x0, x14, x9, x21
    madd x1, x27, x9, x19
    mov x2, #CKV_SIZE
    bl rc_memcpy
    add x27, x27, #1
    add x14, x14, #1
    b 5b
6:  mov x9, #CKV_SIZE
    madd x0, x23, x9, x19
    madd x1, x23, x9, x21
    sub x2, x25, x23
    mul x2, x2, x9
    bl rc_memcpy
    mov x23, x25
    b 2b
8:  lsl x22, x22, #1
    b 1b
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Simple YAML scalar anchor pre-expander (&name val / *name) + yaml_parse + yaml_flatten
// ============================================================================

// rc_expand_yaml_anchors(x0=p, x1=n, x2=STR *out):
// If text contains '&' or '*', expands simple top-level/line scalar anchors `k: &anc val` and `k: *anc`.
// Otherwise sets *out = {p, n} unchanged.
.p2align 2
rc_expand_yaml_anchors:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103]: out STR*
    // [sp, #112..303]: up to 6 anchor entries (32B each: name STR + val STR = 192B)
    // [sp, #304]: nanchors
    mov x19, x0                     // p
    mov x20, x1                     // n
    str x2, [sp, #96]
    str xzr, [sp, #304]

    // Quick scan for '&' or '*'
    mov x9, #0
    mov w10, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w11, [x19, x9]
    cmp w11, #'&'
    b.eq 15f
    cmp w11, #'*'
    b.ne 16f
15: mov w10, #1
    b 2f
16: add x9, x9, #1
    b 1b
2:  cbnz w10, 3f
    ldr x9, [sp, #96]
    stp x19, x20, [x9]
    b .Leya_ret

3:  // Allocate output buffer (max 4*n + 256)
    lsl x0, x20, #2
    add x0, x0, #256
    bl SYM(arena_alloc)
    mov x21, x0                     // out_buf
    mov x22, #0                     // out_len
    mov x23, #0                     // pos = 0

.Leya_line:
    cmp x23, x20
    b.hs .Leya_done
    // Find end of line [x23..x24)
    mov x24, x23
4:  cmp x24, x20
    b.hs 45f
    ldrb w9, [x19, x24]
    cmp w9, #'\n'
    b.eq 45f
    add x24, x24, #1
    b 4b
45: // Find ':' followed by space/tab on this line
    mov x25, x23
5:  cmp x25, x24
    b.hs .Leya_copy_raw
    ldrb w9, [x19, x25]
    cmp w9, #'#'
    b.eq .Leya_copy_raw
    cmp w9, #':'
    b.ne 55f
    add x10, x25, #1
    cmp x10, x24
    b.hs .Leya_copy_raw
    ldrb w11, [x19, x10]
    cmp w11, #' '
    b.eq 6f
    cmp w11, #'\t'
    b.eq 6f
55: add x25, x25, #1
    b 5b

6:  // Skip spaces after ':' -> x26 = start of value
    add x26, x25, #1
61: cmp x26, x24
    b.hs .Leya_copy_raw
    ldrb w9, [x19, x26]
    cmp w9, #' '
    b.eq 62f
    cmp w9, #'\t'
    b.ne 63f
62: add x26, x26, #1
    b 61b

63: // Check if value starts with '&' (anchor definition) or '*' (alias ref)
    ldrb w9, [x19, x26]
    cmp w9, #'&'
    b.eq .Leya_anchor
    cmp w9, #'*'
    b.eq .Leya_alias
    b .Leya_copy_raw

.Leya_anchor:
    // Parse anchor name [x26+1..x27) up to space/tab/eol
    add x27, x26, #1
7:  cmp x27, x24
    b.hs .Leya_copy_raw
    ldrb w9, [x19, x27]
    cmp w9, #' '
    b.eq 71f
    cmp w9, #'\t'
    b.eq 71f
    add x27, x27, #1
    b 7b
71: // Skip spaces after anchor name -> x28 = value start
    mov x28, x27
72: cmp x28, x24
    b.hs .Leya_copy_raw
    ldrb w9, [x19, x28]
    cmp w9, #' '
    b.eq 73f
    cmp w9, #'\t'
    b.ne 74f
73: add x28, x28, #1
    b 72b
74: // Record anchor (name = [x26+1..x27), val = [x28..x24)) if slot available
    ldr x9, [sp, #304]
    cmp x9, #6
    b.hs 75f
    add x10, sp, #112
    add x10, x10, x9, lsl #5
    add x11, x19, x26
    add x11, x11, #1
    sub x12, x27, x26
    sub x12, x12, #1
    stp x11, x12, [x10]
    add x11, x19, x28
    sub x12, x24, x28
    stp x11, x12, [x10, #16]
    add x9, x9, #1
    str x9, [sp, #304]
75: // Emit prefix [x23..x26) + value [x28..x24)
    add x0, x21, x22
    add x1, x19, x23
    sub x2, x26, x23
    bl rc_memcpy
    sub x9, x26, x23
    add x22, x22, x9
    add x0, x21, x22
    add x1, x19, x28
    sub x2, x24, x28
    bl rc_memcpy
    sub x9, x24, x28
    add x22, x22, x9
    b .Leya_eol

.Leya_alias:
    // Parse alias name [x26+1..x27) up to space/tab/\r/eol
    add x27, x26, #1
8:  cmp x27, x24
    b.hs 81f
    ldrb w9, [x19, x27]
    cmp w9, #' '
    b.eq 81f
    cmp w9, #'\t'
    b.eq 81f
    cmp w9, #'\r'
    b.eq 81f
    add x27, x27, #1
    b 8b
81: add x11, x19, x26
    add x11, x11, #1                // alias_p
    sub x12, x27, x26
    sub x12, x12, #1                // alias_n
    ldr x28, [sp, #304]             // nanchors
    mov x9, #0
82: cmp x9, x28
    b.hs .Leya_copy_raw
    add x10, sp, #112
    add x10, x10, x9, lsl #5
    ldr x13, [x10, #8]
    cmp x13, x12
    b.ne 83f
    stp x9, x10, [sp, #-16]!
    stp x11, x12, [sp, #-16]!
    ldr x0, [x10]
    mov x1, x11
    mov x2, x12
    bl SYM(k_equal)
    ldp x11, x12, [sp], #16
    ldp x9, x10, [sp], #16
    cbnz x0, 84f
83: add x9, x9, #1
    b 82b
84: // Matched anchor at x10! Emit [x23..x26) + anchor_val
    stp x10, xzr, [sp, #-16]!
    add x0, x21, x22
    add x1, x19, x23
    sub x2, x26, x23
    bl rc_memcpy
    ldp x10, xzr, [sp], #16
    sub x9, x26, x23
    add x22, x22, x9
    ldp x1, x2, [x10, #16]
    stp x2, xzr, [sp, #-16]!
    add x0, x21, x22
    bl rc_memcpy
    ldp x2, xzr, [sp], #16
    add x22, x22, x2
    b .Leya_eol

.Leya_copy_raw:
    add x0, x21, x22
    add x1, x19, x23
    sub x2, x24, x23
    bl rc_memcpy
    sub x9, x24, x23
    add x22, x22, x9

.Leya_eol:
    cmp x24, x20
    b.hs .Leya_done
    mov w9, #'\n'
    strb w9, [x21, x22]
    add x22, x22, #1
    add x23, x24, #1
    b .Leya_line

.Leya_done:
    ldr x9, [sp, #96]
    stp x21, x22, [x9]

.Leya_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// rc_yaml_diag_nested_colon(x0=p, x1=n, x2=STR *out_msg) -> 1 if matched, else 0.
// Matches serde_norway's "mapping values are not allowed in this context at line L column C"
// for an unquoted nested ':' followed by space/tab/EOL inside a plain mapping value.
.p2align 2
rc_yaml_diag_nested_colon:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR tmp1, [sp, #96..111]: STR tmp2
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out_msg
    mov x22, #0                     // pos
    mov x23, #0                     // line_no
1:  cmp x22, x20
    b.hs 90f
    add x23, x23, #1
    mov x24, x22                    // line_start
2:  cmp x22, x20
    b.hs 3f
    ldrb w9, [x19, x22]
    cmp w9, #'\n'
    b.eq 25f
    add x22, x22, #1
    b 2b
25: mov x25, x22                    // line_end (before \n)
    add x22, x22, #1                // next line start
    b 4f
3:  mov x25, x22
4:  // Strip trailing \r
    cmp x25, x24
    b.ls 1b
    sub x9, x25, #1
    ldrb w10, [x19, x9]
    cmp w10, #'\r'
    b.ne 41f
    mov x25, x9
41: // Skip leading spaces
    mov x26, x24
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
    // Scan simple ASCII key [A-Za-z0-9_.-]+ followed by ':' + (space|tab)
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
    add x26, x26, #1                // 1-based column
    mov x0, x23
    add x1, sp, #80
    bl rc_u64_to_str
    mov x0, x26
    add x1, sp, #96
    bl rc_u64_to_str
    ldr x9, [sp, #88]
    ldr x10, [sp, #104]
    mov x11, #rc_ye_mapval1_len
    mov x12, #rc_ye_col_len
    add x24, x11, x12
    add x24, x24, x9
    add x24, x24, x10
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x1, rc_ye_mapval1
    mov x2, #rc_ye_mapval1_len
    bl rc_memcpy
    mov x9, #rc_ye_mapval1_len
    add x22, x25, x9
    mov x0, x22
    ldp x1, x2, [sp, #80]
    bl rc_memcpy
    ldr x9, [sp, #88]
    add x22, x22, x9
    mov x0, x22
    ADDR x1, rc_ye_col
    mov x2, #rc_ye_col_len
    bl rc_memcpy
    mov x9, #rc_ye_col_len
    add x22, x22, x9
    mov x0, x22
    ldp x1, x2, [sp, #96]
    bl rc_memcpy
    strb wzr, [x25, x24]
    stp x25, x24, [x21]
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rc_yaml_into_layer(x0=yaml_p, x1=yaml_n, x2=CL *layer, x3=src_id) -> 0 ok, >0 emitted YAML_ERROR status, -1 NOT_MINE
.p2align 2
rc_yaml_into_layer:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   STR expanded
    // [sp, #80..111]:  YAML_NODE (32B)
    // [sp, #112..119]: YAML_KV *
    // [sp, #128..143]: STR diag_msg
    cbz x0, 8f                      // absent -> ok
    mov x19, x2                     // layer
    mov x20, x3                     // src_id
    add x2, sp, #64
    bl rc_expand_yaml_anchors
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl SYM(yaml_parse)
    cbz x0, 05f
    ldp x0, x1, [sp, #64]
    add x2, sp, #128
    bl rc_yaml_diag_nested_colon
    cbz x0, 9f
    ldp x0, x1, [sp, #128]
    bl SYM(error_yaml)
    b 10f
05: add x0, sp, #80
    add x1, sp, #112
    bl SYM(yaml_flatten)
    mov x21, x0                     // count
    ldr x22, [sp, #112]             // YAML_KV * (32B each: key STR + val STR)
    mov x23, #0
1:  cmp x23, x21
    b.hs 8f
    add x24, x22, x23, lsl #5
    mov x0, x19
    mov x1, x24                     // &kv.key
    add x2, x24, #16                // &kv.val
    mov x3, x20
    bl rc_layer_insert
    add x23, x23, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ============================================================================
// JSONL prefix inference, DB config/metadata probe, Env layer, CLI layer
// ============================================================================

// rc_jsonl_first_prefix(x0=p, x1=n, x2=STR *out) -> 1 if found, else 0
// Scans JSONL lines via jsonv_parse for first non-tombstone issue with non-empty "id" containing '-'
// (splitting at last '-' with 0 < dash && dash + 1 < len).
.p2align 2
rc_jsonl_first_prefix:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:   JSONV (24B)
    // [sp, #88..119]:  JSONV_ERR (32B)
    // [sp, #120..135]: STR trimmed
    mov x19, x0
    mov x20, x1
    mov x21, x2                     // out STR*
    cbz x19, 8f
    mov x22, #0                     // pos
1:  cmp x22, x20
    b.hs 8f
    mov x23, x22
2:  cmp x23, x20
    b.hs 25f
    ldrb w9, [x19, x23]
    cmp w9, #'\n'
    b.eq 25f
    add x23, x23, #1
    b 2b
25: add x0, x19, x22
    sub x1, x23, x22
    add x2, sp, #120
    bl rc_trim_ascii
    ldp x0, x1, [sp, #120]
    cbz x1, 6f
    add x2, sp, #64
    add x3, sp, #88
    bl SYM(jsonv_parse)
    cbnz x0, 6f
    ldr x9, [sp, #64]
    cmp x9, #JV_OBJECT
    b.ne 6f
    // Check status != "tombstone"
    add x0, sp, #64
    ADDR x1, rc_s_status
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 3f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 3f
    ldr x10, [x0, #16]
    cmp x10, #9
    b.ne 3f
    ldr x0, [x0, #8]
    ADDR x1, rc_s_tomb
    mov x2, #9
    bl SYM(k_equal)
    cbnz x0, 6f
3:  // Get "id"
    add x0, sp, #64
    ADDR x1, rc_s_id
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 6f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 6f
    ldp x24, x10, [x0, #8]          // id_p, id_n
    cmp x10, #3
    b.lo 6f
    // Find LAST '-' in id_p[0..id_n)
    sub x11, x10, #1
4:  cbz x11, 6f
    ldrb w12, [x24, x11]
    cmp w12, #'-'
    b.eq 5f
    sub x11, x11, #1
    b 4b
5:  // 0 < x11 && x11 + 1 < x10
    add x12, x11, #1
    cmp x12, x10
    b.hs 6f
    stp x24, x11, [x21]
    mov x0, #1
    b 9f
6:  add x22, x23, #1
    b 1b
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// rc_db_meta_cb(x0=DB_ROW*, x1=RC_CTX *rc): detects sync_merge_pending_v1/v2 in metadata table
.p2align 2
rc_db_meta_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79]: DB_VAL[2], [sp, #80]: ncols
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cbz x9, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ADDR x1, rc_s_pm_v1
    mov x2, #21
    bl rc_str_eq_lit
    cbnz x0, 1f
    add x0, sp, #(32 + DV_PTR)
    ADDR x1, rc_s_pm_v2
    mov x2, #21
    bl rc_str_eq_lit
    cbz x0, 8f
1:  mov w9, #1
    str w9, [x19, #RC_FORCED_RO]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rc_db_cfg_cb(x0=DB_ROW*, x1=RC_CTX *rc): collects non-startup TEXT rows from config table into RC_DB_KVS
.p2align 2
rc_db_cfg_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79]: DB_VAL[2], [sp, #80]: ncols
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    bl rc_is_startup_key
    cbnz x0, 8f
    add x0, x19, #RC_DB_KVS
    add x1, sp, #(32 + DV_PTR)
    add x2, sp, #(32 + DV_SIZE + DV_PTR)
    mov x3, #SRC_DB
    mov x4, #0
    bl rc_kvl_put
8:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rc_start_lock(x0=RC_CTX *rc) -> 0, br's status when it can't lock, or NOT_MINE.
// Where there is no database, br has these locks for a moment before it looks at the settings, and .write.lock stays behind
.p2align 2
rc_start_lock:
    stp x29, x30, [sp, #-(32 + H_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #RC_HAS_WS]
    cbz w9, 7f
    ldr w9, [x19, #RC_DB_EXISTS]
    cbnz w9, 7f
    ldr w9, [x19, #RC_NO_DB]
    cbnz w9, 7f
    bl SYM(setup_no_db)
    cbnz x0, 7f
    ldr x9, [x19, #(RC_SETUP + SU_DIR + 8)]
    cbnz x9, 1f                     // setup_open refused the settings, and rc_discover_light found these
    ldp x9, x10, [x19, #RC_BEADS_DIR]
    stp x9, x10, [x19, #(RC_SETUP + SU_DIR)]
    ldp x9, x10, [x19, #RC_EFF_DB]
    stp x9, x10, [x19, #(RC_SETUP + SU_DB)]
1:  add x0, x19, #RC_SETUP
    mov x1, #HOLD_TWO
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
7:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + H_SIZE)
    ret

// rc_folder_exists(x0 = path, a C string) -> 1 if the folder of this file is there, else 0
.p2align 2
rc_folder_exists:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl SYM(c_length)
    mov x20, x0
1:  cbz x20, 7f                     // only a name
    sub x20, x20, #1
    ldrb w9, [x19, x20]
    cmp w9, #'/'
    b.ne 1b
    add x0, x20, #2
    bl SYM(arena_alloc)
    mov x9, #0
2:  ldrb w10, [x19, x9]             // with its slash
    strb w10, [x0, x9]
    cmp x9, x20
    add x9, x9, #1
    b.lo 2b
    bl rc_path_exists
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_probe_db(x0=RC_CTX *rc) -> 0 ok, NOT_MINE on corrupt/unreadable non-empty DB
.p2align 2
rc_probe_db:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #RC_HAS_WS]
    cbz w9, 8f
    ldr x0, [x19, #RC_EFF_DB]
    cbz x0, 8f
    // Record RC_DB_EXISTS regardless of --no-db (setting_cfg_get_db_exists)
    bl rc_path_exists
    str w0, [x19, #RC_DB_EXISTS]
    cbnz w0, 04f
    ldr x0, [x19, #RC_EFF_DB]       // br stops where its folder isn't there, either (7), or takes another prefix with --no-db
    bl rc_folder_exists
    cbz x0, 9f
    b 8f
04:
    // If --no-db (CLI or startup config), still read config rows if DB opens, but never force RO or fail!
    ldr w20, [x19, #RC_NO_DB]
    cbnz w20, 0f
    bl SYM(setup_no_db)
    mov w20, w0                     // w20 = eff_no_db
0:  // Register DB with held.S::read_watch before first read (config list/get don't call rows_open)
    cbnz w20, 02f
    ldr x9, [x19, #(RC_SETUP + SU_DB + 8)]
    cbz x9, 02f
    ldr x0, [x19, #RC_EFF_DB]
    add x1, sp, #32
    bl SYM(sys_stat)
    cbnz x0, 01f
    ldr x9, [sp, #(32 + STAT_SIZE_OFF)]
    cbz x9, 02f                     // br locks nothing for a file of 0 bytes
01: add x0, x19, #RC_SETUP
    bl SYM(read_watch)
02: // Open via heal_open_any_schema (supports v12/v18/v19/v20 without upgrading!)
    ldr x0, [x19, #RC_EFF_DB]
    add x1, x19, #RC_DB
    bl SYM(heal_open_any_schema)
    cbnz x0, 021f
    ldr x0, [x19, #RC_EFF_DB]
    add x1, x19, #RC_DB
    bl SYM(heal_shm_short)
    cbz x0, 05f
    cbnz w20, 8f
    ADDR x9, SYM(g_notice)
    ldr x10, [x9, #8]
    cbnz x10, 03f
    add x0, x19, #RC_SETUP
    mov x1, #(4 | 8)                // REFUSE_BUSY | REFUSE_WARN_ONLY
    mov x2, #0
    bl SYM(open_refused)
    cbnz x0, 9f
    b 03f
021:
    cbnz w20, 8f                    // under --no-db, ignore unreadable DB cleanly
    // Empty / unreadable / header-corrupt DB -> emit sync_merge_pending_unknown (if heal_startup didn't already) + force RO!
    ADDR x9, SYM(g_notice)
    ldr x10, [x9, #8]
    cbnz x10, 03f
    ldr x0, [x19, #RC_EFF_DB]
    bl SYM(heal_emit_pm_unknown_for_db)
    cbnz x0, 9f
03: mov w10, #1
    str w10, [x19, #RC_FORCED_RO]
    b 8f
05: cbnz w20, 2f                    // under --no-db, skip forced-RO check (afterdoc_get_v20_nodb_af_json)
    ldp x0, x1, [x19, #(RC_SETUP + SU_DB)]
    cbz x1, 051f
    add x2, sp, #32
    bl SYM(recover_unable)
    cbz x0, 051f
    cmp x0, #1
    b.eq 052f
    cmp x0, #3
    b.eq 054f                       // recover.S has looked at one that is in use, and br refuses an empty one, too: not ported
    ldr w9, [x19, #(RC_DB + DB_USER_VERSION)]
    cmp w9, #19
    b.eq 051f                       // br makes an older one anew. In the port's way the other name would keep the old one
054: mov x0, #NOT_MINE
    b 9f
052: add x0, x19, #RC_SETUP          // the engine can't open it, and br reads it all the same
    mov x1, #8                      // REFUSE_KIND_DB | REFUSE_WARN_ONLY
    add x2, sp, #32
    bl SYM(open_refused)
    cbnz x0, 9f
    b 03b
051:
    // If schema != 19 -> forced read-only mode
    ldr w9, [x19, #(RC_DB + DB_USER_VERSION)]
    cmp w9, #19
    b.eq 1f
    ldr x1, [x19, #(RC_SETUP + SU_JSONL)]
    cbz x1, 06f
    mov x0, #AT_FDCWD               // br takes the locks of an issues.jsonl for an older schema, and none for a link
    add x2, sp, #32
    bl SYM(sys_statat)
    cbnz x0, 06f
    add x9, sp, #32
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0120000
    b.eq 9f
06:
    mov w10, #1
    str w10, [x19, #RC_FORCED_RO]
1:  // Check metadata for sync_merge_pending_v1/v2 (emits exact sync_merge_pending warning & forces RO while keeping DB config!)
    add x0, x19, #RC_DB
    bl SYM(heal_emit_pending_merge_ro)
    tbnz x0, #63, 9f
    cbz x0, 2f
    mov w10, #1
    str w10, [x19, #RC_FORCED_RO]
2:  // Read config table rows
    ldr w1, [x19, #(RC_DB + DB_ROOT_CONFIG)]
    cbz w1, 8f
    add x0, x19, #RC_DB
    ADDR x2, rc_db_cfg_cb
    mov x3, x19
    bl SYM(tree_walk)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// rc_apply_env_layer(x0=CL *layer) -> 0 ok, NOT_MINE on non-UTF8 env var
// Scans CTX_ENVP in sorted key order (matching setting.rt::layer_from_env).
.p2align 2
rc_apply_env_layer:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR key_tmp
    // [sp, #112..127]: STR val_tmp
    // [sp, #128..143]: STR trim_tmp
    mov x19, x0                     // layer
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_ENVP]
    cbz x20, 80f

    // Count env vars and collect into sorted KVL (checking UTF-8!)
    mov x21, #0
1:  ldr x9, [x20, x21, lsl #3]
    cbz x9, 2f
    add x21, x21, #1
    b 1b
2:  cbz x21, 80f
    // Allocate temporary KVL in arena
    mov x0, #KVL_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // env KVL
    mov x23, #0
3:  cmp x23, x21
    b.hs 10f
    ldr x24, [x20, x23, lsl #3]     // "KEY=VAL"
    // Find '='
    mov x25, #0
31: ldrb w9, [x24, x25]
    cbz w9, 39f
    cmp w9, #'='
    b.eq 32f
    add x25, x25, #1
    b 31b
32: // key = [x24..x24+x25), val = x24+x25+1
    mov x0, x24
    mov x1, x25
    bl SYM(k_utf8)
    cbz x0, 90f
    add x26, x24, x25
    add x26, x26, #1
    mov x0, x26
    bl rc_c_len
    mov x27, x0
    mov x0, x26
    mov x1, x27
    bl SYM(k_utf8)
    cbz x0, 90f
    stp x24, x25, [sp, #96]
    stp x26, x27, [sp, #112]
    mov x0, x22
    add x1, sp, #96
    add x2, sp, #112
    mov x3, #SRC_ENV
    mov x4, #0
    bl rc_kvl_put
39: add x23, x23, #1
    b 3b

10: // Sort env KVL by key name
    mov x0, x22
    bl rc_kvl_sort

    // Walk sorted env entries and apply env_layer_add
    ldp x24, x25, [x22, #KVL_PTR]
    mov x26, #0
11: cmp x26, x25
    b.hs 80f
    mov x9, #CKV_SIZE
    madd x27, x26, x9, x24          // CKV *e
    ldp x20, x21, [x27, #CKV_KEY]   // k_p, k_n
    // 1. Starts with "BD_"?
    cmp x21, #3
    b.lo 20f
    mov x0, x20
    ADDR x1, rc_e_bd_pfx
    mov x2, #3
    bl SYM(k_equal)
    cbz x0, 20f
    // low = ascii_lower(k[3..k_n))
    sub x28, x21, #3                // rest_n
    add x0, x28, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // buf_low
    mov x9, #0
12: cmp x9, x28
    b.hs 13f
    add x10, x9, #3
    ldrb w11, [x20, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 125f
    add w11, w11, #32
125: strb w11, [x23, x9]
    add x9, x9, #1
    b 12b
13: stp x23, x28, [sp, #96]
    // Insert low
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    // Build dot variant ('_' -> '.') and insert
    add x0, x28, #1
    bl SYM(arena_alloc)
    mov x14, x0
    mov x9, #0
14: cmp x9, x28
    b.hs 15f
    ldrb w10, [x23, x9]
    cmp w10, #'_'
    b.ne 145f
    mov w10, #'.'
145: strb w10, [x14, x9]
    add x9, x9, #1
    b 14b
15: stp x14, x28, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    // Build hyphen variant ('_' -> '-') and insert
    add x0, x28, #1
    bl SYM(arena_alloc)
    mov x14, x0
    mov x9, #0
16: cmp x9, x28
    b.hs 17f
    ldrb w10, [x23, x9]
    cmp w10, #'_'
    b.ne 165f
    mov w10, #'-'
165: strb w10, [x14, x9]
    add x9, x9, #1
    b 16b
17: stp x14, x28, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    b 79f

20: // 2. BEADS_FLUSH_DEBOUNCE
    mov x0, x27
    ADDR x1, rc_e_flush_deb
    mov x2, #20
    bl rc_str_eq_lit
    cbz x0, 21f
    ADDR x9, rc_k_flush_deb
    mov x10, #14
    stp x9, x10, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    b 79f
21: // 3. BEADS_IDENTITY
    mov x0, x27
    ADDR x1, rc_e_identity
    mov x2, #14
    bl rc_str_eq_lit
    cbz x0, 22f
    ADDR x9, rc_k_identity
    mov x10, #8
    stp x9, x10, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    b 79f
22: // 4. BEADS_REMOTE_SYNC_INTERVAL
    mov x0, x27
    ADDR x1, rc_e_rem_sync
    mov x2, #26
    bl rc_str_eq_lit
    cbz x0, 23f
    ADDR x9, rc_k_rem_sync
    mov x10, #20
    stp x9, x10, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, x27, #CKV_VAL
    mov x3, #SRC_ENV
    bl rc_layer_insert
    b 79f
23: // 5. BEADS_AUTO_START_DAEMON
    mov x0, x27
    ADDR x1, rc_e_auto_daemon
    mov x2, #23
    bl rc_str_eq_lit
    cbz x0, 79f
    ldp x0, x1, [x27, #CKV_VAL]
    add x2, sp, #128
    bl rc_trim_ascii
    ldp x20, x21, [sp, #128]
    // Check true: "1", "true", "yes", "y", "on" (ci)
    cmp x21, #1
    b.ne 24f
    ldrb w9, [x20]
    cmp w9, #'1'
    b.eq 27f
    cmp w9, #'y'
    b.eq 27f
    cmp w9, #'Y'
    b.eq 27f
    cmp w9, #'0'
    b.eq 28f
    cmp w9, #'n'
    b.eq 28f
    cmp w9, #'N'
    b.eq 28f
    b 79f
24: cmp x21, #2
    b.ne 25f
    ldrb w9, [x20]
    ldrb w10, [x20, #1]
    orr w9, w9, #32
    orr w10, w10, #32
    cmp w9, #'o'
    b.ne 245f
    cmp w10, #'n'
    b.eq 27f
245: cmp w9, #'n'
    b.ne 79f
    cmp w10, #'o'
    b.eq 28f
    b 79f
25: cmp x21, #3
    b.ne 26f
    ldrb w9, [x20]
    ldrb w10, [x20, #1]
    ldrb w11, [x20, #2]
    orr w9, w9, #32
    orr w10, w10, #32
    orr w11, w11, #32
    cmp w9, #'y'
    b.ne 255f
    cmp w10, #'e'
    b.ne 79f
    cmp w11, #'s'
    b.eq 27f
    b 79f
255: cmp w9, #'o'
    b.ne 79f
    cmp w10, #'f'
    b.ne 79f
    cmp w11, #'f'
    b.eq 28f
    b 79f
26: mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_true
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, 27f
    mov x0, x20
    mov x1, x21
    ADDR x2, rc_s_false
    mov x3, #5
    bl rc_ascii_ci_eq
    cbnz x0, 28f
    b 79f
27: // auto_start_daemon = true -> no-daemon = false
    ADDR x9, rc_s_false
    mov x10, #5
    b 29f
28: // auto_start_daemon = false -> no-daemon = true
    ADDR x9, rc_s_true
    mov x10, #4
29: stp x9, x10, [sp, #112]
    ADDR x9, rc_k_no_daemon
    mov x10, #9
    stp x9, x10, [sp, #96]
    mov x0, x19
    add x1, sp, #96
    add x2, sp, #112
    mov x3, #SRC_ENV
    bl rc_layer_insert
79: add x26, x26, #1
    b 11b

80: mov x0, #0
    b 99f
90: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// rc_apply_cli_layer(x0=RC_CTX *rc, x1=CL *layer): inserts CLI override pairs (matching setting.rt::cli_pairs_with_sync)
.p2align 2
rc_apply_cli_layer:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR key, [sp, #48..63]: STR val
    mov x19, x0                     // rc
    mov x20, x1                     // layer
    // 1. --db
    ldp x9, x10, [x19, #RC_CLI_DB]
    cbz x10, 1f
    stp x9, x10, [sp, #48]
    ADDR x9, rc_k_db
    mov x10, #2
    stp x9, x10, [sp, #32]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
1:  // 2. --actor
    ldp x9, x10, [x19, #RC_CLI_ACTOR]
    cbz x10, 2f
    stp x9, x10, [sp, #48]
    ADDR x9, rc_k_actor
    mov x10, #5
    stp x9, x10, [sp, #32]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
2:  // 3. explicit --json
    ldr w9, [x19, #RC_EXP_JSON]
    cbz w9, 3f
    ADDR x9, rc_k_json
    mov x10, #4
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_true
    mov x10, #4
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
3:  // 4. --no-color
    ldr w9, [x19, #RC_NO_COLOR]
    cbz w9, 4f
    ADDR x9, rc_k_disp_color
    mov x10, #13
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_false
    mov x10, #5
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
4:  // 5. --no-db
    ldr w9, [x19, #RC_NO_DB]
    cbz w9, 5f
    ADDR x9, rc_k_no_db
    mov x10, #5
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_true
    mov x10, #4
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
5:  // 6. --no-daemon
    ldr w9, [x19, #RC_NO_DAEMON]
    cbz w9, 6f
    ADDR x9, rc_k_no_daemon
    mov x10, #9
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_true
    mov x10, #4
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
6:  // 7. --no-auto-flush || RC_FORCED_RO
    ldr w9, [x19, #RC_NO_FLUSH]
    ldr w10, [x19, #RC_FORCED_RO]
    orr w9, w9, w10
    cbz w9, 7f
    ADDR x9, rc_k_sync_af
    mov x10, #15
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_false
    mov x10, #5
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
7:  // 8. --no-auto-import || RC_FORCED_RO
    ldr w9, [x19, #RC_NO_IMPORT]
    ldr w10, [x19, #RC_FORCED_RO]
    orr w9, w9, w10
    cbz w9, 8f
    ADDR x9, rc_k_sync_ai
    mov x10, #16
    stp x9, x10, [sp, #32]
    ADDR x9, rc_s_false
    mov x10, #5
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
8:  // 9. --lock-timeout
    ldr w9, [x19, #RC_HAS_LT]
    cbz w9, 9f
    ldr x0, [x19, #RC_LT_VAL]
    add x1, sp, #48
    bl rc_u64_to_str
    ADDR x9, rc_k_lock_to
    mov x10, #12
    stp x9, x10, [sp, #32]
    mov x0, x20
    add x1, sp, #32
    add x2, sp, #48
    mov x3, #SRC_CLI
    bl rc_layer_insert
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_build_merged(x0=RC_CTX *rc) -> 0 ok, NOT_MINE on error
// Builds all 8 precedence layers into RC_LAYER.
.p2align 2
rc_build_merged:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR k, [sp, #64..79]: STR v
    mov x19, x0
    add x20, x19, #RC_LAYER

    // Layer 1: default (issue_prefix = "br")
    ADDR x9, rc_k_issue_pfx
    mov x10, #12
    stp x9, x10, [sp, #48]
    ADDR x9, rc_s_br
    mov x10, #2
    stp x9, x10, [sp, #64]
    mov x0, x20
    add x1, sp, #48
    add x2, sp, #64
    mov x3, #SRC_DEFAULT
    bl rc_layer_insert

    // Layer 2: JSONL inferred prefix
    ldp x0, x1, [x19, #RC_JSONL_BYTES]
    cbz x0, 2f
    add x2, sp, #64
    bl rc_jsonl_first_prefix
    cbz x0, 2f
    ADDR x9, rc_k_issue_pfx
    mov x10, #12
    stp x9, x10, [sp, #48]
    mov x0, x20
    add x1, sp, #48
    add x2, sp, #64
    mov x3, #SRC_JSONL
    bl rc_layer_insert

2:  // Layer 3: DB config pairs (already filtered non-startup)
    ldp x21, x22, [x19, #(RC_DB_KVS + KVL_PTR)]
    mov x9, #0
21: cmp x9, x22
    b.hs 3f
    stp x9, xzr, [sp, #-16]!
    mov x10, #CKV_SIZE
    madd x11, x9, x10, x21
    mov x0, x20
    mov x1, x11
    add x2, x11, #CKV_VAL
    mov x3, #SRC_DB
    bl rc_layer_insert
    ldp x9, xzr, [sp], #16
    add x9, x9, #1
    b 21b

3:  // Layer 4: legacy user YAML
    ldp x0, x1, [x19, #RC_LEG_YAML]
    mov x2, x20
    mov x3, #SRC_LEGACY
    bl rc_yaml_into_layer
    cbnz x0, 10f

    // Layer 5: user YAML
    ldp x0, x1, [x19, #RC_USER_YAML]
    mov x2, x20
    mov x3, #SRC_USER
    bl rc_yaml_into_layer
    cbnz x0, 10f

    // Layer 6: project YAML
    ldp x0, x1, [x19, #RC_PROJ_YAML]
    mov x2, x20
    mov x3, #SRC_PROJECT
    bl rc_yaml_into_layer
    cbnz x0, 10f

    // Layer 7: environment
    mov x0, x20
    bl rc_apply_env_layer
    cbnz x0, 9f

    // Layer 8: CLI overrides (+ forced read-only)
    mov x0, x19
    mov x1, x20
    bl rc_apply_cli_layer

    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Computed values (prefix_made, min_hash_length, max_hash_length, actor)
// ============================================================================

// rc_prefix_made(x0=p, x1=n, x2=STR *out): exact setting.rt::prefix_made (lowercase a-z0-9_-.:#, cap 64, strip trailing signs)
.p2align 2
rc_prefix_made:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, #65
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0                      // out_len
    mov x10, #0                     // i
1:  cmp x10, x20
    b.hs 3f
    cmp x9, #64
    b.hs 3f
    ldrb w11, [x19, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 11f
    add w11, w11, #32
11: // Accept a-z, 0-9, '_', '-', '.', ':', '#'
    sub w12, w11, #'a'
    cmp w12, #25
    b.ls 12f
    sub w12, w11, #'0'
    cmp w12, #9
    b.ls 12f
    cmp w11, #'_'
    b.eq 12f
    cmp w11, #'-'
    b.eq 12f
    cmp w11, #'.'
    b.eq 12f
    cmp w11, #':'
    b.eq 12f
    cmp w11, #'#'
    b.ne 13f
12: strb w11, [x22, x9]
    add x9, x9, #1
13: add x10, x10, #1
    b 1b
3:  // Strip trailing signs (_ - . : #)
    cbz x9, 4f
    sub x10, x9, #1
    ldrb w11, [x22, x10]
    cmp w11, #'_'
    b.eq 35f
    cmp w11, #'-'
    b.eq 35f
    cmp w11, #'.'
    b.eq 35f
    cmp w11, #':'
    b.eq 35f
    cmp w11, #'#'
    b.ne 4f
35: sub x9, x9, #1
    b 3b
4:  strb wzr, [x22, x9]
    stp x22, x9, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_compute_values(x0=CL *layer, x1=STR *pfx_out, x2=u64 *min_out, x3=u64 *max_out, x4=STR *actor_out)
.p2align 2
rc_compute_values:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR trim
    // [sp, #80..87]: u64 num
    mov x19, x0                     // layer
    mov x20, x1                     // pfx_out
    mov x21, x2                     // min_out
    mov x22, x3                     // max_out
    mov x23, x4                     // actor_out

    // 1. Prefix: issue_prefix / issue-prefix / prefix in runtime
    add x0, x19, #CL_RT
    ADDR x1, rc_k_issue_pfx_h       // normalized "issue-prefix"
    mov x2, #12
    bl rc_kvl_find_norm
    cbnz x0, 10f
    add x0, x19, #CL_RT
    ADDR x1, rc_k_prefix
    mov x2, #6
    bl rc_kvl_find_norm
    cbz x0, 11f
10: ldp x0, x1, [x0, #CKV_VAL]
    add x2, sp, #64
    bl rc_trim_ascii
    ldp x0, x1, [sp, #64]
    cbz x1, 11f
    mov x2, x20
    bl rc_prefix_made
    ldr x9, [x20, #8]
    cbnz x9, 20f
11: ADDR x9, rc_s_br
    mov x10, #2
    stp x9, x10, [x20]

20: // 2. min_hash_length (default 3)
    mov x9, #3
    str x9, [x21]
    add x0, x19, #CL_RT
    ADDR x1, rc_k_min_hash_h
    mov x2, #15
    bl rc_kvl_find_norm
    cbz x0, 30f
    ldp x0, x1, [x0, #CKV_VAL]
    add x2, sp, #64
    bl rc_trim_ascii
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl rc_parse_u64
    cbz x0, 30f
    ldr x9, [sp, #80]
    str x9, [x21]

30: // 3. max_hash_length (default 8)
    mov x9, #8
    str x9, [x22]
    add x0, x19, #CL_RT
    ADDR x1, rc_k_max_hash_h
    mov x2, #15
    bl rc_kvl_find_norm
    cbz x0, 40f
    ldp x0, x1, [x0, #CKV_VAL]
    add x2, sp, #64
    bl rc_trim_ascii
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl rc_parse_u64
    cbz x0, 40f
    ldr x9, [sp, #80]
    str x9, [x22]

40: // 4. actor: startup["actor"] trimmed non-empty -> env $USER trimmed non-empty -> "unknown"
    add x0, x19, #CL_ST
    ADDR x1, rc_k_actor
    mov x2, #5
    bl rc_kvl_find_norm
    cbz x0, 41f
    ldp x0, x1, [x0, #CKV_VAL]
    add x2, sp, #64
    bl rc_trim_ascii
    ldp x9, x10, [sp, #64]
    cbz x10, 41f
    stp x9, x10, [x23]
    b 50f
41: ADDR x0, rc_env_user
    bl SYM(env_find)
    cbz x0, 42f
    mov x24, x0
    bl rc_c_len
    mov x1, x0
    mov x0, x24
    add x2, sp, #64
    bl rc_trim_ascii
    ldp x9, x10, [sp, #64]
    cbz x10, 42f
    stp x9, x10, [x23]
    b 50f
42: ADDR x9, rc_s_unknown
    mov x10, #7
    stp x9, x10, [x23]

50: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// Rich TTY formatting helpers (panels.rt::format_config_value, config_list_rich, config_get_rich)
// ============================================================================

// rc_format_cfg_val(x0=p, x1=n, x2=STR *out): exact panels.rt::format_config_value
.p2align 2
rc_format_cfg_val:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR trimmed
    mov x21, x2
    add x2, sp, #48
    bl rc_trim_ascii
    ldp x19, x20, [sp, #48]
    cbnz x20, 1f
    ADDR x9, rc_q_empty
    mov x10, #2
    stp x9, x10, [x21]
    b 9f
1:  // Already quoted ("..." or '...')?
    cmp x20, #2
    b.lo 2f
    ldrb w9, [x19]
    sub x10, x20, #1
    ldrb w11, [x19, x10]
    cmp w9, #'"'
    b.ne 15f
    cmp w11, #'"'
    b.eq 7f
15: cmp w9, #'\''
    b.ne 2f
    cmp w11, #'\''
    b.eq 7f
2:  // Number? ([+-]? digits ('.' digits)?)
    mov x9, #0
    ldrb w10, [x19]
    cmp w10, #'-'
    b.eq 21f
    cmp w10, #'+'
    b.ne 22f
21: mov x9, #1
22: mov w11, #0                     // seen_digit
    mov w12, #0                     // seen_dot
23: cmp x9, x20
    b.hs 26f
    ldrb w10, [x19, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.hi 24f
    mov w11, #1
    add x9, x9, #1
    b 23b
24: cmp w10, #'.'
    b.ne 3f
    cbnz w12, 3f
    mov w12, #1
    add x9, x9, #1
    b 23b
26: cbnz w11, 7f
3:  // true / false / null (ci)?
    mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_true
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_false
    mov x3, #5
    bl rc_ascii_ci_eq
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, rc_s_null
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, 7f
    // Wrap in double quotes
    add x0, x20, #3
    bl SYM(arena_alloc)
    mov x22, x0
    mov w9, #'"'
    strb w9, [x22]
    add x0, x22, #1
    mov x1, x19
    mov x2, x20
    bl rc_memcpy
    mov w9, #'"'
    add x10, x20, #1
    strb w9, [x22, x10]
    add x10, x10, #1
    strb wzr, [x22, x10]
    stp x22, x10, [x21]
    b 9f
7:  stp x19, x20, [x21]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_txt_styled_cell(x0=style, x1=p, x2=n) -> TXT * with base=style and single segment style=style
// Matches panels.rt TableCell { segs: [seg(text, style)], style } so padding spaces are a separate SGR run.
.p2align 2
rc_txt_styled_cell:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(txt_new)
    mov x22, x0
    mov x1, x19
    mov x2, x20
    mov x3, x21
    bl SYM(txt_add)
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_emit_rich_table3(x0=title_p, x1=title_n, x2=KVL *rows_sorted) -> 0 or NOT_MINE
.p2align 2
rc_emit_rich_table3:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR fmt_val
    mov x19, x0                     // title_p
    mov x20, x1                     // title_n
    mov x21, x2                     // KVL *
    // Title TXT(ST_NONE) with ST_BOLD segment
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0                     // title TXT
    mov x1, #ST_BOLD
    mov x2, x19
    mov x3, x20
    bl SYM(txt_add)
    ldr x23, [x21, #KVL_LEN]
    cbnz x23, 1f
    // Empty -> panel_out("No configuration values found.", title, ST_MUTED)
    mov x0, #ST_NONE
    ADDR x1, rc_rt_empty_msg
    mov x2, #rc_rt_empty_msg_len
    bl SYM(txt_of)
    mov x1, x22
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    b 9f
1:  mov x0, x22
    ADDR x1, rc_cols_3
    mov x2, #3
    bl SYM(table_new)
    mov x22, x0                     // TABLE *
    ldr x19, [x21, #KVL_PTR]
    mov x24, #0
2:  cmp x24, x23
    b.hs 3f
    mov x9, #CKV_SIZE
    madd x20, x24, x9, x19          // CKV *
    // Cell 0: Key (ST_BOLD)
    mov x0, #ST_BOLD
    ldp x1, x2, [x20, #CKV_KEY]
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x22
    bl SYM(table_cell)
    // Cell 1: format_config_value(Val) (ST_NONE)
    ldp x0, x1, [x20, #CKV_VAL]
    add x2, sp, #64
    bl rc_format_cfg_val
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #64]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x22
    bl SYM(table_cell)
    // Cell 2: Source label (ST_DIM)
    ldr x9, [x20, #CKV_SRC]
    ADDR x10, rc_src_table
    add x10, x10, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, #ST_DIM
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x22
    bl SYM(table_cell)
    add x24, x24, #1
    b 2b
3:  mov x0, x22
    bl SYM(table_out)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rc_emit_rich_comp2(x0=STR *pfx, x1=u64 min_h, x2=u64 max_h, x3=STR *actor) -> 0 or NOT_MINE
.p2align 2
rc_emit_rich_comp2:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]: STR min_s, [sp, #80..95]: STR max_s
    mov x19, x0                     // pfx
    mov x20, x1                     // min_h
    mov x21, x2                     // max_h
    mov x22, x3                     // actor
    mov x0, x20
    add x1, sp, #64
    bl rc_u64_to_str
    mov x0, x21
    add x1, sp, #80
    bl rc_u64_to_str

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0
    mov x1, #ST_BOLD
    ADDR x2, rc_rt_comp
    mov x3, #rc_rt_comp_len
    bl SYM(txt_add)
    mov x0, x23
    ADDR x1, rc_cols_2
    mov x2, #2
    bl SYM(table_new)
    mov x23, x0                     // TABLE *

    // Row 0: prefix (formatted via format_config_value)
    mov x0, #ST_BOLD
    ADDR x1, rc_k_prefix
    mov x2, #6
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)
    ldp x0, x1, [x19]
    add x2, sp, #64
    bl rc_format_cfg_val
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #64]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)

    // Recompute min_s into [sp, #64]
    mov x0, x20
    add x1, sp, #64
    bl rc_u64_to_str

    // Row 1: min_hash_length
    mov x0, #ST_BOLD
    ADDR x1, rc_k_min_hash
    mov x2, #15
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #64]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)

    // Row 2: max_hash_length
    mov x0, #ST_BOLD
    ADDR x1, rc_k_max_hash
    mov x2, #15
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #80]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)

    // Row 3: actor (formatted via format_config_value)
    mov x0, #ST_BOLD
    ADDR x1, rc_k_actor
    mov x2, #5
    bl rc_txt_styled_cell
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)
    ldp x0, x1, [x22]
    add x2, sp, #64
    bl rc_format_cfg_val
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #64]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x23
    bl SYM(table_cell)

    mov x0, x23
    bl SYM(table_out)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Common CLI option extraction & workspace setup for `config list` and `config get`
// ============================================================================

// rc_extract_common_opts(x0=RC_CTX *rc) -> 0 ok, NOT_MINE on unsupported opts
.p2align 2
rc_extract_common_opts:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x19, #RC_LINE

    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, 9f

    mov x0, x20
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_EXP_JSON]

    mov x0, x20
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_QUIET]

    mov x0, x20
    mov w1, #OPT_NO_COLOR
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_NO_COLOR]

    mov x0, x20
    mov w1, #OPT_NO_DB
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_NO_DB]

    mov x0, x20
    mov w1, #OPT_NO_DAEMON
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_NO_DAEMON]

    mov x0, x20
    mov w1, #OPT_NO_AUTO_FLUSH
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_NO_FLUSH]

    mov x0, x20
    mov w1, #OPT_NO_AUTO_IMPORT
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_NO_IMPORT]

    mov x0, x20
    mov w1, #OPT_DB
    bl SYM(line_value)
    cbz x0, 1f
    mov x21, x0
    bl rc_c_len
    stp x21, x0, [x19, #RC_CLI_DB]
    mov x1, x0
    mov x0, x21
    bl SYM(k_utf8)
    cbz x0, 9f
1:  mov x0, x20
    mov w1, #OPT_ACTOR
    bl SYM(line_value)
    cbz x0, 2f
    mov x21, x0
    bl rc_c_len
    stp x21, x0, [x19, #RC_CLI_ACTOR]
    mov x1, x0
    mov x0, x21
    bl SYM(k_utf8)
    cbz x0, 9f
2:  mov x0, x20
    mov w1, #OPT_LOCK_TIMEOUT
    bl SYM(line_value)
    cbz x0, 8f
    mov x21, x0
    ldrb w9, [x21]
    cmp w9, #'+'
    b.ne 25f
    add x21, x21, #1
25: mov x0, x21
    bl rc_c_len
    mov x1, x0
    mov x0, x21
    add x2, x19, #RC_LT_VAL
    bl rc_parse_u64
    cbz x0, 9f
    mov w9, #1
    str w9, [x19, #RC_HAS_LT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_load_opt_file(x0=const char *path, x1=STR *out) -> 0 ok (out={0,0} if ENOENT), NOT_MINE on other err
.p2align 2
rc_load_opt_file:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [x20]
    cbz x19, 8f
    mov x0, x19
    mov x1, x20
    bl SYM(file_map)
    cbz x0, 8f
    cmn x0, #AT_ENOENT
    b.eq 8f
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_discover_ws_for_read(x0=RC_CTX *rc) -> 0 ok, NOT_MINE err (preserves kept fault from setup_open!)
.p2align 2
rc_discover_ws_for_read:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    // Check no-tracker BEFORE setup_open so setup_open doesn't stash NOT_INITIALIZED in CTX_FAULT!
    mov x0, x19
    bl rc_detect_no_tracker
    cbnz x0, 80f
    // Try setup_open first (runs heal_startup on stale DBs & emits exact faults!)
    add x0, x19, #RC_SETUP
    bl SYM(setup_open)
    cbz x0, 10f
    // If setup_open kept a fault (SCHEMA_MISMATCH, CONFIG_ERROR, bad YAML), return NOT_MINE immediately!
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 90f
    ADDR x9, SYM(g_heal_left)       // br fails with a database that it can't bring to the new schema
    ldr x10, [x9]
    cbnz x10, 90f
    // Otherwise try setup_open_base (handles valid policy.yaml / routes.jsonl without refusal)
    add x0, x19, #RC_SETUP
    bl SYM(setup_open_base)
    cbz x0, 10f
    // Fallback: light discovery (handles YAML anchors or non-existent custom --db path!)
    mov x0, x19
    bl rc_discover_light
    cbnz x0, 90f
    b 20f

10: // setup_open / setup_open_base succeeded! Canonicalize resolved paths out of RC_SETUP
    mov w9, #1
    str w9, [x19, #RC_HAS_WS]
    add x9, x19, #RC_SETUP
    ldp x0, x1, [x9, #SU_DIR]
    add x2, x19, #RC_BEADS_DIR
    bl rc_canon_path_lossy
    add x9, x19, #RC_SETUP
    ldp x0, x1, [x9, #SU_DB]
    add x2, x19, #RC_EFF_DB
    bl rc_canon_path_lossy
    add x9, x19, #RC_SETUP
    ldp x10, x11, [x9, #SU_JSONL]
    stp x10, x11, [x19, #RC_EFF_JSONL]

20: // Build RC_PROJ_PATH = RC_BEADS_DIR/config.yaml if RC_HAS_WS
    ldr w9, [x19, #RC_HAS_WS]
    cbz w9, 80f
    ldp x0, x1, [x19, #RC_BEADS_DIR]
    ADDR x2, rc_s_cfg_yaml
    mov x3, #11
    add x4, x19, #RC_PROJ_PATH
    bl rc_path_join
80: mov x0, #0
    b 99f
90: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// Public Entry Point 1: cmd_config_schema (`br config schema [--format text|json|toon]`)
// ============================================================================
FN(cmd_config_schema)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl rc_clear_toon

    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_CONFIG_SCHEMA
    add x1, x19, #RC_LINE
    bl SYM(line_command)
    cbnz x0, .Lccs_nm
    bl rc_clear_toon                // clear F_TOON set by line_command/format_flags!

    ldr w9, [x19, #(RC_LINE + L_NWORDS)]
    cbnz w9, .Lccs_nm
    mov x0, x19
    bl rc_extract_common_opts
    cbnz x0, .Lccs_nm

    // outer_json = exp_json || (!quiet && env_fmt == EF_JSON)
    ldr w9, [x19, #RC_EXP_JSON]
    cbnz w9, .Lccs_json
    ldr w9, [x19, #RC_QUIET]
    cbnz w9, 1f
    bl rc_detect_env_fmt
    cmp x0, #EF_JSON
    b.eq .Lccs_json

1:  // Check explicit --format
    add x0, x19, #RC_LINE
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, .Lccs_text
    mov x22, x0
    bl rc_c_len
    mov x1, x0
    mov x0, x22
    ADDR x2, rc_s_json
    mov x3, #4
    bl rc_ascii_ci_eq
    cbnz x0, .Lccs_json
    mov x0, x22
    bl rc_c_len
    mov x1, x0
    mov x0, x22
    ADDR x2, rc_s_toon
    mov x3, #4
    bl rc_ascii_ci_eq
    cbz x0, .Lccs_text
    // --format toon -> emit JSON and enable F_TOON + F_JSON so main.S runs toon_finish!
    ldr x9, [x20, #CTX_FLAGS]
    orr x9, x9, #F_JSON
    orr x9, x9, #F_TOON
    str x9, [x20, #CTX_FLAGS]
.Lccs_json:
    ADDR x0, rc_schema_json
    mov x1, #rc_schema_json_len
    bl SYM(out_bytes)
    mov x0, #0
    b .Lccs_ret
.Lccs_text:
    ADDR x0, rc_schema_text
    mov x1, #rc_schema_text_len
    bl SYM(out_bytes)
    mov x0, #0
    b .Lccs_ret
.Lccs_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lccs_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_config_schema)

// ============================================================================
// Public Entry Point 2: cmd_config_path (`br config path`)
// ============================================================================
FN(cmd_config_path)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl rc_clear_toon

    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_CONFIG_PATH
    add x1, x19, #RC_LINE
    bl SYM(line_command)
    cbnz x0, .Lccp_nm
    bl rc_clear_toon

    ldr w9, [x19, #(RC_LINE + L_NWORDS)]
    cbnz w9, .Lccp_nm
    mov x0, x19
    bl rc_extract_common_opts
    cbnz x0, .Lccp_nm

    mov x0, x19
    bl rc_detect_mode
    mov x0, x19
    bl rc_resolve_user_paths

    // Discover optional .beads dir without touching DB (try setup_open_base first, then light fallback)
    add x0, x19, #RC_SETUP
    bl SYM(setup_open_base)
    cbnz x0, 1f
    mov w9, #1
    str w9, [x19, #RC_HAS_WS]
    add x9, x19, #RC_SETUP
    ldp x0, x1, [x9, #SU_DIR]
    add x2, x19, #RC_BEADS_DIR
    bl rc_canon_path_lossy
    b 2f
1:  mov x0, x19
    bl rc_discover_light
    cbnz x0, .Lccp_nm

2:  ldr w9, [x19, #RC_HAS_WS]
    cbz w9, 3f
    ldp x0, x1, [x19, #RC_BEADS_DIR]
    ADDR x2, rc_s_cfg_yaml
    mov x3, #11
    add x4, x19, #RC_PROJ_PATH
    bl rc_path_join
    ldr x0, [x19, #RC_PROJ_PATH]
    bl rc_path_exists
    str w0, [x19, #RC_PROJ_EXISTS]

3:  ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_QUIET
    b.eq .Lccp_ok
    cmp w9, #OM_JSON
    b.ne 10f

    // JSON output
    ADDR x0, rc_pj_open
    mov x1, #rc_pj_open_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_USER_PATH]
    cbnz x0, 4f
    ADDR x0, rc_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 5f
4:  bl SYM(out_quoted)
5:  ADDR x0, rc_pj_leg
    mov x1, #rc_pj_leg_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_LEG_PATH]
    cbnz x0, 6f
    ADDR x0, rc_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 7f
6:  bl SYM(out_quoted)
7:  ADDR x0, rc_pj_proj
    mov x1, #rc_pj_proj_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_PROJ_PATH]
    cbnz x0, 8f
    ADDR x0, rc_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 9f
8:  bl SYM(out_quoted)
9:  ADDR x0, rc_pj_end
    mov x1, #rc_pj_end_len
    bl SYM(out_bytes)
    b .Lccp_ok

10: // Plain text output
    // Line 1: User config
    ADDR x0, rc_pt_user
    mov x1, #rc_pt_user_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_USER_PATH]
    cbnz x0, 11f
    ADDR x0, rc_pt_none
    mov x1, #rc_pt_none_len
    bl SYM(out_bytes)
    b 14f
11: ADDR x0, rc_pt_colsp
    mov x1, #rc_pt_colsp_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_USER_PATH]
    bl SYM(out_bytes)
    ldr w9, [x19, #RC_USER_EXISTS]
    cbz w9, 12f
    ADDR x0, rc_pt_exists
    mov x1, #rc_pt_exists_len
    b 13f
12: ADDR x0, rc_pt_notfnd
    mov x1, #rc_pt_notfnd_len
13: bl SYM(out_bytes)

14: // Optional line 2: Legacy user config (only if exists)
    ldr w9, [x19, #RC_LEG_EXISTS]
    cbz w9, 15f
    ADDR x0, rc_pt_leg
    mov x1, #rc_pt_leg_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_LEG_PATH]
    bl SYM(out_bytes)
    ADDR x0, rc_pt_leg_end
    mov x1, #rc_pt_leg_end_len
    bl SYM(out_bytes)

15: // Last line: Project config
    ADDR x0, rc_pt_proj
    mov x1, #rc_pt_proj_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_PROJ_PATH]
    cbnz x0, 16f
    ADDR x0, rc_pt_none
    mov x1, #rc_pt_none_len
    bl SYM(out_bytes)
    b .Lccp_ok
16: ADDR x0, rc_pt_colsp
    mov x1, #rc_pt_colsp_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_PROJ_PATH]
    bl SYM(out_bytes)
    ldr w9, [x19, #RC_PROJ_EXISTS]
    cbz w9, 17f
    ADDR x0, rc_pt_exists
    mov x1, #rc_pt_exists_len
    b 18f
17: ADDR x0, rc_pt_notfnd
    mov x1, #rc_pt_notfnd_len
18: bl SYM(out_bytes)

.Lccp_ok:
    mov x0, #0
    b .Lccp_ret
.Lccp_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lccp_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_config_path)

// ============================================================================
// Public Entry Point 3: cmd_config_list (`br config list [--project] [--user]`)
// ============================================================================

// rc_merge_rt_st_sorted(x0=CL *cl, x1=KVL *out): merges cl.rt + cl.st into sorted KVL *out.
.p2align 2
rc_merge_rt_st_sorted:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cl
    mov x20, x1                     // out KVL
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    // Copy runtime entries
    ldp x21, x22, [x19, #(CL_RT + KVL_PTR)]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #CKV_SIZE
    madd x24, x23, x9, x21
    mov x0, x20
    mov x1, x24
    add x2, x24, #CKV_VAL
    ldr x3, [x24, #CKV_SRC]
    mov x4, #0
    bl rc_kvl_put
    add x23, x23, #1
    b 1b
2:  // Merge startup entries
    ldp x21, x22, [x19, #(CL_ST + KVL_PTR)]
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    mov x9, #CKV_SIZE
    madd x24, x23, x9, x21
    mov x0, x20
    mov x1, x24
    add x2, x24, #CKV_VAL
    ldr x3, [x24, #CKV_SRC]
    mov x4, #0
    bl rc_kvl_put
    add x23, x23, #1
    b 3b
4:  mov x0, x20
    bl rc_kvl_sort
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_emit_kvl_json(x0=KVL *sorted): emits `{"k":"v",...}\n` (honoring CKV_RAW for numbers)
.p2align 2
rc_emit_kvl_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #KVL_PTR]
    ADDR x0, rc_j_lcb
    mov x1, #1
    bl SYM(out_bytes)
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    cbz x21, 2f
    ADDR x0, rc_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  mov x9, #CKV_SIZE
    madd x22, x21, x9, x19
    ldp x0, x1, [x22, #CKV_KEY]
    bl SYM(out_quoted)
    ADDR x0, rc_j_colon
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x22, #CKV_RAW]
    ldp x0, x1, [x22, #CKV_VAL]
    cbnz x9, 3f
    bl SYM(out_quoted)
    b 4f
3:  bl SYM(out_bytes)
4:  add x21, x21, #1
    b 1b
9:  ADDR x0, rc_j_rcb_nl
    mov x1, #2
    bl SYM(out_bytes)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_emit_kvl_text(x0=KVL *sorted): emits `  key: val\n` for each entry
.p2align 2
rc_emit_kvl_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #KVL_PTR]
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    mov x9, #CKV_SIZE
    madd x22, x21, x9, x19
    ADDR x0, rc_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #CKV_KEY]
    bl SYM(out_bytes)
    ADDR x0, rc_pt_colsp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #CKV_VAL]
    bl SYM(out_bytes)
    ADDR x0, rc_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

FN(cmd_config_list)
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]:   KVL all (32B)
    // [sp, #80..95]:   STR pfx
    // [sp, #96..111]:  STR actor
    // [sp, #112..119]: u64 min_h
    // [sp, #120..127]: u64 max_h
    // [sp, #128..143]: STR tmp1
    // [sp, #144..159]: STR tmp2
    // [sp, #160..175]: STR tmp3

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl rc_clear_toon

    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_CONFIG_LIST
    add x1, x19, #RC_LINE
    bl SYM(line_command)
    cbnz x0, .Lccl_nm
    bl rc_clear_toon

    ldr w9, [x19, #(RC_LINE + L_NWORDS)]
    cbnz w9, .Lccl_nm
    mov x0, x19
    bl rc_extract_common_opts
    cbnz x0, .Lccl_nm

    add x0, x19, #RC_LINE
    mov w1, #OPT_PROJECT
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_PROJ_ONLY]

    add x0, x19, #RC_LINE
    mov w1, #OPT_USER
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #RC_USER_ONLY]

    mov x0, x19
    bl rc_detect_mode
    mov x0, x19
    bl rc_resolve_user_paths

    // Discover optional workspace (also heals clean stale DB or emits dirty SCHEMA_MISMATCH fault!)
    mov x0, x19
    bl rc_discover_ws_for_read
    cbnz x0, .Lccl_nm

    // Load optional YAML files & JSONL
    ldr x0, [x19, #RC_LEG_PATH]
    add x1, x19, #RC_LEG_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccl_nm
    ldr x0, [x19, #RC_USER_PATH]
    add x1, x19, #RC_USER_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccl_nm
    ldr x0, [x19, #RC_PROJ_PATH]
    add x1, x19, #RC_PROJ_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccl_nm
    ldr x0, [x19, #RC_EFF_JSONL]
    add x1, x19, #RC_JSONL_BYTES
    bl rc_load_opt_file
    cbnz x0, .Lccl_nm

    // Probe DB config + pending merge / v20 forced-RO check
    mov x0, x19
    bl rc_probe_db
    cbnz x0, .Lccl_nm
    mov x0, x19
    bl rc_start_lock
    tbnz x0, #63, .Lccl_nm
    cbnz x0, .Lccl_ret

    // ---- Branch A: --project ----
    ldr w9, [x19, #RC_PROJ_ONLY]
    cbz w9, 20f
    ldr w10, [x19, #RC_HAS_WS]
    cbnz w10, 10f
    // No .beads directory found!
    ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_QUIET
    b.eq .Lccl_ok
    cmp w9, #OM_JSON
    b.ne 5f
    ADDR x0, rc_t_empty_json
    mov x1, #3
    bl SYM(out_bytes)
    b .Lccl_ok
5:  cmp w9, #OM_RICH
    b.ne 6f
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    ADDR x0, rc_rt_proj
    mov x1, #rc_rt_proj_len
    add x2, sp, #48
    bl rc_emit_rich_table3
    cbnz x0, .Lccl_nm
    b .Lccl_ok
6:  ADDR x0, rc_t_no_proj
    mov x1, #rc_t_no_proj_len
    bl SYM(out_bytes)
    b .Lccl_ok

10: ldp x0, x1, [x19, #RC_PROJ_YAML]
    add x2, x19, #RC_LAYER
    mov x3, #SRC_PROJECT
    bl rc_yaml_into_layer
    tbnz x0, #63, .Lccl_nm
    cbnz x0, .Lccl_ret
    add x0, x19, #RC_LAYER
    add x1, sp, #48
    bl rc_merge_rt_st_sorted
    ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_QUIET
    b.eq .Lccl_ok
    cmp w9, #OM_JSON
    b.ne 12f
    add x0, sp, #48
    bl rc_emit_kvl_json
    b .Lccl_ok
12: cmp w9, #OM_RICH
    b.ne 13f
    ADDR x0, rc_rt_proj
    mov x1, #rc_rt_proj_len
    add x2, sp, #48
    bl rc_emit_rich_table3
    cbnz x0, .Lccl_nm
    b .Lccl_ok
13: ADDR x0, rc_t_proj_hdr
    mov x1, #rc_t_proj_hdr_len
    bl SYM(out_bytes)
    ldr x9, [sp, #(48 + KVL_LEN)]
    cbnz x9, 14f
    ADDR x0, rc_t_empty_ind
    mov x1, #rc_t_empty_ind_len
    bl SYM(out_bytes)
    b .Lccl_ok
14: add x0, sp, #48
    bl rc_emit_kvl_text
    b .Lccl_ok

20: // ---- Branch B: --user ----
    ldr w9, [x19, #RC_USER_ONLY]
    cbz w9, 30f
    ldp x0, x1, [x19, #RC_USER_YAML]
    add x2, x19, #RC_LAYER
    mov x3, #SRC_USER
    bl rc_yaml_into_layer
    tbnz x0, #63, .Lccl_nm
    cbnz x0, .Lccl_ret
    add x0, x19, #RC_LAYER
    add x1, sp, #48
    bl rc_merge_rt_st_sorted
    ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_QUIET
    b.eq .Lccl_ok
    cmp w9, #OM_JSON
    b.ne 22f
    add x0, sp, #48
    bl rc_emit_kvl_json
    b .Lccl_ok
22: cmp w9, #OM_RICH
    b.ne 23f
    ADDR x0, rc_rt_user
    mov x1, #rc_rt_user_len
    add x2, sp, #48
    bl rc_emit_rich_table3
    cbnz x0, .Lccl_nm
    b .Lccl_ok
23: ADDR x0, rc_t_user_hdr
    mov x1, #rc_t_user_hdr_len
    bl SYM(out_bytes)
    ldr x9, [sp, #(48 + KVL_LEN)]
    cbnz x9, 24f
    ADDR x0, rc_t_empty_ind
    mov x1, #rc_t_empty_ind_len
    bl SYM(out_bytes)
    b .Lccl_ok
24: add x0, sp, #48
    bl rc_emit_kvl_text
    b .Lccl_ok

30: // ---- Branch C: Merged 8-layer configuration ----
    mov x0, x19
    bl rc_build_merged
    tbnz x0, #63, .Lccl_nm
    cbnz x0, .Lccl_ret
    add x0, x19, #RC_LAYER
    add x1, sp, #80                 // pfx
    add x2, sp, #112                // min_h
    add x3, sp, #120                // max_h
    add x4, sp, #96                 // actor
    bl rc_compute_values

    ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_QUIET
    b.eq .Lccl_ok
    cmp w9, #OM_JSON
    b.ne 40f

    // Merged JSON: runtime + startup + 4 _computed.* keys, sorted
    add x0, x19, #RC_LAYER
    add x1, sp, #48
    bl rc_merge_rt_st_sorted
    ADDR x9, rc_ck_pfx
    mov x10, #rc_ck_pfx_len
    stp x9, x10, [sp, #128]
    add x0, sp, #48
    add x1, sp, #128
    add x2, sp, #80
    mov x3, #0
    mov x4, #0
    bl rc_kvl_put
    ldr x0, [sp, #112]
    add x1, sp, #144
    bl rc_u64_to_str
    ADDR x9, rc_ck_min_h
    mov x10, #rc_ck_min_h_len
    stp x9, x10, [sp, #128]
    add x0, sp, #48
    add x1, sp, #128
    add x2, sp, #144
    mov x3, #0
    mov x4, #1                      // raw JSON integer
    bl rc_kvl_put
    ldr x0, [sp, #120]
    add x1, sp, #160
    bl rc_u64_to_str
    ADDR x9, rc_ck_max_h
    mov x10, #rc_ck_max_h_len
    stp x9, x10, [sp, #128]
    add x0, sp, #48
    add x1, sp, #128
    add x2, sp, #160
    mov x3, #0
    mov x4, #1
    bl rc_kvl_put
    ADDR x9, rc_ck_actor
    mov x10, #rc_ck_actor_len
    stp x9, x10, [sp, #128]
    add x0, sp, #48
    add x1, sp, #128
    add x2, sp, #96
    mov x3, #0
    mov x4, #0
    bl rc_kvl_put
    add x0, sp, #48
    bl rc_kvl_sort
    add x0, sp, #48
    bl rc_emit_kvl_json
    b .Lccl_ok

40: cmp w9, #OM_RICH
    b.ne 50f
    // Rich TTY: Configuration table + Computed Values table
    add x0, x19, #RC_LAYER
    add x1, sp, #48
    bl rc_merge_rt_st_sorted
    ADDR x0, rc_rt_cfg
    mov x1, #rc_rt_cfg_len
    add x2, sp, #48
    bl rc_emit_rich_table3
    cbnz x0, .Lccl_nm
    add x0, sp, #80
    ldr x1, [sp, #112]
    ldr x2, [sp, #120]
    add x3, sp, #96
    bl rc_emit_rich_comp2
    cbnz x0, .Lccl_nm
    b .Lccl_ok

50: // Plain text merged
    ADDR x0, rc_t_merged_hdr
    mov x1, #rc_t_merged_hdr_len
    bl SYM(out_bytes)
    ldr x9, [x19, #(RC_LAYER + CL_RT + KVL_LEN)]
    cbz x9, 51f
    add x0, x19, #(RC_LAYER + CL_RT)
    bl rc_kvl_sort
    ADDR x0, rc_t_rt_hdr
    mov x1, #rc_t_rt_hdr_len
    bl SYM(out_bytes)
    add x0, x19, #(RC_LAYER + CL_RT)
    bl rc_emit_kvl_text
    ADDR x0, rc_t_nl
    mov x1, #1
    bl SYM(out_bytes)
51: ldr x9, [x19, #(RC_LAYER + CL_ST + KVL_LEN)]
    cbz x9, 52f
    add x0, x19, #(RC_LAYER + CL_ST)
    bl rc_kvl_sort
    ADDR x0, rc_t_st_hdr
    mov x1, #rc_t_st_hdr_len
    bl SYM(out_bytes)
    add x0, x19, #(RC_LAYER + CL_ST)
    bl rc_emit_kvl_text
    ADDR x0, rc_t_nl
    mov x1, #1
    bl SYM(out_bytes)
52: ADDR x0, rc_t_comp1
    mov x1, #rc_t_comp1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, rc_t_comp2
    mov x1, #rc_t_comp2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #112]
    bl SYM(out_u64)
    ADDR x0, rc_t_comp3
    mov x1, #rc_t_comp3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #120]
    bl SYM(out_u64)
    ADDR x0, rc_t_comp4
    mov x1, #rc_t_comp4_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, rc_t_nl
    mov x1, #1
    bl SYM(out_bytes)

.Lccl_ok:
    mov x0, #0
    b .Lccl_ret
.Lccl_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lccl_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret
END(cmd_config_list)

// ============================================================================
// Public Entry Point 4: cmd_config_get (`br config get <key>`)
// ============================================================================
FN(cmd_config_get)
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:  STR canon_key
    // [sp, #64..95]:  KVL single (32B, for rich table)

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl rc_clear_toon

    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_CONFIG_GET
    add x1, x19, #RC_LINE
    bl SYM(line_command)
    cbnz x0, .Lccg_nm
    bl rc_clear_toon

    ldr w9, [x19, #(RC_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .Lccg_nm
    ldr x9, [x19, #(RC_LINE + L_WORDS)]
    ldr x22, [x9]
    mov x0, x22
    bl rc_c_len
    stp x22, x0, [x19, #RC_RAW_KEY]
    mov x1, x0
    mov x0, x22
    bl SYM(k_utf8)
    cbz x0, .Lccg_nm

    mov x0, x19
    bl rc_extract_common_opts
    cbnz x0, .Lccg_nm

    mov x0, x19
    bl rc_detect_mode
    mov x0, x19
    bl rc_resolve_user_paths

    mov x0, x19
    bl rc_discover_ws_for_read
    cbnz x0, .Lccg_nm

    ldr x0, [x19, #RC_LEG_PATH]
    add x1, x19, #RC_LEG_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccg_nm
    ldr x0, [x19, #RC_USER_PATH]
    add x1, x19, #RC_USER_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccg_nm
    ldr x0, [x19, #RC_PROJ_PATH]
    add x1, x19, #RC_PROJ_YAML
    bl rc_load_opt_file
    cbnz x0, .Lccg_nm
    ldr x0, [x19, #RC_EFF_JSONL]
    add x1, x19, #RC_JSONL_BYTES
    bl rc_load_opt_file
    cbnz x0, .Lccg_nm

    mov x0, x19
    bl rc_probe_db
    cbnz x0, .Lccg_nm
    mov x0, x19
    bl rc_start_lock
    tbnz x0, #63, .Lccg_nm
    cbnz x0, .Lccg_ret

    mov x0, x19
    bl rc_build_merged
    tbnz x0, #63, .Lccg_nm
    cbnz x0, .Lccg_ret

    // Canonical lookup: runtime first, then startup
    ldp x0, x1, [x19, #RC_RAW_KEY]
    add x2, sp, #48
    bl rc_canonical_key
    add x0, x19, #(RC_LAYER + CL_RT)
    add x1, sp, #48
    bl rc_kvl_find
    cbnz x0, 10f
    add x0, x19, #(RC_LAYER + CL_ST)
    add x1, sp, #48
    bl rc_kvl_find
10: mov x22, x0                     // CKV *found (or 0)

    ldr w9, [x19, #RC_MODE]
    cmp w9, #OM_JSON
    b.eq 20f
    cmp w9, #OM_QUIET
    b.ne 15f
    // Quiet mode: still fails if key not found!
    cbnz x22, .Lccg_ok
    b .Lccg_not_found

15: cmp w9, #OM_RICH
    b.ne 30f
    // Rich TTY: missing key -> error_config (wait: check setting.rt:2018! In Rich mode is_json=true, so value is "" if null? No, check setting_cfg_get_tty!)
    // Actually in setting.rt:2015: is_json = (mode == Json || mode == Rich), so Rich prints table even if null!
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    add x0, sp, #64
    add x1, x19, #RC_RAW_KEY
    cbnz x22, 16f
    // Missing key in rich mode -> empty val, default source
    add x2, sp, #96
    stp xzr, xzr, [x2]
    mov x3, #SRC_DEFAULT
    b 17f
16: add x2, x22, #CKV_VAL
    ldr x3, [x22, #CKV_SRC]
17: mov x4, #0
    bl rc_kvl_put
    ADDR x0, rc_rt_val
    mov x1, #rc_rt_val_len
    add x2, sp, #64
    bl rc_emit_rich_table3
    cbnz x0, .Lccg_nm
    b .Lccg_ok

20: // JSON output
    ADDR x0, rc_j_key
    mov x1, #rc_j_key_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_RAW_KEY]
    bl SYM(out_quoted)
    ADDR x0, rc_j_val
    mov x1, #rc_j_val_len
    bl SYM(out_bytes)
    cbnz x22, 21f
    ADDR x0, rc_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 22f
21: ldp x0, x1, [x22, #CKV_VAL]
    bl SYM(out_quoted)
22: // If canonical key == "db", also emit effective_path and exists!
    add x0, sp, #48
    ADDR x1, rc_k_db
    mov x2, #2
    bl rc_str_eq_lit
    cbz x0, 26f
    ADDR x0, rc_j_eff
    mov x1, #rc_j_eff_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #RC_EFF_DB]
    cbnz x0, 23f
    ADDR x0, rc_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 24f
23: bl SYM(out_quoted)
24: ldr w9, [x19, #RC_DB_EXISTS]
    cbz w9, 25f
    ADDR x0, rc_j_ext_t
    mov x1, #rc_j_ext_t_len
    b 255f
25: ADDR x0, rc_j_ext_f
    mov x1, #rc_j_ext_f_len
255: bl SYM(out_bytes)
26: ADDR x0, rc_j_rcb_nl
    mov x1, #2
    bl SYM(out_bytes)
    b .Lccg_ok

30: // Plain text output (OM_PLAIN or OM_TOON)
    cbz x22, .Lccg_not_found
    ldp x0, x1, [x22, #CKV_VAL]
    bl SYM(out_bytes)
    ADDR x0, rc_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b .Lccg_ok

.Lccg_not_found:
    ldp x21, x22, [x19, #RC_RAW_KEY]
    mov x9, #rc_e_notfound_len
    add x0, x22, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x1, rc_e_notfound
    mov x2, #rc_e_notfound_len
    bl rc_memcpy
    mov x9, #rc_e_notfound_len
    add x0, x19, x9
    mov x1, x21
    mov x2, x22
    bl rc_memcpy
    mov x9, #rc_e_notfound_len
    add x1, x22, x9
    mov x0, x19
    bl SYM(error_config)
    b .Lccg_ret

.Lccg_ok:
    mov x0, #0
    b .Lccg_ret
.Lccg_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lccg_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret
END(cmd_config_get)

NOTE_STACK
