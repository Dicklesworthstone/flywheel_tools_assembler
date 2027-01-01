// merge.S (arm64): `br sync` remaining modes (lane 2, fta-fyk.6.2):
//   --merge (3-way merge, ID collision resolution, comment union, conflict & rich panels, atomic DB write + export)
//   --reconcile, --reconcile-additive, --witness, --migrate-source-repo-path
// Rules: beads_rust v0.7.6 (src/sync/mod.rs, src/cli/commands/sync.rs, src/storage/sqlite.rs, src/sync/witness.rs),
//        beads_rattle core/shell syncrest.rt.
// Zero caller-saved registers (x1..x17) live across cross-module bl calls.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "panel.h"

#define MG_S_IFMT        0170000
#define MG_S_IFREG       0100000
#define MG_S_IFLNK       0120000

// JSONV kinds (matching api.h)
#define JSONV_SIZE       24
#define JSONV_ERR_SIZE   32     // STR, line, column
#define JV_NULL          0
#define JV_BOOL          1
#define JV_U64           2
#define JV_I64           3
#define JV_F64           4
#define JV_STR           5
#define JV_ARRAY         6
#define JV_OBJECT        7

// Mode bits matching cmd_sync.S SY_MODES
#define SM_B_FLUSH       0
#define SM_B_IMPORT      1
#define SM_B_MERGE       2
#define SM_B_RECONCILE   3
#define SM_B_REC_ADD     4
#define SM_B_MIGRATE     5
#define SM_B_STATUS      6
#define SM_B_WITNESS     7

// Option bits matching cmd_sync.S SY_OPTS
#define SO_B_FORCE       0
#define SO_B_FORCE_DB    1
#define SO_B_FORCE_JSONL 2
#define SO_B_MANIFEST    3
#define SO_B_RENAME_PFX  4
#define SO_B_REBUILD     5
#define SO_B_SKIP_INV    6
#define SO_B_DRY_RUN     7
#define SO_B_APPLY       8
#define SO_B_ALLOW_EXT   9
#define SO_B_IS_JSON     10
#define SO_B_IS_QUIET    11
#define SO_B_NO_COLOR    12
#define SO_B_NO_DB       13
#define SO_B_ENV_TOON    14

// Dynamic vector (24 bytes): ptr, len, cap
#define MV_P             0
#define MV_N             8
#define MV_CAP           16
#define MV_SIZE          24

// Byte buffer (24 bytes): ptr, len, cap (same layout as M_VEC)
#define MB_P             0
#define MB_N             8
#define MB_CAP           16
#define MB_SIZE          24

// M_REC: rich issue record (784 bytes). Embedded ISSUE at offset 0 so M_REC* IS an ISSUE*.
#define MR_ISSUE         0      // ISSUE (640 bytes)
#define MR_CHASH         640    // STR (16): DB content_hash (p==0 for NULL/external)
#define MR_BYPASS        656    // u64: bypassed_policy (0/1)
#define MR_BY_REASON     664    // STR (16): bypass_reason
#define MR_BY_GATES      680    // STR (16): policy_gates_fired raw JSON
#define MR_ORIG_SIZE_SET 696    // u64: 1 if original_size present
#define MR_COMP_SET      704    // u64: 1 if compaction_level present
#define MR_FLAGS         712    // u64: MF_*
#define MR_SIG           720    // uint8_t[32]: SHA-256 of canonical sync_equals byte stream
#define MR_NOTE          752    // STR (16): merge note text
#define MR_ORIG_ID       768    // STR (16): original ID before collision rekey
#define MR_UNREAD        784    // u64: an ephemeral row with a date that can't be read, see mg_hyd_date_in
#define MR_SIZE          800

// MR_FLAGS bits
#define MF_FROM_DB       1      // hydrated from DB
#define MF_FROM_FILE     2      // chosen from external JSONL
#define MF_CHANGED       4      // differs from original DB row or has merge note
#define MF_UNION_CMTS    8      // comments were unioned across sides
#define MF_HAS_NOTE      16     // receives a br-sync merge note
#define MF_DELETED       32     // tombstoned by merge
#define MF_WAS_TERMINAL  64     // was already closed or tombstone before deletion
#define MF_WHOLE_CMTS    128    // comments came solely from external JSONL

// M_NOTE (32 bytes)
#define MN_ID            0      // STR
#define MN_TEXT          16     // STR
#define MN_SIZE          32

// M_CONFLICT (24 bytes)
#define MCF_ID           0      // STR
#define MCF_KIND         16     // u64: 3=BothModified, 4=AmbiguousBase, 5=DeleteVsModify, 6=ConvergentCreation, 7=IdCollision
#define MCF_SIZE         24

// M_COLL_REC (96 bytes)
#define MCR_ID           0      // STR
#define MCR_KEPT_SIDE    16     // STR ("local" or "external")
#define MCR_RELOC_SIDE   32     // STR ("external" or "local")
#define MCR_RELOC_ID     48     // STR
#define MCR_RELOC_TITLE  64     // STR
#define MCR_ALREADY      80     // u64 (0 or 1)
#define MCR_SIZE         96

// M_COLL_GRP (48 bytes)
#define MCG_LOCAL        0      // M_REC * (or 0)
#define MCG_EXT          8      // M_REC * (or 0)
#define MCG_ASSIGNED     16     // STR (16)
#define MCG_CLAIMS       32     // u64: number of claims (1 or 2)
#define MCG_SIZE         48

// M_KV (32 bytes): pair of STR
#define MKV_K            0      // STR
#define MKV_V            16     // STR
#define MKV_SIZE         32

// M_CTX: command context (arena-allocated, 1024 bytes)
#define MC_LINE          0      // const LINE *
#define MC_MODES         8      // u64
#define MC_OPTS          16     // u64
#define MC_ORIG_FLAGS    24     // u64
#define MC_IS_JSON       32     // u64
#define MC_IS_QUIET      40     // u64
#define MC_NO_COLOR      48     // u64
#define MC_NO_DB         56     // u64
#define MC_ENV_TOON      64     // u64
#define MC_STRATEGY      72     // u64: 0=manual, 1=force-db, 2=force-jsonl, 3=force-newer
#define MC_NOW           80     // DATE (16)
#define MC_NOW_RFC       96     // STR (16): YYYY-MM-DDTHH:MM:SS(.frac)+00:00
#define MC_NOW_Z         112    // STR (16): YYYY-MM-DDTHH:MM:SS(.frac)Z
#define MC_ACTOR         128    // STR (16)
#define MC_HAS_RET       144    // u64
#define MC_RET_DAYS      152    // u64
#define MC_TIMEOUT_MS    160    // u64
#define MC_BASE_LOCK_FD  168    // i64 (-1 if not held)
#define MC_HAS_JSONL     176    // u64
#define MC_JSONL_RAW     184    // STR (16)
#define MC_HAS_BASE      200    // u64
#define MC_BASE_RAW      208    // STR (16)
#define MC_BASE_PATH     224    // STR (16): C-string path to beads.base.jsonl
#define MC_DB            240    // DB *
#define MC_PAGER         248    // PAGER *
#define MC_HAS_DB_FILE   256    // u64
#define MC_LAST_IMP      264    // STR (16)
#define MC_MP_V1_CNT     280    // u64
#define MC_MP_V2_CNT     288    // u64
#define MC_MP_V1_VAL     296    // STR (16)
#define MC_MP_V2_VAL     312    // STR (16)
#define MC_SETUP         328    // SETUP (128 bytes -> 328..455)
#define MC_HOLD          456    // HOLD (128 bytes -> 456..583)
#define MC_LEFT          584    // M_VEC of M_REC * (24)
#define MC_RIGHT         608    // M_VEC of M_REC * (24)
#define MC_BASE          632    // M_VEC of M_REC * (24)
#define MC_ORIG_LEFT     656    // M_VEC of M_REC * (24): pre-rekey DB snapshot
#define MC_EPH_IDS       680    // M_VEC of STR (24): ephemeral DB issue IDs
#define MC_KEPT          704    // M_VEC of M_REC * (24)
#define MC_DELETED       728    // M_VEC of STR (24)
#define MC_NOTES         752    // M_VEC of M_NOTE (24)
#define MC_CONFLICTS     776    // M_VEC of M_CONFLICT (24)
#define MC_COLLISIONS    800    // M_VEC of M_COLL_REC (24)
#define MC_FINAL_ROWS    824    // M_VEC of M_REC * (24)
#define MC_FINAL_JSONL   848    // STR (16)
#define MC_ROW_HASHES    864    // STR (16)
#define MC_CERTS         880    // M_VEC of M_KV (24)
#define MC_WHOLE_IDS     904    // M_VEC of STR (24)
#define MC_COLL_IDS      928    // M_VEC of STR (24)
#define MC_EPH_REFS      952    // M_VEC of M_KV (24): of the ephemeral ones that have one, the ID and the external_ref
#define MC_LEFT_BAD      976    // u64: the database has a date that `br` can't read
#define MC_SIZE          1024

// Schema-19 extra rootpages needed for direct pager writes (events, close_metadata, dirty_issues, deps, comments)
#define MR_E_ISSUE       0
#define MR_E_TYPE        4
#define MR_E_CREATED     8
#define MR_E_ACTOR       12
#define MR_CM_AUTO       16
#define MR_CM_REC        20
#define MR_CM_BYP        24
#define MR_D_THREAD      28
#define MR_EXTRA_SIZE    32

// CHANGE struct offsets (matching api.h & tables.S)
#define CH_PAGER         0
#define CH_DB            8
#define CH_SETUP         16
#define CH_ACTOR         24
#define CH_NOW           40
#define CH_WISH          56
#define CH_SIZE          64

#define ISSUE_COLS       39

// REC_CTX (512 bytes): state for sync --reconcile
#define RC_MC            0      // M_CTX *
#define RC_DRY_RUN       8      // u64
#define RC_FROM_FILE     16     // u64
#define RC_IS_ALONE      24     // u64
#define RC_ABS_JSONL     32     // STR (16)
#define RC_FILE_HASH     48     // STR (16)
#define RC_MTIME         64     // STR (16)
#define RC_SIZE_STR      80     // STR (16)
#define RC_FAST_WIT      96     // STR (16)
#define RC_SIZE_U64      112    // u64
#define RC_REC_COUNT     120    // u64
#define RC_EPH_SKIP      128    // u64
#define RC_DB_COUNT      136    // u64
#define RC_HASH_MATCH    144    // u64
#define RC_CREATED       152    // u64
#define RC_UPDATED       160    // u64
#define RC_SKIP_EQ       168    // u64
#define RC_SKIP_OLD      176    // u64
#define RC_SKIP_TOMB     184    // u64
#define RC_DB_ONLY       192    // u64
#define RC_REL_LBL       200    // u64
#define RC_REL_DEP       208    // u64
#define RC_REL_CMT       216    // u64
#define RC_EV_BEFORE     224    // u64
#define RC_EV_AFTER      232    // u64
#define RC_EXP_HASHES    240    // u64
#define RC_LOCAL_WINS    248    // u64
#define RC_ORPHANS       256    // u64
#define RC_BLOCKED_N     264    // u64
#define RC_CHILD_N       272    // u64
#define RC_NEEDS_FLUSH   280    // u64
#define RC_META_REP      288    // u64
#define RC_STORED_HASH   296    // STR (16)
#define RC_ACTIONS       312    // M_VEC of R_ACT (24)
#define RC_CREATED_IDS   336    // M_VEC of STR (24)
#define RC_UPDATED_IDS   360    // M_VEC of STR (24)
#define RC_DB_ONLY_IDS   384    // M_VEC of STR (24)
#define RC_TARGET_IDS    408    // M_VEC of STR (24)
#define RC_COLL_RENS     432    // M_VEC of M_KV (24)
#define RC_EXIST_EH      456    // M_VEC of M_KV (24)
#define RC_RAW_LINES     480    // M_VEC of M_KV (24): raw JSONL (id, trimmed_line) for jsonl_row_hashes
#define RC_LINE          504    // u64: the number of the line that is read
#define RC_SIZE          512

// R_ACT (64 bytes): one planned non-ephemeral JSONL row in sync --reconcile

// W_CHUNK (80 bytes): one chunk in JsonlMerkleWitness
#define WC_INDEX         0      // u64
#define WC_START         8      // u64
#define WC_LINES         16     // u64
#define WC_BYTES         24     // u64
#define WC_HASH          32     // STR (64-byte hex)
#define WC_FIRST         48     // STR (64-byte hex, p=0 if none)
#define WC_LAST          64     // STR (64-byte hex, p=0 if none)
#define WC_SIZE          80

// W_WIT (64 bytes): JsonlMerkleWitness
#define WW_CSIZE         0      // u64
#define WW_LINES         8      // u64
#define WW_BYTES         16     // u64
#define WW_ROOT          24     // STR (64-byte hex)
#define WW_CHUNKS        40     // M_VEC of W_CHUNK (24)
#define WW_SIZE          64

// W_STEP (48 bytes): JsonlChunkReuseStep
#define WS_KIND          0      // u64: 0=reuse_unchanged, 1=rebuild_candidate, 2=read_added, 3=drop_removed
#define WS_BASE_IDX      8      // i64 (-1 if None)
#define WS_CAND_IDX      16     // i64 (-1 if None)
#define WS_START         24     // u64
#define WS_LINES         32     // u64
#define WS_BYTES         40     // u64
#define WS_SIZE          48

// W_CMP (208 bytes): base comparison + reuse schedule + parallel batches summary
#define WP_HAS_BASE      0      // u64
#define WP_BASE_PATH     8      // STR (16)
#define WP_ROOT_MATCH    24     // u64
#define WP_DRIFT         32     // u64
#define WP_COMP_CHUNKS   40     // u64
#define WP_UNCHANGED     48     // u64
#define WP_CHANGED       56     // u64
#define WP_ADDED         64     // u64
#define WP_REMOVED       72     // u64
#define WP_UNCH_BYTES    80     // u64
#define WP_CHGB_BYTES    88     // u64
#define WP_CHGC_BYTES    96     // u64
#define WP_ADD_BYTES     104    // u64
#define WP_REM_BYTES     112    // u64
#define WP_SAFE_PFX      120    // u64
#define WP_FIRST_CHG     128    // i64 (-1 if None)
#define WP_MAX_PAR       136    // u64
#define WP_CAND_BATCH    144    // u64
#define WP_DROP_BATCH    152    // u64
#define WP_TOTAL_BATCH   160    // u64
#define WP_STEPS         168    // M_VEC of W_STEP (24)
#define WP_SIZE          208

// MIG_CTX (416 bytes): state for sync --migrate-source-repo-path
#define MG_MC            0      // M_CTX *
#define MG_APPLY         8      // u64
#define MG_NO_OP         16     // u64
#define MG_JSONL_REWR    24     // u64
#define MG_EXPECT_SHA    32     // STR (16)
#define MG_PLAN_SHA      48     // STR (16)
#define MG_TARGET_PATH   64     // STR (16)
#define MG_TARGET_SHA    80     // STR (16)
#define MG_ABS_JSONL     96     // STR (16)
#define MG_SRC_RECS      112    // u64
#define MG_DB_RECS       120    // u64
#define MG_SRC_ONLY      128    // u64
#define MG_SRC_NEWER     136    // u64
#define MG_DB_NEWER      144    // u64
#define MG_EQUAL         152    // u64
#define MG_TOMBS         160    // u64
#define MG_EPH_SKIP      168    // u64
#define MG_PATHS_NORM    176    // u64
#define MG_RECEIPT_ID    184    // STR (16)
#define MG_FINAL_BY_ID   200    // M_VEC of M_REC * (24)
#define MG_NORM_SRC      224    // M_VEC of M_REC * (24)
#define MG_CHANGED       248    // M_VEC of M_REC * (24)
#define MG_NORM_IDS      272    // M_VEC of STR (24)
#define MG_CHANGED_IDS   296    // M_VEC of STR (24)
#define MG_SRC_RAW_RECS  320    // M_VEC of M_REC * (24)
#define MG_FRESH         344    // PAGER * of a database that wasn't there, until it is written
#define MG_SIZE          352

.macro MG_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro MG_PUT sym
    ADDR x0, \sym
    mov x1, #\sym\()_len
    bl SYM(out_bytes)
.endm

.macro MG_PUT_C ch
    mov w0, #\ch
    bl mg_out_ch
.endm

RODATA
mg_suf_base:          .ascii SEP_S "beads.base.jsonl\0"
mg_suf_jlock_pfx:     .ascii SEP_S ".br-jsonl-write-\0"
mg_suf_lock_ext:      .asciz ".lock"
mg_auth_jsonl_v1:     .ascii "beads-rust-jsonl-write-authority-v1\0"
mg_s_br:              .ascii "br"
mg_s_br_sync:         .ascii "br-sync"
mg_s_dot:             .ascii "."
mg_s_empty_obj:       .ascii "{}"
mg_s_import:          .ascii "import"
mg_s_open:            .ascii "open"
mg_s_task:            .ascii "task"
mg_s_blocks:          .ascii "blocks"
mg_s_tombstone:       .ascii "tombstone"
mg_s_closed:          .ascii "closed"
mg_s_wisp:            .ascii "-wisp-"
mg_s_external_pfx:    .ascii "external:"
mg_s_pinned:          .ascii "pinned"
mg_s_template:        .ascii "template"
mg_s_prereq:          .ascii "prerequisites"
mg_s_zero:            .ascii "0"
mg_s_one:             .ascii "1"
mg_s_true:            .ascii "true"
mg_s_false:           .ascii "false"
mg_s_plus00:          .ascii "+00:00"
mg_s_local:           .ascii "local"
mg_s_external:        .ascii "external"
mg_s_local_db:        .ascii "local database"
mg_s_jsonl_lbl:       .ascii "JSONL"
mg_s_events:          .ascii "events"
mg_s_comments:        .ascii "comments"
mg_s_deleted:         .ascii "deleted"
mg_s_commented:       .ascii "commented"
mg_s_merge_del:       .ascii "merge deletion"
mg_env_fsq_db:        .asciz "FSQLITE_TRUSTED_UNIX_DATABASE="
mg_env_fsq_gid:       .asciz "FSQLITE_TRUSTED_UNIX_GID="
mg_env_beads_dir:     .asciz "BEADS_DIR="
mg_env_bd_db:         .asciz "BD_DB="
mg_env_bd_database:   .asciz "BD_DATABASE="
mg_env_beads_db:      .asciz "BEADS_DB="
mg_env_beads_jsonl:   .asciz "BEADS_JSONL="
mg_env_beads_cache:   .asciz "BEADS_CACHE_DIR="
mg_s_beads_dir:       .asciz ".beads"
mg_s_beads_db:        .ascii ".beads" SEP_S "beads.db\0"
mg_s_beads_jsonl:     .ascii ".beads" SEP_S "issues.jsonl\0"
mg_s_beads_redir:     .ascii ".beads" SEP_S "redirect\0"
mg_s_beads_meta:      .ascii ".beads" SEP_S "metadata.json\0"
mg_s_beads_cfg:       .ascii ".beads" SEP_S "config.yaml\0"
mg_s_bd:              .asciz "bd"
mg_s_ipfx_pat:        .ascii "issue_prefix:"
mg_ck_issue_pfx:      .asciz "issue_prefix"
mg_ck_pfx:            .asciz "prefix"
mg_s_eh_tbl:          .ascii "export_hashes"
mg_s_eh_auto:         .ascii "sqlite_autoindex_export_hashes_1"

// Reconcile text & JSON literals
TEXT_LIT mg_rc_err_miss,    "Cannot reconcile: JSONL file not found at "
TEXT_LIT mg_rc_err_nreg1,   "Path '"
TEXT_LIT mg_rc_err_nreg2,   "' must be a regular file"
TEXT_LIT mg_rc_err_dbopen1, "unable to open database file: '"
TEXT_LIT mg_rc_err_dbopen2, "'"
TEXT_LIT mg_rc_err_pfx1,    "issue_prefix "
TEXT_LIT mg_rc_err_pfx2,    " contains no usable ASCII letters, digits, or separators"

TEXT_LIT mg_rc_t_hdr_app,   "Reconciled JSONL into database (additive):\n"
TEXT_LIT mg_rc_t_hdr_dry,   "Reconcile plan (dry run, nothing changed):\n"
TEXT_LIT mg_rc_t_recs1,     "  JSONL records: "
TEXT_LIT mg_rc_t_recs2,     " ("
TEXT_LIT mg_rc_t_recs3,     " ephemeral skipped)\n  Create: "
TEXT_LIT mg_rc_t_upd,       "  Update: "
TEXT_LIT mg_rc_t_del,       "  Delete: 0 (structurally impossible)\n  Skipped: "
TEXT_LIT mg_rc_t_eq,        " equal, "
TEXT_LIT mg_rc_t_old,       " older-in-JSONL, "
TEXT_LIT mg_rc_t_tomb,      " tombstone-protected\n"
TEXT_LIT mg_rc_t_dbonly,    "  DB-only issues (absent from JSONL, untouched): "
TEXT_LIT mg_rc_t_ev1,       "  Events: "
TEXT_LIT mg_rc_t_ev2,       " before, "
TEXT_LIT mg_rc_t_ev3,       " after (preserved)\n"
TEXT_LIT mg_rc_t_feq,       "  Note: stored content hash matched the JSONL while rows diverged (false-equal state)\n"
TEXT_LIT mg_rc_t_rel1,      "  Relations written: "
TEXT_LIT mg_rc_t_rel2,      " labels, "
TEXT_LIT mg_rc_t_rel3,      " dependencies, "
TEXT_LIT mg_rc_t_rel4,      " comments\n"
TEXT_LIT mg_rc_t_orph,      "  Dangling dependency rows removed: "
TEXT_LIT mg_rc_t_mrep,      "  Sync metadata repaired (content hash + witness recorded)\n"
TEXT_LIT mg_rc_t_nflush,    "  Local state still diverges from JSONL; database marked for flush (run: br sync --flush-only)\n"
TEXT_LIT mg_rc_t_dryhint,   "  Run without --dry-run to apply.\n"

TEXT_LIT mg_rc_j_1,         "{\"schema_version\":\"br.sync.reconcile.v1\",\"mode\":"
TEXT_LIT mg_rc_j_app_m,     "\"apply\",\"applied\":true,\"jsonl_path\":"
TEXT_LIT mg_rc_j_dry_m,     "\"dry_run\",\"applied\":false,\"jsonl_path\":"
TEXT_LIT mg_rc_j_2,         ",\"source\":{\"record_count\":"
TEXT_LIT mg_rc_j_3,         ",\"ephemeral_skipped\":"
TEXT_LIT mg_rc_j_4,         ",\"content_hash\":"
TEXT_LIT mg_rc_j_5,         ",\"mtime\":"
TEXT_LIT mg_rc_j_6,         ",\"size_bytes\":"
TEXT_LIT mg_rc_j_7,         "},\"target\":{\"db_issue_count\":"
TEXT_LIT mg_rc_j_8,         ",\"stored_hash_matches_jsonl\":"
TEXT_LIT mg_rc_j_9,         "},\"plan\":{\"created\":"
TEXT_LIT mg_rc_j_10,        ",\"updated\":"
TEXT_LIT mg_rc_j_11,        ",\"skipped_equal\":"
TEXT_LIT mg_rc_j_12,        ",\"skipped_older\":"
TEXT_LIT mg_rc_j_13,        ",\"skipped_tombstone\":"
TEXT_LIT mg_rc_j_14,        ",\"deleted\":0,\"db_only\":"
TEXT_LIT mg_rc_j_15,        "},\"previews\":{\"created_ids\":["
TEXT_LIT mg_rc_j_16,        "],\"updated_ids\":["
TEXT_LIT mg_rc_j_17,        "],\"db_only_ids\":["
TEXT_LIT mg_rc_j_18,        "],\"preview_limit\":50},\"relations\":{\"labels\":"
TEXT_LIT mg_rc_j_19,        ",\"dependencies\":"
TEXT_LIT mg_rc_j_20,        ",\"comments\":"
TEXT_LIT mg_rc_j_21,        "},\"events_before\":"
TEXT_LIT mg_rc_j_22,        ",\"events_after\":"
TEXT_LIT mg_rc_j_a1,        ",\"apply\":{\"export_hashes_recorded\":"
TEXT_LIT mg_rc_j_a2,        ",\"uncertified_local_wins\":"
TEXT_LIT mg_rc_j_a3,        ",\"orphan_dependencies_cleaned\":"
TEXT_LIT mg_rc_j_a4,        ",\"blocked_cache_entries\":"
TEXT_LIT mg_rc_j_a5,        ",\"child_counter_entries\":"
TEXT_LIT mg_rc_j_a6,        ",\"needs_flush_set\":"
TEXT_LIT mg_rc_j_a7,        ",\"metadata_repaired\":"
TEXT_LIT mg_rc_j_a8,        "}"

// Legacy status aliases -> "closed"
mg_st_done:           .ascii "done"
mg_st_complete:       .ascii "complete"
mg_st_completed:      .ascii "completed"
mg_st_finished:       .ascii "finished"
mg_st_resolved:       .ascii "resolved"
// Known hyphenated dependency types for underscore->hyphen normalization
mg_dt_tbl:
    .byte 12
    .ascii "parent-child"
    .byte 18
    .ascii "conditional-blocks"
    .byte 9
    .ascii "waits-for"
    .byte 9
    .ascii "caused-by"
    .byte 15
    .ascii "discovered-from"
    .byte 10
    .ascii "relates-to"
    .byte 10
    .ascii "replies-to"
    .byte 11
    .ascii "authored-by"
    .byte 11
    .ascii "assigned-to"
    .byte 11
    .ascii "approved-by"
    .byte 10
    .ascii "tracked-by"
    .byte 0

// Witness domain tags, errors, text & JSON literals
mg_wt_chunk_tag:      .ascii "br:jsonl-witness:chunk:v1\0"
mg_wt_root_tag:       .ascii "br:jsonl-witness:root:v1\0"
mg_wt_schema:         .ascii "br.jsonl-witness.v1"

TEXT_LIT mg_wt_err_miss,    "JSONL file not found: "
TEXT_LIT mg_wt_err_bsym1,   "Base JSONL snapshot '"
TEXT_LIT mg_wt_err_bsym2,   "' must not be a symlink"
TEXT_LIT mg_wt_err_breg2,   "' must be a regular file"

TEXT_LIT mg_wt_t_1,         "JSONL Witness:\n  Path: "
TEXT_LIT mg_wt_t_2,         "\n  Schema: br.jsonl-witness.v1\n  Lines: "
TEXT_LIT mg_wt_t_3,         "\n  Bytes: "
TEXT_LIT mg_wt_t_4,         "\n  Chunk size: "
TEXT_LIT mg_wt_t_5,         " lines\n  Chunks: "
TEXT_LIT mg_wt_t_6,         "\n  Root hash: "
TEXT_LIT mg_wt_t_b1,        "  Base path: "
TEXT_LIT mg_wt_t_b2,        "\n  Base comparison: drift="
TEXT_LIT mg_wt_t_b3,        ", unchanged_chunks="
TEXT_LIT mg_wt_t_b4,        ", changed_chunks="
TEXT_LIT mg_wt_t_b5,        ", added_chunks="
TEXT_LIT mg_wt_t_b6,        ", removed_chunks="
TEXT_LIT mg_wt_t_b7,        ", safe_prefix_chunks="
TEXT_LIT mg_wt_t_bfc,       "\n  First changed chunk: "
TEXT_LIT mg_wt_t_b8,        "\n  Reuse plan actions: "
TEXT_LIT mg_wt_t_b9,        "\n  Parallel work batches: "
TEXT_LIT mg_wt_t_b10,       " (max_parallelism="
TEXT_LIT mg_wt_t_b11,       ")\n  Reuse materialization: output_bytes="
TEXT_LIT mg_wt_t_b12,       ", reused_chunks="
TEXT_LIT mg_wt_t_b13,       ", rebuilt_chunks="
TEXT_LIT mg_wt_t_b14,       ", read_added_chunks="
TEXT_LIT mg_wt_t_b15,       ", dropped_chunks="

TEXT_LIT mg_wt_j_1,         "{\"jsonl_path\":"
TEXT_LIT mg_wt_j_2,         ",\"witness\":{\"schema_version\":\"br.jsonl-witness.v1\",\"chunk_size_lines\":"
TEXT_LIT mg_wt_j_3,         ",\"line_count\":"
TEXT_LIT mg_wt_j_4,         ",\"byte_count\":"
TEXT_LIT mg_wt_j_5,         ",\"root_hash\":"
TEXT_LIT mg_wt_j_6,         ",\"chunks\":["
TEXT_LIT mg_wt_j_c1,        "{\"index\":"
TEXT_LIT mg_wt_j_c2,        ",\"start_line\":"
TEXT_LIT mg_wt_j_c3,        ",\"line_count\":"
TEXT_LIT mg_wt_j_c4,        ",\"byte_count\":"
TEXT_LIT mg_wt_j_c5,        ",\"hash\":"
TEXT_LIT mg_wt_j_c6,        ",\"first_line_hash\":"
TEXT_LIT mg_wt_j_c7,        ",\"last_line_hash\":"
TEXT_LIT mg_wt_j_bp,        ",\"base_jsonl_path\":"
TEXT_LIT mg_wt_j_bc,        ",\"base_comparison\":"
TEXT_LIT mg_wt_j_rp,        ",\"base_reuse_plan\":{\"comparison\":"
TEXT_LIT mg_wt_j_sc1,       ",\"schedule\":{\"total_actions\":"
TEXT_LIT mg_wt_j_sc2,       ",\"candidate_output_actions\":"
TEXT_LIT mg_wt_j_sc3,       ",\"metadata_only_drop_actions\":"
TEXT_LIT mg_wt_j_sc4,       ",\"reusable_actions\":"
TEXT_LIT mg_wt_j_sc5,       ",\"rebuild_actions\":"
TEXT_LIT mg_wt_j_sc6,       ",\"read_added_actions\":"
TEXT_LIT mg_wt_j_sc7,       ",\"candidate_output_line_count\":"
TEXT_LIT mg_wt_j_sc8,       ",\"candidate_output_byte_count\":"
TEXT_LIT mg_wt_j_sc9,       ",\"reusable_byte_count\":"
TEXT_LIT mg_wt_j_sc10,      ",\"rebuild_byte_count\":"
TEXT_LIT mg_wt_j_sc11,      ",\"read_added_byte_count\":"
TEXT_LIT mg_wt_j_sc12,      ",\"dropped_byte_count\":"
TEXT_LIT mg_wt_j_sc13,      ",\"max_parallel_candidate_actions\":"
TEXT_LIT mg_wt_j_sc14,      ",\"deterministic_candidate_order\":true},\"actions\":["
TEXT_LIT mg_wt_j_pw1,       "]},\"base_parallel_work_plan\":{\"max_parallelism\":"
TEXT_LIT mg_wt_j_pw2,       ",\"total_batches\":"
TEXT_LIT mg_wt_j_pw3,       ",\"candidate_output_batches\":"
TEXT_LIT mg_wt_j_pw4,       ",\"metadata_only_drop_batches\":"
TEXT_LIT mg_wt_j_pw5,       ",\"deterministic_batch_order\":true,\"batches\":["
TEXT_LIT mg_wt_j_rm1,       "]},\"base_reuse_materialization\":{\"reused_chunks\":"
TEXT_LIT mg_wt_j_rm2,       ",\"rebuilt_chunks\":"
TEXT_LIT mg_wt_j_rm3,       ",\"read_added_chunks\":"
TEXT_LIT mg_wt_j_rm4,       ",\"dropped_chunks\":"
TEXT_LIT mg_wt_j_rm5,       ",\"output_byte_count\":"
TEXT_LIT mg_wt_j_rm6,       ",\"reused_byte_count\":"
TEXT_LIT mg_wt_j_rm7,       ",\"rebuilt_byte_count\":"
TEXT_LIT mg_wt_j_rm8,       ",\"read_added_byte_count\":"
TEXT_LIT mg_wt_j_rm9,       ",\"dropped_byte_count\":"

TEXT_LIT mg_wt_cmp_1,       "{\"schema_versions_match\":true,\"chunk_size_lines_match\":true,\"root_hashes_match\":"
TEXT_LIT mg_wt_cmp_2,       ",\"drift_detected\":"
TEXT_LIT mg_wt_cmp_3,       ",\"base_line_count\":"
TEXT_LIT mg_wt_cmp_4,       ",\"candidate_line_count\":"
TEXT_LIT mg_wt_cmp_5,       ",\"base_byte_count\":"
TEXT_LIT mg_wt_cmp_6,       ",\"candidate_byte_count\":"
TEXT_LIT mg_wt_cmp_7,       ",\"base_chunk_count\":"
TEXT_LIT mg_wt_cmp_8,       ",\"candidate_chunk_count\":"
TEXT_LIT mg_wt_cmp_9,       ",\"comparable_chunk_count\":"
TEXT_LIT mg_wt_cmp_10,      ",\"unchanged_chunks\":"
TEXT_LIT mg_wt_cmp_11,      ",\"changed_chunks\":"
TEXT_LIT mg_wt_cmp_12,      ",\"added_chunks\":"
TEXT_LIT mg_wt_cmp_13,      ",\"removed_chunks\":"
TEXT_LIT mg_wt_cmp_14,      ",\"unchanged_byte_count\":"
TEXT_LIT mg_wt_cmp_15,      ",\"changed_base_byte_count\":"
TEXT_LIT mg_wt_cmp_16,      ",\"changed_candidate_byte_count\":"
TEXT_LIT mg_wt_cmp_17,      ",\"added_byte_count\":"
TEXT_LIT mg_wt_cmp_18,      ",\"removed_byte_count\":"
TEXT_LIT mg_wt_cmp_19,      ",\"safe_reuse_prefix_chunks\":"
TEXT_LIT mg_wt_cmp_20,      ",\"first_changed_chunk_index\":"

TEXT_LIT mg_wt_st_1,        "{\"action\":\""
TEXT_LIT mg_wt_st_2,        "\",\"base_index\":"
TEXT_LIT mg_wt_st_3,        ",\"candidate_index\":"
TEXT_LIT mg_wt_st_4,        ",\"start_line\":"
TEXT_LIT mg_wt_st_5,        ",\"line_count\":"
TEXT_LIT mg_wt_st_6,        ",\"byte_count\":"
TEXT_LIT mg_wt_ak_0,        "reuse_unchanged"
TEXT_LIT mg_wt_ak_1,        "rebuild_candidate"
TEXT_LIT mg_wt_ak_2,        "read_added"
TEXT_LIT mg_wt_ak_3,        "drop_removed"

TEXT_LIT mg_wt_bt_1,        "{\"index\":"
TEXT_LIT mg_wt_bt_2,        ",\"kind\":\""
TEXT_LIT mg_wt_bt_k0,       "candidate_output"
TEXT_LIT mg_wt_bt_k1,       "metadata_only_drop"
TEXT_LIT mg_wt_bt_3,        "\",\"action_count\":"
TEXT_LIT mg_wt_bt_4,        ",\"candidate_start_index\":"
TEXT_LIT mg_wt_bt_5,        ",\"candidate_end_index\":"
TEXT_LIT mg_wt_bt_6,        ",\"line_count\":"
TEXT_LIT mg_wt_bt_7,        ",\"byte_count\":"
TEXT_LIT mg_wt_bt_8,        ",\"actions\":["
TEXT_LIT mg_s_null_lit,     "null"

// Migrate-source-repo-path strings
TEXT_LIT mg_mg_err_inv1,    "Cannot migrate source_repo_path: JSONL contains "
TEXT_LIT mg_mg_err_inv2,    " invalid record(s): "
TEXT_LIT mg_mg_err_line,    "line "
TEXT_LIT mg_mg_err_semi,    "; "
TEXT_LIT mg_cs_in,          " in "
TEXT_LIT mg_cs_at,          " at line "
TEXT_LIT mg_mg_err_div1,    "Issue "
TEXT_LIT mg_mg_err_div2,    " has equal timestamps but divergent DB/JSONL payloads; resolve it before source_repo_path migration"
TEXT_LIT mg_mg_err_dup1,    "source_repo_path migration projection contains duplicate external_ref "
TEXT_LIT mg_mg_err_dup2,    " on "
TEXT_LIT mg_mg_err_dup3,    " and "
TEXT_LIT mg_mg_err_chg1,    "source_repo_path migration plan changed: expected "
TEXT_LIT mg_mg_err_chg2,    ", current "

TEXT_LIT mg_mg_j_1,         "{\"schema\":\"br.sync.source-repo-path-migration.v1\",\"mode\":"
TEXT_LIT mg_mg_j_app,       "\"apply\",\"applied\":true,\"no_op\":"
TEXT_LIT mg_mg_j_dry,       "\"dry_run\",\"applied\":false,\"no_op\":"
TEXT_LIT mg_mg_j_2,         ",\"plan_sha256\":"
TEXT_LIT mg_mg_j_3,         ",\"target_path\":"
TEXT_LIT mg_mg_j_4,         ",\"target_path_sha256\":"
TEXT_LIT mg_mg_j_5,         ",\"source_records\":"
TEXT_LIT mg_mg_j_6,         ",\"database_records\":"
TEXT_LIT mg_mg_j_7,         ",\"source_only_created\":"
TEXT_LIT mg_mg_j_8,         ",\"source_newer_updated\":"
TEXT_LIT mg_mg_j_9,         ",\"database_newer_preserved\":"
TEXT_LIT mg_mg_j_10,        ",\"equal_records\":"
TEXT_LIT mg_mg_j_11,        ",\"tombstones_preserved\":"
TEXT_LIT mg_mg_j_12,        ",\"ephemeral_source_records_skipped\":"
TEXT_LIT mg_mg_j_13,        ",\"paths_normalized\":"
TEXT_LIT mg_mg_j_14,        ",\"changed_issue_ids\":["
TEXT_LIT mg_mg_j_15,        "],\"jsonl_rewrite_required\":"
TEXT_LIT mg_mg_j_16,        ",\"source_repo_preserved\":true,\"vcs_status\":\"not_probed\""
TEXT_LIT mg_mg_j_rid,       ",\"receipt_id\":"

TEXT_LIT mg_mg_t_1,         "source_repo_path migration "
TEXT_LIT mg_mg_t_comp,      "complete"
TEXT_LIT mg_mg_t_plan,      "plan"
TEXT_LIT mg_mg_t_2,         ": plan_sha256="
TEXT_LIT mg_mg_t_3,         "\n  Target: "
TEXT_LIT mg_mg_t_4,         "\n  Source-only: "
TEXT_LIT mg_mg_t_5,         "  source-newer: "
TEXT_LIT mg_mg_t_6,         "  DB-newer preserved: "
TEXT_LIT mg_mg_t_7,         "  equal: "
TEXT_LIT mg_mg_t_8,         "\n  Paths normalized: "
TEXT_LIT mg_mg_t_9,         "  changed DB rows: "
TEXT_LIT mg_mg_t_10,        "  JSONL rewrite: "
TEXT_LIT mg_mg_t_11,        "\n  source_repo preserved: yes; VCS status: not probed\n"
TEXT_LIT mg_mg_t_noop,      "  Result: already normalized; no mutation required\n"
TEXT_LIT mg_mg_t_app,       "  Apply: br sync --migrate-source-repo-path --apply --expect-plan-sha256 "

// AdditiveDatabaseWitness / SourceRepoPathMigrationPlanDigest strings
TEXT_LIT mg_aw_missing,     "\"Missing\""
TEXT_LIT mg_aw_pres1,       "{\"Present\":{\"raw_sha256\":"
TEXT_LIT mg_aw_pres2,       ",\"mtime\":"
TEXT_LIT mg_aw_pres3,       ",\"size\":"
TEXT_LIT mg_aw_pres4,       ",\"identity\":{\"Unix\":{\"device_id\":"
TEXT_LIT mg_aw_pres5,       ",\"inode\":"
TEXT_LIT mg_aw_pres6,       "}}}}"
TEXT_LIT mg_aw_kept1,       "[\"beads-rust.sync-merge-kept-issue.v1\",{\"content_hash\":"
TEXT_LIT mg_aw_kept2,       ",\"issue\":"
TEXT_LIT mg_aw_kept3,       "}]"
TEXT_LIT mg_aw_ki1,         "{\"issue_id\":"
TEXT_LIT mg_aw_ki2,         ",\"payload_sha256\":"
TEXT_LIT mg_aw_pd1,         "{\"schema\":\"br.sync.source-repo-path-migration.v1\",\"target_path\":"
TEXT_LIT mg_aw_pd2,         ",\"source_before\":"
TEXT_LIT mg_aw_pd3,         ",\"source_before_content_sha256\":"
TEXT_LIT mg_aw_pd4,         ",\"database_before\":"
TEXT_LIT mg_aw_pd5,         ",\"changed_issue_witnesses\":["
TEXT_LIT mg_aw_pd6,         "],\"source_records\":"
TEXT_LIT mg_aw_pd7,         ",\"source_only_created\":"
TEXT_LIT mg_aw_pd8,         ",\"source_newer_updated\":"
TEXT_LIT mg_aw_pd9,         ",\"database_newer_preserved\":"
TEXT_LIT mg_aw_pd10,        ",\"equal_records\":"
TEXT_LIT mg_aw_pd11,        ",\"tombstones_preserved\":"
TEXT_LIT mg_aw_pd12,        ",\"ephemeral_source_records_skipped\":"
TEXT_LIT mg_aw_pd13,        ",\"paths_normalized\":"
TEXT_LIT mg_aw_pd14,        ",\"jsonl_rewrite_required\":"

TEXT_LIT mg_aw_db1,         "{\"issues\":"
TEXT_LIT mg_aw_db2,         ",\"issue_payload_sha256\":"
TEXT_LIT mg_aw_db3,         ",\"issue_semantic_payload_sha256\":"
TEXT_LIT mg_aw_db4,         ",\"issue_content_hashes\":"
TEXT_LIT mg_aw_db5,         ",\"issue_content_hash_payload_sha256\":"
TEXT_LIT mg_aw_db6,         ",\"relations\":{\"labels\":"
TEXT_LIT mg_aw_db6b,        ",\"dependencies\":"
TEXT_LIT mg_aw_db6c,        ",\"comments\":"
TEXT_LIT mg_aw_db7,         "},\"label_payload_sha256\":"
TEXT_LIT mg_aw_db8,         ",\"dependency_payload_sha256\":"
TEXT_LIT mg_aw_db9,         ",\"comment_payload_sha256\":"
TEXT_LIT mg_aw_db10,        ",\"export_hashes\":"
TEXT_LIT mg_aw_db11,        ",\"export_hash_payload_sha256\":"
TEXT_LIT mg_aw_db12,        ",\"events\":"
TEXT_LIT mg_aw_db13,        ",\"event_payload_sha256\":"
TEXT_LIT mg_aw_db14,        ",\"dirty_issues\":"
TEXT_LIT mg_aw_db15,        ",\"dirty_payload_sha256\":"
TEXT_LIT mg_aw_db16,        ",\"metadata_rows\":"
TEXT_LIT mg_aw_db17,        ",\"metadata_payload_sha256\":"
TEXT_LIT mg_aw_db18,        ",\"stable_metadata\":{\"rows\":"
TEXT_LIT mg_aw_db_psha,     ",\"payload_sha256\":"
TEXT_LIT mg_aw_db19,        "},\"blocked_cache_entries\":"
TEXT_LIT mg_aw_db20,        ",\"blocked_cache_payload_sha256\":"
TEXT_LIT mg_aw_db21,        ",\"child_counter_entries\":"
TEXT_LIT mg_aw_db22,        ",\"child_counter_payload_sha256\":"
TEXT_LIT mg_aw_db23,        ",\"config\":{\"rows\":"
TEXT_LIT mg_aw_db24,        "},\"close_metadata\":{\"rows\":"
TEXT_LIT mg_aw_db25,        "},\"gate_results\":{\"rows\":"
TEXT_LIT mg_aw_db26,        "},\"gate_result_history\":{\"rows\":"
TEXT_LIT mg_aw_db27,        "},\"schema_catalog\":{\"rows\":"
TEXT_LIT mg_aw_db28,        "},\"sqlite_sequence\":{\"rows\":"
TEXT_LIT mg_aw_db29,        ",\"stored_jsonl_content_hash\":"
TEXT_LIT mg_aw_db30,        ",\"stored_jsonl_mtime\":"
TEXT_LIT mg_aw_db31,        ",\"stored_jsonl_size\":"
TEXT_LIT mg_aw_db32,        ",\"needs_flush\":"

TEXT_LIT mg_aw_pfx_null,    "null"
TEXT_LIT mg_aw_pfx_int,     "integer:"
TEXT_LIT mg_aw_pfx_real,    "real:"
TEXT_LIT mg_aw_pfx_text,    "text:"
TEXT_LIT mg_aw_pfx_blob,    "blob:"
TEXT_LIT mg_aw_t_table,     "table"
TEXT_LIT mg_aw_t_sqlite,    "sqlite"
TEXT_LIT mg_aw_tbl_issues,  "issues"
TEXT_LIT mg_aw_tbl_labels,  "labels"
TEXT_LIT mg_aw_tbl_deps,    "dependencies"
TEXT_LIT mg_aw_tbl_cmts,    "comments"
TEXT_LIT mg_aw_tbl_eh,      "export_hashes"
TEXT_LIT mg_aw_tbl_ev,      "events"
TEXT_LIT mg_aw_tbl_dirty,   "dirty_issues"
TEXT_LIT mg_aw_tbl_meta,    "metadata"
TEXT_LIT mg_aw_tbl_bcache,  "blocked_issues_cache"
TEXT_LIT mg_aw_tbl_ccnt,    "child_counters"
TEXT_LIT mg_aw_tbl_cfg,     "config"
TEXT_LIT mg_aw_tbl_cmeta,   "close_metadata"
TEXT_LIT mg_aw_tbl_gres,    "gate_results"
TEXT_LIT mg_aw_tbl_ghist,   "gate_result_history"
TEXT_LIT mg_aw_tbl_seq,     "sqlite_sequence"
TEXT_LIT mg_aw_mk_mp2,      "sync_merge_pending_v2"
TEXT_LIT mg_aw_mk_rrv,      "jsonl_row_receipt_version"
TEXT_LIT mg_aw_mk_unimp,    "jsonl_unimported_source"
TEXT_LIT mg_aw_mk_purged,   "purged_ids_pending_export"

// Issue serde JSON field prefixes (exact beads_rust::model::Issue order)
TEXT_LIT mg_ij_id,          "{\"id\":"
TEXT_LIT mg_ij_title,       ",\"title\":"
TEXT_LIT mg_ij_desc,        ",\"description\":"
TEXT_LIT mg_ij_design,      ",\"design\":"
TEXT_LIT mg_ij_acc,         ",\"acceptance_criteria\":"
TEXT_LIT mg_ij_prereq,      ",\"prerequisites\":"
TEXT_LIT mg_ij_notes,       ",\"notes\":"
TEXT_LIT mg_ij_status,      ",\"status\":"
TEXT_LIT mg_ij_prio,        ",\"priority\":"
TEXT_LIT mg_ij_type,        ",\"issue_type\":"
TEXT_LIT mg_ij_assignee,    ",\"assignee\":"
TEXT_LIT mg_ij_owner,       ",\"owner\":"
TEXT_LIT mg_ij_est,         ",\"estimated_minutes\":"
TEXT_LIT mg_ij_cat,         ",\"created_at\":"
TEXT_LIT mg_ij_cby,         ",\"created_by\":"
TEXT_LIT mg_ij_uat,         ",\"updated_at\":"
TEXT_LIT mg_ij_clat,        ",\"closed_at\":"
TEXT_LIT mg_ij_clrsn,       ",\"close_reason\":"
TEXT_LIT mg_ij_clses,       ",\"closed_by_session\":"
TEXT_LIT mg_ij_due,         ",\"due_at\":"
TEXT_LIT mg_ij_defer,       ",\"defer_until\":"
TEXT_LIT mg_ij_extref,      ",\"external_ref\":"
TEXT_LIT mg_ij_ssys,        ",\"source_system\":"
TEXT_LIT mg_ij_srepo,       ",\"source_repo\":"
TEXT_LIT mg_ij_srp,         ",\"source_repo_path\":"
TEXT_LIT mg_ij_actx,        ",\"agent_context\":"
TEXT_LIT mg_ij_delat,       ",\"deleted_at\":"
TEXT_LIT mg_ij_delby,       ",\"deleted_by\":"
TEXT_LIT mg_ij_delrsn,      ",\"delete_reason\":"
TEXT_LIT mg_ij_otype,       ",\"original_type\":"
TEXT_LIT mg_ij_clvl,        ",\"compaction_level\":"
TEXT_LIT mg_ij_cmpat,       ",\"compacted_at\":"
TEXT_LIT mg_ij_cmpcm,       ",\"compacted_at_commit\":"
TEXT_LIT mg_ij_osize,       ",\"original_size\":"
TEXT_LIT mg_ij_sender,      ",\"sender\":"
TEXT_LIT mg_ij_eph,         ",\"ephemeral\":true"
TEXT_LIT mg_ij_pin,         ",\"pinned\":true"
TEXT_LIT mg_ij_tmpl,        ",\"is_template\":true"
TEXT_LIT mg_ij_lbls,        ",\"labels\":["
TEXT_LIT mg_ij_deps,        ",\"dependencies\":["
TEXT_LIT mg_ij_cmts,        ",\"comments\":["
TEXT_LIT mg_ij_d_iid,       "{\"issue_id\":"
TEXT_LIT mg_ij_d_dep,       ",\"depends_on_id\":"
TEXT_LIT mg_ij_d_type,      ",\"type\":"
TEXT_LIT mg_ij_d_cat,       ",\"created_at\":"
TEXT_LIT mg_ij_d_cby,       ",\"created_by\":"
TEXT_LIT mg_ij_d_meta,      ",\"metadata\":"
TEXT_LIT mg_ij_d_thr,       ",\"thread_id\":"
TEXT_LIT mg_ij_c_id,        "{\"id\":"
TEXT_LIT mg_ij_c_iid,       ",\"issue_id\":"
TEXT_LIT mg_ij_c_auth,      ",\"author\":"
TEXT_LIT mg_ij_c_text,      ",\"text\":"
TEXT_LIT mg_ij_c_cat,       ",\"created_at\":"
mg_hex_digits:              .ascii "0123456789abcdef"

// Reconcile-additive strings
mg_suf_issues_j:            .ascii SEP_S "issues.jsonl\0"
TEXT_LIT mg_ra_role_db,     "database-authority"
TEXT_LIT mg_ra_role_dbf,    "database"
TEXT_LIT mg_ra_err_opendb,  "Could not open reviewed database "
TEXT_LIT mg_ra_err_opensrc, "Could not open additive reconciliation source "
TEXT_LIT mg_ra_err_eacces,  ": Permission denied (os error 13)"
TEXT_LIT mg_ra_role_src,    "source"
TEXT_LIT mg_ra_role_ws,     "reviewed-workspace"
TEXT_LIT mg_ra_err_out1,    "Reviewed database path "
TEXT_LIT mg_ra_err_out2,    " escapes its locked beads directory "
TEXT_LIT mg_ra_err_out3,    " through a symlink"
TEXT_LIT mg_ra_sha_mid,     " sha256="
TEXT_LIT mg_ra_err_insp,    "Could not inspect reviewed database "
TEXT_LIT mg_ra_err_enoent,  ": No such file or directory (os error 2)"
TEXT_LIT mg_ra_err_syml_db, "Reviewed additive reconciliation refuses a symlinked database: "
TEXT_LIT mg_ra_err_reg_db,  "Reviewed additive reconciliation requires a regular database file: "
TEXT_LIT mg_ra_err_schema,  "Additive reconciliation requires an existing current-schema database at "
TEXT_LIT mg_ra_err_pol1,    "Could not validate path policy for reviewed source "
TEXT_LIT mg_ra_err_pol2,    " (path-sensitive detail suppressed)"
TEXT_LIT mg_ra_err_canon,   "Could not canonicalize additive reconciliation source "
TEXT_LIT mg_ra_err_open,    "Could not open reviewed reconciliation source "
TEXT_LIT mg_ra_err_badj1,   "Invalid JSON at line "
TEXT_LIT mg_ra_err_col_sp,  ": "
TEXT_LIT mg_rc_w_pend1,     "warning: could not prove that no sync merge is pending (Database error: "
TEXT_LIT mg_rc_w_pend2,     "). Read-only command will proceed with automatic sync disabled; do not mutate until `br doctor` succeeds.\n"
TEXT_LIT mg_rc_w_aged1,     "warning: the tracker database is on schema "
TEXT_LIT mg_rc_w_aged2,     " and explicitly read-only invocations never upgrade it; any ordinary br command upgrades it automatically when nothing exists only in the database, or run `br doctor migrate-schema heal`: Schema version mismatch: expected 19, found "
TEXT_LIT mg_rc_w_aged3,     ". This read-only command reads issues.jsonl directly instead (as with --no-db).\n"
TEXT_LIT mg_rc_w_heal1,     "br: tracker database was on schema "
TEXT_LIT mg_rc_w_heal2,     " (this br uses 19); rebuilt it from the JSONL \xe2\x80\x94 backup at "
TEXT_LIT mg_rc_s_brrec,     SEP_S ".br_recovery"
TEXT_LIT mg_rc_s_bak_pfx,   SEP_S "beads.db.schema-"
TEXT_LIT mg_rc_s_bak_suf,   ".bak"
TEXT_LIT mg_pm_w_t1,        "warning: pending sync merge is "
TEXT_LIT mg_pm_w_t2,        " (phase=unknown, receipt=unvalidated): "
TEXT_LIT mg_pm_w_t3,        ". Read-only command will proceed with automatic sync disabled; run `br sync --merge` before mutating.\n"
TEXT_LIT mg_pm_w_j1,        "{\"level\":\"warning\",\"code\":\"sync_merge_pending\",\"message\":\"Read-only command is proceeding with auto-import and auto-flush disabled because a sync merge is pending\",\"pending_sync_merge\":{\"condition\":"
TEXT_LIT mg_pm_w_j2,        ",\"metadata_key\":"
TEXT_LIT mg_pm_w_j3,        ",\"diagnostic\":"
TEXT_LIT mg_pm_w_j4,        "},\"remediation\":\"Run `br sync --merge` before any tracker mutation.\"}\n"
TEXT_LIT mg_pm_c_malf,      "malformed"
TEXT_LIT mg_pm_c_leg,       "legacy"
TEXT_LIT mg_pm_k_both,      "sync_merge_pending_v1,sync_merge_pending_v2"
TEXT_LIT mg_pm_d_leg,       "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
mg_s_del_ev_cmt:      .ascii "Deleted issue: merge deletion"
mg_b36_alpha:         .ascii "0123456789abcdefghijklmnopqrstuvwxyz"

// Resolution labels
TEXT_LIT mg_res_manual,      "manual"
TEXT_LIT mg_res_fdb,         "force-db"
TEXT_LIT mg_res_fj,          "force-jsonl"
TEXT_LIT mg_res_fnewer,      "force-newer"

// Merge note strings
TEXT_LIT mg_note_ambig_loc,  "Local export base cannot establish external revision ancestry - kept local"
TEXT_LIT mg_note_ambig_ext,  "Local export base cannot establish external revision ancestry - kept external"
TEXT_LIT mg_note_ambig_enew, "Local export base cannot establish external revision ancestry - kept external (newer timestamp)"
TEXT_LIT mg_note_ambig_lnew, "Local export base cannot establish external revision ancestry - kept local (newer timestamp or tie)"
TEXT_LIT mg_note_both_loc,   "Both modified - kept local"
TEXT_LIT mg_note_both_ext,   "Both modified - kept external"
TEXT_LIT mg_note_both_enew,  "Both modified - kept external (newer)"
TEXT_LIT mg_note_both_lnew,  "Both modified - kept local (newer)"
TEXT_LIT mg_note_dvm_ext,    "External modified, local deleted - kept external"
TEXT_LIT mg_note_dvm_enew,   "External modified after base, local deleted - kept external"
TEXT_LIT mg_note_conv_loc,   "Convergent creation - kept local"
TEXT_LIT mg_note_conv_ext,   "Convergent creation - kept external"
TEXT_LIT mg_note_conv_enew,  "Convergent creation - kept external (newer)"
TEXT_LIT mg_note_conv_lnew,  "Convergent creation - kept local (newer)"

// Conflict type names
TEXT_LIT mg_ct_both,         "BothModified"
TEXT_LIT mg_ct_ambig,        "AmbiguousBase"
TEXT_LIT mg_ct_dvm,          "DeleteVsModify"
TEXT_LIT mg_ct_conv,         "ConvergentCreation"
TEXT_LIT mg_ct_coll,         "IdCollision"

// Error & guard messages
mg_f_actor:                  .asciz "actor"
mg_f_dep_iid:                .asciz "dependency.issue_id"
mg_f_cmt_iid:                .asciz "comment.issue_id"
mg_f_cmt_id:                 .asciz "comment.id"
mg_f_content:                .asciz "content"
mg_f_label:                  .asciz "label"
mg_f_labels:                 .asciz "labels"
TEXT_LIT mg_err_lbl_many,    "exceeds 64 labels"
TEXT_LIT mg_err_lbl_long,    "exceeds 50 characters"
TEXT_LIT mg_err_lbl_chars,   "invalid characters (only alphanumeric, hyphen, underscore, colon allowed)"
mg_f_author:                 .asciz "author"
TEXT_LIT mg_err_actor,       "sync merge actor must be nonblank and trimmed"
TEXT_LIT mg_err_miss_jsonl,  "issues.jsonl is missing, which is not equivalent to an intentionally empty source; use --force-db to recreate it or --force-jsonl to explicitly accept deletion"
TEXT_LIT mg_err_empty_jsonl, "issues.jsonl contains no issues and does not establish deletion intent for the locally exported issues. Restore issues.jsonl (for example from git) or rewrite it from the database with `br sync --flush-only --force`; pass --force-jsonl to accept deleting them"
TEXT_LIT mg_err_miss_base,   "beads.base.jsonl is missing and the database differs from JSONL; choose --force-db or --force-jsonl explicitly instead of guessing a merge ancestor"
TEXT_LIT mg_err_base_u1,     "Refusing unsafe JSONL authority leaf <jsonl-authority sha256="
TEXT_LIT mg_err_base_u2,     ">: expected a regular file, not a symlink or special file"
TEXT_LIT mg_err_base_o1,     "Could not open pinned JSONL leaf <external-path sha256="
TEXT_LIT mg_err_base_o2,     ">: "
TEXT_LIT mg_err_perm,        "Permission denied (os error 13)"
TEXT_LIT mg_err_cf_hdr,      "Merge conflicts detected:\n"
TEXT_LIT mg_err_cf_item,     "  - "
TEXT_LIT mg_err_cf_colon,    ": "
TEXT_LIT mg_err_cf_ambig,    "\nbeads.base.jsonl is the last local export, not a proven common ancestor. A differing JSONL row with an older or equal timestamp may be an older export or a clock-skewed edit; neither version was discarded.\n"
TEXT_LIT mg_err_cf_hint,     "\nUse --force-db to keep local DB changes, --force-jsonl to keep JSONL changes, or --force to keep the newer timestamp."
TEXT_LIT mg_err_chk_title,   "CHECK constraint failed: length(title) <= 500"
TEXT_LIT mg_err_chk_prio,    "CHECK constraint failed: priority >= 0 AND priority <= 4"
TEXT_LIT mg_err_chk_closed,  "CHECK constraint failed: status = 'closed' AND closed_at IS NOT NULL OR status = 'tombstone' OR status NOT IN ('closed', 'tombstone') AND closed_at IS NULL"
TEXT_LIT mg_err_uniq_ext,    "UNIQUE constraint failed: issues.external_ref"
TEXT_LIT mg_err_blank_id,    "Pending merge receipt field changed_kept_issue_ids must contain sorted, unique, nonblank issue IDs"
TEXT_LIT mg_err_dep_mm1,     "dependency issue_id '"
TEXT_LIT mg_err_dep_mm2,     "' does not match import issue '"
TEXT_LIT mg_err_cmt_mm1,     "comment issue_id '"
TEXT_LIT mg_err_cmt_dup,     "duplicate import comment id "
TEXT_LIT mg_err_empty,       "cannot be empty"
TEXT_LIT mg_err_nul,         "cannot contain NUL bytes"
TEXT_LIT mg_err_author_len,  "exceeds 200 characters"

// Pending merge malformed receipt diagnostics
TEXT_LIT mg_pm_d_both1,      "Found both legacy ("
TEXT_LIT mg_pm_d_both2,      ") and current ("
TEXT_LIT mg_pm_d_both3,      ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT mg_pm_d_dupl1,      "Found "
TEXT_LIT mg_pm_d_dupl2,      " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT mg_pm_d_dupc2,      " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT mg_pm_d_empl,       "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT mg_pm_d_empc,       "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT mg_pm_d_obj,        "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"
TEXT_LIT mg_pm_tail,         "; refusing automatic recovery until `br sync --merge` reconciles it"

// Metadata keys
TEXT_LIT mg_mk_last_exp,     "last_export_time"
TEXT_LIT mg_mk_last_imp,     "last_import_time"
TEXT_LIT mg_mk_nflush,       "needs_flush"
TEXT_LIT mg_mk_unimp,        "jsonl_unimported_source"
TEXT_LIT mg_mk_chash,        "jsonl_content_hash"
TEXT_LIT mg_mk_rhashes,      "jsonl_row_hashes"
TEXT_LIT mg_mk_rver,         "jsonl_row_receipt_version"
TEXT_LIT mg_mk_mtime,        "jsonl_mtime"
TEXT_LIT mg_mk_size,         "jsonl_size"
TEXT_LIT mg_mk_fast,         "jsonl_fast_witness"
TEXT_LIT mg_mk_omitted,      "import_omitted_ids"
TEXT_LIT mg_mk_purged,       "purged_ids_pending_export"
TEXT_LIT mg_mk_mp1,          "sync_merge_pending_v1"
TEXT_LIT mg_mk_mp2,          "sync_merge_pending_v2"

// Schema-19 extra index names for sqlite_master scan
TEXT_LIT mg_ix_e_issue,      "idx_events_issue"
TEXT_LIT mg_ix_e_type,       "idx_events_type"
TEXT_LIT mg_ix_e_created,    "idx_events_created_at"
TEXT_LIT mg_ix_e_actor,      "idx_events_actor"
TEXT_LIT mg_ix_cm_auto,      "sqlite_autoindex_close_metadata_1"
TEXT_LIT mg_ix_cm_rec,       "idx_close_metadata_recorded_at"
TEXT_LIT mg_ix_cm_byp,       "idx_close_metadata_bypassed"
TEXT_LIT mg_ix_d_thread,     "idx_dependencies_thread"
TEXT_LIT mg_ix_b_at,         "idx_blocked_cache_blocked_at"
TEXT_LIT mg_s_unk_suf,       ":unknown"

// Output strings (JSON, plain, TTY, collision warnings)
TEXT_LIT mg_j_ok1,           "{\"status\":\"success\",\"merged_issues\":"
TEXT_LIT mg_j_ok2,           ",\"deleted_issues\":"
TEXT_LIT mg_j_ok3,           ",\"conflicts\":0,\"resolution\":"
TEXT_LIT mg_j_ok4,           ",\"notes\":["
TEXT_LIT mg_j_ok5,           "],\"id_collisions\":["
TEXT_LIT mg_j_ok6,           "],\"warnings\":[]}\n"
TEXT_LIT mg_j_c1,            "{\"id\":"
TEXT_LIT mg_j_c2,            ",\"kept_side\":"
TEXT_LIT mg_j_c3,            ",\"relocated_side\":"
TEXT_LIT mg_j_c4,            ",\"relocated_id\":"
TEXT_LIT mg_j_c5,            ",\"relocated_title\":"
TEXT_LIT mg_j_c6,            ",\"already_relocated\":"
TEXT_LIT mg_t_ok1,           "Merge complete:\n  Kept/Updated: "
TEXT_LIT mg_t_ok2,           " issues\n  Deleted: "
TEXT_LIT mg_t_ok3,           " issues\n"
TEXT_LIT mg_t_notes,         "  Notes:\n"
TEXT_LIT mg_t_note_pfx,      "    - "
TEXT_LIT mg_t_tail,          "  Base snapshot updated.\n  JSONL exported.\n"
TEXT_LIT mg_w_coll1,         "Warning: ID collision: "
TEXT_LIT mg_w_coll2,         " named two different issues. Kept the "
TEXT_LIT mg_w_coll3,         " issue as "
TEXT_LIT mg_w_coll4_alr,     "; the "
TEXT_LIT mg_w_coll5_alr,     " issue \""
TEXT_LIT mg_w_coll6_alr,     "\" was already renumbered to "
TEXT_LIT mg_w_coll7_alr,     " by another clone and was merged there.\n"
TEXT_LIT mg_w_coll4_new,     " and renumbered the "
TEXT_LIT mg_w_coll6_new,     "\" to "
TEXT_LIT mg_w_coll7_new1,    "; update any external references to "
TEXT_LIT mg_w_coll7_new2,    " that meant it.\n"

// Rich panel strings
TEXT_LIT mg_p_mtitle,        "Merge"
TEXT_LIT mg_p_ctitle,        "Merge Conflicts"
TEXT_LIT mg_p_check,         "✓ "
TEXT_LIT mg_p_done,          "3-Way Merge Complete"
TEXT_LIT mg_p_kept,          "Kept/Updated  "
TEXT_LIT mg_p_del,           "Deleted       "
TEXT_LIT mg_p_issues,        " issues"
TEXT_LIT mg_p_notes,         "Notes:\n"
TEXT_LIT mg_p_branch,        "├──"
TEXT_LIT mg_p_last,          "└──"
TEXT_LIT mg_p_base_ok,       "Base snapshot updated\n"
TEXT_LIT mg_p_exp_ok,        "JSONL exported"
TEXT_LIT mg_p_warn,          "⚠ "
TEXT_LIT mg_p_cf_s,          " merge conflict(s) detected:\n\n"
TEXT_LIT mg_p_cf_ambig,      "\nThe last local export is not a proven common ancestor. Older or equal JSONL timestamps cannot distinguish an older export from a clock-skewed edit; neither version was discarded.\n"
TEXT_LIT mg_p_hint_lbl,      "Hint: "
TEXT_LIT mg_p_hint_body,     "Use --force-db to keep local DB changes, --force-jsonl to keep JSONL changes, or --force to keep the newer timestamp."

// Bypass extra JSON fragments
TEXT_LIT mg_by_pol,          ",\"bypassed_policy\":true"
TEXT_LIT mg_by_reason,       ",\"bypass_reason\":"
TEXT_LIT mg_by_gates,        ",\"policy_gates_fired\":"

// JSON keys for Issue / Dep / Comment parsing
TEXT_LIT mg_k_id,            "id"
TEXT_LIT mg_k_title,         "title"
TEXT_LIT mg_k_desc,          "description"
TEXT_LIT mg_k_design,        "design"
TEXT_LIT mg_k_ac,            "acceptance_criteria"
TEXT_LIT mg_k_prereq,        "prerequisites"
TEXT_LIT mg_k_notes,         "notes"
TEXT_LIT mg_k_status,        "status"
TEXT_LIT mg_k_prio,          "priority"
TEXT_LIT mg_k_type,          "issue_type"
TEXT_LIT mg_k_assignee,      "assignee"
TEXT_LIT mg_k_owner,         "owner"
TEXT_LIT mg_k_est,           "estimated_minutes"
TEXT_LIT mg_k_created_at,    "created_at"
TEXT_LIT mg_k_created_by,    "created_by"
TEXT_LIT mg_k_updated_at,    "updated_at"
TEXT_LIT mg_k_closed_at,     "closed_at"
TEXT_LIT mg_k_close_rsn,     "close_reason"
TEXT_LIT mg_k_close_sess,    "closed_by_session"
TEXT_LIT mg_k_byp_pol,       "bypassed_policy"
TEXT_LIT mg_k_byp_rsn,       "bypass_reason"
TEXT_LIT mg_k_byp_gates,     "policy_gates_fired"
TEXT_LIT mg_k_due_at,        "due_at"
TEXT_LIT mg_k_defer_until,   "defer_until"
TEXT_LIT mg_k_ext_ref,       "external_ref"
TEXT_LIT mg_k_src_sys,       "source_system"
TEXT_LIT mg_k_src_repo,      "source_repo"
TEXT_LIT mg_k_src_path,      "source_repo_path"
TEXT_LIT mg_k_agent_ctx,     "agent_context"
TEXT_LIT mg_k_del_at,        "deleted_at"
TEXT_LIT mg_k_del_by,        "deleted_by"
TEXT_LIT mg_k_del_rsn,       "delete_reason"
TEXT_LIT mg_k_orig_type,     "original_type"
TEXT_LIT mg_k_comp_lvl,      "compaction_level"
TEXT_LIT mg_k_comp_at,       "compacted_at"
TEXT_LIT mg_k_comp_cmt,      "compacted_at_commit"
TEXT_LIT mg_k_orig_size,     "original_size"
TEXT_LIT mg_k_sender,        "sender"
TEXT_LIT mg_k_ephemeral,     "ephemeral"
TEXT_LIT mg_k_pinned,        "pinned"
TEXT_LIT mg_k_template,      "is_template"
TEXT_LIT mg_k_labels,        "labels"
TEXT_LIT mg_k_deps,          "dependencies"
TEXT_LIT mg_k_comments,      "comments"
TEXT_LIT mg_k_issue_id,      "issue_id"
TEXT_LIT mg_k_dep_on,        "depends_on_id"
TEXT_LIT mg_k_dep_type,      "type"
TEXT_LIT mg_k_metadata,      "metadata"
TEXT_LIT mg_k_thread_id,     "thread_id"
TEXT_LIT mg_k_author,        "author"
TEXT_LIT mg_k_text,          "text"

TEXT

// ============================================================================
// SECTION 1: Core low-level helpers (memory, strings, vectors, buffers, dates, hashes)
// ============================================================================

.p2align 2
mg_memzero:
3:  cmp x1, #16
    b.lo 4f
    stp xzr, xzr, [x0], #16
    sub x1, x1, #16
    b 3b
4:  cbz x1, 2f
1:  strb wzr, [x0], #1
    sub x1, x1, #1
    cbnz x1, 1b
2:  ret

// mg_memcpy(x0=dst, x1=src, x2=n) -> x0=dst+n
.p2align 2
mg_memcpy:
3:  cmp x2, #8
    b.lo 4f
    ldr x9, [x1], #8
    str x9, [x0], #8
    sub x2, x2, #8
    b 3b
4:  cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    sub x2, x2, #1
    cbnz x2, 1b
2:  ret

// mg_c_len(x0=cstr) -> x0=len
.p2align 2
mg_c_len:
    mov x9, x0
1:  ldrb w10, [x9]
    cbz w10, 2f
    add x9, x9, #1
    b 1b
2:  sub x0, x9, x0
    ret

// mg_str_eq(x0=p1, x1=n1, x2=p2, x3=n2) -> 1 if equal else 0
.p2align 2
mg_str_eq:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
    cbz x0, 9f
    cbz x2, 9f
    mov x9, #0
1:  ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 9f
    add x9, x9, #1
    cmp x9, x1
    b.lo 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// mg_str_eq_s(x0=const STR *a, x1=const STR *b) -> 1 if equal else 0
.p2align 2
mg_str_eq_s:
    ldp x2, x3, [x1]
    ldp x0, x1, [x0]
    b mg_str_eq

// mg_str_cmp_raw(x0=p1, x1=n1, x2=p2, x3=n2) -> <0, 0, >0 (lexicographic bytes)
.p2align 2
mg_str_cmp_raw:
    cmp x1, x3
    csel x9, x1, x3, lo
    mov x10, #0
1:  cmp x10, x9
    b.hs 2f
    ldrb w11, [x0, x10]
    ldrb w12, [x2, x10]
    cmp w11, w12
    b.ne 3f
    add x10, x10, #1
    b 1b
2:  cmp x1, x3
    b.lo 4f
    b.hi 5f
    mov x0, #0
    ret
3:  b.lo 4f
5:  mov x0, #1
    ret
4:  mov x0, #-1
    ret

// mg_str_cmp(x0=const STR *a, x1=const STR *b) -> <0, 0, >0
.p2align 2
mg_str_cmp:
    ldp x2, x3, [x1]
    ldp x0, x1, [x0]
    b mg_str_cmp_raw

// mg_opt_str_cmp(x0=const STR *a, x1=const STR *b): None (p==0) < Some(p!=0)
.p2align 2
mg_opt_str_cmp:
    ldr x9, [x0]
    ldr x10, [x1]
    cbnz x9, 1f
    cbnz x10, 2f
    mov x0, #0
    ret
2:  mov x0, #-1
    ret
1:  cbnz x10, mg_str_cmp
    mov x0, #1
    ret

// mg_str_dup(x0=p, x1=n, x2=STR *out): copies bytes into arena with trailing NUL
.p2align 2
mg_str_dup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x19, 1f
    stp xzr, xzr, [x21]
    b 9f
1:  add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
    mov x1, x19
    mov x2, x20
    bl mg_memcpy
    strb wzr, [x0]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_join_cstr(x0=p, x1=n, x2=suffix_cstr) -> x0=arena NUL-terminated string
.p2align 2
mg_join_cstr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl mg_c_len
    mov x22, x0
    add x0, x20, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    str x9, [sp, #48]
    mov x1, x19
    mov x2, x20
    bl mg_memcpy
    mov x1, x21
    mov x2, x22
    bl mg_memcpy
    strb wzr, [x0]
    ldr x0, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_vec_push(x0=M_VEC *v, x1=elem_size) -> x0=pointer to newly zeroed slot
.p2align 2
mg_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #MV_N]
    ldr x22, [x19, #MV_CAP]
    cmp x21, x22
    b.lo 2f
    mov x9, #8
    lsl x10, x22, #1
    cmp x22, #0
    csel x22, x9, x10, eq
    mul x0, x22, x20
    bl SYM(arena_alloc)
    mov x9, x0
    ldr x1, [x19, #MV_P]
    cbz x21, 1f
    mul x2, x21, x20
    str x9, [sp, #48]
    bl mg_memcpy
    ldr x9, [sp, #48]
1:  str x9, [x19, #MV_P]
    str x22, [x19, #MV_CAP]
2:  ldr x9, [x19, #MV_P]
    madd x0, x21, x20, x9
    add x21, x21, #1
    str x21, [x19, #MV_N]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_buf_reserve(x0=M_BUF *b, x1=extra)
.p2align 2
mg_buf_reserve:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #MB_N]
    add x21, x20, x1
    ldr x22, [x19, #MB_CAP]
    cmp x21, x22
    b.ls 9f
    mov x9, #256
    cmp x22, #0
    csel x22, x9, x22, eq
1:  cmp x22, x21
    b.hs 2f
    lsl x22, x22, #1
    b 1b
2:  mov x0, x22
    bl SYM(arena_alloc)
    mov x9, x0
    str x9, [sp, #48]
    ldr x1, [x19, #MB_P]
    cbz x20, 3f
    mov x2, x20
    bl mg_memcpy
3:  ldr x9, [sp, #48]
    str x9, [x19, #MB_P]
    str x22, [x19, #MB_CAP]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_buf_append(x0=M_BUF *b, x1=p, x2=n)
.p2align 2
mg_buf_append:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x1, x21
    bl mg_buf_reserve
    ldr x9, [x19, #MB_P]
    ldr x10, [x19, #MB_N]
    add x0, x9, x10
    mov x1, x20
    mov x2, x21
    bl mg_memcpy
    ldr x10, [x19, #MB_N]
    add x10, x10, x21
    str x10, [x19, #MB_N]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_buf_byte(x0=M_BUF *b, x1=byte)
.p2align 2
mg_buf_byte:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #1
    bl mg_buf_reserve
    ldr x9, [x19, #MB_P]
    ldr x10, [x19, #MB_N]
    strb w20, [x9, x10]
    add x10, x10, #1
    str x10, [x19, #MB_N]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_buf_u64_le(x0=M_BUF *b, x1=val)
.p2align 2
mg_buf_u64_le:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #8
    bl mg_buf_reserve
    ldr x9, [x19, #MB_P]
    ldr x10, [x19, #MB_N]
    add x11, x9, x10
    strb w20, [x11, #0]
    lsr x12, x20, #8
    strb w12, [x11, #1]
    lsr x12, x20, #16
    strb w12, [x11, #2]
    lsr x12, x20, #24
    strb w12, [x11, #3]
    lsr x12, x20, #32
    strb w12, [x11, #4]
    lsr x12, x20, #40
    strb w12, [x11, #5]
    lsr x12, x20, #48
    strb w12, [x11, #6]
    lsr x12, x20, #56
    strb w12, [x11, #7]
    add x10, x10, #8
    str x10, [x19, #MB_N]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_buf_sized(x0=M_BUF *b, x1=p, x2=n): appends u64_le(n) then p[0..n]
.p2align 2
mg_buf_sized:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x1, x21
    bl mg_buf_u64_le
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mg_buf_append
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_buf_opt_str(x0=M_BUF *b, x1=const STR *s): 0 if p==0, else 1 + sized(s)
.p2align 2
mg_buf_opt_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1]
    cbnz x20, 1f
    mov x1, #0
    bl mg_buf_byte
    b 9f
1:  mov x1, #1
    bl mg_buf_byte
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mg_buf_sized
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_buf_opt_date(x0=M_BUF *b, x1=const STR *s): 0 if p==0, else 1 + (parsed sec/ns or raw bytes)
.p2align 2
mg_buf_opt_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: DATE
    mov x19, x0
    ldp x20, x21, [x1]
    cbnz x20, 1f
    mov x1, #0
    bl mg_buf_byte
    b 9f
1:  mov x1, #1
    bl mg_buf_byte
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl SYM(date_read)
    cbnz x0, 2f
    mov x0, x19
    ldr x1, [sp, #48]
    bl mg_buf_u64_le
    mov x0, x19
    ldr w1, [sp, #56]
    bl mg_buf_u64_le
    b 9f
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mg_buf_sized
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_u64_to_str(x0=val, x1=STR *out): formats decimal in arena with NUL
.p2align 2
mg_u64_to_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63]: digits scratch
    mov x19, x0
    mov x20, x1
    add x9, sp, #63
    strb wzr, [x9]
    mov x10, #10
    cbnz x19, 1f
    sub x9, x9, #1
    mov w11, #'0'
    strb w11, [x9]
    b 2f
1:  cbz x19, 2f
    udiv x11, x19, x10
    msub x12, x11, x10, x19
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x19, x11
    b 1b
2:  add x11, sp, #63
    sub x1, x11, x9
    mov x0, x9
    mov x2, x20
    bl mg_str_dup
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_i64_to_str(x0=val, x1=STR *out): formats signed decimal in arena with NUL
.p2align 2
mg_i64_to_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x9, sp, #63
    strb wzr, [x9]
    mov x10, #10
    mov x13, #0
    tbz x19, #63, 1f
    mov x13, #1
    neg x19, x19
1:  cbnz x19, 2f
    sub x9, x9, #1
    mov w11, #'0'
    strb w11, [x9]
    b 3f
2:  cbz x19, 3f
    udiv x11, x19, x10
    msub x12, x11, x10, x19
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x19, x11
    b 2b
3:  cbz x13, 4f
    sub x9, x9, #1
    mov w11, #'-'
    strb w11, [x9]
4:  add x11, sp, #63
    sub x1, x11, x9
    mov x0, x9
    mov x2, x20
    bl mg_str_dup
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_has_wisp(x0=p, x1=n) -> 1 if ascii-lowercased contains "-wisp-", else 0
.p2align 2
mg_has_wisp:
    cmp x1, #6
    b.lo 9f
    sub x9, x1, #5
    mov x10, #0
    ADDR x11, mg_s_wisp
1:  cmp x10, x9
    b.hs 9f
    mov x12, #0
2:  ldrb w13, [x0, x10]
    add x14, x10, x12
    ldrb w13, [x0, x14]
    sub w15, w13, #'A'
    cmp w15, #26
    b.hs 3f
    add w13, w13, #32
3:  ldrb w15, [x11, x12]
    cmp w13, w15
    b.ne 4f
    add x12, x12, #1
    cmp x12, #6
    b.lo 2b
    mov x0, #1
    ret
4:  add x10, x10, #1
    b 1b
9:  mov x0, #0
    ret

// mg_is_tombstone(x0=const ISSUE *) -> 1 if status == "tombstone"
.p2align 2
mg_is_tombstone:
    ldp x0, x1, [x0, #I_STATUS]
    ADDR x2, mg_s_tombstone
    mov x3, #9
    b mg_str_eq

// mg_is_closed(x0=const ISSUE *) -> 1 if status == "closed"
.p2align 2
mg_is_closed:
    ldp x0, x1, [x0, #I_STATUS]
    ADDR x2, mg_s_closed
    mov x3, #6
    b mg_str_eq

// mg_is_terminal_str(x0=p, x1=n) -> 1 if "closed" or "tombstone"
.p2align 2
mg_is_terminal_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, mg_s_closed
    mov x3, #6
    bl mg_str_eq
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_s_tombstone
    mov x3, #9
    bl mg_str_eq
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_starts_external(x0=p, x1=n) -> 1 if starts with "external:"
.p2align 2
mg_starts_external:
    cmp x1, #9
    b.lo 9f
    mov x1, #9
    ADDR x2, mg_s_external_pfx
    mov x3, #9
    b mg_str_eq
9:  mov x0, #0
    ret

// mg_date_cmp(x0=sec1, w1=ns1, x2=sec2, w3=ns2) -> -1, 0, 1
.p2align 2
mg_date_cmp:
    cmp x0, x2
    b.lt 1f
    b.gt 2f
    cmp w1, w3
    b.lo 1f
    b.hi 2f
    mov x0, #0
    ret
1:  mov x0, #-1
    ret
2:  mov x0, #1
    ret

// mg_date_bump_us(x0=sec, w1=ns, x2=DATE *out): adds 1 microsecond (1000 ns)
.p2align 2
mg_date_bump_us:
    mov w9, w1
    add w9, w9, #1000
    movz w10, #0xca00
    movk w10, #0x3b9a, lsl #16      // 1_000_000_000
    cmp w9, w10
    b.lo 1f
    sub w9, w9, w10
    add x0, x0, #1
1:  str x0, [x2, #0]
    str w9, [x2, #8]
    str wzr, [x2, #12]
    ret

// mg_fmt_rfc_z(x0=const DATE *d, x1=STR *out): formats UTC RFC3339 ending in "Z" into arena (NUL-terminated)
.p2align 2
mg_fmt_rfc_z:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x1, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    ldr x0, [x20, #CTX_OUT_PTR]
    add x0, x0, x21
    mov x2, x19
    bl mg_str_dup
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_fmt_rfc_plus(x0=const DATE *d, x1=STR *out): formats UTC RFC3339 ending in "+00:00" into arena
.p2align 2
mg_fmt_rfc_plus:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR zform
    mov x19, x1
    add x1, sp, #32
    bl mg_fmt_rfc_z
    ldp x20, x9, [sp, #32]
    cbz x9, 9f
    sub x9, x9, #1                  // strip 'Z'
    add x0, x9, #7                  // + "+00:00\0"
    str x9, [sp, #48]
    bl SYM(arena_alloc)
    ldr x9, [sp, #48]
    add x10, x9, #6
    stp x0, x10, [x19]
    mov x1, x20
    mov x2, x9
    bl mg_memcpy
    ADDR x1, mg_s_plus00
    mov x2, #6
    bl mg_memcpy
    strb wzr, [x0]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_db_date_read(x0=p, x1=n, x2=DATE *out) -> 0 ok, NOT_MINE err
// Accepts RFC3339 (date_read) AND SQLite space-separated "YYYY-MM-DD HH:MM:SS[.fff][Z|+00:00]".
.p2align 2
mg_db_date_read:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95]: 48-byte normalized buffer
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(date_read)
    cbz x0, 8f
    cmp x20, #19
    b.lo 9f
    cmp x20, #40
    b.hi 9f
    ldrb w9, [x19, #10]
    cmp w9, #' '
    b.ne 9f
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl mg_memcpy
    mov w9, #'T'
    strb w9, [sp, #(48 + 10)]
    // Check if trailing char is 'Z'/'z' or has +/-HH:MM (if last char is digit and len==19 or byte[len-6] not +/- -> append 'Z')
    add x10, sp, #48
    sub x11, x20, #1
    ldrb w9, [x10, x11]
    cmp w9, #'Z'
    b.eq 2f
    cmp w9, #'z'
    b.eq 2f
    cmp x20, #25
    b.lo 1f
    sub x11, x20, #6
    ldrb w9, [x10, x11]
    cmp w9, #'+'
    b.eq 2f
    cmp w9, #'-'
    b.eq 2f
1:  mov w9, #'Z'
    strb w9, [x10, x20]
    add x20, x20, #1
2:  add x0, sp, #48
    mov x1, x20
    mov x2, x21
    bl SYM(date_read)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_date_to_rfc_plus(x0=p, x1=n, x2=STR *out) -> 0 ok, NOT_MINE err
.p2align 2
mg_date_to_rfc_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: DATE
    mov x19, x2
    add x2, sp, #32
    bl mg_db_date_read
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    bl mg_fmt_rfc_plus
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_export_hash(x0=const M_REC *r, x1=STR *hex_out): what an export records of this row: the hash that the table has, and one of its fields only if
// there is none, which is what mg_build_issue_vals writes for a line of the file
.p2align 2
mg_export_hash:
    ldr x9, [x0, #MR_FLAGS]
    tst x9, #MF_FROM_FILE
    b.ne 1f
    ldr x9, [x0, #MR_CHASH]
    cbz x9, 1f
    ldr x10, [x0, #(MR_CHASH + 8)]
    stp x9, x10, [x1]
    ret
1:  b mg_content_hash

// mg_content_hash(x0=const ISSUE *iss, x1=STR *hex_out): exact br::util::content_hash -> 64-byte hex STR in arena
.p2align 2
mg_content_hash:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #72..87]: STR prio_digits
    // [sp, #88..119]: raw sha256 (32)
    mov x19, x0                     // iss
    mov x20, x1                     // hex_out
    ADDR x21, SYM(mg_hash_buf)      // the same room for each issue
    str xzr, [x21, #MB_N]

    // 1. title, description, design, acceptance_criteria, notes, status
    mov x0, x21
    ldp x1, x2, [x19, #I_TITLE]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_DESCRIPTION]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_DESIGN]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_ACCEPTANCE]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_NOTES]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_STATUS]
    bl mg_buf_sized
    // 7. priority (decimal string)
    ldrsw x0, [x19, #I_PRIORITY]
    add x1, sp, #72
    bl mg_i64_to_str
    mov x0, x21
    ldp x1, x2, [sp, #72]
    bl mg_buf_sized
    // 8..13: issue_type, assignee, owner, created_by, external_ref, source_system
    mov x0, x21
    ldp x1, x2, [x19, #I_TYPE]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_ASSIGNEE]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_OWNER]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_CREATED_BY]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_EXTERNAL_REF]
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_SOURCE_SYSTEM]
    bl mg_buf_sized
    // 14. pinned ("pinned" or "")
    ldr w9, [x19, #I_BITS]
    mov x0, x21
    ADDR x1, mg_s_pinned
    mov x2, #6
    tst w9, #IB_PINNED
    csel x2, x2, xzr, ne
    bl mg_buf_sized
    // 15. is_template ("template" or "")
    ldr w9, [x19, #I_BITS]
    mov x0, x21
    ADDR x1, mg_s_template
    mov x2, #8
    tst w9, #IB_TEMPLATE
    csel x2, x2, xzr, ne
    bl mg_buf_sized
    // 16..32: 17 unused bd-compat slots: 4 empty, "0", 12 empty
    mov x22, #0
1:  cmp x22, #17
    b.hs 3f
    mov x0, x21
    cmp x22, #4
    b.ne 2f
    ADDR x1, mg_s_zero
    mov x2, #1
    b 25f
2:  mov x1, #0
    mov x2, #0
25: bl mg_buf_sized
    add x22, x22, #1
    b 1b
3:  // Optional prerequisites extension (only when non-empty)
    ldp x1, x2, [x19, #I_PREREQUISITES]
    cbz x2, 4f
    mov x0, x21
    ADDR x1, mg_s_prereq
    mov x2, #13
    bl mg_buf_sized
    mov x0, x21
    ldp x1, x2, [x19, #I_PREREQUISITES]
    bl mg_buf_sized
4:  ldp x0, x1, [x21, #MB_P]
    add x2, sp, #88
    bl SYM(sha256)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, sp, #88
    mov x1, x22
    bl SYM(hex32)
    strb wzr, [x22, #64]
    mov x9, #64
    stp x22, x9, [x20]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- Order-independent comparators for sync_equals ----

// mg_dep_cmp(x0=const DEP *a, x1=const DEP *b) -> <0, 0, >0
.p2align 2
mg_dep_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #D_ISSUE_ID
    add x1, x20, #D_ISSUE_ID
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_TARGET
    add x1, x20, #D_TARGET
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_TYPE
    add x1, x20, #D_TYPE
    bl mg_str_cmp
    cbnz x0, 9f
    ldr x0, [x19, #D_CREATED_SEC]
    ldr w1, [x19, #D_CREATED_NS]
    ldr x2, [x20, #D_CREATED_SEC]
    ldr w3, [x20, #D_CREATED_NS]
    bl mg_date_cmp
    cbnz x0, 9f
    add x0, x19, #D_CREATED_BY
    add x1, x20, #D_CREATED_BY
    bl mg_opt_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_METADATA
    add x1, x20, #D_METADATA
    bl mg_opt_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_THREAD
    add x1, x20, #D_THREAD
    bl mg_opt_str_cmp
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_cmt_sync_cmp(x0=const COMMENT *a, x1=const COMMENT *b) -> <0, 0, >0
// Order by (issue_id, created_sec, created_ns, author, text)
.p2align 2
mg_cmt_sync_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #C_ISSUE_ID
    add x1, x20, #C_ISSUE_ID
    bl mg_str_cmp
    cbnz x0, 9f
    ldr x0, [x19, #C_ORDER]
    ldr w1, [x19, #(C_ORDER + 8)]
    ldr x2, [x20, #C_ORDER]
    ldr w3, [x20, #(C_ORDER + 8)]
    bl mg_date_cmp
    cbnz x0, 9f
    add x0, x19, #C_AUTHOR
    add x1, x20, #C_AUTHOR
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #C_TEXT
    add x1, x20, #C_TEXT
    bl mg_str_cmp
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_cmt_union_cmp(x0=const COMMENT *a, x1=const COMMENT *b): (created_at, author, text, id)
.p2align 2
mg_cmt_union_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #C_ORDER]
    ldr w1, [x19, #(C_ORDER + 8)]
    ldr x2, [x20, #C_ORDER]
    ldr w3, [x20, #(C_ORDER + 8)]
    bl mg_date_cmp
    cbnz x0, 9f
    add x0, x19, #C_AUTHOR
    add x1, x20, #C_AUTHOR
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #C_TEXT
    add x1, x20, #C_TEXT
    bl mg_str_cmp
    cbnz x0, 9f
    ldr x9, [x19, #C_GIVEN]
    ldr x10, [x20, #C_GIVEN]
    cmp x9, x10
    b.lt 1f
    b.gt 2f
    mov x0, #0
    b 9f
1:  mov x0, #-1
    b 9f
2:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_whole_diff(x0 = M_REC *a, x1 = M_REC *b) -> 0 if every field is the same, 1 if one surely isn't, 2 if that can't be said here. Not looked
// at: content_hash
.p2align 2
mg_whole_diff:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl mg_compute_sig
    mov x0, x20
    bl mg_compute_sig
    ldr x9, [x19, #I_CREATED_SEC]
    ldr x10, [x20, #I_CREATED_SEC]
    cmp x9, x10
    b.ne 7f
    ldr x9, [x19, #I_UPDATED_SEC]
    ldr x10, [x20, #I_UPDATED_SEC]
    cmp x9, x10
    b.ne 7f
    ldr x9, [x19, #I_CREATED_NS]            // and that of the update
    ldr x10, [x20, #I_CREATED_NS]
    cmp x9, x10
    b.ne 7f
    ldr x9, [x19, #MR_COMP_SET]
    ldr x10, [x20, #MR_COMP_SET]
    cmp x9, x10
    b.ne 7f
    mov x1, #0
1:  add x2, x19, x1
    add x3, x20, x1
    ldr x9, [x2, #MR_SIG]
    ldr x10, [x3, #MR_SIG]
    cmp x9, x10
    b.ne 7f
    add x1, x1, #8
    cmp x1, #32
    b.ne 1b
    // What the signature leaves out, or counts without its order
    ldr x9, [x19, #I_BYPASS]
    ldr x10, [x20, #I_BYPASS]
    orr x9, x9, x10
    ldr x10, [x19, #MR_BYPASS]
    orr x9, x9, x10
    ldr x10, [x20, #MR_BYPASS]
    orr x9, x9, x10
    ldr x10, [x19, #(MR_BY_REASON + 8)]
    orr x9, x9, x10
    ldr x10, [x20, #(MR_BY_REASON + 8)]
    orr x9, x9, x10
    ldr x10, [x19, #(MR_BY_GATES + 8)]
    orr x9, x9, x10
    ldr x10, [x20, #(MR_BY_GATES + 8)]
    orr x9, x9, x10
    ldr x10, [x19, #(I_SOURCE_REPO_PATH + 8)]
    orr x9, x9, x10
    ldr x10, [x20, #(I_SOURCE_REPO_PATH + 8)]
    orr x9, x9, x10
    ldr w10, [x19, #I_NCOMMENTS]            // their numbers
    orr x9, x9, x10
    cbnz x9, 8f
    ldr w9, [x19, #I_NLABELS]
    cmp w9, #1
    b.hi 8f
    ldr w9, [x19, #I_NDEPS]
    cmp w9, #1
    b.hi 8f
    mov x0, #0
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_compute_sig(x0=M_REC *rec): computes 32-byte SHA-256 of canonical Issue::sync_equals into rec->MR_SIG
.p2align 2
mg_compute_sig:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]: M_BUF (24)
    mov x19, x0                     // M_REC *
    add x20, sp, #80
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]

    // Scalar fields in Issue::sync_equals order
    mov x0, x20
    ldp x1, x2, [x19, #I_ID]
    bl mg_buf_sized
    mov x0, x20
    ldp x1, x2, [x19, #I_TITLE]
    bl mg_buf_sized
    mov x0, x20
    add x1, x19, #I_DESCRIPTION
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_DESIGN
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_ACCEPTANCE
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_PREREQUISITES
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_NOTES
    bl mg_buf_opt_str
    mov x0, x20
    ldp x1, x2, [x19, #I_STATUS]
    bl mg_buf_sized
    mov x0, x20
    ldrsw x1, [x19, #I_PRIORITY]
    bl mg_buf_u64_le
    mov x0, x20
    ldp x1, x2, [x19, #I_TYPE]
    bl mg_buf_sized
    mov x0, x20
    add x1, x19, #I_ASSIGNEE
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_OWNER
    bl mg_buf_opt_str
    // estimated_minutes (Option<i32>)
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 1f
    mov x0, x20
    mov x1, #1
    bl mg_buf_byte
    mov x0, x20
    ldr x1, [x19, #I_MINUTES]
    bl mg_buf_u64_le
    b 2f
1:  mov x0, x20
    mov x1, #0
    bl mg_buf_byte
2:  mov x0, x20
    add x1, x19, #I_CREATED_BY
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_CLOSED_AT
    bl mg_buf_opt_date
    mov x0, x20
    add x1, x19, #I_CLOSE_REASON
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_CLOSED_BY_SESSION
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_DUE_AT
    bl mg_buf_opt_date
    mov x0, x20
    add x1, x19, #I_DEFER_UNTIL
    bl mg_buf_opt_date
    mov x0, x20
    add x1, x19, #I_EXTERNAL_REF
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_SOURCE_SYSTEM
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_SOURCE_REPO
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_DELETED_AT
    bl mg_buf_opt_date
    mov x0, x20
    add x1, x19, #I_DELETED_BY
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_DELETE_REASON
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_ORIGINAL_TYPE
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x19, #I_COMPACTED_AT
    bl mg_buf_opt_date
    mov x0, x20
    add x1, x19, #I_COMPACTED_AT_COMMIT
    bl mg_buf_opt_str
    // original_size (Option<i32>)
    ldr x9, [x19, #MR_ORIG_SIZE_SET]
    cbz x9, 3f
    mov x0, x20
    mov x1, #1
    bl mg_buf_byte
    mov x0, x20
    ldr x1, [x19, #I_ORIGINAL_SIZE]
    bl mg_buf_u64_le
    b 4f
3:  mov x0, x20
    mov x1, #0
    bl mg_buf_byte
4:  mov x0, x20
    add x1, x19, #I_SENDER
    bl mg_buf_opt_str
    // ephemeral, pinned, is_template
    ldr w21, [x19, #I_BITS]
    mov x0, x20
    tst w21, #IB_WISP
    cset x1, ne
    bl mg_buf_byte
    mov x0, x20
    tst w21, #IB_PINNED
    cset x1, ne
    bl mg_buf_byte
    mov x0, x20
    tst w21, #IB_TEMPLATE
    cset x1, ne
    bl mg_buf_byte
    mov x0, x20
    add x1, x19, #I_AGENT_CONTEXT
    bl mg_buf_opt_str
    // compaction_level.unwrap_or(0)
    mov x0, x20
    ldr x1, [x19, #I_COMPACTION]
    bl mg_buf_u64_le

    // Order-independent deduped labels
    ldr w22, [x19, #I_NLABELS]
    cbz w22, 14f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x19, #I_LABELS]
    lsl x2, x22, #4
    bl mg_memcpy
    mov x0, x21
    mov x1, x22
    bl mg_strs_sort
    // Dedup in place
    mov x23, #1                     // unique count
    mov x24, #1
11: cmp x24, x22
    b.hs 12f
    sub x9, x23, #1
    add x0, x21, x9, lsl #4
    add x1, x21, x24, lsl #4
    bl mg_str_eq_s
    cbnz x0, 115f
    add x9, x21, x24, lsl #4
    ldp x10, x11, [x9]
    add x9, x21, x23, lsl #4
    stp x10, x11, [x9]
    add x23, x23, #1
115: add x24, x24, #1
    b 11b
12: mov x0, x20
    mov x1, x23
    bl mg_buf_u64_le
    mov x24, #0
13: cmp x24, x23
    b.hs 15f
    mov x0, x20
    add x9, x21, x24, lsl #4
    ldp x1, x2, [x9]
    bl mg_buf_sized
    add x24, x24, #1
    b 13b
14: mov x0, x20
    mov x1, #0
    bl mg_buf_u64_le

15: // Order-independent dependencies (sorted pointer array)
    ldr w22, [x19, #I_NDEPS]
    mov x0, x20
    mov x1, x22
    bl mg_buf_u64_le
    cbz w22, 25f
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x21, x0                     // DEP **
    ldr x9, [x19, #I_DEPS]
    mov x23, #0
21: cmp x23, x22
    b.hs 22f
    str x9, [x21, x23, lsl #3]
    add x9, x9, #DEP_SIZE
    add x23, x23, #1
    b 21b
22: // Insertion sort DEP * array
    mov x23, #1
221: cmp x23, x22
    b.hs 23f
    mov x24, x23
222: cbz x24, 224f
    sub x25, x24, #1
    ldr x0, [x21, x25, lsl #3]
    ldr x1, [x21, x24, lsl #3]
    bl mg_dep_cmp
    cmp x0, #0
    b.le 224f
    ldr x9, [x21, x25, lsl #3]
    ldr x10, [x21, x24, lsl #3]
    str x10, [x21, x25, lsl #3]
    str x9, [x21, x24, lsl #3]
    mov x24, x25
    b 222b
224: add x23, x23, #1
    b 221b
23: mov x23, #0
24: cmp x23, x22
    b.hs 25f
    ldr x24, [x21, x23, lsl #3]     // DEP *
    mov x0, x20
    ldp x1, x2, [x24, #D_ISSUE_ID]
    bl mg_buf_sized
    mov x0, x20
    ldp x1, x2, [x24, #D_TARGET]
    bl mg_buf_sized
    mov x0, x20
    ldp x1, x2, [x24, #D_TYPE]
    bl mg_buf_sized
    mov x0, x20
    ldr x1, [x24, #D_CREATED_SEC]
    bl mg_buf_u64_le
    mov x0, x20
    ldr w1, [x24, #D_CREATED_NS]
    bl mg_buf_u64_le
    mov x0, x20
    add x1, x24, #D_CREATED_BY
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x24, #D_METADATA
    bl mg_buf_opt_str
    mov x0, x20
    add x1, x24, #D_THREAD
    bl mg_buf_opt_str
    add x23, x23, #1
    b 24b

25: // Order-independent comments by (issue_id, created_sec, created_ns, author, text)
    ldr w22, [x19, #I_NCOMMENTS]
    mov x0, x20
    mov x1, x22
    bl mg_buf_u64_le
    cbz w22, 35f
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x21, x0                     // COMMENT **
    ldr x9, [x19, #I_COMMENTS]
    mov x23, #0
31: cmp x23, x22
    b.hs 32f
    str x9, [x21, x23, lsl #3]
    add x9, x9, #COMMENT_SIZE
    add x23, x23, #1
    b 31b
32: mov x23, #1
321: cmp x23, x22
    b.hs 33f
    mov x24, x23
322: cbz x24, 324f
    sub x25, x24, #1
    ldr x0, [x21, x25, lsl #3]
    ldr x1, [x21, x24, lsl #3]
    bl mg_cmt_sync_cmp
    cmp x0, #0
    b.le 324f
    ldr x9, [x21, x25, lsl #3]
    ldr x10, [x21, x24, lsl #3]
    str x10, [x21, x25, lsl #3]
    str x9, [x21, x24, lsl #3]
    mov x24, x25
    b 322b
324: add x23, x23, #1
    b 321b
33: mov x23, #0
34: cmp x23, x22
    b.hs 35f
    ldr x24, [x21, x23, lsl #3]     // COMMENT *
    mov x0, x20
    ldp x1, x2, [x24, #C_ISSUE_ID]
    bl mg_buf_sized
    mov x0, x20
    ldr x1, [x24, #C_ORDER]
    bl mg_buf_u64_le
    mov x0, x20
    ldr w1, [x24, #(C_ORDER + 8)]
    bl mg_buf_u64_le
    mov x0, x20
    ldp x1, x2, [x24, #C_AUTHOR]
    bl mg_buf_sized
    mov x0, x20
    ldp x1, x2, [x24, #C_TEXT]
    bl mg_buf_sized
    add x23, x23, #1
    b 34b

35: ldp x0, x1, [x20, #MB_P]
    add x2, x19, #MR_SIG
    bl SYM(sha256)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_sig_eq(x0=const M_REC *a, x1=const M_REC *b) -> 1 if MR_SIG equal else 0
.p2align 2
mg_sig_eq:
    add x0, x0, #MR_SIG
    add x1, x1, #MR_SIG
    ldp x9, x10, [x0]
    ldp x11, x12, [x1]
    eor x9, x9, x11
    eor x10, x10, x12
    orr x9, x9, x10
    ldp x10, x11, [x0, #16]
    ldp x12, x13, [x1, #16]
    eor x10, x10, x12
    eor x11, x11, x13
    orr x9, x9, x10
    orr x9, x9, x11
    cmp x9, #0
    cset x0, eq
    ret

// mg_clone_rec(x0=const M_REC *src) -> x0=new deep-enough M_REC* copy (deps/comments arrays cloned)
.p2align 2
mg_clone_rec:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x19
    mov x2, #MR_SIZE
    bl mg_memcpy
    // Clone labels array if non-empty
    ldr w21, [x19, #I_NLABELS]
    cbz w21, 1f
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [x20, #I_LABELS]
    ldr x1, [x19, #I_LABELS]
    lsl x2, x21, #4
    bl mg_memcpy
1:  // Clone deps array if non-empty
    ldr w21, [x19, #I_NDEPS]
    cbz w21, 2f
    mov x9, #DEP_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    str x0, [x20, #I_DEPS]
    ldr x1, [x19, #I_DEPS]
    mov x9, #DEP_SIZE
    mul x2, x21, x9
    bl mg_memcpy
2:  // Clone comments array if non-empty
    ldr w21, [x19, #I_NCOMMENTS]
    cbz w21, 3f
    mov x9, #COMMENT_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    str x0, [x20, #I_COMMENTS]
    ldr x1, [x19, #I_COMMENTS]
    mov x9, #COMMENT_SIZE
    mul x2, x21, x9
    bl mg_memcpy
3:  mov x0, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- An index for the searches below ----
// The same few arrays are asked for thousands of ids. An array with MX_FEW elements or more gets a table of its places by the hash of their
// text, which grows with the array: they are only added to, by mg_vec_push. What sorts one says so (mg_x_forget), and so does what gives a
// record another id (mg_set_id). Of equal texts the table knows the first, as a search from the front does.
#define MX_BASE    0       // the array's address, 0: this one is free
#define MX_STEP    8       // bytes from one element to the next, 0: they are addresses of what begins with the text
#define MX_COUNT   16      // how many of its elements are in the table
#define MX_TABLE   24      // u32[]: a place + 1, or 0
#define MX_MASK    32
#define MX_SIZE    40
#define MX_PLACES  8       // arrays at a time, a power of two
#define MX_FEW     16
BSS_SYM(mg_x, (MX_SIZE * MX_PLACES), 3)
BSS_SYM(mg_x_next, 8, 3)
BSS_SYM(mg_hash_buf, 24, 3)
TEXT

// mg_x_forget(x0=address of an array, or 0 for all): leaf
.p2align 2
mg_x_forget:
    ADDR x9, SYM(mg_x)
    mov x10, #MX_PLACES
1:  ldr x11, [x9, #MX_BASE]
    cbz x0, 2f
    cmp x11, x0
    b.ne 3f
2:  str xzr, [x9, #MX_BASE]
3:  add x9, x9, #MX_SIZE
    subs x10, x10, #1
    b.ne 1b
    ret

// mg_set_id(x0=M_REC *r, x1=const STR *id)
.p2align 2
mg_set_id:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1]
    ldp x0, x1, [x19, #I_ID]
    mov x2, x20
    mov x3, x21
    bl mg_str_eq
    stp x20, x21, [x19, #I_ID]
    cbnz x0, 1f
    bl mg_x_forget                  // x0 = 0: it may be in any of them
1:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_strs_sort(x0=STR *list, x1=count)
.p2align 2
mg_strs_sort:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(strs_sort)
    mov x0, x19
    cbz x0, 1f
    bl mg_x_forget
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_x_slot(x0=const an index, x1=text, x2=its length) -> x0 = where the table has this text, or the free place for it
//   x19 the index  x20 x21 the text  x22 the slot  x23 the mask  x24 its address
.p2align 2
mg_x_slot:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x20
    mov x1, x21
    bl SYM(k_hash)
    ldr x23, [x19, #MX_MASK]        // below 2^32
    and x22, x0, x23
1:  ldr x9, [x19, #MX_TABLE]
    add x24, x9, x22, lsl #2
    ldr w10, [x24]
    cbz w10, 9f
    sub x10, x10, #1
    ldp x11, x12, [x19, #MX_BASE]
    cbz x12, 2f
    madd x10, x10, x12, x11
    b 3f
2:  ldr x10, [x11, x10, lsl #3]
3:  ldp x0, x11, [x10]
    cmp x11, x21
    b.ne 4f
    cbz x21, 9f
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 9f
4:  add x22, x22, #1
    and x22, x22, x23
    b 1b
9:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_lookup(x0=array, x1=count, x2=step, x3=text, x4=its length) -> x0 = address of the first element (or what it points at) with this text, or 0
//   x19 the array  x20 its count  x21 the step  x22 x23 the text  x24 the index  x25 how many it knows
.p2align 2
mg_lookup:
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
    ADDR x24, SYM(mg_x)
    mov x9, #MX_PLACES
1:  ldp x10, x11, [x24, #MX_BASE]
    cmp x10, x19
    b.ne 2f
    cmp x11, x21
    b.eq 3f
2:  add x24, x24, #MX_SIZE
    subs x9, x9, #1
    b.ne 1b
    ADDR x10, SYM(mg_x_next)        // a new one takes their places in turn
    ldr x9, [x10]
    add x11, x9, #1
    and x11, x11, #(MX_PLACES - 1)
    str x11, [x10]
    ADDR x24, SYM(mg_x)
    mov x11, #MX_SIZE
    madd x24, x9, x11, x24
    stp x19, x21, [x24, #MX_BASE]
    stp xzr, xzr, [x24, #MX_COUNT]
    str xzr, [x24, #MX_MASK]
3:  ldr x25, [x24, #MX_COUNT]
    cmp x25, x20
    b.hs 6f
    ldr x9, [x24, #MX_MASK]         // at most half of it is taken
    lsl x10, x20, #1
    cmp x10, x9
    b.ls 5f
    mov x9, #64
    lsl x10, x20, #2
4:  cmp x9, x10
    b.hs 45f
    lsl x9, x9, #1
    b 4b
45: sub x10, x9, #1
    str x10, [x24, #MX_MASK]
    lsl x0, x9, #2
    bl SYM(arena_alloc)
    str x0, [x24, #MX_TABLE]
    mov x25, #0
5:  cmp x25, x20
    b.hs 55f
    cbz x21, 51f
    madd x9, x25, x21, x19
    b 52f
51: ldr x9, [x19, x25, lsl #3]
52: ldp x1, x2, [x9]
    mov x0, x24
    bl mg_x_slot
    add x25, x25, #1
    ldr w9, [x0]
    cbnz w9, 5b                     // the first of equal ones stays
    str w25, [x0]
    b 5b
55: str x20, [x24, #MX_COUNT]
6:  mov x0, x24
    mov x1, x22
    mov x2, x23
    bl mg_x_slot
    ldr w9, [x0]
    mov x0, #0
    cbz w9, 9f
    cmp x9, x20                     // a shorter copy of the same array has it not
    b.hi 9f
    sub x9, x9, #1
    cbz x21, 7f
    madd x0, x9, x21, x19
    b 9f
7:  ldr x0, [x19, x9, lsl #3]
9:
#ifdef MG_CHECK                     // a test: the plain search has to say the same
    mov x9, #0
91: cmp x9, x20
    b.hs 94f
    cbz x21, 92f
    madd x10, x9, x21, x19
    b 93f
92: ldr x10, [x19, x9, lsl #3]
93: add x9, x9, #1
    ldp x11, x12, [x10]
    cmp x12, x23
    b.ne 91b
    cbz x12, 95f
    mov x13, #0
931: ldrb w14, [x11, x13]
    ldrb w2, [x22, x13]
    cmp w14, w2
    b.ne 91b
    add x13, x13, #1
    cmp x13, x12
    b.lo 931b
    b 95f
94: mov x10, #0
95: cmp x10, x0
    b.eq 96f
    mov x9, #0
    str x9, [x9]
96:
#endif
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_find_rec(x0=const M_VEC *v of M_REC *, x1=const STR *id) -> x0 = M_REC * or 0
.p2align 2
mg_find_rec:
    ldp x3, x4, [x1]
    ldp x0, x1, [x0, #MV_P]
    mov x2, #0                      // I_ID is at offset 0 of M_REC!
    cmp x1, #MX_FEW
    b.lo 1f
    b mg_lookup
1:  mov x9, x0
    cbz x1, 8f
2:  ldr x0, [x9], #8
    ldr x5, [x0, #8]
    cmp x5, x4
    b.ne 4f
    cbz x4, 9f
    ldr x6, [x0]
3:  sub x5, x5, #1
    ldrb w7, [x6, x5]
    ldrb w8, [x3, x5]
    cmp w7, w8
    b.ne 4f
    cbnz x5, 3b
    ret
4:  subs x1, x1, #1
    b.ne 2b
8:  mov x0, #0
9:  ret

// mg_sort_recs(x0=M_VEC *v of M_REC *): sorts in place by I_ID byte order
.p2align 2
mg_sort_recs:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    //   x19 the list  x20 how many  x21 the other list  x22 the length of the runs  x23 x24 the first run  x25 x26 the second  x27 where to
    ldp x19, x20, [x0, #MV_P]
    cmp x20, #2
    b.lo 9f
    mov x28, x19                    // where the answer has to be
    mov x21, #1
1:  cmp x21, x20                    // is it sorted already?
    b.hs 9f
    add x9, x19, x21, lsl #3
    ldp x0, x1, [x9, #-8]
    bl mg_str_cmp
    add x21, x21, #1
    cmp x0, #0
    b.le 1b
    mov x0, x19
    bl mg_x_forget
    lsl x0, x20, #3
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, #1
2:  cmp x22, x20
    b.hs 7f
    mov x23, #0
    mov x27, #0
3:  cmp x23, x20                    // the next two runs
    b.hs 6f
    add x24, x23, x22
    cmp x24, x20
    csel x24, x24, x20, lo
    mov x25, x24
    add x26, x25, x22
    cmp x26, x20
    csel x26, x26, x20, lo
4:  cmp x23, x24
    b.hs 45f
    cmp x25, x26
    b.hs 42f
    ldr x0, [x19, x23, lsl #3]
    ldr x1, [x19, x25, lsl #3]
    bl mg_str_cmp
    cmp x0, #0
    b.gt 44f                        // of equal ones the first stays first
42: ldr x9, [x19, x23, lsl #3]
    add x23, x23, #1
    b 5f
45: cmp x25, x26
    b.hs 55f
44: ldr x9, [x19, x25, lsl #3]
    add x25, x25, #1
5:  str x9, [x21, x27, lsl #3]
    add x27, x27, #1
    b 4b
55: mov x23, x26
    b 3b
6:  mov x9, x19
    mov x19, x21
    mov x21, x9
    lsl x22, x22, #1
    b 2b
7:  cmp x19, x28
    b.eq 9f
    mov x0, x28
    mov x1, x19
    lsl x2, x20, #3
    bl mg_memcpy
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// mg_scan(x0=first element, x1=how many, x2=bytes from one to the next, x3=text, x4=its length) -> the first element whose STR, at its beginning,
// is that text, or 0. Ids differ in their last bytes, so it compares from behind
.p2align 4
mg_scan:
    cmp x1, #MX_FEW
    b.lo 0f
    b mg_lookup
0:  cbz x1, 8f
1:  ldr x5, [x0, #8]
    cmp x5, x4
    b.ne 3f
    cbz x4, 9f
    ldr x6, [x0]
2:  sub x5, x5, #1
    ldrb w7, [x6, x5]
    ldrb w8, [x3, x5]
    cmp w7, w8
    b.ne 3f
    cbnz x5, 2b
    ret
3:  add x0, x0, x2
    subs x1, x1, #1
    b.ne 1b
8:  mov x0, #0
9:  ret

// mg_strvec_has(x0=const M_VEC *v of STR, x1=const STR *key) -> 1 or 0
.p2align 2
mg_strvec_has:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldp x3, x4, [x1]
    ldp x0, x1, [x0, #MV_P]
    mov x2, #16
    bl mg_scan
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #16
    ret

// mg_strvec_add_uniq(x0=M_VEC *v of STR, x1=const STR *key) -> 1 if added, 0 if already present
.p2align 2
mg_strvec_add_uniq:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl mg_strvec_has
    cbnz x0, 8f
    mov x0, x19
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x20]
    stp x9, x10, [x0]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_kv_find(x0=const M_VEC *v of M_KV, x1=const STR *k) -> x0 = const M_KV * or 0
.p2align 2
mg_kv_find:
    ldp x3, x4, [x1]
    ldp x0, x1, [x0, #MV_P]
    mov x2, #MKV_SIZE
    b mg_scan

// mg_jsonl_lock_path(x0=SETUP *setup, x1=rel_suf_cstr) -> x0 = arena C string
.p2align 2
mg_jsonl_lock_path:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR canon_dir, [sp, #64..95]: sha256, [sp, #96..159]: hex64
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbz x0, 1f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #48]
1:  mov x0, x20
    bl mg_c_len
    mov x21, x0
    ldr x9, [sp, #56]
    add x0, x9, x21
    add x0, x0, #36
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, mg_auth_jsonl_v1
    mov x2, #36
    bl mg_memcpy
    ldp x1, x2, [sp, #48]
    bl mg_memcpy
    mov x1, x20
    mov x2, x21
    bl mg_memcpy
    sub x1, x0, x22
    mov x0, x22
    add x2, sp, #64
    LOCK_SHA256 #36
    add x0, sp, #64
    add x1, sp, #96
    bl SYM(hex32)
    ldr x9, [x19, #(SU_DIR + 8)]
    add x0, x9, #64
    bl SYM(arena_alloc)
    mov x22, x0
    ldp x1, x2, [x19, #SU_DIR]
    bl mg_memcpy
    ADDR x1, mg_suf_jlock_pfx
    mov x2, #17
    bl mg_memcpy
    add x1, sp, #96
    mov x2, #24
    bl mg_memcpy
    ADDR x1, mg_suf_lock_ext
    mov x2, #6
    bl mg_memcpy
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// mg_lock_file_ex(x0=lock_path, x1=timeout_ms) -> fd >= 0 or -errno
.p2align 2
mg_lock_file_ex:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    NUMBER w1, (O_WRONLY | O_CREAT | O_CLOEXEC)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 10f
    mov x21, x0
    mov x22, #0
1:  mov x0, x21
    NUMBER w1, (LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cbz x0, 8f
    cmn x0, #4
    b.eq 1b
    cmn x0, #E_WOULDBLOCK
    b.ne 7f
    cmp x22, x20
    b.hs 7f
    mov x0, #10
    bl SYM(sys_sleep)
    add x22, x22, #10
    b 1b
7:  mov x19, x0
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x19
    b 10f
8:  mov x0, x21
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_report_base_err(x0=SETUP *setup, x1=last_err) -> br exit status
.p2align 2
mg_report_base_err:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: canon_dir, [sp, #80..95]: abs_base, [sp, #96..111]: os_err
    // [sp, #112..143]: sha256, [sp, #144..207]: hex64, [sp, #224..]: STAT_STRUCT
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbz x0, 1f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #64]
1:  ldp x0, x1, [sp, #64]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x21, x0
    bl mg_c_len
    stp x21, x0, [sp, #80]
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 4f
    add x9, sp, #224
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.eq 2f
    ldp x0, x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sha256)
    add x0, sp, #112
    add x1, sp, #144
    bl SYM(hex32)
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    MG_PUT mg_err_base_u1
    add x0, sp, #144
    mov x1, #64
    bl SYM(out_bytes)
    MG_PUT mg_err_base_u2
    b 3f
2:  mov x0, x21
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 25f
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, 4f
    ldp x0, x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sha256)
    add x0, sp, #112
    add x1, sp, #144
    bl SYM(hex32)
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    MG_PUT mg_err_base_o1
    add x0, sp, #144
    mov x1, #64
    bl SYM(out_bytes)
    MG_PUT mg_err_base_o2
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    b 3f
25: bl SYM(sys_close)
    b 4f
3:  ldr x9, [x22, #CTX_OUT_LEN]
    sub x24, x9, x23
    str x23, [x22, #CTX_OUT_LEN]
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl mg_memcpy
    mov x0, x21
    mov x1, x24
    bl SYM(error_config)
    b 9f
4:  cmn x20, #1
    b.eq 41f
    tbnz x20, #63, 42f
41: ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b 9f
42: mov x0, x20
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, 41b
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// mg_has_conflict_markers(x0=p, x1=n) -> 1 if any line starts with 7x '<', '=', or '>'
.p2align 2
mg_has_conflict_markers:
    add x1, x0, x1                  // end
1:  cmp x0, x1
    b.hs 8f
    // Check if remaining >= 7
    sub x9, x1, x0
    cmp x9, #7
    b.lo 5f
    ldrb w10, [x0]
    cmp w10, #'<'
    b.eq 2f
    cmp w10, #'='
    b.eq 2f
    cmp w10, #'>'
    b.ne 5f
2:  mov x11, #1
3:  ldrb w12, [x0, x11]
    cmp w12, w10
    b.ne 5f
    add x11, x11, #1
    cmp x11, #7
    b.lo 3b
    // For '=', must be end-of-line or \r after 7 '='
    cmp w10, #'='
    b.ne 7f
    add x12, x0, #7
    cmp x12, x1
    b.hs 7f
    ldrb w13, [x12]
    cmp w13, #10
    b.eq 7f
    cmp w13, #13
    b.eq 7f
    b 5f
7:  mov x0, #1
    ret
5:  // Advance to next newline
    cmp x0, x1
    b.hs 8f
    ldrb w10, [x0], #1
    cmp w10, #10
    b.ne 5b
    b 1b
8:  mov x0, #0
    ret

// ============================================================================
// SECTION 2: JSONL parsing (serde-compatible via jsonv_parse) & DB hydration
// ============================================================================

// mg_jv_opt_str(x0=const JSONV *obj, x1=key, x2=key_n, x3=STR *out) -> 0 ok, -1 type error
// Absent or JV_NULL -> out={0,0}. JV_STR -> out=str. Any other kind -> -1.
.p2align 2
mg_jv_opt_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0, #0]                // kind
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #8]           // a=ptr, b=len
    stp x9, x10, [x19]
    mov x0, #0
    b 10f
8:  stp xzr, xzr, [x19]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_jv_opt_date(x0=const JSONV *obj, x1=key, x2=key_n, x3=STR *out) -> 0 ok, -1 error
// Validates via date_read if present.
.p2align 2
mg_jv_opt_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: DATE scratch
    mov x19, x3
    bl mg_jv_opt_str
    cbnz x0, 9f
    ldp x0, x1, [x19]
    cbz x0, 8f
    add x2, sp, #32
    bl SYM(date_read)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_jv_opt_i32(x0=const JSONV *obj, x1=key, x2=key_n, x3=int64_t *val_out, x4=uint64_t *has_out) -> 0 ok, -1 err
.p2align 2
mg_jv_opt_i32:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x3
    mov x20, x4
    bl SYM(jsonv_get)
    cbz x0, 7f
    ldr x9, [x0, #0]
    cmp x9, #JV_NULL
    b.eq 7f
    ldr x10, [x0, #8]
    cmp x9, #JV_U64
    b.ne 1f
    movz x11, #0xffff
    movk x11, #0x7fff, lsl #16      // 2147483647
    cmp x10, x11
    b.hi 9f
    b 6f
1:  cmp x9, #JV_I64
    b.ne 9f
    mov x11, #-0x80000000
    cmp x10, x11
    b.lt 9f
6:  str x10, [x19]
    mov x9, #1
    str x9, [x20]
    mov x0, #0
    b 10f
7:  str xzr, [x19]
    str xzr, [x20]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_jv_opt_bool(x0=const JSONV *obj, x1=key, x2=key_n, x3=uint64_t *out) -> 0 ok, -1 err
.p2align 2
mg_jv_opt_bool:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    bl SYM(jsonv_get)
    cbz x0, 7f
    ldr x9, [x0, #0]
    cmp x9, #JV_NULL
    b.eq 7f
    cmp x9, #JV_BOOL
    b.ne 9f
    ldr x9, [x0, #8]
    str x9, [x19]
    mov x0, #0
    b 10f
7:  str xzr, [x19]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_is_blank_str(x0=p, x1=n) -> 1 if all Unicode whitespace (empty or white() consumes all), else 0
.p2align 2
mg_is_blank_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, x0, x1
    mov x1, x20
    bl SYM(skip_white)
    cmp x0, x20
    cset x0, eq
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_parse_merge_line(x0=p, x1=n, x2=M_REC **out) -> 0 ok, -1 parse error
.p2align 2
mg_parse_merge_line:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  JSONV root (24)
    // [sp, #120..151]: JSONV_ERR (32)
    // [sp, #152..167]: scratch STR / DATE / u64[2]
    mov x19, x2                     // out M_REC**
    add x2, sp, #96
    add x3, sp, #120
    bl SYM(jsonv_parse)
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #96]               // kind
    cmp x9, #JV_OBJECT
    b.ne .Lmpl_err

    mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // rec (M_REC *)
    str x20, [x19]
    mov x9, #(1 << 63)
    str x9, [x20, #I_DEFER_SEC]

    // Required: id (JV_STR)
    add x0, sp, #96
    ADDR x1, mg_k_id
    mov x2, #mg_k_id_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #I_ID]

    // Required: title (JV_STR)
    add x0, sp, #96
    ADDR x1, mg_k_title
    mov x2, #mg_k_title_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #I_TITLE]

    // Required: created_at (JV_STR -> date_read)
    add x0, sp, #96
    ADDR x1, mg_k_created_at
    mov x2, #mg_k_created_at_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #I_CREATED_AT]
    mov x0, x9
    mov x1, x10
    add x2, sp, #152
    bl SYM(date_read)
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    ldr w10, [sp, #160]
    str x9, [x20, #I_CREATED_SEC]
    str w10, [x20, #I_CREATED_NS]

    // Required: updated_at (JV_STR -> date_read)
    add x0, sp, #96
    ADDR x1, mg_k_updated_at
    mov x2, #mg_k_updated_at_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #I_UPDATED_AT]
    mov x0, x9
    mov x1, x10
    add x2, sp, #152
    bl SYM(date_read)
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    ldr w10, [sp, #160]
    str x9, [x20, #I_UPDATED_SEC]
    str w10, [x20, #I_UPDATED_NS]

    // status (default "open", normalized via policy_norm_status)
    add x0, sp, #96
    ADDR x1, mg_k_status
    mov x2, #mg_k_status_len
    bl SYM(jsonv_get)
    cbz x0, 1f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x0, x1, [x0, #8]
    add x2, x20, #I_STATUS
    bl SYM(policy_norm_status)
    b 2f
1:  ADDR x9, mg_s_open
    mov x10, #4
    stp x9, x10, [x20, #I_STATUS]
2:  ldp x0, x1, [x20, #I_STATUS]
    bl mg_is_terminal_str
    cbz x0, 21f
    ldr w9, [x20, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x20, #I_BITS]
21:
    // priority (default 2, i32)
    add x0, sp, #96
    ADDR x1, mg_k_prio
    mov x2, #mg_k_prio_len
    bl SYM(jsonv_get)
    cbz x0, 3f
    ldr x9, [x0]
    ldr x10, [x0, #8]
    cmp x9, #JV_U64
    b.ne 25f
    movz x11, #0xffff
    movk x11, #0x7fff, lsl #16
    cmp x10, x11
    b.hi .Lmpl_err
    str w10, [x20, #I_PRIORITY]
    b 4f
25: cmp x9, #JV_I64
    b.ne .Lmpl_err
    mov x11, #-0x80000000
    cmp x10, x11
    b.lt .Lmpl_err
    str w10, [x20, #I_PRIORITY]
    b 4f
3:  mov w9, #2
    str w9, [x20, #I_PRIORITY]
4:
    // issue_type (default "task", lowercased via text_lower)
    add x0, sp, #96
    ADDR x1, mg_k_type
    mov x2, #mg_k_type_len
    bl SYM(jsonv_get)
    cbz x0, 5f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [sp, #152]
    add x0, sp, #152
    add x1, x20, #I_TYPE
    bl SYM(text_lower)
    b 6f
5:  ADDR x9, mg_s_task
    mov x10, #4
    stp x9, x10, [x20, #I_TYPE]
6:
    // Optional strings
    add x0, sp, #96
    ADDR x1, mg_k_desc
    mov x2, #mg_k_desc_len
    add x3, x20, #I_DESCRIPTION
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_design
    mov x2, #mg_k_design_len
    add x3, x20, #I_DESIGN
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_ac
    mov x2, #mg_k_ac_len
    add x3, x20, #I_ACCEPTANCE
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_prereq
    mov x2, #mg_k_prereq_len
    add x3, x20, #I_PREREQUISITES
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_notes
    mov x2, #mg_k_notes_len
    add x3, x20, #I_NOTES
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_assignee
    mov x2, #mg_k_assignee_len
    add x3, x20, #I_ASSIGNEE
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_owner
    mov x2, #mg_k_owner_len
    add x3, x20, #I_OWNER
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_created_by
    mov x2, #mg_k_created_by_len
    add x3, x20, #I_CREATED_BY
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_close_rsn
    mov x2, #mg_k_close_rsn_len
    add x3, x20, #I_CLOSE_REASON
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_close_sess
    mov x2, #mg_k_close_sess_len
    add x3, x20, #I_CLOSED_BY_SESSION
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_byp_rsn
    mov x2, #mg_k_byp_rsn_len
    add x3, x20, #MR_BY_REASON
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_ext_ref
    mov x2, #mg_k_ext_ref_len
    add x3, x20, #I_EXTERNAL_REF
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_src_sys
    mov x2, #mg_k_src_sys_len
    add x3, x20, #I_SOURCE_SYSTEM
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_src_repo
    mov x2, #mg_k_src_repo_len
    add x3, x20, #I_SOURCE_REPO
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_src_path
    mov x2, #mg_k_src_path_len
    add x3, x20, #I_SOURCE_REPO_PATH
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_agent_ctx
    mov x2, #mg_k_agent_ctx_len
    add x3, x20, #I_AGENT_CONTEXT
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_del_by
    mov x2, #mg_k_del_by_len
    add x3, x20, #I_DELETED_BY
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_del_rsn
    mov x2, #mg_k_del_rsn_len
    add x3, x20, #I_DELETE_REASON
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_orig_type
    mov x2, #mg_k_orig_type_len
    add x3, x20, #I_ORIGINAL_TYPE
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_comp_cmt
    mov x2, #mg_k_comp_cmt_len
    add x3, x20, #I_COMPACTED_AT_COMMIT
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_sender
    mov x2, #mg_k_sender_len
    add x3, x20, #I_SENDER
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err

    // Optional dates
    add x0, sp, #96
    ADDR x1, mg_k_closed_at
    mov x2, #mg_k_closed_at_len
    add x3, x20, #I_CLOSED_AT
    bl mg_jv_opt_date
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_due_at
    mov x2, #mg_k_due_at_len
    add x3, x20, #I_DUE_AT
    bl mg_jv_opt_date
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_defer_until
    mov x2, #mg_k_defer_until_len
    add x3, x20, #I_DEFER_UNTIL
    bl mg_jv_opt_date
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_del_at
    mov x2, #mg_k_del_at_len
    add x3, x20, #I_DELETED_AT
    bl mg_jv_opt_date
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_comp_at
    mov x2, #mg_k_comp_at_len
    add x3, x20, #I_COMPACTED_AT
    bl mg_jv_opt_date
    cbnz x0, .Lmpl_err

    // Optional i32s: estimated_minutes, compaction_level, original_size
    add x0, sp, #96
    ADDR x1, mg_k_est
    mov x2, #mg_k_est_len
    add x3, x20, #I_MINUTES
    add x4, sp, #152
    bl mg_jv_opt_i32
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    cbz x9, 7f
    ldr w10, [x20, #I_BITS]
    orr w10, w10, #IB_MINUTES
    str w10, [x20, #I_BITS]
7:  add x0, sp, #96
    ADDR x1, mg_k_comp_lvl
    mov x2, #mg_k_comp_lvl_len
    add x3, x20, #I_COMPACTION
    add x4, x20, #MR_COMP_SET
    bl mg_jv_opt_i32
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_orig_size
    mov x2, #mg_k_orig_size_len
    add x3, x20, #I_ORIGINAL_SIZE
    add x4, x20, #MR_ORIG_SIZE_SET
    bl mg_jv_opt_i32
    cbnz x0, .Lmpl_err

    // Optional bools: bypassed_policy, ephemeral, pinned, is_template
    add x0, sp, #96
    ADDR x1, mg_k_byp_pol
    mov x2, #mg_k_byp_pol_len
    add x3, x20, #MR_BYPASS
    bl mg_jv_opt_bool
    cbnz x0, .Lmpl_err
    add x0, sp, #96
    ADDR x1, mg_k_ephemeral
    mov x2, #mg_k_ephemeral_len
    add x3, sp, #152
    bl mg_jv_opt_bool
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    cbz x9, 71f
    ldr w10, [x20, #I_BITS]
    orr w10, w10, #IB_WISP
    str w10, [x20, #I_BITS]
71: add x0, sp, #96
    ADDR x1, mg_k_pinned
    mov x2, #mg_k_pinned_len
    add x3, sp, #152
    bl mg_jv_opt_bool
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    cbz x9, 72f
    ldr w10, [x20, #I_BITS]
    orr w10, w10, #IB_PINNED
    str w10, [x20, #I_BITS]
72: add x0, sp, #96
    ADDR x1, mg_k_template
    mov x2, #mg_k_template_len
    add x3, sp, #152
    bl mg_jv_opt_bool
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    cbz x9, 73f
    ldr w10, [x20, #I_BITS]
    orr w10, w10, #IB_TEMPLATE
    str w10, [x20, #I_BITS]
73:
    // Optional policy_gates_fired: Option<Vec<String>> -> raw compact JSON array
    add x0, sp, #96
    ADDR x1, mg_k_byp_gates
    mov x2, #mg_k_byp_gates_len
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_ARRAY
    b.ne .Lmpl_err
    mov x21, x0
    ldp x22, x23, [x21, #8]         // elems, count
    mov x24, #0
74: cmp x24, x23
    b.hs 75f
    mov x9, #24
    madd x10, x24, x9, x22
    ldr x11, [x10]
    cmp x11, #JV_STR
    b.ne .Lmpl_err
    add x24, x24, #1
    b 74b
75: ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    mov x0, x21
    bl SYM(jsonv_write)
    mov x0, x26
    add x1, x20, #MR_BY_GATES
    bl SYM(out_taken)

8:  // Optional labels: Vec<String>
    add x0, sp, #96
    ADDR x1, mg_k_labels
    mov x2, #mg_k_labels_len
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne .Lmpl_err
    ldp x21, x22, [x0, #8]          // elems, count
    cbz x22, 9f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [x20, #I_LABELS]
    str w22, [x20, #I_NLABELS]
    mov x24, #0
81: cmp x24, x22
    b.hs 9f
    mov x9, #24
    madd x10, x24, x9, x21
    ldr x11, [x10]
    cmp x11, #JV_STR
    b.ne .Lmpl_err
    ldp x11, x12, [x10, #8]
    add x9, x23, x24, lsl #4
    stp x11, x12, [x9]
    add x24, x24, #1
    b 81b

9:  // Optional dependencies: Vec<Dependency>
    add x0, sp, #96
    ADDR x1, mg_k_deps
    mov x2, #mg_k_deps_len
    bl SYM(jsonv_get)
    cbz x0, 10f
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne .Lmpl_err
    ldp x21, x22, [x0, #8]          // elems, count
    cbz x22, 10f
    mov x9, #DEP_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [x20, #I_DEPS]
    str w22, [x20, #I_NDEPS]
    mov x24, #0
91: cmp x24, x22
    b.hs 10f
    mov x9, #24
    madd x25, x24, x9, x21          // JSONV *dep_obj
    ldr x10, [x25]
    cmp x10, #JV_OBJECT
    b.ne .Lmpl_err
    mov x9, #DEP_SIZE
    madd x26, x24, x9, x23          // DEP *d
    // Required: issue_id, depends_on_id, type, created_at
    mov x0, x25
    ADDR x1, mg_k_issue_id
    mov x2, #mg_k_issue_id_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #D_ISSUE_ID]
    mov x0, x25
    ADDR x1, mg_k_dep_on
    mov x2, #mg_k_dep_on_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #D_TARGET]
    mov x0, x25
    ADDR x1, mg_k_dep_type
    mov x2, #mg_k_dep_type_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [sp, #152]
    add x0, sp, #152
    add x1, x26, #D_TYPE
    bl SYM(text_lower)
    mov x0, x25
    ADDR x1, mg_k_created_at
    mov x2, #mg_k_created_at_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #D_CREATED_AT]
    mov x0, x9
    mov x1, x10
    add x2, sp, #152
    bl SYM(date_read)
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    ldr w10, [sp, #160]
    str x9, [x26, #D_CREATED_SEC]
    str w10, [x26, #D_CREATED_NS]
    // Optional: created_by, metadata (whitespace-only -> None), thread_id
    mov x0, x25
    ADDR x1, mg_k_created_by
    mov x2, #mg_k_created_by_len
    add x3, x26, #D_CREATED_BY
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    mov x0, x25
    ADDR x1, mg_k_metadata
    mov x2, #mg_k_metadata_len
    add x3, x26, #D_METADATA
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    ldp x0, x1, [x26, #D_METADATA]
    cbz x0, 92f
    bl mg_is_blank_str
    cbz x0, 92f
    stp xzr, xzr, [x26, #D_METADATA]
92: mov x0, x25
    ADDR x1, mg_k_thread_id
    mov x2, #mg_k_thread_id_len
    add x3, x26, #D_THREAD
    bl mg_jv_opt_str
    cbnz x0, .Lmpl_err
    add x24, x24, #1
    b 91b

10: // Optional comments: Vec<Comment>
    add x0, sp, #96
    ADDR x1, mg_k_comments
    mov x2, #mg_k_comments_len
    bl SYM(jsonv_get)
    cbz x0, 11f
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne .Lmpl_err
    ldp x21, x22, [x0, #8]
    cbz x22, 11f
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [x20, #I_COMMENTS]
    str w22, [x20, #I_NCOMMENTS]
    mov x24, #0
101: cmp x24, x22
    b.hs 11f
    mov x9, #24
    madd x25, x24, x9, x21          // JSONV *cmt_obj
    ldr x10, [x25]
    cmp x10, #JV_OBJECT
    b.ne .Lmpl_err
    mov x9, #COMMENT_SIZE
    madd x26, x24, x9, x23          // COMMENT *c
    // Required: id (i64)
    mov x0, x25
    ADDR x1, mg_k_id
    mov x2, #mg_k_id_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    ldr x10, [x0, #8]
    cmp x9, #JV_U64
    b.ne 102f
    tbnz x10, #63, .Lmpl_err
    b 103f
102: cmp x9, #JV_I64
    b.ne .Lmpl_err
103: str x10, [x26, #C_NUMBER]
    str x10, [x26, #C_GIVEN]
    // Required: issue_id, author, text, created_at
    mov x0, x25
    ADDR x1, mg_k_issue_id
    mov x2, #mg_k_issue_id_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #C_ISSUE_ID]
    mov x0, x25
    ADDR x1, mg_k_author
    mov x2, #mg_k_author_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #C_AUTHOR]
    mov x0, x25
    ADDR x1, mg_k_text
    mov x2, #mg_k_text_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #C_TEXT]
    mov x0, x25
    ADDR x1, mg_k_created_at
    mov x2, #mg_k_created_at_len
    bl SYM(jsonv_get)
    cbz x0, .Lmpl_err
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lmpl_err
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x26, #C_CREATED_AT]
    mov x0, x9
    mov x1, x10
    add x2, sp, #152
    bl SYM(date_read)
    cbnz x0, .Lmpl_err
    ldr x9, [sp, #152]
    ldr w10, [sp, #160]
    str x9, [x26, #C_ORDER]
    str w10, [x26, #(C_ORDER + 8)]
    add x24, x24, #1
    b 101b

11: mov x0, #0
    b .Lmpl_ret
.Lmpl_err:
    mov x0, #-1
.Lmpl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// mg_check_side(x0=const STR *text, x1=const STR *path): what br's read_issues_from_jsonl says of a file that is merged. It looks at each line
// until one isn't an issue, or has an id that was there before, and never asks whether an issue is valid.
// 0: nothing. Else the status of what was printed, or NOT_MINE.
.p2align 2
mg_check_side:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR
    mov x19, x0
    mov x20, x1
    mov x0, #SG_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x19
    mov x1, x21
    mov x2, #JC_READ
    bl SYM(jsonl_check)
    cbz x0, 9f
    tbnz x0, #63, 9f
    cmp x0, #2
    b.eq 5f
    ldr x21, [x21, #SG_REJECTED]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x9, [x21, #SGR_KIND]
    cmp x9, #SGK_TWICE
    b.eq 2f
    MG_PUT mg_ra_err_badj1
    ldr x0, [x21, #SGR_LINE]
    bl SYM(out_u64)
    MG_PUT mg_ra_err_col_sp
    ldp x0, x1, [x21, #SGR_ERROR]
    bl SYM(out_bytes)
    b 3f
2:  ldp x0, x1, [x21, #SGR_ERROR]
    bl SYM(out_bytes)
    MG_PUT mg_cs_in
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    MG_PUT mg_cs_at
    ldr x0, [x21, #SGR_LINE]
    bl SYM(out_u64)
3:  mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    b 9f
5:  mov x0, x19                     // not UTF-8, or the marks of a merge in git
    mov x1, x20
    mov x2, #0
    bl SYM(error_jsonl)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_parse_merge_side(x0=const STR *text, x1=M_VEC *out_recs) -> 0 ok, -1 error (conflict markers / invalid utf8 / invalid JSON/Issue)
// Populates out_recs with M_REC*. The caller has checked the text, so no id is there twice.
.p2align 2
mg_parse_merge_side:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: scratch STR / M_REC*
    ldp x19, x20, [x0]              // p, n
    mov x21, x1                     // out_recs
    cbz x20, 8f
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl mg_has_conflict_markers
    cbnz x0, 9f

    add x22, x19, x20               // end
    mov x23, x19                    // cur
1:  cmp x23, x22
    b.hs 7f
    mov x24, x23                    // line start
2:  cmp x23, x22
    b.hs 3f
    ldrb w9, [x23]
    cmp w9, #10
    b.eq 25f
    add x23, x23, #1
    b 2b
25: mov x9, x23                     // line end (before \n)
    add x23, x23, #1
    b 35f
3:  mov x9, x23
35: // Trim ASCII whitespace at both ends
    sub x10, x9, x24
    stp x24, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    ldp x0, x1, [sp, #64]
    cbz x1, 1b                      // blank line
    add x2, sp, #80
    bl mg_parse_merge_line
    cbnz x0, 9f
    ldr x24, [sp, #80]              // new M_REC *
    mov x0, x21
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
    b 1b

7:  mov x0, x21
    bl mg_sort_recs
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// mg_file_dangles(x0=const SETUP *) -> 1 if an issue of issues.jsonl depends on one that isn't there (and isn't external:..), else 0, also for a
// file that can't be read: others say what is wrong with that
.p2align 2
mg_file_dangles:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR, the file
    // [sp, #80..103]: M_VEC of its issues
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x0, [x0, #SU_JSONL]
    cbz x0, 8f
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 8f
    add x0, sp, #64
    add x1, sp, #80
    bl mg_parse_merge_side
    cbnz x0, 8f
    ldp x19, x20, [sp, #80]
    mov x21, #0
1:  cmp x21, x20
    b.hs 8f
    ldr x9, [x19, x21, lsl #3]
    add x21, x21, #1
    ldr x22, [x9, #I_DEPS]
    ldr w23, [x9, #I_NDEPS]
2:  cbz x23, 1b
    sub x23, x23, #1
    add x24, x22, #D_TARGET
    add x22, x22, #DEP_SIZE
    ldp x0, x1, [x24]
    bl mg_starts_external
    cbnz x0, 2b
    add x0, sp, #80
    mov x1, x24
    bl mg_find_rec
    cbnz x0, 2b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_clear_empty_opt(x0=STR *slot): if slot->p != 0 && slot->n == 0 -> slot={0,0}
.p2align 2
mg_clear_empty_opt:
    ldr x9, [x0, #8]
    cbnz x9, 1f
    stp xzr, xzr, [x0]
1:  ret

// mg_clear_empty_fields(x0=M_REC *rec): turns "" into NULL on all optional text fields (matching SQLite row_to_issue)
.p2align 2
mg_clear_empty_fields:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #I_DESCRIPTION
    bl mg_clear_empty_opt
    add x0, x19, #I_DESIGN
    bl mg_clear_empty_opt
    add x0, x19, #I_ACCEPTANCE
    bl mg_clear_empty_opt
    add x0, x19, #I_PREREQUISITES
    bl mg_clear_empty_opt
    add x0, x19, #I_NOTES
    bl mg_clear_empty_opt
    add x0, x19, #I_ASSIGNEE
    bl mg_clear_empty_opt
    add x0, x19, #I_OWNER
    bl mg_clear_empty_opt
    add x0, x19, #I_CREATED_BY
    bl mg_clear_empty_opt
    add x0, x19, #I_CLOSE_REASON
    bl mg_clear_empty_opt
    add x0, x19, #I_CLOSED_BY_SESSION
    bl mg_clear_empty_opt
    add x0, x19, #I_EXTERNAL_REF
    bl mg_clear_empty_opt
    add x0, x19, #I_SOURCE_SYSTEM
    bl mg_clear_empty_opt
    add x0, x19, #I_SOURCE_REPO
    bl mg_clear_empty_opt
    add x0, x19, #I_SOURCE_REPO_PATH
    bl mg_clear_empty_opt
    add x0, x19, #I_AGENT_CONTEXT
    bl mg_clear_empty_opt
    add x0, x19, #I_DELETED_BY
    bl mg_clear_empty_opt
    add x0, x19, #I_DELETE_REASON
    bl mg_clear_empty_opt
    add x0, x19, #I_ORIGINAL_TYPE
    bl mg_clear_empty_opt
    add x0, x19, #I_COMPACTED_AT_COMMIT
    bl mg_clear_empty_opt
    add x0, x19, #I_SENDER
    bl mg_clear_empty_opt
    add x0, x19, #MR_BY_REASON
    bl mg_clear_empty_opt
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_normalize_for_nodb(x0=M_REC *rec): applies SQLite import defaults for --no-db in-memory DB left side
.p2align 2
mg_normalize_for_nodb:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl mg_clear_empty_fields
    // source_repo defaults to "."
    ldr x9, [x19, #I_SOURCE_REPO]
    cbnz x9, 1f
    ADDR x9, mg_s_dot
    mov x10, #1
    stp x9, x10, [x19, #I_SOURCE_REPO]
1:  // original_size defaults to Some(0)
    ldr x9, [x19, #MR_ORIG_SIZE_SET]
    cbnz x9, 2f
    mov x9, #1
    str x9, [x19, #MR_ORIG_SIZE_SET]
    str xzr, [x19, #I_ORIGINAL_SIZE]
2:  // terminal closed_at defaults to updated_at; non-terminal clears closed_at
    ldp x0, x1, [x19, #I_STATUS]
    bl mg_is_terminal_str
    cbz x0, 3f
    ldr x9, [x19, #I_CLOSED_AT]
    cbnz x9, 4f
    ldp x9, x10, [x19, #I_UPDATED_AT]
    stp x9, x10, [x19, #I_CLOSED_AT]
    b 4f
3:  stp xzr, xzr, [x19, #I_CLOSED_AT]
4:  // Dependencies: created_by defaults to "import", metadata to "{}", thread_id to ""
    ldr x20, [x19, #I_DEPS]
    ldr w21, [x19, #I_NDEPS]
5:  cbz w21, 6f
    ldr x9, [x20, #D_CREATED_BY]
    cbnz x9, 51f
    ADDR x9, mg_s_import
    mov x10, #6
    stp x9, x10, [x20, #D_CREATED_BY]
51: ldr x9, [x20, #D_METADATA]
    cbnz x9, 52f
    ADDR x9, mg_s_empty_obj
    mov x10, #2
    stp x9, x10, [x20, #D_METADATA]
52: ldr x9, [x20, #D_THREAD]
    cbnz x9, 53f
    ADDR x9, mg_s_dot               // non-NULL pointer with len 0 -> Some("")
    stp x9, xzr, [x20, #D_THREAD]
53: add x20, x20, #DEP_SIZE
    sub w21, w21, #1
    b 5b
6:  // Compute DB content_hash
    mov x0, x19
    add x1, x19, #MR_CHASH
    bl mg_content_hash
    ldr x9, [x19, #MR_FLAGS]
    orr x9, x9, #MF_FROM_DB
    str x9, [x19, #MR_FLAGS]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- SQLite DB hydration callbacks ----
// HYD_CTX (160 bytes) for mg_hydrate_db
#define HC_DB       0
#define HC_LEFT     8       // M_VEC * of M_REC *
#define HC_EPH      16      // M_VEC * of STR
#define HC_LBLS     24      // M_VEC of M_KV (issue_id, label)
#define HC_DEPS     48      // M_VEC of DEP
#define HC_CMTS     72      // M_VEC of COMMENT
#define HC_MC       96      // M_CTX *
#define HC_KEEPS    104     // 1: an ephemeral row that can't be read stays, marked
#define HC_SIZE     112

// mg_hyd_dv_str(x0=const DB_VAL *v, x1=STR *dst): if TEXT, dup into dst
.p2align 2
mg_hyd_dv_str:
    ldr x9, [x0, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    mov x2, x1
    ldp x0, x1, [x0, #DV_PTR]
    b mg_str_dup
1:  ret

// mg_hyd_dv_date(x0=const DB_VAL *v, x1=STR *str_dst, x2=DATE *dt_dst_opt) -> 0 ok or NOT_MINE
.p2align 2
mg_hyd_dv_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: DATE tmp, [sp, #48]: the DB_VAL
    mov x19, x1
    mov x20, x2
    str x0, [sp, #48]
    cmp x2, #0                      // those two have to be there
    cset x1, ne
    bl SYM(row_date_usual)
    cbnz x0, 9f
    ldr x0, [sp, #48]
    ldr x9, [x0, #DV_TYPE]
    cbz x9, 8f
    ldp x0, x1, [x0, #DV_PTR]
    add x2, sp, #32
    bl mg_db_date_read
    cbnz x0, 9f
    cbz x20, 1f
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20]
1:  add x0, sp, #32
    mov x1, x19
    bl mg_fmt_rfc_z
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_hyd_date_in(x0, x1, x2 as mg_hyd_dv_date, x3 = its M_REC *, x4 = 1: an ephemeral one may have a date that can't be read) -> 0 or NOT_MINE
.p2align 2
mg_hyd_date_in:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x2, x3, [sp, #16]
    str x4, [sp, #32]
    bl mg_hyd_dv_date
    cbz x0, 9f
    ldr x9, [sp, #32]
    cbz x9, 9f
    ldp x2, x3, [sp, #16]
    ldr w9, [x3, #I_BITS]
    mov w10, #IB_WISP
    tst w9, w10
    b.eq 9f
    mov x9, #1
    str x9, [x3, #MR_UNREAD]
    mov x0, #0
    cbz x2, 9f
    str xzr, [x2]
    str wzr, [x2, #8]
9:  ldp x29, x30, [sp], #48
    ret

.p2align 2
mg_hyd_issue_cb:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: ncols, [sp, #56..71]: DATE tmp, [sp, #80..1015]: DB_VAL[39]
    mov x19, x0                     // const DB_ROW *
    mov x20, x1                     // HYD_CTX *
    add x0, sp, #80
    mov x1, #(ISSUE_COLS * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #80
    mov x2, #ISSUE_COLS
    add x3, sp, #48
    bl SYM(record_decode)
    cbnz x0, 9f
    // Check col 0 (id) text and col 33 (ephemeral)
    ldr x9, [sp, #(80 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [x20, #HC_EPH]
    cbz x9, 3f                      // HC_EPH == 0 -> include ephemeral rows too!
    ldr x9, [sp, #(80 + 33 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x9, [sp, #(80 + 33 * DV_SIZE + DV_INT)]
    cbnz x9, 2f
1:  ldp x0, x1, [sp, #(80 + DV_PTR)]
    bl mg_has_wisp
    cbz x0, 3f
2:  // Ephemeral issue: record ID in HC_EPH and skip from left_recs
    ldr x0, [x20, #HC_EPH]
    mov x1, #16
    bl mg_vec_push
    mov x21, x0
    ldp x0, x1, [sp, #(80 + DV_PTR)]
    mov x2, x21
    bl mg_str_dup
    ldr x9, [x20, #HC_MC]           // the merge's own rows: two issues can't have the same external_ref
    add x10, x9, #MC_EPH_IDS
    ldr x11, [x20, #HC_EPH]
    cmp x10, x11
    b.ne 21f
    ldr x10, [sp, #(80 + 21 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 21f
    add x0, x9, #MC_EPH_REFS
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x21]
    stp x9, x10, [x0, #MKV_K]
    add x2, x0, #MKV_V
    ldr x0, [sp, #(80 + 21 * DV_SIZE + DV_PTR)]
    ldr x1, [sp, #(80 + 21 * DV_SIZE + DV_PTR + 8)]
    bl mg_str_dup
21: mov x0, #0
    b 10f
3:  mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // M_REC *
    ldr x9, [sp, #(80 + 33 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 300f
    ldr x9, [sp, #(80 + 33 * DV_SIZE + DV_INT)]
    cbz x9, 300f
    mov w10, #IB_WISP
    str w10, [x21, #I_BITS]
300: ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #I_ROWID]
    // Direct 39-column decode (handles tombstones with closed_at=NULL, space timestamps, etc.)
    // col 0: id, col 1: content_hash, col 2..7: title..status
    add x0, sp, #(80 + 0 * DV_SIZE)
    add x1, x21, #I_ID
    bl mg_hyd_dv_str
    ldr x9, [sp, #(80 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 301f
    ldp x0, x1, [sp, #(80 + 1 * DV_SIZE + DV_PTR)]
    add x2, x21, #MR_CHASH
    bl mg_str_dup
301: add x0, sp, #(80 + 2 * DV_SIZE)
    add x1, x21, #I_TITLE
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 3 * DV_SIZE)
    add x1, x21, #I_DESCRIPTION
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 4 * DV_SIZE)
    add x1, x21, #I_DESIGN
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 5 * DV_SIZE)
    add x1, x21, #I_ACCEPTANCE
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 6 * DV_SIZE)
    add x1, x21, #I_NOTES
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 7 * DV_SIZE)
    add x1, x21, #I_STATUS
    bl mg_hyd_dv_str
    // col 8: priority
    ldr x9, [sp, #(80 + 8 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(80 + 8 * DV_SIZE + DV_INT)]
    str w9, [x21, #I_PRIORITY]
    // col 9: issue_type, col 10: assignee, col 11: owner
    add x0, sp, #(80 + 9 * DV_SIZE)
    add x1, x21, #I_TYPE
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 10 * DV_SIZE)
    add x1, x21, #I_ASSIGNEE
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 11 * DV_SIZE)
    add x1, x21, #I_OWNER
    bl mg_hyd_dv_str
    // col 12: estimated_minutes
    ldr x9, [sp, #(80 + 12 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 302f
    ldr x9, [sp, #(80 + 12 * DV_SIZE + DV_INT)]
    str x9, [x21, #I_MINUTES]
    ldr w10, [x21, #I_BITS]
    orr w10, w10, #IB_MINUTES
    str w10, [x21, #I_BITS]
302: // col 13: created_at (required), col 14: created_by
    add x0, sp, #(80 + 13 * DV_SIZE)
    add x1, x21, #I_CREATED_AT
    add x2, sp, #56
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    ldr x9, [sp, #56]
    ldr w10, [sp, #64]
    str x9, [x21, #I_CREATED_SEC]
    str w10, [x21, #I_CREATED_NS]
    add x0, sp, #(80 + 14 * DV_SIZE)
    add x1, x21, #I_CREATED_BY
    bl mg_hyd_dv_str
    // col 15: updated_at (required)
    add x0, sp, #(80 + 15 * DV_SIZE)
    add x1, x21, #I_UPDATED_AT
    add x2, sp, #56
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    ldr x9, [sp, #56]
    ldr w10, [sp, #64]
    str x9, [x21, #I_UPDATED_SEC]
    str w10, [x21, #I_UPDATED_NS]
    // col 16..27
    add x0, sp, #(80 + 16 * DV_SIZE)
    add x1, x21, #I_CLOSED_AT
    mov x2, #0
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    add x0, sp, #(80 + 17 * DV_SIZE)
    add x1, x21, #I_CLOSE_REASON
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 18 * DV_SIZE)
    add x1, x21, #I_CLOSED_BY_SESSION
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 19 * DV_SIZE)
    add x1, x21, #I_DUE_AT
    mov x2, #0
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    add x0, sp, #(80 + 20 * DV_SIZE)
    add x1, x21, #I_DEFER_UNTIL
    mov x2, #0
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    add x0, sp, #(80 + 21 * DV_SIZE)
    add x1, x21, #I_EXTERNAL_REF
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 22 * DV_SIZE)
    add x1, x21, #I_SOURCE_SYSTEM
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 23 * DV_SIZE)
    add x1, x21, #I_SOURCE_REPO
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 24 * DV_SIZE)
    add x1, x21, #I_DELETED_AT
    mov x2, #0
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    add x0, sp, #(80 + 25 * DV_SIZE)
    add x1, x21, #I_DELETED_BY
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 26 * DV_SIZE)
    add x1, x21, #I_DELETE_REASON
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 27 * DV_SIZE)
    add x1, x21, #I_ORIGINAL_TYPE
    bl mg_hyd_dv_str
    // col 28: compaction_level
    ldr x9, [sp, #(80 + 28 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 303f
    ldr x9, [sp, #(80 + 28 * DV_SIZE + DV_INT)]
    str x9, [x21, #I_COMPACTION]
    mov x9, #1
    str x9, [x21, #MR_COMP_SET]
303: // col 29: compacted_at, col 30: compacted_at_commit
    add x0, sp, #(80 + 29 * DV_SIZE)
    add x1, x21, #I_COMPACTED_AT
    mov x2, #0
    mov x3, x21
    ldr x4, [x20, #HC_KEEPS]
    bl mg_hyd_date_in
    cbnz x0, 9f
    add x0, sp, #(80 + 30 * DV_SIZE)
    add x1, x21, #I_COMPACTED_AT_COMMIT
    bl mg_hyd_dv_str
    // col 31: original_size
    ldr x9, [sp, #(80 + 31 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 304f
    ldr x9, [sp, #(80 + 31 * DV_SIZE + DV_INT)]
    str x9, [x21, #I_ORIGINAL_SIZE]
    mov x9, #1
    str x9, [x21, #MR_ORIG_SIZE_SET]
304: // col 32: sender, col 34: pinned, col 35: is_template, col 36: source_repo_path, col 37: agent_context, col 38: prerequisites
    add x0, sp, #(80 + 32 * DV_SIZE)
    add x1, x21, #I_SENDER
    bl mg_hyd_dv_str
    ldr x9, [sp, #(80 + 34 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 305f
    ldr x9, [sp, #(80 + 34 * DV_SIZE + DV_INT)]
    cbz x9, 305f
    ldr w10, [x21, #I_BITS]
    orr w10, w10, #IB_PINNED
    str w10, [x21, #I_BITS]
305: ldr x9, [sp, #(80 + 35 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 306f
    ldr x9, [sp, #(80 + 35 * DV_SIZE + DV_INT)]
    cbz x9, 306f
    ldr w10, [x21, #I_BITS]
    orr w10, w10, #IB_TEMPLATE
    str w10, [x21, #I_BITS]
306: add x0, sp, #(80 + 36 * DV_SIZE)
    add x1, x21, #I_SOURCE_REPO_PATH
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 37 * DV_SIZE)
    add x1, x21, #I_AGENT_CONTEXT
    bl mg_hyd_dv_str
    add x0, sp, #(80 + 38 * DV_SIZE)
    add x1, x21, #I_PREREQUISITES
    bl mg_hyd_dv_str
    // Set IB_TERMINAL if status is closed or tombstone
    mov x0, x21
    bl mg_is_closed
    cbnz x0, 307f
    mov x0, x21
    bl mg_is_tombstone
    cbz x0, 308f
307: ldr w10, [x21, #I_BITS]
    orr w10, w10, #IB_TERMINAL
    str w10, [x21, #I_BITS]
308: // Clear "" -> None on optional text fields (matching br's row_to_issue)
    mov x0, x21
    bl mg_clear_empty_fields
    mov x9, #MF_FROM_DB
    str x9, [x21, #MR_FLAGS]
    ldr x0, [x20, #HC_LEFT]
    mov x1, #8
    bl mg_vec_push
    str x21, [x0]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

.p2align 2
mg_hyd_label_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x1                     // HYD_CTX *
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, x19, #HC_LBLS
    mov x1, #MKV_SIZE
    bl mg_vec_push
    mov x20, x0
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    add x2, x20, #MKV_K
    bl mg_str_dup
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MKV_V
    bl mg_str_dup
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

.p2align 2
mg_hyd_dep_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..215]: DB_VAL[7] (168), [sp, #224..239]: DATE
    mov x19, x0                     // const DB_ROW *
    mov x20, x1                     // HYD_CTX *
    add x0, sp, #48
    mov x1, #(7 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // cols 0..3 must be TEXT
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(48 + 3 * DV_SIZE)
    mov x1, #1
    bl SYM(row_date_usual)
    cbnz x0, 9f
    add x0, x20, #HC_DEPS
    mov x1, #DEP_SIZE
    bl mg_vec_push
    mov x21, x0                     // DEP *
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_ISSUE_ID
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_TARGET
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_TYPE
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    add x2, sp, #224
    bl mg_db_date_read
    cbnz x0, 9f
    ldr x9, [sp, #224]
    ldr w10, [sp, #232]
    str x9, [x21, #D_CREATED_SEC]
    str w10, [x21, #D_CREATED_NS]
    add x0, sp, #224
    add x1, x21, #D_CREATED_AT
    bl mg_fmt_rfc_z
    // col 4: created_by (TEXT -> Some, NULL -> None)
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_CREATED_BY
    bl mg_str_dup
1:  // col 5: metadata (TEXT -> Some, NULL -> None)
    ldr x9, [sp, #(48 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x0, x1, [sp, #(48 + 5 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_METADATA
    bl mg_str_dup
2:  // col 6: thread_id (TEXT -> Some, NULL -> None)
    ldr x9, [sp, #(48 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [sp, #(48 + 6 * DV_SIZE + DV_PTR)]
    add x2, x21, #D_THREAD
    bl mg_str_dup
3:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

.p2align 2
mg_hyd_cmt_cb:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120), [sp, #176..191]: DATE
    mov x19, x0                     // const DB_ROW *
    mov x20, x1                     // HYD_CTX *
    add x0, sp, #48
    mov x1, #(5 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(48 + 4 * DV_SIZE)
    mov x1, #1
    bl SYM(row_date_usual)
    cbnz x0, 9f
    add x0, x20, #HC_CMTS
    mov x1, #COMMENT_SIZE
    bl mg_vec_push
    mov x21, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #C_NUMBER]
    str x9, [x21, #C_GIVEN]
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    add x2, x21, #C_ISSUE_ID
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    add x2, x21, #C_AUTHOR
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    add x2, x21, #C_TEXT
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    add x2, sp, #176
    bl mg_db_date_read
    cbnz x0, 9f
    ldr x9, [sp, #176]
    ldr w10, [sp, #184]
    str x9, [x21, #C_ORDER]
    str w10, [x21, #(C_ORDER + 8)]
    add x0, sp, #176
    add x1, x21, #C_CREATED_AT
    bl mg_fmt_rfc_z
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

.p2align 2
mg_hyd_close_cb:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..239]: DB_VAL[8] (192)
    mov x19, x0
    mov x20, x1                     // HYD_CTX *
    add x0, sp, #48
    mov x1, #(8 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #8
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // col 4: bypassed_policy == 1?
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 8f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x0, [x20, #HC_LEFT]
    add x1, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    bl mg_find_rec
    cbz x0, 8f
    mov x21, x0
    mov x9, #1
    str x9, [x21, #MR_BYPASS]
    ldr x9, [sp, #(48 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [sp, #(48 + 5 * DV_SIZE + DV_PTR)]
    cbz x1, 1f
    add x2, x21, #MR_BY_REASON
    bl mg_str_dup
1:  ldr x9, [sp, #(48 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(48 + 6 * DV_SIZE + DV_PTR)]
    cbz x1, 8f
    add x2, x21, #MR_BY_GATES
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

.p2align 2
mg_hyd_meta_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x0
    mov x20, x1                     // M_CTX *
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    // Check last_import_time
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_last_imp
    mov x3, #mg_mk_last_imp_len
    bl mg_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MC_LAST_IMP
    bl mg_str_dup
    b 8f
1:  // Check sync_merge_pending_v1
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp1
    mov x3, #mg_mk_mp1_len
    bl mg_str_eq
    cbz x0, 2f
    ldr x9, [x20, #MC_MP_V1_CNT]
    cbnz x9, 15f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 15f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MC_MP_V1_VAL
    bl mg_str_dup
15: ldr x9, [x20, #MC_MP_V1_CNT]
    add x9, x9, #1
    str x9, [x20, #MC_MP_V1_CNT]
    b 8f
2:  // Check sync_merge_pending_v2
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp2
    mov x3, #mg_mk_mp2_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [x20, #MC_MP_V2_CNT]
    cbnz x9, 25f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 25f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MC_MP_V2_VAL
    bl mg_str_dup
25: ldr x9, [x20, #MC_MP_V2_CNT]
    add x9, x9, #1
    str x9, [x20, #MC_MP_V2_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

RODATA
.p2align 3
// a kind of rows: bytes of a row, where its issue's id is, where what the issue gets begins, its bytes, and where the issue has the address and count
mg_join_labels: .quad MKV_SIZE, MKV_K, MKV_V, 16, I_LABELS, I_NLABELS
mg_join_deps:   .quad DEP_SIZE, D_ISSUE_ID, 0, DEP_SIZE, I_DEPS, I_NDEPS
mg_join_cmts:   .quad COMMENT_SIZE, C_ISSUE_ID, 0, COMMENT_SIZE, I_COMMENTS, I_NCOMMENTS
TEXT

// mg_join(x0=const M_VEC *recs, x1=const M_VEC *rows, x2=their kind): each record gets its rows, in their order
//   x19 the records  x20 a row  x21 rows left  x22 the kind  x23 the rows' issues  x24 its next  x25 x26 the record, its count
.p2align 2
mg_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x22, x2
    ldp x20, x21, [x1, #MV_P]
    cbz x21, 9f
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, x0
    mov x25, x20
    mov x26, x21
1:  mov x0, x19                     // whose is it, and how many has each?
    ldr x9, [x22, #8]
    add x1, x25, x9
    bl mg_find_rec
    str x0, [x24], #8
    cbz x0, 2f                      // of an issue that isn't merged
    ldr x9, [x22, #40]
    ldr w10, [x0, x9]
    add w10, w10, #1
    str w10, [x0, x9]
2:  ldr x9, [x22, #0]
    add x25, x25, x9
    subs x26, x26, #1
    b.ne 1b
    mov x24, x23
3:  ldr x25, [x24], #8
    cbz x25, 5f
    ldr x9, [x22, #32]
    ldr x0, [x25, x9]
    ldr x10, [x22, #40]
    cbnz x0, 4f
    ldr w26, [x25, x10]             // its first row: room for all, and the count begins again
    str wzr, [x25, x10]
    ldr x11, [x22, #24]
    mul x0, x26, x11
    bl SYM(arena_alloc)
    ldr x9, [x22, #32]
    str x0, [x25, x9]
    ldr x10, [x22, #40]
4:  ldr w11, [x25, x10]
    add w12, w11, #1
    str w12, [x25, x10]
    ldr x2, [x22, #24]
    madd x0, x11, x2, x0
    ldr x9, [x22, #16]
    add x1, x20, x9
    bl mg_memcpy
5:  ldr x9, [x22, #0]
    add x20, x20, x9
    subs x21, x21, #1
    b.ne 3b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_hydrate_db(x0=M_CTX *mc, x1=DB *db, x2=M_VEC *left_out, x3=M_VEC *eph_out) -> 0 or NOT_MINE
// x3 = 0: the ephemeral ones among the others. 1: the same, and one with a date that can't be read is there with MR_UNREAD: br reads it only if a line means it
.p2align 2
mg_hydrate_db:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..207]: HYD_CTX (112)
    // [sp, #208..231]: tmp M_VEC (24)
    mov x19, x0                     // mc
    mov x20, x1                     // db
    mov x21, x2                     // left_out
    mov x22, x3                     // eph_out
    add x23, sp, #96
    mov x0, x23
    mov x1, #HC_SIZE
    bl mg_memzero
    str x20, [x23, #HC_DB]
    str x21, [x23, #HC_LEFT]
    cmp x22, #1
    b.ne 01f
    str x22, [x23, #HC_KEEPS]
    mov x22, #0
01: str x22, [x23, #HC_EPH]
    str x19, [x23, #HC_MC]

    // 1. Walk issues
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_ISSUES]
    ADDR x2, mg_hyd_issue_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, 9f

    // 2. Walk labels, dependencies, comments, close_metadata
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_LABELS]
    ADDR x2, mg_hyd_label_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_DEPS]
    ADDR x2, mg_hyd_dep_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_COMMENTS]
    ADDR x2, mg_hyd_cmt_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w1, [x20, #DB_ROOT_CLOSE_META]
    cbz w1, 1f
    mov x0, x20
    ADDR x2, mg_hyd_close_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, 9f

1:  // 3. Attach labels, deps, comments to each M_REC in left_out
    mov x0, x21
    add x1, x23, #HC_LBLS
    ADDR x2, mg_join_labels
    bl mg_join
    mov x0, x21
    add x1, x23, #HC_DEPS
    ADDR x2, mg_join_deps
    bl mg_join
    mov x0, x21
    add x1, x23, #HC_CMTS
    ADDR x2, mg_join_cmts
    bl mg_join
    ldp x24, x25, [x21, #MV_P]
    mov x26, #0
2:  cmp x26, x25
    b.hs 7f
    ldr x9, [x24, x26, lsl #3]
    add x26, x26, #1
    ldr x0, [x9, #I_LABELS]
    ldr w1, [x9, #I_NLABELS]
    cmp w1, #2
    b.lo 2b
    bl mg_strs_sort
    b 2b

7:  mov x0, x21
    bl mg_sort_recs
    mov x0, #0
    ldr x9, [x23, #HC_KEEPS]        // that one looks itself at which dates `br` reads
    cbnz x9, 10f
    bl SYM(unread_given)            // nobody may go on with a stand-in for a date
    cbnz x0, 9f
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ============================================================================
// SECTION 3: ID Collision Resolution (CounterpartIndex, CollisionGroups, rekey)
// ============================================================================

// mg_base36_hash(x0=seed_p, x1=seed_n, x2=length, x3=STR *out):
// Takes first 8 bytes of SHA-256(seed) as big-endian u64, base36-encodes, zero-pads/truncates to last `length` chars.
.p2align 2
mg_base36_hash:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: sha256[32], [sp, #80..127]: base36 digits reversed
    mov x19, x2                     // length
    mov x20, x3                     // STR *out
    add x2, sp, #48
    bl SYM(sha256)
    // Read big-endian u64 from [sp, #48..55]
    mov x9, #0
    mov x10, #0
1:  ldrb w11, [sp, #48]
    add x12, sp, #48
    ldrb w11, [x12, x10]
    lsl x9, x9, #8
    orr x9, x9, x11
    add x10, x10, #1
    cmp x10, #8
    b.lo 1b
    // Base36 encode into [sp, #80..127] from the right
    add x21, sp, #128
    ADDR x22, mg_b36_alpha
    mov x10, #36
    cbnz x9, 2f
    sub x21, x21, #1
    mov w11, #'0'
    strb w11, [x21]
    b 3f
2:  cbz x9, 3f
    udiv x11, x9, x10
    msub x12, x11, x10, x9
    ldrb w13, [x22, x12]
    sub x21, x21, #1
    strb w13, [x21]
    mov x9, x11
    b 2b
3:  add x9, sp, #128
    sub x22, x9, x21                // enc_len
    add x0, x19, #1
    bl SYM(arena_alloc)
    stp x0, x19, [x20]
    cmp x22, x19
    b.hs 5f
    // Pad with '0' on the left
    sub x9, x19, x22
    mov w10, #'0'
4:  strb w10, [x0], #1
    sub x9, x9, #1
    cbnz x9, 4b
    mov x1, x21
    mov x2, x22
    bl mg_memcpy
    strb wzr, [x0]
    b 9f
5:  // Take last `length` chars
    sub x9, x22, x19
    add x1, x21, x9
    mov x2, x19
    bl mg_memcpy
    strb wzr, [x0]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// mg_append_seed_part(x0=M_BUF *b, x1=p, x2=n): appends "<n>:<bytes>"
.p2align 2
mg_append_seed_part:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: STR digits
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    add x1, sp, #48
    bl mg_u64_to_str
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl mg_buf_append
    mov x0, x19
    mov x1, #':'
    bl mg_buf_byte
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mg_buf_append
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_mint_relocated_id(x0=const STR *orig_id, x1=const M_REC *rep, x2=const M_VEC *taken_ids, x3=STR *out) -> 0 ok, -1 fail
.p2align 2
mg_mint_relocated_id:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_BUF seed (24)
    // [sp, #120..135]: STR ts_nanos
    // [sp, #136..151]: STR cand / tmp
    // [sp, #152..167]: STR hash_part / nonce_str
    mov x19, x0                     // orig_id STR*
    mov x20, x1                     // rep M_REC*
    mov x21, x2                     // taken M_VEC*
    mov x22, x3                     // out STR*

    // Find last '-' in orig_id
    ldp x23, x24, [x19]             // p, n
    mov x25, x24
1:  cbz x25, .Lmri_fail
    sub x25, x25, #1
    ldrb w9, [x23, x25]
    cmp w9, #'-'
    b.ne 1b
    // x25 = index of last '-'
    // Check if orig_id contains '.' (child hierarchical ID like "a-1.1")
    mov x26, x24
2:  cbz x26, 3f
    sub x26, x26, #1
    ldrb w9, [x23, x26]
    cmp w9, #'.'
    b.eq .Lmri_child
    b 2b

.Lmri_child:
    // parent_dot = orig_id[0..x26+1] (includes '.')
    add x27, x26, #1                // child_prefix len
    mov x28, #0                     // highest child number
    ldp x9, x10, [x21, #MV_P]
    mov x11, #0
21: cmp x11, x10
    b.hs 25f
    add x12, x9, x11, lsl #4
    ldp x13, x14, [x12]
    cmp x14, x27
    b.ls 24f
    // Check prefix match
    mov x15, #0
22: ldrb w0, [x13, x15]
    ldrb w1, [x23, x15]
    cmp w0, w1
    b.ne 24f
    add x15, x15, #1
    cmp x15, x27
    b.lo 22b
    // Parse decimal digits until '.' or end
    mov x0, #0
    mov x1, #0                      // saw_digit
23: cmp x15, x14
    b.hs 235f
    ldrb w2, [x13, x15]
    cmp w2, #'.'
    b.eq 235f
    sub w2, w2, #'0'
    cmp w2, #10
    b.hs 24f
    mov x1, #1
    mov x3, #10
    madd x0, x0, x3, x2
    add x15, x15, #1
    b 23b
235: cbz x1, 24f
    cmp x0, x28
    csel x28, x0, x28, hi
24: add x11, x11, #1
    b 21b
25: // Try num = highest + 1 upwards until !taken
    add x28, x28, #1
26: mov x0, x28
    add x1, sp, #152
    bl mg_u64_to_str
    ldr x9, [sp, #160]
    add x0, x27, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x23
    mov x2, x27
    bl mg_memcpy
    ldp x1, x2, [sp, #152]
    bl mg_memcpy
    strb wzr, [x0]
    sub x9, x0, x26
    stp x26, x9, [sp, #136]
    mov x0, x21
    add x1, sp, #136
    bl mg_strvec_has
    cbz x0, 27f
    add x28, x28, #1
    b 26b
27: ldp x9, x10, [sp, #136]
    stp x9, x10, [x22]
    mov x0, #0
    b .Lmri_ret

3:  // Top-level hash ID: prefix = orig_id[0..x25], rest_len = n - x25 - 1, length = max(rest_len, 3)
    sub x26, x24, x25
    sub x26, x26, #1
    cmp x26, #3
    mov x9, #3
    csel x26, x9, x26, lo           // hash length
    // ts_nanos = created_sec * 1_000_000_000 + created_ns
    ldr x0, [x20, #I_CREATED_SEC]
    movz x9, #0xca00
    movk x9, #0x3b9a, lsl #16
    mul x0, x0, x9
    ldr w10, [x20, #I_CREATED_NS]
    add x0, x0, x10
    add x1, sp, #120
    bl mg_i64_to_str

    mov x27, #0                     // nonce 0..9999
31: mov x9, #10000
    cmp x27, x9
    b.hs .Lmri_fail
    mov x0, x27
    add x1, sp, #152
    bl mg_u64_to_str
    add x28, sp, #96
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ldp x1, x2, [x20, #I_TITLE]
    bl mg_append_seed_part
    mov x0, x28
    ldp x1, x2, [x20, #I_DESCRIPTION]
    bl mg_append_seed_part
    mov x0, x28
    ldp x1, x2, [x20, #I_CREATED_BY]
    bl mg_append_seed_part
    mov x0, x28
    ldp x1, x2, [sp, #120]
    bl mg_append_seed_part
    mov x0, x28
    ldp x1, x2, [sp, #152]
    bl mg_append_seed_part
    ldp x0, x1, [x28, #MB_P]
    mov x2, x26
    add x3, sp, #152
    bl mg_base36_hash
    // Build cand = prefix + "-" + hash
    add x0, x25, x26
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x23
    mov x2, x25
    bl mg_memcpy
    mov w9, #'-'
    strb w9, [x0], #1
    ldp x1, x2, [sp, #152]
    bl mg_memcpy
    strb wzr, [x0]
    sub x9, x0, x28
    stp x28, x9, [sp, #136]
    mov x0, x21
    add x1, sp, #136
    bl mg_strvec_has
    cbz x0, 32f
    add x27, x27, #1
    b 31b
32: ldp x9, x10, [sp, #136]
    stp x9, x10, [x22]
    mov x0, #0
    b .Lmri_ret

.Lmri_fail:
    mov x0, #-1
.Lmri_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// mg_same_id_key(x0=const M_REC *a, x1=const M_REC *b) -> 1 if same (created_sec, created_ns, created_by_nonempty)
.p2align 2
mg_same_id_key:
    ldr x9, [x0, #I_CREATED_SEC]
    ldr x10, [x1, #I_CREATED_SEC]
    cmp x9, x10
    b.ne 9f
    ldr w9, [x0, #I_CREATED_NS]
    ldr w10, [x1, #I_CREATED_NS]
    cmp w9, w10
    b.ne 9f
    ldp x2, x3, [x1, #I_CREATED_BY]
    ldp x0, x1, [x0, #I_CREATED_BY]
    // Treat empty string and NULL identically
    cbnz x1, 1f
    mov x0, #0
1:  cbnz x3, 2f
    mov x2, #0
2:  cbnz x0, 3f
    cmp x2, #0
    cset x0, eq
    ret
3:  cbz x2, 9f
    b mg_str_eq
9:  mov x0, #0
    ret

// mg_is_unpaired(x0=const M_REC *rec, x1=const M_VEC *other_map) -> 1 if unpaired, 0 if paired on same id & created_at
.p2align 2
mg_is_unpaired:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    mov x1, x19
    bl mg_find_rec
    cbz x0, 8f
    ldr x9, [x0, #I_CREATED_SEC]
    ldr x10, [x19, #I_CREATED_SEC]
    cmp x9, x10
    b.ne 8f
    ldr w9, [x0, #I_CREATED_NS]
    ldr w10, [x19, #I_CREATED_NS]
    cmp w9, w10
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_find_counterpart(x0=const M_REC *issue, x1=const M_VEC *own_map, x2=const M_VEC *other_map) -> x0 = M_REC * or 0
.p2align 2
mg_find_counterpart:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // issue
    mov x20, x1                     // own_map
    mov x21, x2                     // other_map
    // 1. Direct twin on same ID and created_at?
    mov x0, x21
    mov x1, x19
    bl mg_find_rec
    cbz x0, 1f
    ldr x9, [x0, #I_CREATED_SEC]
    ldr x10, [x19, #I_CREATED_SEC]
    cmp x9, x10
    b.ne 1f
    ldr w9, [x0, #I_CREATED_NS]
    ldr w10, [x19, #I_CREATED_NS]
    cmp w9, w10
    b.eq 9f
1:  // 2. Unique unpaired match in other_map with same (created_at, created_by, title), and unique in own_map!
    mov x22, #0                     // found ptr
    mov x23, #0                     // other match count
    ldp x24, x25, [x21, #MV_P]
    mov x26, #0
2:  cmp x26, x25
    b.hs 3f
    ldr x0, [x24, x26, lsl #3]
    mov x1, x20
    bl mg_is_unpaired
    cbz x0, 25f
    ldr x0, [x24, x26, lsl #3]
    mov x1, x19
    bl mg_same_id_key
    cbz x0, 25f
    ldr x0, [x24, x26, lsl #3]
    add x0, x0, #I_TITLE
    add x1, x19, #I_TITLE
    bl mg_str_eq_s
    cbz x0, 25f
    ldr x22, [x24, x26, lsl #3]
    add x23, x23, #1
25: add x26, x26, #1
    b 2b
3:  cmp x23, #1
    b.ne 8f
    // Count unpaired matches in own_map
    mov x23, #0
    ldp x24, x25, [x20, #MV_P]
    mov x26, #0
4:  cmp x26, x25
    b.hs 5f
    ldr x0, [x24, x26, lsl #3]
    mov x1, x21
    bl mg_is_unpaired
    cbz x0, 45f
    ldr x0, [x24, x26, lsl #3]
    mov x1, x19
    bl mg_same_id_key
    cbz x0, 45f
    ldr x0, [x24, x26, lsl #3]
    add x0, x0, #I_TITLE
    add x1, x19, #I_TITLE
    bl mg_str_eq_s
    cbz x0, 45f
    add x23, x23, #1
45: add x26, x26, #1
    b 4b
5:  cmp x23, #1
    b.ne 8f
    mov x0, x22
    b 9f
8:  mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_group_created(x0=const M_COLL_GRP *g, x1=sec_out, x2=ns_out)
.p2align 2
mg_group_created:
    ldr x9, [x0, #MCG_LOCAL]
    ldr x10, [x0, #MCG_EXT]
    cbz x9, 1f
    cbz x10, 2f
    ldr x11, [x9, #I_CREATED_SEC]
    ldr w12, [x9, #I_CREATED_NS]
    ldr x13, [x10, #I_CREATED_SEC]
    ldr w14, [x10, #I_CREATED_NS]
    cmp x11, x13
    b.lt 3f
    b.gt 4f
    cmp w12, w14
    b.ls 3f
4:  str x13, [x1]
    str w14, [x2]
    ret
3:  str x11, [x1]
    str w12, [x2]
    ret
2:  ldr x11, [x9, #I_CREATED_SEC]
    ldr w12, [x9, #I_CREATED_NS]
    str x11, [x1]
    str w12, [x2]
    ret
1:  cbz x10, 5f
    ldr x11, [x10, #I_CREATED_SEC]
    ldr w12, [x10, #I_CREATED_NS]
    str x11, [x1]
    str w12, [x2]
    ret
5:  str xzr, [x1]
    str wzr, [x2]
    ret

// mg_group_claims(x0=const M_COLL_GRP *g, x1=STR out[2]) -> x0=count (1 or 2, sorted distinct)
.p2align 2
mg_group_claims:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #MCG_LOCAL]
    ldr x10, [x19, #MCG_EXT]
    cbz x9, 1f
    cbz x10, 2f
    // Both present: compare IDs
    mov x0, x9
    mov x1, x10
    bl mg_str_cmp
    ldr x9, [x19, #MCG_LOCAL]
    ldr x10, [x19, #MCG_EXT]
    cbz x0, 2f
    tbnz x0, #63, 3f
    // ext < local
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x20, #0]
    ldp x11, x12, [x9, #I_ID]
    stp x11, x12, [x20, #16]
    mov x0, #2
    b 9f
3:  ldp x11, x12, [x9, #I_ID]
    stp x11, x12, [x20, #0]
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x20, #16]
    mov x0, #2
    b 9f
2:  ldp x11, x12, [x9, #I_ID]
    stp x11, x12, [x20, #0]
    mov x0, #1
    b 9f
1:  cbz x10, 4f
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x20, #0]
    mov x0, #1
    b 9f
4:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_group_holds(x0=const M_COLL_GRP *g, x1=const STR *id) -> 1 or 0
.p2align 2
mg_group_holds:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #MCG_LOCAL]
    cbz x0, 1f
    mov x1, x20
    bl mg_str_eq_s
    cbnz x0, 9f
1:  ldr x0, [x19, #MCG_EXT]
    cbz x0, 8f
    mov x1, x20
    bl mg_str_eq_s
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_group_rep(x0=const M_COLL_GRP *g) -> x0 = const M_REC *
.p2align 2
mg_group_rep:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x19, [x0, #MCG_LOCAL]
    ldr x20, [x0, #MCG_EXT]
    cbz x19, 2f
    cbz x20, 1f
    add x0, x19, #I_TITLE
    add x1, x20, #I_TITLE
    bl mg_str_cmp
    cbnz x0, 3f
    add x0, x19, #I_DESCRIPTION
    add x1, x20, #I_DESCRIPTION
    bl mg_opt_str_cmp
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    bl mg_str_cmp
3:  cmp x0, #0
    csel x0, x20, x19, gt
    b 9f
1:  mov x0, x19
    b 9f
2:  mov x0, x20
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_group_cmp(x0=const M_COLL_GRP *a, x1=const M_COLL_GRP *b) -> <0, 0, >0
// Order by (created_at, claimed_ids lex)
.p2align 2
mg_group_cmp:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: sa, nsa, sb, nsb; [sp, #64..95]: ca[2]; [sp, #96..127]: cb[2]
    mov x19, x0
    mov x20, x1
    mov x0, x19
    add x1, sp, #48
    add x2, sp, #56
    bl mg_group_created
    mov x0, x20
    add x1, sp, #128
    add x2, sp, #136
    bl mg_group_created
    ldr x0, [sp, #48]
    ldr w1, [sp, #56]
    ldr x2, [sp, #128]
    ldr w3, [sp, #136]
    bl mg_date_cmp
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #64
    bl mg_group_claims
    mov x21, x0
    mov x0, x20
    add x1, sp, #96
    bl mg_group_claims
    mov x22, x0
    cmp x21, #0
    b.eq 5f
    cmp x22, #0
    b.eq 5f
    add x0, sp, #64
    add x1, sp, #96
    bl mg_str_cmp
    cbnz x0, 9f
    cmp x21, #2
    b.lo 5f
    cmp x22, #2
    b.lo 5f
    add x0, sp, #80
    add x1, sp, #112
    bl mg_str_cmp
    cbnz x0, 9f
5:  cmp x21, x22
    b.lt 6f
    b.gt 7f
    mov x0, #0
    b 9f
6:  mov x0, #-1
    b 9f
7:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// mg_rekey_map(x0=M_VEC *map of M_REC *, x1=const M_VEC *renames of M_KV, x2=const M_VEC *drops of STR)
.p2align 2
mg_rekey_map:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // map
    mov x20, x1                     // renames
    mov x21, x2                     // drops
    ldr x9, [x20, #MV_N]
    ldr x10, [x21, #MV_N]
    orr x9, x9, x10
    cbz x9, 9f
    // Build fresh vector of cloned & rekeyed M_REC *
    mov x0, #MV_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // new_map
    ldp x23, x24, [x19, #MV_P]
    mov x25, #0
1:  cmp x25, x24
    b.hs 7f
    ldr x26, [x23, x25, lsl #3]     // orig M_REC *
    mov x0, x21
    mov x1, x26
    bl mg_strvec_has
    cbnz x0, 6f                     // dropped!
    mov x0, x26
    bl mg_clone_rec
    mov x26, x0
    mov x27, #0                     // dirty = 0
    // Rename issue.id?
    mov x0, x20
    mov x1, x26
    bl mg_kv_find
    cbz x0, 2f
    ldp x9, x10, [x26, #I_ID]
    str x9, [x26, #MR_ORIG_ID]
    str x10, [x26, #(MR_ORIG_ID + 8)]
    ldp x9, x10, [x0, #MKV_V]
    stp x9, x10, [x26, #I_ID]
    mov x27, #1
2:  // Rename deps (depends_on_id & issue_id)
    ldr x9, [x26, #I_DEPS]
    ldr w10, [x26, #I_NDEPS]
    str x9, [sp, #96]
    str x10, [sp, #104]
3:  ldr x10, [sp, #104]
    cbz x10, 4f
    ldr x9, [sp, #96]
    mov x0, x20
    add x1, x9, #D_TARGET
    bl mg_kv_find
    cbz x0, 31f
    ldr x9, [sp, #96]
    ldp x11, x12, [x0, #MKV_V]
    stp x11, x12, [x9, #D_TARGET]
    mov x27, #1
31: ldr x9, [sp, #96]
    mov x0, x20
    add x1, x9, #D_ISSUE_ID
    bl mg_kv_find
    cbz x0, 32f
    ldr x9, [sp, #96]
    ldp x11, x12, [x0, #MKV_V]
    stp x11, x12, [x9, #D_ISSUE_ID]
    mov x27, #1
32: ldr x9, [sp, #96]
    ldr x10, [sp, #104]
    add x9, x9, #DEP_SIZE
    sub x10, x10, #1
    str x9, [sp, #96]
    str x10, [sp, #104]
    b 3b
4:  // Rename comments (issue_id)
    ldr x9, [x26, #I_COMMENTS]
    ldr w10, [x26, #I_NCOMMENTS]
    str x9, [sp, #96]
    str x10, [sp, #104]
5:  ldr x10, [sp, #104]
    cbz x10, 54f
    ldr x9, [sp, #96]
    mov x0, x20
    add x1, x9, #C_ISSUE_ID
    bl mg_kv_find
    cbz x0, 51f
    ldr x9, [sp, #96]
    ldp x11, x12, [x0, #MKV_V]
    stp x11, x12, [x9, #C_ISSUE_ID]
    mov x27, #1
51: ldr x9, [sp, #96]
    ldr x10, [sp, #104]
    add x9, x9, #COMMENT_SIZE
    sub x10, x10, #1
    str x9, [sp, #96]
    str x10, [sp, #104]
    b 5b
54: cbz x27, 55f
    ldr x9, [x26, #MR_FLAGS]
    orr x9, x9, #MF_CHANGED
    str x9, [x26, #MR_FLAGS]
    mov x0, x26
    bl mg_compute_sig
55: mov x0, x22
    mov x1, #8
    bl mg_vec_push
    str x26, [x0]
6:  add x25, x25, #1
    b 1b
7:  mov x0, x22
    bl mg_sort_recs
    ldp x9, x10, [x22, #MV_P]
    ldr x11, [x22, #MV_CAP]
    stp x9, x10, [x19, #MV_P]
    str x11, [x19, #MV_CAP]
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_find_group_of(x0=const M_VEC *groups of M_COLL_GRP, x1=is_local(0/1), x2=const STR *id) -> group index or -1
.p2align 2
mg_find_group_of:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1                     // is_local
    mov x22, x2                     // id STR*
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    mov x9, #MCG_SIZE
    madd x10, x23, x9, x19
    cbnz x21, 2f
    ldr x0, [x10, #MCG_EXT]
    b 3f
2:  ldr x0, [x10, #MCG_LOCAL]
3:  cbz x0, 4f
    mov x1, x22
    bl mg_str_eq_s
    cbnz x0, 7f
4:  add x23, x23, #1
    b 1b
7:  mov x0, x23
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_resolve_collisions(x0=M_CTX *mc) -> 0 ok, NOT_MINE err
// Exact port of beads_rust plan_id_collisions + rekey (GitHub #512).
.p2align 2
mg_resolve_collisions:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack M_VECs (24 bytes each):
    // [sp, #96]  = groups (M_COLL_GRP)
    // [sp, #120] = comp_ids (STR)
    // [sp, #144] = queue (STR)
    // [sp, #168] = taken (STR)
    // [sp, #192] = assigned_claims (STR)
    // [sp, #216] = local_renames (M_KV)
    // [sp, #240] = ext_renames (M_KV)
    // [sp, #264] = base_renames (M_KV)
    // [sp, #288] = base_drops (STR)
    // [sp, #312] = base_targets (STR)
    // [sp, #336] = scratch (48 bytes: claims[2], sec/ns, etc.)
    mov x19, x0                     // mc
    add x0, sp, #96
    mov x1, #288
    bl mg_memzero

    // 1. Collect collided_ids: IDs in both left & right with differing created_at
    ldr x20, [x19, #(MC_LEFT + MV_P)]
    ldr x21, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    ldr x23, [x20, x22, lsl #3]     // l
    add x0, x19, #MC_RIGHT
    mov x1, x23
    bl mg_find_rec
    cbz x0, 15f
    ldr x9, [x23, #I_CREATED_SEC]
    ldr x10, [x0, #I_CREATED_SEC]
    cmp x9, x10
    b.ne 12f
    ldr w9, [x23, #I_CREATED_NS]
    ldr w10, [x0, #I_CREATED_NS]
    cmp w9, w10
    b.eq 15f
12: add x0, x19, #MC_COLL_IDS
    mov x1, x23
    bl mg_strvec_add_uniq
15: add x22, x22, #1
    b 1b

2:  ldr x9, [x19, #(MC_COLL_IDS + MV_N)]
    cbz x9, .Lmrc_ok                // no collisions!

    // 2. Seed BFS queue with collided_ids
    ldr x20, [x19, #(MC_COLL_IDS + MV_P)]
    ldr x21, [x19, #((MC_COLL_IDS + MV_P) + 8)]
    mov x22, #0
21: cmp x22, x21
    b.hs 22f
    add x0, sp, #144
    mov x1, #16
    bl mg_vec_push
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x22, x22, #1
    b 21b

22: // BFS component expansion (x20 = queue head index)
    mov x20, #0
23: ldr x9, [sp, #(144 + MV_N)]
    cmp x20, x9
    b.hs 3f
    ldr x10, [sp, #(144 + MV_P)]
    add x21, x10, x20, lsl #4       // STR *id
    add x20, x20, #1
    add x0, sp, #120                // comp_ids
    mov x1, x21
    bl mg_strvec_add_uniq
    cbz x0, 23b                     // already visited

    // Check side = local (1), then side = external (0)
    mov x22, #1
24: add x0, sp, #96
    mov x1, x22
    mov x2, x21
    bl mg_find_group_of
    tbz x0, #63, 27f                // already in a group
    // Look up issue on this side
    cbnz x22, 241f
    add x0, x19, #MC_RIGHT
    b 242f
241: add x0, x19, #MC_LEFT
242: mov x1, x21
    bl mg_find_rec
    cbz x0, 27f
    mov x23, x0                     // issue
    // Find counterpart on other side
    mov x0, x23
    cbnz x22, 243f
    add x1, x19, #MC_RIGHT
    add x2, x19, #MC_LEFT
    b 244f
243: add x1, x19, #MC_LEFT
    add x2, x19, #MC_RIGHT
244: bl mg_find_counterpart
    mov x24, x0                     // partner or 0
    cbz x24, 25f
    // Check partner not already in a group
    add x0, sp, #96
    eor x1, x22, #1
    mov x2, x24
    bl mg_find_group_of
    tbz x0, #63, 245f
    b 25f
245: mov x24, #0
25: // Create new M_COLL_GRP
    add x0, sp, #96
    mov x1, #MCG_SIZE
    bl mg_vec_push
    mov x25, x0
    cbnz x22, 251f
    str x23, [x25, #MCG_EXT]
    str x24, [x25, #MCG_LOCAL]
    b 252f
251: str x23, [x25, #MCG_LOCAL]
    str x24, [x25, #MCG_EXT]
252: cbz x24, 27f
    // Enqueue partner->I_ID
    add x0, sp, #144
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]
27: cbz x22, 23b
    mov x22, #0
    b 24b

3:  // 3. Build order[] = 0..ngroups-1 sorted by mg_group_cmp
    ldr x20, [sp, #(96 + MV_N)]     // ngroups
    lsl x0, x20, #3
    bl SYM(arena_alloc)
    mov x21, x0                     // order[] (u64)
    mov x9, #0
31: cmp x9, x20
    b.hs 32f
    str x9, [x21, x9, lsl #3]
    add x9, x9, #1
    b 31b
32: mov x22, #1
33: cmp x22, x20
    b.hs 4f
    mov x23, x22
34: cbz x23, 36f
    sub x24, x23, #1
    ldr x9, [x21, x24, lsl #3]
    ldr x10, [x21, x23, lsl #3]
    ldr x11, [sp, #(96 + MV_P)]
    mov x12, #MCG_SIZE
    madd x0, x9, x12, x11
    madd x1, x10, x12, x11
    bl mg_group_cmp
    cmp x0, #0
    b.le 36f
    ldr x9, [x21, x24, lsl #3]
    ldr x10, [x21, x23, lsl #3]
    str x10, [x21, x24, lsl #3]
    str x9, [x21, x23, lsl #3]
    mov x23, x24
    b 34b
36: add x22, x22, #1
    b 33b

4:  // 4. Populate `taken` with all IDs from base, left, right
    ldr x22, [x19, #(MC_BASE + MV_P)]
    ldr x23, [x19, #((MC_BASE + MV_P) + 8)]
    mov x24, #0
41: cmp x24, x23
    b.hs 42f
    add x0, sp, #168
    ldr x1, [x22, x24, lsl #3]
    bl mg_strvec_add_uniq
    add x24, x24, #1
    b 41b
42: ldr x22, [x19, #(MC_LEFT + MV_P)]
    ldr x23, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x24, #0
43: cmp x24, x23
    b.hs 44f
    add x0, sp, #168
    ldr x1, [x22, x24, lsl #3]
    bl mg_strvec_add_uniq
    add x24, x24, #1
    b 43b
44: ldr x22, [x19, #(MC_RIGHT + MV_P)]
    ldr x23, [x19, #((MC_RIGHT + MV_P) + 8)]
    mov x24, #0
45: cmp x24, x23
    b.hs 5f
    add x0, sp, #168
    ldr x1, [x22, x24, lsl #3]
    bl mg_strvec_add_uniq
    add x24, x24, #1
    b 45b

5:  // 5. Assign IDs earliest-created first
    mov x22, #0                     // pos in order[]
51: cmp x22, x20
    b.hs 6f
    ldr x23, [x21, x22, lsl #3]     // gi
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x24, x23, x10, x9          // grp *
    mov x0, x24
    add x1, sp, #336                // claims[2] (32 bytes)
    bl mg_group_claims
    mov x25, x0                     // nclaims (1 or 2)
    // Try to find a claim not in assigned_claims, preferring one NOT held by any later group in order[pos+1..]
    mov x26, #-1                    // best_free_idx (first free)
    mov x27, #-1                    // uncontested_idx
    mov x28, #0                     // ci
52: cmp x28, x25
    b.hs 55f
    add x0, sp, #192                // assigned_claims
    add x1, sp, #336
    add x1, x1, x28, lsl #4
    bl mg_strvec_has
    cbnz x0, 54f
    // Free!
    tbnz x26, #63, 521f
    b 522f
521: mov x26, x28
522: // Check if any later group holds this claim
    add x9, x22, #1
    str x9, [sp, #368]
53: ldr x9, [sp, #368]
    cmp x9, x20
    b.hs 535f                       // uncontested!
    ldr x10, [x21, x9, lsl #3]
    ldr x11, [sp, #(96 + MV_P)]
    mov x12, #MCG_SIZE
    madd x0, x10, x12, x11
    add x1, sp, #336
    add x1, x1, x28, lsl #4
    bl mg_group_holds
    cbnz x0, 54f                    // contested by later group
    ldr x9, [sp, #368]
    add x9, x9, #1
    str x9, [sp, #368]
    b 53b
535: tbnz x27, #63, 536f
    b 54f
536: mov x27, x28
54: add x28, x28, #1
    b 52b
55: // Choose uncontested if found, else best_free, else mint new ID!
    tbz x27, #63, 551f
    mov x27, x26
551: tbnz x27, #63, 56f
    add x9, sp, #336
    add x9, x9, x27, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x24, #MCG_ASSIGNED]
    add x0, sp, #192
    add x1, x24, #MCG_ASSIGNED
    bl mg_strvec_add_uniq
    b 57f
56: // Mint relocated ID from claims[0] and group_rep(grp)
    mov x0, x24
    bl mg_group_rep
    cbz x0, .Lmrc_fail
    mov x1, x0
    add x0, sp, #336                // claims[0]
    add x2, sp, #168                // taken
    add x3, x24, #MCG_ASSIGNED
    bl mg_mint_relocated_id
    cbnz x0, .Lmrc_fail
57: add x0, sp, #168
    add x1, x24, #MCG_ASSIGNED
    bl mg_strvec_add_uniq
    add x22, x22, #1
    b 51b

6:  // 6. Build local_renames and ext_renames
    mov x22, #0
61: cmp x22, x20
    b.hs 7f
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x23, x22, x10, x9          // grp *
    ldr x24, [x23, #MCG_LOCAL]
    cbz x24, 62f
    mov x0, x24
    add x1, x23, #MCG_ASSIGNED
    bl mg_str_eq_s
    cbnz x0, 62f
    add x0, sp, #216
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x23, #MCG_ASSIGNED]
    stp x9, x10, [x0, #MKV_V]
62: ldr x24, [x23, #MCG_EXT]
    cbz x24, 63f
    mov x0, x24
    add x1, x23, #MCG_ASSIGNED
    bl mg_str_eq_s
    cbnz x0, 63f
    add x0, sp, #240
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x23, #MCG_ASSIGNED]
    stp x9, x10, [x0, #MKV_V]
63: add x22, x22, #1
    b 61b

7:  // 7. Plan base_renames and base_drops for comp_ids
    ldp x21, x22, [sp, #(120 + MV_P)]
    mov x23, #0
71: cmp x23, x22
    b.hs 8f
    add x24, x21, x23, lsl #4       // STR *cid
    add x0, x19, #MC_BASE
    mov x1, x24
    bl mg_find_rec
    cbz x0, 79f
    mov x25, x0                     // b (M_REC *)
    mov x26, #-1                    // owner group index
    // Try local/ext group holding cid with same created_at
    mov x27, #1
72: add x0, sp, #96
    mov x1, x27
    mov x2, x24
    bl mg_find_group_of
    tbnz x0, #63, 73f
    mov x28, x0
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x9, x28, x10, x9
    ldr x10, [x9, #MCG_LOCAL]
    cbz x10, 725f
    ldr x11, [x10, #I_CREATED_SEC]
    ldr x12, [x25, #I_CREATED_SEC]
    cmp x11, x12
    b.ne 725f
    ldr w11, [x10, #I_CREATED_NS]
    ldr w12, [x25, #I_CREATED_NS]
    cmp w11, w12
    b.ne 725f
    mov x0, x10
    mov x1, x24
    bl mg_str_eq_s
    cbnz x0, 728f
725: ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x9, x28, x10, x9
    ldr x10, [x9, #MCG_EXT]
    cbz x10, 73f
    ldr x11, [x10, #I_CREATED_SEC]
    ldr x12, [x25, #I_CREATED_SEC]
    cmp x11, x12
    b.ne 73f
    ldr w11, [x10, #I_CREATED_NS]
    ldr w12, [x25, #I_CREATED_NS]
    cmp w11, w12
    b.ne 73f
    mov x0, x10
    mov x1, x24
    bl mg_str_eq_s
    cbz x0, 73f
728: mov x26, x28
    b 75f
73: cbz x27, 74f
    mov x27, #0
    b 72b
74: // Fallback: match any group by id_key + title
    mov x27, #0
741: cmp x27, x20
    b.hs 75f
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x9, x27, x10, x9
    ldr x28, [x9, #MCG_LOCAL]
    cbz x28, 743f
    mov x0, x28
    mov x1, x25
    bl mg_same_id_key
    cbz x0, 743f
    add x0, x28, #I_TITLE
    add x1, x25, #I_TITLE
    bl mg_str_eq_s
    cbnz x0, 748f
743: ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x9, x27, x10, x9
    ldr x28, [x9, #MCG_EXT]
    cbz x28, 745f
    mov x0, x28
    mov x1, x25
    bl mg_same_id_key
    cbz x0, 745f
    add x0, x28, #I_TITLE
    add x1, x25, #I_TITLE
    bl mg_str_eq_s
    cbnz x0, 748f
745: add x27, x27, #1
    b 741b
748: mov x26, x27
75: tbnz x26, #63, 77f
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x27, x26, x10, x9          // owner grp
    mov x0, x24
    add x1, x27, #MCG_ASSIGNED
    bl mg_str_eq_s
    cbnz x0, 76f
    add x0, sp, #264
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x27, #MCG_ASSIGNED]
    stp x9, x10, [x0, #MKV_V]
76: ldr x9, [x27, #MCG_LOCAL]
    cbz x9, 77f
    ldr x9, [x27, #MCG_EXT]
    cbz x9, 77f
    add x0, sp, #312                // base_targets
    add x1, x27, #MCG_ASSIGNED
    bl mg_strvec_add_uniq
    cbnz x0, 79f                    // keep!
77: add x0, sp, #288                // base_drops
    mov x1, x24
    bl mg_strvec_add_uniq
79: add x23, x23, #1
    b 71b

8:  // 8. Record IdCollisionRec for each collided_id (sorted!)
    ldr x0, [x19, #(MC_COLL_IDS + MV_P)]
    ldr x1, [x19, #((MC_COLL_IDS + MV_P) + 8)]
    bl mg_strs_sort
    ldr x21, [x19, #(MC_COLL_IDS + MV_P)]
    ldr x22, [x19, #((MC_COLL_IDS + MV_P) + 8)]
    mov x23, #0
81: cmp x23, x22
    b.hs 9f
    add x24, x21, x23, lsl #4       // STR *cid
    add x0, sp, #96
    mov x1, #1
    mov x2, x24
    bl mg_find_group_of
    tbnz x0, #63, 89f
    mov x25, x0                     // lg
    add x0, sp, #96
    mov x1, #0
    mov x2, x24
    bl mg_find_group_of
    tbnz x0, #63, 89f
    mov x26, x0                     // eg
    ldr x9, [sp, #(96 + MV_P)]
    mov x10, #MCG_SIZE
    madd x27, x25, x10, x9          // g_lg
    madd x28, x26, x10, x9          // g_eg
    // kept_local?
    add x0, x27, #MCG_ASSIGNED
    mov x1, x24
    bl mg_str_eq_s
    cbnz x0, 82f
    add x0, x28, #MCG_ASSIGNED
    mov x1, x24
    bl mg_str_eq_s
    cbnz x0, 83f
    mov x0, x28
    mov x1, x27
    bl mg_group_cmp
    tbnz x0, #63, 83f               // eg < lg -> ext kept
82: // kept_local = 1, reloc_grp = g_eg
    mov x25, #1
    mov x26, x28
    b 84f
83: // kept_local = 0, reloc_grp = g_lg
    mov x25, #0
    mov x26, x27
84: add x0, x19, #MC_COLLISIONS
    mov x1, #MCR_SIZE
    bl mg_vec_push
    mov x27, x0                     // M_COLL_REC *
    ldp x9, x10, [x24]
    stp x9, x10, [x27, #MCR_ID]
    cbnz x25, 841f
    ADDR x9, mg_s_external
    mov x10, #8
    stp x9, x10, [x27, #MCR_KEPT_SIDE]
    ADDR x9, mg_s_local
    mov x10, #5
    stp x9, x10, [x27, #MCR_RELOC_SIDE]
    b 842f
841: ADDR x9, mg_s_local
    mov x10, #5
    stp x9, x10, [x27, #MCR_KEPT_SIDE]
    ADDR x9, mg_s_external
    mov x10, #8
    stp x9, x10, [x27, #MCR_RELOC_SIDE]
842: ldp x9, x10, [x26, #MCG_ASSIGNED]
    stp x9, x10, [x27, #MCR_RELOC_ID]
    mov x0, x26
    add x1, x26, #MCG_ASSIGNED
    bl mg_group_holds
    str x0, [x27, #MCR_ALREADY]
    mov x0, x26
    bl mg_group_rep
    cbz x0, 89f
    ldp x9, x10, [x0, #I_TITLE]
    stp x9, x10, [x27, #MCR_RELOC_TITLE]
89: add x23, x23, #1
    b 81b

9:  // 9. Rekey left, right, base
    add x0, sp, #336                // empty drops (zeroed 24B)
    stp xzr, xzr, [x0]
    str xzr, [x0, #16]
    add x0, x19, #MC_LEFT
    add x1, sp, #216
    add x2, sp, #336
    bl mg_rekey_map
    add x0, x19, #MC_RIGHT
    add x1, sp, #240
    add x2, sp, #336
    bl mg_rekey_map
    add x0, x19, #MC_BASE
    add x1, sp, #264
    add x2, sp, #288
    bl mg_rekey_map

.Lmrc_ok:
    mov x0, #0
    b .Lmrc_ret
.Lmrc_fail:
    mov x0, #NOT_MINE
.Lmrc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret

// ============================================================================
// SECTION 4: Comment Multiset Union & 3-Way Merge Engine + Conflict Reporting
// ============================================================================

// mg_union_comments_if_diverged(x0=const M_REC *left, x1=const M_REC *right, x2=COMMENT **out_p, x3=uint64_t *out_n) -> 1 if diverged, 0 if identical
.p2align 2
mg_union_comments_if_diverged:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]: extra M_VEC? We'll allocate arena M_VEC for union!
    mov x19, x0                     // left
    mov x20, x1                     // right
    mov x21, x2                     // out_p
    mov x22, x3                     // out_n

    ldr w23, [x19, #I_NCOMMENTS]    // nl
    ldr w24, [x20, #I_NCOMMENTS]    // nr
    orr x9, x23, x24
    cbz x9, .Lmuc_same

    // Allocate matched[nl] bytes (0=unmatched left comment, 1=matched by right)
    add x0, x23, #16
    bl SYM(arena_alloc)
    mov x25, x0                     // matched[]
    // Allocate union M_VEC of COMMENT
    mov x0, #MV_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // union M_VEC
    // Copy all left comments into union
    mov x27, #0
1:  cmp x27, x23
    b.hs 2f
    mov x0, x26
    mov x1, #COMMENT_SIZE
    bl mg_vec_push
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x1, x27, x10, x9
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
    add x27, x27, #1
    b 1b

2:  // For each right comment, match against first unmatched left comment with same sync_key; else append to union
    mov x28, #0                     // right_had_extra = 0
    mov x27, #0                     // ri
3:  cmp x27, x24
    b.hs 5f
    ldr x9, [x20, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x9, x27, x10, x9           // rc
    str x9, [sp, #96]
    mov x11, #0                     // li
31: cmp x11, x23
    b.hs 35f
    ldrb w12, [x25, x11]
    cbnz w12, 32f
    str x11, [sp, #104]
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x0, x11, x10, x9           // lc
    ldr x1, [sp, #96]               // rc
    bl mg_cmt_sync_cmp
    ldr x11, [sp, #104]
    cbnz x0, 32f
    // Matched!
    mov w12, #1
    strb w12, [x25, x11]
    b 39f
32: add x11, x11, #1
    b 31b
35: // Unmatched right comment -> append to union
    mov x28, #1
    mov x0, x26
    mov x1, #COMMENT_SIZE
    bl mg_vec_push
    ldr x1, [sp, #96]
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
39: add x27, x27, #1
    b 3b

5:  // Check if any left comment remained unmatched
    mov x9, #0
51: cmp x9, x23
    b.hs 52f
    ldrb w10, [x25, x9]
    cbz w10, 55f
    add x9, x9, #1
    b 51b
52: cbz x28, .Lmuc_same             // neither side had extra -> identical!

55: // Sort union comments by (created_at, author, text, id)
    ldp x23, x24, [x26, #MV_P]      // ptr, count
    mov x25, #1
6:  cmp x25, x24
    b.hs 7f
    mov x27, x25
61: cbz x27, 65f
    sub x28, x27, #1
    mov x9, #COMMENT_SIZE
    madd x0, x28, x9, x23
    madd x1, x27, x9, x23
    bl mg_cmt_union_cmp
    cmp x0, #0
    b.le 65f
    // Swap COMMENT[x28] and COMMENT[x27]
    mov x9, #COMMENT_SIZE
    madd x10, x28, x9, x23
    madd x11, x27, x9, x23
    mov x12, #0
62: ldr x13, [x10, x12]
    ldr x14, [x11, x12]
    str x14, [x10, x12]
    str x13, [x11, x12]
    add x12, x12, #8
    cmp x12, #COMMENT_SIZE
    b.lo 62b
    mov x27, x28
    b 61b
65: add x25, x25, #1
    b 6b

7:  // Zero duplicate positive comment IDs (keep first holder of each id > 0)
    mov x25, #0
71: cmp x25, x24
    b.hs 8f
    mov x9, #COMMENT_SIZE
    madd x10, x25, x9, x23
    ldr x11, [x10, #C_GIVEN]
    cmp x11, #0
    b.le 74f
    mov x12, #0
72: cmp x12, x25
    b.hs 74f
    madd x13, x12, x9, x23
    ldr x14, [x13, #C_GIVEN]
    cmp x14, x11
    b.ne 73f
    str xzr, [x10, #C_GIVEN]
    str xzr, [x10, #C_NUMBER]
    b 74f
73: add x12, x12, #1
    b 72b
74: add x25, x25, #1
    b 71b

8:  str x23, [x21]
    str x24, [x22]
    mov x0, #1
    b 9f
.Lmuc_same:
    mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_merge_one_decide(x0=M_REC *b, x1=M_REC *l, x2=M_REC *r, x3=strategy, x4=STR *note_out) -> kind:
//   0 = keep left, 1 = keep right, 2 = delete, 3 = BothModified, 4 = AmbiguousBase, 5 = DeleteVsModify, 6 = ConvergentCreation
// Assumes MR_SIG is already computed on non-null b, l, r!
.p2align 2
mg_merge_one_decide:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // b
    mov x20, x1                     // l
    mov x21, x2                     // r
    mov x22, x3                     // strategy (0..3)
    mov x23, x4                     // note_out STR*
    stp xzr, xzr, [x23]

    cbz x19, .Lmd_nobase
    cbz x20, .Lmd_noleft
    cbz x21, .Lmd_noright

    // ---- (Some(b), Some(l), Some(r)) ----
    mov x0, x20
    mov x1, x21
    bl mg_sig_eq
    cbnz x0, .Lmd_keep_l            // l == r

    mov x0, x20
    mov x1, x19
    bl mg_sig_eq
    cbz x0, 1f
    // l == b && l != r: check local-export ancestry (r.updated > max(b.updated, l.updated))
    ldr x0, [x19, #I_UPDATED_SEC]
    ldr w1, [x19, #I_UPDATED_NS]
    ldr x2, [x20, #I_UPDATED_SEC]
    ldr w3, [x20, #I_UPDATED_NS]
    bl mg_date_cmp
    tbz x0, #63, 11f
    // l > b
    ldr x0, [x20, #I_UPDATED_SEC]
    ldr w1, [x20, #I_UPDATED_NS]
    b 12f
11: ldr x0, [x19, #I_UPDATED_SEC]
    ldr w1, [x19, #I_UPDATED_NS]
12: ldr x2, [x21, #I_UPDATED_SEC]
    ldr w3, [x21, #I_UPDATED_NS]
    bl mg_date_cmp
    tbnz x0, #63, .Lmd_keep_r       // anchor_max < r.updated -> clean external update!
    // AmbiguousBase!
    cmp x22, #1
    b.eq 13f
    cmp x22, #2
    b.eq 14f
    cmp x22, #3
    b.eq 15f
    mov x0, #4                      // AmbiguousBase conflict
    b .Lmd_ret
13: ADDR x9, mg_note_ambig_loc
    mov x10, #mg_note_ambig_loc_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
14: ADDR x9, mg_note_ambig_ext
    mov x10, #mg_note_ambig_ext_len
    stp x9, x10, [x23]
    b .Lmd_keep_r
15: ldr x0, [x20, #I_UPDATED_SEC]
    ldr w1, [x20, #I_UPDATED_NS]
    ldr x2, [x21, #I_UPDATED_SEC]
    ldr w3, [x21, #I_UPDATED_NS]
    bl mg_date_cmp
    tbnz x0, #63, 16f
    ADDR x9, mg_note_ambig_lnew
    mov x10, #mg_note_ambig_lnew_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
16: ADDR x9, mg_note_ambig_enew
    mov x10, #mg_note_ambig_enew_len
    stp x9, x10, [x23]
    b .Lmd_keep_r

1:  // l != b: check if r == b
    mov x0, x21
    mov x1, x19
    bl mg_sig_eq
    cbnz x0, .Lmd_keep_l            // only left changed
    // Both modified!
    cmp x22, #1
    b.eq 21f
    cmp x22, #2
    b.eq 22f
    cmp x22, #3
    b.eq 23f
    mov x0, #3                      // BothModified conflict
    b .Lmd_ret
21: ADDR x9, mg_note_both_loc
    mov x10, #mg_note_both_loc_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
22: ADDR x9, mg_note_both_ext
    mov x10, #mg_note_both_ext_len
    stp x9, x10, [x23]
    b .Lmd_keep_r
23: ldr x0, [x20, #I_UPDATED_SEC]
    ldr w1, [x20, #I_UPDATED_NS]
    ldr x2, [x21, #I_UPDATED_SEC]
    ldr w3, [x21, #I_UPDATED_NS]
    bl mg_date_cmp
    tbnz x0, #63, 24f
    ADDR x9, mg_note_both_lnew
    mov x10, #mg_note_both_lnew_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
24: ADDR x9, mg_note_both_enew
    mov x10, #mg_note_both_enew_len
    stp x9, x10, [x23]
    b .Lmd_keep_r

.Lmd_noright:
    // (Some(b), Some(l), None): local export base -> delete ONLY if strategy == PreferExternal (2)
    cmp x22, #2
    b.eq .Lmd_delete
    b .Lmd_keep_l

.Lmd_noleft:
    // (Some(b), None, r)
    cbz x21, .Lmd_delete
    mov x0, x21
    mov x1, x19
    bl mg_sig_eq
    cbnz x0, .Lmd_delete            // external unchanged, local deleted -> delete
    // DeleteVsModify!
    cmp x22, #1
    b.eq .Lmd_delete
    cmp x22, #2
    b.eq 31f
    cmp x22, #3
    b.eq 32f
    mov x0, #5                      // DeleteVsModify conflict
    b .Lmd_ret
31: ADDR x9, mg_note_dvm_ext
    mov x10, #mg_note_dvm_ext_len
    stp x9, x10, [x23]
    b .Lmd_keep_r
32: ADDR x9, mg_note_dvm_enew
    mov x10, #mg_note_dvm_enew_len
    stp x9, x10, [x23]
    b .Lmd_keep_r

.Lmd_nobase:
    // (None, l, r)
    cbz x20, 41f
    cbz x21, .Lmd_keep_l
    // Both present, no base: convergent creation
    mov x0, x20
    mov x1, x21
    bl mg_sig_eq
    cbnz x0, .Lmd_keep_l
    cmp x22, #1
    b.eq 42f
    cmp x22, #2
    b.eq 43f
    cmp x22, #3
    b.eq 44f
    mov x0, #6                      // ConvergentCreation conflict
    b .Lmd_ret
41: cbz x21, .Lmd_delete
    b .Lmd_keep_r
42: ADDR x9, mg_note_conv_loc
    mov x10, #mg_note_conv_loc_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
43: ADDR x9, mg_note_conv_ext
    mov x10, #mg_note_conv_ext_len
    stp x9, x10, [x23]
    b .Lmd_keep_r
44: ldr x0, [x20, #I_UPDATED_SEC]
    ldr w1, [x20, #I_UPDATED_NS]
    ldr x2, [x21, #I_UPDATED_SEC]
    ldr w3, [x21, #I_UPDATED_NS]
    bl mg_date_cmp
    tbnz x0, #63, 45f
    ADDR x9, mg_note_conv_lnew
    mov x10, #mg_note_conv_lnew_len
    stp x9, x10, [x23]
    b .Lmd_keep_l
45: ADDR x9, mg_note_conv_enew
    mov x10, #mg_note_conv_enew_len
    stp x9, x10, [x23]
    b .Lmd_keep_r

.Lmd_keep_l:
    mov x0, #0
    b .Lmd_ret
.Lmd_keep_r:
    mov x0, #1
    b .Lmd_ret
.Lmd_delete:
    mov x0, #2
.Lmd_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_run_three_way(x0=M_CTX *mc): executes three_way_merge over MC_BASE, MC_LEFT, MC_RIGHT
.p2align 2
mg_run_three_way:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  all_ids M_VEC (24)
    // [sp, #120..135]: STR note_tmp
    // [sp, #136..151]: DATE union_rev / comment ptr+cnt
    // [sp, #152..159]: has_union_rev (0/1)
    // [sp, #160..175]: scratch STR
    mov x19, x0                     // mc
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]

    // Collect sorted union of all IDs from base, left, right
    ldr x20, [x19, #(MC_BASE + MV_P)]
    ldr x21, [x19, #((MC_BASE + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    add x0, sp, #96
    ldr x1, [x20, x22, lsl #3]
    bl mg_strvec_add_uniq
    add x22, x22, #1
    b 1b
2:  ldr x20, [x19, #(MC_LEFT + MV_P)]
    ldr x21, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x22, #0
3:  cmp x22, x21
    b.hs 4f
    add x0, sp, #96
    ldr x1, [x20, x22, lsl #3]
    bl mg_strvec_add_uniq
    add x22, x22, #1
    b 3b
4:  ldr x20, [x19, #(MC_RIGHT + MV_P)]
    ldr x21, [x19, #((MC_RIGHT + MV_P) + 8)]
    mov x22, #0
5:  cmp x22, x21
    b.hs 6f
    add x0, sp, #96
    ldr x1, [x20, x22, lsl #3]
    bl mg_strvec_add_uniq
    add x22, x22, #1
    b 5b
6:  ldp x0, x1, [sp, #(96 + MV_P)]
    bl mg_strs_sort

    // Process each ID in sorted order
    ldp x20, x21, [sp, #(96 + MV_P)]
    mov x22, #0
.Lmtw_loop:
    cmp x22, x21
    b.hs .Lmtw_done
    add x23, x20, x22, lsl #4       // STR *id
    add x0, x19, #MC_BASE
    mov x1, x23
    bl mg_find_rec
    mov x24, x0                     // b (or 0)
    add x0, x19, #MC_LEFT
    mov x1, x23
    bl mg_find_rec
    mov x25, x0                     // l (or 0)
    add x0, x19, #MC_RIGHT
    mov x1, x23
    bl mg_find_rec
    mov x26, x0                     // r (or 0)
    str xzr, [sp, #152]             // has_union_rev = 0

    // Clone so comment union doesn't mutate maps in place
    cbz x24, 11f
    mov x0, x24
    bl mg_clone_rec
    mov x24, x0
11: cbz x25, 12f
    mov x0, x25
    bl mg_clone_rec
    mov x25, x0
12: cbz x26, 13f
    mov x0, x26
    bl mg_clone_rec
    mov x26, x0

13: // Check tombstone protection BEFORE/WITH comment union (matching three_way_merge in beads_rust)
    // First: comment multiset union when both left & right exist
    cbz x25, 20f
    cbz x26, 20f
    mov x0, x25
    mov x1, x26
    add x2, sp, #136                // u_ptr
    add x3, sp, #144                // u_cnt
    bl mg_union_comments_if_diverged
    cbz x0, 20f
    // Compute union_revision_at = max(l.updated, r.updated) + 1us
    ldr x0, [x25, #I_UPDATED_SEC]
    ldr w1, [x25, #I_UPDATED_NS]
    ldr x2, [x26, #I_UPDATED_SEC]
    ldr w3, [x26, #I_UPDATED_NS]
    bl mg_date_cmp
    tbnz x0, #63, 14f
    ldr x0, [x25, #I_UPDATED_SEC]
    ldr w1, [x25, #I_UPDATED_NS]
    b 15f
14: ldr x0, [x26, #I_UPDATED_SEC]
    ldr w1, [x26, #I_UPDATED_NS]
15: add x2, sp, #160
    bl mg_date_bump_us
    mov x9, #1
    str x9, [sp, #152]              // has_union_rev = 1
    // Apply union comments to l, r, and b (if present)
    ldp x9, x10, [sp, #136]
    str x9, [x25, #I_COMMENTS]
    str w10, [x25, #I_NCOMMENTS]
    str x9, [x26, #I_COMMENTS]
    str w10, [x26, #I_NCOMMENTS]
    cbz x24, 20f
    str x9, [x24, #I_COMMENTS]
    str w10, [x24, #I_NCOMMENTS]

20: // Check tombstone protection: local tombstone vs external non-tombstone (unless collided_ids contains id)
    cbz x25, 22f
    cbz x26, 22f
    mov x0, x25
    bl mg_is_tombstone
    cbz x0, 22f
    mov x0, x26
    bl mg_is_tombstone
    cbnz x0, 22f
    add x0, x19, #MC_COLL_IDS
    mov x1, x23
    bl mg_strvec_has
    cbnz x0, 22f
    // Tombstone-protected! Keep local tombstone as-is (with unioned comments if any, without rev bump)
    ldr x9, [sp, #152]
    cbz x9, 21f
    ldr x10, [x25, #MR_FLAGS]
    orr x10, x10, #(MF_CHANGED | MF_UNION_CMTS)
    str x10, [x25, #MR_FLAGS]
21: add x0, x19, #MC_KEPT
    mov x1, #8
    bl mg_vec_push
    str x25, [x0]
    b .Lmtw_next

22: // Compute MR_SIG for b, l, r
    cbz x24, 23f
    mov x0, x24
    bl mg_compute_sig
23: cbz x25, 24f
    mov x0, x25
    bl mg_compute_sig
24: cbz x26, 25f
    mov x0, x26
    bl mg_compute_sig

25: mov x0, x24
    mov x1, x25
    mov x2, x26
    ldr x3, [x19, #MC_STRATEGY]
    add x4, sp, #120                // note_out
    bl mg_merge_one_decide
    mov x27, x0                     // kind (0..6)

    cmp x27, #0
    b.eq .Lmtw_keep_l
    cmp x27, #1
    b.eq .Lmtw_keep_r
    cmp x27, #2
    b.eq .Lmtw_del
    // Conflict (3..6)
    add x0, x19, #MC_CONFLICTS
    mov x1, #MCF_SIZE
    bl mg_vec_push
    ldp x9, x10, [x23]
    stp x9, x10, [x0, #MCF_ID]
    str x27, [x0, #MCF_KIND]
    b .Lmtw_next

.Lmtw_keep_l:
    cbz x25, .Lmtw_next
    mov x28, x25                    // chosen = l
    b .Lmtw_finish_kept

.Lmtw_keep_r:
    cbz x26, .Lmtw_next
    mov x28, x26                    // chosen = r
    ldr x9, [x28, #MR_FLAGS]
    orr x9, x9, #(MF_FROM_FILE | MF_CHANGED)
    ldr x10, [sp, #152]
    cbnz x10, 31f
    orr x9, x9, #MF_WHOLE_CMTS
31: str x9, [x28, #MR_FLAGS]

.Lmtw_finish_kept:
    // If union_rev is set, apply max(chosen.updated_at, union_rev) and mark MF_CHANGED | MF_UNION_CMTS
    ldr x9, [sp, #152]
    cbz x9, 32f
    ldr x10, [x28, #MR_FLAGS]
    orr x10, x10, #(MF_CHANGED | MF_UNION_CMTS)
    str x10, [x28, #MR_FLAGS]
    ldr x0, [x28, #I_UPDATED_SEC]
    ldr w1, [x28, #I_UPDATED_NS]
    ldr x2, [sp, #160]
    ldr w3, [sp, #168]
    bl mg_date_cmp
    tbz x0, #63, 32f
    ldr x9, [sp, #160]
    ldr w10, [sp, #168]
    str x9, [x28, #I_UPDATED_SEC]
    str w10, [x28, #I_UPDATED_NS]
    add x0, sp, #160
    add x1, x28, #I_UPDATED_AT
    bl mg_fmt_rfc_z
32: // If note_out is set and chosen is NOT a tombstone -> record note & mark MF_HAS_NOTE | MF_CHANGED
    ldr x9, [sp, #128]
    cbz x9, 33f
    mov x0, x28
    bl mg_is_tombstone
    cbnz x0, 33f
    ldp x9, x10, [sp, #120]
    str x9, [x28, #MR_NOTE]
    str x10, [x28, #(MR_NOTE + 8)]
    ldr x11, [x28, #MR_FLAGS]
    orr x11, x11, #MF_HAS_NOTE
    orr x11, x11, #MF_CHANGED
    str x11, [x28, #MR_FLAGS]
    add x0, x19, #MC_NOTES
    mov x1, #MN_SIZE
    bl mg_vec_push
    ldp x9, x10, [x28, #I_ID]
    stp x9, x10, [x0, #MN_ID]
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0, #MN_TEXT]
33: // Also mark MF_CHANGED if chosen was rekeyed (MR_ORIG_ID != 0) or wasn't in MC_ORIG_LEFT
    ldr x9, [x28, #MR_ORIG_ID]
    cbnz x9, 34f
    add x0, x19, #MC_ORIG_LEFT
    mov x1, x28
    bl mg_find_rec
    cbz x0, 34f
    // Check if DB had different sig or updated_at or created_at or comment count
    // (For local-kept without union_rev/rekey/note, it's identical to orig_left!)
    b 35f
34: ldr x9, [x28, #MR_FLAGS]
    orr x9, x9, #MF_CHANGED
    str x9, [x28, #MR_FLAGS]
35: add x0, x19, #MC_KEPT
    mov x1, #8
    bl mg_vec_push
    str x28, [x0]
    b .Lmtw_next

.Lmtw_del:
    add x0, x19, #MC_DELETED
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x23]
    stp x9, x10, [x0]

.Lmtw_next:
    add x22, x22, #1
    b .Lmtw_loop

.Lmtw_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// mg_conflict_kind_str(x0=kind) -> x0=ptr, x1=len
.p2align 2
mg_conflict_kind_str:
    cmp x0, #4
    b.eq 1f
    cmp x0, #5
    b.eq 2f
    cmp x0, #6
    b.eq 3f
    cmp x0, #7
    b.eq 4f
    ADDR x0, mg_ct_both
    mov x1, #mg_ct_both_len
    ret
1:  ADDR x0, mg_ct_ambig
    mov x1, #mg_ct_ambig_len
    ret
2:  ADDR x0, mg_ct_dvm
    mov x1, #mg_ct_dvm_len
    ret
3:  ADDR x0, mg_ct_conv
    mov x1, #mg_ct_conv_len
    ret
4:  ADDR x0, mg_ct_coll
    mov x1, #mg_ct_coll_len
    ret

// mg_report_conflicts(x0=M_CTX *mc) -> br exit status (error_config)
.p2align 2
mg_report_conflicts:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:  STR msg
    // [sp, #96..111]: STR panel_out_saved
    mov x19, x0
    stp xzr, xzr, [sp, #96]

    // 1. If rich TTY (!is_json && !is_quiet && !env_toon && rich_mode() > 0): render conflict panel first!
    ldr x9, [x19, #MC_IS_JSON]
    ldr x10, [x19, #MC_IS_QUIET]
    orr x9, x9, x10
    ldr x10, [x19, #MC_ENV_TOON]
    orr x9, x9, x10
    cbnz x9, 10f
    bl SYM(rich_mode)
    cmp x0, #0
    b.le 10f
    // Build TXT panel matching render_merge_conflicts_rich
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0                     // TXT *body
    mov x1, #ST_ERROR
    ADDR x2, mg_p_warn
    mov x3, #mg_p_warn_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_ERROR
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #(MC_CONFLICTS + MV_N)]
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, mg_p_cf_s
    mov x2, #mg_p_cf_s_len
    bl SYM(txt_put)
    ldr x21, [x19, #(MC_CONFLICTS + MV_P)]
    ldr x22, [x19, #((MC_CONFLICTS + MV_P) + 8)]
    mov x23, #0
    mov x24, #0                     // has_ambig
1:  cmp x23, x22
    b.hs 4f
    mov x9, #MCF_SIZE
    madd x25, x23, x9, x21
    ldr x9, [x25, #MCF_KIND]
    cmp x9, #4
    b.ne 11f
    mov x24, #1
11: add x9, x23, #1
    cmp x9, x22
    b.eq 2f
    ADDR x2, mg_p_branch
    mov x3, #mg_p_branch_len
    b 3f
2:  ADDR x2, mg_p_last
    mov x3, #mg_p_last_len
3:  mov x0, x20
    mov x1, #ST_MUTED
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    mov x1, #1
    bl SYM(txt_spaces)
    mov x0, x20
    mov x1, #ST_SECTION
    ldp x2, x3, [x25, #MCF_ID]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_colon
    mov x3, #2
    bl SYM(txt_add)
    ldr x0, [x25, #MCF_KIND]
    bl mg_conflict_kind_str
    mov x2, x0
    mov x3, x1
    mov x0, x20
    mov x1, #ST_ERROR
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)   // "\n"
    mov x3, #1
    bl SYM(txt_add)
    add x23, x23, #1
    b 1b
4:  cbz x24, 5f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_p_cf_ambig
    mov x3, #mg_p_cf_ambig_len
    bl SYM(txt_add)
5:  mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_hint_lbl
    mov x3, #mg_p_hint_lbl_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_p_hint_body
    mov x3, #mg_p_hint_body_len
    bl SYM(txt_add)
    mov x0, #ST_NONE
    ADDR x1, mg_p_ctitle
    mov x2, #mg_p_ctitle_len
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    // Capture panel output so error_config (which clears CTX_OUT_LEN) preserves stdout panel!
    mov x0, #0
    add x1, sp, #96
    bl SYM(out_taken)

10: // 2. Build Config error message in out buffer, extract via out_taken, call error_config
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    MG_PUT mg_err_cf_hdr
    ldr x21, [x19, #(MC_CONFLICTS + MV_P)]
    ldr x22, [x19, #((MC_CONFLICTS + MV_P) + 8)]
    mov x23, #0
    mov x24, #0
11: cmp x23, x22
    b.hs 12f
    mov x9, #MCF_SIZE
    madd x20, x23, x9, x21
    ldr x9, [x20, #MCF_KIND]
    cmp x9, #4
    b.ne 115f
    mov x24, #1
115: MG_PUT mg_err_cf_item
    ldp x0, x1, [x20, #MCF_ID]
    bl SYM(out_bytes)
    MG_PUT mg_err_cf_colon
    ldr x0, [x20, #MCF_KIND]
    bl mg_conflict_kind_str
    bl SYM(out_bytes)
    ADDR x0, mg_err_cf_hdr
    add x0, x0, #(mg_err_cf_hdr_len - 1)
    mov x1, #1
    bl SYM(out_bytes)
    add x23, x23, #1
    b 11b
12: cbz x24, 13f
    MG_PUT mg_err_cf_ambig
13: MG_PUT mg_err_cf_hint
    mov x0, x26
    add x1, sp, #80
    bl SYM(out_taken)
    ldp x0, x1, [sp, #80]
    bl SYM(error_config)
    mov x20, x0
    ldp x0, x1, [sp, #96]
    cbz x1, 14f
    bl SYM(out_bytes)
14: mov x0, x20
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// SECTION 5: Validation, Pager Helpers, DB Apply & Export
// ============================================================================

// mg_utf8_char_count(x0=p, x1=n) -> x0 = number of UTF-8 codepoints (leading bytes: (b & 0xC0) != 0x80)
.p2align 2
mg_utf8_char_count:
    mov x9, #0
    mov x10, #0
1:  cmp x10, x1
    b.hs 2f
    ldrb w11, [x0, x10]
    and w11, w11, #0xC0
    cmp w11, #0x80
    cinc x9, x9, ne
    add x10, x10, #1
    b 1b
2:  mov x0, x9
    ret

// mg_has_nul(x0=p, x1=n) -> 1 if NUL byte present, else 0
.p2align 2
mg_has_nul:
    mov x9, #0
1:  cmp x9, x1
    b.hs 8f
    ldrb w10, [x0, x9]
    cbz w10, 7f
    add x9, x9, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// mg_label_wrong(x0=p, x1=n) -> 0, or what LabelValidator says of it: 1 empty, 2 more than 50 bytes, 3 not only a-z A-Z 0-9 - _ :
.p2align 2
mg_label_wrong:
    cbz x1, 7f
    cmp x1, #50
    b.hi 8f
1:  sub x1, x1, #1
    ldrb w2, [x0, x1]
    sub w3, w2, #'0'                // 0-9 and ':'
    cmp w3, #10
    b.ls 2f
    orr w3, w2, #0x20
    sub w3, w3, #'a'
    cmp w3, #25
    b.ls 2f
    cmp w2, #'-'
    b.eq 2f
    cmp w2, #'_'
    b.ne 9f
2:  cbnz x1, 1b
    mov x0, #0
    ret
7:  mov x0, #1
    ret
8:  mov x0, #2
    ret
9:  mov x0, #3
    ret

// mg_validate_unstored(x0=M_CTX *mc) -> -2 if valid, else emitted br error exit status (or NOT_MINE)
// Validates every changed kept issue before writing to DB (matching apply_sync_merge_atomically + unstored_err).
.p2align 2
mg_validate_unstored:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]: seen_ext M_VEC of STR (24)
    // [sp, #120..135]: scratch STR
    mov x19, x0                     // mc
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]

    // Pass 1: DB CHECK constraints + UNIQUE(external_ref) across ALL final rows
    // First seed seen_ext with unchanged rows from MC_FINAL_ROWS
    ldr x20, [x19, #(MC_FINAL_ROWS + MV_P)]
    ldr x21, [x19, #((MC_FINAL_ROWS + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    ldr x23, [x20, x22, lsl #3]     // M_REC *
    ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_CHANGED
    b.ne 15f
    ldp x9, x10, [x23, #I_EXTERNAL_REF]
    cbz x10, 15f
    add x0, sp, #96
    add x1, x23, #I_EXTERNAL_REF
    bl mg_strvec_add_uniq
15: add x22, x22, #1
    b 1b

2:  // And those of ephemeral issues that the merge leaves alone
    ldr x24, [x19, #(MC_EPH_REFS + MV_P)]
    ldr x25, [x19, #(MC_EPH_REFS + MV_P + 8)]
16: cbz x25, 2f
    add x0, x19, #MC_FINAL_ROWS
    mov x1, x24
    bl mg_find_rec
    cbnz x0, 17f
    add x0, sp, #96
    add x1, x24, #MKV_V
    bl mg_strvec_add_uniq
17: add x24, x24, #MKV_SIZE
    sub x25, x25, #1
    b 16b

2:  // Check changed non-deleted rows in sorted ID order
    mov x22, #0
21: cmp x22, x21
    b.hs 3f
    ldr x23, [x20, x22, lsl #3]
    ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_CHANGED
    b.eq 29f
    tst x9, #MF_DELETED
    b.ne 29f
    // Nonblank ID check
    ldp x0, x1, [x23, #I_ID]
    bl mg_is_blank_str
    cbz x0, 22f
    ADDR x0, mg_err_blank_id
    mov x1, #mg_err_blank_id_len
    bl SYM(error_sync_conflict)
    b .Lmvu_ret
22: // title char len <= 500
    ldp x0, x1, [x23, #I_TITLE]
    bl mg_utf8_char_count
    cmp x0, #500
    b.ls 23f
    ADDR x0, mg_err_chk_title
    mov x1, #mg_err_chk_title_len
    bl SYM(error_database)
    b .Lmvu_ret
23: // priority in 0..4
    ldrsw x9, [x23, #I_PRIORITY]
    cmp x9, #0
    b.lt 235f
    cmp x9, #4
    b.le 24f
235: ADDR x0, mg_err_chk_prio
    mov x1, #mg_err_chk_prio_len
    bl SYM(error_database)
    b .Lmvu_ret
24: // closed_at CHECK: tombstone ok; closed <=> closed_at != NULL
    mov x0, x23
    bl mg_is_tombstone
    cbnz x0, 25f
    mov x0, x23
    bl mg_is_closed
    ldr x9, [x23, #I_CLOSED_AT]
    cmp x9, #0
    cset x10, ne
    cmp x0, x10
    b.eq 25f
    ADDR x0, mg_err_chk_closed
    mov x1, #mg_err_chk_closed_len
    bl SYM(error_database)
    b .Lmvu_ret
25: // external_ref uniqueness
    ldp x9, x10, [x23, #I_EXTERNAL_REF]
    cbz x10, 29f
    add x0, sp, #96
    add x1, x23, #I_EXTERNAL_REF
    bl mg_strvec_add_uniq
    cbnz x0, 29f
    ADDR x0, mg_err_uniq_ext
    mov x1, #mg_err_uniq_ext_len
    bl SYM(error_database)
    b .Lmvu_ret
29: add x22, x22, #1
    b 21b

3:  // Pass 2: labels, deps, comments on changed non-deleted rows
    mov x22, #0
31: cmp x22, x21
    b.hs .Lmvu_ok
    ldr x23, [x20, x22, lsl #3]
    ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_CHANGED
    b.eq 39f
    tst x9, #MF_DELETED
    b.ne 39f
    // Labels (validate_storage_label_refs), sorted and once each: br looks at them in the file's order, so of two bad ones for different
    // reasons it may name the other
    ldr x24, [x23, #I_LABELS]
    ldr w25, [x23, #I_NLABELS]
    cmp x25, #64
    b.ls 311f
    ADDR x0, mg_f_labels
    ADDR x1, mg_err_lbl_many
    mov x2, #mg_err_lbl_many_len
    bl SYM(error_validation)
    b .Lmvu_ret
311: mov x26, #0
    mov x27, #0                     // why the first bad one is bad
312: cmp x26, x25
    b.hs 316f
    add x9, x24, x26, lsl #4
    ldp x0, x1, [x9]
    bl mg_label_wrong
    add x26, x26, #1
    cbz x0, 312b
    cbz x27, 314f
    cmp x0, x27
    b.ne 315f
314: mov x27, x0
    b 312b
315: mov x0, #NOT_MINE
    b .Lmvu_ret
316: cbz x27, 319f
    ADDR x1, mg_err_empty
    mov x2, #mg_err_empty_len
    cmp x27, #1
    b.eq 317f
    ADDR x1, mg_err_lbl_long
    mov x2, #mg_err_lbl_long_len
    cmp x27, #2
    b.eq 317f
    ADDR x1, mg_err_lbl_chars
    mov x2, #mg_err_lbl_chars_len
317: ADDR x0, mg_f_label
    bl SYM(error_validation)
    b .Lmvu_ret
319: // Deps: issue_id == rec.id, depends_on_id != rec.id
    ldr x24, [x23, #I_DEPS]
    ldr w25, [x23, #I_NDEPS]
    mov x26, #0
32: cmp x26, x25
    b.hs 34f
    mov x9, #DEP_SIZE
    madd x27, x26, x9, x24
    add x0, x27, #D_ISSUE_ID
    mov x1, x23
    bl mg_str_eq_s
    cbnz x0, 325f
    // dependency issue_id mismatch
    ADDR x28, SYM(g_ctx)
    ldr x28, [x28, #CTX_OUT_LEN]
    MG_PUT mg_err_dep_mm1
    ldp x0, x1, [x27, #D_ISSUE_ID]
    bl SYM(out_bytes)
    MG_PUT mg_err_dep_mm2
    ldp x0, x1, [x23, #I_ID]
    bl SYM(out_bytes)
    ADDR x0, mg_err_dep_mm2
    mov x1, #1                      // "'"
    bl SYM(out_bytes)
    mov x0, x28
    add x1, sp, #120
    bl SYM(out_taken)
    ADDR x0, mg_f_dep_iid
    ldp x1, x2, [sp, #120]
    bl SYM(error_validation)
    b .Lmvu_ret
325: add x0, x27, #D_TARGET
    mov x1, x23
    bl mg_str_eq_s
    cbz x0, 33f
    ldp x0, x1, [x23, #I_ID]
    bl SYM(error_self_dependency)
    b .Lmvu_ret
33: add x0, x27, #D_TYPE
    mov x1, x23
    add x2, x27, #D_TARGET
    bl SYM(link_refused)
    cbnz x0, .Lmvu_ret
    add x26, x26, #1
    b 32b

34: // Comments: issue_id == rec.id, non-empty text/author, no NUL in text, author <= 200, dup positive id if MF_WHOLE_CMTS
    ldr x24, [x23, #I_COMMENTS]
    ldr w25, [x23, #I_NCOMMENTS]
    mov x26, #0
35: cmp x26, x25
    b.hs 39f
    mov x9, #COMMENT_SIZE
    madd x27, x26, x9, x24
    add x0, x27, #C_ISSUE_ID
    mov x1, x23
    bl mg_str_eq_s
    cbnz x0, 351f
    ADDR x28, SYM(g_ctx)
    ldr x28, [x28, #CTX_OUT_LEN]
    MG_PUT mg_err_cmt_mm1
    ldp x0, x1, [x27, #C_ISSUE_ID]
    bl SYM(out_bytes)
    MG_PUT mg_err_dep_mm2
    ldp x0, x1, [x23, #I_ID]
    bl SYM(out_bytes)
    ADDR x0, mg_err_dep_mm2
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x28
    add x1, sp, #120
    bl SYM(out_taken)
    ADDR x0, mg_f_cmt_iid
    ldp x1, x2, [sp, #120]
    bl SYM(error_validation)
    b .Lmvu_ret
351: ldp x0, x1, [x27, #C_TEXT]
    bl mg_is_blank_str
    cbz x0, 352f
    ADDR x0, mg_f_content
    ADDR x1, mg_err_empty
    mov x2, #mg_err_empty_len
    bl SYM(error_validation)
    b .Lmvu_ret
352: ldp x0, x1, [x27, #C_TEXT]
    bl mg_has_nul
    cbz x0, 353f
    ADDR x0, mg_f_content
    ADDR x1, mg_err_nul
    mov x2, #mg_err_nul_len
    bl SYM(error_validation)
    b .Lmvu_ret
353: ldp x0, x1, [x27, #C_AUTHOR]
    bl mg_is_blank_str
    cbz x0, 354f
    ADDR x0, mg_f_author
    ADDR x1, mg_err_empty
    mov x2, #mg_err_empty_len
    bl SYM(error_validation)
    b .Lmvu_ret
354: ldp x0, x1, [x27, #C_AUTHOR]
    bl mg_utf8_char_count
    cmp x0, #200
    b.ls 355f
    ADDR x0, mg_f_author
    ADDR x1, mg_err_author_len
    mov x2, #mg_err_author_len_len
    bl SYM(error_validation)
    b .Lmvu_ret
355: ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_WHOLE_CMTS
    b.eq 36f
    ldr x10, [x27, #C_GIVEN]
    cmp x10, #0
    b.le 36f
    mov x11, #0
356: cmp x11, x26
    b.hs 36f
    mov x9, #COMMENT_SIZE
    madd x12, x11, x9, x24
    ldr x13, [x12, #C_GIVEN]
    cmp x13, x10
    b.ne 357f
    ADDR x28, SYM(g_ctx)
    ldr x28, [x28, #CTX_OUT_LEN]
    MG_PUT mg_err_cmt_dup
    ldr x0, [x27, #C_GIVEN]
    bl SYM(out_i64)
    mov x0, x28
    add x1, sp, #120
    bl SYM(out_taken)
    ADDR x0, mg_f_cmt_id
    ldp x1, x2, [sp, #120]
    bl SYM(error_validation)
    b .Lmvu_ret
357: add x11, x11, #1
    b 356b
36: add x26, x26, #1
    b 35b

39: add x22, x22, #1
    b 31b

.Lmvu_ok:
    mov x0, #-2
.Lmvu_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ---- DB_VAL helpers ----
.p2align 2
mg_dv_null:
    str xzr, [x0, #DV_TYPE]
    stp xzr, xzr, [x0, #DV_PTR]
    ret

.p2align 2
mg_dv_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #DV_LEN]
    ret

.p2align 2
mg_dv_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// mg_dv_text_def_empty(x0=DB_VAL*, x1=p, x2=n): NOT NULL TEXT column (NULL -> "")
.p2align 2
mg_dv_text_def_empty:
    cbnz x1, mg_dv_text
    ADDR x1, mg_s_dot
    mov x2, #0
    b mg_dv_text

// mg_dv_text_opt(x0=DB_VAL*, x1=p, x2=n): nullable TEXT column (p==0 -> NULL)
.p2align 2
mg_dv_text_opt:
    cbz x1, mg_dv_null
    b mg_dv_text

// mg_dv_date_opt(x0=DB_VAL*, x1=const STR *s): NULL if p==0, else "+00:00" formatted text
.p2align 2
mg_dv_date_opt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: STR formatted
    mov x19, x0
    ldp x0, x1, [x1]
    cbz x0, 1f
    add x2, sp, #32
    bl mg_date_to_rfc_plus
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl mg_dv_text
    mov x0, #0
    b 10f
1:  mov x0, x19
    bl mg_dv_null
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_build_issue_vals(x0=const M_REC *rec, x1=const DATE *now, x2=DB_VAL vals[39]) -> 0 or NOT_MINE
// Matches br's upsert_issue_for_import_with_source_repo_path_in_tx (39 columns of schema-19 issues).
.p2align 2
mg_build_issue_vals:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR tmp1, [sp, #64..79]: DATE tmp2
    mov x19, x0                     // rec
    mov x20, x1                     // now
    mov x21, x2                     // vals[39]

    // col 0: id (TEXT)
    mov x0, x21
    ldp x1, x2, [x19, #I_ID]
    bl mg_dv_text
    // col 1: content_hash (NULL if MF_FROM_FILE, else MR_CHASH if present)
    add x0, x21, #(1 * DV_SIZE)
    ldr x9, [x19, #MR_FLAGS]
    tst x9, #MF_FROM_FILE
    b.ne 1f
    ldr x1, [x19, #MR_CHASH]
    ldr x2, [x19, #(MR_CHASH + 8)]
    cbz x1, 1f
    bl mg_dv_text
    b 2f
1:  bl mg_dv_null
2:  // col 2: title
    add x0, x21, #(2 * DV_SIZE)
    ldp x1, x2, [x19, #I_TITLE]
    bl mg_dv_text
    // col 3..6: description, design, acceptance_criteria, notes (NOT NULL DEFAULT '')
    add x0, x21, #(3 * DV_SIZE)
    ldp x1, x2, [x19, #I_DESCRIPTION]
    bl mg_dv_text_def_empty
    add x0, x21, #(4 * DV_SIZE)
    ldp x1, x2, [x19, #I_DESIGN]
    bl mg_dv_text_def_empty
    add x0, x21, #(5 * DV_SIZE)
    ldp x1, x2, [x19, #I_ACCEPTANCE]
    bl mg_dv_text_def_empty
    add x0, x21, #(6 * DV_SIZE)
    ldp x1, x2, [x19, #I_NOTES]
    bl mg_dv_text_def_empty
    // col 7: status, col 8: priority, col 9: issue_type
    add x0, x21, #(7 * DV_SIZE)
    ldp x1, x2, [x19, #I_STATUS]
    bl mg_dv_text
    add x0, x21, #(8 * DV_SIZE)
    ldrsw x1, [x19, #I_PRIORITY]
    bl mg_dv_int
    add x0, x21, #(9 * DV_SIZE)
    ldp x1, x2, [x19, #I_TYPE]
    bl mg_dv_text
    // col 10: assignee (nullable), col 11: owner (DEFAULT ''), col 12: estimated_minutes (nullable int)
    add x0, x21, #(10 * DV_SIZE)
    ldp x1, x2, [x19, #I_ASSIGNEE]
    bl mg_dv_text_opt
    add x0, x21, #(11 * DV_SIZE)
    ldp x1, x2, [x19, #I_OWNER]
    bl mg_dv_text_def_empty
    add x0, x21, #(12 * DV_SIZE)
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 3f
    ldr x1, [x19, #I_MINUTES]
    bl mg_dv_int
    b 4f
3:  bl mg_dv_null
4:  // col 13: created_at (+00:00), col 14: created_by (DEFAULT '')
    ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    str x9, [sp, #64]
    str w10, [sp, #72]
    str wzr, [sp, #76]
    add x0, sp, #64
    add x1, sp, #48
    bl mg_fmt_rfc_plus
    add x0, x21, #(13 * DV_SIZE)
    ldp x1, x2, [sp, #48]
    bl mg_dv_text
    add x0, x21, #(14 * DV_SIZE)
    ldp x1, x2, [x19, #I_CREATED_BY]
    bl mg_dv_text_def_empty
    // col 15: updated_at (+00:00; if MF_HAS_NOTE -> max(updated_at, now)!)
    ldr x9, [x19, #I_UPDATED_SEC]
    ldr w10, [x19, #I_UPDATED_NS]
    str x9, [sp, #64]
    str w10, [sp, #72]
    str wzr, [sp, #76]
    ldr x11, [x19, #MR_FLAGS]
    tst x11, #MF_HAS_NOTE
    b.eq 45f
    mov x0, x9
    mov w1, w10
    ldr x2, [x20, #0]
    ldr w3, [x20, #8]
    bl mg_date_cmp
    tbz x0, #63, 45f
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #64]
45: add x0, sp, #64
    add x1, sp, #48
    bl mg_fmt_rfc_plus
    add x0, x21, #(15 * DV_SIZE)
    ldp x1, x2, [sp, #48]
    bl mg_dv_text
    // col 16: closed_at (nullable date), col 17: close_reason (DEFAULT ''), col 18: closed_by_session (DEFAULT '')
    add x0, x21, #(16 * DV_SIZE)
    add x1, x19, #I_CLOSED_AT
    bl mg_dv_date_opt
    cbnz x0, 9f
    add x0, x21, #(17 * DV_SIZE)
    ldp x1, x2, [x19, #I_CLOSE_REASON]
    bl mg_dv_text_def_empty
    add x0, x21, #(18 * DV_SIZE)
    ldp x1, x2, [x19, #I_CLOSED_BY_SESSION]
    bl mg_dv_text_def_empty
    // col 19: due_at, col 20: defer_until, col 21: external_ref (nullable), col 22: source_system (DEFAULT ''), col 23: source_repo (DEFAULT '.')
    add x0, x21, #(19 * DV_SIZE)
    add x1, x19, #I_DUE_AT
    bl mg_dv_date_opt
    cbnz x0, 9f
    add x0, x21, #(20 * DV_SIZE)
    add x1, x19, #I_DEFER_UNTIL
    bl mg_dv_date_opt
    cbnz x0, 9f
    add x0, x21, #(21 * DV_SIZE)
    ldp x1, x2, [x19, #I_EXTERNAL_REF]
    bl mg_dv_text_opt
    add x0, x21, #(22 * DV_SIZE)
    ldp x1, x2, [x19, #I_SOURCE_SYSTEM]
    bl mg_dv_text_def_empty
    add x0, x21, #(23 * DV_SIZE)
    ldp x1, x2, [x19, #I_SOURCE_REPO]
    cbnz x2, 5f
    ADDR x1, mg_s_dot
    mov x2, #1
5:  bl mg_dv_text
    // col 24: deleted_at, col 25: deleted_by (DEFAULT ''), col 26: delete_reason (DEFAULT ''), col 27: original_type (DEFAULT '')
    add x0, x21, #(24 * DV_SIZE)
    add x1, x19, #I_DELETED_AT
    bl mg_dv_date_opt
    cbnz x0, 9f
    add x0, x21, #(25 * DV_SIZE)
    ldp x1, x2, [x19, #I_DELETED_BY]
    bl mg_dv_text_def_empty
    add x0, x21, #(26 * DV_SIZE)
    ldp x1, x2, [x19, #I_DELETE_REASON]
    bl mg_dv_text_def_empty
    add x0, x21, #(27 * DV_SIZE)
    ldp x1, x2, [x19, #I_ORIGINAL_TYPE]
    bl mg_dv_text_def_empty
    // col 28: compaction_level (DEFAULT 0), col 29: compacted_at, col 30: compacted_at_commit (nullable), col 31: original_size (DEFAULT 0)
    add x0, x21, #(28 * DV_SIZE)
    ldr x1, [x19, #I_COMPACTION]
    bl mg_dv_int
    add x0, x21, #(29 * DV_SIZE)
    add x1, x19, #I_COMPACTED_AT
    bl mg_dv_date_opt
    cbnz x0, 9f
    add x0, x21, #(30 * DV_SIZE)
    ldp x1, x2, [x19, #I_COMPACTED_AT_COMMIT]
    bl mg_dv_text_opt
    add x0, x21, #(31 * DV_SIZE)
    ldr x1, [x19, #I_ORIGINAL_SIZE]
    bl mg_dv_int
    // col 32: sender (DEFAULT ''), col 33: ephemeral, col 34: pinned, col 35: is_template
    add x0, x21, #(32 * DV_SIZE)
    ldp x1, x2, [x19, #I_SENDER]
    bl mg_dv_text_def_empty
    ldr w22, [x19, #I_BITS]
    add x0, x21, #(33 * DV_SIZE)
    tst w22, #IB_WISP
    cset x1, ne
    bl mg_dv_int
    add x0, x21, #(34 * DV_SIZE)
    tst w22, #IB_PINNED
    cset x1, ne
    bl mg_dv_int
    add x0, x21, #(35 * DV_SIZE)
    tst w22, #IB_TEMPLATE
    cset x1, ne
    bl mg_dv_int
    // col 36: source_repo_path (nullable; tb_import_row preserves existing non-NULL!), col 37: agent_context (nullable), col 38: prerequisites (DEFAULT '')
    add x0, x21, #(36 * DV_SIZE)
    ldp x1, x2, [x19, #I_SOURCE_REPO_PATH]
    bl mg_dv_text_opt
    add x0, x21, #(37 * DV_SIZE)
    ldp x1, x2, [x19, #I_AGENT_CONTEXT]
    bl mg_dv_text_opt
    add x0, x21, #(38 * DV_SIZE)
    ldp x1, x2, [x19, #I_PREREQUISITES]
    bl mg_dv_text_def_empty
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ---- Extra sqlite_master rootpage scan (8 roots for events/close_metadata/deps_thread) ----
.p2align 2
mg_extra_roots_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]: DB_VAL[5] (120)
    mov x19, x0
    mov x20, x1                     // uint32_t roots[8]
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    // Compare name against the 8 index names
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_e_issue
    mov x3, #mg_ix_e_issue_len
    bl mg_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_E_ISSUE]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_e_type
    mov x3, #mg_ix_e_type_len
    bl mg_str_eq
    cbz x0, 2f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_E_TYPE]
    b 8f
2:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_e_created
    mov x3, #mg_ix_e_created_len
    bl mg_str_eq
    cbz x0, 3f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_E_CREATED]
    b 8f
3:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_e_actor
    mov x3, #mg_ix_e_actor_len
    bl mg_str_eq
    cbz x0, 4f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_E_ACTOR]
    b 8f
4:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_cm_auto
    mov x3, #mg_ix_cm_auto_len
    bl mg_str_eq
    cbz x0, 5f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_CM_AUTO]
    b 8f
5:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_cm_rec
    mov x3, #mg_ix_cm_rec_len
    bl mg_str_eq
    cbz x0, 6f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_CM_REC]
    b 8f
6:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_cm_byp
    mov x3, #mg_ix_cm_byp_len
    bl mg_str_eq
    cbz x0, 7f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_CM_BYP]
    b 8f
7:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_d_thread
    mov x3, #mg_ix_d_thread_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #MR_D_THREAD]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ---- Direct pager helpers (idx1/idx2, sqlite_sequence next, events, comments, dirty clear, close_metadata, dangling dep) ----

// mg_idx1(x0=PAGER*, w1=root, x2=const DB_VAL *col, x3=rowid, x4=1 put / 0 drop) -> 0 or NOT_MINE
.p2align 2
mg_idx1:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95]: DB_VAL[2], [sp, #96..111]: STR key
    mov x19, x0
    mov w20, w1
    mov x21, x4
    ldp x9, x10, [x2, #0]
    ldr x11, [x2, #16]
    stp x9, x10, [sp, #48]
    str x11, [sp, #64]
    add x0, sp, #(48 + DV_SIZE)
    mov x1, x3
    bl mg_dv_int
    add x0, sp, #48
    mov x1, #2
    add x2, sp, #96
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #96
    cbz x21, 1f
    bl SYM(index_put)
    b 2f
1:  bl SYM(index_drop)
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_idx2(x0=PAGER*, w1=root, x2=const DB_VAL *c1, x3=const DB_VAL *c2, x4=rowid, x5=1 put / 0 drop) -> 0 or NOT_MINE
.p2align 2
mg_idx2:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..119]: DB_VAL[3], [sp, #128..143]: STR key
    mov x19, x0
    mov w20, w1
    mov x21, x5
    ldp x9, x10, [x2, #0]
    ldr x11, [x2, #16]
    stp x9, x10, [sp, #48]
    str x11, [sp, #64]
    ldp x9, x10, [x3, #0]
    ldr x11, [x3, #16]
    stp x9, x10, [sp, #(48 + DV_SIZE)]
    str x11, [sp, #(64 + DV_SIZE)]
    add x0, sp, #(48 + 2 * DV_SIZE)
    mov x1, x4
    bl mg_dv_int
    add x0, sp, #48
    mov x1, #3
    add x2, sp, #128
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #128
    cbz x21, 1f
    bl SYM(index_put)
    b 2f
1:  bl SYM(index_drop)
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// mg_idx3(x0=PAGER*, w1=root, x2=const DB_VAL *cols3, x3=rowid, x4=1 put / 0 drop) -> 0 or NOT_MINE
.p2align 2
mg_idx3:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..143]: DB_VAL[4] (96), [sp, #144..159]: STR key
    mov x19, x0
    mov w20, w1
    mov x21, x4
    ldp x9, x10, [x2, #0]
    ldr x11, [x2, #16]
    stp x9, x10, [sp, #48]
    str x11, [sp, #64]
    ldp x9, x10, [x2, #(DV_SIZE + 0)]
    ldr x11, [x2, #(DV_SIZE + 16)]
    stp x9, x10, [sp, #(48 + DV_SIZE)]
    str x11, [sp, #(64 + DV_SIZE)]
    ldp x9, x10, [x2, #(2 * DV_SIZE + 0)]
    ldr x11, [x2, #(2 * DV_SIZE + 16)]
    stp x9, x10, [sp, #(48 + 2 * DV_SIZE)]
    str x11, [sp, #(64 + 2 * DV_SIZE)]
    add x0, sp, #(48 + 3 * DV_SIZE)
    mov x1, x3
    bl mg_dv_int
    add x0, sp, #48
    mov x1, #4
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #144
    cbz x21, 1f
    bl SYM(index_put)
    b 2f
1:  bl SYM(index_drop)
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// mg_seq_find_cb(x0=DB_ROW*, x1=ctx { STR name; i64 found_rowid; i64 seq_val })
.p2align 2
mg_seq_find_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ldp x2, x3, [x20]
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [sp, #(32 + DV_SIZE + DV_INT)]
    str x9, [x20, #24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_next_seq(x0=PAGER*, x1=DB *orig_db, w2=tbl_root, x3=name_p, x4=name_n, x5=i64 *id_out) -> 0 or NOT_MINE
.p2align 2
mg_next_seq:
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..319]:  DB view (256)
    // [sp, #320..351]: seq_ctx { STR name; i64 rowid; i64 val }
    // [sp, #352..359]: last_tbl_rowid
    // [sp, #360..367]: last_seq_rowid
    // [sp, #368..415]: DB_VAL[2]
    // [sp, #416..431]: STR rec
    mov x19, x0                     // pager
    mov x20, x1                     // orig_db
    mov w21, w2                     // tbl_root
    mov x22, x5                     // id_out
    stp x3, x4, [sp, #320]
    stp xzr, xzr, [sp, #336]

    // Build pager view to read current sqlite_sequence
    mov x0, x20
    mov x1, x19
    add x2, sp, #64
    bl SYM(export_pager_view)
    add x0, sp, #64
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    ADDR x2, mg_seq_find_cb
    add x3, sp, #320
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Also check table_last on tbl_root
    mov x0, x19
    mov w1, w21
    add x2, sp, #352
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x23, [sp, #344]             // seq_val
    ldr x9, [sp, #352]              // last_tbl
    cmp x9, x23
    csel x23, x9, x23, gt
    add x23, x23, #1                // new_id = max(seq_val, last_tbl) + 1
    str x23, [x22]
    // Upsert sqlite_sequence
    add x0, sp, #368
    ldp x1, x2, [sp, #320]
    bl mg_dv_text
    add x0, sp, #(368 + DV_SIZE)
    mov x1, x23
    bl mg_dv_int
    add x0, sp, #368
    mov x1, #2
    add x2, sp, #416
    bl SYM(record_make)
    ldr x24, [sp, #336]             // found_rowid
    cbnz x24, 1f
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    add x2, sp, #360
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x24, [sp, #360]
    add x24, x24, #1
1:  mov x0, x19
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov x2, x24
    add x3, sp, #416
    bl SYM(table_put)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret

// mg_pager_event_put(x0=M_CTX *mc, x1=uint32_t *eroots, x2=const STR *issue_id,
//                    x3=const STR *ev_type, x4=const STR *cmt) -> 0 or NOT_MINE
.p2align 2
mg_pager_event_put:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..327]: DB_VAL[11] (264), [sp, #336..351]: STR rec, [sp, #352]: new_id
    mov x19, x0                     // mc
    mov x20, x1                     // eroots
    mov x21, x2                     // issue_id
    mov x22, x3                     // ev_type
    mov x23, x4                     // comment STR*
    ldr x0, [x19, #MC_PAGER]
    ldr x1, [x19, #MC_DB]
    ldr w2, [x1, #DB_ROOT_EVENTS]
    ADDR x3, mg_s_events
    mov x4, #6
    add x5, sp, #352
    bl mg_next_seq
    cbnz x0, 9f

    add x0, sp, #64
    bl mg_dv_null                   // col 0: NULL (INTEGER PRIMARY KEY)
    add x0, sp, #(64 + 1 * DV_SIZE)
    ldp x1, x2, [x21]
    bl mg_dv_text                   // col 1: issue_id
    add x0, sp, #(64 + 2 * DV_SIZE)
    ldp x1, x2, [x22]
    bl mg_dv_text                   // col 2: event_type
    add x0, sp, #(64 + 3 * DV_SIZE)
    ldp x1, x2, [x19, #MC_ACTOR]
    bl mg_dv_text                   // col 3: actor
    add x0, sp, #(64 + 4 * DV_SIZE)
    bl mg_dv_null                   // col 4: old_value
    add x0, sp, #(64 + 5 * DV_SIZE)
    bl mg_dv_null                   // col 5: new_value
    add x0, sp, #(64 + 6 * DV_SIZE)
    ldp x1, x2, [x23]
    bl mg_dv_text_opt               // col 6: comment
    add x0, sp, #(64 + 7 * DV_SIZE)
    ldp x1, x2, [x19, #MC_NOW_RFC]
    bl mg_dv_text                   // col 7: created_at
    add x0, sp, #(64 + 8 * DV_SIZE)
    bl mg_dv_null
    add x0, sp, #(64 + 9 * DV_SIZE)
    bl mg_dv_null
    add x0, sp, #(64 + 10 * DV_SIZE)
    bl mg_dv_null

    add x0, sp, #64
    mov x1, #11
    add x2, sp, #336
    bl SYM(record_make)

    ldr x24, [sp, #352]
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_EVENTS]
    mov x2, x24
    add x3, sp, #336
    bl SYM(table_put)
    cbnz x0, 9f
    // 4 indexes on events
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_E_ISSUE]
    add x2, sp, #(64 + 1 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_E_TYPE]
    add x2, sp, #(64 + 2 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_E_CREATED]
    add x2, sp, #(64 + 7 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x9, [x19, #(MC_ACTOR + 8)]
    cbz x9, 8f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_E_ACTOR]
    add x2, sp, #(64 + 3 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret

// mg_pager_note_cmt_put(x0=M_CTX *mc, x1=const STR *issue_id, x2=const STR *text) -> 0 or NOT_MINE
// Inserts a `br-sync` merge note comment into `comments` + 2 indexes + sqlite_sequence.
.p2align 2
mg_pager_note_cmt_put:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120), [sp, #176..191]: STR rec, [sp, #192]: new_id
    mov x19, x0                     // mc
    mov x20, x1                     // issue_id
    mov x21, x2                     // text
    ldr x0, [x19, #MC_PAGER]
    ldr x1, [x19, #MC_DB]
    ldr w2, [x1, #DB_ROOT_COMMENTS]
    ADDR x3, mg_s_comments
    mov x4, #8
    add x5, sp, #192
    bl mg_next_seq
    cbnz x0, 9f
    add x0, sp, #48
    bl mg_dv_null
    add x0, sp, #(48 + 1 * DV_SIZE)
    ldp x1, x2, [x20]
    bl mg_dv_text
    add x0, sp, #(48 + 2 * DV_SIZE)
    ADDR x1, mg_s_br_sync
    mov x2, #7
    bl mg_dv_text
    add x0, sp, #(48 + 3 * DV_SIZE)
    ldp x1, x2, [x21]
    bl mg_dv_text
    add x0, sp, #(48 + 4 * DV_SIZE)
    ldp x1, x2, [x19, #MC_NOW_RFC]
    bl mg_dv_text
    add x0, sp, #48
    mov x1, #5
    add x2, sp, #176
    bl SYM(record_make)
    ldr x22, [sp, #192]
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_COMMENTS]
    mov x2, x22
    add x3, sp, #176
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_COMMENTS_ISSUE]
    add x2, sp, #(48 + 1 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_COMMENTS_DATE]
    add x2, sp, #(48 + 4 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ---- Clear dirty_issues (table + 2 indexes) ----
// DIRTY_ITEM (48 bytes): rowid, STR id, STR marked_at
#define MDI_ROWID  0
#define MDI_ID     8
#define MDI_MARKED 24
#define MDI_SIZE   48

.p2align 2
mg_dirty_read_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x0
    mov x20, x1                     // M_VEC * of DIRTY_ITEM
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x0, x20
    mov x1, #MDI_SIZE
    bl mg_vec_push
    mov x20, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #MDI_ROWID]
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    add x2, x20, #MDI_ID
    bl mg_str_dup
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    add x2, x20, #MDI_MARKED
    bl mg_str_dup
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_clear_dirty_issues(x0=M_CTX *mc) -> 0 or NOT_MINE
.p2align 2
mg_clear_dirty_issues:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..303]: DB view (256), [sp, #304..327]: M_VEC (24), [sp, #336..383]: DB_VAL[2]
    mov x19, x0
    stp xzr, xzr, [sp, #304]
    str xzr, [sp, #320]
    ldr x0, [x19, #MC_DB]
    ldr x1, [x19, #MC_PAGER]
    add x2, sp, #48
    bl SYM(export_pager_view)
    add x0, sp, #48
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_DIRTY]
    ADDR x2, mg_dirty_read_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldp x20, x21, [sp, #304]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    mov x9, #MDI_SIZE
    madd x9, x22, x9, x20
    add x0, sp, #336
    ldp x1, x2, [x9, #MDI_ID]
    bl mg_dv_text
    mov x9, #MDI_SIZE
    madd x9, x22, x9, x20
    add x0, sp, #(336 + DV_SIZE)
    ldp x1, x2, [x9, #MDI_MARKED]
    bl mg_dv_text
    mov x9, #MDI_SIZE
    madd x9, x22, x9, x20
    ldr x3, [x9, #MDI_ROWID]
    ldr x0, [x19, #MC_PAGER]
    ldr x10, [x19, #MC_DB]
    ldr w1, [x10, #DB_ROOT_IDX_DIRTY_AUTO]
    add x2, sp, #336
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
    mov x9, #MDI_SIZE
    madd x9, x22, x9, x20
    ldr x3, [x9, #MDI_ROWID]
    ldr x0, [x19, #MC_PAGER]
    ldr x10, [x19, #MC_DB]
    ldr w1, [x10, #DB_ROOT_IDX_DIRTY_MARKED]
    add x2, sp, #(336 + DV_SIZE)
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
    mov x9, #MDI_SIZE
    madd x9, x22, x9, x20
    ldr x2, [x9, #MDI_ROWID]
    ldr x0, [x19, #MC_PAGER]
    ldr x10, [x19, #MC_DB]
    ldr w1, [x10, #DB_ROOT_DIRTY]
    bl SYM(table_drop)
    cbnz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// ---- close_metadata delete for tombstoned issue ----
// CM_DROP_CTX: { STR target_id; i64 found_rowid; i64 bypassed; STR recorded_at }
.p2align 2
mg_cm_find_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..223]: DB_VAL[8]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(8 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #8
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ldp x2, x3, [x20]
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [sp, #(32 + 4 * DV_SIZE + DV_INT)]
    str x9, [x20, #24]
    ldr x9, [sp, #(32 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    add x2, x20, #32
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// mg_drop_close_meta(x0=M_CTX *mc, x1=uint32_t *eroots, x2=const STR *issue_id) -> 0 or NOT_MINE
.p2align 2
mg_drop_close_meta:
    sub sp, sp, #432
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..303]: DB view (256), [sp, #304..351]: cm_ctx (48), [sp, #352..423]: DB_VAL[3]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #MC_DB]
    ldr w9, [x9, #DB_ROOT_CLOSE_META]
    cbz w9, 8f
    ldp x9, x10, [x2]
    stp x9, x10, [sp, #304]
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    ldr x0, [x19, #MC_DB]
    ldr x1, [x19, #MC_PAGER]
    add x2, sp, #48
    bl SYM(export_pager_view)
    add x0, sp, #48
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CLOSE_META]
    ADDR x2, mg_cm_find_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x21, [sp, #320]             // found_rowid
    cbz x21, 8f
    // Drop auto index (issue_id, rowid)
    add x0, sp, #352
    ldp x1, x2, [sp, #304]
    bl mg_dv_text
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_AUTO]
    add x2, sp, #352
    mov x3, x21
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
    // Drop recorded_at index
    add x0, sp, #352
    ldp x1, x2, [sp, #336]
    bl mg_dv_text_opt
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_REC]
    add x2, sp, #352
    mov x3, x21
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
    // Drop bypassed partial index if bypassed == 1
    ldr x9, [sp, #328]
    cmp x9, #1
    b.ne 1f
    add x0, sp, #352
    mov x1, #1
    bl mg_dv_int
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_BYP]
    add x2, sp, #352
    mov x3, x21
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
1:  ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CLOSE_META]
    mov x2, x21
    bl SYM(table_drop)
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #432
    ret

// mg_reinsert_dep(x0=M_CTX *mc, x1=uint32_t *eroots, x2=const STR cols[7]) -> 0 or NOT_MINE
// Re-inserts a dangling non-external dependency pruned by change_import's tb_links_prune.
.p2align 2
mg_reinsert_dep:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..215]: DB_VAL[7] (168), [sp, #224..239]: STR rec, [sp, #240]: rowid
    mov x19, x0                     // mc
    mov x20, x1                     // eroots
    mov x21, x2                     // STR[7]
    mov x22, #0
1:  cmp x22, #7
    b.hs 2f
    mov x9, #DV_SIZE
    add x10, sp, #48
    madd x0, x22, x9, x10
    add x9, x21, x22, lsl #4
    ldp x1, x2, [x9]
    bl mg_dv_text
    add x22, x22, #1
    b 1b
2:  add x0, sp, #48
    mov x1, #7
    add x2, sp, #224
    bl SYM(record_make)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_DEPS]
    add x2, sp, #240
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #240]
    add x22, x22, #1
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_DEPS]
    mov x2, x22
    add x3, sp, #224
    bl SYM(table_put)
    cbnz x0, 9f
    // 7 indexes on dependencies:
    // 1. sqlite_autoindex_dependencies_1 (schema 19: issue_id, depends_on_id, type, rowid)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_AUTO]
    add x2, sp, #48
    mov x3, x22
    mov x4, #1
    bl mg_idx3
    cbnz x0, 9f
    // 2. idx_dependencies_issue
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_ISSUE]
    add x2, sp, #(48 + 0 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    // 3. idx_dependencies_depends_on
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_TARGET]
    add x2, sp, #(48 + 1 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    // 4. idx_dependencies_type
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_TYPE]
    add x2, sp, #(48 + 2 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    // 5. idx_dependencies_depends_on_type
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_TARGET_TYPE]
    add x2, sp, #(48 + 1 * DV_SIZE)
    add x3, sp, #(48 + 2 * DV_SIZE)
    mov x4, x22
    mov x5, #1
    bl mg_idx2
    cbnz x0, 9f
    // 6. idx_dependencies_thread WHERE thread_id != ''
    ldr x9, [sp, #(48 + 6 * DV_SIZE + DV_LEN)]
    cbz x9, 3f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_D_THREAD]
    add x2, sp, #(48 + 6 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
3:  // 7. idx_dependencies_blocking WHERE type in blocking types
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    bl SYM(link_kind)
    cbz x0, 8f
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_BLOCKING]
    add x2, sp, #(48 + 1 * DV_SIZE)
    add x3, sp, #(48 + 0 * DV_SIZE)
    mov x4, x22
    mov x5, #1
    bl mg_idx2
    cbnz x0, 9f
    // If type == "blocks", add "<depends_on_id>:unknown" to blocked_issues_cache (if issue active & non-template)!
    ldp x0, x1, [x21, #32]
    ADDR x2, mg_s_blocks
    mov x3, #6
    bl mg_str_eq
    cbz x0, 8f
    mov x0, x19
    add x1, x21, #0                 // issue_id STR*
    add x2, x21, #16                // depends_on_id STR*
    bl mg_blocked_add_dangling
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// ---- Helpers for dangling blocks -> blocked_issues_cache & exact br merge comment IDs ----

// mg_find_bat_cb(x0=DB_ROW*, x1=uint32_t *out_root): finds idx_blocked_issues_cache_blocked_at
.p2align 2
mg_find_bat_cb:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_ix_b_at
    mov x3, #mg_ix_b_at_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// mg_find_issue_active_cb(x0=DB_ROW*, x1=ctx { STR id; uint64_t active }): checks non-terminal & non-template
.p2align 2
mg_find_issue_active_cb:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #16]
    cbnz x9, 8f
    add x0, sp, #48
    mov x1, #(ISSUE_COLS * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(48 + DV_PTR)
    mov x1, x20
    bl mg_str_eq_s
    cbz x0, 8f
    ldr x9, [sp, #(48 + 35 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x9, [sp, #(48 + 35 * DV_SIZE + DV_INT)]
    cbnz x9, 8f
1:  ldr x9, [sp, #(48 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(48 + 7 * DV_SIZE + DV_PTR)]
    bl mg_is_terminal_str
    cbnz x0, 8f
    mov x9, #1
    str x9, [x20, #16]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

// mg_find_bc_row_cb(x0=DB_ROW*, x1=ctx { STR id; i64 rowid; STR blocked_by; STR blocked_at })
.p2align 2
mg_find_bc_row_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #16]
    cbnz x9, 8f
    add x0, sp, #32
    mov x1, #(3 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    mov x1, x20
    bl mg_str_eq_s
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #24
    bl mg_str_dup
1:  ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 2 * DV_SIZE + DV_PTR)]
    add x2, x20, #40
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// mg_pager_view(x0=PAGER *pg, x1=const DB *orig, x2=DB *view): builds live DB view overlaying pager dirty pages
.p2align 2
mg_pager_view:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pg
    mov x20, x1                     // orig
    mov x21, x2                     // view
    mov x0, x21
    mov x1, x20
    mov x2, #DB_SIZE
    bl mg_memcpy
    ldr w22, [x19, #PG_PAGE_COUNT]  // cur_pc
    str x22, [x21, #DB_PAGE_COUNT]
    add x0, x22, #2
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #DB_WAL_TABLE]
    mov x10, x0
    ldr x12, [x20, #DB_WAL_TABLE]
    cbz x12, 2f
    ldr x13, [x20, #DB_PAGE_COUNT]
    cmp x13, x22
    csel x13, x22, x13, hi
    mov x14, #1
1:  cmp x14, x13
    b.hi 2f
    ldr x15, [x12, x14, lsl #3]
    str x15, [x10, x14, lsl #3]
    add x14, x14, #1
    b 1b
2:  ldr w9, [x19, #PG_NDIRTY]
    ldr x12, [x19, #PG_DIRTY]
    ldr x13, [x19, #PG_PAGES]
    mov w14, #0
3:  cmp w14, w9
    b.hs 4f
    ldr w15, [x12, x14, lsl #2]
    cbz w15, 35f
    cmp w15, w22
    b.hi 35f
    ldr x11, [x13, x15, lsl #3]
    str x11, [x10, x15, lsl #3]
35: add w14, w14, #1
    b 3b
4:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_blocked_add_dangling(x0=M_CTX *mc, x1=const STR *issue_id, x2=const STR *target_id) -> 0 or NOT_MINE
.p2align 2
mg_blocked_add_dangling:
    sub sp, sp, #(416 + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:   active_ctx { STR id; u64 active }
    // [sp, #96..151]:  bc_ctx { STR id; i64 rowid; STR blocked_by; STR blocked_at } (56)
    // [sp, #160..183]: M_VEC items (24) of STR
    // [sp, #184..199]: STR marker ("<target>:unknown")
    // [sp, #200..215]: STR new_json
    // [sp, #216..231]: STR new_rec
    // [sp, #232..255]: JSONV tmp (24)
    // [sp, #256..287]: JSONV_ERR tmp (32)
    // [sp, #288..359]: DB_VAL[3] (72)
    // [sp, #368..383]: last_rowid / bat_root
    // [sp, #416..]:    DB view
    mov x19, x0                     // mc
    mov x20, x1                     // issue_id STR*
    mov x21, x2                     // target_id STR*
    add x0, sp, #64
    mov x1, #336
    bl mg_memzero

    // Sync view from pager
    ldr x0, [x19, #MC_PAGER]
    ldr x1, [x19, #MC_DB]
    add x2, sp, #416
    bl mg_pager_view
    cbnz x0, 9f

    // 1. Check issue_id is active & non-template in pager_view
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #64]
    add x0, sp, #416
    ldr w1, [sp, #(416 + DB_ROOT_ISSUES)]
    ADDR x2, mg_find_issue_active_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cbz x9, 8f

    // 2. Build marker = "<target_id>:unknown"
    ldp x22, x23, [x21]
    add x0, x23, #9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x22
    mov x2, x23
    bl mg_memcpy
    add x0, x24, x23
    ADDR x1, mg_s_unk_suf
    mov x2, #8
    bl mg_memcpy
    add x9, x23, #8
    strb wzr, [x24, x9]
    stp x24, x9, [sp, #184]

    // 3. Look up existing blocked_issues_cache row for issue_id
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #96]
    add x0, sp, #416
    ldr w1, [sp, #(416 + DB_ROOT_BLOCKED)]
    ADDR x2, mg_find_bc_row_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 9f

    // 4. Parse existing JSON array (if row existed) into items M_VEC
    ldr x9, [sp, #112]
    cbz x9, 2f
    ldp x0, x1, [sp, #120]
    add x2, sp, #232
    add x3, sp, #256
    bl SYM(jsonv_parse)
    cbnz x0, 2f
    ldr x9, [sp, #232]
    cmp x9, #JV_ARRAY
    b.ne 2f
    ldp x22, x23, [sp, #240]        // JSONV *elems, count
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #24
    madd x10, x24, x9, x22
    ldr x11, [x10, #0]
    cmp x11, #JV_STR
    b.ne 15f
    add x0, sp, #160
    mov x1, #16
    bl mg_vec_push
    mov x9, #24
    madd x10, x24, x9, x22
    ldp x11, x12, [x10, #8]
    stp x11, x12, [x0]
15: add x24, x24, #1
    b 1b

2:  // Add marker if not already present, sort, serialize JSON array
    add x0, sp, #160
    add x1, sp, #184
    bl mg_strvec_has
    cbnz x0, 8f
    add x0, sp, #160
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [sp, #184]
    stp x9, x10, [x0]
    ldp x0, x1, [sp, #160]
    bl mg_strs_sort
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    MG_PUT_C '['
    ldp x23, x24, [sp, #160]
    mov x21, #0
21: cmp x21, x24
    b.hs 22f
    cbz x21, 215f
    MG_PUT_C ','
215: add x9, x23, x21, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 21b
22: MG_PUT_C ']'
    mov x0, x22
    add x1, sp, #200
    bl SYM(out_taken)

    // 5. Build DB_VAL[3] = (issue_id, new_json, blocked_at)
    add x0, sp, #288
    ldp x1, x2, [x20]
    bl mg_dv_text
    add x0, sp, #(288 + DV_SIZE)
    ldp x1, x2, [sp, #200]
    bl mg_dv_text
    ldr x22, [sp, #112]
    cbz x22, 3f
    add x0, sp, #(288 + 2 * DV_SIZE)
    ldp x1, x2, [sp, #136]
    bl mg_dv_text
    add x0, sp, #288
    mov x1, #3
    add x2, sp, #216
    bl SYM(record_make)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    mov x2, x22
    add x3, sp, #216
    bl SYM(table_put)
    cbnz x0, 9f
    b 8f

3:  // Insert new row + 2 indexes
    add x0, sp, #(288 + 2 * DV_SIZE)
    ldp x1, x2, [x19, #MC_NOW_RFC]
    bl mg_dv_text
    add x0, sp, #288
    mov x1, #3
    add x2, sp, #216
    bl SYM(record_make)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    add x2, sp, #368
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #368]
    add x22, x22, #1
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    mov x2, x22
    add x3, sp, #216
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_BLOCKED_AUTO]
    add x2, sp, #288
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    str wzr, [sp, #376]
    add x0, sp, #416
    mov w1, #1
    ADDR x2, mg_find_bat_cb
    add x3, sp, #376
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w1, [sp, #376]
    cbz w1, 8f
    ldr x0, [x19, #MC_PAGER]
    add x2, sp, #(288 + 2 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(416 + DB_SIZE)
    ret

// Live comment entry (24 bytes): { i64 id (0=deleted); STR issue_id; }
// mg_live_cmt_cb(x0=DB_ROW*, x1=ctx { M_VEC live (24); i64 max_id })
.p2align 2
mg_live_cmt_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x20
    mov x1, #24
    bl mg_vec_push
    mov x21, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #0]
    ldr x10, [x20, #24]
    cmp x9, x10
    csel x10, x9, x10, gt
    str x10, [x20, #24]
    ldp x0, x1, [sp, #(48 + DV_SIZE + DV_PTR)]
    add x2, x21, #8
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// mg_assign_merge_comment_ids(x0=M_CTX *mc, x1=M_VEC *ip_rows) -> 0 or NOT_MINE
.p2align 2
mg_assign_merge_comment_ids:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]:  live_ctx { M_VEC live (24); i64 max_id (8) }
    // [sp, #128..159]: seq_ctx { STR name; i64 found_rowid; i64 seq_val }
    mov x19, x0
    mov x20, x1
    add x0, sp, #96
    mov x1, #64
    bl mg_memzero

    ldr x0, [x19, #MC_DB]
    ldr w1, [x0, #DB_ROOT_COMMENTS]
    ADDR x2, mg_live_cmt_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 9f

    ADDR x9, mg_s_comments
    mov x10, #8
    stp x9, x10, [sp, #128]
    ldr x0, [x19, #MC_DB]
    ldr w1, [x0, #DB_ROOT_SEQUENCE]
    cbz w1, 1f
    ADDR x2, mg_seq_find_cb
    add x3, sp, #128
    bl SYM(tree_walk)
    cbnz x0, 9f
1:  ldr x21, [sp, #120]
    ldr x9, [sp, #152]
    cmp x9, x21
    csel x21, x9, x21, gt

    ldp x22, x23, [x20, #MV_P]
    mov x24, #0
2:  cmp x24, x23
    b.hs 8f
    mov x9, #IW_SIZE
    madd x25, x24, x9, x22
    ldp x26, x27, [sp, #(96 + MV_P)]
    mov x28, #0
21: cmp x28, x27
    b.hs 23f
    mov x9, #24
    madd x9, x28, x9, x26
    ldr x10, [x9, #0]
    cbz x10, 22f
    add x0, x9, #8
    add x1, x25, #IW_ID
    bl mg_str_eq_s
    cbz x0, 22f
    mov x9, #24
    madd x9, x28, x9, x26
    str xzr, [x9, #0]
22: add x28, x28, #1
    b 21b

23: ldp x26, x27, [x25, #IW_CMTS]
    mov x28, #0
24: cmp x28, x27
    b.hs 29f
    mov x9, #IWC_SIZE
    madd x9, x28, x9, x26
    ldr x10, [x9, #IWC_NUMBER]
    cmp x10, #0
    b.le 26f
    ldp x11, x12, [sp, #(96 + MV_P)]
    mov x13, #0
25: cmp x13, x12
    b.hs 27f
    mov x14, #24
    madd x14, x13, x14, x11
    ldr x15, [x14, #0]
    cmp x15, x10
    b.eq 26f
    add x13, x13, #1
    b 25b
26: add x21, x21, #1
    mov x10, x21
    b 28f
27: cmp x10, x21
    csel x21, x10, x21, gt
28: mov x9, #IWC_SIZE
    madd x9, x28, x9, x26
    str x10, [x9, #IWC_NUMBER]
    str x10, [sp, #160]
    add x0, sp, #96
    mov x1, #24
    bl mg_vec_push
    ldr x10, [sp, #160]
    str x10, [x0, #0]
    ldp x11, x12, [x25, #IW_ID]
    stp x11, x12, [x0, #8]
    add x28, x28, #1
    b 24b

29: add x24, x24, #1
    b 2b

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// mg_issue_is_exportable(x0=const M_REC *rec, x1=M_CTX *mc) -> 1 if exported, 0 if skipped (ephemeral or expired tombstone)
.p2align 2
mg_issue_is_exportable:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: DATE
    mov x19, x0
    mov x20, x1
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_WISP
    b.ne 8f
    ldp x0, x1, [x19, #I_ID]
    bl mg_has_wisp
    cbnz x0, 8f
    ldr x9, [x20, #MC_HAS_RET]
    cbz x9, 7f
    mov x0, x19
    bl mg_is_tombstone
    cbz x0, 7f
    ldp x0, x1, [x19, #I_DELETED_AT]
    cbz x0, 7f
    add x2, sp, #32
    bl SYM(date_read)
    cbnz x0, 7f
    // Expired if deleted_at < now - retention_days * 86400
    ldr x9, [x20, #MC_RET_DAYS]
    movz x10, #0x5180
    movk x10, #0x1, lsl #16         // 86400
    mul x9, x9, x10
    ldr x10, [x20, #MC_NOW]
    sub x10, x10, x9                // cutoff_sec
    ldr w11, [x20, #(MC_NOW + 8)]   // cutoff_ns
    ldr x0, [sp, #32]
    ldr w1, [sp, #40]
    mov x2, x10
    mov w3, w11
    bl mg_date_cmp
    tbnz x0, #63, 8f                // deleted_at < cutoff -> expired!
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_format_bypass_extra(x0=const M_REC *rec, x1=STR *out): formats bypass JSON suffix or {0,0}
.p2align 2
mg_format_bypass_extra:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [x20]
    ldr x9, [x19, #MR_BYPASS]
    cbz x9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    MG_PUT mg_by_pol
    ldr x0, [x19, #MR_BY_REASON]
    ldr x1, [x19, #(MR_BY_REASON + 8)]
    cbz x0, 1f
    MG_PUT mg_by_reason
    ldr x0, [x19, #MR_BY_REASON]
    ldr x1, [x19, #(MR_BY_REASON + 8)]
    bl SYM(out_quoted)
1:  ldr x0, [x19, #MR_BY_GATES]
    ldr x1, [x19, #(MR_BY_GATES + 8)]
    cbz x0, 2f
    cbz x1, 2f
    MG_PUT mg_by_gates
    ldr x0, [x19, #MR_BY_GATES]
    ldr x1, [x19, #(MR_BY_GATES + 8)]
    bl SYM(out_bytes)
2:  mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_export_rows_to_jsonl(x0=M_CTX *mc, x1=const M_VEC *rows of M_REC *, x2=STR *jsonl_out, x3=STR *row_hashes_out) -> 0 or NOT_MINE
// Exports all exportable rows in sorted order via export_line_extra, and builds jsonl_row_hashes JSON object.
.p2align 2
mg_export_rows_to_jsonl:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_BUF jsonl_buf (24)
    // [sp, #120..143]: M_BUF rh_buf (24)
    // [sp, #144..159]: STR extra
    // [sp, #160..175]: STR line_str
    // [sp, #176..207]: sha256[32]
    // [sp, #208..239]: saved outs: jsonl_out[208], rh_out[216], rh_first[224]
    mov x19, x0                     // mc
    mov x20, x1                     // rows M_VEC*
    str x2, [sp, #208]
    str x3, [sp, #216]
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    mov x9, #1
    str x9, [sp, #224]              // rh_first = 1
    add x0, sp, #120
    mov x1, #'{'
    bl mg_buf_byte

    ldp x21, x22, [x20, #MV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    ldr x24, [x21, x23, lsl #3]     // M_REC *
    mov x0, x24
    mov x1, x19
    bl mg_issue_is_exportable
    cbz x0, 7f
    mov x0, x24
    add x1, sp, #144
    bl mg_format_bypass_extra
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    mov x0, x24
    ldr x9, [sp, #152]
    add x1, sp, #144
    cmp x9, #0
    csel x1, xzr, x1, eq
    bl SYM(export_line_extra)
    cbnz x0, 9f
    mov x0, x26
    add x1, sp, #160
    bl SYM(out_taken)
    // Append line + '\n' to jsonl_buf
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl mg_buf_append
    add x0, sp, #96
    mov x1, #10
    bl mg_buf_byte
    // Compute SHA-256 of line (WITHOUT trailing '\n', matching jsonl_row_hashes in br!)
    ldp x0, x1, [sp, #160]
    add x2, sp, #176
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x27, x0
    add x0, sp, #176
    mov x1, x27
    bl SYM(hex32)
    // Append to rh_buf: ("," if !first) + quoted(id) + ":" + "\"" + hex64 + "\""
    ldr x9, [sp, #224]
    cbnz x9, 2f
    add x0, sp, #120
    mov x1, #','
    bl mg_buf_byte
2:  str xzr, [sp, #224]
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_quoted)
    mov x0, x26
    add x1, sp, #160
    bl SYM(out_taken)
    add x0, sp, #120
    ldp x1, x2, [sp, #160]
    bl mg_buf_append
    add x0, sp, #120
    mov x1, #':'
    bl mg_buf_byte
    add x0, sp, #120
    mov x1, #'"'
    bl mg_buf_byte
    add x0, sp, #120
    mov x1, x27
    mov x2, #64
    bl mg_buf_append
    add x0, sp, #120
    mov x1, #'"'
    bl mg_buf_byte
7:  add x23, x23, #1
    b 1b

8:  add x0, sp, #120
    mov x1, #'}'
    bl mg_buf_byte
    ldr x9, [sp, #208]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    ldr x9, [sp, #216]
    cbz x9, 85f
    ldp x10, x11, [sp, #120]
    stp x10, x11, [x9]
85: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// mg_compute_child_counters(x0=const M_VEC *final_rows, x1=const M_VEC *eph_ids, x2=M_VEC *out_counters of 32B {STR parent; u64 max})
.p2align 2
mg_compute_child_counters:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR parent
    mov x19, x0                     // final_rows
    mov x20, x1                     // eph_ids
    mov x21, x2                     // out_counters (32B entries)
    // Helper inline loop over 2 lists (pass=0: final_rows, pass=1: eph_ids)
    mov x22, #0
1:  cmp x22, #2
    b.hs 9f
    cbnz x22, 11f
    ldp x23, x24, [x19, #MV_P]
    b 12f
11: ldp x23, x24, [x20, #MV_P]
12: mov x25, #0
2:  cmp x25, x24
    b.hs 8f
    cbnz x22, 21f
    ldr x9, [x23, x25, lsl #3]      // M_REC *
    ldp x10, x11, [x9, #I_ID]
    b 22f
21: add x9, x23, x25, lsl #4        // STR *
    ldp x10, x11, [x9]
22: // Find last '.' in id[0..x11]
    mov x12, x11
3:  cbz x12, 7f
    sub x12, x12, #1
    ldrb w13, [x10, x12]
    cmp w13, #'.'
    b.ne 3b
    // Parse digits after '.' (must be non-empty all digits)
    add x13, x12, #1
    cmp x13, x11
    b.hs 7f
    mov x26, #0
4:  cmp x13, x11
    b.hs 45f
    ldrb w14, [x10, x13]
    sub w14, w14, #'0'
    cmp w14, #10
    b.hs 7f
    mov x15, #10
    madd x26, x26, x15, x14
    add x13, x13, #1
    b 4b
45: // parent = (x10, x12), child_num = x26
    cbz x12, 7f
    stp x10, x12, [sp, #80]
    mov x0, x21
    add x1, sp, #80
    bl mg_kv_find
    cbz x0, 6f
    ldr x9, [x0, #16]
    cmp x26, x9
    csel x9, x26, x9, hi
    str x9, [x0, #16]
    b 7f
6:  mov x0, x21
    mov x1, #32
    bl mg_vec_push
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0, #0]
    str x26, [x0, #16]
7:  add x25, x25, #1
    b 2b
8:  add x22, x22, #1
    b 1b
9:  // Sort counters by parent ID
    ldp x23, x24, [x21, #MV_P]
    cmp x24, #2
    b.lo 99f
    mov x25, #1
91: cmp x25, x24
    b.hs 99f
    mov x26, x25
92: cbz x26, 94f
    sub x22, x26, #1
    add x0, x23, x22, lsl #5
    add x1, x23, x26, lsl #5
    bl mg_str_cmp
    cmp x0, #0
    b.le 94f
    add x9, x23, x22, lsl #5
    add x10, x23, x26, lsl #5
    ldp x11, x12, [x9]
    ldp x13, x14, [x10]
    stp x13, x14, [x9]
    stp x11, x12, [x10]
    ldp x11, x12, [x9, #16]
    ldp x13, x14, [x10, #16]
    stp x13, x14, [x9, #16]
    stp x11, x12, [x10, #16]
    mov x26, x22
    b 92b
94: add x25, x25, #1
    b 91b
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// mg_insert_close_meta_bypass(x0=M_CTX *mc, x1=uint32_t *eroots, x2=const M_REC *rec) -> 0 or NOT_MINE
// INSERT OR IGNORE into close_metadata (issue_id, bypassed_policy=1, bypass_reason, policy_gates_fired, recorded_at)
.p2align 2
mg_insert_close_meta_bypass:
    sub sp, sp, #576
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..303]: DB view (256), [sp, #304..351]: cm_find_ctx (48),
    // [sp, #352..543]: DB_VAL[8] (192), [sp, #544..559]: STR rec, [sp, #560]: rowid
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #MC_DB]
    ldr w9, [x9, #DB_ROOT_CLOSE_META]
    cbz w9, 8f
    // Check if row already exists (INSERT OR IGNORE)
    ldp x9, x10, [x21, #I_ID]
    stp x9, x10, [sp, #304]
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    ldr x0, [x19, #MC_DB]
    ldr x1, [x19, #MC_PAGER]
    add x2, sp, #48
    bl SYM(export_pager_view)
    add x0, sp, #48
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CLOSE_META]
    ADDR x2, mg_cm_find_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #320]
    cbnz x9, 8f                     // already exists -> ignore!

    // Build DB_VAL[8]: (issue_id, NULL, NULL, NULL, 1, bypass_reason, policy_gates_fired, now_rfc)
    add x0, sp, #352
    ldp x1, x2, [x21, #I_ID]
    bl mg_dv_text
    add x0, sp, #(352 + 1 * DV_SIZE)
    bl mg_dv_null
    add x0, sp, #(352 + 2 * DV_SIZE)
    bl mg_dv_null
    add x0, sp, #(352 + 3 * DV_SIZE)
    bl mg_dv_null
    add x0, sp, #(352 + 4 * DV_SIZE)
    mov x1, #1
    bl mg_dv_int
    add x0, sp, #(352 + 5 * DV_SIZE)
    ldr x1, [x21, #MR_BY_REASON]
    ldr x2, [x21, #(MR_BY_REASON + 8)]
    bl mg_dv_text_opt
    add x0, sp, #(352 + 6 * DV_SIZE)
    ldr x1, [x21, #MR_BY_GATES]
    ldr x2, [x21, #(MR_BY_GATES + 8)]
    bl mg_dv_text_opt
    add x0, sp, #(352 + 7 * DV_SIZE)
    ldp x1, x2, [x19, #MC_NOW_RFC]
    bl mg_dv_text
    add x0, sp, #352
    mov x1, #8
    add x2, sp, #544
    bl SYM(record_make)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CLOSE_META]
    add x2, sp, #560
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #560]
    add x22, x22, #1
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CLOSE_META]
    mov x2, x22
    add x3, sp, #544
    bl SYM(table_put)
    cbnz x0, 9f
    // 3 indexes on close_metadata
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_AUTO]
    add x2, sp, #(352 + 0 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_REC]
    add x2, sp, #(352 + 7 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #MR_CM_BYP]
    add x2, sp, #(352 + 4 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #576
    ret

// mg_stat_jsonl_meta(x0=const char *jsonl_path, x1=const STR *hex64, x2=STR *mtime_out, x3=STR *size_out, x4=STR *witness_out) -> 0 or NOT_MINE
.p2align 2
mg_stat_jsonl_meta:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: DATE mtime, [sp, #80..95]: scratch bytes, [sp, #112..]: STAT_STRUCT
    mov x19, x1                     // hex64
    mov x20, x2                     // mtime_out
    mov x21, x3                     // size_out
    mov x22, x4                     // witness_out
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x23, x0                     // fd
    add x1, sp, #112
    bl SYM(sys_fstat)
    mov x24, x0
    mov x0, x23
    bl SYM(sys_close)
    cbnz x24, 9f
    // mtime (sec, nsec) -> RFC3339+00:00
    ldr x9, [sp, #(112 + STAT_MTIME_OFF)]
    ldr x10, [sp, #(112 + STAT_MTIME_OFF + 8)]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    mov x1, x20
    bl mg_fmt_rfc_plus
    // size -> decimal string
    ldr x0, [sp, #(112 + STAT_SIZE_OFF)]
    mov x1, x21
    bl mg_u64_to_str
    // witness: "v1;<hex64>;<size>;<mtime>;<ctime_sec>.<ctime_ns>;<dev>;<ino>"
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    mov w0, #'v'
    strb w0, [sp, #80]
    mov w0, #'1'
    strb w0, [sp, #81]
    mov w0, #';'
    strb w0, [sp, #82]
    mov w0, #'.'
    strb w0, [sp, #83]
    add x0, sp, #80
    mov x1, #3
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    add x0, sp, #82
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    add x0, sp, #82
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    add x0, sp, #82
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(112 + STAT_CTIME_OFF)]
    bl SYM(out_i64)
    add x0, sp, #83
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(112 + STAT_CTIME_OFF + 8)]
    bl SYM(out_u64)
    add x0, sp, #82
    mov x1, #1
    bl SYM(out_bytes)
#ifdef OS_MAC
    ldrsw x0, [sp, #112]
#else
    ldr x0, [sp, #112]
#endif
    bl SYM(out_u64)
    add x0, sp, #82
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(112 + STAT_INO_OFF)]
    bl SYM(out_u64)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// mg_apply_and_commit(x0=M_CTX *mc) -> 0 ok, >0 emitted error status, or NOT_MINE
.p2align 2
mg_apply_and_commit:
    sub sp, sp, #864
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    // [sp, #96..207]:  IMPORT_PLAN (112)
    // [sp, #208..271]: CHANGE (64)
    // [sp, #272..303]: uint32_t eroots[8] (32)
    // [sp, #304..327]: ip_rows M_VEC of IMPORT_ROW (24)
    // [sp, #328..351]: ip_counters M_VEC of 32B (24)
    // [sp, #352..375]: ip_before M_VEC of M_KV (24)
    // [sp, #376..399]: ip_behind M_VEC of M_KV (24)
    // [sp, #400..423]: post_rows M_VEC of M_REC * (24)
    // [sp, #424..447]: post_eph M_VEC of STR (24)
    // [sp, #448..703]: DB view (256)
    // [sp, #704..735]: sha256[32]
    // [sp, #736..751]: STR hex64
    // [sp, #752..767]: STR mtime
    // [sp, #768..783]: STR size_s
    // [sp, #784..799]: STR fast_w
    // [sp, #800..815]: STR key_tmp
    // [sp, #816..831]: STR val_tmp
    // [sp, #832..847]: STR ev_type_tmp
    // [sp, #848..863]: STR ev_cmt_tmp
    mov x19, x0                     // mc
    add x0, sp, #96
    mov x1, #352
    bl mg_memzero

    // 1. Build MC_FINAL_ROWS = kept_recs + tombstoned deleted local issues
    ldr x20, [x19, #(MC_KEPT + MV_P)]
    ldr x21, [x19, #((MC_KEPT + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    add x0, x19, #MC_FINAL_ROWS
    mov x1, #8
    bl mg_vec_push
    ldr x9, [x20, x22, lsl #3]
    str x9, [x0]
    add x22, x22, #1
    b 1b

2:  ldr x20, [x19, #(MC_DELETED + MV_P)]
    ldr x21, [x19, #((MC_DELETED + MV_P) + 8)]
    mov x22, #0
21: cmp x22, x21
    b.hs 3f
    add x23, x20, x22, lsl #4       // STR *did
    add x0, x19, #MC_LEFT
    mov x1, x23
    bl mg_find_rec
    cbz x0, 29f
    bl mg_clone_rec
    mov x24, x0                     // prev clone
    mov x0, x24
    bl mg_is_tombstone
    cbnz x0, 25f                    // already tombstone -> keep as unchanged!
    // Mark tombstoned by merge
    ldr x25, [x24, #MR_FLAGS]
    orr x25, x25, #MF_DELETED
    orr x25, x25, #MF_CHANGED
    mov x0, x24
    bl mg_is_closed
    cbz x0, 22f
    orr x25, x25, #MF_WAS_TERMINAL
22: str x25, [x24, #MR_FLAGS]
    // original_type = prev.issue_type, status = "tombstone", deleted_at = now_z, deleted_by = actor, delete_reason = "merge deletion", updated_at = now
    ldp x9, x10, [x24, #I_TYPE]
    stp x9, x10, [x24, #I_ORIGINAL_TYPE]
    ADDR x9, mg_s_tombstone
    mov x10, #9
    stp x9, x10, [x24, #I_STATUS]
    ldr w9, [x24, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x24, #I_BITS]
    ldp x9, x10, [x19, #MC_NOW_Z]
    stp x9, x10, [x24, #I_DELETED_AT]
    stp x9, x10, [x24, #I_UPDATED_AT]
    ldr x9, [x19, #MC_NOW]
    ldr w10, [x19, #(MC_NOW + 8)]
    str x9, [x24, #I_UPDATED_SEC]
    str w10, [x24, #I_UPDATED_NS]
    ldp x9, x10, [x19, #MC_ACTOR]
    stp x9, x10, [x24, #I_DELETED_BY]
    ADDR x9, mg_s_merge_del
    mov x10, #14
    stp x9, x10, [x24, #I_DELETE_REASON]
    str xzr, [x24, #MR_BYPASS]
    str xzr, [x24, #MR_BY_REASON]
    str xzr, [x24, #(MR_BY_REASON + 8)]
    str xzr, [x24, #MR_BY_GATES]
    str xzr, [x24, #(MR_BY_GATES + 8)]
    // Compute tombstone content_hash
    mov x0, x24
    add x1, x24, #MR_CHASH
    bl mg_content_hash
25: add x0, x19, #MC_FINAL_ROWS
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
29: add x22, x22, #1
    b 21b

3:  add x0, x19, #MC_FINAL_ROWS
    bl mg_sort_recs

    // 2. Validate unstored issues BEFORE modifying anything!
    mov x0, x19
    bl mg_validate_unstored
    cmn x0, #2
    b.ne .Lmac_ret

    // 3. Check history_ready if old issues.jsonl exists
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 4f
    add x0, x19, #MC_SETUP
    bl SYM(history_ready)
    cbz x0, 4f
    ldr x9, [x19, #MC_NO_DB]
    cbz x9, .Lmac_nm
    mov x1, x0
    add x0, x19, #MC_SETUP
    bl SYM(history_failed)
    b .Lmac_ret

4:  // 4. Branch: --no-db vs DB mode
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, .Lmac_nodb

    // ---- DB mode: build IMPORT_PLAN and apply to PAGER ----
    // 4a. Scan sqlite_master for extra index roots
    ldr x0, [x19, #MC_DB]
    mov w1, #1
    ADDR x2, mg_extra_roots_cb
    add x3, sp, #272
    bl SYM(tree_walk)
    cbnz x0, .Lmac_nm

    // 4b. Open pager
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_PAGER]
    mov x1, x0
    ldr x0, [x19, #MC_DB]
    bl SYM(pager_open)
    cbnz x0, .Lmac_nm

    // 4c. Populate ip_rows (changed or deleted rows) & MC_CERTS (all exportable rows)
    ldr x20, [x19, #(MC_FINAL_ROWS + MV_P)]
    ldr x21, [x19, #((MC_FINAL_ROWS + MV_P) + 8)]
    mov x22, #0
41: cmp x22, x21
    b.hs 48f
    ldr x23, [x20, x22, lsl #3]     // M_REC *rec
    // Export certificate if exportable
    mov x0, x23
    mov x1, x19
    bl mg_issue_is_exportable
    cbz x0, 42f
    add x0, x19, #MC_CERTS
    mov x1, #MKV_SIZE
    bl mg_vec_push
    mov x24, x0
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x24, #MKV_K]
    mov x0, x23
    add x1, x24, #MKV_V
    bl mg_export_hash

42: ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_CHANGED
    b.eq 47f

    // Build IMPORT_ROW for rec!
    add x0, sp, #304
    mov x1, #IW_SIZE
    bl mg_vec_push
    mov x24, x0                     // IMPORT_ROW *iw
    // IW_KIND: IW_IN_PLACE if ID existed in MC_ORIG_LEFT or as an ephemeral issue, else IW_NEW
    add x0, x19, #MC_ORIG_LEFT
    mov x1, x23
    bl mg_find_rec
    cbnz x0, 421f
    add x0, x19, #MC_EPH_IDS
    mov x1, x23
    bl mg_strvec_has
421: cmp x0, #0
    mov w9, #IW_NEW
    mov w10, #IW_IN_PLACE
    csel w9, w10, w9, ne
    str w9, [x24, #IW_KIND]
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x24, #IW_ID]

    // Build DB_VAL[39]
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [x24, #IW_VALS]
    mov x2, x0
    mov x0, x23
    add x1, x19, #MC_NOW
    bl mg_build_issue_vals
    cbnz x0, .Lmac_nm

    // Labels (deduped sorted copy so PRIMARY KEY (issue_id, label) never collides)
    ldr w25, [x23, #I_NLABELS]
    cbz w25, 43f
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x26, x0
    ldr x1, [x23, #I_LABELS]
    lsl x2, x25, #4
    bl mg_memcpy
    mov x0, x26
    mov x1, x25
    bl mg_strs_sort
    mov x27, #1
    mov x28, #1
421: cmp x28, x25
    b.hs 425f
    sub x9, x27, #1
    add x0, x26, x9, lsl #4
    add x1, x26, x28, lsl #4
    bl mg_str_eq_s
    cbnz x0, 422f
    add x9, x26, x28, lsl #4
    ldp x10, x11, [x9]
    add x9, x26, x27, lsl #4
    stp x10, x11, [x9]
    add x27, x27, #1
422: add x28, x28, #1
    b 421b
425: stp x26, x27, [x24, #IW_LABELS]

43: // Dependencies: build deduplicated IWL_SIZE entries (STR[7] each)
    ldr w25, [x23, #I_NDEPS]
    cbz w25, 45f
    mov x9, #IWL_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // IWL array
    mov x27, #0                     // out count
    mov x28, #0                     // in index
431: cmp x28, x25
    b.hs 445f
    ldr x9, [x23, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x9, x28, x10, x9           // DEP *d
    str x9, [sp, #800]
    // Dedup on schema-19 PRIMARY KEY (issue_id, depends_on_id, type)
    mov x11, #0
432: cmp x11, x27
    b.hs 435f
    str x11, [sp, #808]
    mov x10, #IWL_SIZE
    madd x0, x11, x10, x26
    add x0, x0, #16                 // depends_on_id
    ldr x9, [sp, #800]
    add x1, x9, #D_TARGET
    bl mg_str_eq_s
    cbz x0, 433f
    ldr x11, [sp, #808]
    mov x10, #IWL_SIZE
    madd x0, x11, x10, x26
    add x0, x0, #32                 // type
    ldr x9, [sp, #800]
    add x1, x9, #D_TYPE
    bl mg_str_eq_s
    cbnz x0, 44f
433: ldr x11, [sp, #808]
    add x11, x11, #1
    b 432b
435: mov x10, #IWL_SIZE
    madd x11, x27, x10, x26         // dst STR[7]
    ldr x9, [sp, #800]
    ldp x0, x1, [x9, #D_ISSUE_ID]
    stp x0, x1, [x11, #0]
    ldp x0, x1, [x9, #D_TARGET]
    stp x0, x1, [x11, #16]
    ldp x0, x1, [x9, #D_TYPE]
    stp x0, x1, [x11, #32]
    // created_at formatted as +00:00
    ldr x0, [x9, #D_CREATED_SEC]
    ldr w1, [x9, #D_CREATED_NS]
    str x0, [sp, #816]
    str w1, [sp, #824]
    str wzr, [sp, #828]
    str x11, [sp, #808]
    add x0, sp, #816
    add x1, x11, #48
    bl mg_fmt_rfc_plus
    ldr x11, [sp, #808]
    ldr x9, [sp, #800]
    // created_by (default "import")
    ldp x0, x1, [x9, #D_CREATED_BY]
    cbnz x0, 436f
    ADDR x0, mg_s_import
    mov x1, #6
436: stp x0, x1, [x11, #64]
    // metadata (default "{}")
    ldp x0, x1, [x9, #D_METADATA]
    cbnz x0, 437f
    ADDR x0, mg_s_empty_obj
    mov x1, #2
437: stp x0, x1, [x11, #80]
    // thread_id (default "")
    ldp x0, x1, [x9, #D_THREAD]
    cbnz x0, 438f
    ADDR x0, mg_s_dot
    mov x1, #0
438: stp x0, x1, [x11, #96]
    add x27, x27, #1
44: add x28, x28, #1
    b 431b
445: stp x26, x27, [x24, #IW_LINKS]

45: // Comments: build IWC_SIZE entries (excluding br-sync merge note, inserted after change_import!)
    ldr w25, [x23, #I_NCOMMENTS]
    cbz w25, 47f
    mov x9, #IWC_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0
    mov x28, #0
451: cmp x28, x25
    b.hs 46f
    ldr x9, [x23, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x9, x28, x10, x9           // COMMENT *c
    mov x10, #IWC_SIZE
    madd x11, x28, x10, x26         // IWC *dst
    ldr x0, [x9, #C_GIVEN]
    str x0, [x11, #IWC_NUMBER]
    ldp x0, x1, [x9, #C_ISSUE_ID]
    stp x0, x1, [x11, #(IWC_TEXTS + 0)]
    ldp x0, x1, [x9, #C_AUTHOR]
    stp x0, x1, [x11, #(IWC_TEXTS + 16)]
    ldp x0, x1, [x9, #C_TEXT]
    stp x0, x1, [x11, #(IWC_TEXTS + 32)]
    // created_at formatted as +00:00
    ldr x0, [x9, #C_ORDER]
    ldr w1, [x9, #(C_ORDER + 8)]
    str x0, [sp, #816]
    str w1, [sp, #824]
    str wzr, [sp, #828]
    add x0, sp, #816
    add x1, x11, #(IWC_TEXTS + 48)
    bl mg_fmt_rfc_plus
    add x28, x28, #1
    b 451b
46: stp x26, x25, [x24, #IW_CMTS]

47: add x22, x22, #1
    b 41b

48: // 4c2. Pre-assign exact br 0.7.6 per-issue comment rowids before change_import!
    mov x0, x19
    add x1, sp, #304
    bl mg_assign_merge_comment_ids
    cbnz x0, .Lmac_nm

    // 4d. Compute child counters across all final_rows + eph_ids
    add x0, x19, #MC_FINAL_ROWS
    add x1, x19, #MC_EPH_IDS
    add x2, sp, #328
    bl mg_compute_child_counters

    // 4e. Build ip_before (delete import_omitted_ids, purged_ids_pending_export, sync_merge_pending_v2)
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_omitted
    mov x10, #mg_mk_omitted_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_purged
    mov x10, #mg_mk_purged_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_mp2
    mov x10, #mg_mk_mp2_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]

    // 4f. Build ip_behind (needs_flush=false, last_export_time=now_rfc, jsonl_row_receipt_version=1, jsonl_unimported_source=false)
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_nflush
    mov x10, #mg_mk_nflush_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_last_exp
    mov x10, #mg_mk_last_exp_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #MC_NOW_RFC]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_rver
    mov x10, #mg_mk_rver_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_one
    mov x10, #1
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_unimp
    mov x10, #mg_mk_unimp_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]

    // 4g. Assemble IMPORT_PLAN & CHANGE, call change_import!
    add x24, sp, #96                // IMPORT_PLAN
    ldp x9, x10, [sp, #(304 + MV_P)]
    stp x9, x10, [x24, #IP_ROWS]
    ldr x9, [x19, #(MC_CERTS + MV_P)]
    ldr x10, [x19, #((MC_CERTS + MV_P) + 8)]
    stp x9, x10, [x24, #IP_CERTS]
    ldp x9, x10, [sp, #(352 + MV_P)]
    stp x9, x10, [x24, #IP_BEFORE]
    ldp x9, x10, [sp, #(376 + MV_P)]
    stp x9, x10, [x24, #IP_BEHIND]
    ldp x9, x10, [sp, #(328 + MV_P)]
    stp x9, x10, [x24, #IP_COUNTERS]
    str xzr, [x24, #IP_ONLY_SKIPS]  // always rewrite export_hashes to exact MC_CERTS!
    str xzr, [x24, #IP_PACKED]      // sync --merge does NOT compact/bump schema cookie!

    add x25, sp, #208               // CHANGE
    ldr x9, [x19, #MC_PAGER]
    ldr x10, [x19, #MC_DB]
    stp x9, x10, [x25, #CH_PAGER]
    add x9, x19, #MC_SETUP
    str x9, [x25, #CH_SETUP]
    ldp x9, x10, [x19, #MC_ACTOR]
    stp x9, x10, [x25, #CH_ACTOR]
    ldp x9, x10, [x19, #MC_NOW]
    stp x9, x10, [x25, #CH_NOW]
    str xzr, [x25, #CH_WISH]

    mov x0, x25
    mov x1, x24
    bl SYM(change_import)
    cbnz x0, .Lmac_nm

    // 4h. If change_import pruned dangling deps (IP_PRUNED > 0), re-insert them (merge keeps dangling deps!)
    ldr x9, [sp, #(96 + IP_PRUNED)]
    cbz x9, 5f
    ldp x20, x21, [sp, #(304 + MV_P)]   // IMPORT_ROW *, count
    mov x22, #0
481: cmp x22, x21
    b.hs 5f
    mov x9, #IW_SIZE
    madd x23, x22, x9, x20
    ldp x24, x25, [x23, #IW_LINKS]
    mov x26, #0
482: cmp x26, x25
    b.hs 489f
    mov x9, #IWL_SIZE
    madd x27, x26, x9, x24          // STR[7] link
    ldp x0, x1, [x27, #16]          // target
    bl mg_starts_external
    cbnz x0, 488f
    add x0, x19, #MC_FINAL_ROWS
    add x1, x27, #16
    bl mg_find_rec
    cbnz x0, 488f
    add x0, x19, #MC_EPH_IDS
    add x1, x27, #16
    bl mg_strvec_has
    cbnz x0, 488f
    // Was pruned -> re-insert!
    mov x0, x19
    add x1, sp, #272
    mov x2, x27
    bl mg_reinsert_dep
    cbnz x0, .Lmac_nm
488: add x26, x26, #1
    b 482b
489: add x22, x22, #1
    b 481b

5:  // 4i. Clear dirty_issues
    mov x0, x19
    bl mg_clear_dirty_issues
    cbnz x0, .Lmac_nm

    // 4j. Tombstones: drop close_metadata + insert `deleted` events (if !MF_WAS_TERMINAL)
    ldr x20, [x19, #(MC_FINAL_ROWS + MV_P)]
    ldr x21, [x19, #((MC_FINAL_ROWS + MV_P) + 8)]
    mov x22, #0
51: cmp x22, x21
    b.hs 55f
    ldr x23, [x20, x22, lsl #3]
    ldr x24, [x23, #MR_FLAGS]
    tst x24, #MF_DELETED
    b.eq 54f
    mov x0, x19
    add x1, sp, #272
    mov x2, x23
    bl mg_drop_close_meta
    cbnz x0, .Lmac_nm
    tst x24, #MF_WAS_TERMINAL
    b.ne 54f
    ADDR x9, mg_s_deleted
    mov x10, #7
    str x9, [sp, #832]
    str x10, [sp, #(832 + 8)]
    ADDR x9, mg_s_del_ev_cmt
    mov x10, #29
    str x9, [sp, #848]
    str x10, [sp, #(848 + 8)]
    mov x0, x19
    add x1, sp, #272
    mov x2, x23
    add x3, sp, #832
    add x4, sp, #848
    bl mg_pager_event_put
    cbnz x0, .Lmac_nm
54: add x22, x22, #1
    b 51b

55: // 4k. Changed kept rows with bypassed_policy==1: INSERT OR IGNORE into close_metadata
    mov x22, #0
56: cmp x22, x21
    b.hs 6f
    ldr x23, [x20, x22, lsl #3]
    ldr x24, [x23, #MR_FLAGS]
    tst x24, #MF_CHANGED
    b.eq 57f
    tst x24, #MF_DELETED
    b.ne 57f
    ldr x9, [x23, #MR_BYPASS]
    cbz x9, 57f
    mov x0, x19
    add x1, sp, #272
    mov x2, x23
    bl mg_insert_close_meta_bypass
    cbnz x0, .Lmac_nm
57: add x22, x22, #1
    b 56b

6:  // 4l. Merge notes (in sorted ID order): insert `br-sync` comment + `commented` event!
    ldr x20, [x19, #(MC_NOTES + MV_P)]
    ldr x21, [x19, #((MC_NOTES + MV_P) + 8)]
    mov x22, #0
61: cmp x22, x21
    b.hs 7f
    mov x9, #MN_SIZE
    madd x23, x22, x9, x20          // M_NOTE *
    mov x0, x19
    add x1, x23, #MN_ID
    add x2, x23, #MN_TEXT
    bl mg_pager_note_cmt_put
    cbnz x0, .Lmac_nm
    ADDR x9, mg_s_commented
    mov x10, #9
    str x9, [sp, #832]
    str x10, [sp, #(832 + 8)]
    mov x0, x19
    add x1, sp, #272
    add x2, x23, #MN_ID
    add x3, sp, #832
    add x4, x23, #MN_TEXT
    bl mg_pager_event_put
    cbnz x0, .Lmac_nm
    add x22, x22, #1
    b 61b

7:  // 4m. Re-hydrate post-merge DB view from PAGER and export exact final JSONL + row_hashes!
    ldr x0, [x19, #MC_DB]
    ldr x1, [x19, #MC_PAGER]
    add x2, sp, #448
    bl SYM(export_pager_view)
    mov x0, x19
    add x1, sp, #448
    add x2, sp, #400                // post_rows
    add x3, sp, #424                // post_eph
    bl mg_hydrate_db
    cbnz x0, .Lmac_nm
    mov x0, x19
    add x1, sp, #400
    add x2, x19, #MC_FINAL_JSONL
    add x3, x19, #MC_ROW_HASHES
    bl mg_export_rows_to_jsonl
    cbnz x0, .Lmac_nm

    // 4n. Compute jsonl_content_hash & upsert jsonl_content_hash + jsonl_row_hashes into metadata
    ldr x0, [x19, #MC_FINAL_JSONL]
    ldr x1, [x19, #(MC_FINAL_JSONL + 8)]
    add x2, sp, #704
    bl SYM(jsonl_content_hash)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x26, x0
    add x0, sp, #704
    mov x1, x26
    bl SYM(hex32)
    strb wzr, [x26, #64]
    mov x9, #64
    str x26, [sp, #736]
    str x9, [sp, #(736 + 8)]
    ADDR x9, mg_mk_chash
    mov x10, #mg_mk_chash_len
    str x9, [sp, #800]
    str x10, [sp, #(800 + 8)]
    add x0, sp, #208
    add x1, sp, #800
    add x2, sp, #736
    bl SYM(change_metadata)
    cbnz x0, .Lmac_nm
    ADDR x9, mg_mk_rhashes
    mov x10, #mg_mk_rhashes_len
    str x9, [sp, #800]
    str x10, [sp, #(800 + 8)]
    add x0, sp, #208
    add x1, sp, #800
    add x2, x19, #MC_ROW_HASHES
    bl SYM(change_metadata)
    cbnz x0, .Lmac_nm

    // 4o. Crash-safe commit: history_keep -> pager_commit (DB first!) -> file_put(issues.jsonl)
    //     -> file_put(beads.base.jsonl) -> stat metadata -> pager_commit (2nd tiny metadata commit).
    //     Writing DB before JSONL/base prevents 3-way merge from losing peer changes on mid-write kill!
    mov x0, x19
    add x1, sp, #208
    add x2, sp, #736                // const STR *hex64 (jsonl_content_hash)
    bl mg_commit_crash_safe
    tbnz x0, #63, .Lmac_io
    mov x0, #0
    b .Lmac_ret

.Lmac_nodb:
    // ---- --no-db mode: assign comment IDs, append br-sync notes, normalize & export JSONL + base ----
    // Normalize each row (source_repo=".", original_size=0, dep defaults) and assign sequential comment IDs
    mov x25, #1                     // next_cid
    // First pass: preserve unique positive comment IDs
    // (In --no-db there are usually few comments; assign sequential IDs cleanly)
    ldr x20, [x19, #(MC_FINAL_ROWS + MV_P)]
    ldr x21, [x19, #((MC_FINAL_ROWS + MV_P) + 8)]
    mov x22, #0
81: cmp x22, x21
    b.hs 85f
    ldr x23, [x20, x22, lsl #3]
    mov x0, x23
    bl mg_normalize_for_nodb
    // If MF_HAS_NOTE, append br-sync note comment and bump updated_at = max(updated_at, now)
    ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_HAS_NOTE
    b.eq 82f
    ldr x0, [x23, #I_UPDATED_SEC]
    ldr w1, [x23, #I_UPDATED_NS]
    ldr x2, [x19, #MC_NOW]
    ldr w3, [x19, #(MC_NOW + 8)]
    bl mg_date_cmp
    tbz x0, #63, 815f
    ldr x9, [x19, #MC_NOW]
    ldr w10, [x19, #(MC_NOW + 8)]
    str x9, [x23, #I_UPDATED_SEC]
    str w10, [x23, #I_UPDATED_NS]
    ldp x9, x10, [x19, #MC_NOW_Z]
    stp x9, x10, [x23, #I_UPDATED_AT]
815: // Append note comment to I_COMMENTS
    ldr w24, [x23, #I_NCOMMENTS]
    add x26, x24, #1
    mov x9, #COMMENT_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    mov x27, x0
    cbz w24, 816f
    ldr x1, [x23, #I_COMMENTS]
    mov x9, #COMMENT_SIZE
    mul x2, x24, x9
    bl mg_memcpy
816: mov x9, #COMMENT_SIZE
    madd x28, x24, x9, x27
    str xzr, [x28, #C_NUMBER]
    str xzr, [x28, #C_GIVEN]
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x28, #C_ISSUE_ID]
    ADDR x9, mg_s_br_sync
    mov x10, #7
    stp x9, x10, [x28, #C_AUTHOR]
    ldr x9, [x23, #MR_NOTE]
    ldr x10, [x23, #(MR_NOTE + 8)]
    stp x9, x10, [x28, #C_TEXT]
    ldp x9, x10, [x19, #MC_NOW_Z]
    stp x9, x10, [x28, #C_CREATED_AT]
    str x27, [x23, #I_COMMENTS]
    str w26, [x23, #I_NCOMMENTS]
82: // Assign positive comment IDs
    ldr x24, [x23, #I_COMMENTS]
    ldr w26, [x23, #I_NCOMMENTS]
    mov x27, #0
83: cmp x27, x26
    b.hs 84f
    mov x9, #COMMENT_SIZE
    madd x28, x27, x9, x24
    ldr x10, [x28, #C_GIVEN]
    cmp x10, #0
    b.le 831f
    cmp x10, x25
    b.lt 832f
    add x25, x10, #1
    b 832f
831: str x25, [x28, #C_NUMBER]
    str x25, [x28, #C_GIVEN]
    add x25, x25, #1
832: add x27, x27, #1
    b 83b
84: add x22, x22, #1
    b 81b

85: mov x0, x19
    add x1, x19, #MC_FINAL_ROWS
    add x2, x19, #MC_FINAL_JSONL
    mov x3, #0
    bl mg_export_rows_to_jsonl
    cbnz x0, .Lmac_nm
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 86f
    add x0, x19, #MC_SETUP
    add x1, x19, #MC_JSONL_RAW
    add x2, x19, #MC_NOW
    bl SYM(history_keep)
    tbnz x0, #63, .Lmac_io
86: ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmac_io
    ldr x0, [x19, #MC_BASE_PATH]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmac_io
    mov x0, #0
    b .Lmac_ret

.Lmac_io:
    add x1, sp, #800
    bl SYM(error_os)
    cbnz x0, .Lmac_io_fallback
    ldr x0, [sp, #800]
    ldr x1, [sp, #(800 + 8)]
    bl SYM(error_io)
    b .Lmac_ret
.Lmac_io_fallback:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmac_ret

.Lmac_nm:
    mov x0, #NOT_MINE
.Lmac_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #864
    ret

// ============================================================================
// SECTION 6: Output Rendering, Pending Receipt Diagnostics & Top-Level Merge
// ============================================================================

// mg_resolution_str(x0=strategy) -> x0=p, x1=n
.p2align 2
mg_resolution_str:
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    ADDR x0, mg_res_manual
    mov x1, #mg_res_manual_len
    ret
1:  ADDR x0, mg_res_fdb
    mov x1, #mg_res_fdb_len
    ret
2:  ADDR x0, mg_res_fj
    mov x1, #mg_res_fj_len
    ret
3:  ADDR x0, mg_res_fnewer
    mov x1, #mg_res_fnewer_len
    ret

// mg_bar(x0 = M_CTX *): issues.jsonl was written from MC_FINAL_ROWS, and br draws that. The wisps don't count
.p2align 2
mg_bar:
    ldr x9, [x0, #(MC_FINAL_ROWS + MV_P)]
    ldr x10, [x0, #(MC_FINAL_ROWS + MV_N)]
    mov x0, #0
    cbz x10, 2f
1:  ldr x11, [x9], #8
    ldr w11, [x11, #I_BITS]
    tst w11, #IB_WISP
    cinc x0, x0, eq
    subs x10, x10, #1
    b.ne 1b
2:  b SYM(bars_exported)

// mg_emit_merge_result(x0=M_CTX *mc): emits JSON, quiet, rich TTY panel, or plain text (+ stderr collision warnings)
.p2align 2
mg_emit_merge_result:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0

    ldr x9, [x19, #MC_IS_JSON]
    cbnz x9, .Lmer_json
    ldr x9, [x19, #MC_IS_QUIET]
    cbnz x9, .Lmer_ret
    mov x0, x19
    bl mg_bar

    // Check rich TTY (skip if env_toon)
    ldr x9, [x19, #MC_ENV_TOON]
    cbnz x9, .Lmer_plain
    bl SYM(rich_mode)
    cmp x0, #0
    b.le .Lmer_plain

    // ---- Rich TTY panel (render_merge_result_rich) ----
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0                     // TXT *body
    mov x1, #ST_SUCCESS
    ADDR x2, mg_p_check
    mov x3, #mg_p_check_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, mg_p_done
    mov x3, #mg_p_done_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    ADDR x1, mg_err_cf_hdr
    add x1, x1, #(mg_err_cf_hdr_len - 1)
    mov x2, #1
    bl SYM(txt_put)
    mov x0, x20
    ADDR x1, mg_err_cf_hdr
    add x1, x1, #(mg_err_cf_hdr_len - 1)
    mov x2, #1
    bl SYM(txt_put)
    // Kept/Updated
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_kept
    mov x3, #mg_p_kept_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_ACCENT
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #(MC_KEPT + MV_N)]
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_issues
    mov x3, #mg_p_issues_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    // Deleted
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_del
    mov x3, #mg_p_del_len
    bl SYM(txt_add)
    ldr x21, [x19, #(MC_DELETED + MV_N)]
    mov x0, x20
    mov x1, #PC_PLAIN
    mov x9, #ST_WARNING
    cmp x21, #0
    csel x1, x9, x1, ne
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x21
    bl SYM(txt_number)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_issues
    mov x3, #mg_p_issues_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    // Notes
    ldr x21, [x19, #(MC_NOTES + MV_P)]
    ldr x22, [x19, #((MC_NOTES + MV_P) + 8)]
    cbz x22, 15f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, mg_p_notes
    mov x3, #mg_p_notes_len
    bl SYM(txt_add)
    mov x23, #0
11: cmp x23, x22
    b.hs 15f
    mov x9, #MN_SIZE
    madd x24, x23, x9, x21
    add x9, x23, #1
    cmp x9, x22
    b.eq 12f
    ADDR x2, mg_p_branch
    mov x3, #mg_p_branch_len
    b 13f
12: ADDR x2, mg_p_last
    mov x3, #mg_p_last_len
13: mov x0, x20
    mov x1, #ST_MUTED
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    mov x1, #1
    bl SYM(txt_spaces)
    mov x0, x20
    mov x1, #ST_SECTION
    ldp x2, x3, [x24, #MN_ID]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_colon
    mov x3, #2
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_MUTED
    ldp x2, x3, [x24, #MN_TEXT]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    add x23, x23, #1
    b 11b
15: mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, mg_err_cf_hdr
    add x2, x2, #(mg_err_cf_hdr_len - 1)
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, mg_p_check
    mov x3, #mg_p_check_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_MUTED
    ADDR x2, mg_p_base_ok
    mov x3, #mg_p_base_ok_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, mg_p_check
    mov x3, #mg_p_check_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_MUTED
    ADDR x2, mg_p_exp_ok
    mov x3, #mg_p_exp_ok_len
    bl SYM(txt_add)
    mov x0, #ST_NONE
    ADDR x1, mg_p_mtitle
    mov x2, #mg_p_mtitle_len
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b .Lmer_ret

.Lmer_plain:
    MG_PUT mg_t_ok1
    ldr x0, [x19, #(MC_KEPT + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_t_ok2
    ldr x0, [x19, #(MC_DELETED + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_t_ok3
    ldr x20, [x19, #(MC_NOTES + MV_P)]
    ldr x21, [x19, #((MC_NOTES + MV_P) + 8)]
    cbz x21, 22f
    MG_PUT mg_t_notes
    mov x22, #0
21: cmp x22, x21
    b.hs 22f
    mov x9, #MN_SIZE
    madd x23, x22, x9, x20
    MG_PUT mg_t_note_pfx
    ldp x0, x1, [x23, #MN_ID]
    bl SYM(out_bytes)
    MG_PUT mg_err_cf_colon
    ldp x0, x1, [x23, #MN_TEXT]
    bl SYM(out_bytes)
    ADDR x0, mg_err_cf_hdr
    add x0, x0, #(mg_err_cf_hdr_len - 1)
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 21b
22: MG_PUT mg_t_tail
    // Emit collision warnings to stderr (out_as_note_first) if any!
    ldr x20, [x19, #(MC_COLLISIONS + MV_P)]
    ldr x21, [x19, #((MC_COLLISIONS + MV_P) + 8)]
    cbz x21, .Lmer_ret
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    mov x22, #0
23: cmp x22, x21
    b.hs 29f
    mov x9, #MCR_SIZE
    madd x23, x22, x9, x20
    MG_PUT mg_w_coll1
    ldp x0, x1, [x23, #MCR_ID]
    bl SYM(out_bytes)
    MG_PUT mg_w_coll2
    ldp x0, x1, [x23, #MCR_KEPT_SIDE]
    ADDR x2, mg_s_local
    mov x3, #5
    bl mg_str_eq
    cbz x0, 24f
    ADDR x0, mg_s_local_db
    mov x1, #14
    b 245f
24: ADDR x0, mg_s_jsonl_lbl
    mov x1, #5
245: bl SYM(out_bytes)
    MG_PUT mg_w_coll3
    ldp x0, x1, [x23, #MCR_ID]
    bl SYM(out_bytes)
    ldr x9, [x23, #MCR_ALREADY]
    cbz x9, 25f
    MG_PUT mg_w_coll4_alr
    b 255f
25: MG_PUT mg_w_coll4_new
255: ldp x0, x1, [x23, #MCR_RELOC_SIDE]
    ADDR x2, mg_s_local
    mov x3, #5
    bl mg_str_eq
    cbz x0, 26f
    ADDR x0, mg_s_local_db
    mov x1, #14
    b 265f
26: ADDR x0, mg_s_jsonl_lbl
    mov x1, #5
265: bl SYM(out_bytes)
    MG_PUT mg_w_coll5_alr
    ldp x0, x1, [x23, #MCR_RELOC_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x23, #MCR_ALREADY]
    cbz x9, 27f
    MG_PUT mg_w_coll6_alr
    ldp x0, x1, [x23, #MCR_RELOC_ID]
    bl SYM(out_bytes)
    MG_PUT mg_w_coll7_alr
    b 28f
27: MG_PUT mg_w_coll6_new
    ldp x0, x1, [x23, #MCR_RELOC_ID]
    bl SYM(out_bytes)
    MG_PUT mg_w_coll7_new1
    ldp x0, x1, [x23, #MCR_ID]
    bl SYM(out_bytes)
    MG_PUT mg_w_coll7_new2
28: add x22, x22, #1
    b 23b
29: mov x0, x24
    bl SYM(out_as_note_first)
    b .Lmer_ret

.Lmer_json:
    MG_PUT mg_j_ok1
    ldr x0, [x19, #(MC_KEPT + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_j_ok2
    ldr x0, [x19, #(MC_DELETED + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_j_ok3
    ldr x0, [x19, #MC_STRATEGY]
    bl mg_resolution_str
    bl SYM(out_quoted)
    MG_PUT mg_j_ok4
    ldr x20, [x19, #(MC_NOTES + MV_P)]
    ldr x21, [x19, #((MC_NOTES + MV_P) + 8)]
    mov x22, #0
31: cmp x22, x21
    b.hs 33f
    cbz x22, 32f
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
32: mov w9, #'['
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    mov x9, #MN_SIZE
    madd x23, x22, x9, x20
    ldp x0, x1, [x23, #MN_ID]
    bl SYM(out_quoted)
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #MN_TEXT]
    bl SYM(out_quoted)
    mov w9, #']'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 31b
33: MG_PUT mg_j_ok5
    ldr x20, [x19, #(MC_COLLISIONS + MV_P)]
    ldr x21, [x19, #((MC_COLLISIONS + MV_P) + 8)]
    mov x22, #0
34: cmp x22, x21
    b.hs 38f
    cbz x22, 35f
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
35: mov x9, #MCR_SIZE
    madd x23, x22, x9, x20
    MG_PUT mg_j_c1
    ldp x0, x1, [x23, #MCR_ID]
    bl SYM(out_quoted)
    MG_PUT mg_j_c2
    ldp x0, x1, [x23, #MCR_KEPT_SIDE]
    bl SYM(out_quoted)
    MG_PUT mg_j_c3
    ldp x0, x1, [x23, #MCR_RELOC_SIDE]
    bl SYM(out_quoted)
    MG_PUT mg_j_c4
    ldp x0, x1, [x23, #MCR_RELOC_ID]
    bl SYM(out_quoted)
    MG_PUT mg_j_c5
    ldp x0, x1, [x23, #MCR_RELOC_TITLE]
    bl SYM(out_quoted)
    MG_PUT mg_j_c6
    ldr x9, [x23, #MCR_ALREADY]
    cbnz x9, 36f
    ADDR x0, mg_s_false
    mov x1, #5
    b 37f
36: ADDR x0, mg_s_true
    mov x1, #4
37: bl SYM(out_bytes)
    mov w9, #'}'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 34b
38: MG_PUT mg_j_ok6

.Lmer_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_emit_malformed_pending(x0=M_CTX *mc) -> br exit status (SYNC_CONFLICT) or NOT_MINE if valid/legacy
.p2align 2
mg_emit_malformed_pending:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR msg
    mov x19, x0
    ldr x20, [x19, #MC_MP_V1_CNT]
    ldr x21, [x19, #MC_MP_V2_CNT]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    cbz x20, 2f
    cbz x21, 1f
    // Both v1 and v2
    MG_PUT mg_pm_d_both1
    mov x0, x20
    bl SYM(out_u64)
    MG_PUT mg_pm_d_both2
    mov x0, x21
    bl SYM(out_u64)
    MG_PUT mg_pm_d_both3
    b 8f
1:  // v1 only
    cmp x20, #1
    b.hi 11f
    ldp x0, x1, [x19, #MC_MP_V1_VAL]
    cbz x0, 12f
    bl mg_is_blank_str
    cbnz x0, 12f
    mov x0, #NOT_MINE               // non-empty legacy receipt -> NOT_MINE
    b 9f
11: MG_PUT mg_pm_d_dupl1
    mov x0, x20
    bl SYM(out_u64)
    MG_PUT mg_pm_d_dupl2
    b 8f
12: MG_PUT mg_pm_d_empl
    b 8f
2:  // v2 only
    cmp x21, #1
    b.hi 21f
    ldp x0, x1, [x19, #MC_MP_V2_VAL]
    cbz x0, 22f
    bl mg_is_blank_str
    cbnz x0, 22f
    ldp x0, x1, [x19, #MC_MP_V2_VAL]
    ADDR x2, mg_s_empty_obj
    mov x3, #2
    bl mg_str_eq
    cbz x0, 23f
    MG_PUT mg_pm_d_obj
    b 8f
21: MG_PUT mg_pm_d_dupl1
    mov x0, x21
    bl SYM(out_u64)
    MG_PUT mg_pm_d_dupc2
    b 8f
22: MG_PUT mg_pm_d_empc
    b 8f
23: mov x0, #NOT_MINE
    b 9f
8:  MG_PUT mg_pm_tail
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_sync_conflict)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_release_locks(x0=M_CTX *mc): closes base lock fd & drops HOLD if held
.p2align 2
mg_release_locks:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #MC_BASE_LOCK_FD]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
    mov x9, #-1
    str x9, [x19, #MC_BASE_LOCK_FD]
1:  ldr x9, [x19, #(MC_HOLD + H_HELD)]
    cbz x9, 2f
    add x0, x19, #MC_HOLD
    bl SYM(hold_drop)
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_run_merge(x0=M_CTX *mc) -> exit status or NOT_MINE
.p2align 2
mg_run_merge:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR tmp1, [sp, #80..95]: STR tmp2, [sp, #112..]: STAT_STRUCT
    mov x19, x0                     // mc
    mov x9, #-1
    str x9, [x19, #MC_BASE_LOCK_FD]

    // 1. Determine merge strategy from opts
    ldr x9, [x19, #MC_OPTS]
    mov x10, #0
    tbz x9, #SO_B_FORCE_DB, 11f
    mov x10, #1
    b 14f
11: tbz x9, #SO_B_FORCE_JSONL, 12f
    mov x10, #2
    b 14f
12: tbz x9, #SO_B_FORCE, 14f
    mov x10, #3
14: str x10, [x19, #MC_STRATEGY]

    // 2. Discover tracker via setup_open (refuses policy.yaml/routes.jsonl safely)
    add x0, x19, #MC_SETUP
    bl SYM(setup_open)
    cbz x0, 20f
    add x0, x19, #MC_SETUP
    bl SYM(file_change_refused)
    b .Lmm_ret
20:
    bl SYM(setup_no_db)
    cbz x0, 21f
    mov x9, #1
    str x9, [x19, #MC_NO_DB]
    add x0, x19, #MC_SETUP
    mov x1, #1
    bl SYM(setup_db_folder_error)
    cbnz x0, .Lmm_ret
21: add x0, x19, #MC_RET_DAYS
    bl SYM(setup_retention_days)
    str x0, [x19, #MC_HAS_RET]
    movz x9, #0x7530                // 30000 ms default
    str x9, [x19, #MC_TIMEOUT_MS]
    add x0, x19, #MC_TIMEOUT_MS
    bl SYM(setup_lock_timeout)

    // Pre-lock safety checks:
    // - unusable prefix
    ldr x9, [x19, #(MC_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .Lmm_nm
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 22f
    add x0, x19, #MC_SETUP
    mov x1, #0
    bl SYM(wal_not_database)
    cbz x0, 22f
    add x0, x19, #MC_SETUP
    mov x1, #0
    bl SYM(wal_not_database_says)
    b .Lmm_ret
22:
    // - issues.jsonl must not be a symlink or non-regular file if it exists
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_JSONL)]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 23f
    tbnz x0, #63, .Lmm_nm
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmm_nm
23: // Build MC_BASE_PATH
    ldp x0, x1, [x19, #(MC_SETUP + SU_DIR)]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x20, x0
    bl mg_c_len
    stp x20, x0, [x19, #MC_BASE_PATH]

    // 3. Pre-lock DB inspection (if !no_db && SU_HAS_DB)
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 3f
    ldr w9, [x19, #(MC_SETUP + SU_HAS_DB)]
    cbz w9, 25f
    // Check DB file is regular and non-empty
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_DB)]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, .Lmm_nm
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmm_nm
    ldr x10, [sp, #(112 + STAT_SIZE_OFF)]
    cbnz x10, 24f
    add x0, x19, #MC_SETUP          // one of 0 bytes gets its tables, and nothing is imported
    bl SYM(db_file_empty)
    cmp x0, #1
    b.ne .Lmm_nm
    add x0, x19, #MC_SETUP
    bl SYM(pending_fresh)
    cbnz x0, .Lmm_nm
24:
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, .Lmm_nm
    mov x0, x20
    add x1, x19, #MC_SETUP
    bl SYM(config_sure)
    cbnz x0, .Lmm_nm
    // Check pending merge receipt metadata BEFORE write_ready!
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, mg_hyd_meta_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, .Lmm_nm
    ldr x9, [x19, #MC_MP_V1_CNT]
    ldr x10, [x19, #MC_MP_V2_CNT]
    orr x9, x9, x10
    cbnz x9, 26f                    // pending merge receipt present!
    mov x0, x20
    add x1, x19, #MC_SETUP
    bl SYM(mend_look)
    // Check structural DB health BEFORE locking (do NOT call store_ready: merge handles diverged JSONL!)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, .Lmm_nm
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_SETUP
    mov x1, x20
    bl SYM(write_ready)
    cbnz x0, .Lmm_nm
    mov x0, x20
    bl SYM(rows_check)
    cbnz x0, .Lmm_nm
    mov x0, x20
    mov x1, #1
    bl SYM(trees_check)
    cbnz x0, .Lmm_nm
    mov x9, #1
    str x9, [x19, #MC_HAS_DB_FILE]
    b 3f
25: // Missing DB file: check no stray DB leftovers and valid issues.jsonl if present
    // (we'll create fresh DB under locks just like br startup!)
    mov x0, #AT_FDCWD               // br makes the database before it finds that beads.base.jsonl is no file: not ported
    ldr x1, [x19, #MC_BASE_PATH]
    add x2, sp, #112
    bl SYM(sys_statat)
    cbnz x0, 3f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmm_nm
    b 3f
26: // Pending merge receipt present: check if it's malformed (if valid/legacy, return NOT_MINE before locking!)
    ldr x9, [x19, #MC_MP_V1_CNT]
    ldr x10, [x19, #MC_MP_V2_CNT]
    cbz x9, 262f
    cbnz x10, 268f                  // both -> malformed
    cmp x9, #1
    b.hi 268f                       // duplicate v1 -> malformed
    ldp x0, x1, [x19, #MC_MP_V1_VAL]
    cbz x0, 268f
    bl mg_is_blank_str
    cbnz x0, 268f
    b .Lmm_nm                       // non-empty legacy -> NOT_MINE
262: cmp x10, #1
    b.hi 268f                       // duplicate v2 -> malformed
    ldp x0, x1, [x19, #MC_MP_V2_VAL]
    cbz x0, 268f
    bl mg_is_blank_str
    cbnz x0, 268f
    ldp x0, x1, [x19, #MC_MP_V2_VAL]
    ADDR x2, mg_s_empty_obj
    mov x3, #2
    bl mg_str_eq
    cbz x0, .Lmm_nm                 // non-trivial v2 -> NOT_MINE
268: // Confirmed malformed pending receipt! Acquire locks + base lock (matching br & golden), then emit SYNC_CONFLICT!
    add x0, x19, #MC_SETUP
    mov x1, #(HOLD_ALL_WRITE | HOLD_OPENERS_TRY) // br's merge doesn't take .sync.lock
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmm_ret
    add x0, x19, #MC_SETUP
    ADDR x1, mg_suf_base
    bl mg_jsonl_lock_path
    ldr x1, [x19, #MC_TIMEOUT_MS]
    bl mg_lock_file_ex
    tbnz x0, #63, 269f
    str x0, [x19, #MC_BASE_LOCK_FD]
269: mov x0, x19
    bl mg_emit_malformed_pending
    b .Lmm_ret

3:  // 4. Acquire workspace, DB, JSONL, openers, and sync locks!
    ldr x9, [x19, #MC_NO_DB]
    mov x1, #(HOLD_ALL_WRITE | HOLD_OPENERS_TRY)
    mov x10, #HOLD_NO_DB
    cmp x9, #0
    csel x1, x10, x1, ne
    add x0, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmm_ret

    // 5. Reject symlinked / non-regular beads.base.jsonl BEFORE taking base lock!
    mov x0, #AT_FDCWD
    ldr x1, [x19, #MC_BASE_PATH]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 31f
    tbnz x0, #63, 305f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.eq 31f
305: add x0, x19, #MC_SETUP
    mov x1, #-1
    bl mg_report_base_err
    b .Lmm_ret

31: // 6. Take base JSONL authority lock
    add x0, x19, #MC_SETUP
    ADDR x1, mg_suf_base
    bl mg_jsonl_lock_path
    ldr x1, [x19, #MC_TIMEOUT_MS]
    bl mg_lock_file_ex
    tbnz x0, #63, 305b
    str x0, [x19, #MC_BASE_LOCK_FD]

    // 7. Validate --actor (only CLI --actor, default "br")
    ldr x0, [x19, #MC_LINE]
    mov w1, #OPT_ACTOR
    bl SYM(line_value)
    cbz x0, 32f
    mov x20, x0
    bl mg_c_len
    mov x21, x0
    cbz x21, 315f
    stp x20, x21, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    ldr x9, [sp, #72]
    cbz x9, 315f
    cmp x9, x21
    b.ne 315f
    stp x20, x21, [x19, #MC_ACTOR]
    b 33f
315: ADDR x0, mg_f_actor
    ADDR x1, mg_err_actor
    mov x2, #mg_err_actor_len
    bl SYM(error_validation)
    b .Lmm_ret
32: ADDR x9, mg_s_br
    mov x10, #2
    stp x9, x10, [x19, #MC_ACTOR]

33: // 8. Map issues.jsonl (if exists)
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    cmn x0, #AT_ENOENT
    b.eq 34f
    tbnz x0, #63, .Lmm_io
    mov x9, #1
    str x9, [x19, #MC_HAS_JSONL]

34: // 9. Load/create DB & hydrate MC_LEFT + MC_ORIG_LEFT
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 4f
    ldr x9, [x19, #MC_HAS_DB_FILE]
    cbnz x9, 36f
    // No DB yet: compute bootstrap prefix and build fresh DB from issues.jsonl (or empty DB), commit, and re-open!
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 35f
    add x0, x19, #(MC_SETUP + SU_PREFIX)
    ldr x1, [x19, #(MC_SETUP + SU_DIR)]
    add x2, x19, #MC_JSONL_RAW
    add x3, sp, #64
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lmm_nm
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // PAGER *
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // DB *
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_NOW
    add x2, sp, #64
    add x3, x19, #(MC_SETUP + SU_JSONL)
    mov x4, x20
    mov x5, x21
    mov x6, #0
    bl SYM(import_build_fresh)
    cbz x0, 355f
    // Failed to import issues.jsonl -> report JSONL error with absolute path!
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    mov x2, #1
    bl SYM(error_jsonl)
    b .Lmm_ret
35: mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x20
    mov x1, x21
    bl SYM(newdb_fresh)
    cbnz x0, .Lmm_nm
355: mov x0, x20
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lmm_io
    mov x9, #1
    str x9, [x19, #MC_HAS_DB_FILE]

36: // Open existing (or freshly committed) DB under locks and hydrate!
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbnz x0, .Lmm_nm
    mov x0, x19
    ldr x1, [x19, #MC_DB]
    add x2, x19, #MC_LEFT
    add x3, x19, #MC_EPH_IDS
    bl mg_hydrate_db
    cbz x0, 45f
    bl SYM(unread_given)
    cbz x0, .Lmm_nm
    mov x9, #1
    str x9, [x19, #MC_LEFT_BAD]
    b 5f                            // `br` reads the base first

4:  // --no-db: hydrate MC_LEFT from issues.jsonl (normalized as SQLite import, skipping wisps)
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 45f
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    mov x2, #JE_CHECK
    bl SYM(error_jsonl)
    tbnz x0, #63, .Lmm_nm
    cbnz x0, .Lmm_ret
    add x0, x19, #MC_JSONL_RAW
    bl SYM(bars_read)
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_LEFT
    bl mg_parse_merge_side
    cbnz x0, .Lmm_nm
41: // Filter out ephemeral issues and normalize remaining left records
    stp xzr, xzr, [sp, #64]         // tmp M_VEC? Allocate in arena
    mov x0, #MV_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x21, [x19, #(MC_LEFT + MV_P)]
    ldr x22, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x23, #0
42: cmp x23, x22
    b.hs 44f
    ldr x24, [x21, x23, lsl #3]
    ldr w9, [x24, #I_BITS]
    tst w9, #IB_WISP
    b.ne 43f
    ldp x0, x1, [x24, #I_ID]
    bl mg_has_wisp
    cbnz x0, 43f
    mov x0, x24
    bl mg_normalize_for_nodb
    mov x0, x20
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
43: add x23, x23, #1
    b 42b
44: ldp x9, x10, [x20, #MV_P]
    ldr x11, [x20, #MV_CAP]
    str x9, [x19, #(MC_LEFT + MV_P)]
    str x10, [x19, #((MC_LEFT + MV_P) + 8)]
    str x11, [x19, #(MC_LEFT + MV_CAP)]

45: // Snapshot MC_ORIG_LEFT = shallow copy of MC_LEFT pointers (before any collision rekeying!)
    ldr x20, [x19, #(MC_LEFT + MV_P)]
    ldr x21, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x22, #0
46: cmp x22, x21
    b.hs 5f
    add x0, x19, #MC_ORIG_LEFT
    mov x1, #8
    bl mg_vec_push
    ldr x9, [x20, x22, lsl #3]
    str x9, [x0]
    add x22, x22, #1
    b 46b

5:  // 10. Load beads.base.jsonl (if exists) -> MC_BASE
    ldr x0, [x19, #MC_BASE_PATH]
    add x1, x19, #MC_BASE_RAW
    bl SYM(file_map)
    cmn x0, #AT_ENOENT
    b.eq 55f
    tbnz x0, #63, .Lmm_io
    mov x9, #1
    str x9, [x19, #MC_HAS_BASE]
    ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    cbnz x0, .Lmm_nm
    ldp x0, x1, [sp, #80]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x20, x0
    bl mg_c_len
    stp x20, x0, [sp, #64]
    add x0, x19, #MC_BASE_RAW
    add x1, sp, #64
    bl mg_check_side
    cbnz x0, .Lmm_ret
    add x0, x19, #MC_BASE_RAW
    add x1, x19, #MC_BASE
    bl mg_parse_merge_side
    cbnz x0, .Lmm_nm

55: ldr x9, [x19, #MC_LEFT_BAD]
    cbz x9, 56f
    ldr x9, [x19, #MC_DB]
    str x9, [x19, #(MC_SETUP + SU_OPENED)]
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(unread_all)
    cmp x0, #1
    b.ne .Lmm_nm
    ldp x0, x1, [sp, #64]
    bl SYM(error_config)
    b .Lmm_ret
56: // 11. Parse issues.jsonl (if exists) -> MC_RIGHT
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 6f
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    bl mg_check_side
    cbnz x0, .Lmm_ret
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_RIGHT
    bl mg_parse_merge_side
    cbnz x0, .Lmm_nm

6:  // 12. Three pre-merge guards!
    // Guard 1: missing issues.jsonl && (!base.empty || !left.empty) && !force_db && !force_jsonl
    ldr x9, [x19, #MC_HAS_JSONL]
    cbnz x9, 61f
    ldr x9, [x19, #(MC_BASE + MV_N)]
    ldr x10, [x19, #(MC_LEFT + MV_N)]
    orr x9, x9, x10
    cbz x9, 61f
    ldr x9, [x19, #MC_STRATEGY]
    cmp x9, #1
    b.eq 61f
    cmp x9, #2
    b.eq 61f
    ADDR x0, mg_err_miss_jsonl
    mov x1, #mg_err_miss_jsonl_len
    bl SYM(error_sync_conflict)
    b .Lmm_ret

61: // Guard 2: issues.jsonl exists && right.empty && !force_jsonl && any id in base is in left
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 62f
    ldr x9, [x19, #(MC_RIGHT + MV_N)]
    cbnz x9, 62f
    ldr x9, [x19, #MC_STRATEGY]
    cmp x9, #2
    b.eq 62f
    ldr x20, [x19, #(MC_BASE + MV_P)]
    ldr x21, [x19, #((MC_BASE + MV_P) + 8)]
    mov x22, #0
611: cmp x22, x21
    b.hs 62f
    add x0, x19, #MC_LEFT
    ldr x1, [x20, x22, lsl #3]
    bl mg_find_rec
    cbnz x0, 615f
    add x22, x22, #1
    b 611b
615: ADDR x0, mg_err_empty_jsonl
    mov x1, #mg_err_empty_jsonl_len
    bl SYM(error_sync_conflict)
    b .Lmm_ret

62: // Guard 3: base missing && !(left.empty && right.empty) && !force_db && !force_jsonl
    ldr x9, [x19, #MC_HAS_BASE]
    cbnz x9, 7f
    ldr x9, [x19, #(MC_LEFT + MV_N)]
    ldr x10, [x19, #(MC_RIGHT + MV_N)]
    orr x9, x9, x10
    cbz x9, 7f
    ldr x9, [x19, #MC_STRATEGY]
    cmp x9, #1
    b.eq 7f
    cmp x9, #2
    b.eq 7f
    ldr x10, [x19, #(MC_LEFT + MV_N)]
    ldr x9, [x19, #(MC_LEFT + MV_P)]        // `br` compares the stored content_hash, too, which a line never has. Without any the two may be equal
    ldr x11, [x19, #(MC_RIGHT + MV_N)]
    cmp x10, x11
    b.ne 63f
621: cbz x10, 622f
    ldr x11, [x9], #8
    ldr x11, [x11, #MR_CHASH]
    sub x10, x10, #1
    cbz x11, 621b
    b 63f
622: ldr x20, [x19, #(MC_LEFT + MV_P)]
    ldr x21, [x19, #(MC_LEFT + MV_N)]
    mov x22, #0                             // 2 with a pair that nobody can judge here
623: cbz x21, 624f
    add x0, x19, #MC_RIGHT
    ldr x1, [x20]
    bl mg_find_rec
    cbz x0, 63f
    mov x1, x0
    ldr x0, [x20], #8
    sub x21, x21, #1
    bl mg_whole_diff
    cmp x0, #1
    b.eq 63f
    orr x22, x22, x0
    b 623b
624: cbz x22, 7f
    b .Lmm_nm
63: ADDR x0, mg_err_miss_base
    mov x1, #mg_err_miss_base_len
    bl SYM(error_sync_conflict)
    b .Lmm_ret

7:  // 13. Resolve ID collisions (rekeys left, right, base)
    mov x0, x19
    bl mg_resolve_collisions
    cbnz x0, .Lmm_nm

    // 14. Execute 3-way merge!
    mov x0, x19
    bl mg_run_three_way

    // 15. Any conflicts? Report panel + Config error!
    ldr x9, [x19, #(MC_CONFLICTS + MV_N)]
    cbz x9, 75f
    mov x0, x19
    bl mg_report_conflicts
    b .Lmm_ret

75: // Refuse rich TTY with ID collisions (DISC-021, unless --json / -q / --no-color / env=toon)
    ldr x9, [x19, #(MC_COLLISIONS + MV_N)]
    cbz x9, 8f
    ldr x9, [x19, #MC_IS_JSON]
    ldr x10, [x19, #MC_IS_QUIET]
    orr x9, x9, x10
    ldr x10, [x19, #MC_ENV_TOON]
    orr x9, x9, x10
    cbnz x9, 8f
    bl SYM(rich_mode)
    cmp x0, #0
    b.gt .Lmm_nm

8:  // 16. Apply DB changes, write history/JSONL/base, commit DB!
    mov x0, x19
    bl mg_apply_and_commit
    cbnz x0, .Lmm_ret

    // 17. Release locks, then emit merge answer!
    mov x0, x19
    bl mg_release_locks
    mov x0, x19
    bl mg_emit_merge_result
    mov x0, #0
    b .Lmm_done

.Lmm_io:
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, .Lmm_io_fb
    ldp x0, x1, [sp, #64]
    bl SYM(error_io)
    b .Lmm_ret
.Lmm_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmm_ret

.Lmm_nm:
    mov x0, #NOT_MINE
.Lmm_ret:
    mov x20, x0
    mov x0, x19
    bl mg_release_locks
    mov x0, x20
.Lmm_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// ============================================================================
// SECTION 7: sync --reconcile (--dry-run & live apply, text/JSON/quiet/no-db/alone/aged)
// ============================================================================

// mg_count_rows_cb(x0=DB_ROW*, x1=uint64_t *cnt) -> 0
.p2align 2
mg_count_rows_cb:
    ldr x9, [x1]
    add x9, x9, #1
    str x9, [x1]
    mov x0, #0
    ret

// mg_rc_meta_cb(x0=DB_ROW*, x1=REC_CTX *rc) -> 0 or NOT_MINE
.p2align 2
mg_rc_meta_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_chash
    mov x3, #mg_mk_chash_len
    bl mg_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #RC_STORED_HASH
    bl mg_str_dup
    b 8f
1:  // Check sync_merge_pending_v1
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp1
    mov x3, #mg_mk_mp1_len
    bl mg_str_eq
    cbz x0, 2f
    ldr x11, [x20, #RC_MC]
    ldr x9, [x11, #MC_MP_V1_CNT]
    cbnz x9, 15f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 15f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x11, #MC_MP_V1_VAL
    bl mg_str_dup
15: ldr x11, [x20, #RC_MC]
    ldr x9, [x11, #MC_MP_V1_CNT]
    add x9, x9, #1
    str x9, [x11, #MC_MP_V1_CNT]
    b 8f
2:  // Check sync_merge_pending_v2
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp2
    mov x3, #mg_mk_mp2_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x11, [x20, #RC_MC]
    ldr x9, [x11, #MC_MP_V2_CNT]
    cbnz x9, 25f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 25f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x11, #MC_MP_V2_VAL
    bl mg_str_dup
25: ldr x11, [x20, #RC_MC]
    ldr x9, [x11, #MC_MP_V2_CNT]
    add x9, x9, #1
    str x9, [x11, #MC_MP_V2_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_rc_emit_pending_warn(x0=M_CTX *mc) -> 0 ok (warning emitted via out_as_note) or NOT_MINE
.p2align 2
mg_rc_emit_pending_warn:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   STR cond
    // [sp, #80..95]:   STR key
    // [sp, #96..111]:  STR diag
    // [sp, #112..127]: STR trimmed
    mov x19, x0
    ldr x21, [x19, #MC_MP_V1_CNT]
    ldr x22, [x19, #MC_MP_V2_CNT]
    orr x9, x21, x22
    cbz x9, 8f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    cbz x21, .Lmpmw_v2
    cbz x22, .Lmpmw_v1
    // Both v1 and v2 present -> malformed
    ADDR x9, mg_pm_c_malf
    mov x10, #mg_pm_c_malf_len
    stp x9, x10, [sp, #64]
    ADDR x9, mg_pm_k_both
    mov x10, #mg_pm_k_both_len
    stp x9, x10, [sp, #80]
    MG_PUT mg_pm_d_both1
    mov x0, x21
    bl SYM(out_u64)
    MG_PUT mg_pm_d_both2
    mov x0, x22
    bl SYM(out_u64)
    MG_PUT mg_pm_d_both3
    b .Lmpmw_cap
.Lmpmw_v1:
    ADDR x9, mg_mk_mp1
    mov x10, #mg_mk_mp1_len
    stp x9, x10, [sp, #80]
    cmp x21, #1
    b.ls 1f
    ADDR x9, mg_pm_c_malf
    mov x10, #mg_pm_c_malf_len
    stp x9, x10, [sp, #64]
    MG_PUT mg_pm_d_dupl1
    mov x0, x21
    bl SYM(out_u64)
    MG_PUT mg_pm_d_dupl2
    b .Lmpmw_cap
1:  ldp x9, x10, [x19, #MC_MP_V1_VAL]
    stp x9, x10, [sp, #112]
    cbz x9, 11f
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x9, [sp, #120]
    cbnz x9, 12f
11: ADDR x9, mg_pm_c_malf
    mov x10, #mg_pm_c_malf_len
    stp x9, x10, [sp, #64]
    ADDR x9, mg_pm_d_empl
    mov x10, #mg_pm_d_empl_len
    stp x9, x10, [sp, #96]
    b .Lmpmw_emit
12: ADDR x9, mg_pm_c_leg
    mov x10, #mg_pm_c_leg_len
    stp x9, x10, [sp, #64]
    ADDR x9, mg_pm_d_leg
    mov x10, #mg_pm_d_leg_len
    stp x9, x10, [sp, #96]
    b .Lmpmw_emit
.Lmpmw_v2:
    ADDR x9, mg_mk_mp2
    mov x10, #mg_mk_mp2_len
    stp x9, x10, [sp, #80]
    ADDR x9, mg_pm_c_malf
    mov x10, #mg_pm_c_malf_len
    stp x9, x10, [sp, #64]
    cmp x22, #1
    b.ls 2f
    MG_PUT mg_pm_d_dupl1
    mov x0, x22
    bl SYM(out_u64)
    MG_PUT mg_pm_d_dupc2
    b .Lmpmw_cap
2:  ldp x9, x10, [x19, #MC_MP_V2_VAL]
    stp x9, x10, [sp, #112]
    cbz x9, 21f
    add x0, sp, #112
    bl SYM(text_trim)
    ldp x0, x1, [sp, #112]
    cbnz x1, 22f
21: ADDR x9, mg_pm_d_empc
    mov x10, #mg_pm_d_empc_len
    stp x9, x10, [sp, #96]
    b .Lmpmw_emit
22: ADDR x2, mg_s_empty_obj
    mov x3, #2
    bl mg_str_eq
    cbz x0, 9f
    ADDR x9, mg_pm_d_obj
    mov x10, #mg_pm_d_obj_len
    stp x9, x10, [sp, #96]
    b .Lmpmw_emit
.Lmpmw_cap:
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)
.Lmpmw_emit:
    bl SYM(error_is_json)
    cbz x0, 3f
    MG_PUT mg_pm_w_j1
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    MG_PUT mg_pm_w_j2
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    MG_PUT mg_pm_w_j3
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    MG_PUT mg_pm_w_j4
    b 4f
3:  MG_PUT mg_pm_w_t1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    MG_PUT mg_pm_w_t2
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    MG_PUT mg_pm_w_t3
4:  mov x0, x24
    bl SYM(out_as_note)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

BSS_SYM(mg_ro_pend_warned, 8, 3)
TEXT

// mg_ro_pend_cb(x0 = DB_ROW *row, x1 = M_CTX *mc): collects sync_merge_pending_v1/v2 counts & first values.
.p2align 2
mg_ro_pend_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp1
    mov x3, #mg_mk_mp1_len
    bl mg_str_eq
    cbz x0, 2f
    ldr x9, [x20, #MC_MP_V1_CNT]
    cbnz x9, 15f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 15f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MC_MP_V1_VAL
    bl mg_str_dup
15: ldr x9, [x20, #MC_MP_V1_CNT]
    add x9, x9, #1
    str x9, [x20, #MC_MP_V1_CNT]
    b 8f
2:  ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mp2
    mov x3, #mg_mk_mp2_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [x20, #MC_MP_V2_CNT]
    cbnz x9, 25f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 25f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MC_MP_V2_VAL
    bl mg_str_dup
25: ldr x9, [x20, #MC_MP_V2_CNT]
    add x9, x9, #1
    str x9, [x20, #MC_MP_V2_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t merge_warn_pending_ro(const DB *db):
// Inspects metadata for sync_merge_pending_v1/v2 and queues br's read-only warning once in g_notice.
// Returns 0 if handled, or NOT_MINE if receipt format is unhandled.
FN(merge_warn_pending_ro)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // db
    ADDR x9, SYM(mg_ro_pend_warned)
    ldr x9, [x9]
    cbnz x9, 8f
    mov x0, #MC_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, mg_ro_pend_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x20
    bl mg_rc_emit_pending_warn
    cbnz x0, 9f
    ADDR x9, SYM(mg_ro_pend_warned)
    mov x10, #1
    str x10, [x9]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(merge_warn_pending_ro)

// mg_eh_roots_cb(x0=DB_ROW*, x1=uint32_t roots[2]) -> 0 or NOT_MINE
.p2align 2
mg_eh_roots_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_s_eh_tbl
    mov x3, #13
    bl mg_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #0]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_s_eh_auto
    mov x3, #32
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #4]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// mg_eh_read_cb(x0=DB_ROW*, x1=M_VEC *out of 40B { STR k; STR v; i64 rowid }) -> 0 or NOT_MINE
.p2align 2
mg_eh_read_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..119]: DB_VAL[3]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #(3 * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x20
    mov x1, #40
    bl mg_vec_push
    mov x21, x0
    ldp x0, x1, [sp, #(48 + DV_PTR)]
    add x2, x21, #0
    bl mg_str_dup
    ldp x0, x1, [sp, #(48 + DV_SIZE + DV_PTR)]
    add x2, x21, #16
    bl mg_str_dup
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #32]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// mg_is_shared_env() -> 1 if FSQLITE_TRUSTED_UNIX_DATABASE or FSQLITE_TRUSTED_UNIX_GID is set
.p2align 2
mg_is_shared_env:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, mg_env_fsq_db
    bl SYM(env_find)
    cbnz x0, 1f
    ADDR x0, mg_env_fsq_gid
    bl SYM(env_find)
    cbnz x0, 1f
    mov x0, #0
    b 2f
1:  mov x0, #1
2:  ldp x29, x30, [sp], #16
    ret

// mg_normalize_dep_type(x0=STR *dt): if contains '_', replace '_'->'-' and check mg_dt_tbl
.p2align 2
mg_normalize_dep_type:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63]: 32-byte scratch buffer
    mov x19, x0
    ldp x9, x10, [x19]
    cbz x10, 9f
    cmp x10, #30
    b.hi 9f
    mov x11, #0
    mov x12, #0
    add x13, sp, #32
1:  cmp x11, x10
    b.hs 2f
    ldrb w14, [x9, x11]
    cmp w14, #'_'
    b.ne 15f
    mov w14, #'-'
    mov x12, #1
15: strb w14, [x13, x11]
    add x11, x11, #1
    b 1b
2:  cbz x12, 9f                     // no underscores
    ADDR x20, mg_dt_tbl
3:  ldrb w11, [x20]
    cbz w11, 9f
    add x20, x20, #1
    ldr x10, [x19, #8]
    cmp x11, x10
    b.ne 4f
    add x0, sp, #32
    mov x1, x20
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, 4f
    ldr x10, [x19, #8]
    stp x20, x10, [x19]
    b 9f
4:  ldrb w11, [x20, #-1]
    add x20, x20, x11
    b 3b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_ascii_ieq(x0=p1, x1=n1, x2=p2, x3=n2) -> 1 if ASCII case-insensitive equal (p2 is lowercase)
.p2align 2
mg_ascii_ieq:
    cmp x1, x3
    b.ne 8f
    mov x9, #0
1:  cmp x9, x1
    b.hs 7f
    ldrb w10, [x0, x9]
    sub w11, w10, #'A'
    cmp w11, #26
    b.hs 2f
    add w10, w10, #32
2:  ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 8f
    add x9, x9, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// mg_is_legacy_done_status(x0=p, x1=n) -> 1 if trimmed ASCII lowercase in {done,complete,completed,finished,resolved}
.p2align 2
mg_is_legacy_done_status:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    bl SYM(text_trim)
    ldp x0, x1, [sp, #16]
    ADDR x2, mg_st_done
    mov x3, #4
    bl mg_ascii_ieq
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ADDR x2, mg_st_complete
    mov x3, #8
    bl mg_ascii_ieq
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ADDR x2, mg_st_completed
    mov x3, #9
    bl mg_ascii_ieq
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ADDR x2, mg_st_finished
    mov x3, #8
    bl mg_ascii_ieq
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    ADDR x2, mg_st_resolved
    mov x3, #8
    bl mg_ascii_ieq
    b 9f
8:  mov x0, #1
9:  ldp x29, x30, [sp], #48
    ret

// mg_normalize_for_reconcile(x0=M_REC *r): exact port of beads_rust normalize_issue + content_hash
.p2align 2
mg_normalize_for_reconcile:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0

    // 1. Labels: sort & dedup
    ldr w20, [x19, #I_NLABELS]
    cmp w20, #2
    b.lo 2f
    ldr x21, [x19, #I_LABELS]
    mov x0, x21
    mov x1, x20
    bl mg_strs_sort
    mov x22, #1
    mov x23, #1
1:  cmp x23, x20
    b.hs 15f
    sub x9, x22, #1
    add x0, x21, x9, lsl #4
    add x1, x21, x23, lsl #4
    bl mg_str_eq_s
    cbnz x0, 12f
    add x9, x21, x23, lsl #4
    ldp x10, x11, [x9]
    add x9, x21, x22, lsl #4
    stp x10, x11, [x9]
    add x22, x22, #1
12: add x23, x23, #1
    b 1b
15: str w22, [x19, #I_NLABELS]

2:  // 2. Dependencies: normalize underscore dep_types, then dedup (issue_id, depends_on_id, dep_type) keeping newest created_at (first on tie)
    ldr w20, [x19, #I_NDEPS]
    cbz w20, 4f
    ldr x21, [x19, #I_DEPS]
    mov x22, #0
21: cmp x22, x20
    b.hs 22f
    mov x9, #DEP_SIZE
    madd x0, x22, x9, x21
    add x0, x0, #D_TYPE
    bl mg_normalize_dep_type
    add x22, x22, #1
    b 21b
22: cmp w20, #2
    b.lo 4f
    // Allocate keep_idx array (u8[ndeps], initialized to 1)
    add x0, x20, #16
    bl SYM(arena_alloc)
    mov x22, x0                     // keep[]
    mov x9, #0
    mov w10, #1
23: cmp x9, x20
    b.hs 24f
    strb w10, [x22, x9]
    add x9, x9, #1
    b 23b
24: mov x23, #0                     // i
25: cmp x23, x20
    b.hs 35f
    ldrb w9, [x22, x23]
    cbz w9, 34f
    add x24, x23, #1                // j
26: cmp x24, x20
    b.hs 34f
    ldrb w9, [x22, x24]
    cbz w9, 33f
    mov x9, #DEP_SIZE
    madd x25, x23, x9, x21          // dep[i]
    madd x26, x24, x9, x21          // dep[j]
    add x0, x25, #D_ISSUE_ID
    add x1, x26, #D_ISSUE_ID
    bl mg_str_eq_s
    cbz x0, 33f
    add x0, x25, #D_TARGET
    add x1, x26, #D_TARGET
    bl mg_str_eq_s
    cbz x0, 33f
    add x0, x25, #D_TYPE
    add x1, x26, #D_TYPE
    bl mg_str_eq_s
    cbz x0, 33f
    // Same (issue_id, depends_on_id, type): keep newer created_at (first on tie)
    ldr x0, [x25, #D_CREATED_SEC]
    ldr w1, [x25, #D_CREATED_NS]
    ldr x2, [x26, #D_CREATED_SEC]
    ldr w3, [x26, #D_CREATED_NS]
    bl mg_date_cmp
    cmp x0, #0
    b.lt 27f
    strb wzr, [x22, x24]            // drop j (i >= j)
    b 33f
27: strb wzr, [x22, x23]            // drop i (j > i)
    b 34f
33: add x24, x24, #1
    b 26b
34: add x23, x23, #1
    b 25b
35: // Compact kept deps in place
    mov x23, #0                     // out
    mov x24, #0                     // in
36: cmp x24, x20
    b.hs 38f
    ldrb w9, [x22, x24]
    cbz w9, 37f
    cmp x23, x24
    b.eq 365f
    mov x9, #DEP_SIZE
    madd x0, x23, x9, x21
    madd x1, x24, x9, x21
    mov x2, #DEP_SIZE
    bl mg_memcpy
365: add x23, x23, #1
37: add x24, x24, #1
    b 36b
38: str w23, [x19, #I_NDEPS]

4:  // 3. Exact-duplicate comments dedup (same C_GIVEN, C_ISSUE_ID, C_AUTHOR, C_TEXT, C_ORDER)
    ldr w20, [x19, #I_NCOMMENTS]
    cmp w20, #2
    b.lo 5f
    ldr x21, [x19, #I_COMMENTS]
    mov x22, #1                     // out
    mov x23, #1                     // i
41: cmp x23, x20
    b.hs 48f
    mov x9, #COMMENT_SIZE
    madd x25, x23, x9, x21          // c[i]
    mov x24, #0                     // k < out
42: cmp x24, x22
    b.hs 46f
    mov x9, #COMMENT_SIZE
    madd x26, x24, x9, x21          // c[k]
    ldr x9, [x25, #C_GIVEN]
    ldr x10, [x26, #C_GIVEN]
    cmp x9, x10
    b.ne 45f
    ldr x9, [x25, #C_ORDER]
    ldr x10, [x26, #C_ORDER]
    cmp x9, x10
    b.ne 45f
    ldr w9, [x25, #(C_ORDER + 8)]
    ldr w10, [x26, #(C_ORDER + 8)]
    cmp w9, w10
    b.ne 45f
    add x0, x25, #C_ISSUE_ID
    add x1, x26, #C_ISSUE_ID
    bl mg_str_eq_s
    cbz x0, 45f
    add x0, x25, #C_AUTHOR
    add x1, x26, #C_AUTHOR
    bl mg_str_eq_s
    cbz x0, 45f
    add x0, x25, #C_TEXT
    add x1, x26, #C_TEXT
    bl mg_str_eq_s
    cbnz x0, 47f                    // exact dup -> drop!
45: add x24, x24, #1
    b 42b
46: cmp x22, x23
    b.eq 465f
    mov x9, #COMMENT_SIZE
    madd x0, x22, x9, x21
    mov x1, x25
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
465: add x22, x22, #1
47: add x23, x23, #1
    b 41b
48: str w22, [x19, #I_NCOMMENTS]

5:  // 4. Legacy Go-beads status aliases -> "closed"
    ldp x0, x1, [x19, #I_STATUS]
    bl mg_is_legacy_done_status
    cbz x0, 55f
    ADDR x9, mg_s_closed
    mov x10, #6
    stp x9, x10, [x19, #I_STATUS]
    ldr w9, [x19, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x19, #I_BITS]

55: // 5. Wisp detection
    ldp x0, x1, [x19, #I_ID]
    bl mg_has_wisp
    cbz x0, 6f
    ldr w9, [x19, #I_BITS]
    orr w9, w9, #IB_WISP
    str w9, [x19, #I_BITS]

6:  // 6. Clamp updated_at >= created_at BEFORE closed_at repair! (Wait: beads_rust repairs closed_at BEFORE clamping updated_at, check order!)
    // Exact beads_rust order: closed_at repair first, then external_ref trim, then updated_at clamp!
    // Wait: if status is terminal and closed_at is None, closed_at = updated_at (pre-clamp or post-clamp? In beads_rust line 14732 closed_at comes before line 14755 clamp).
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_TERMINAL
    b.eq 62f
    ldr x9, [x19, #I_CLOSED_AT]
    cbnz x9, 63f
    ldp x9, x10, [x19, #I_UPDATED_AT]
    stp x9, x10, [x19, #I_CLOSED_AT]
    b 63f
62: stp xzr, xzr, [x19, #I_CLOSED_AT]

63: // 7. Normalize external_ref: trim; empty -> None
    ldr x9, [x19, #I_EXTERNAL_REF]
    cbz x9, 65f
    add x0, x19, #I_EXTERNAL_REF
    bl SYM(text_trim)
    ldr x9, [x19, #(I_EXTERNAL_REF + 8)]
    cbnz x9, 65f
    stp xzr, xzr, [x19, #I_EXTERNAL_REF]

65: // 8. Clamp updated_at >= created_at
    ldr x0, [x19, #I_UPDATED_SEC]
    ldr w1, [x19, #I_UPDATED_NS]
    ldr x2, [x19, #I_CREATED_SEC]
    ldr w3, [x19, #I_CREATED_NS]
    bl mg_date_cmp
    tbz x0, #63, 7f
    ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    ldp x9, x10, [x19, #I_CREATED_AT]
    stp x9, x10, [x19, #I_UPDATED_AT]

7:  // 9. Recompute MR_CHASH & MR_SIG
    mov x0, x19
    add x1, x19, #MR_CHASH
    bl mg_content_hash
    mov x0, x19
    bl mg_compute_sig

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_rec_build_row_hashes(x0=M_VEC *raw_lines of M_KV (id, trimmed_line), x1=STR *out_json)
// Sorts raw_lines by id ascending and builds {"<id>":"<sha256(trimmed_line)>",...}.
.p2align 2
mg_rec_build_row_hashes:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]: sha256 (32), [sp, #112..175]: hex64 (64), [sp, #176..183]: scratch
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #MV_P]
    // Insertion sort raw_lines by key (id)
    cmp x22, #2
    b.lo 2f
    mov x23, #1
1:  cmp x23, x22
    b.hs 2f
    mov x24, x23
11: cbz x24, 15f
    sub x25, x24, #1
    add x0, x21, x25, lsl #5
    add x1, x21, x24, lsl #5
    bl mg_str_cmp
    cmp x0, #0
    b.le 15f
    add x9, x21, x25, lsl #5
    add x10, x21, x24, lsl #5
    ldp x11, x12, [x9]
    ldp x13, x14, [x10]
    stp x13, x14, [x9]
    stp x11, x12, [x10]
    ldp x11, x12, [x9, #16]
    ldp x13, x14, [x10, #16]
    stp x13, x14, [x9, #16]
    stp x11, x12, [x10, #16]
    mov x24, x25
    b 11b
15: add x23, x23, #1
    b 1b
2:  ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    mov w9, #'{'
    strb w9, [sp, #176]
    mov w9, #','
    strb w9, [sp, #177]
    mov w9, #':'
    strb w9, [sp, #178]
    mov w9, #'"'
    strb w9, [sp, #179]
    mov w9, #'}'
    strb w9, [sp, #180]
    add x0, sp, #176
    mov x1, #1
    bl SYM(out_bytes)
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    cbz x23, 31f
    add x0, sp, #177
    mov x1, #1
    bl SYM(out_bytes)
31: add x24, x21, x23, lsl #5
    ldp x0, x1, [x24, #MKV_K]
    bl SYM(out_quoted)
    add x0, sp, #178
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #MKV_V]
    add x2, sp, #80
    bl SYM(sha256)
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(hex32)
    add x0, sp, #179
    mov x1, #1
    bl SYM(out_bytes)
    add x0, sp, #112
    mov x1, #64
    bl SYM(out_bytes)
    add x0, sp, #179
    mov x1, #1
    bl SYM(out_bytes)
    add x23, x23, #1
    b 3b
4:  add x0, sp, #180
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x26
    mov x1, x20
    bl SYM(out_taken)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// mg_rec_skip_matches(x0=const M_REC *db_rec, x1=const M_REC *inc_rec, x2=const STR *target_id) -> 1 if matches else 0
// Exact port of skipped_import_matches_stored_issue (canonicalize_persisted_issue_defaults + normalize_issue_for_export + sync_equals).
.p2align 2
mg_rec_skip_matches:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db_rec
    mov x20, x1                     // inc_rec
    mov x21, x2                     // target_id
    cbz x19, 8f
    mov x0, x19
    bl mg_clone_rec
    mov x19, x0
    mov x0, x19
    bl mg_clear_empty_fields
    mov x0, x19
    bl mg_compute_sig

    mov x0, x20
    bl mg_clone_rec
    mov x20, x0
    ldp x9, x10, [x21]
    stp x9, x10, [x20, #I_ID]
    mov x0, x20
    bl mg_normalize_for_nodb
    mov x0, x20
    bl mg_clear_empty_fields
    mov x0, x20
    bl mg_compute_sig

    add x0, x19, #MR_SIG
    add x1, x20, #MR_SIG
    mov x2, #32
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_rec_close_audit_matches(x0=const M_REC *db_rec, x1=const M_REC *inc_rec) -> 1 if close_audit matches export
.p2align 2
mg_rec_close_audit_matches:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x19, 8f
    ldr x9, [x19, #MR_BYPASS]
    cbz x9, 8f                      // no local bypass audit -> always matches
    ldr x10, [x20, #MR_BYPASS]
    cbz x10, 7f                     // DB bypassed but JSONL didn't -> mismatch!
    add x0, x19, #MR_BY_REASON
    add x1, x20, #MR_BY_REASON
    bl mg_str_eq_s
    cbz x0, 7f
    add x0, x19, #MR_BY_GATES
    add x1, x20, #MR_BY_GATES
    bl mg_str_eq_s
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_rec_eh_sync_skip_only(x0=M_CTX *mc, x1=const uint32_t eh_roots[2], x2=const M_VEC *certs of M_KV,
//                          x3=const M_VEC *uncert_ids of STR) -> 0 or NOT_MINE
// Updates export_hashes directly on PAGER without disturbing unchanged rows or derived caches.
.p2align 2
mg_rec_eh_sync_skip_only:
    sub sp, sp, #512
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..351]:  DB view (256)
    // [sp, #352..375]: existing M_VEC of 40B { STR k; STR v; i64 rowid }
    // [sp, #384..455]: DB_VAL[3] (72)
    // [sp, #464..479]: STR rec
    // [sp, #480]:      last_rowid
    mov x19, x0                     // mc
    mov x20, x1                     // eh_roots[2]
    mov x21, x2                     // certs (M_KV)
    mov x22, x3                     // uncert_ids (STR)
    stp xzr, xzr, [sp, #352]
    str xzr, [sp, #368]

    // Read existing export_hashes from pager view
    ldr x0, [x19, #MC_DB]
    ldr x1, [x19, #MC_PAGER]
    add x2, sp, #96
    bl SYM(export_pager_view)
    add x0, sp, #96
    ldr w1, [x20, #0]
    ADDR x2, mg_eh_read_cb
    add x3, sp, #352
    bl SYM(tree_walk)
    cbnz x0, 9f

    // 1. Upsert certified rows (skip if existing hash matches!)
    ldp x23, x24, [x21, #MV_P]
    mov x25, #0
1:  cmp x25, x24
    b.hs 4f
    add x26, x23, x25, lsl #5       // M_KV *cert
    // Search existing[0..n]
    ldp x27, x28, [sp, #(352 + MV_P)]
    mov x9, #0
    str x9, [sp, #480]              // found_rowid = 0
11: cmp x9, x28
    b.hs 2f
    mov x10, #40
    madd x11, x9, x10, x27
    str x9, [sp, #488]
    str x11, [sp, #496]
    mov x0, x11
    mov x1, x26
    bl mg_str_eq_s
    ldr x9, [sp, #488]
    ldr x11, [sp, #496]
    cbnz x0, 15f
    add x9, x9, #1
    b 11b
15: // Found existing row at x11! Compare stored hash vs cert->MKV_V
    add x0, x11, #16
    add x1, x26, #MKV_V
    bl mg_str_eq_s
    cbnz x0, 3f                     // identical hash -> preserve existing exported_at!
    ldr x11, [sp, #496]
    ldr x9, [x11, #32]              // existing rowid
    str x9, [sp, #480]
    b 25f
2:  // New row: get table_last + 1
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #0]
    add x2, sp, #480
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #480]
    add x9, x9, #1
    str x9, [sp, #480]
    // Insert index entry for new row
    add x0, sp, #384
    ldp x1, x2, [x26, #MKV_K]
    bl mg_dv_text
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #4]
    add x2, sp, #384
    ldr x3, [sp, #480]
    mov x4, #1
    bl mg_idx1
    cbnz x0, 9f
25: // Build 3-column record (issue_id, content_hash, exported_at=now_rfc) and table_put
    add x0, sp, #384
    ldp x1, x2, [x26, #MKV_K]
    bl mg_dv_text
    add x0, sp, #(384 + DV_SIZE)
    ldp x1, x2, [x26, #MKV_V]
    bl mg_dv_text
    add x0, sp, #(384 + 2 * DV_SIZE)
    ldp x1, x2, [x19, #MC_NOW_RFC]
    bl mg_dv_text
    add x0, sp, #384
    mov x1, #3
    add x2, sp, #464
    bl SYM(record_make)
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #0]
    ldr x2, [sp, #480]
    add x3, sp, #464
    bl SYM(table_put)
    cbnz x0, 9f
3:  add x25, x25, #1
    b 1b

4:  // 2. Delete uncertified targets if present in existing
    ldp x23, x24, [x22, #MV_P]
    mov x25, #0
41: cmp x25, x24
    b.hs 8f
    add x26, x23, x25, lsl #4       // STR *uid
    ldp x27, x28, [sp, #(352 + MV_P)]
    mov x9, #0
42: cmp x9, x28
    b.hs 49f
    mov x10, #40
    madd x11, x9, x10, x27
    str x9, [sp, #488]
    str x11, [sp, #496]
    mov x0, x11
    mov x1, x26
    bl mg_str_eq_s
    ldr x9, [sp, #488]
    ldr x11, [sp, #496]
    cbnz x0, 45f
    add x9, x9, #1
    b 42b
45: // Drop index + table row
    ldr x9, [x11, #32]
    str x9, [sp, #480]
    add x0, sp, #384
    ldp x1, x2, [x26]
    bl mg_dv_text
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #4]
    add x2, sp, #384
    ldr x3, [sp, #480]
    mov x4, #0
    bl mg_idx1
    cbnz x0, 9f
    ldr x0, [x19, #MC_PAGER]
    ldr w1, [x20, #0]
    ldr x2, [sp, #480]
    bl SYM(table_drop)
    cbnz x0, 9f
49: add x25, x25, #1
    b 41b

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #512
    ret

// mg_rec_emit_id_array(x0=const M_VEC *ids of STR, x1=max_count)
.p2align 2
mg_rec_emit_id_array:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    cmp x20, x1
    csel x20, x1, x20, hi
    mov w9, #','
    strb w9, [sp, #48]
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    cbz x21, 15f
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
15: add x9, x19, x21, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 1b
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_rec_emit_bool(x0=val): writes "true" or "false"
.p2align 2
mg_rec_emit_bool:
    cbz x0, 1f
    ADDR x0, mg_s_true
    mov x1, #4
    b SYM(out_bytes)
1:  ADDR x0, mg_s_false
    mov x1, #5
    b SYM(out_bytes)

// mg_rec_emit_json(x0=REC_CTX *rc): exact br.sync.reconcile.v1 JSON
.p2align 2
mg_rec_emit_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    MG_PUT mg_rc_j_1
    ldr x9, [x19, #RC_DRY_RUN]
    cbnz x9, 1f
    MG_PUT mg_rc_j_app_m
    b 2f
1:  MG_PUT mg_rc_j_dry_m
2:  ldp x0, x1, [x19, #RC_ABS_JSONL]
    bl SYM(out_quoted)
    MG_PUT mg_rc_j_2
    ldr x0, [x19, #RC_REC_COUNT]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_3
    ldr x0, [x19, #RC_EPH_SKIP]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_4
    ldp x0, x1, [x19, #RC_FILE_HASH]
    bl SYM(out_quoted)
    MG_PUT mg_rc_j_5
    ldp x0, x1, [x19, #RC_MTIME]
    bl SYM(out_quoted)
    MG_PUT mg_rc_j_6
    ldr x0, [x19, #RC_SIZE_U64]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_7
    ldr x0, [x19, #RC_DB_COUNT]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_8
    ldr x0, [x19, #RC_HASH_MATCH]
    bl mg_rec_emit_bool
    MG_PUT mg_rc_j_9
    ldr x0, [x19, #RC_CREATED]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_10
    ldr x0, [x19, #RC_UPDATED]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_11
    ldr x0, [x19, #RC_SKIP_EQ]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_12
    ldr x0, [x19, #RC_SKIP_OLD]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_13
    ldr x0, [x19, #RC_SKIP_TOMB]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_14
    ldr x0, [x19, #RC_DB_ONLY]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_15
    add x0, x19, #RC_CREATED_IDS
    mov x1, #50
    bl mg_rec_emit_id_array
    MG_PUT mg_rc_j_16
    add x0, x19, #RC_UPDATED_IDS
    mov x1, #50
    bl mg_rec_emit_id_array
    MG_PUT mg_rc_j_17
    add x0, x19, #RC_DB_ONLY_IDS
    mov x1, #50
    bl mg_rec_emit_id_array
    MG_PUT mg_rc_j_18
    ldr x0, [x19, #RC_REL_LBL]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_19
    ldr x0, [x19, #RC_REL_DEP]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_20
    ldr x0, [x19, #RC_REL_CMT]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_21
    ldr x0, [x19, #RC_EV_BEFORE]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_22
    ldr x0, [x19, #RC_EV_AFTER]
    bl SYM(out_u64)
    ldr x9, [x19, #RC_DRY_RUN]
    cbnz x9, 3f
    MG_PUT mg_rc_j_a1
    ldr x0, [x19, #RC_EXP_HASHES]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_a2
    ldr x0, [x19, #RC_LOCAL_WINS]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_a3
    ldr x0, [x19, #RC_ORPHANS]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_a4
    ldr x0, [x19, #RC_BLOCKED_N]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_a5
    ldr x0, [x19, #RC_CHILD_N]
    bl SYM(out_u64)
    MG_PUT mg_rc_j_a6
    ldr x0, [x19, #RC_NEEDS_FLUSH]
    bl mg_rec_emit_bool
    MG_PUT mg_rc_j_a7
    ldr x0, [x19, #RC_META_REP]
    bl mg_rec_emit_bool
    MG_PUT mg_rc_j_a8
3:  mov w9, #'}'
    strb w9, [sp, #32]
    mov w9, #10
    strb w9, [sp, #33]
    add x0, sp, #32
    mov x1, #2
    bl SYM(out_bytes)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_rec_emit_text(x0=REC_CTX *rc): exact render_reconcile_receipt_text
.p2align 2
mg_rec_emit_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w9, #10
    strb w9, [sp, #32]
    ldr x9, [x19, #RC_DRY_RUN]
    cbnz x9, 1f
    MG_PUT mg_rc_t_hdr_app
    b 2f
1:  MG_PUT mg_rc_t_hdr_dry
2:  MG_PUT mg_rc_t_recs1
    ldr x0, [x19, #RC_REC_COUNT]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_recs2
    ldr x0, [x19, #RC_EPH_SKIP]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_recs3
    ldr x0, [x19, #RC_CREATED]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_upd
    ldr x0, [x19, #RC_UPDATED]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_del
    ldr x0, [x19, #RC_SKIP_EQ]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_eq
    ldr x0, [x19, #RC_SKIP_OLD]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_old
    ldr x0, [x19, #RC_SKIP_TOMB]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_tomb
    ldr x0, [x19, #RC_DB_ONLY]
    cbz x0, 3f
    MG_PUT mg_rc_t_dbonly
    ldr x0, [x19, #RC_DB_ONLY]
    bl SYM(out_u64)
    add x0, sp, #32
    mov x1, #1
    bl SYM(out_bytes)
3:  MG_PUT mg_rc_t_ev1
    ldr x0, [x19, #RC_EV_BEFORE]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_ev2
    ldr x0, [x19, #RC_EV_AFTER]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_ev3
    ldr x9, [x19, #RC_HASH_MATCH]
    cbz x9, 4f
    ldr x9, [x19, #RC_CREATED]
    ldr x10, [x19, #RC_UPDATED]
    orr x9, x9, x10
    cbz x9, 4f
    MG_PUT mg_rc_t_feq
4:  ldr x9, [x19, #RC_DRY_RUN]
    cbnz x9, 8f
    MG_PUT mg_rc_t_rel1
    ldr x0, [x19, #RC_REL_LBL]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_rel2
    ldr x0, [x19, #RC_REL_DEP]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_rel3
    ldr x0, [x19, #RC_REL_CMT]
    bl SYM(out_u64)
    MG_PUT mg_rc_t_rel4
    ldr x0, [x19, #RC_ORPHANS]
    cbz x0, 5f
    MG_PUT mg_rc_t_orph
    ldr x0, [x19, #RC_ORPHANS]
    bl SYM(out_u64)
    add x0, sp, #32
    mov x1, #1
    bl SYM(out_bytes)
5:  ldr x9, [x19, #RC_META_REP]
    cbz x9, 6f
    MG_PUT mg_rc_t_mrep
6:  ldr x9, [x19, #RC_NEEDS_FLUSH]
    cbz x9, 9f
    MG_PUT mg_rc_t_nflush
    b 9f
8:  MG_PUT mg_rc_t_dryhint
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_rec_emit_unusable_prefix(x0=M_CTX *mc) -> exit status (7)
.p2align 2
mg_rec_emit_unusable_prefix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR raw_pfx, [sp, #48..63]: STR msg
    stp xzr, xzr, [sp, #32]
    ADDR x0, mg_ck_issue_pfx
    add x1, sp, #32
    bl SYM(setup_config_get)
    cbnz x0, 1f
    ADDR x0, mg_ck_pfx
    add x1, sp, #32
    bl SYM(setup_config_get)
1:  ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_pfx1
    ldp x0, x1, [sp, #32]
    cbnz x0, 2f
    ADDR x0, mg_s_dot
    mov x1, #0
2:  bl SYM(out_quoted)
    MG_PUT mg_rc_err_pfx2
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_rec_apply_to_db(x0=REC_CTX *rc) -> 0 ok, >0 error, or NOT_MINE
.p2align 2
mg_rec_apply_to_db:
    sub sp, sp, #928
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    // [sp, #96..207]:  IMPORT_PLAN (112)
    // [sp, #208..271]: CHANGE (64)
    // [sp, #272..303]: uint32_t eroots[8] (32)
    // [sp, #304..311]: uint32_t eh_roots[2] (8)
    // [sp, #312..335]: ip_rows M_VEC of IMPORT_ROW (24)
    // [sp, #336..359]: ip_counters M_VEC of 32B (24)
    // [sp, #360..383]: ip_behind M_VEC of M_KV (24)
    // [sp, #384..407]: cert_vec M_VEC of M_KV (24)
    // [sp, #408..431]: uncert_ids M_VEC of STR (24)
    // [sp, #432..455]: applied_ids M_VEC of STR (24)
    // [sp, #456..479]: cert_bypass_recs M_VEC of M_REC * (24)
    // [sp, #480..503]: pre_nonapp_dangling M_VEC of IWL_SIZE (24)
    // [sp, #504..527]: all_post_ids M_VEC of STR (24)
    // [sp, #528..783]: DB view (256)
    // [sp, #784..799]: STR row_hashes_json
    // [sp, #800..815]: STR key_tmp
    // [sp, #816..831]: STR val_tmp
    // [sp, #832..847]: scratch
    // [sp, #848..863]: scratch2
    // [sp, #864..887]: ip_certs_merged M_VEC of M_KV (24)
    // [sp, #888..911]: exist_eh M_VEC of 40B (24)
    mov x19, x0                     // rc
    ldr x20, [x19, #RC_MC]          // mc
    add x0, sp, #96
    mov x1, #432
    bl mg_memzero
    str xzr, [sp, #864]
    str xzr, [sp, #872]
    str xzr, [sp, #880]
    str xzr, [sp, #888]
    str xzr, [sp, #896]
    str xzr, [sp, #904]

    // 1. Scan sqlite_master for extra roots + export_hashes roots
    ldr x0, [x20, #MC_DB]
    mov w1, #1
    ADDR x2, mg_extra_roots_cb
    add x3, sp, #272
    bl SYM(tree_walk)
    cbnz x0, .Lrad_nm
    ldr x0, [x20, #MC_DB]
    mov w1, #1
    ADDR x2, mg_eh_roots_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, .Lrad_nm
    ldr w9, [sp, #304]
    cbz w9, .Lrad_nm
    ldr w9, [sp, #308]
    cbz w9, .Lrad_nm

    // 2. Read existing export_hashes rows
    ldr x0, [x20, #MC_DB]
    ldr w1, [sp, #304]
    ADDR x2, mg_eh_read_cb
    add x3, sp, #888
    bl SYM(tree_walk)
    cbnz x0, .Lrad_nm

    // 3. Process each action in RC_ACTIONS:
    //    - Apply collision_renames (incoming_id -> target_id) to rec's id/deps/comments
    //    - Validate Create/Update rows before touching pager
    //    - Build ip_rows, applied_ids, cert_vec, uncert_ids, cert_bypass_recs, RC_LOCAL_WINS
    ldr x21, [x19, #(RC_ACTIONS + MV_P)]
    ldr x22, [x19, #(RC_ACTIONS + MV_N)]
    mov x23, #0
1:  cmp x23, x22
    b.hs 4f
    mov x9, #RA_SIZE
    madd x24, x23, x9, x21          // R_ACT *act
    ldr x25, [x24, #RA_REC]         // M_REC *rec
    ldr x26, [x24, #RA_KIND]        // kind

    // Apply collision_renames if RC_COLL_RENS non-empty
    ldr x9, [x19, #(RC_COLL_RENS + MV_N)]
    cbz x9, 15f
    mov x0, x25
    bl mg_clone_rec
    mov x25, x0
    str x25, [x24, #RA_REC]
    // Rename rec->I_ID
    add x0, x19, #RC_COLL_RENS
    mov x1, x25
    bl mg_kv_find
    cbz x0, 11f
    add x1, x0, #MKV_V
    mov x0, x25
    bl mg_set_id
11: // Rename deps (issue_id & depends_on_id)
    ldr w27, [x25, #I_NDEPS]
    mov x28, #0
12: cmp x28, x27
    b.hs 13f
    ldr x9, [x25, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x9, x28, x10, x9
    str x9, [sp, #832]
    add x0, x19, #RC_COLL_RENS
    add x1, x9, #D_ISSUE_ID
    bl mg_kv_find
    cbz x0, 121f
    ldr x9, [sp, #832]
    ldp x10, x11, [x0, #MKV_V]
    stp x10, x11, [x9, #D_ISSUE_ID]
121: ldr x9, [sp, #832]
    add x0, x19, #RC_COLL_RENS
    add x1, x9, #D_TARGET
    bl mg_kv_find
    cbz x0, 122f
    ldr x9, [sp, #832]
    ldp x10, x11, [x0, #MKV_V]
    stp x10, x11, [x9, #D_TARGET]
122: add x28, x28, #1
    b 12b
13: // Rename comments (issue_id)
    ldr w27, [x25, #I_NCOMMENTS]
    mov x28, #0
14: cmp x28, x27
    b.hs 15f
    ldr x9, [x25, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x9, x28, x10, x9
    str x9, [sp, #832]
    add x0, x19, #RC_COLL_RENS
    add x1, x9, #C_ISSUE_ID
    bl mg_kv_find
    cbz x0, 141f
    ldr x9, [sp, #832]
    ldp x10, x11, [x0, #MKV_V]
    stp x10, x11, [x9, #C_ISSUE_ID]
141: add x28, x28, #1
    b 14b

15: // Branch on kind: 0=Create, 1=Update vs 2/3/4=Skip
    cmp x26, #2
    b.hs 3f

    // ---- Create or Update ----
    add x0, sp, #432                // applied_ids
    add x1, x24, #RA_TARGET_ID
    bl mg_strvec_add_uniq

    // Add IMPORT_ROW to ip_rows
    add x0, sp, #312
    mov x1, #IW_SIZE
    bl mg_vec_push
    mov x27, x0                     // IMPORT_ROW *iw
    cmp x26, #0
    mov w9, #IW_NEW
    mov w10, #IW_IN_PLACE
    csel w9, w9, w10, eq
    str w9, [x27, #IW_KIND]
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x27, #IW_ID]
    // Ensure rec->I_ID == target_id and MR_FLAGS has MF_FROM_FILE (NULL content_hash? Wait: import sets content_hash = computed_hash!)
    // IMPORTANT: reconcile's process_import_action -> upsert_issue_for_import stores issue.content_hash = Some(computed_hash)!
    // So clear MF_FROM_FILE and set MR_CHASH = RA_CHASH!
    mov x0, x25
    add x1, x24, #RA_TARGET_ID
    bl mg_set_id
    ldp x9, x10, [x24, #RA_CHASH]
    str x9, [x25, #MR_CHASH]
    str x10, [x25, #(MR_CHASH + 8)]
    ldr x9, [x25, #MR_FLAGS]
    bic x9, x9, #MF_FROM_FILE
    str x9, [x25, #MR_FLAGS]

    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [x27, #IW_VALS]
    mov x2, x0
    mov x0, x25
    add x1, x20, #MC_NOW
    bl mg_build_issue_vals
    cbnz x0, .Lrad_nm

    // Labels (already sorted & deduped by mg_normalize_for_reconcile!)
    ldr w9, [x25, #I_NLABELS]
    ldr x10, [x25, #I_LABELS]
    stp x10, x9, [x27, #IW_LABELS]

    // Dependencies (STR[7] IWL entries, deduplicated on (issue_id, depends_on_id, type))
    ldr w28, [x25, #I_NDEPS]
    cbz w28, 22f
    mov x9, #IWL_SIZE
    mul x0, x28, x9
    bl SYM(arena_alloc)
    stp x0, x28, [x27, #IW_LINKS]
    str x0, [sp, #832]              // dst base
    mov x9, #0
21: cmp x9, x28
    b.hs 22f
    str x9, [sp, #840]
    ldr x10, [x25, #I_DEPS]
    mov x11, #DEP_SIZE
    madd x10, x9, x11, x10          // DEP *d
    ldr x12, [sp, #832]
    mov x11, #IWL_SIZE
    madd x12, x9, x11, x12          // IWL *dst
    str x10, [sp, #848]
    str x12, [sp, #856]
    ldp x0, x1, [x24, #RA_TARGET_ID]
    stp x0, x1, [x12, #0]
    ldp x0, x1, [x10, #D_TARGET]
    stp x0, x1, [x12, #16]
    ldp x0, x1, [x10, #D_TYPE]
    stp x0, x1, [x12, #32]
    ldr x0, [x10, #D_CREATED_SEC]
    ldr w1, [x10, #D_CREATED_NS]
    str x0, [sp, #800]
    str w1, [sp, #808]
    str wzr, [sp, #812]
    add x0, sp, #800
    add x1, x12, #48
    bl mg_fmt_rfc_plus
    ldr x10, [sp, #848]
    ldr x12, [sp, #856]
    ldp x0, x1, [x10, #D_CREATED_BY]
    cbnz x0, 211f
    ADDR x0, mg_s_import
    mov x1, #6
211: stp x0, x1, [x12, #64]
    ldp x0, x1, [x10, #D_METADATA]
    cbnz x0, 212f
    ADDR x0, mg_s_empty_obj
    mov x1, #2
212: stp x0, x1, [x12, #80]
    ldp x0, x1, [x10, #D_THREAD]
    cbnz x0, 213f
    ADDR x0, mg_s_dot
    mov x1, #0
213: stp x0, x1, [x12, #96]
    ldr x9, [sp, #840]
    add x9, x9, #1
    b 21b

22: // Comments (IWC_SIZE entries)
    ldr w28, [x25, #I_NCOMMENTS]
    cbz w28, 25f
    mov x9, #IWC_SIZE
    mul x0, x28, x9
    bl SYM(arena_alloc)
    stp x0, x28, [x27, #IW_CMTS]
    str x0, [sp, #832]
    mov x9, #0
23: cmp x9, x28
    b.hs 25f
    str x9, [sp, #840]
    ldr x10, [x25, #I_COMMENTS]
    mov x11, #COMMENT_SIZE
    madd x10, x9, x11, x10
    ldr x12, [sp, #832]
    mov x11, #IWC_SIZE
    madd x12, x9, x11, x12
    ldr x0, [x10, #C_GIVEN]
    str x0, [x12, #IWC_NUMBER]
    ldp x0, x1, [x24, #RA_TARGET_ID]
    stp x0, x1, [x12, #(IWC_TEXTS + 0)]
    ldp x0, x1, [x10, #C_AUTHOR]
    stp x0, x1, [x12, #(IWC_TEXTS + 16)]
    ldp x0, x1, [x10, #C_TEXT]
    stp x0, x1, [x12, #(IWC_TEXTS + 32)]
    ldr x0, [x10, #C_ORDER]
    ldr w1, [x10, #(C_ORDER + 8)]
    str x0, [sp, #800]
    str w1, [sp, #808]
    str wzr, [sp, #812]
    add x0, sp, #800
    add x1, x12, #(IWC_TEXTS + 48)
    bl mg_fmt_rfc_plus
    ldr x9, [sp, #840]
    add x9, x9, #1
    b 23b

25: // Close bypass audit on Create/Update
    ldr x9, [x25, #MR_BYPASS]
    cbz x9, 26f
    add x0, sp, #456
    mov x1, #8
    bl mg_vec_push
    str x25, [x0]
26: // Check if DB already had a DIFFERENT close_metadata bypass audit that conflicts with incoming!
    ldr x0, [x24, #RA_DB_REC]
    mov x1, x25
    bl mg_rec_close_audit_matches
    cbz x0, 27f
    // Certified! Upsert into cert_vec (unique by target_id)
    add x0, sp, #384
    add x1, x24, #RA_TARGET_ID
    bl mg_kv_find
    cbnz x0, 29f
    add x0, sp, #384
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #RA_CHASH]
    stp x9, x10, [x0, #MKV_V]
    b 29f
27: ldr x9, [x19, #RC_LOCAL_WINS]
    add x9, x9, #1
    str x9, [x19, #RC_LOCAL_WINS]
    b 29f

3:  // ---- SkipEqual / SkipOlder / SkipTombstone: certify against live DB row! ----
    ldr x0, [x24, #RA_DB_REC]
    mov x1, x25
    add x2, x24, #RA_TARGET_ID
    bl mg_rec_skip_matches
    cbz x0, 35f
    // Payload matches! Check close_audit
    ldr x0, [x24, #RA_DB_REC]
    mov x1, x25
    bl mg_rec_close_audit_matches
    cbz x0, 35f
    // If incoming has bypassed_policy==1 and DB didn't, persist to close_metadata!
    ldr x9, [x25, #MR_BYPASS]
    cbz x9, 32f
    ldr x10, [x24, #RA_DB_REC]
    ldr x11, [x10, #MR_BYPASS]
    cbnz x11, 32f
    mov x0, x25
    add x1, x24, #RA_TARGET_ID
    bl mg_set_id
    add x0, sp, #456
    mov x1, #8
    bl mg_vec_push
    str x25, [x0]
32: // Certified!
    add x0, sp, #384
    add x1, x24, #RA_TARGET_ID
    bl mg_kv_find
    cbnz x0, 29f
    add x0, sp, #384
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #RA_CHASH]
    stp x9, x10, [x0, #MKV_V]
    b 29f
35: // Uncertified local win!
    ldr x9, [x19, #RC_LOCAL_WINS]
    add x9, x9, #1
    str x9, [x19, #RC_LOCAL_WINS]

29: add x23, x23, #1
    b 1b

4:  // 4. Compute RC_EXP_HASHES = cert_vec.n, uncert_ids (plan target_ids NOT in cert_vec), RC_NEEDS_FLUSH, RC_META_REP=1
    ldr x9, [sp, #(384 + MV_N)]
    str x9, [x19, #RC_EXP_HASHES]
    ldr x21, [x19, #(RC_TARGET_IDS + MV_P)]
    ldr x22, [x19, #(RC_TARGET_IDS + MV_N)]
    mov x23, #0
41: cmp x23, x22
    b.hs 42f
    add x24, x21, x23, lsl #4
    add x0, sp, #384
    mov x1, x24
    bl mg_kv_find
    cbnz x0, 415f
    add x0, sp, #408                // uncert_ids
    mov x1, x24
    bl mg_strvec_add_uniq
415: add x23, x23, #1
    b 41b

42: ldr x9, [x19, #RC_LOCAL_WINS]
    ldr x10, [x19, #RC_DB_ONLY]
    orr x9, x9, x10
    cmp x9, #0
    cset x9, ne
    str x9, [x19, #RC_NEEDS_FLUSH]
    mov x9, #1
    str x9, [x19, #RC_META_REP]

    // 5. Build jsonl_row_hashes from raw JSONL lines
    add x0, x19, #RC_RAW_LINES
    add x1, sp, #784
    bl mg_rec_build_row_hashes

    // 6. Open pager + build CHANGE
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #MC_PAGER]
    mov x1, x0
    ldr x0, [x20, #MC_DB]
    bl SYM(pager_open)
    cbnz x0, .Lrad_nm

    add x25, sp, #208
    ldr x9, [x20, #MC_PAGER]
    ldr x10, [x20, #MC_DB]
    stp x9, x10, [x25, #CH_PAGER]
    add x9, x20, #MC_SETUP
    str x9, [x25, #CH_SETUP]
    ldp x9, x10, [x20, #MC_ACTOR]
    stp x9, x10, [x25, #CH_ACTOR]
    ldp x9, x10, [x20, #MC_NOW]
    stp x9, x10, [x25, #CH_NOW]
    str xzr, [x25, #CH_WISH]

    // 7. Build metadata updates in ip_behind
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_last_imp
    mov x10, #mg_mk_last_imp_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x20, #MC_NOW_RFC]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_chash
    mov x10, #mg_mk_chash_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #RC_FILE_HASH]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_mtime
    mov x10, #mg_mk_mtime_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #RC_MTIME]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_size
    mov x10, #mg_mk_size_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #RC_SIZE_STR]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_fast
    mov x10, #mg_mk_fast_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #RC_FAST_WIT]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_rhashes
    mov x10, #mg_mk_rhashes_len
    stp x9, x10, [x0, #MKV_K]
    ldr x9, [sp, #784]
    ldr x10, [sp, #792]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_rver
    mov x10, #mg_mk_rver_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_one
    mov x10, #1
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_unimp
    mov x10, #mg_mk_unimp_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]
    ldr x9, [x19, #RC_NEEDS_FLUSH]
    cbz x9, 5f
    add x0, sp, #360
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_nflush
    mov x10, #mg_mk_nflush_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_true
    mov x10, #4
    stp x9, x10, [x0, #MKV_V]

5:  // 8. Branch: Case A (applied_ids non-empty -> change_import) vs Case B (skip-only -> direct EH + metadata)
    ldr x9, [sp, #(432 + MV_N)]
    cbz x9, 7f

    // ---- Case A: rows created or updated -> change_import! ----
    // 8a. Build all_post_ids = MC_LEFT ids + MC_EPH_IDS + applied_ids (for child counters + non-applied dangling dep check)
    ldr x21, [x20, #(MC_LEFT + MV_P)]
    ldr x22, [x20, #((MC_LEFT + MV_P) + 8)]
    mov x23, #0
51: cmp x23, x22
    b.hs 52f
    add x0, sp, #504
    ldr x1, [x21, x23, lsl #3]
    bl mg_strvec_add_uniq
    add x23, x23, #1
    b 51b
52: ldr x21, [x20, #(MC_EPH_IDS + MV_P)]
    ldr x22, [x20, #((MC_EPH_IDS + MV_P) + 8)]
    mov x23, #0
53: cmp x23, x22
    b.hs 54f
    add x0, sp, #504
    add x1, x21, x23, lsl #4
    bl mg_strvec_add_uniq
    add x23, x23, #1
    b 53b
54: ldp x21, x22, [sp, #(432 + MV_P)]
    mov x23, #0
55: cmp x23, x22
    b.hs 56f
    add x0, sp, #504
    add x1, x21, x23, lsl #4
    bl mg_strvec_add_uniq
    add x23, x23, #1
    b 55b

56: // Record any pre-existing dangling deps on NON-applied DB issues so we can restore them if tb_links_prune drops them!
    ldr x21, [x20, #(MC_LEFT + MV_P)]
    ldr x22, [x20, #((MC_LEFT + MV_P) + 8)]
    mov x23, #0
561: cmp x23, x22
    b.hs 57f
    ldr x24, [x21, x23, lsl #3]     // db M_REC *
    add x0, sp, #432
    mov x1, x24
    bl mg_strvec_has
    cbnz x0, 569f                   // applied issue -> its orphans SHOULD be pruned
    ldr w25, [x24, #I_NDEPS]
    mov x26, #0
562: cmp x26, x25
    b.hs 569f
    ldr x9, [x24, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x27, x26, x10, x9
    ldp x0, x1, [x27, #D_TARGET]
    bl mg_starts_external
    cbnz x0, 568f
    add x0, sp, #504
    add x1, x27, #D_TARGET
    bl mg_strvec_has
    cbnz x0, 568f
    // Non-applied dangling dep! Save as IWL_SIZE in pre_nonapp_dangling
    add x0, sp, #480
    mov x1, #IWL_SIZE
    bl mg_vec_push
    mov x28, x0
    ldp x0, x1, [x27, #D_ISSUE_ID]
    stp x0, x1, [x28, #0]
    ldp x0, x1, [x27, #D_TARGET]
    stp x0, x1, [x28, #16]
    ldp x0, x1, [x27, #D_TYPE]
    stp x0, x1, [x28, #32]
    ldr x0, [x27, #D_CREATED_SEC]
    ldr w1, [x27, #D_CREATED_NS]
    str x0, [sp, #800]
    str w1, [sp, #808]
    str wzr, [sp, #812]
    add x0, sp, #800
    add x1, x28, #48
    bl mg_fmt_rfc_plus
    ldp x0, x1, [x27, #D_CREATED_BY]
    cbnz x0, 563f
    ADDR x0, mg_s_import
    mov x1, #6
563: stp x0, x1, [x28, #64]
    ldp x0, x1, [x27, #D_METADATA]
    cbnz x0, 564f
    ADDR x0, mg_s_empty_obj
    mov x1, #2
564: stp x0, x1, [x28, #80]
    ldp x0, x1, [x27, #D_THREAD]
    cbnz x0, 565f
    ADDR x0, mg_s_dot
    mov x1, #0
565: stp x0, x1, [x28, #96]
568: add x26, x26, #1
    b 562b
569: add x23, x23, #1
    b 561b

57: // Build child counters from all_post_ids (pass empty final_rows + all_post_ids as eph_ids!)
    str xzr, [sp, #832]
    str xzr, [sp, #840]
    str xzr, [sp, #848]
    add x0, sp, #832
    add x1, sp, #504
    add x2, sp, #336
    bl mg_compute_child_counters

    // Build ip_certs_merged = cert_vec U {existing export_hashes NOT in RC_TARGET_IDS}
    ldp x21, x22, [sp, #(384 + MV_P)]
    mov x23, #0
58: cmp x23, x22
    b.hs 585f
    add x0, sp, #864
    mov x1, #MKV_SIZE
    bl mg_vec_push
    add x9, x21, x23, lsl #5
    ldp x10, x11, [x9, #MKV_K]
    stp x10, x11, [x0, #MKV_K]
    ldp x10, x11, [x9, #MKV_V]
    stp x10, x11, [x0, #MKV_V]
    add x23, x23, #1
    b 58b
585: ldr x21, [sp, #(888 + MV_P)]
    ldr x22, [sp, #((888 + MV_P) + 8)]
    mov x23, #0
586: cmp x23, x22
    b.hs 59f
    mov x9, #40
    madd x24, x23, x9, x21          // existing EH entry (STR k, STR v, i64 rowid)
    add x0, x19, #RC_TARGET_IDS
    mov x1, x24
    bl mg_strvec_has
    cbnz x0, 588f                   // in plan -> governed by cert_vec / uncert_ids
    add x0, sp, #864
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #0]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #16]
    stp x9, x10, [x0, #MKV_V]
588: add x23, x23, #1
    b 586b

59: // Assemble IMPORT_PLAN and call change_import!
    add x24, sp, #96
    ldp x9, x10, [sp, #(312 + MV_P)]
    stp x9, x10, [x24, #IP_ROWS]
    ldr x9, [sp, #(864 + MV_P)]
    ldr x10, [sp, #((864 + MV_P) + 8)]
    stp x9, x10, [x24, #IP_CERTS]
    stp xzr, xzr, [x24, #IP_BEFORE]
    ldp x9, x10, [sp, #(360 + MV_P)]
    stp x9, x10, [x24, #IP_BEHIND]
    ldp x9, x10, [sp, #(336 + MV_P)]
    stp x9, x10, [x24, #IP_COUNTERS]
    mov x9, #1
    str x9, [x24, #IP_ONLY_SKIPS]   // preserve DB-only export_hashes timestamps & drop only uncertified!
    str xzr, [x24, #IP_PACKED]

    add x0, sp, #208
    mov x1, x24
    bl SYM(change_import)
    cbnz x0, .Lrad_nm

    // Adjust orphan_dependencies_cleaned: restore any non-applied dangling deps pruned by tb_links_prune!
    ldr x21, [sp, #(96 + IP_PRUNED)]
    ldp x22, x23, [sp, #(480 + MV_P)]
    mov x24, #0
61: cmp x24, x23
    b.hs 62f
    mov x9, #IWL_SIZE
    madd x2, x24, x9, x22
    mov x0, x20
    add x1, sp, #272
    bl mg_reinsert_dep
    cbnz x0, .Lrad_nm
    cbz x21, 615f
    sub x21, x21, #1
615: add x24, x24, #1
    b 61b
62: str x21, [x19, #RC_ORPHANS]

    // Count blocked_issues_cache and child_counters entries on post-apply pager view!
    ldr x0, [x20, #MC_DB]
    ldr x1, [x20, #MC_PAGER]
    add x2, sp, #528
    bl SYM(export_pager_view)
    str xzr, [x19, #RC_BLOCKED_N]
    add x0, sp, #528
    ldr x9, [x20, #MC_DB]
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    ADDR x2, mg_count_rows_cb
    add x3, x19, #RC_BLOCKED_N
    bl SYM(tree_walk)
    cbnz x0, .Lrad_nm
    str xzr, [x19, #RC_CHILD_N]
    add x0, sp, #528
    ldr x9, [x20, #MC_DB]
    ldr w1, [x9, #DB_ROOT_CHILD_COUNTERS]
    ADDR x2, mg_count_rows_cb
    add x3, x19, #RC_CHILD_N
    bl SYM(tree_walk)
    cbnz x0, .Lrad_nm
    b 8f

7:  // ---- Case B: skip-only (applied_ids empty) -> direct export_hashes + metadata only! ----
    mov x0, x20
    add x1, sp, #304
    add x2, sp, #384
    add x3, sp, #408
    bl mg_rec_eh_sync_skip_only
    cbnz x0, .Lrad_nm
    ldp x21, x22, [sp, #(360 + MV_P)]
    mov x23, #0
71: cmp x23, x22
    b.hs 8f
    add x24, x21, x23, lsl #5
    add x0, sp, #208
    add x1, x24, #MKV_K
    add x2, x24, #MKV_V
    bl SYM(change_metadata)
    cbnz x0, .Lrad_nm
    add x23, x23, #1
    b 71b

8:  // 9. Persist any close_metadata bypass records collected in cert_bypass_recs
    ldp x21, x22, [sp, #(456 + MV_P)]
    mov x23, #0
81: cmp x23, x22
    b.hs 85f
    mov x0, x20
    add x1, sp, #272
    ldr x2, [x21, x23, lsl #3]
    bl mg_insert_close_meta_bypass
    cbnz x0, .Lrad_nm
    add x23, x23, #1
    b 81b

85: // 10. Commit pager!
    ldr x0, [x20, #MC_PAGER]
    add x1, x20, #MC_SETUP
    add x2, x20, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lrad_io
    mov x0, #0
    b .Lrad_ret

.Lrad_io:
    add x1, sp, #800
    bl SYM(error_os)
    cbnz x0, .Lrad_io_fb
    ldr x0, [sp, #800]
    ldr x1, [sp, #808]
    bl SYM(error_io)
    b .Lrad_ret
.Lrad_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lrad_ret

.Lrad_nm:
    mov x0, #NOT_MINE
.Lrad_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #928
    ret

// mg_rec_setup_fallback(x0=M_CTX *mc, x1=REC_CTX *rc) -> 0 ok, >0 emitted error, or NOT_MINE
// Handles standard ./.beads cases where setup_open_base conservatively returned NOT_MINE
// (read-only beads.db in --dry-run, symlink issues.jsonl, unusable empty issue_prefix).
.p2align 2
mg_rec_setup_fallback:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR cfg_raw, [sp, #64..79]: STR tmp, [sp, #112..]: STAT_STRUCT
    mov x19, x0                     // mc
    mov x20, x1                     // rc
    // Only when no --db and no tracker-path env vars
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, 9f
    ADDR x0, mg_env_beads_dir
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, mg_env_bd_db
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, mg_env_bd_database
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, mg_env_beads_db
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, mg_env_beads_jsonl
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, mg_env_beads_cache
    bl SYM(env_find)
    cbnz x0, 9f
    // .beads must be a regular directory (not symlink), without redirect or metadata.json
    mov x0, #AT_FDCWD
    ADDR x1, mg_s_beads_dir
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #0040000
    b.ne 9f
    mov x0, #AT_FDCWD
    ADDR x1, mg_s_beads_redir
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    mov x0, #AT_FDCWD
    ADDR x1, mg_s_beads_meta
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f

    // Populate standard MC_SETUP paths
    add x0, x19, #MC_SETUP
    mov x1, #SU_SIZE
    bl mg_memzero
    ADDR x9, mg_s_beads_dir
    mov x10, #6
    stp x9, x10, [x19, #(MC_SETUP + SU_DIR)]
    ADDR x9, mg_s_beads_jsonl
    mov x10, #19
    stp x9, x10, [x19, #(MC_SETUP + SU_JSONL)]
    ADDR x9, mg_s_beads_db
    mov x10, #15
    stp x9, x10, [x19, #(MC_SETUP + SU_DB)]
    ADDR x9, mg_s_bd
    mov x10, #2
    stp x9, x10, [x19, #(MC_SETUP + SU_PREFIX)]

    // Probe .beads/beads.db (must be absent or regular file)
    mov x0, #AT_FDCWD
    ADDR x1, mg_s_beads_db
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 9f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne 9f
    // If live (!dry_run) and not --no-db, refuse read-only DB in fallback (let NOT_MINE handle write perm err)
    cbz x20, 15f
    ldr x9, [x20, #RC_DRY_RUN]
    cbnz x9, 15f
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 15f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    tst w10, #0200
    b.eq 9f
15: mov w9, #1
    str w9, [x19, #(MC_SETUP + SU_HAS_DB)]

2:  // Check .beads/issues.jsonl: if symlink/non-regular -> emit Path '<abs>' must be a regular file!
    cbz x20, 3f
    mov x0, #AT_FDCWD
    ADDR x1, mg_s_beads_jsonl
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 3f
    tbnz x0, #63, 9f
    add x9, sp, #112
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.eq 25f
    // Non-regular (e.g. symlink) issues.jsonl -> resolve canonical abs path and emit Config error!
    add x0, x19, #MC_SETUP
    add x1, x20, #RC_ABS_JSONL
    bl SYM(jsonl_full_path)
    cbnz x0, 9f
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_nreg1
    ldp x0, x1, [x20, #RC_ABS_JSONL]
    bl SYM(out_bytes)
    MG_PUT mg_rc_err_nreg2
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl SYM(error_config)
    b 10f
25: mov w9, #1
    str w9, [x19, #(MC_SETUP + SU_HAS_JSONL)]

3:  // Check .beads/config.yaml: if present, check for unusable empty issue_prefix (`issue_prefix: ""`)
    ADDR x0, mg_s_beads_cfg
    add x1, sp, #48
    bl SYM(file_map)
    cmn x0, #AT_ENOENT
    b.eq 8f
    tbnz x0, #63, 9f
    // Simple check: if config.yaml contains `issue_prefix: ""` (or `issue_prefix: ''`) -> SU_BAD_PREFIX = 1
    ldp x21, x22, [sp, #48]
    cmp x22, #16
    b.lo 8f
    mov x0, x21
    mov x1, #13
    ADDR x2, mg_s_ipfx_pat
    mov x3, #13
    bl mg_str_eq
    cbz x0, 8f
    add x9, x21, #13
    sub x10, x22, #13
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    ldp x9, x10, [sp, #64]
    cmp x10, #2
    b.ne 8f
    ldrb w11, [x9, #0]
    ldrb w12, [x9, #1]
    cmp w11, #'"'
    b.ne 35f
    cmp w12, #'"'
    b.eq 36f
35: cmp w11, #'\''
    b.ne 8f
    cmp w12, #'\''
    b.ne 8f
36: mov x9, #1
    str x9, [x19, #(MC_SETUP + SU_BAD_PREFIX)]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// mg_run_reconcile(x0=M_CTX *mc) -> exit status or NOT_MINE
.p2align 2
mg_run_reconcile:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR tmp1
    // [sp, #112..127]: STR tmp2
    // [sp, #128..151]: seen_ids M_VEC of STR (24)
    // [sp, #152..175]: seen_refs M_VEC of STR (24)
    // [sp, #176..207]: sha256[32]
    // [sp, #208..215]: POLICY * / ver_out
    // [sp, #224..]:    STAT_STRUCT
    mov x19, x0                     // mc
    mov x9, #-1
    str x9, [x19, #MC_BASE_LOCK_FD]
    ADDR x9, mg_s_br
    mov x10, #2
    stp x9, x10, [x19, #MC_ACTOR]

    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // rc
    str x19, [x20, #RC_MC]
    ldr x9, [x19, #MC_OPTS]
    lsr x9, x9, #SO_B_DRY_RUN
    and x9, x9, #1
    str x9, [x20, #RC_DRY_RUN]
    add x0, sp, #128
    mov x1, #48
    bl mg_memzero

    // 1. Discover tracker via setup_open_base (ignores routes.jsonl; validates policy.yaml via policy_load)
    add x0, x19, #MC_SETUP
    bl SYM(setup_open_said)
    cbz x0, 105f
    cmn x0, #1
    b.ne .Lmrr_ret
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .Lmrr_nm               // br's words are there
    mov x0, x19
    mov x1, x20
    bl mg_rec_setup_fallback
    cbnz x0, .Lmrr_ret
    ldr x9, [x20, #RC_DRY_RUN]      // a plan looks, and takes no lock but the lease. Without that one it asks for the others, as every command that looks
    cbz x9, 104f
    add x0, x19, #MC_SETUP
    add x1, sp, #96
    bl SYM(file_lease_refused)
    cmp x0, #1
    b.ne 104f
    add x0, x19, #MC_SETUP
    mov x1, #CMD_LIST
    ADDR x9, SYM(g_ctx)
    ldr x2, [x9, #CTX_FLAGS]
    mov x3, #0
    bl SYM(file_setup_fault)
    cbnz x0, .Lmrr_nm               // br's words are kept
104:
    // Fallback succeeded; skip setup_no_db/setup_retention_days (not populated by setup_open_base)
    add x0, x19, #MC_SETUP
    bl SYM(policy_sync)
    cbnz x0, .Lmrr_ret
    b 115f
105: add x0, x19, #MC_SETUP
    bl SYM(policy_sync)
    cbnz x0, .Lmrr_ret
    bl SYM(setup_no_db)
    cbz x0, 11f
    mov x9, #1
    str x9, [x19, #MC_NO_DB]
    add x0, x19, #MC_SETUP
    mov x1, #1
    bl SYM(setup_db_folder_error)
    cbnz x0, .Lmrr_ret
11: add x0, x19, #MC_RET_DAYS
    bl SYM(setup_retention_days)
    str x0, [x19, #MC_HAS_RET]

115: ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 116f
    add x0, x19, #MC_SETUP
    mov x1, #0
    bl SYM(wal_not_database)
    cbz x0, 116f
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // --dry-run: br warns first that it can't ask for a pending merge
    b.ne 1151f
    add x0, x19, #MC_SETUP
    bl SYM(wal_emit_empty_schema_warn)
1151:
    add x0, x19, #MC_SETUP
    mov x1, #0
    bl SYM(wal_not_database_says)
    b .Lmrr_ret
116: // Resolve canonical absolute path of issues.jsonl
    add x0, x19, #MC_SETUP
    add x1, x20, #RC_ABS_JSONL
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmrr_nm

    // Determine is_alone (!no_db && !SU_HAS_DB)
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 12f
    ldr w10, [x19, #(MC_SETUP + SU_HAS_DB)]
    cbnz w10, 12f
    mov x9, #1
    str x9, [x20, #RC_IS_ALONE]
    add x0, x19, #MC_SETUP
    bl SYM(write_orphans_refused)
    cbnz x0, .Lmrr_nm

12: // Check FSQLITE_TRUSTED_UNIX_* env var (fetched_rec_shared)
    bl mg_is_shared_env
    cbz x0, 13f
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 125f
    // Take + release HOLD_TWO (br's try_to_mend leaves lock files!)
    add x0, x19, #MC_SETUP
    mov x1, #HOLD_TWO
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    mov x0, x19
    bl mg_release_locks
125: // Emit database error: "unable to open database file: '<abs_db_path>'"
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_dbopen1
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x1, sp, #96
    bl SYM(policy_canonical_path)
    cbz x0, 126f
    ldp x9, x10, [x19, #(MC_SETUP + SU_DB)]
    stp x9, x10, [sp, #96]
126: ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    MG_PUT mg_rc_err_dbopen2
    mov x0, x22
    add x1, sp, #112
    bl SYM(out_taken)
    // In non-JSON mode, prepend pending-merge warning on stderr matching br 0.7.6 (fetched_rec_shared)
    ldr x9, [x19, #MC_IS_JSON]
    cbnz x9, 127f
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_w_pend1
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    MG_PUT mg_rc_w_pend2
    mov x0, x22
    bl SYM(out_as_note)
127: ldp x0, x1, [sp, #112]
    bl SYM(error_database)
    b .Lmrr_ret

13: // Check unusable prefix when no_db or is_alone (fetched_rec_nodb_prefix_empty)
    ldr x9, [x19, #MC_NO_DB]
    ldr x10, [x20, #RC_IS_ALONE]
    orr x9, x9, x10
    cbz x9, 14f
    ldr x9, [x19, #(MC_SETUP + SU_BAD_PREFIX)]
    cbz x9, 14f
    mov x0, x19
    bl mg_rec_emit_unusable_prefix
    b .Lmrr_ret

14: // Without issues.jsonl br has opened its database all the same before it says so, and made it. So it does in a file of 0 bytes
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 142f
    ldr x9, [x20, #RC_IS_ALONE]
    ldr w10, [x19, #(MC_SETUP + SU_HAS_JSONL)]
    cbz w10, 1410f
    cbnz x9, 142f
1410:
    cbnz x9, 1415f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_DB)]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 142f
    ldr x9, [sp, #(224 + STAT_SIZE_OFF)]
    cbnz x9, 142f
    add x0, x19, #MC_SETUP
    bl SYM(wal_check_no_header)     // what is committed stands in the log of this empty file
    cbnz x0, .Lmrr_nm               // br's words are kept
    ldr w10, [x19, #(MC_SETUP + SU_HAS_JSONL)]
    cbz w10, 1415f
    // the file is there, too: br reconciles it into its new, empty tables, also with --dry-run
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 1411f
    add x0, x19, #MC_SETUP
    bl SYM(wal_emit_empty_schema_warn)
1411: add x0, x19, #MC_SETUP
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrr_ret
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    mov x0, x24
    bl SYM(newdb_fresh)
    cbnz x0, .Lmrr_nm
    mov x0, x24
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lmrr_io
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbnz x0, .Lmrr_nm
    ldr x9, [x20, #RC_DRY_RUN]
    cbnz x9, 3f
    b 16f
1415: add x0, x19, #MC_SETUP
    bl SYM(write_makes_db)
    cbnz x0, .Lmrr_nm
142: // 2. Acquire locks and open/bootstrap DB according to (dry_run, no_db, is_alone, aged)
    ldr x21, [x20, #RC_DRY_RUN]
    ldr x22, [x19, #MC_NO_DB]
    ldr x23, [x20, #RC_IS_ALONE]
    // The first import drops a dependency on an issue that isn't there, and br then doesn't certify that row: not done here
    cbnz x21, 141f
    orr x9, x22, x23
    cbz x9, 141f
    add x0, x19, #MC_SETUP
    bl mg_file_dangles
    cbnz x0, .Lmrr_nm
141:

    // First stat issues.jsonl (non-following) to detect symlink / non-regular early (if not alone/live which locks first)
    // Note: in live apply (!dry_run), locks are acquired BEFORE reading issues.jsonl!
    cbnz x21, 2f

    // ---- Live apply (!dry_run): take HOLD_TWO (or with the openers' lease) ----
    mov x10, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    cmp x23, #0                     // `alone` makes a new database
    csel x1, x10, x1, eq
    mov x9, #HOLD_TWO
    cmp x22, #0
    csel x1, x9, x1, ne
    add x0, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrr_ret
    cbnz x22, 24f                   // --no-db live -> from_file = 1
    cbnz x23, 25f                   // alone live -> map JSONL, take HOLD_JSONL, bootstrap fresh DB!

    // Existing DB in live mode: try db_open
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbz x0, 16f
    // Not schema-19: map JSONL and check import_old_schema_safe!
    b 26f
16: // Schema-19 DB in live mode: check structural health (do NOT call write_ready's history_ready if history isn't needed? Actually write_ready checks sidecars + rows_check + trees_check!)
    add x0, x19, #MC_SETUP
    ldr x1, [x19, #MC_DB]
    bl SYM(write_ready)
    cbnz x0, .Lmrr_nm
    ldr x0, [x19, #MC_DB]
    add x1, x19, #MC_SETUP
    bl SYM(mend_look)
    b 3f

2:  // ---- Dry run (--dry-run) ----
    cbnz x22, 24f                   // --no-db dry-run -> no locks, from_file = 1
    cbz x23, 21f
    // Alone dry-run: take HOLD_TWO | HOLD_OPENERS_EX, then bootstrap fresh DB if JSONL present & valid!
    add x0, x19, #MC_SETUP
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrr_ret
    b 25f

21: // Existing DB in dry-run: check nlink == 1 and regular file, try db_open read-only (no write locks!)
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_DB)]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, .Lmrr_nm
    add x9, sp, #224
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmrr_nm
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbnz x0, 26f
    add x0, x19, #MC_SETUP
    ldr x1, [x19, #MC_DB]
    mov x2, #0
    bl SYM(hurt_reads)
    cbz x0, 3f
    b .Lmrr_nm
    // Not schema-19 in dry-run -> check aged schema!
    b 26f

24: // --no-db (dry-run or live)
    mov x9, #1
    str x9, [x20, #RC_FROM_FILE]
    b 35f

25: // Alone (missing DB, dry-run or live): check/map JSONL first!
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #224
    bl mg_look_jsonl
    cmn x0, #AT_ENOENT
    b.eq .Lmrr_miss_jsonl
    tbnz x0, #63, .Lmrr_io
    add x9, sp, #224
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmrr_nonreg_jsonl
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lmrr_io
    mov x9, #1
    str x9, [x19, #MC_HAS_JSONL]
    // Take HOLD_JSONL | HOLD_ADD and bootstrap fresh DB!
    add x0, x19, #MC_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD)
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrr_ret
    add x0, x19, #(MC_SETUP + SU_PREFIX)
    ldr x1, [x19, #(MC_SETUP + SU_DIR)]
    add x2, x19, #MC_JSONL_RAW
    add x3, sp, #96
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lmrr_nm
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_NOW
    add x2, sp, #96
    add x3, x19, #(MC_SETUP + SU_JSONL)
    mov x4, x24
    mov x5, x25
    mov x6, #0
    bl SYM(import_build_fresh)
    cbz x0, 255f
    add x0, x19, #MC_JSONL_RAW
    add x1, x20, #RC_ABS_JSONL
    mov x2, #1
    bl SYM(error_jsonl)
    b .Lmrr_ret
255: mov x0, x24
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lmrr_io
    mov x9, #1
    str x9, [x20, #RC_FROM_FILE]
    b 36f

26: // Aged schema (< 19) probe!
    cbz x21, 260f
    // Dry run: no DB write, no locks. br reads the file instead, whatever rows only the database has
    add x0, x19, #MC_SETUP
    add x1, sp, #208
    bl SYM(heal_observed)
    cbnz x0, .Lmrr_nm
    mov x9, #1
    str x9, [x20, #RC_FROM_FILE]
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_w_aged1
    ldr w0, [sp, #208]
    bl SYM(out_u64)
    MG_PUT mg_rc_w_aged2
    ldr w0, [sp, #208]
    bl SYM(out_u64)
    MG_PUT mg_rc_w_aged3
    mov x0, x22
    bl SYM(out_as_note)
    ldr x9, [x19, #(MC_SETUP + SU_BAD_PREFIX)]
    cbz x9, 35f
    mov x0, x19
    bl mg_rec_emit_unusable_prefix
    b .Lmrr_ret
260: // Map JSONL first
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #224
    bl mg_look_jsonl
    tbnz x0, #63, .Lmrr_nm          // without the file `br` speaks of the schema, or upgrades it, before it misses the file
    add x9, sp, #224
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmrr_nonreg_jsonl
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lmrr_nm
    mov x9, #1
    str x9, [x19, #MC_HAS_JSONL]
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x1, x19, #MC_JSONL_RAW
    add x2, sp, #208
    bl SYM(import_old_schema_safe)
    cbnz x0, .Lmrr_nm               // refused or corrupt -> NOT_MINE
    mov x9, #1
    str x9, [x20, #RC_FROM_FILE]
    // Aged live apply: take HOLD_JSONL | HOLD_ADD, back up pre-heal DB to .br_recovery, rebuild fresh schema-19 DB!
    add x0, x19, #MC_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD)
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrr_ret
    add x0, x19, #(MC_SETUP + SU_PREFIX)
    ldr x1, [x19, #(MC_SETUP + SU_DIR)]
    add x2, x19, #MC_JSONL_RAW
    add x3, sp, #96
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lmrr_nm
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    bl SYM(setup_db_place)          // the copy of it goes into .br_recovery beside it, under its own name
    cbnz x0, .Lmrr_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_NOW
    add x2, sp, #96
    add x3, x19, #(MC_SETUP + SU_JSONL)
    mov x4, x24
    mov x5, x25
    mov x6, #0
    bl SYM(import_build_fresh)
    cbnz x0, .Lmrr_nm
    // Save pre-heal DB bytes into <beads_dir>/.br_recovery/beads.db.schema-<old_ver>.bak
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    ldp x0, x1, [x19, #(MC_SETUP + SU_DIR)]
    bl SYM(out_bytes)
    MG_PUT mg_rc_s_brrec
    mov x0, x22
    add x1, sp, #112
    bl SYM(out_taken)
    ldp x0, x1, [sp, #112]
    add x2, sp, #112
    bl mg_str_dup
    ldr x0, [sp, #112]
    mov x1, #0777
    bl SYM(sys_mkdir)
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x1, sp, #176
    bl SYM(file_map)
    tbnz x0, #63, 267f
    ldr x22, [x21, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    MG_PUT mg_rc_s_bak_pfx
    ldr w0, [sp, #208]
    bl SYM(out_u64)
    MG_PUT mg_rc_s_bak_suf
    mov x0, x22
    add x1, sp, #112
    bl SYM(out_taken)
    ldp x0, x1, [sp, #112]
    add x2, sp, #112
    bl mg_str_dup
    ldr x0, [sp, #112]
    ldp x1, x2, [sp, #176]
    bl SYM(file_put)
267: mov x0, x24
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lmrr_io
    // Emit exact schema-heal notice to stderr matching br 0.7.6!
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_w_heal1
    ldr w0, [sp, #208]
    bl SYM(out_u64)
    MG_PUT mg_rc_w_heal2
    ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbz x0, 268f
    ldp x9, x10, [x19, #(MC_SETUP + SU_DIR)]
    stp x9, x10, [sp, #112]
268: ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    MG_PUT mg_rc_s_brrec
    MG_PUT_C 10
    mov x0, x22
    bl SYM(out_as_note)
    b 36f

3:  // 3. Existing schema-19 DB: hydrate issues, count events, read stored jsonl_content_hash & pending merge!
    ldr x0, [x19, #MC_DB]
    add x1, x19, #MC_SETUP
    bl SYM(config_sure)
    cbnz x0, .Lmrr_nm
    mov x0, x19
    ldr x1, [x19, #MC_DB]
    add x2, x19, #MC_LEFT
    mov x3, #1                      // a line's issue is looked for among all, also those that no file has
    bl mg_hydrate_db
    cbnz x0, .Lmrr_nm
    ldr x0, [x19, #MC_DB]
    ldr w1, [x0, #DB_ROOT_EVENTS]
    ADDR x2, mg_count_rows_cb
    add x3, x20, #RC_EV_BEFORE
    bl SYM(tree_walk)
    cbnz x0, .Lmrr_nm
    ldr x9, [x20, #RC_EV_BEFORE]
    str x9, [x20, #RC_EV_AFTER]
    ldr x0, [x19, #MC_DB]
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, mg_rc_meta_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, .Lmrr_nm
    // Check pending sync-merge metadata rows!
    ldr x9, [x19, #MC_MP_V1_CNT]
    ldr x10, [x19, #MC_MP_V2_CNT]
    orr x9, x9, x10
    cbz x9, 35f
    ldr x9, [x20, #RC_DRY_RUN]
    cbz x9, .Lmrr_nm                // live reconcile with pending merge -> NOT_MINE (never mutate!)
    mov x0, x19
    bl mg_rc_emit_pending_warn
    cbnz x0, .Lmrr_nm

35: ldr x9, [x20, #RC_DRY_RUN]
    cbnz x9, 351f
    ldr x0, [x19, #MC_DB]           // `br` looks behind the change whether each row has its issue, and stops with 4
    cbz x0, 351f                    // --no-db
    bl SYM(rows_owned)
    cbnz x0, .Lmrr_nm
351: // 4. Stat & map issues.jsonl (if not already mapped by alone/aged!)
    ldr x9, [x19, #MC_HAS_JSONL]
    cbnz x9, 36f
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #224
    bl mg_look_jsonl
    cmn x0, #AT_ENOENT
    b.eq .Lmrr_miss_jsonl
    tbnz x0, #63, .Lmrr_io
    add x9, sp, #224
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmrr_nonreg_jsonl
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lmrr_io
    mov x9, #1
    str x9, [x19, #MC_HAS_JSONL]

36: // 5. Validate & parse issues.jsonl (BOM, UTF-8, conflict markers, JSON, dup id, dup external_ref)
    ldr x9, [x19, #MC_NO_DB]
    cbz x9, 365f
    add x0, x19, #MC_JSONL_RAW      // `br` has imported the whole file by then, for a plan, too
    add x1, x20, #RC_ABS_JSONL
    mov x2, #JE_CHECK
    bl SYM(error_jsonl)
    tbnz x0, #63, .Lmrr_nm
    cbnz x0, .Lmrr_ret
    add x0, x19, #MC_JSONL_RAW
    bl SYM(bars_read)
365:
    ldp x21, x22, [x19, #MC_JSONL_RAW]
    str x22, [x20, #RC_SIZE_U64]
    // Check UTF-8
    cbz x22, 4f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, .Lmrr_jsonl_err
    // Check UTF-8 BOM (EF BB BF)
    cmp x22, #3
    b.lo 361f
    ldrb w9, [x21, #0]
    cmp w9, #0xEF
    b.ne 361f
    ldrb w9, [x21, #1]
    cmp w9, #0xBB
    b.ne 361f
    ldrb w9, [x21, #2]
    cmp w9, #0xBF
    b.eq .Lmrr_jsonl_err
361: // Check conflict markers
    mov x0, x21
    mov x1, x22
    bl mg_has_conflict_markers
    cbnz x0, .Lmrr_jsonl_err
    add x0, x19, #MC_JSONL_RAW
    add x1, x20, #RC_ABS_JSONL
    ldr x9, [x20, #RC_IS_ALONE]
    cbnz x9, 362f                   // that import has been made already
    mov x0, #SG_SIZE                // a plan looks at each line by itself: links and comments only when they are stored (mg_rec_lines_ok)
    bl SYM(arena_alloc)
    mov x1, x0
    add x0, x19, #MC_JSONL_RAW
    mov x2, #JC_SALVAGE
    bl SYM(jsonl_check)
    tbnz x0, #63, .Lmrr_nm
    cbnz x0, .Lmrr_jsonl_err
362:

    // Line-by-line scan, parse, normalize, check dup id & dup external_ref
    add x23, x21, x22               // end
    mov x24, x21                    // cur
37: cmp x24, x23
    b.hs 4f
    mov x25, x24                    // line start
    ldr x9, [x20, #RC_LINE]
    add x9, x9, #1
    str x9, [x20, #RC_LINE]
371: cmp x24, x23
    b.hs 372f
    ldrb w9, [x24]
    cmp w9, #10
    b.eq 3715f
    add x24, x24, #1
    b 371b
3715: mov x26, x24                  // line end before \n
    add x24, x24, #1
    b 373f
372: mov x26, x24
373: sub x9, x26, x25
    stp x25, x9, [sp, #96]
    add x0, sp, #96
    bl SYM(text_trim)
    ldp x0, x1, [sp, #96]
    cbz x1, 37b                     // skip blank line
    // Parse line
    add x2, sp, #112                // M_REC * out
    bl mg_parse_merge_line
    cbnz x0, .Lmrr_jsonl_err
    ldr x27, [sp, #112]             // M_REC *rec
    // Increment RC_REC_COUNT
    ldr x9, [x20, #RC_REC_COUNT]
    add x9, x9, #1
    str x9, [x20, #RC_REC_COUNT]
    // Check duplicate ID across ALL lines (even ephemeral)
    add x0, sp, #128                // seen_ids
    mov x1, x27
    bl mg_strvec_add_uniq
    cbz x0, .Lmrr_jsonl_err
    // Normalize issue!
    mov x0, x27
    bl mg_normalize_for_reconcile
    // Record raw line (id, trimmed_line) for jsonl_row_hashes
    add x0, x20, #RC_RAW_LINES
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0, #MKV_V]
    // Ephemeral?
    ldr w9, [x27, #I_BITS]
    tst w9, #IB_WISP
    b.eq 375f
    ldr x9, [x20, #RC_EPH_SKIP]
    add x9, x9, #1
    str x9, [x20, #RC_EPH_SKIP]
    b 37b
375: // Non-ephemeral: check duplicate external_ref (after trim)
    ldr x9, [x27, #(I_EXTERNAL_REF + 8)]
    cbz x9, 376f
    add x0, sp, #152                // seen_refs
    add x1, x27, #I_EXTERNAL_REF
    bl mg_strvec_add_uniq
    cbz x0, .Lmrr_jsonl_err
376: // Append to RC_ACTIONS (RA_REC = x27, RA_CHASH = rec->MR_CHASH)
    add x0, x20, #RC_ACTIONS
    mov x1, #RA_SIZE
    bl mg_vec_push
    str x27, [x0, #RA_REC]
    ldr x9, [x20, #RC_LINE]
    str x9, [x0, #RA_LINE]
    ldr x9, [x27, #MR_CHASH]
    ldr x10, [x27, #(MR_CHASH + 8)]
    stp x9, x10, [x0, #RA_CHASH]
    b 37b

4:  // 6. Compute source witness (jsonl_content_hash, mtime, size, fast_witness)
    ldp x0, x1, [x19, #MC_JSONL_RAW]
    add x2, sp, #176
    bl SYM(jsonl_content_hash)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, sp, #176
    mov x1, x21
    bl SYM(hex32)
    strb wzr, [x21, #64]
    mov x9, #64
    stp x21, x9, [x20, #RC_FILE_HASH]
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x20, #RC_FILE_HASH
    add x2, x20, #RC_MTIME
    add x3, x20, #RC_SIZE_STR
    add x4, x20, #RC_FAST_WIT
    bl mg_stat_jsonl_meta
    cbnz x0, .Lmrr_nm

    // stored_hash_matches_jsonl & db_issue_count
    ldr x9, [x20, #RC_FROM_FILE]
    cbz x9, 41f
    mov x9, #1
    str x9, [x20, #RC_HASH_MATCH]
    ldr x9, [x20, #RC_REC_COUNT]
    ldr x10, [x20, #RC_EPH_SKIP]
    sub x9, x9, x10
    str x9, [x20, #RC_DB_COUNT]
    b 42f
41: add x0, x20, #RC_STORED_HASH
    add x1, x20, #RC_FILE_HASH
    bl mg_str_eq_s
    str x0, [x20, #RC_HASH_MATCH]
    ldr x9, [x19, #((MC_LEFT + MV_P) + 8)]
    ldr x10, [x19, #((MC_EPH_IDS + MV_P) + 8)]
    add x9, x9, x10
    str x9, [x20, #RC_DB_COUNT]

42: // 7. Classify each action in RC_ACTIONS against DB (detect_collision + determine_action)
    ldr x21, [x20, #(RC_ACTIONS + MV_P)]
    ldr x22, [x20, #(RC_ACTIONS + MV_N)]
    mov x23, #0
43: cmp x23, x22
    b.hs 5f
    mov x9, #RA_SIZE
    madd x24, x23, x9, x21          // R_ACT *act
    ldr x25, [x24, #RA_REC]         // M_REC *inc

    // If from_file -> SkipTombstone if tombstone, else SkipEqual, with target_id = inc->I_ID
    ldr x9, [x20, #RC_FROM_FILE]
    cbz x9, 44f
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x24, #RA_TARGET_ID]
    mov x0, x25
    bl mg_is_tombstone
    cbz x0, 435f
    mov x9, #4
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_SKIP_TOMB]
    add x9, x9, #1
    str x9, [x20, #RC_SKIP_TOMB]
    b 436f
435: mov x9, #2
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_SKIP_EQ]
    add x9, x9, #1
    str x9, [x20, #RC_SKIP_EQ]
436: add x0, x20, #RC_TARGET_IDS
    add x1, x24, #RA_TARGET_ID
    bl mg_strvec_add_uniq
    b 49f

44: // Match against MC_LEFT: Phase 1 external_ref -> Phase 2 id -> Phase 3 non-tombstone content_hash
    mov x26, #0                     // matched db M_REC *
    ldr x9, [x25, #(I_EXTERNAL_REF + 8)]
    cbz x9, 445f
    ldr x27, [x19, #(MC_LEFT + MV_P)]
    ldr x28, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x9, #0
441: cmp x9, x28
    b.hs 445f
    str x9, [sp, #96]
    ldr x0, [x27, x9, lsl #3]
    add x0, x0, #I_EXTERNAL_REF
    add x1, x25, #I_EXTERNAL_REF
    bl mg_str_eq_s
    ldr x9, [sp, #96]
    cbnz x0, 442f
    add x9, x9, #1
    b 441b
442: ldr x26, [x27, x9, lsl #3]
    b 45f

445: // Phase 2: ID match
    add x0, x19, #MC_LEFT
    mov x1, x25
    bl mg_find_rec
    mov x26, x0
    cbnz x26, 45f

    // Phase 3: content_hash match against NON-tombstone DB rows with non-empty MR_CHASH
    ldr x27, [x19, #(MC_LEFT + MV_P)]
    ldr x28, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x9, #0
446: cmp x9, x28
    b.hs 45f
    ldr x0, [x27, x9, lsl #3]
    str x9, [sp, #96]
    str x0, [sp, #104]
    bl mg_is_tombstone
    cbnz x0, 448f
    ldr x0, [sp, #104]
    ldr x10, [x0, #(MR_CHASH + 8)]
    cbz x10, 448f
    add x0, x0, #MR_CHASH
    add x1, x24, #RA_CHASH
    bl mg_str_eq_s
    cbnz x0, 447f
448: ldr x9, [sp, #96]
    add x9, x9, #1
    b 446b
447: ldr x26, [sp, #104]

45: // Found x26 (or 0 for Create)
    str x26, [x24, #RA_DB_REC]
    cbnz x26, 46f
    // Create!
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x24, #RA_TARGET_ID]
    str xzr, [x24, #RA_KIND]
    ldr x9, [x20, #RC_CREATED]
    add x9, x9, #1
    str x9, [x20, #RC_CREATED]
    add x0, x20, #RC_CREATED_IDS
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x0]
    b 48f

46: // Matched existing DB row x26 -> target_id = x26->I_ID
    ldr x9, [x26, #MR_UNREAD]
    cbnz x9, .Lmrr_nm
    ldp x9, x10, [x26, #I_ID]
    stp x9, x10, [x24, #RA_TARGET_ID]
    // If incoming_id != target_id -> record collision rename!
    mov x0, x25
    add x1, x24, #RA_TARGET_ID
    bl mg_str_eq_s
    cbnz x0, 461f
    add x0, x20, #RC_COLL_RENS
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x0, #MKV_V]
461: mov x0, x26
    bl mg_is_tombstone
    cbz x0, 462f
    mov x9, #4                      // SkipTombstone
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_SKIP_TOMB]
    add x9, x9, #1
    str x9, [x20, #RC_SKIP_TOMB]
    b 485f
462: ldr x0, [x25, #I_UPDATED_SEC]
    ldr w1, [x25, #I_UPDATED_NS]
    ldr x2, [x26, #I_UPDATED_SEC]
    ldr w3, [x26, #I_UPDATED_NS]
    bl mg_date_cmp
    cmp x0, #0
    b.gt 465f
    b.lt 464f
    mov x9, #2                      // SkipEqual
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_SKIP_EQ]
    add x9, x9, #1
    str x9, [x20, #RC_SKIP_EQ]
    b 485f
464: mov x9, #3                     // SkipOlder
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_SKIP_OLD]
    add x9, x9, #1
    str x9, [x20, #RC_SKIP_OLD]
    b 485f
465: mov x9, #1                     // Update
    str x9, [x24, #RA_KIND]
    ldr x9, [x20, #RC_UPDATED]
    add x9, x9, #1
    str x9, [x20, #RC_UPDATED]
    add x0, x20, #RC_UPDATED_IDS
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x24, #RA_TARGET_ID]
    stp x9, x10, [x0]

48: // Sum planned relations for Create & Update!
    ldr x9, [x20, #RC_REL_LBL]
    ldr w10, [x25, #I_NLABELS]
    add x9, x9, x10
    str x9, [x20, #RC_REL_LBL]
    ldr x9, [x20, #RC_REL_DEP]
    ldr w10, [x25, #I_NDEPS]
    add x9, x9, x10
    str x9, [x20, #RC_REL_DEP]
    ldr x9, [x20, #RC_REL_CMT]
    ldr w10, [x25, #I_NCOMMENTS]
    add x9, x9, x10
    str x9, [x20, #RC_REL_CMT]

485: add x0, x20, #RC_TARGET_IDS
    add x1, x24, #RA_TARGET_ID
    bl mg_strvec_add_uniq
49: add x23, x23, #1
    b 43b

5:  // 8. Sort created_ids & updated_ids; compute db_only_ids (sorted non-ephemeral DB IDs not in RC_TARGET_IDS)
    ldr x0, [x20, #(RC_CREATED_IDS + MV_P)]
    ldr x1, [x20, #(RC_CREATED_IDS + MV_N)]
    bl mg_strs_sort
    ldr x0, [x20, #(RC_UPDATED_IDS + MV_P)]
    ldr x1, [x20, #(RC_UPDATED_IDS + MV_N)]
    bl mg_strs_sort
    ldr x9, [x20, #RC_FROM_FILE]
    cbnz x9, 6f
    ldr x21, [x19, #(MC_LEFT + MV_P)]
    ldr x22, [x19, #((MC_LEFT + MV_P) + 8)]
    mov x23, #0
51: cmp x23, x22
    b.hs 52f
    ldr x24, [x21, x23, lsl #3]
    ldr w9, [x24, #I_BITS]
    mov w10, #IB_WISP
    tst w9, w10
    b.ne 515f
    ldp x0, x1, [x24, #I_ID]
    bl mg_has_wisp
    cbnz x0, 515f
    add x0, x20, #RC_TARGET_IDS
    mov x1, x24
    bl mg_strvec_has
    cbnz x0, 515f
    add x0, x20, #RC_DB_ONLY_IDS
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]
    ldr x9, [x20, #RC_DB_ONLY]
    add x9, x9, #1
    str x9, [x20, #RC_DB_ONLY]
515: add x23, x23, #1
    b 51b
52: ldr x0, [x20, #(RC_DB_ONLY_IDS + MV_P)]
    ldr x1, [x20, #(RC_DB_ONLY_IDS + MV_N)]
    bl mg_strs_sort

6:  // 9. Apply if !dry_run
    ldr x9, [x20, #RC_FROM_FILE]
    cbnz x9, .Lmrr_apply
    bl SYM(unread_met)
    cbz x0, .Lmrr_apply
    ldr x0, [x19, #MC_DB]
    ldr x1, [x20, #(RC_ACTIONS + MV_P)]
    ldr x2, [x20, #(RC_ACTIONS + MV_N)]
    ldr x3, [x20, #RC_DRY_RUN]
    bl SYM(import_reconcile_reads)
    cbnz x0, .Lmrr_nm
.Lmrr_apply:
    ldr x9, [x20, #RC_DRY_RUN]
    cbnz x9, 7f
    ldr x9, [x20, #RC_FROM_FILE]
    cbz x9, 65f
    // from_file (no_db, alone, or aged already rebuilt):
    ldr x9, [x20, #RC_SKIP_EQ]
    ldr x10, [x20, #RC_SKIP_TOMB]
    add x9, x9, x10
    str x9, [x20, #RC_EXP_HASHES]
    mov x9, #1
    str x9, [x20, #RC_META_REP]
    b 7f
65: mov x0, x19
    mov x1, x20
    bl mg_rec_lines_ok
    cbnz x0, .Lmrr_ret
    mov x0, x20
    bl mg_rec_apply_to_db
    cbnz x0, .Lmrr_ret

7:  // 10. Release locks and emit output!
    mov x0, x19
    bl mg_release_locks
    ldr x9, [x19, #MC_IS_JSON]
    cbz x9, 71f
    mov x0, x20
    bl mg_rec_emit_json
    mov x0, #0
    b .Lmrr_done
71: ldr x9, [x19, #MC_IS_QUIET]
    cbnz x9, 72f
    mov x0, x20
    bl mg_rec_emit_text
72: mov x0, #0
    b .Lmrr_done

.Lmrr_miss_jsonl:
    mov x0, #3                      // it hasn't read anything by then
    bl SYM(unread_noted)
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_miss
    ldp x0, x1, [x20, #RC_ABS_JSONL]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmrr_ret

.Lmrr_nonreg_jsonl:
    mov x0, #3
    bl SYM(unread_noted)
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_nreg1
    ldp x0, x1, [x20, #RC_ABS_JSONL]
    bl SYM(out_bytes)
    MG_PUT mg_rc_err_nreg2
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmrr_ret

.Lmrr_jsonl_err:
    mov x0, #3
    bl SYM(unread_noted)
    add x0, x19, #MC_JSONL_RAW
    add x1, x20, #RC_ABS_JSONL
    ldr x2, [x20, #RC_IS_ALONE]
    bl SYM(error_jsonl)
    b .Lmrr_ret

.Lmrr_io:
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, .Lmrr_io_fb
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
    b .Lmrr_ret
.Lmrr_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmrr_ret

.Lmrr_nm:
    mov x0, #NOT_MINE
.Lmrr_ret:
    mov x21, x0
    mov x0, x19
    bl mg_release_locks
    mov x0, x21
.Lmrr_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// ============================================================================
// SECTION 8: sync --witness (chunked Merkle witness + base comparison & reuse plan)
// ============================================================================

// the ids of lines that stand for an issue with another id, and that one's: an M_VEC of M_KV, or 0
BSS_SYM(g_mg_new_names, 8, 3)

// void mg_new_name(STR *id): the id by which the database knows it (apply_collision_renames)
FN(mg_new_name)
    ADDR x9, SYM(g_mg_new_names)
    ldr x9, [x9]
    cbz x9, 1f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, x0
    mov x0, x9
    bl mg_kv_find
    cbz x0, 0f
    ldp x9, x10, [x0, #MKV_V]
    stp x9, x10, [x19]
0:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
1:  ret
END(mg_new_name)

// mg_rec_lines_ok(x0 = M_CTX *mc, x1 = REC_CTX *) -> 0 if br stores the links and comments of all lines that are written, else the exit status of what
// it says of the first bad one, or NOT_MINE. It doesn't look at the others
.p2align 2
mg_rec_lines_ok:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x0, [x20, #RC_LINE]
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x21, #0                     // is there one?
    ldr x9, [x20, #(RC_ACTIONS + MV_P)]
    ldr x10, [x20, #(RC_ACTIONS + MV_N)]
    mov w1, #1
1:  cbz x10, 3f
    ldr x2, [x9, #RA_KIND]
    cmp x2, #1
    b.hi 2f
    ldr x2, [x9, #RA_LINE]
    strb w1, [x0, x2]
    mov x21, #1
2:  add x9, x9, #RA_SIZE
    sub x10, x10, #1
    b 1b
3:  cbz x21, 8f
    ADDR x9, SYM(g_je_only)
    str x0, [x9]
    ADDR x9, SYM(g_je_each)
    str x21, [x9]
    ADDR x9, SYM(g_mg_new_names)
    add x10, x20, #RC_COLL_RENS
    str x10, [x9]
    add x0, x19, #MC_JSONL_RAW
    add x1, x20, #RC_ABS_JSONL
    mov x2, #JE_CHECK
    bl SYM(error_jsonl)
    ADDR x9, SYM(g_je_only)
    str xzr, [x9]
    ADDR x9, SYM(g_je_each)
    str xzr, [x9]
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_wt_sha256_hex(x0=p, x1=n, x2=STR *hex_out): computes 64-byte lowercase hex SHA-256 in arena
.p2align 2
mg_wt_sha256_hex:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63]: sha256[32]
    mov x19, x2
    add x2, sp, #32
    bl SYM(sha256)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x20, x0
    add x0, sp, #32
    mov x1, x20
    bl SYM(hex32)
    strb wzr, [x20, #64]
    mov x9, #64
    stp x20, x9, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_wt_buf_field(x0=M_BUF*, x1=p, x2=n): u64le(n) || 0 || p[0..n] || 0
.p2align 2
mg_wt_buf_field:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x1, x21
    bl mg_buf_u64_le
    mov x0, x19
    mov w1, #0
    bl mg_buf_byte
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl mg_buf_append
    mov x0, x19
    mov w1, #0
    bl mg_buf_byte
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_wt_buf_opt_field(x0=M_BUF*, x1=const STR *opt)
.p2align 2
mg_wt_buf_opt_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20]
    cbz x9, 1f
    mov w1, #1
    bl mg_buf_byte
    mov x0, x19
    ldp x1, x2, [x20]
    bl mg_wt_buf_field
    b 2f
1:  mov w1, #0
    bl mg_buf_byte
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_wt_start_chunk_buf(x0=M_BUF*, x1=idx, x2=start_line)
.p2align 2
mg_wt_start_chunk_buf:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    str xzr, [x19, #MB_N]
    ADDR x1, mg_wt_chunk_tag
    mov x2, #26
    bl mg_buf_append
    mov x0, x19
    mov x1, x20
    bl mg_buf_u64_le
    mov x0, x19
    mov x1, x21
    bl mg_buf_u64_le
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_wt_build(x0=const STR *data, x1=chunk_size, x2=W_WIT *out)
.p2align 2
mg_wt_build:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  cur_buf M_BUF (24)
    // [sp, #120..143]: root_buf M_BUF (24)
    // [sp, #144..159]: STR first_lh
    // [sp, #160..175]: STR last_lh
    // [sp, #176]:      cur_idx
    // [sp, #184]:      cur_start
    // [sp, #192]:      cur_lines
    // [sp, #200]:      cur_bytes
    mov x19, x2                     // W_WIT *out
    mov x20, x1                     // chunk_size
    ldp x21, x22, [x0]              // data.p, data.n
    mov x0, x19
    mov x1, #WW_SIZE
    bl mg_memzero
    str x20, [x19, #WW_CSIZE]
    str x22, [x19, #WW_BYTES]
    add x0, sp, #96
    mov x1, #112
    bl mg_memzero

    add x0, sp, #96
    mov x1, #0
    mov x2, #0
    bl mg_wt_start_chunk_buf

    mov x23, #0                     // pos
    mov x24, #0                     // line_count
1:  cmp x23, x22
    b.hs 4f
    mov x25, x23                    // line_start
2:  cmp x23, x22
    b.hs 25f
    ldrb w9, [x21, x23]
    add x23, x23, #1
    cmp w9, #10
    b.ne 2b
25: sub x26, x23, x25               // line_len (includes \n if present)
    add x25, x21, x25               // line_ptr
    // Chunk full? Flush it!
    ldr x9, [sp, #192]
    cmp x9, x20
    b.ne 3f
    add x0, x19, #WW_CHUNKS
    mov x1, #WC_SIZE
    bl mg_vec_push
    mov x27, x0
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
    stp x9, x10, [x27, #WC_INDEX]
    ldr x9, [sp, #192]
    ldr x10, [sp, #200]
    stp x9, x10, [x27, #WC_LINES]
    ldp x0, x1, [sp, #96]
    add x2, x27, #WC_HASH
    bl mg_wt_sha256_hex
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x27, #WC_FIRST]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x27, #WC_LAST]
    // Reset for next chunk
    ldr x9, [x19, #(WW_CHUNKS + MV_N)]
    str x9, [sp, #176]
    str x24, [sp, #184]
    stp xzr, xzr, [sp, #192]
    stp xzr, xzr, [sp, #144]
    stp xzr, xzr, [sp, #160]
    add x0, sp, #96
    mov x1, x9
    mov x2, x24
    bl mg_wt_start_chunk_buf

3:  // Hash line -> last_lh (and first_lh if none)
    mov x0, x25
    mov x1, x26
    add x2, sp, #160
    bl mg_wt_sha256_hex
    ldr x9, [sp, #144]
    cbnz x9, 31f
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #144]
31: add x0, sp, #96
    ldr x1, [sp, #192]
    bl mg_buf_u64_le
    add x0, sp, #96
    mov x1, x26
    bl mg_buf_u64_le
    add x0, sp, #96
    mov x1, x25
    mov x2, x26
    bl mg_buf_append
    ldr x9, [sp, #192]
    add x9, x9, #1
    str x9, [sp, #192]
    ldr x9, [sp, #200]
    add x9, x9, x26
    str x9, [sp, #200]
    add x24, x24, #1
    b 1b

4:  str x24, [x19, #WW_LINES]
    // Flush trailing non-empty chunk
    ldr x9, [sp, #192]
    cbz x9, 5f
    add x0, x19, #WW_CHUNKS
    mov x1, #WC_SIZE
    bl mg_vec_push
    mov x27, x0
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
    stp x9, x10, [x27, #WC_INDEX]
    ldr x9, [sp, #192]
    ldr x10, [sp, #200]
    stp x9, x10, [x27, #WC_LINES]
    ldp x0, x1, [sp, #96]
    add x2, x27, #WC_HASH
    bl mg_wt_sha256_hex
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x27, #WC_FIRST]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x27, #WC_LAST]

5:  // Compute root_hash
    add x25, sp, #120               // root_buf
    mov x0, x25
    ADDR x1, mg_wt_root_tag
    mov x2, #25
    bl mg_buf_append
    mov x0, x25
    ADDR x1, mg_wt_schema
    mov x2, #19
    bl mg_wt_buf_field
    mov x0, x25
    ldr x1, [x19, #WW_CSIZE]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x19, #WW_LINES]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x19, #WW_BYTES]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x19, #(WW_CHUNKS + MV_N)]
    bl mg_buf_u64_le
    ldr x26, [x19, #(WW_CHUNKS + MV_P)]
    ldr x27, [x19, #(WW_CHUNKS + MV_N)]
    mov x28, #0
6:  cmp x28, x27
    b.hs 7f
    mov x9, #WC_SIZE
    madd x23, x28, x9, x26          // W_CHUNK *
    mov x0, x25
    ldr x1, [x23, #WC_INDEX]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x23, #WC_START]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x23, #WC_LINES]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x23, #WC_BYTES]
    bl mg_buf_u64_le
    mov x0, x25
    ldp x1, x2, [x23, #WC_HASH]
    bl mg_wt_buf_field
    mov x0, x25
    add x1, x23, #WC_FIRST
    bl mg_wt_buf_opt_field
    mov x0, x25
    add x1, x23, #WC_LAST
    bl mg_wt_buf_opt_field
    add x28, x28, #1
    b 6b
7:  ldp x0, x1, [x25, #MB_P]
    add x2, x19, #WW_ROOT
    bl mg_wt_sha256_hex

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// mg_wt_compare(x0=const W_WIT *base, x1=const W_WIT *cand, x2=max_par, x3=W_CMP *out)
.p2align 2
mg_wt_compare:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // base
    mov x20, x1                     // cand
    mov x21, x3                     // out (W_CMP *)
    str x2, [x21, #WP_MAX_PAR]
    mov x9, #-1
    str x9, [x21, #WP_FIRST_CHG]

    // root_hashes_match & drift_detected
    add x0, x19, #WW_ROOT
    add x1, x20, #WW_ROOT
    bl mg_str_eq_s
    str x0, [x21, #WP_ROOT_MATCH]
    eor x0, x0, #1
    str x0, [x21, #WP_DRIFT]

    ldr x22, [x19, #(WW_CHUNKS + MV_N)] // base_n
    ldr x23, [x20, #(WW_CHUNKS + MV_N)] // cand_n
    cmp x22, x23
    csel x24, x22, x23, lo          // comp = min(base_n, cand_n)
    str x24, [x21, #WP_COMP_CHUNKS]

    mov x25, #1                     // prefix_ok = 1
    mov x26, #0                     // i = 0
1:  cmp x26, x24
    b.hs 2f
    ldr x9, [x19, #(WW_CHUNKS + MV_P)]
    ldr x10, [x20, #(WW_CHUNKS + MV_P)]
    mov x11, #WC_SIZE
    madd x27, x26, x11, x9          // bc
    madd x28, x26, x11, x10         // cc
    // Check index, start, lines, bytes, hash
    ldr x9, [x27, #WC_START]
    ldr x10, [x28, #WC_START]
    cmp x9, x10
    b.ne 15f
    ldr x9, [x27, #WC_LINES]
    ldr x10, [x28, #WC_LINES]
    cmp x9, x10
    b.ne 15f
    ldr x9, [x27, #WC_BYTES]
    ldr x10, [x28, #WC_BYTES]
    cmp x9, x10
    b.ne 15f
    add x0, x27, #WC_HASH
    add x1, x28, #WC_HASH
    bl mg_str_eq_s
    cbz x0, 15f
    // Unchanged!
    ldr x9, [x21, #WP_UNCHANGED]
    add x9, x9, #1
    str x9, [x21, #WP_UNCHANGED]
    ldr x9, [x21, #WP_UNCH_BYTES]
    ldr x10, [x28, #WC_BYTES]
    add x9, x9, x10
    str x9, [x21, #WP_UNCH_BYTES]
    cbz x25, 12f
    ldr x9, [x21, #WP_SAFE_PFX]
    add x9, x9, #1
    str x9, [x21, #WP_SAFE_PFX]
12: add x0, x21, #WP_STEPS
    mov x1, #WS_SIZE
    bl mg_vec_push
    str xzr, [x0, #WS_KIND]         // 0 = reuse_unchanged
    str x26, [x0, #WS_BASE_IDX]
    str x26, [x0, #WS_CAND_IDX]
    ldr x9, [x28, #WC_START]
    str x9, [x0, #WS_START]
    ldr x9, [x28, #WC_LINES]
    str x9, [x0, #WS_LINES]
    ldr x9, [x28, #WC_BYTES]
    str x9, [x0, #WS_BYTES]
    b 19f
15: // Changed!
    mov x25, #0
    ldr x9, [x21, #WP_FIRST_CHG]
    tbz x9, #63, 151f
    str x26, [x21, #WP_FIRST_CHG]
151: ldr x9, [x21, #WP_CHANGED]
    add x9, x9, #1
    str x9, [x21, #WP_CHANGED]
    ldr x9, [x21, #WP_CHGB_BYTES]
    ldr x10, [x27, #WC_BYTES]
    add x9, x9, x10
    str x9, [x21, #WP_CHGB_BYTES]
    ldr x9, [x21, #WP_CHGC_BYTES]
    ldr x10, [x28, #WC_BYTES]
    add x9, x9, x10
    str x9, [x21, #WP_CHGC_BYTES]
    add x0, x21, #WP_STEPS
    mov x1, #WS_SIZE
    bl mg_vec_push
    mov x9, #1
    str x9, [x0, #WS_KIND]          // 1 = rebuild_candidate
    str x26, [x0, #WS_BASE_IDX]
    str x26, [x0, #WS_CAND_IDX]
    ldr x9, [x28, #WC_START]
    str x9, [x0, #WS_START]
    ldr x9, [x28, #WC_LINES]
    str x9, [x0, #WS_LINES]
    ldr x9, [x28, #WC_BYTES]
    str x9, [x0, #WS_BYTES]
19: add x26, x26, #1
    b 1b

2:  // Added candidate chunks [comp..cand_n)
    mov x26, x24
21: cmp x26, x23
    b.hs 3f
    ldr x10, [x20, #(WW_CHUNKS + MV_P)]
    mov x11, #WC_SIZE
    madd x28, x26, x11, x10
    ldr x9, [x21, #WP_ADDED]
    add x9, x9, #1
    str x9, [x21, #WP_ADDED]
    ldr x9, [x21, #WP_ADD_BYTES]
    ldr x10, [x28, #WC_BYTES]
    add x9, x9, x10
    str x9, [x21, #WP_ADD_BYTES]
    add x0, x21, #WP_STEPS
    mov x1, #WS_SIZE
    bl mg_vec_push
    mov x9, #2
    str x9, [x0, #WS_KIND]          // 2 = read_added
    mov x9, #-1
    str x9, [x0, #WS_BASE_IDX]
    str x26, [x0, #WS_CAND_IDX]
    ldr x9, [x28, #WC_START]
    str x9, [x0, #WS_START]
    ldr x9, [x28, #WC_LINES]
    str x9, [x0, #WS_LINES]
    ldr x9, [x28, #WC_BYTES]
    str x9, [x0, #WS_BYTES]
    add x26, x26, #1
    b 21b

3:  // Removed base chunks [comp..base_n)
    mov x26, x24
31: cmp x26, x22
    b.hs 4f
    ldr x9, [x19, #(WW_CHUNKS + MV_P)]
    mov x11, #WC_SIZE
    madd x27, x26, x11, x9
    ldr x9, [x21, #WP_REMOVED]
    add x9, x9, #1
    str x9, [x21, #WP_REMOVED]
    ldr x9, [x21, #WP_REM_BYTES]
    ldr x10, [x27, #WC_BYTES]
    add x9, x9, x10
    str x9, [x21, #WP_REM_BYTES]
    add x0, x21, #WP_STEPS
    mov x1, #WS_SIZE
    bl mg_vec_push
    mov x9, #3
    str x9, [x0, #WS_KIND]          // 3 = drop_removed
    str x26, [x0, #WS_BASE_IDX]
    mov x9, #-1
    str x9, [x0, #WS_CAND_IDX]
    ldr x9, [x27, #WC_START]
    str x9, [x0, #WS_START]
    ldr x9, [x27, #WC_LINES]
    str x9, [x0, #WS_LINES]
    ldr x9, [x27, #WC_BYTES]
    str x9, [x0, #WS_BYTES]
    add x26, x26, #1
    b 31b

4:  // first_changed_chunk_index = Some(comp) if none && (added > 0 || removed > 0)
    ldr x9, [x21, #WP_FIRST_CHG]
    tbz x9, #63, 45f
    ldr x9, [x21, #WP_ADDED]
    ldr x10, [x21, #WP_REMOVED]
    orr x9, x9, x10
    cbz x9, 45f
    str x24, [x21, #WP_FIRST_CHG]

45: // Batch counts
    ldr x9, [x21, #WP_MAX_PAR]
    cbnz x9, 46f
    mov x9, #1
46: // cand_batches = cand_n == 0 ? 0 : (cand_n - 1) / par + 1
    mov x10, #0
    cbz x23, 47f
    sub x11, x23, #1
    udiv x10, x11, x9
    add x10, x10, #1
47: str x10, [x21, #WP_CAND_BATCH]
    ldr x12, [x21, #WP_REMOVED]
    mov x13, #0
    cbz x12, 48f
    sub x11, x12, #1
    udiv x13, x11, x9
    add x13, x13, #1
48: str x13, [x21, #WP_DROP_BATCH]
    add x10, x10, x13
    str x10, [x21, #WP_TOTAL_BATCH]

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// mg_wt_emit_opt_u64(x0=i64 val): prints "null" if <0 else u64
.p2align 2
mg_wt_emit_opt_u64:
    tbnz x0, #63, 1f
    b SYM(out_u64)
1:  ADDR x0, mg_s_null_lit
    mov x1, #4
    b SYM(out_bytes)

// mg_wt_emit_opt_str(x0=const STR *s): prints "null" if p==0 else out_quoted
.p2align 2
mg_wt_emit_opt_str:
    ldp x0, x1, [x0]
    cbz x0, 1f
    b SYM(out_quoted)
1:  ADDR x0, mg_s_null_lit
    mov x1, #4
    b SYM(out_bytes)

// mg_wt_emit_step_json(x0=const W_STEP *st)
.p2align 2
mg_wt_emit_step_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    MG_PUT mg_wt_st_1
    ldr x9, [x19, #WS_KIND]
    cmp x9, #0
    b.ne 1f
    MG_PUT mg_wt_ak_0
    b 4f
1:  cmp x9, #1
    b.ne 2f
    MG_PUT mg_wt_ak_1
    b 4f
2:  cmp x9, #2
    b.ne 3f
    MG_PUT mg_wt_ak_2
    b 4f
3:  MG_PUT mg_wt_ak_3
4:  MG_PUT mg_wt_st_2
    ldr x0, [x19, #WS_BASE_IDX]
    bl mg_wt_emit_opt_u64
    MG_PUT mg_wt_st_3
    ldr x0, [x19, #WS_CAND_IDX]
    bl mg_wt_emit_opt_u64
    MG_PUT mg_wt_st_4
    ldr x0, [x19, #WS_START]
    bl SYM(out_u64)
    MG_PUT mg_wt_st_5
    ldr x0, [x19, #WS_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_st_6
    ldr x0, [x19, #WS_BYTES]
    bl SYM(out_u64)
    mov w9, #'}'
    strb w9, [sp, #32]
    add x0, sp, #32
    mov x1, #1
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_wt_emit_cmp_json(x0=const W_WIT *base, x1=const W_WIT *cand, x2=const W_CMP *wp)
.p2align 2
mg_wt_emit_cmp_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    MG_PUT mg_wt_cmp_1
    ldr x0, [x21, #WP_ROOT_MATCH]
    bl mg_rec_emit_bool
    MG_PUT mg_wt_cmp_2
    ldr x0, [x21, #WP_DRIFT]
    bl mg_rec_emit_bool
    MG_PUT mg_wt_cmp_3
    ldr x0, [x19, #WW_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_4
    ldr x0, [x20, #WW_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_5
    ldr x0, [x19, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_6
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_7
    ldr x0, [x19, #(WW_CHUNKS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_8
    ldr x0, [x20, #(WW_CHUNKS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_9
    ldr x0, [x21, #WP_COMP_CHUNKS]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_10
    ldr x0, [x21, #WP_UNCHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_11
    ldr x0, [x21, #WP_CHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_12
    ldr x0, [x21, #WP_ADDED]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_13
    ldr x0, [x21, #WP_REMOVED]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_14
    ldr x0, [x21, #WP_UNCH_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_15
    ldr x0, [x21, #WP_CHGB_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_16
    ldr x0, [x21, #WP_CHGC_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_17
    ldr x0, [x21, #WP_ADD_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_18
    ldr x0, [x21, #WP_REM_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_19
    ldr x0, [x21, #WP_SAFE_PFX]
    bl SYM(out_u64)
    MG_PUT mg_wt_cmp_20
    ldr x0, [x21, #WP_FIRST_CHG]
    bl mg_wt_emit_opt_u64
    mov w9, #'}'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_wt_emit_json(x0=const STR *jpath, x1=const W_WIT *cand, x2=const W_WIT *base_opt, x3=const W_CMP *wp)
.p2align 2
mg_wt_emit_json:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: comma/brace scratch
    mov x19, x0                     // jpath
    mov x20, x1                     // cand
    mov x21, x2                     // base
    mov x22, x3                     // wp
    mov w9, #','
    strb w9, [sp, #96]
    mov w9, #'}'
    strb w9, [sp, #97]
    mov w9, #']'
    strb w9, [sp, #98]
    mov w9, #10
    strb w9, [sp, #99]

    MG_PUT mg_wt_j_1
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
    MG_PUT mg_wt_j_2
    ldr x0, [x20, #WW_CSIZE]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_3
    ldr x0, [x20, #WW_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_4
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_5
    ldp x0, x1, [x20, #WW_ROOT]
    bl SYM(out_quoted)
    MG_PUT mg_wt_j_6
    // Chunks array
    ldr x23, [x20, #(WW_CHUNKS + MV_P)]
    ldr x24, [x20, #(WW_CHUNKS + MV_N)]
    mov x25, #0
1:  cmp x25, x24
    b.hs 2f
    cbz x25, 11f
    add x0, sp, #96
    mov x1, #1
    bl SYM(out_bytes)
11: mov x9, #WC_SIZE
    madd x26, x25, x9, x23
    MG_PUT mg_wt_j_c1
    ldr x0, [x26, #WC_INDEX]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_c2
    ldr x0, [x26, #WC_START]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_c3
    ldr x0, [x26, #WC_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_c4
    ldr x0, [x26, #WC_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_c5
    ldp x0, x1, [x26, #WC_HASH]
    bl SYM(out_quoted)
    MG_PUT mg_wt_j_c6
    add x0, x26, #WC_FIRST
    bl mg_wt_emit_opt_str
    MG_PUT mg_wt_j_c7
    add x0, x26, #WC_LAST
    bl mg_wt_emit_opt_str
    add x0, sp, #97
    mov x1, #1
    bl SYM(out_bytes)
    add x25, x25, #1
    b 1b
2:  // Close witness.chunks and witness object: "]}"
    add x0, sp, #98
    mov x1, #1
    bl SYM(out_bytes)
    add x0, sp, #97
    mov x1, #1
    bl SYM(out_bytes)

    // Optional base_* blocks if WP_HAS_BASE == 1
    ldr x9, [x22, #WP_HAS_BASE]
    cbz x9, 9f
    MG_PUT mg_wt_j_bp
    ldp x0, x1, [x22, #WP_BASE_PATH]
    bl SYM(out_quoted)
    MG_PUT mg_wt_j_bc
    mov x0, x21
    mov x1, x20
    mov x2, x22
    bl mg_wt_emit_cmp_json
    MG_PUT mg_wt_j_rp
    mov x0, x21
    mov x1, x20
    mov x2, x22
    bl mg_wt_emit_cmp_json
    // Schedule
    MG_PUT mg_wt_j_sc1
    ldr x0, [x22, #(WP_STEPS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc2
    ldr x0, [x20, #(WW_CHUNKS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc3
    ldr x0, [x22, #WP_REMOVED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc4
    ldr x0, [x22, #WP_UNCHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc5
    ldr x0, [x22, #WP_CHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc6
    ldr x0, [x22, #WP_ADDED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc7
    ldr x0, [x20, #WW_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc8
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc9
    ldr x0, [x22, #WP_UNCH_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc10
    ldr x0, [x22, #WP_CHGC_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc11
    ldr x0, [x22, #WP_ADD_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc12
    ldr x0, [x22, #WP_REM_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc13
    ldr x0, [x20, #(WW_CHUNKS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_sc14
    // Actions array
    ldr x23, [x22, #(WP_STEPS + MV_P)]
    ldr x24, [x22, #(WP_STEPS + MV_N)]
    mov x25, #0
3:  cmp x25, x24
    b.hs 4f
    cbz x25, 31f
    add x0, sp, #96
    mov x1, #1
    bl SYM(out_bytes)
31: mov x9, #WS_SIZE
    madd x0, x25, x9, x23
    bl mg_wt_emit_step_json
    add x25, x25, #1
    b 3b

4:  // Parallel work plan
    MG_PUT mg_wt_j_pw1
    ldr x0, [x22, #WP_MAX_PAR]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_pw2
    ldr x0, [x22, #WP_TOTAL_BATCH]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_pw3
    ldr x0, [x22, #WP_CAND_BATCH]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_pw4
    ldr x0, [x22, #WP_DROP_BATCH]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_pw5
    // Emit batches: first candidate_output steps [0..cand_n), then metadata_only_drop [cand_n..total_steps)
    ldr x23, [x22, #(WP_STEPS + MV_P)]
    ldr x24, [x22, #(WP_STEPS + MV_N)]
    ldr x25, [x20, #(WW_CHUNKS + MV_N)] // cand_n
    mov x26, #0                     // batch_idx
    mov x27, #0                     // step_pos
5:  cmp x27, x24
    b.hs 6f
    // Determine kind (0 if step_pos < cand_n, else 1) and batch end
    cmp x27, x25
    cset x9, hs                     // kind (0 or 1)
    str x9, [sp, #104]
    ldr x10, [x22, #WP_MAX_PAR]
    cbnz x10, 51f
    mov x10, #1
51: add x28, x27, x10               // end = min(step_pos + par, kind==0 ? cand_n : total_steps)
    mov x11, x25
    cbz x9, 52f
    mov x11, x24
52: cmp x28, x11
    csel x28, x11, x28, hi
    cbz x26, 53f
    add x0, sp, #96
    mov x1, #1
    bl SYM(out_bytes)
53: // Compute sum of line_count and byte_count across [x27..x28)
    mov x9, x27
    mov x10, #0                     // sum_lines
    mov x11, #0                     // sum_bytes
54: cmp x9, x28
    b.hs 55f
    mov x12, #WS_SIZE
    madd x13, x9, x12, x23
    ldr x14, [x13, #WS_LINES]
    add x10, x10, x14
    ldr x14, [x13, #WS_BYTES]
    add x11, x11, x14
    add x9, x9, #1
    b 54b
55: str x10, [sp, #112]
    str x11, [sp, #120]
    MG_PUT mg_wt_bt_1
    mov x0, x26
    bl SYM(out_u64)
    MG_PUT mg_wt_bt_2
    ldr x9, [sp, #104]
    cbnz x9, 551f
    MG_PUT mg_wt_bt_k0
    b 552f
551: MG_PUT mg_wt_bt_k1
552: MG_PUT mg_wt_bt_3
    sub x0, x28, x27
    bl SYM(out_u64)
    MG_PUT mg_wt_bt_4
    ldr x9, [sp, #104]
    cbnz x9, 553f
    mov x0, x27
    bl SYM(out_u64)
    MG_PUT mg_wt_bt_5
    mov x0, x28
    bl SYM(out_u64)
    b 554f
553: mov x0, #-1
    bl mg_wt_emit_opt_u64
    MG_PUT mg_wt_bt_5
    mov x0, #-1
    bl mg_wt_emit_opt_u64
554: MG_PUT mg_wt_bt_6
    ldr x0, [sp, #112]
    bl SYM(out_u64)
    MG_PUT mg_wt_bt_7
    ldr x0, [sp, #120]
    bl SYM(out_u64)
    MG_PUT mg_wt_bt_8
    mov x19, x27                    // reuse x19 safely (jpath already printed)
56: cmp x19, x28
    b.hs 57f
    cmp x19, x27
    b.eq 561f
    add x0, sp, #96
    mov x1, #1
    bl SYM(out_bytes)
561: mov x9, #WS_SIZE
    madd x0, x19, x9, x23
    bl mg_wt_emit_step_json
    add x19, x19, #1
    b 56b
57: // Close batch actions & batch object: "]}"
    add x0, sp, #98
    mov x1, #1
    bl SYM(out_bytes)
    add x0, sp, #97
    mov x1, #1
    bl SYM(out_bytes)
    mov x27, x28
    add x26, x26, #1
    b 5b

6:  // Reuse materialization
    MG_PUT mg_wt_j_rm1
    ldr x0, [x22, #WP_UNCHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm2
    ldr x0, [x22, #WP_CHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm3
    ldr x0, [x22, #WP_ADDED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm4
    ldr x0, [x22, #WP_REMOVED]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm5
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm6
    ldr x0, [x22, #WP_UNCH_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm7
    ldr x0, [x22, #WP_CHGC_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm8
    ldr x0, [x22, #WP_ADD_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_j_rm9
    ldr x0, [x22, #WP_REM_BYTES]
    bl SYM(out_u64)
    add x0, sp, #97
    mov x1, #1
    bl SYM(out_bytes)

9:  // Final "}\n"
    add x0, sp, #97
    mov x1, #1
    bl SYM(out_bytes)
    add x0, sp, #99
    mov x1, #1
    bl SYM(out_bytes)
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// mg_wt_emit_text(x0=const STR *jpath, x1=const W_WIT *cand, x2=const W_CMP *wp)
.p2align 2
mg_wt_emit_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w9, #10
    strb w9, [sp, #48]
    MG_PUT mg_wt_t_1
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    MG_PUT mg_wt_t_2
    ldr x0, [x20, #WW_LINES]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_3
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_4
    ldr x0, [x20, #WW_CSIZE]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_5
    ldr x0, [x20, #(WW_CHUNKS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_6
    ldp x0, x1, [x20, #WW_ROOT]
    bl SYM(out_bytes)
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x21, #WP_HAS_BASE]
    cbz x9, 9f
    MG_PUT mg_wt_t_b1
    ldp x0, x1, [x21, #WP_BASE_PATH]
    bl SYM(out_bytes)
    MG_PUT mg_wt_t_b2
    ldr x0, [x21, #WP_DRIFT]
    bl mg_rec_emit_bool
    MG_PUT mg_wt_t_b3
    ldr x0, [x21, #WP_UNCHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b4
    ldr x0, [x21, #WP_CHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b5
    ldr x0, [x21, #WP_ADDED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b6
    ldr x0, [x21, #WP_REMOVED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b7
    ldr x0, [x21, #WP_SAFE_PFX]
    bl SYM(out_u64)
    ldr x9, [x21, #WP_FIRST_CHG]
    tbnz x9, #63, 1f
    MG_PUT mg_wt_t_bfc
    ldr x0, [x21, #WP_FIRST_CHG]
    bl SYM(out_u64)
1:  MG_PUT mg_wt_t_b8
    ldr x0, [x21, #(WP_STEPS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b9
    ldr x0, [x21, #WP_TOTAL_BATCH]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b10
    ldr x0, [x21, #WP_MAX_PAR]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b11
    ldr x0, [x20, #WW_BYTES]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b12
    ldr x0, [x21, #WP_UNCHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b13
    ldr x0, [x21, #WP_CHANGED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b14
    ldr x0, [x21, #WP_ADDED]
    bl SYM(out_u64)
    MG_PUT mg_wt_t_b15
    ldr x0, [x21, #WP_REMOVED]
    bl SYM(out_u64)
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_look_jsonl(x0 = path, x1 = stat) -> sys_statat without following a link, but -ENOENT for one that leads nowhere: for br there is no file
.p2align 2
mg_look_jsonl:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    bl SYM(sys_statat)
    cbnz x0, 9f
    MG_LOAD_MODE w10, x20
    and w10, w10, #MG_S_IFMT
    cmp w10, #0120000
    b.ne 8f
    mov x0, x19
    add x1, sp, #32
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// mg_run_witness(x0=M_CTX *mc) -> exit status or NOT_MINE
.p2align 2
mg_run_witness:
    sub sp, sp, #(448 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   STR abs_jsonl
    // [sp, #80..95]:   STR abs_base
    // [sp, #96..111]:  STR tmp
    // [sp, #112..175]: W_WIT cand (64)
    // [sp, #176..239]: W_WIT base (64)
    // [sp, #240..447]: W_CMP wp (208)
    // [sp, #448..]:    STAT_STRUCT
    mov x19, x0                     // mc
    add x0, sp, #64
    mov x1, #384
    bl mg_memzero

    // Parse --witness-chunk-lines (default 1024) and --witness-parallelism (default 64)
    mov x20, #1024                  // chunk_lines
    ldr x0, [x19, #MC_LINE]
    mov w1, #OPT_WITNESS_CHUNK_LINES
    bl SYM(line_value)
    cbz x0, 1f
    add x1, sp, #96
    bl SYM(natural_read)
    cbnz x0, .Lmw_nm
    ldr x20, [sp, #96]
1:  mov x21, #64                    // max_par
    ldr x0, [x19, #MC_LINE]
    mov w1, #OPT_WITNESS_PARALLELISM
    bl SYM(line_value)
    cbz x0, 2f
    add x1, sp, #96
    bl SYM(natural_read)
    cbnz x0, .Lmw_nm
    ldr x21, [sp, #96]

2:  // Discover tracker via setup_open_base (with standard .beads fallback for symlink/dir issues.jsonl)
    add x0, x19, #MC_SETUP
    bl SYM(setup_open_said)
    cbz x0, 25f
    cmn x0, #1
    b.ne .Lmw_ret
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .Lmw_nm                // br's words are there
    // Minimal standard .beads fallback (no locks, read-only!)
    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    str x19, [x22, #RC_MC]
    mov x9, #1
    str x9, [x22, #RC_DRY_RUN]
    mov x0, x19
    mov x1, x22
    bl mg_rec_setup_fallback
    cbnz x0, .Lmw_ret

25: // Canonical paths for issues.jsonl and beads.base.jsonl
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmw_nm
    ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, .Lmw_nm
    ldp x0, x1, [sp, #96]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x22, x0
    bl mg_c_len
    stp x22, x0, [sp, #80]

    // Stat issues.jsonl (lstat): absent -> JSONL file not found; non-regular -> Path '...' must be a regular file
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #448
    bl mg_look_jsonl
    cmn x0, #AT_ENOENT
    b.eq .Lmw_miss
    tbnz x0, #63, .Lmw_io
    add x9, sp, #448
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    cmp w10, #MG_S_IFREG
    b.ne .Lmw_nonreg

    // Map issues.jsonl and reject conflict markers
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lmw_io
    ldp x0, x1, [x19, #MC_JSONL_RAW]
    bl mg_has_conflict_markers
    cbz x0, 3f
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmw_ret

3:  // Inspect beads.base.jsonl (lstat): absent -> ok; symlink -> must not be a symlink; non-reg -> must be a regular file
    ldp x0, x1, [x19, #(MC_SETUP + SU_DIR)]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x22, x0
    bl mg_c_len
    stp x22, x0, [x19, #MC_BASE_PATH]
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 4f
    tbnz x0, #63, .Lmw_io
    add x9, sp, #448
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    mov w11, #MG_S_IFLNK
    cmp w10, w11
    b.eq .Lmw_bsym
    cmp w10, #MG_S_IFREG
    b.ne .Lmw_breg
    // Map beads.base.jsonl and reject conflict markers!
    mov x0, x22
    add x1, x19, #MC_BASE_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lmw_io
    ldp x0, x1, [x19, #MC_BASE_RAW]
    bl mg_has_conflict_markers
    cbz x0, 35f
    add x0, x19, #MC_BASE_RAW
    add x1, sp, #80
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmw_ret
35: mov x9, #1
    str x9, [x19, #MC_HAS_BASE]

4:  // Quiet non-JSON -> return 0 immediately (after validating issues.jsonl & base!)
    ldr x9, [x19, #MC_IS_JSON]
    cbnz x9, 5f
    ldr x9, [x19, #MC_IS_QUIET]
    cbnz x9, .Lmw_ok

5:  // Build witness for issues.jsonl
    add x0, x19, #MC_JSONL_RAW
    mov x1, x20
    add x2, sp, #112
    bl mg_wt_build

    // If base exists, build witness for base & compare!
    ldr x9, [x19, #MC_HAS_BASE]
    cbz x9, 6f
    add x0, x19, #MC_BASE_RAW
    mov x1, x20
    add x2, sp, #176
    bl mg_wt_build
    mov x9, #1
    str x9, [sp, #(240 + WP_HAS_BASE)]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #(240 + WP_BASE_PATH)]
    add x0, sp, #176
    add x1, sp, #112
    mov x2, x21
    add x3, sp, #240
    bl mg_wt_compare

6:  // Emit JSON or text
    ldr x9, [x19, #MC_IS_JSON]
    cbz x9, 7f
    add x0, sp, #64
    add x1, sp, #112
    add x2, sp, #176
    add x3, sp, #240
    bl mg_wt_emit_json
    b .Lmw_ok
7:  add x0, sp, #64
    add x1, sp, #112
    add x2, sp, #240
    bl mg_wt_emit_text
.Lmw_ok:
    mov x0, #0
    b .Lmw_ret

.Lmw_miss:
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    MG_PUT mg_wt_err_miss
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmw_ret

.Lmw_nonreg:
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    MG_PUT mg_rc_err_nreg1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    MG_PUT mg_rc_err_nreg2
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmw_ret

.Lmw_bsym:
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    MG_PUT mg_wt_err_bsym1
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    MG_PUT mg_wt_err_bsym2
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmw_ret

.Lmw_breg:
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    MG_PUT mg_wt_err_bsym1
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    MG_PUT mg_wt_err_breg2
    mov x0, x24
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmw_ret

.Lmw_io:
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, .Lmw_io_fb
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
    b .Lmw_ret
.Lmw_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmw_ret

.Lmw_nm:
    mov x0, #NOT_MINE
.Lmw_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(448 + STAT_STRUCT)
    ret

// ============================================================================
// SECTION 9: sync --migrate-source-repo-path (--dry-run & --apply)
// ============================================================================

// mg_mig_parent_of_dir(x0=const STR *canon_beads_dir, x1=STR *out): strips final "/<name>" (e.g. "/.beads")
.p2align 2
mg_mig_parent_of_dir:
    ldp x9, x10, [x0]
    mov x11, x10
1:  cbz x11, 2f
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    CMP_SEP w12
    b.ne 1b
    cbnz x11, 3f
    mov x11, #1                     // parent of "/.beads" is "/"
3:  stp x9, x11, [x1]
    ret
2:  stp x9, x10, [x1]
    ret

// mg_mig_overwrite_col36_cb(x0=DB_ROW*, x1=ctx { M_CTX *mc; M_VEC *changed_ids; STR target_path }) -> 0 or NOT_MINE
.p2align 2
mg_mig_overwrite_col36_cb:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR new_rec, [sp, #64]: ncols, [sp, #80..1015]: DB_VAL[39]
    mov x19, x0                     // DB_ROW *
    mov x20, x1                     // ctx
    add x0, sp, #80
    mov x1, #(ISSUE_COLS * DV_SIZE)
    bl mg_memzero
    mov x0, x19
    add x1, sp, #80
    mov x2, #ISSUE_COLS
    add x3, sp, #64
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(80 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x0, [x20, #8]               // changed_ids M_VEC*
    add x1, sp, #(80 + DV_PTR)
    bl mg_strvec_has
    cbz x0, 8f
    // Check if col 36 already equals target_path
    ldr x9, [sp, #(80 + 36 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    add x0, sp, #(80 + 36 * DV_SIZE + DV_PTR)
    add x1, x20, #16
    bl mg_str_eq_s
    cbnz x0, 8f
1:  // Overwrite col 36 with target_path and table_put in place! (source_repo_path has no index)
    add x0, sp, #(80 + 36 * DV_SIZE)
    ldp x1, x2, [x20, #16]
    bl mg_dv_text
    add x0, sp, #80
    mov x1, #ISSUE_COLS
    add x2, sp, #48
    bl SYM(record_make)
    ldr x21, [x20, #0]              // mc
    ldr x0, [x21, #MC_PAGER]
    ldr x9, [x21, #MC_DB]
    ldr w1, [x9, #DB_ROOT_ISSUES]
    ldr x2, [x19, #DR_ROWID]
    add x3, sp, #48
    bl SYM(table_put)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

// mg_mig_emit_json(x0=MIG_CTX *mg)
.p2align 2
mg_mig_emit_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    MG_PUT mg_mg_j_1
    ldr x9, [x19, #MG_APPLY]
    cbnz x9, 1f
    MG_PUT mg_mg_j_dry
    b 2f
1:  MG_PUT mg_mg_j_app
2:  ldr x0, [x19, #MG_NO_OP]
    bl mg_rec_emit_bool
    MG_PUT mg_mg_j_2
    ldp x0, x1, [x19, #MG_PLAN_SHA]
    bl SYM(out_quoted)
    MG_PUT mg_mg_j_3
    ldp x0, x1, [x19, #MG_TARGET_PATH]
    bl SYM(out_quoted)
    MG_PUT mg_mg_j_4
    ldp x0, x1, [x19, #MG_TARGET_SHA]
    bl SYM(out_quoted)
    MG_PUT mg_mg_j_5
    ldr x0, [x19, #MG_SRC_RECS]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_6
    ldr x0, [x19, #MG_DB_RECS]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_7
    ldr x0, [x19, #MG_SRC_ONLY]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_8
    ldr x0, [x19, #MG_SRC_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_9
    ldr x0, [x19, #MG_DB_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_10
    ldr x0, [x19, #MG_EQUAL]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_11
    ldr x0, [x19, #MG_TOMBS]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_12
    ldr x0, [x19, #MG_EPH_SKIP]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_13
    ldr x0, [x19, #MG_PATHS_NORM]
    bl SYM(out_u64)
    MG_PUT mg_mg_j_14
    add x0, x19, #MG_CHANGED_IDS
    mov x1, #-1
    bl mg_rec_emit_id_array
    MG_PUT mg_mg_j_15
    ldr x0, [x19, #MG_JSONL_REWR]
    bl mg_rec_emit_bool
    MG_PUT mg_mg_j_16
    ldr x9, [x19, #MG_RECEIPT_ID]
    cbz x9, 3f
    MG_PUT mg_mg_j_rid
    ldp x0, x1, [x19, #MG_RECEIPT_ID]
    bl SYM(out_quoted)
3:  mov w9, #'}'
    strb w9, [sp, #32]
    mov w9, #10
    strb w9, [sp, #33]
    add x0, sp, #32
    mov x1, #2
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_mig_emit_text(x0=MIG_CTX *mg)
.p2align 2
mg_mig_emit_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov w9, #10
    strb w9, [sp, #32]
    MG_PUT mg_mg_t_1
    ldr x9, [x19, #MG_APPLY]
    cbnz x9, 1f
    MG_PUT mg_mg_t_plan
    b 2f
1:  MG_PUT mg_mg_t_comp
2:  MG_PUT mg_mg_t_2
    ldp x0, x1, [x19, #MG_PLAN_SHA]
    bl SYM(out_bytes)
    MG_PUT mg_mg_t_3
    ldp x0, x1, [x19, #MG_TARGET_PATH]
    bl SYM(out_bytes)
    MG_PUT mg_mg_t_4
    ldr x0, [x19, #MG_SRC_ONLY]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_5
    ldr x0, [x19, #MG_SRC_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_6
    ldr x0, [x19, #MG_DB_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_7
    ldr x0, [x19, #MG_EQUAL]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_8
    ldr x0, [x19, #MG_PATHS_NORM]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_9
    ldr x0, [x19, #(MG_CHANGED_IDS + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_mg_t_10
    ldr x0, [x19, #MG_JSONL_REWR]
    bl mg_rec_emit_bool
    MG_PUT mg_mg_t_11
    ldr x9, [x19, #MG_NO_OP]
    cbz x9, 3f
    MG_PUT mg_mg_t_noop
    b 9f
3:  ldr x9, [x19, #MG_APPLY]
    cbnz x9, 9f
    MG_PUT mg_mg_t_app
    ldp x0, x1, [x19, #MG_PLAN_SHA]
    bl SYM(out_bytes)
    add x0, sp, #32
    mov x1, #1
    bl SYM(out_bytes)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_mig_keep_fresh(x0 = MIG_CTX *) -> 0, or a negative errno: the empty database that the migration found missing goes to the disk
.p2align 2
mg_mig_keep_fresh:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #MG_FRESH]
    cbz x0, 9f
    str xzr, [x19, #MG_FRESH]
    ldr x9, [x19, #MG_MC]
    add x1, x9, #MC_SETUP
    add x2, x9, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, 9f
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_mig_apply_mutation(x0=MIG_CTX *mg) -> 0 ok, >0 err, or NOT_MINE
// Applies non-noop migration: DB upsert + overwrite col 36 + clear dirty + history + JSONL + base + commit!
.p2align 2
mg_mig_apply_mutation:
    sub sp, sp, #896
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..207]:  IMPORT_PLAN (112)
    // [sp, #208..271]: CHANGE (64)
    // [sp, #272..303]: uint32_t eroots[8] (32)
    // [sp, #304..327]: ip_rows M_VEC of IMPORT_ROW (24)
    // [sp, #328..351]: ip_counters M_VEC of 32B (24)
    // [sp, #352..375]: ip_before M_VEC of M_KV (24)
    // [sp, #376..399]: ip_behind M_VEC of M_KV (24)
    // [sp, #400..423]: post_rows M_VEC of M_REC * (24)
    // [sp, #424..447]: post_eph M_VEC of STR (24)
    // [sp, #448..703]: DB view (256)
    // [sp, #704..735]: sha256[32]
    // [sp, #736..751]: STR hex64
    // [sp, #752..767]: STR mtime
    // [sp, #768..783]: STR size_s
    // [sp, #784..799]: STR fast_w
    // [sp, #800..815]: STR key_tmp
    // [sp, #816..847]: col36_ctx { M_CTX *mc; M_VEC *changed_ids; STR target_path } (32)
    // [sp, #848..879]: scratch
    mov x19, x0                     // mg
    ldr x20, [x19, #MG_MC]          // mc
    add x0, sp, #96
    mov x1, #352
    bl mg_memzero

    // Populate MC_FINAL_ROWS = MG_FINAL_BY_ID (sorted) for validation & export
    ldr x21, [x19, #(MG_FINAL_BY_ID + MV_P)]
    ldr x22, [x19, #(MG_FINAL_BY_ID + MV_N)]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    add x0, x20, #MC_FINAL_ROWS
    mov x1, #8
    bl mg_vec_push
    ldr x9, [x21, x23, lsl #3]
    str x9, [x0]
    add x23, x23, #1
    b 1b
2:  add x0, x20, #MC_FINAL_ROWS
    bl mg_sort_recs

    // Take base JSONL lock!
    add x0, x20, #MC_SETUP
    ADDR x1, mg_suf_base
    bl mg_jsonl_lock_path
    ldr x1, [x20, #MC_TIMEOUT_MS]
    bl mg_lock_file_ex
    tbnz x0, #63, .Lmam_nm
    str x0, [x20, #MC_BASE_LOCK_FD]

    // History check if old JSONL exists
    ldr x9, [x20, #MC_HAS_JSONL]
    cbz x9, 3f
    add x0, x20, #MC_SETUP
    bl SYM(history_ready)
    cbnz x0, .Lmam_nm

3:  // What is stored anew has to be what the tables take, as for --merge
    ldr x21, [x19, #(MG_CHANGED + MV_P)]
    ldr x22, [x19, #(MG_CHANGED + MV_N)]
    cbz x22, 32f
31: ldr x9, [x21], #8
    ldr x10, [x9, #MR_FLAGS]
    orr x10, x10, #MF_CHANGED
    str x10, [x9, #MR_FLAGS]
    subs x22, x22, #1
    b.ne 31b
32: mov x0, x20
    bl mg_validate_unstored
    cmn x0, #2
    b.ne .Lmam_ret

    // --no-db? Just export MC_FINAL_ROWS to issues.jsonl + beads.base.jsonl!
    ldr x9, [x20, #MC_NO_DB]
    cbz x9, 4f
    mov x0, x20
    add x1, x20, #MC_FINAL_ROWS
    add x2, x20, #MC_FINAL_JSONL
    add x3, x20, #MC_ROW_HASHES
    bl mg_export_rows_to_jsonl
    cbnz x0, .Lmam_nm
    ldr x9, [x20, #MC_HAS_JSONL]
    cbz x9, 31f
    add x0, x20, #MC_SETUP
    add x1, x20, #MC_JSONL_RAW
    add x2, x20, #MC_NOW
    bl SYM(history_keep)
    tbnz x0, #63, .Lmam_io
31: ldr x0, [x20, #(MC_SETUP + SU_JSONL)]
    ldr x1, [x20, #MC_FINAL_JSONL]
    ldr x2, [x20, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmam_io
    ldr x0, [x20, #MC_BASE_PATH]
    ldr x1, [x20, #MC_FINAL_JSONL]
    ldr x2, [x20, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmam_io
    add x0, x19, #MG_PLAN_SHA
    ldp x0, x1, [x0]
    add x2, x19, #MG_RECEIPT_ID
    bl mg_wt_sha256_hex
    mov x0, #0
    b .Lmam_ret

4:  // DB mode: open pager, build IMPORT_PLAN for MG_CHANGED, call change_import, then overwrite col 36!
    ldr x9, [x19, #MG_FRESH]
    cbz x9, 405f
    mov x0, x19
    bl mg_mig_keep_fresh
    tbnz x0, #63, .Lmam_io
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #MC_DB]
    mov x1, x0
    ldr x0, [x20, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbnz x0, .Lmam_nm
405:
    ldr x0, [x20, #MC_DB]
    mov w1, #1
    ADDR x2, mg_extra_roots_cb
    add x3, sp, #272
    bl SYM(tree_walk)
    cbnz x0, .Lmam_nm
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #MC_PAGER]
    mov x1, x0
    ldr x0, [x20, #MC_DB]
    bl SYM(pager_open)
    cbnz x0, .Lmam_nm

    // Export certificates across MC_FINAL_ROWS
    ldr x21, [x20, #(MC_FINAL_ROWS + MV_P)]
    ldr x22, [x20, #((MC_FINAL_ROWS + MV_P) + 8)]
    mov x23, #0
41: cmp x23, x22
    b.hs 42f
    ldr x24, [x21, x23, lsl #3]
    mov x0, x24
    mov x1, x20
    bl mg_issue_is_exportable
    cbz x0, 415f
    add x0, x20, #MC_CERTS
    mov x1, #MKV_SIZE
    bl mg_vec_push
    mov x25, x0
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x25, #MKV_K]
    mov x0, x24
    add x1, x25, #MKV_V
    bl mg_export_hash
415: add x23, x23, #1
    b 41b

42: // Build ip_rows for MG_CHANGED
    ldr x21, [x19, #(MG_CHANGED + MV_P)]
    ldr x22, [x19, #(MG_CHANGED + MV_N)]
    mov x23, #0
43: cmp x23, x22
    b.hs 48f
    ldr x24, [x21, x23, lsl #3]     // M_REC *rec
    // Ensure content_hash is computed & non-NULL (clear MF_FROM_FILE)
    mov x0, x24
    add x1, x24, #MR_CHASH
    bl mg_content_hash
    ldr x9, [x24, #MR_FLAGS]
    bic x9, x9, #MF_FROM_FILE
    str x9, [x24, #MR_FLAGS]

    add x0, sp, #304
    mov x1, #IW_SIZE
    bl mg_vec_push
    mov x25, x0                     // IMPORT_ROW *iw
    add x0, x20, #MC_LEFT
    mov x1, x24
    bl mg_find_rec
    cmp x0, #0
    mov w9, #IW_NEW
    mov w10, #IW_IN_PLACE
    csel w9, w10, w9, ne
    str w9, [x25, #IW_KIND]
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x25, #IW_ID]
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [x25, #IW_VALS]
    mov x2, x0
    mov x0, x24
    add x1, x20, #MC_NOW
    bl mg_build_issue_vals
    cbnz x0, .Lmam_nm
    ldr w9, [x24, #I_NLABELS]
    ldr x10, [x24, #I_LABELS]
    stp x10, x9, [x25, #IW_LABELS]
    // Dependencies
    ldr w26, [x24, #I_NDEPS]
    cbz w26, 45f
    mov x9, #IWL_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    stp x0, x26, [x25, #IW_LINKS]
    str x0, [sp, #848]
    mov x27, #0
44: cmp x27, x26
    b.hs 45f
    ldr x9, [x24, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x28, x27, x10, x9
    ldr x9, [sp, #848]
    mov x10, #IWL_SIZE
    madd x9, x27, x10, x9
    str x9, [sp, #856]
    ldp x0, x1, [x28, #D_ISSUE_ID]
    stp x0, x1, [x9, #0]
    ldp x0, x1, [x28, #D_TARGET]
    stp x0, x1, [x9, #16]
    ldp x0, x1, [x28, #D_TYPE]
    stp x0, x1, [x9, #32]
    ldr x0, [x28, #D_CREATED_SEC]
    ldr w1, [x28, #D_CREATED_NS]
    str x0, [sp, #800]
    str w1, [sp, #808]
    str wzr, [sp, #812]
    add x0, sp, #800
    add x1, x9, #48
    bl mg_fmt_rfc_plus
    ldr x9, [sp, #856]
    ldp x0, x1, [x28, #D_CREATED_BY]
    cbnz x0, 441f
    ADDR x0, mg_s_import
    mov x1, #6
441: stp x0, x1, [x9, #64]
    ldp x0, x1, [x28, #D_METADATA]
    cbnz x0, 442f
    ADDR x0, mg_s_empty_obj
    mov x1, #2
442: stp x0, x1, [x9, #80]
    ldp x0, x1, [x28, #D_THREAD]
    cbnz x0, 443f
    ADDR x0, mg_s_dot
    mov x1, #0
443: stp x0, x1, [x9, #96]
    add x27, x27, #1
    b 44b
45: // Comments
    ldr w26, [x24, #I_NCOMMENTS]
    cbz w26, 47f
    mov x9, #IWC_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    stp x0, x26, [x25, #IW_CMTS]
    str x0, [sp, #848]
    mov x27, #0
46: cmp x27, x26
    b.hs 47f
    ldr x9, [x24, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x28, x27, x10, x9
    ldr x9, [sp, #848]
    mov x10, #IWC_SIZE
    madd x9, x27, x10, x9
    ldr x0, [x28, #C_GIVEN]
    str x0, [x9, #IWC_NUMBER]
    ldp x0, x1, [x28, #C_ISSUE_ID]
    stp x0, x1, [x9, #(IWC_TEXTS + 0)]
    ldp x0, x1, [x28, #C_AUTHOR]
    stp x0, x1, [x9, #(IWC_TEXTS + 16)]
    ldp x0, x1, [x28, #C_TEXT]
    stp x0, x1, [x9, #(IWC_TEXTS + 32)]
    ldr x0, [x28, #C_ORDER]
    ldr w1, [x28, #(C_ORDER + 8)]
    str x0, [sp, #800]
    str w1, [sp, #808]
    str wzr, [sp, #812]
    add x0, sp, #800
    add x1, x9, #(IWC_TEXTS + 48)
    bl mg_fmt_rfc_plus
    add x27, x27, #1
    b 46b
47: add x23, x23, #1
    b 43b

48: mov x0, x20
    add x1, sp, #304
    bl mg_assign_merge_comment_ids
    cbnz x0, .Lmam_nm
    add x0, x20, #MC_FINAL_ROWS
    add x1, x20, #MC_EPH_IDS
    add x2, sp, #328
    bl mg_compute_child_counters

    // ip_before (delete import_omitted_ids, purged_ids_pending_export, sync_merge_pending_v2)
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_omitted
    mov x10, #mg_mk_omitted_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_purged
    mov x10, #mg_mk_purged_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]
    add x0, sp, #352
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_mp2
    mov x10, #mg_mk_mp2_len
    stp x9, x10, [x0, #MKV_K]
    stp xzr, xzr, [x0, #MKV_V]

    // ip_behind
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_nflush
    mov x10, #mg_mk_nflush_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_last_exp
    mov x10, #mg_mk_last_exp_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x20, #MC_NOW_RFC]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_rver
    mov x10, #mg_mk_rver_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_one
    mov x10, #1
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #376
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ADDR x9, mg_mk_unimp
    mov x10, #mg_mk_unimp_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, mg_s_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]

    add x24, sp, #96
    ldp x9, x10, [sp, #(304 + MV_P)]
    stp x9, x10, [x24, #IP_ROWS]
    ldr x9, [x20, #(MC_CERTS + MV_P)]
    ldr x10, [x20, #((MC_CERTS + MV_P) + 8)]
    stp x9, x10, [x24, #IP_CERTS]
    ldp x9, x10, [sp, #(352 + MV_P)]
    stp x9, x10, [x24, #IP_BEFORE]
    ldp x9, x10, [sp, #(376 + MV_P)]
    stp x9, x10, [x24, #IP_BEHIND]
    ldp x9, x10, [sp, #(328 + MV_P)]
    stp x9, x10, [x24, #IP_COUNTERS]
    str xzr, [x24, #IP_ONLY_SKIPS]
    str xzr, [x24, #IP_PACKED]

    add x25, sp, #208
    ldr x9, [x20, #MC_PAGER]
    ldr x10, [x20, #MC_DB]
    stp x9, x10, [x25, #CH_PAGER]
    add x9, x20, #MC_SETUP
    str x9, [x25, #CH_SETUP]
    ldp x9, x10, [x20, #MC_ACTOR]
    stp x9, x10, [x25, #CH_ACTOR]
    ldp x9, x10, [x20, #MC_NOW]
    stp x9, x10, [x25, #CH_NOW]
    str xzr, [x25, #CH_WISH]

    mov x0, x25
    mov x1, x24
    bl SYM(change_import)
    cbnz x0, .Lmam_nm

    // If change_import pruned dangling deps, re-insert them (apply_sync_merge_atomically keeps them!)
    ldr x9, [sp, #(96 + IP_PRUNED)]
    cbz x9, 49f
    ldp x21, x22, [sp, #(304 + MV_P)]
    mov x23, #0
481: cmp x23, x22
    b.hs 49f
    mov x9, #IW_SIZE
    madd x24, x23, x9, x21
    ldp x25, x26, [x24, #IW_LINKS]
    mov x27, #0
482: cmp x27, x26
    b.hs 489f
    mov x9, #IWL_SIZE
    madd x28, x27, x9, x25
    ldp x0, x1, [x28, #16]
    bl mg_starts_external
    cbnz x0, 488f
    add x0, x20, #MC_FINAL_ROWS
    add x1, x28, #16
    bl mg_find_rec
    cbnz x0, 488f
    add x0, x20, #MC_EPH_IDS
    add x1, x28, #16
    bl mg_strvec_has
    cbnz x0, 488f
    mov x0, x20
    add x1, sp, #272
    mov x2, x28
    bl mg_reinsert_dep
    cbnz x0, .Lmam_nm
488: add x27, x27, #1
    b 482b
489: add x23, x23, #1
    b 481b

49: // Overwrite col 36 (source_repo_path) to target_path for all MG_CHANGED_IDS!
    ldr x0, [x20, #MC_DB]
    ldr x1, [x20, #MC_PAGER]
    add x2, sp, #448
    bl SYM(export_pager_view)
    str x20, [sp, #816]
    add x9, x19, #MG_CHANGED_IDS
    str x9, [sp, #824]
    ldp x9, x10, [x19, #MG_TARGET_PATH]
    str x9, [sp, #832]
    str x10, [sp, #840]
    add x0, sp, #448
    ldr x9, [x20, #MC_DB]
    ldr w1, [x9, #DB_ROOT_ISSUES]
    ADDR x2, mg_mig_overwrite_col36_cb
    add x3, sp, #816
    bl SYM(tree_walk)
    cbnz x0, .Lmam_nm

    // Clear dirty_issues
    mov x0, x20
    bl mg_clear_dirty_issues
    cbnz x0, .Lmam_nm

    // Re-hydrate post-apply pager view & export final JSONL + base
    ldr x0, [x20, #MC_DB]
    ldr x1, [x20, #MC_PAGER]
    add x2, sp, #448
    bl SYM(export_pager_view)
    mov x0, x20
    add x1, sp, #448
    add x2, sp, #400
    add x3, sp, #424
    bl mg_hydrate_db
    cbnz x0, .Lmam_nm
    mov x0, x20
    add x1, sp, #400
    add x2, x20, #MC_FINAL_JSONL
    add x3, x20, #MC_ROW_HASHES
    bl mg_export_rows_to_jsonl
    cbnz x0, .Lmam_nm

    // jsonl_content_hash & jsonl_row_hashes
    ldr x0, [x20, #MC_FINAL_JSONL]
    ldr x1, [x20, #(MC_FINAL_JSONL + 8)]
    add x2, sp, #704
    bl SYM(jsonl_content_hash)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x26, x0
    add x0, sp, #704
    mov x1, x26
    bl SYM(hex32)
    strb wzr, [x26, #64]
    mov x9, #64
    str x26, [sp, #736]
    str x9, [sp, #744]
    ADDR x9, mg_mk_chash
    mov x10, #mg_mk_chash_len
    str x9, [sp, #800]
    str x10, [sp, #808]
    add x0, sp, #208
    add x1, sp, #800
    add x2, sp, #736
    bl SYM(change_metadata)
    cbnz x0, .Lmam_nm
    ADDR x9, mg_mk_rhashes
    mov x10, #mg_mk_rhashes_len
    str x9, [sp, #800]
    str x10, [sp, #808]
    add x0, sp, #208
    add x1, sp, #800
    add x2, x20, #MC_ROW_HASHES
    bl SYM(change_metadata)
    cbnz x0, .Lmam_nm

    // Crash-safe commit: history_keep -> pager_commit (DB first!) -> file_put(issues.jsonl)
    // -> file_put(beads.base.jsonl) -> stat metadata -> pager_commit (2nd tiny metadata commit).
    mov x0, x20
    add x1, sp, #208
    add x2, sp, #736                // const STR *hex64 (jsonl_content_hash)
    bl mg_commit_crash_safe
    tbnz x0, #63, .Lmam_io
    ldp x0, x1, [x19, #MG_PLAN_SHA]
    add x2, x19, #MG_RECEIPT_ID
    bl mg_wt_sha256_hex
    mov x0, #0
    b .Lmam_ret

.Lmam_io:
    add x1, sp, #800
    bl SYM(error_os)
    cbnz x0, .Lmam_io_fb
    ldr x0, [sp, #800]
    ldr x1, [sp, #808]
    bl SYM(error_io)
    b .Lmam_ret
.Lmam_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmam_ret
.Lmam_nm:
    mov x0, #NOT_MINE
.Lmam_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #896
    ret

// mg_commit_crash_safe(x0 = M_CTX *mc, x1 = CHANGE *ch, x2 = const STR *hex64) -> 0 or -errno
// Commits merged beads.db BEFORE writing issues.jsonl and beads.base.jsonl so a kill at any
// point leaves a tracker that re-runs sync --merge without losing either local or peer changes,
// then updates jsonl_mtime / jsonl_size / jsonl_fast_witness in a second small DB commit.
.p2align 2
mg_commit_crash_safe:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #80..95] mtime, [sp, #96..111] size,
    // [sp, #112..127] fast_witness, [sp, #128..143] meta_key
    mov x19, x0                     // mc
    mov x20, x1                     // ch
    mov x23, x2                     // hex64 STR *

    ldr x0, [x19, #MC_PAGER]
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    tbnz x0, #63, 99f

    // 1. Optional history backup of old issues.jsonl (leaves DB, issues.jsonl, base untouched)
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 1f
    add x0, x19, #MC_SETUP
    add x1, x19, #MC_JSONL_RAW
    add x2, x19, #MC_NOW
    bl SYM(history_keep)
    tbnz x0, #63, 99f

1:  // 2. Commit merged beads.db FIRST (while holding MC_HOLD locks!)
    ldr x0, [x19, #MC_PAGER]
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, 99f

    // 3. Atomically replace issues.jsonl and beads.base.jsonl
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, 99f
    ldr x0, [x19, #MC_BASE_PATH]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, 99f

    // 4. Stat written issues.jsonl and commit jsonl_mtime / jsonl_size / jsonl_fast_witness
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    mov x1, x23                     // const STR *hex64
    add x2, sp, #80
    add x3, sp, #96
    add x4, sp, #112
    bl mg_stat_jsonl_meta
    cbnz x0, 90f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // db2
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, 90f
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // pager2
    mov x0, x21
    mov x1, x22
    bl SYM(pager_open)
    cbnz x0, 90f
    stp x22, x21, [x20, #CH_PAGER]
    ADDR x9, mg_mk_mtime
    mov x10, #mg_mk_mtime_len
    stp x9, x10, [sp, #128]
    mov x0, x20
    add x1, sp, #128
    add x2, sp, #80
    bl SYM(change_metadata)
    cbnz x0, 90f
    ADDR x9, mg_mk_size
    mov x10, #mg_mk_size_len
    stp x9, x10, [sp, #128]
    mov x0, x20
    add x1, sp, #128
    add x2, sp, #96
    bl SYM(change_metadata)
    cbnz x0, 90f
    ADDR x9, mg_mk_fast
    mov x10, #mg_mk_fast_len
    stp x9, x10, [sp, #128]
    mov x0, x20
    add x1, sp, #128
    add x2, sp, #112
    bl SYM(change_metadata)
    cbnz x0, 90f
    mov x0, x22
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, 99f
90: mov x0, #0
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ============================================================================
// SECTION 9b: Exact AdditiveDatabaseWitness & SourceRepoPathMigrationPlanDigest
// ============================================================================

// mg_out_ch(w0=byte): emits 1 byte to g_ctx out buffer
.p2align 2
mg_out_ch:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w0, [sp, #16]
    add x0, sp, #16
    mov x1, #1
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #32
    ret

// mg_serde_opt_str(x0=key_p, x1=key_n, x2=const STR *field): if field->p != 0, emits key + out_quoted(field)
.p2align 2
mg_serde_opt_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x21]
    cbz x9, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ldp x0, x1, [x21]
    bl SYM(out_quoted)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_serde_issue_json(x0=const M_REC *rec, x1=uint64_t flags):
// Emits Issue JSON in exact serde_json::to_vec(&Issue) order to g_ctx out buffer.
// flags bit 0: include source_repo_path; bit 1: include bypass audit fields.
.p2align 2
mg_serde_issue_json:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR extra_bypass
    mov x19, x0                     // rec
    mov x20, x1                     // flags
    MG_PUT mg_ij_id
    ldp x0, x1, [x19, #I_ID]
    bl SYM(out_quoted)
    MG_PUT mg_ij_title
    ldp x0, x1, [x19, #I_TITLE]
    bl SYM(out_quoted)
    ADDR x0, mg_ij_desc
    mov x1, #mg_ij_desc_len
    add x2, x19, #I_DESCRIPTION
    bl mg_serde_opt_str
    ADDR x0, mg_ij_design
    mov x1, #mg_ij_design_len
    add x2, x19, #I_DESIGN
    bl mg_serde_opt_str
    ADDR x0, mg_ij_acc
    mov x1, #mg_ij_acc_len
    add x2, x19, #I_ACCEPTANCE
    bl mg_serde_opt_str
    ADDR x0, mg_ij_prereq
    mov x1, #mg_ij_prereq_len
    add x2, x19, #I_PREREQUISITES
    bl mg_serde_opt_str
    ADDR x0, mg_ij_notes
    mov x1, #mg_ij_notes_len
    add x2, x19, #I_NOTES
    bl mg_serde_opt_str
    MG_PUT mg_ij_status
    ldp x0, x1, [x19, #I_STATUS]
    bl SYM(out_quoted)
    MG_PUT mg_ij_prio
    ldrsw x0, [x19, #I_PRIORITY]
    bl SYM(out_i64)
    MG_PUT mg_ij_type
    ldp x0, x1, [x19, #I_TYPE]
    bl SYM(out_quoted)
    ADDR x0, mg_ij_assignee
    mov x1, #mg_ij_assignee_len
    add x2, x19, #I_ASSIGNEE
    bl mg_serde_opt_str
    ADDR x0, mg_ij_owner
    mov x1, #mg_ij_owner_len
    add x2, x19, #I_OWNER
    bl mg_serde_opt_str
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 1f
    MG_PUT mg_ij_est
    ldr x0, [x19, #I_MINUTES]
    bl SYM(out_i64)
1:  MG_PUT mg_ij_cat
    ldp x0, x1, [x19, #I_CREATED_AT]
    bl SYM(out_quoted)
    ADDR x0, mg_ij_cby
    mov x1, #mg_ij_cby_len
    add x2, x19, #I_CREATED_BY
    bl mg_serde_opt_str
    MG_PUT mg_ij_uat
    ldp x0, x1, [x19, #I_UPDATED_AT]
    bl SYM(out_quoted)
    ADDR x0, mg_ij_clat
    mov x1, #mg_ij_clat_len
    add x2, x19, #I_CLOSED_AT
    bl mg_serde_opt_str
    ADDR x0, mg_ij_clrsn
    mov x1, #mg_ij_clrsn_len
    add x2, x19, #I_CLOSE_REASON
    bl mg_serde_opt_str
    ADDR x0, mg_ij_clses
    mov x1, #mg_ij_clses_len
    add x2, x19, #I_CLOSED_BY_SESSION
    bl mg_serde_opt_str
    // Optional close-policy bypass audit fields (if flags & 2)
    tst x20, #2
    b.eq 2f
    ldr x9, [x19, #MR_BYPASS]
    cbz x9, 2f
    mov x0, x19
    add x1, sp, #64
    bl mg_format_bypass_extra
    ldp x0, x1, [sp, #64]
    cbz x1, 2f
    bl SYM(out_bytes)
2:  ADDR x0, mg_ij_due
    mov x1, #mg_ij_due_len
    add x2, x19, #I_DUE_AT
    bl mg_serde_opt_str
    ADDR x0, mg_ij_defer
    mov x1, #mg_ij_defer_len
    add x2, x19, #I_DEFER_UNTIL
    bl mg_serde_opt_str
    ADDR x0, mg_ij_extref
    mov x1, #mg_ij_extref_len
    add x2, x19, #I_EXTERNAL_REF
    bl mg_serde_opt_str
    ADDR x0, mg_ij_ssys
    mov x1, #mg_ij_ssys_len
    add x2, x19, #I_SOURCE_SYSTEM
    bl mg_serde_opt_str
    ADDR x0, mg_ij_srepo
    mov x1, #mg_ij_srepo_len
    add x2, x19, #I_SOURCE_REPO
    bl mg_serde_opt_str
    tst x20, #1
    b.eq 3f
    ADDR x0, mg_ij_srp
    mov x1, #mg_ij_srp_len
    add x2, x19, #I_SOURCE_REPO_PATH
    bl mg_serde_opt_str
3:  ADDR x0, mg_ij_actx
    mov x1, #mg_ij_actx_len
    add x2, x19, #I_AGENT_CONTEXT
    bl mg_serde_opt_str
    ADDR x0, mg_ij_delat
    mov x1, #mg_ij_delat_len
    add x2, x19, #I_DELETED_AT
    bl mg_serde_opt_str
    ADDR x0, mg_ij_delby
    mov x1, #mg_ij_delby_len
    add x2, x19, #I_DELETED_BY
    bl mg_serde_opt_str
    ADDR x0, mg_ij_delrsn
    mov x1, #mg_ij_delrsn_len
    add x2, x19, #I_DELETE_REASON
    bl mg_serde_opt_str
    ADDR x0, mg_ij_otype
    mov x1, #mg_ij_otype_len
    add x2, x19, #I_ORIGINAL_TYPE
    bl mg_serde_opt_str
    MG_PUT mg_ij_clvl
    ldr x0, [x19, #I_COMPACTION]
    bl SYM(out_i64)
    ADDR x0, mg_ij_cmpat
    mov x1, #mg_ij_cmpat_len
    add x2, x19, #I_COMPACTED_AT
    bl mg_serde_opt_str
    ADDR x0, mg_ij_cmpcm
    mov x1, #mg_ij_cmpcm_len
    add x2, x19, #I_COMPACTED_AT_COMMIT
    bl mg_serde_opt_str
    ldr x9, [x19, #MR_ORIG_SIZE_SET]
    cbz x9, 4f
    MG_PUT mg_ij_osize
    ldr x0, [x19, #I_ORIGINAL_SIZE]
    bl SYM(out_i64)
4:  ADDR x0, mg_ij_sender
    mov x1, #mg_ij_sender_len
    add x2, x19, #I_SENDER
    bl mg_serde_opt_str
    ldr w21, [x19, #I_BITS]
    tst w21, #IB_WISP
    b.eq 41f
    MG_PUT mg_ij_eph
41: tst w21, #IB_PINNED
    b.eq 42f
    MG_PUT mg_ij_pin
42: tst w21, #IB_TEMPLATE
    b.eq 43f
    MG_PUT mg_ij_tmpl
43: // labels
    ldr w21, [x19, #I_NLABELS]
    cbz w21, 5f
    MG_PUT mg_ij_lbls
    ldr x22, [x19, #I_LABELS]
    mov x23, #0
44: cmp x23, x21
    b.hs 45f
    cbz x23, 441f
    MG_PUT_C ','
441: add x9, x22, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 44b
45: MG_PUT_C ']'

5:  // dependencies
    ldr w21, [x19, #I_NDEPS]
    cbz w21, 6f
    MG_PUT mg_ij_deps
    ldr x22, [x19, #I_DEPS]
    mov x23, #0
51: cmp x23, x21
    b.hs 55f
    cbz x23, 52f
    MG_PUT_C ','
52: mov x9, #DEP_SIZE
    madd x24, x23, x9, x22
    MG_PUT mg_ij_d_iid
    ldp x0, x1, [x24, #D_ISSUE_ID]
    bl SYM(out_quoted)
    MG_PUT mg_ij_d_dep
    ldp x0, x1, [x24, #D_TARGET]
    bl SYM(out_quoted)
    MG_PUT mg_ij_d_type
    ldp x0, x1, [x24, #D_TYPE]
    bl SYM(out_quoted)
    MG_PUT mg_ij_d_cat
    ldp x0, x1, [x24, #D_CREATED_AT]
    bl SYM(out_quoted)
    ADDR x0, mg_ij_d_cby
    mov x1, #mg_ij_d_cby_len
    add x2, x24, #D_CREATED_BY
    bl mg_serde_opt_str
    ADDR x0, mg_ij_d_meta
    mov x1, #mg_ij_d_meta_len
    add x2, x24, #D_METADATA
    bl mg_serde_opt_str
    ADDR x0, mg_ij_d_thr
    mov x1, #mg_ij_d_thr_len
    add x2, x24, #D_THREAD
    bl mg_serde_opt_str
    MG_PUT_C '}'
    add x23, x23, #1
    b 51b
55: MG_PUT_C ']'

6:  // comments
    ldr w21, [x19, #I_NCOMMENTS]
    cbz w21, 7f
    MG_PUT mg_ij_cmts
    ldr x22, [x19, #I_COMMENTS]
    mov x23, #0
61: cmp x23, x21
    b.hs 65f
    cbz x23, 62f
    MG_PUT_C ','
62: mov x9, #COMMENT_SIZE
    madd x24, x23, x9, x22
    MG_PUT mg_ij_c_id
    ldr x0, [x24, #C_GIVEN]
    bl SYM(out_i64)
    MG_PUT mg_ij_c_iid
    ldp x0, x1, [x24, #C_ISSUE_ID]
    bl SYM(out_quoted)
    MG_PUT mg_ij_c_auth
    ldp x0, x1, [x24, #C_AUTHOR]
    bl SYM(out_quoted)
    MG_PUT mg_ij_c_text
    ldp x0, x1, [x24, #C_TEXT]
    bl SYM(out_quoted)
    MG_PUT mg_ij_c_cat
    ldp x0, x1, [x24, #C_CREATED_AT]
    bl SYM(out_quoted)
    MG_PUT_C '}'
    add x23, x23, #1
    b 61b
65: MG_PUT_C ']'

7:  MG_PUT_C '}'
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// mg_add_dep_cmp(x0=const DEP *a, x1=const DEP *b): 7-tuple compare matching canonicalize_additive_issue
.p2align 2
mg_add_dep_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #D_ISSUE_ID
    add x1, x20, #D_ISSUE_ID
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_TARGET
    add x1, x20, #D_TARGET
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_TYPE
    add x1, x20, #D_TYPE
    bl mg_str_cmp
    cbnz x0, 9f
    ldr x0, [x19, #D_CREATED_SEC]
    ldr w1, [x19, #D_CREATED_NS]
    ldr x2, [x20, #D_CREATED_SEC]
    ldr w3, [x20, #D_CREATED_NS]
    bl mg_date_cmp
    cbnz x0, 9f
    add x0, x19, #D_CREATED_BY
    add x1, x20, #D_CREATED_BY
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_METADATA
    add x1, x20, #D_METADATA
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #D_THREAD
    add x1, x20, #D_THREAD
    bl mg_str_cmp
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_add_cmt_cmp(x0=const COMMENT *a, x1=const COMMENT *b): (issue_id, created_at, id, author, text)
.p2align 2
mg_add_cmt_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #C_ISSUE_ID
    add x1, x20, #C_ISSUE_ID
    bl mg_str_cmp
    cbnz x0, 9f
    ldr x0, [x19, #C_ORDER]
    ldr w1, [x19, #(C_ORDER + 8)]
    ldr x2, [x20, #C_ORDER]
    ldr w3, [x20, #(C_ORDER + 8)]
    bl mg_date_cmp
    cbnz x0, 9f
    ldr x9, [x19, #C_GIVEN]
    ldr x10, [x20, #C_GIVEN]
    cmp x9, x10
    b.lt 1f
    b.gt 2f
    add x0, x19, #C_AUTHOR
    add x1, x20, #C_AUTHOR
    bl mg_str_cmp
    cbnz x0, 9f
    add x0, x19, #C_TEXT
    add x1, x20, #C_TEXT
    bl mg_str_cmp
    b 9f
1:  mov x0, #-1
    b 9f
2:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_canonicalize_additive_rec(x0=M_REC *rec): matches canonicalize_additive_issue_for_storage
.p2align 2
mg_canonicalize_additive_rec:
    sub sp, sp, #(80 + DEP_SIZE + COMMENT_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    // Clear content_hash & bypass audit fields
    str xzr, [x19, #MR_CHASH]
    str xzr, [x19, #(MR_CHASH + 8)]
    str xzr, [x19, #MR_BYPASS]
    str xzr, [x19, #MR_BY_REASON]
    str xzr, [x19, #(MR_BY_REASON + 8)]
    str xzr, [x19, #MR_BY_GATES]
    str xzr, [x19, #(MR_BY_GATES + 8)]
    // Defaults: source_repo=".", compaction_level=0, original_size=0
    ldr x9, [x19, #I_SOURCE_REPO]
    cbnz x9, 1f
    ADDR x9, mg_s_dot
    mov x10, #1
    stp x9, x10, [x19, #I_SOURCE_REPO]
1:  ldr x9, [x19, #MR_ORIG_SIZE_SET]
    cbnz x9, 2f
    mov x9, #1
    str x9, [x19, #MR_ORIG_SIZE_SET]
    str xzr, [x19, #I_ORIGINAL_SIZE]
2:  // Sort labels
    ldr w1, [x19, #I_NLABELS]
    cmp w1, #2
    b.lo 3f
    ldr x0, [x19, #I_LABELS]
    bl mg_strs_sort
3:  // Fill dep defaults and sort deps
    ldr x20, [x19, #I_DEPS]
    ldr w21, [x19, #I_NDEPS]
    mov x22, #0
31: cmp x22, x21
    b.hs 34f
    mov x9, #DEP_SIZE
    madd x23, x22, x9, x20
    ldr x9, [x23, #D_CREATED_BY]
    cbnz x9, 311f
    ADDR x9, mg_s_import
    mov x10, #6
    stp x9, x10, [x23, #D_CREATED_BY]
311: ldr x9, [x23, #D_METADATA]
    cbnz x9, 312f
    ADDR x9, mg_s_empty_obj
    mov x10, #2
    stp x9, x10, [x23, #D_METADATA]
312: ldr x9, [x23, #D_THREAD]
    cbnz x9, 313f
    ADDR x9, mg_s_dot
    stp x9, xzr, [x23, #D_THREAD]
313: add x22, x22, #1
    b 31b
34: cmp w21, #2
    b.lo 4f
    mov x22, #1
35: cmp x22, x21
    b.hs 4f
    mov x23, x22
36: cbz x23, 38f
    sub x24, x23, #1
    mov x9, #DEP_SIZE
    madd x0, x24, x9, x20
    madd x1, x23, x9, x20
    bl mg_add_dep_cmp
    cmp x0, #0
    b.le 38f
    mov x9, #DEP_SIZE
    add x0, sp, #80
    madd x1, x24, x9, x20
    mov x2, #DEP_SIZE
    bl mg_memcpy
    mov x9, #DEP_SIZE
    madd x0, x24, x9, x20
    madd x1, x23, x9, x20
    mov x2, #DEP_SIZE
    bl mg_memcpy
    mov x9, #DEP_SIZE
    madd x0, x23, x9, x20
    add x1, sp, #80
    mov x2, #DEP_SIZE
    bl mg_memcpy
    mov x23, x24
    b 36b
38: add x22, x22, #1
    b 35b

4:  // Sort comments by (issue_id, created_at, id, author, text)
    ldr x20, [x19, #I_COMMENTS]
    ldr w21, [x19, #I_NCOMMENTS]
    cmp w21, #2
    b.lo 9f
    mov x22, #1
41: cmp x22, x21
    b.hs 9f
    mov x23, x22
42: cbz x23, 44f
    sub x24, x23, #1
    mov x9, #COMMENT_SIZE
    madd x0, x24, x9, x20
    madd x1, x23, x9, x20
    bl mg_add_cmt_cmp
    cmp x0, #0
    b.le 44f
    mov x9, #COMMENT_SIZE
    add x0, sp, #80
    madd x1, x24, x9, x20
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
    mov x9, #COMMENT_SIZE
    madd x0, x24, x9, x20
    madd x1, x23, x9, x20
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
    mov x9, #COMMENT_SIZE
    madd x0, x23, x9, x20
    add x1, sp, #80
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
    mov x23, x24
    b 42b
44: add x22, x22, #1
    b 41b

9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + DEP_SIZE + COMMENT_SIZE)
    ret

// mg_rawval_cmp(x0=const DB_VAL *a, x1=const DB_VAL *b) -> -1, 0, 1 (SQLite ORDER BY order)
.p2align 2
mg_rawval_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DV_TYPE]
    ldr x10, [x20, #DV_TYPE]
    cmp x9, x10
    b.lt 1f
    b.gt 2f
    cmp x9, #DB_VAL_NULL
    b.eq 0f
    cmp x9, #DB_VAL_INT
    b.eq 3f
    cmp x9, #DB_VAL_FLOAT
    b.eq 4f
    // TEXT or BLOB: byte-order compare
    add x0, x19, #DV_PTR
    add x1, x20, #DV_PTR
    bl mg_str_cmp
    b 9f
3:  ldr x9, [x19, #DV_INT]
    ldr x10, [x20, #DV_INT]
    cmp x9, x10
    b.lt 1f
    b.gt 2f
    b 0f
4:  // IEEE-754 double total order via sign-magnitude flip (no FP regs!)
    ldr x9, [x19, #DV_INT]
    ldr x10, [x20, #DV_INT]
    asr x11, x9, #63
    lsr x11, x11, #1
    eor x9, x9, x11
    asr x12, x10, #63
    lsr x12, x12, #1
    eor x10, x10, x12
    cmp x9, x10
    b.lt 1f
    b.gt 2f
0:  mov x0, #0
    b 9f
1:  mov x0, #-1
    b 9f
2:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_rawrow_cmp(x0=const DB_VAL *a, x1=const DB_VAL *b, x2=uint64_t ncols) -> -1, 0, 1
.p2align 2
mg_rawrow_cmp:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    mov x9, #DV_SIZE
    madd x0, x22, x9, x19
    madd x1, x22, x9, x20
    bl mg_rawval_cmp
    cbnz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_is_mutable_meta_key(x0=p, x1=n) -> 1 if key is in is_sync_merge_mutable_metadata_key, else 0
.p2align 2
mg_is_mutable_meta_key:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, mg_aw_mk_mp2
    mov x3, #mg_aw_mk_mp2_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_chash
    mov x3, #mg_mk_chash_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_mtime
    mov x3, #mg_mk_mtime_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_size
    mov x3, #mg_mk_size_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_fast
    mov x3, #mg_mk_fast_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_rhashes
    mov x3, #mg_mk_rhashes_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_aw_mk_rrv
    mov x3, #mg_aw_mk_rrv_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_aw_mk_unimp
    mov x3, #mg_aw_mk_unimp_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_last_exp
    mov x3, #mg_mk_last_exp_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_mk_nflush
    mov x3, #mg_mk_nflush_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, mg_aw_mk_purged
    mov x3, #mg_aw_mk_purged_len
    bl mg_str_eq
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// RAW_TBL_CTX (40 bytes): { uint64_t ncols; uint64_t flags; M_VEC rows (24); }
#define RT_NCOLS    0
#define RT_FLAGS    8
#define RT_ROWS     16
#define RT_SIZE     40

// mg_raw_row_cb(x0=const DB_ROW *, x1=RAW_TBL_CTX *) -> 0 or NOT_MINE
.p2align 2
mg_raw_row_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // DB_ROW *
    mov x20, x1                     // RAW_TBL_CTX *
    ldr x21, [x20, #RT_NCOLS]
    mov x9, #DV_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // DB_VAL[ncols]
    mov x0, x19
    mov x1, x22
    mov x2, x21
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // flags bit 0: col0_is_rowid (if col0 == NULL, fill from DR_ROWID)
    ldr x9, [x20, #RT_FLAGS]
    tst x9, #1
    b.eq 1f
    ldr x10, [x22, #DV_TYPE]
    cmp x10, #DB_VAL_NULL
    b.ne 1f
    mov x10, #DB_VAL_INT
    str x10, [x22, #DV_TYPE]
    ldr x10, [x19, #DR_ROWID]
    str x10, [x22, #DV_INT]
1:  // flags bit 1: filter_not_sqlite (skip if col1 TEXT starts with ci "sqlite" and len >= 7)
    ldr x9, [x20, #RT_FLAGS]
    tst x9, #2
    b.eq 2f
    ldr x10, [x22, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 2f
    ldr x10, [x22, #(DV_SIZE + DV_LEN)]
    cmp x10, #7
    b.lo 2f
    ldr x0, [x22, #(DV_SIZE + DV_PTR)]
    mov x1, #6
    ADDR x2, mg_aw_t_sqlite
    mov x3, #6
    bl mg_ascii_ieq
    cbnz x0, 8f
2:  // flags bit 4: stable_metadata_only (skip if col0 TEXT is mutable metadata key)
    ldr x9, [x20, #RT_FLAGS]
    tst x9, #16
    b.eq 3f
    ldr x10, [x22, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [x22, #DV_PTR]
    bl mg_is_mutable_meta_key
    cbnz x0, 8f
3:  // Duplicate TEXT / BLOB column payloads into arena (DB page buffers are transient!)
    mov x23, #0
31: cmp x23, x21
    b.hs 4f
    mov x9, #DV_SIZE
    madd x10, x23, x9, x22
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.eq 32f
    cmp x11, #DB_VAL_BLOB
    b.ne 33f
32: ldp x0, x1, [x10, #DV_PTR]
    add x2, x10, #DV_PTR
    bl mg_str_dup
33: add x23, x23, #1
    b 31b
4:  add x0, x20, #RT_ROWS
    mov x1, #8
    bl mg_vec_push
    str x22, [x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_emit_raw_val_json(x0=const DB_VAL *v, x1=uint64_t plain):
// Formats additive_sqlite_value_witness(v) as JSON string (or plain TEXT if plain != 0).
.p2align 2
mg_emit_raw_val_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR tmp
    mov x19, x0                     // DB_VAL *
    mov x20, x1                     // plain
    ldr x21, [x19, #DV_TYPE]
    cbz x20, 1f
    // plain mode (dirty_issues): emit TEXT directly via out_quoted
    ldp x0, x1, [x19, #DV_PTR]
    bl SYM(out_quoted)
    b 9f
1:  cmp x21, #DB_VAL_NULL
    b.ne 2f
    ADDR x0, mg_aw_pfx_null
    mov x1, #mg_aw_pfx_null_len
    bl SYM(out_quoted)
    b 9f
2:  // Build witness string into g_ctx via out_taken, then out_quoted!
    ADDR x22, SYM(g_ctx)
    ldr x20, [x22, #CTX_OUT_LEN]    // save mark
    cmp x21, #DB_VAL_INT
    b.ne 3f
    MG_PUT mg_aw_pfx_int
    ldr x0, [x19, #DV_INT]
    bl SYM(out_i64)
    b 7f
3:  cmp x21, #DB_VAL_FLOAT
    b.ne 4f
    MG_PUT mg_aw_pfx_real
    // Emit 16 lowercase hex digits of DV_INT (big-endian bit order)
    mov x0, #16
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x19, #DV_INT]
    ADDR x10, mg_hex_digits
    mov x11, #16
31: sub x11, x11, #1
    and x12, x9, #15
    ldrb w13, [x10, x12]
    strb w13, [x21, x11]
    lsr x9, x9, #4
    cbnz x11, 31b
    mov x0, x21
    mov x1, #16
    bl SYM(out_bytes)
    b 7f
4:  cmp x21, #DB_VAL_TEXT
    b.ne 5f
    MG_PUT mg_aw_pfx_text
    ldp x0, x1, [x19, #DV_PTR]
    bl SYM(out_bytes)
    b 7f
5:  // BLOB: "blob:" + lowercase hex
    MG_PUT mg_aw_pfx_blob
    ldp x21, x22, [x19, #DV_PTR]
    cbz x22, 7f
    lsl x0, x22, #1
    bl SYM(arena_alloc)
    mov x13, x0
    ADDR x10, mg_hex_digits
    mov x11, #0
51: cmp x11, x22
    b.hs 52f
    ldrb w12, [x21, x11]
    lsr w14, w12, #4
    ldrb w15, [x10, x14]
    lsl x16, x11, #1
    strb w15, [x13, x16]
    and w14, w12, #15
    ldrb w15, [x10, x14]
    add x16, x16, #1
    strb w15, [x13, x16]
    add x11, x11, #1
    b 51b
52: mov x0, x13
    lsl x1, x22, #1
    bl SYM(out_bytes)
7:  mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(out_quoted)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// mg_raw_table_witness_run(x0=DB *db, x1=uint32_t rootpage, x2=uint64_t ncols, x3=uint64_t flags, x4=RAW_WIT_OUT *out) -> 0 or NOT_MINE
// RAW_WIT_OUT (24 bytes): { uint64_t count; STR sha_hex; }
.p2align 2
mg_raw_table_witness_run:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..135]:  RAW_TBL_CTX (40)
    // [sp, #144..159]: STR json_tmp (16)
    mov x19, x0                     // db
    mov x20, x1                     // rootpage
    mov x21, x2                     // ncols
    mov x22, x3                     // flags
    mov x23, x4                     // out { count, sha STR }
    add x0, sp, #96
    mov x1, #RT_SIZE
    bl mg_memzero
    str x21, [sp, #(96 + RT_NCOLS)]
    str x22, [sp, #(96 + RT_FLAGS)]

    cbz w20, 1f
    mov x0, x19
    mov w1, w20
    ADDR x2, mg_raw_row_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 9f

1:  ldp x24, x25, [sp, #(96 + RT_ROWS + MV_P)] // ptrs, n
    str x25, [x23, #0]              // out->count = n
    // Sort rows (if n >= 2)
    cmp x25, #2
    b.lo 3f
    tst x22, #4
    mov x9, #1
    csel x26, x9, x21, ne           // sort_cols = (flags & 4) ? 1 : ncols
    mov x27, #1
21: cmp x27, x25
    b.hs 3f
    mov x28, x27
22: cbz x28, 24f
    sub x9, x28, #1
    ldr x0, [x24, x9, lsl #3]
    ldr x1, [x24, x28, lsl #3]
    mov x2, x26
    bl mg_rawrow_cmp
    cmp x0, #0
    b.le 24f
    sub x9, x28, #1
    ldr x10, [x24, x9, lsl #3]
    ldr x11, [x24, x28, lsl #3]
    str x11, [x24, x9, lsl #3]
    str x10, [x24, x28, lsl #3]
    mov x28, x9
    b 22b
24: add x27, x27, #1
    b 21b

3:  // Emit JSON array [[...], ...] into g_ctx, take, SHA-256 hex!
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]     // saved mark
    MG_PUT_C '['
    and x22, x22, #8                // plain = (flags & 8) != 0
    mov x27, #0
31: cmp x27, x25
    b.hs 35f
    cbz x27, 32f
    MG_PUT_C ','
32: MG_PUT_C '['
    ldr x28, [x24, x27, lsl #3]     // DB_VAL *row
    mov x20, #0                     // col idx
33: cmp x20, x21
    b.hs 34f
    cbz x20, 331f
    MG_PUT_C ','
331: mov x9, #DV_SIZE
    madd x0, x20, x9, x28
    mov x1, x22
    bl mg_emit_raw_val_json
    add x20, x20, #1
    b 33b
34: MG_PUT_C ']'
    add x27, x27, #1
    b 31b
35: MG_PUT_C ']'
    mov x0, x26
    add x1, sp, #144
    bl SYM(out_taken)
    ldp x0, x1, [sp, #144]
    add x2, x23, #8
    bl mg_wt_sha256_hex
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// mg_master_roots_cb(x0=const DB_ROW *, x1=uint32_t *roots[15]): finds rootpage of all 15 witnessed tables
// indices: 0=issues, 1=labels, 2=dependencies, 3=comments, 4=export_hashes, 5=events, 6=dirty_issues,
//          7=metadata, 8=blocked_issues_cache, 9=child_counters, 10=config, 11=close_metadata,
//          12=gate_results, 13=gate_result_history, 14=sqlite_sequence
.p2align 2
mg_master_roots_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120)
    mov x19, x1                     // uint32_t *roots
    add x1, sp, #48
    mov x2, #(5 * DV_SIZE)
    str x0, [sp, #176]
    mov x0, x1
    mov x1, x2
    bl mg_memzero
    ldr x0, [sp, #176]
    add x1, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, mg_aw_t_table
    mov x3, #mg_aw_t_table_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x22, [sp, #(48 + 3 * DV_SIZE + DV_INT)] // rootpage
    ldp x20, x21, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    // Match against the 15 table names
.macro MG_MATCH_ROOT sym, off
    mov x0, x20
    mov x1, x21
    ADDR x2, \sym
    mov x3, #\sym\()_len
    bl mg_str_eq
    cbz x0, 99f
    str w22, [x19, #\off]
    b 8f
99:
.endm
    MG_MATCH_ROOT mg_aw_tbl_issues, 0
    MG_MATCH_ROOT mg_aw_tbl_labels, 4
    MG_MATCH_ROOT mg_aw_tbl_deps,   8
    MG_MATCH_ROOT mg_aw_tbl_cmts,   12
    MG_MATCH_ROOT mg_aw_tbl_eh,     16
    MG_MATCH_ROOT mg_aw_tbl_ev,     20
    MG_MATCH_ROOT mg_aw_tbl_dirty,  24
    MG_MATCH_ROOT mg_aw_tbl_meta,   28
    MG_MATCH_ROOT mg_aw_tbl_bcache, 32
    MG_MATCH_ROOT mg_aw_tbl_ccnt,   36
    MG_MATCH_ROOT mg_aw_tbl_cfg,    40
    MG_MATCH_ROOT mg_aw_tbl_cmeta,  44
    MG_MATCH_ROOT mg_aw_tbl_gres,   48
    MG_MATCH_ROOT mg_aw_tbl_ghist,  52
    MG_MATCH_ROOT mg_aw_tbl_seq,    56
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// mg_ich_cb(x0=const DB_ROW *, x1=M_VEC * of M_KV { id, opt_content_hash }): collects col 0 & col 1 from issues
.p2align 2
mg_ich_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48)
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    mov x0, x19
    mov x1, #MKV_SIZE
    bl mg_vec_push
    mov x20, x0
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    add x2, x20, #MKV_K
    bl mg_str_dup
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x20, #MKV_V
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_aw_meta_cb(x0=const DB_ROW *, x1=STR *four[4]): extracts stored_jsonl_{content_hash,mtime,size}, needs_flush
.p2align 2
mg_aw_meta_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48)
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_LEN)]
    cbz x9, 8f                      // `br` reads an empty value as none
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_chash
    mov x3, #mg_mk_chash_len
    bl mg_str_eq
    cbz x0, 1f
    ldr x9, [x19, #0]
    cbnz x9, 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    mov x2, x19
    bl mg_str_dup
    b 8f
1:  ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_mtime
    mov x3, #mg_mk_mtime_len
    bl mg_str_eq
    cbz x0, 2f
    ldr x9, [x19, #16]
    cbnz x9, 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x19, #16
    bl mg_str_dup
    b 8f
2:  ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_size
    mov x3, #mg_mk_size_len
    bl mg_str_eq
    cbz x0, 3f
    ldr x9, [x19, #32]
    cbnz x9, 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x19, #32
    bl mg_str_dup
    b 8f
3:  ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, mg_mk_nflush
    mov x3, #mg_mk_nflush_len
    bl mg_str_eq
    cbz x0, 8f
    ldr x9, [x19, #48]
    cbnz x9, 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, x19, #48
    bl mg_str_dup
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// mg_capture_db_witness(x0=M_CTX *mc, x1=DB *db, x2=STR *json_out) -> 0 or NOT_MINE
// Captures exact AdditiveDatabaseWitness JSON into json_out.
.p2align 2
mg_capture_db_witness:
    sub sp, sp, #800
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]:  uint32_t roots[16] (64)
    // [sp, #160..183]: M_VEC all_issues (24)
    // [sp, #184..207]: M_VEC ich_vec (24)
    // [sp, #208..271]: STR meta4[4] (64): chash, mtime, size, needs_flush
    // [sp, #272..287]: STR sem_sha (16)
    // [sp, #288..303]: STR ich_sha (16)
    // [sp, #304..319]: STR tmp_json (16)
    // [sp, #320..343]: rel_counts { lbls, deps, cmts } (24)
    // [sp, #352..759]: RAW_WIT_OUT w[17] (17 * 24 = 408):
    //   0=issues, 1=labels, 2=deps, 3=cmts, 4=eh, 5=ev, 6=dirty, 7=meta, 8=stable_meta,
    //   9=bcache, 10=ccnt, 11=cfg, 12=cmeta, 13=gres, 14=ghist, 15=schema_cat, 16=seq
    mov x19, x0                     // mc
    mov x20, x1                     // db
    mov x21, x2                     // json_out
    add x0, sp, #96
    mov x1, #688
    bl mg_memzero

    // 1. Discover rootpages of all 15 tables from sqlite_master (page 1)
    mov x0, x20
    mov w1, #1
    ADDR x2, mg_master_roots_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, .Lcdw_nm

    // 2. Hydrate ALL DB issues (HC_EPH=0 -> includes ephemeral!), canonicalize for storage, compute semantic sha & rel counts
    mov x0, x19
    mov x1, x20
    add x2, sp, #160
    mov x3, #0
    bl mg_hydrate_db
    cbnz x0, .Lcdw_nm
    ldp x22, x23, [sp, #(160 + MV_P)] // ptrs, n
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    MG_PUT_C '{'
    mov x25, #0                     // rel_lbls
    mov x26, #0                     // rel_deps
    mov x27, #0                     // rel_cmts
    mov x28, #0                     // i
1:  cmp x28, x23
    b.hs 12f
    ldr x0, [x22, x28, lsl #3]
    bl mg_canonicalize_additive_rec
    ldr x10, [x22, x28, lsl #3]
    ldr w9, [x10, #I_NLABELS]
    add x25, x25, x9
    ldr w9, [x10, #I_NDEPS]
    add x26, x26, x9
    ldr w9, [x10, #I_NCOMMENTS]
    add x27, x27, x9
    cbz x28, 11f
    MG_PUT_C ','
11: ldr x10, [x22, x28, lsl #3]
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_quoted)
    MG_PUT_C ':'
    ldr x0, [x22, x28, lsl #3]
    mov x1, #1                      // include source_repo_path, exclude bypass
    bl mg_serde_issue_json
    add x28, x28, #1
    b 1b
12: MG_PUT_C '}'
    str x25, [sp, #320]
    str x26, [sp, #328]
    str x27, [sp, #336]
    mov x0, x24
    add x1, sp, #304
    bl SYM(out_taken)
    ldp x0, x1, [sp, #304]
    add x2, sp, #272
    bl mg_wt_sha256_hex

    // 3. Collect issue content_hashes (BTreeMap<String, Option<String>>) sorted by id
    ldr w1, [sp, #96]               // roots[0] = issues
    cbz w1, 21f
    mov x0, x20
    ADDR x2, mg_ich_cb
    add x3, sp, #184
    bl SYM(tree_walk)
    cbnz x0, .Lcdw_nm
21: ldp x22, x23, [sp, #(184 + MV_P)] // M_KV*, n
    cmp x23, #2
    b.lo 24f
    mov x24, #1
22: cmp x24, x23
    b.hs 24f
    mov x25, x24
23: cbz x25, 235f
    sub x26, x25, #1
    add x0, x22, x26, lsl #5
    add x1, x22, x25, lsl #5
    bl mg_str_cmp
    cmp x0, #0
    b.le 235f
    add x9, x22, x26, lsl #5
    add x10, x22, x25, lsl #5
    ldp x11, x12, [x9]
    ldp x13, x14, [x9, #16]
    ldp x15, x16, [x10]
    ldp x17, x0, [x10, #16]
    stp x15, x16, [x9]
    stp x17, x0, [x9, #16]
    stp x11, x12, [x10]
    stp x13, x14, [x10, #16]
    mov x25, x26
    b 23b
235: add x24, x24, #1
    b 22b
24: ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    MG_PUT_C '{'
    mov x25, #0
25: cmp x25, x23
    b.hs 26f
    cbz x25, 251f
    MG_PUT_C ','
251: add x9, x22, x25, lsl #5
    ldp x0, x1, [x9, #MKV_K]
    bl SYM(out_quoted)
    MG_PUT_C ':'
    add x9, x22, x25, lsl #5
    ldp x0, x1, [x9, #MKV_V]
    cbz x0, 252f
    bl SYM(out_quoted)
    b 253f
252: MG_PUT mg_s_null_lit
253: add x25, x25, #1
    b 25b
26: MG_PUT_C '}'
    mov x0, x24
    add x1, sp, #304
    bl SYM(out_taken)
    ldp x0, x1, [sp, #304]
    add x2, sp, #288
    bl mg_wt_sha256_hex

    // 4. Witness all 15 tables + stable_metadata + schema_catalog!
    add x25, sp, #352               // w[0]
.macro MG_WIT_TBL roff, ncols, flags, widx
    mov x0, x20
    ldr w1, [sp, #\roff]
    mov x2, #\ncols
    mov x3, #\flags
    add x4, x25, #(\widx * 24)
    bl mg_raw_table_witness_run
    cbnz x0, .Lcdw_nm
.endm
    MG_WIT_TBL 96,  39, 4,  0
    MG_WIT_TBL 100, 2,  0,  1
    MG_WIT_TBL 104, 7,  0,  2
    MG_WIT_TBL 108, 5,  1,  3
    MG_WIT_TBL 112, 3,  0,  4
    MG_WIT_TBL 116, 11, 1,  5
    MG_WIT_TBL 120, 2,  8,  6
    MG_WIT_TBL 124, 2,  0,  7
    MG_WIT_TBL 124, 2,  16, 8
    MG_WIT_TBL 128, 3,  0,  9
    MG_WIT_TBL 132, 2,  0,  10
    MG_WIT_TBL 136, 2,  0,  11
    MG_WIT_TBL 140, 8,  0,  12
    MG_WIT_TBL 144, 7,  0,  13
    MG_WIT_TBL 148, 11, 1,  14
    // w[15] = schema_catalog (sqlite_master page 1, 5 cols, filter_not_sqlite=2)
    mov x0, x20
    mov w1, #1
    mov x2, #5
    mov x3, #2
    add x4, x25, #(15 * 24)
    bl mg_raw_table_witness_run
    cbnz x0, .Lcdw_nm
    MG_WIT_TBL 152, 2,  0,  16

    // 5. Read the 4 optional metadata keys
    ldr w1, [sp, #124]
    cbz w1, 3f
    mov x0, x20
    ADDR x2, mg_aw_meta_cb
    add x3, sp, #208
    bl SYM(tree_walk)
    cbnz x0, .Lcdw_nm

3:  // 6. Emit exact AdditiveDatabaseWitness JSON!
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    MG_PUT mg_aw_db1
    ldr x0, [sp, #(160 + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db2
    ldp x0, x1, [x25, #(0 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db3
    ldp x0, x1, [sp, #272]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db4
    ldr x0, [sp, #(184 + MV_N)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db5
    ldp x0, x1, [sp, #288]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db6
    ldr x0, [sp, #320]
    bl SYM(out_u64)
    MG_PUT mg_aw_db6b
    ldr x0, [sp, #328]
    bl SYM(out_u64)
    MG_PUT mg_aw_db6c
    ldr x0, [sp, #336]
    bl SYM(out_u64)
    MG_PUT mg_aw_db7
    ldp x0, x1, [x25, #(1 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db8
    ldp x0, x1, [x25, #(2 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db9
    ldp x0, x1, [x25, #(3 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db10
    ldr x0, [x25, #(4 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db11
    ldp x0, x1, [x25, #(4 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db12
    ldr x0, [x25, #(5 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db13
    ldp x0, x1, [x25, #(5 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db14
    ldr x0, [x25, #(6 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db15
    ldp x0, x1, [x25, #(6 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db16
    ldr x0, [x25, #(7 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db17
    ldp x0, x1, [x25, #(7 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db18
    ldr x0, [x25, #(8 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(8 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db19
    ldr x0, [x25, #(9 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db20
    ldp x0, x1, [x25, #(9 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db21
    ldr x0, [x25, #(10 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db22
    ldp x0, x1, [x25, #(10 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db23
    ldr x0, [x25, #(11 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(11 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db24
    ldr x0, [x25, #(12 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(12 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db25
    ldr x0, [x25, #(13 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(13 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db26
    ldr x0, [x25, #(14 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(14 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db27
    ldr x0, [x25, #(15 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(15 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_db28
    ldr x0, [x25, #(16 * 24)]
    bl SYM(out_u64)
    MG_PUT mg_aw_db_psha
    ldp x0, x1, [x25, #(16 * 24 + 8)]
    bl SYM(out_quoted)
    MG_PUT_C '}'
    // Optional metadata fields
    ADDR x0, mg_aw_db29
    mov x1, #mg_aw_db29_len
    add x2, sp, #208
    bl mg_serde_opt_str
    ADDR x0, mg_aw_db30
    mov x1, #mg_aw_db30_len
    add x2, sp, #224
    bl mg_serde_opt_str
    ADDR x0, mg_aw_db31
    mov x1, #mg_aw_db31_len
    add x2, sp, #240
    bl mg_serde_opt_str
    ADDR x0, mg_aw_db32
    mov x1, #mg_aw_db32_len
    add x2, sp, #256
    bl mg_serde_opt_str
    MG_PUT_C '}'
    mov x0, x24
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #0
    b .Lcdw_ret
.Lcdw_nm:
    mov x0, #NOT_MINE
.Lcdw_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #800
    ret

// mg_mig_build_exact_plan_sha(x0=MG_CTX *mg) -> 0 or NOT_MINE
// In DB mode: builds exact beads_rust SourceRepoPathMigrationPlanDigest JSON & SHA-256 -> MG_PLAN_SHA.
// In --no-db mode: builds deterministic --no-db plan_sha256.
.p2align 2
mg_mig_build_exact_plan_sha:
    sub sp, sp, #(320 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   STR db_wit_json
    // [sp, #96..111]:  STR src_raw_sha
    // [sp, #112..127]: STR src_chash_hex
    // [sp, #128..143]: STR src_mtime_rfc
    // [sp, #144..175]: sha256[32]
    // [sp, #176..191]: STR tmp_json
    // [sp, #192..207]: STR kept_sha
    // [sp, #208..223]: DATE tmp
    // [sp, #224..247]: M_BUF nodb_buf
    // [sp, #256..271]: STR src_before_json
    // [sp, #272..287]: STR kept_wits_json
    // [sp, #320..]:    STAT_STRUCT
    mov x19, x0                     // mg
    ldr x20, [x19, #MG_MC]          // mc
    add x0, sp, #80
    mov x1, #224
    bl mg_memzero

    ldr x9, [x20, #MC_DB]
    cbz x9, .Lmbp_nodb

    // 1. Capture exact AdditiveDatabaseWitness JSON
    mov x0, x20
    mov x1, x9
    add x2, sp, #80
    bl mg_capture_db_witness
    cbnz x0, .Lmbp_nm

    // 2. Build source_before JSON & source_before_content_sha256
    ldr x9, [x20, #MC_HAS_JSONL]
    cbz x9, 21f
    ldp x0, x1, [x20, #MC_JSONL_RAW]
    add x2, sp, #96
    bl mg_wt_sha256_hex
    ldp x0, x1, [x20, #MC_JSONL_RAW]
    add x2, sp, #144
    bl SYM(jsonl_content_hash)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, sp, #144
    mov x1, x21
    bl SYM(hex32)
    strb wzr, [x21, #64]
    mov x9, #64
    stp x21, x9, [sp, #112]
    // fstat SU_JSONL for mtime, size, dev, ino
    ldr x0, [x20, #(MC_SETUP + SU_JSONL)]
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov w2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lmbp_nm
    mov x21, x0
    add x1, sp, #320
    bl SYM(sys_fstat)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    tbnz x22, #63, .Lmbp_nm
    ldr x9, [sp, #(320 + STAT_MTIME_OFF)]
    ldr x10, [sp, #(320 + STAT_MTIME_OFF + 8)]
    str x9, [sp, #208]
    str w10, [sp, #216]
    str wzr, [sp, #220]
    add x0, sp, #208
    add x1, sp, #128
    bl mg_fmt_rfc_plus
    // Emit {"Present":{"raw_sha256":...,"mtime":...,"size":...,"identity":{"Unix":{"device_id":...,"inode":...}}}}
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    MG_PUT mg_aw_pres1
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    MG_PUT mg_aw_pres2
    ldp x0, x1, [sp, #128]
    bl SYM(out_quoted)
    MG_PUT mg_aw_pres3
    ldr x0, [sp, #(320 + STAT_SIZE_OFF)]
    bl SYM(out_u64)
    MG_PUT mg_aw_pres4
#ifdef OS_MAC
    ldr w0, [sp, #320]
#else
    ldr x0, [sp, #320]
#endif
    bl SYM(out_u64)
    MG_PUT mg_aw_pres5
    ldr x0, [sp, #(320 + STAT_INO_OFF)]
    bl SYM(out_u64)
    MG_PUT mg_aw_pres6
    mov x0, x21
    add x1, sp, #256
    bl SYM(out_taken)
    b 3f
21: ADDR x9, mg_aw_missing
    mov x10, #mg_aw_missing_len
    stp x9, x10, [sp, #256]

3:  // 3. Build changed_issue_witnesses array JSON
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x22, x23, [x19, #(MG_CHANGED + MV_P)]
    mov x24, #0
31: cmp x24, x23
    b.hs 35f
    ldr x25, [x22, x24, lsl #3]     // M_REC *rec (already normalized with target_path)
    // Ensure content_hash computed (matching normalize_issue_source_repo_path)
    mov x0, x25
    add x1, x25, #MR_CHASH
    bl mg_content_hash
    // Compute payload_sha256 = sha256(["beads-rust.sync-merge-kept-issue.v1",{"content_hash":"...","issue":{...}}])
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    MG_PUT mg_aw_kept1
    ldr x0, [x25, #MR_CHASH]
    ldr x1, [x25, #(MR_CHASH + 8)]
    bl SYM(out_quoted)
    MG_PUT mg_aw_kept2
    mov x0, x25
    mov x1, #3                      // include source_repo_path + bypass
    bl mg_serde_issue_json
    MG_PUT mg_aw_kept3
    mov x0, x26
    add x1, sp, #176
    bl SYM(out_taken)
    ldp x0, x1, [sp, #176]
    add x2, sp, #192
    bl mg_wt_sha256_hex
    // Emit witness entry into outer array
    cbz x24, 32f
    MG_PUT_C ','
32: MG_PUT mg_aw_ki1
    ldp x0, x1, [x25, #I_ID]
    bl SYM(out_quoted)
    MG_PUT mg_aw_ki2
    ldp x0, x1, [sp, #192]
    bl SYM(out_quoted)
    MG_PUT_C '}'
    add x24, x24, #1
    b 31b
35: mov x0, x21
    add x1, sp, #272
    bl SYM(out_taken)

    // 4. Emit full SourceRepoPathMigrationPlanDigest JSON & SHA-256 -> MG_PLAN_SHA!
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    MG_PUT mg_aw_pd1
    ldp x0, x1, [x19, #MG_TARGET_PATH]
    bl SYM(out_quoted)
    MG_PUT mg_aw_pd2
    ldp x0, x1, [sp, #256]
    bl SYM(out_bytes)
    MG_PUT mg_aw_pd3
    ldp x0, x1, [sp, #112]
    cbz x0, 41f
    bl SYM(out_quoted)
    b 42f
41: MG_PUT mg_s_null_lit
42: MG_PUT mg_aw_pd4
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    MG_PUT mg_aw_pd5
    ldp x0, x1, [sp, #272]
    bl SYM(out_bytes)
    MG_PUT mg_aw_pd6
    ldr x0, [x19, #MG_SRC_RECS]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd7
    ldr x0, [x19, #MG_SRC_ONLY]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd8
    ldr x0, [x19, #MG_SRC_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd9
    ldr x0, [x19, #MG_DB_NEWER]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd10
    ldr x0, [x19, #MG_EQUAL]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd11
    ldr x0, [x19, #MG_TOMBS]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd12
    ldr x0, [x19, #MG_EPH_SKIP]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd13
    ldr x0, [x19, #MG_PATHS_NORM]
    bl SYM(out_u64)
    MG_PUT mg_aw_pd14
    ldr x0, [x19, #MG_JSONL_REWR]
    bl mg_rec_emit_bool
    MG_PUT_C '}'
    mov x0, x21
    add x1, sp, #176
    bl SYM(out_taken)
    ldp x0, x1, [sp, #176]
    add x2, x19, #MG_PLAN_SHA
    bl mg_wt_sha256_hex
    mov x0, #0
    b .Lmbp_ret

.Lmbp_nodb:
    add x25, sp, #224
    mov x0, x25
    ldp x1, x2, [x19, #MG_TARGET_SHA]
    bl mg_buf_append
    ldr x9, [x20, #MC_HAS_JSONL]
    cbz x9, 51f
    ldp x0, x1, [x20, #MC_JSONL_RAW]
    add x2, sp, #96
    bl mg_wt_sha256_hex
    mov x0, x25
    ldp x1, x2, [sp, #96]
    bl mg_buf_append
51: ldp x21, x22, [x19, #(MG_FINAL_BY_ID + MV_P)]
    mov x23, #0
52: cmp x23, x22
    b.hs 53f
    ldr x24, [x21, x23, lsl #3]
    mov x0, x25
    ldp x1, x2, [x24, #I_ID]
    bl mg_buf_sized
    mov x0, x25
    add x1, x24, #MR_SIG
    mov x2, #32
    bl mg_buf_append
    add x23, x23, #1
    b 52b
53: mov x0, x25
    ldr x1, [x19, #MG_PATHS_NORM]
    bl mg_buf_u64_le
    mov x0, x25
    ldr x1, [x19, #MG_JSONL_REWR]
    bl mg_buf_u64_le
    ldp x0, x1, [x25, #MB_P]
    add x2, x19, #MG_PLAN_SHA
    bl mg_wt_sha256_hex
    mov x0, #0
    b .Lmbp_ret

.Lmbp_nm:
    mov x0, #NOT_MINE
.Lmbp_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(320 + STAT_STRUCT)
    ret

// mg_run_migrate(x0=M_CTX *mc) -> exit status or NOT_MINE
.p2align 2
mg_run_migrate:
    sub sp, sp, #(256 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR tmp1
    // [sp, #112..127]: STR tmp2
    // [sp, #128..151]: ext_owners M_VEC of M_KV (24)
    // [sp, #152..175]: plan_buf M_BUF (24)
    // [sp, #176..191]: STR mtime_tmp
    // [sp, #192..207]: STR size_tmp
    // [sp, #208..223]: STR fast_tmp
    // [sp, #224..239]: STR fhash_tmp
    // [sp, #240..255]: POLICY * / scratch
    // [sp, #256..]:    STAT_STRUCT
    mov x19, x0                     // mc
    mov x9, #-1
    str x9, [x19, #MC_BASE_LOCK_FD]
    ADDR x9, mg_s_br
    mov x10, #2
    stp x9, x10, [x19, #MC_ACTOR]

    mov x0, #MG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // mg
    str x19, [x20, #MG_MC]
    ldr x9, [x19, #MC_OPTS]
    lsr x9, x9, #SO_B_APPLY
    and x9, x9, #1
    str x9, [x20, #MG_APPLY]
    add x0, sp, #96
    mov x1, #160
    bl mg_memzero

    // Read --expect-plan-sha256 if present
    ldr x0, [x19, #MC_LINE]
    mov w1, #OPT_EXPECT_PLAN_SHA256
    bl SYM(line_value)
    cbz x0, 1f
    mov x21, x0
    bl mg_c_len
    stp x21, x0, [x20, #MG_EXPECT_SHA]

1:  // Discover tracker via setup_open_base + policy_load
    add x0, x19, #MC_SETUP
    bl SYM(setup_open_said)
    cbnz x0, .Lmrg_ret
    add x0, x19, #MC_SETUP
    bl SYM(policy_sync)
    cbnz x0, .Lmrg_ret
    bl SYM(setup_no_db)
    cbz x0, 11f
    mov x9, #1
    str x9, [x19, #MC_NO_DB]
    add x0, x19, #MC_SETUP
    mov x1, #1
    bl SYM(setup_db_folder_error)
    cbnz x0, .Lmrg_ret
11: movz x9, #0x7530
    str x9, [x19, #MC_TIMEOUT_MS]
    add x0, x19, #MC_TIMEOUT_MS
    bl SYM(setup_lock_timeout)

    // Canonical target_path = parent of canonical SU_DIR, and target_path_sha256
    ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, .Lmrg_nm
    add x0, sp, #96
    add x1, x20, #MG_TARGET_PATH
    bl mg_mig_parent_of_dir
    ldp x0, x1, [x20, #MG_TARGET_PATH]
    add x2, x20, #MG_TARGET_SHA
    bl mg_wt_sha256_hex
    add x0, x19, #MC_SETUP
    add x1, x20, #MG_ABS_JSONL
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmrg_nm
    ldp x0, x1, [x19, #(MC_SETUP + SU_DIR)]
    ADDR x2, mg_suf_base
    bl mg_join_cstr
    mov x21, x0
    bl mg_c_len
    stp x21, x0, [x19, #MC_BASE_PATH]

    // Acquire locks: --no-db takes HOLD_JSONL ONLY; DB mode takes HOLD_ALL_WRITE!
    ldr x9, [x19, #MC_NO_DB]
    mov x1, #(HOLD_ALL_WRITE | HOLD_OPENERS_TRY)
    mov x10, #HOLD_JSONL
    cmp x9, #0
    csel x1, x10, x1, ne
    add x0, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lmrg_ret

    // Map issues.jsonl (optional: missing JSONL -> empty source!)
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, x19, #MC_JSONL_RAW
    bl SYM(file_map)
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, .Lmrg_io
    mov x9, #1
    str x9, [x19, #MC_HAS_JSONL]

2:  // Validate issues.jsonl: conflict markers, UTF-8, strict JSON per line!
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 3f
    ldr x9, [x19, #MC_NO_DB]
    cbz x9, 205f
    add x0, x19, #MC_JSONL_RAW      // `br` has imported the whole file by then
    add x1, x20, #MG_ABS_JSONL
    mov x2, #JE_CHECK
    bl SYM(error_jsonl)
    tbnz x0, #63, .Lmrg_nm
    cbnz x0, .Lmrg_ret
    add x0, x19, #MC_JSONL_RAW
    bl SYM(bars_read)
205:
    ldp x21, x22, [x19, #MC_JSONL_RAW]
    cbz x22, 3f
    mov x0, x21
    mov x1, x22
    bl mg_has_conflict_markers
    cbz x0, 21f
    add x0, x19, #MC_JSONL_RAW
    add x1, x20, #MG_ABS_JSONL
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmrg_ret

21: mov x0, #SG_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    add x0, x19, #MC_JSONL_RAW
    mov x1, x25
    mov x2, #JC_RECORDS
    bl SYM(jsonl_check)
    tbnz x0, #63, .Lmrg_nm
    cbz x0, 219f
    cmp x0, #1
    b.eq 211f
    add x0, x19, #MC_JSONL_RAW      // not UTF-8
    add x1, x20, #MG_ABS_JSONL
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmrg_ret
211: // "Cannot migrate source_repo_path: JSONL contains N invalid record(s): line L: WHY; line .." with ten at most
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    ldp x23, x24, [x25, #SG_REJECTED]
    MG_PUT mg_mg_err_inv1
    mov x0, x24
    bl SYM(out_u64)
    MG_PUT mg_mg_err_inv2
    cmp x24, #10
    mov x9, #10
    csel x24, x24, x9, lo
212: MG_PUT mg_mg_err_line
    ldr x0, [x23, #SGR_LINE]
    bl SYM(out_u64)
    MG_PUT mg_ra_err_col_sp
    ldp x0, x1, [x23, #SGR_ERROR]
    bl SYM(out_bytes)
    add x23, x23, #SGR_SIZE
    subs x24, x24, #1
    b.eq 213f
    MG_PUT mg_mg_err_semi
    b 212b
213: mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lmrg_ret

219: // Parse all lines of issues.jsonl -> MG_SRC_RAW_RECS
    add x23, x21, x22               // end
    mov x24, x21                    // cur
22: cmp x24, x23
    b.hs 3f
    mov x28, x24                    // line start
23: cmp x24, x23
    b.hs 24f
    ldrb w9, [x24]
    cmp w9, #10
    b.eq 235f
    add x24, x24, #1
    b 23b
235: mov x9, x24
    add x24, x24, #1
    b 245f
24: mov x9, x24
245: sub x10, x9, x28
    stp x28, x10, [sp, #96]
    add x0, sp, #96
    bl SYM(text_trim)
    ldp x0, x1, [sp, #96]
    cbz x1, 22b
    add x2, sp, #112
    bl mg_parse_merge_line
    cbnz x0, .Lmrg_nm
    add x0, x20, #MG_SRC_RAW_RECS
    mov x1, #8
    bl mg_vec_push
    ldr x9, [sp, #112]
    str x9, [x0]
    b 22b

3:  // Load DB (or hydrate left from normalized JSONL in --no-db, or bootstrap fresh DB if missing)
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, 34f
    ldr w9, [x19, #(MC_SETUP + SU_HAS_DB)]
    cbnz w9, 32f
    // `br` makes an empty one there, and leaves the import to the command: this one compares, and imports nothing before. It takes the new
    // one away again if the command fails: mg_mig_keep_fresh writes it
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    mov x0, x21
    bl SYM(newdb_fresh)
    cbnz x0, .Lmrg_nm
    mov x0, x21
    add x1, sp, #96
    bl SYM(newdb_serialize)
    cbnz x0, .Lmrg_nm
    str x21, [x20, #MG_FRESH]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x2, sp, #96
    bl SYM(db_open_image)
    cbnz x0, .Lmrg_nm
    b 33f
32: mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #MC_DB]
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    bl SYM(db_open)
    cbnz x0, .Lmrg_nm
    ldr x0, [x19, #MC_DB]
    add x1, x19, #MC_SETUP
    bl SYM(config_sure)
    cbnz x0, .Lmrg_nm
    add x0, x19, #MC_SETUP
    ldr x1, [x19, #MC_DB]
    bl SYM(write_ready)
    cbnz x0, .Lmrg_nm
    ldr x0, [x19, #MC_DB]
    add x1, x19, #MC_SETUP
    bl SYM(mend_look)
33: mov x0, x19
    ldr x1, [x19, #MC_DB]
    add x2, x19, #MC_LEFT
    add x3, x19, #MC_EPH_IDS
    bl mg_hydrate_db
    cbnz x0, .Lmrg_nm
    b 4f

34: // --no-db: left = cloned & normalized non-ephemeral MG_SRC_RAW_RECS
    ldr x21, [x20, #(MG_SRC_RAW_RECS + MV_P)]
    ldr x22, [x20, #(MG_SRC_RAW_RECS + MV_N)]
    mov x23, #0
35: cmp x23, x22
    b.hs 4f
    ldr x24, [x21, x23, lsl #3]
    ldr w9, [x24, #I_BITS]
    tst w9, #IB_WISP
    b.ne 36f
    ldp x0, x1, [x24, #I_ID]
    bl mg_has_wisp
    cbnz x0, 36f
    mov x0, x24
    bl mg_clone_rec
    mov x24, x0
    bl mg_normalize_for_nodb
    add x0, x19, #MC_LEFT
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
36: add x23, x23, #1
    b 35b

4:  // Build MG_FINAL_BY_ID = clone of MC_LEFT with source_repo_path normalized to target_path
    ldr x21, [x19, #(MC_LEFT + MV_P)]
    ldr x22, [x19, #((MC_LEFT + MV_P) + 8)]
    str x22, [x20, #MG_DB_RECS]
    mov x23, #0
41: cmp x23, x22
    b.hs 45f
    ldr x24, [x21, x23, lsl #3]
    mov x0, x24
    bl mg_compute_sig
    mov x0, x24
    bl mg_clone_rec
    mov x25, x0
    // Check if source_repo_path != target_path
    add x0, x25, #I_SOURCE_REPO_PATH
    add x1, x20, #MG_TARGET_PATH
    bl mg_str_eq_s
    cbnz x0, 42f
    add x0, x20, #MG_NORM_IDS
    mov x1, x25
    bl mg_strvec_add_uniq
42: ldp x9, x10, [x20, #MG_TARGET_PATH]
    stp x9, x10, [x25, #I_SOURCE_REPO_PATH]
    add x0, x20, #MG_FINAL_BY_ID
    mov x1, #8
    bl mg_vec_push
    str x25, [x0]
    add x23, x23, #1
    b 41b

45: // Merge MG_SRC_RAW_RECS into MG_FINAL_BY_ID (exact beads_rust rules!)
    ldr x21, [x20, #(MG_SRC_RAW_RECS + MV_P)]
    ldr x22, [x20, #(MG_SRC_RAW_RECS + MV_N)]
    str x22, [x20, #MG_SRC_RECS]
    mov x27, #0                     // source_carries_legacy_paths = 0
    mov x23, #0
46: cmp x23, x22
    b.hs 5f
    ldr x24, [x21, x23, lsl #3]
    // Skip ephemeral / -wisp-
    ldr w9, [x24, #I_BITS]
    tst w9, #IB_WISP
    b.ne 461f
    ldp x0, x1, [x24, #I_ID]
    bl mg_has_wisp
    cbz x0, 462f
461: ldr x9, [x20, #MG_EPH_SKIP]
    add x9, x9, #1
    str x9, [x20, #MG_EPH_SKIP]
    b 49f
462: mov x0, x24
    bl mg_clone_rec
    mov x24, x0
    bl mg_compute_sig
    ldr x28, [x24, #I_SOURCE_REPO_PATH] // carried_path = is_some()
    cbz x28, 463f
    mov x27, #1
    add x0, x24, #I_SOURCE_REPO_PATH
    add x1, x20, #MG_TARGET_PATH
    bl mg_str_eq_s
    cbnz x0, 463f
    add x0, x20, #MG_NORM_IDS
    mov x1, x24
    bl mg_strvec_add_uniq
463: ldp x9, x10, [x20, #MG_TARGET_PATH]
    stp x9, x10, [x24, #I_SOURCE_REPO_PATH]
    // Record in MG_NORM_SRC (replace slot if same id already seen)
    ldr x25, [x20, #(MG_NORM_SRC + MV_P)]
    ldr x26, [x20, #(MG_NORM_SRC + MV_N)]
    mov x28, #0
464: cmp x28, x26
    b.hs 4645f
    ldr x0, [x25, x28, lsl #3]
    mov x1, x24
    bl mg_str_eq_s
    cbnz x0, 4644f
    add x28, x28, #1
    b 464b
4644: str x24, [x25, x28, lsl #3]
    b 465f
4645: add x0, x20, #MG_NORM_SRC
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]

465: // Look up incoming.id in MG_FINAL_BY_ID
    add x0, x20, #MG_FINAL_BY_ID
    mov x1, x24
    bl mg_find_rec
    mov x25, x0                     // existing or 0
    cbnz x25, 47f
    // Source-only -> insert!
    ldr x9, [x20, #MG_SRC_ONLY]
    add x9, x9, #1
    str x9, [x20, #MG_SRC_ONLY]
    add x0, x20, #MG_FINAL_BY_ID
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
    b 49f

47: // Existing in DB: tombstone preserved!
    mov x0, x25
    bl mg_is_tombstone
    cbz x0, 471f
    ldr x9, [x20, #MG_TOMBS]
    add x9, x9, #1
    str x9, [x20, #MG_TOMBS]
    b 49f
471: ldr x0, [x24, #I_UPDATED_SEC]
    ldr w1, [x24, #I_UPDATED_NS]
    ldr x2, [x25, #I_UPDATED_SEC]
    ldr w3, [x25, #I_UPDATED_NS]
    bl mg_date_cmp
    cmp x0, #0
    b.gt 475f
    b.lt 474f
    // Equal timestamps: compare MR_SIG!
    add x0, x25, #MR_SIG
    add x1, x24, #MR_SIG
    mov x2, #32
    bl SYM(k_equal)
    cbnz x0, 473f
    // Divergent equal-timestamp payload -> SYNC_CONFLICT!
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_mg_err_div1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    MG_PUT mg_mg_err_div2
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_sync_conflict)
    b .Lmrg_ret
473: ldr x9, [x20, #MG_EQUAL]
    add x9, x9, #1
    str x9, [x20, #MG_EQUAL]
    b 49f
474: ldr x9, [x20, #MG_DB_NEWER]
    add x9, x9, #1
    str x9, [x20, #MG_DB_NEWER]
    b 49f
475: // Source newer -> replace existing in MG_FINAL_BY_ID!
    ldr x9, [x20, #MG_SRC_NEWER]
    add x9, x9, #1
    str x9, [x20, #MG_SRC_NEWER]
    // Find slot of x25 in MG_FINAL_BY_ID and replace pointer with x24
    ldr x9, [x20, #(MG_FINAL_BY_ID + MV_P)]
    ldr x10, [x20, #(MG_FINAL_BY_ID + MV_N)]
    mov x11, #0
476: cmp x11, x10
    b.hs 49f
    ldr x12, [x9, x11, lsl #3]
    cmp x12, x25
    b.ne 477f
    str x24, [x9, x11, lsl #3]
    b 49f
477: add x11, x11, #1
    b 476b

49: add x23, x23, #1
    b 46b

5:  // Sort MG_FINAL_BY_ID and check duplicate external_ref across final projection!
    add x0, x20, #MG_FINAL_BY_ID
    bl mg_sort_recs
    ldr x21, [x20, #(MG_FINAL_BY_ID + MV_P)]
    ldr x22, [x20, #(MG_FINAL_BY_ID + MV_N)]
    mov x23, #0
51: cmp x23, x22
    b.hs 55f
    ldr x24, [x21, x23, lsl #3]
    ldr x9, [x24, #(I_EXTERNAL_REF + 8)]
    cbz x9, 54f
    add x0, sp, #128                // ext_owners (M_KV: key=ext_ref, val=issue_id)
    add x1, x24, #I_EXTERNAL_REF
    bl mg_kv_find
    cbz x0, 53f
    mov x25, x0                     // existing owner M_KV*
    add x0, x25, #MKV_V
    mov x1, x24
    bl mg_str_eq_s
    cbnz x0, 54f
    // Duplicate external_ref -> SYNC_CONFLICT!
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_mg_err_dup1
    ldp x0, x1, [x24, #I_EXTERNAL_REF]
    bl SYM(out_quoted)
    MG_PUT mg_mg_err_dup2
    ldp x0, x1, [x25, #MKV_V]
    bl SYM(out_bytes)
    MG_PUT mg_mg_err_dup3
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_sync_conflict)
    b .Lmrg_ret
53: add x0, sp, #128
    mov x1, #MKV_SIZE
    bl mg_vec_push
    ldp x9, x10, [x24, #I_EXTERNAL_REF]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_V]
54: add x23, x23, #1
    b 51b

55: // Compute jsonl_rewrite_required, changed_kept, paths_normalized, no_op
    // jsonl_rewrite_required = source_carries_legacy_paths || norm_src.n != final.n || any final != norm_src[id]
    mov x26, x27                    // carry flag
    cbnz x26, 56f
    ldr x9, [x20, #(MG_NORM_SRC + MV_N)]
    cmp x9, x22
    b.ne 555f
    mov x23, #0
551: cmp x23, x22
    b.hs 56f
    ldr x24, [x21, x23, lsl #3]
    add x0, x20, #MG_NORM_SRC
    mov x1, x24
    bl mg_find_rec
    cbz x0, 555f
    add x0, x0, #MR_SIG
    add x1, x24, #MR_SIG
    mov x2, #32
    bl SYM(k_equal)
    cbz x0, 555f
    add x23, x23, #1
    b 551b
555: mov x26, #1
56: str x26, [x20, #MG_JSONL_REWR]

    // changed_kept = final issues where not in MC_LEFT, or sig differs, or source_repo_path differs
    mov x23, #0
57: cmp x23, x22
    b.hs 58f
    ldr x24, [x21, x23, lsl #3]
    add x0, x19, #MC_LEFT
    mov x1, x24
    bl mg_find_rec
    cbz x0, 575f
    mov x25, x0
    add x0, x25, #MR_SIG
    add x1, x24, #MR_SIG
    mov x2, #32
    bl SYM(k_equal)
    cbz x0, 575f
    add x0, x25, #I_SOURCE_REPO_PATH
    add x1, x24, #I_SOURCE_REPO_PATH
    bl mg_str_eq_s
    cbnz x0, 579f
575: add x0, x20, #MG_CHANGED
    mov x1, #8
    bl mg_vec_push
    str x24, [x0]
    add x0, x20, #MG_CHANGED_IDS
    mov x1, #16
    bl mg_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]
579: add x23, x23, #1
    b 57b

58: ldr x9, [x20, #(MG_NORM_IDS + MV_N)]
    str x9, [x20, #MG_PATHS_NORM]
    ldr x9, [x20, #(MG_CHANGED + MV_N)]
    ldr x10, [x20, #MG_JSONL_REWR]
    orr x9, x9, x10
    cmp x9, #0
    cset x9, eq
    str x9, [x20, #MG_NO_OP]

    // Build exact SourceRepoPathMigrationPlanDigest plan_sha256!
    mov x0, x20
    bl mg_mig_build_exact_plan_sha
    cbnz x0, .Lmrg_nm

6:  // If --apply: verify --expect-plan-sha256 matches plan_sha256, then apply (unless no_op)!
    ldr x9, [x20, #MG_APPLY]
    cbz x9, 7f
    add x0, x20, #MG_EXPECT_SHA
    add x1, x20, #MG_PLAN_SHA
    bl mg_str_eq_s
    cbnz x0, 65f
    ldr x9, [x19, #MC_HAS_JSONL]
    cbnz x9, 64f
    mov x0, x20                     // without an issues.jsonl there was nothing to recover from, and br leaves the new database where it is
    bl mg_mig_keep_fresh
    tbnz x0, #63, .Lmrg_io
64: // Plan token mismatch -> SYNC_CONFLICT!
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_mg_err_chg1
    ldp x0, x1, [x20, #MG_EXPECT_SHA]
    bl SYM(out_bytes)
    MG_PUT mg_mg_err_chg2
    ldp x0, x1, [x20, #MG_PLAN_SHA]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_sync_conflict)
    b .Lmrg_ret

65: ldr x9, [x20, #MG_NO_OP]
    cbnz x9, 7f
    mov x0, x20
    bl mg_mig_apply_mutation
    cbnz x0, .Lmrg_ret

7:  mov x0, x20
    bl mg_mig_keep_fresh
    tbnz x0, #63, .Lmrg_io
    mov x0, x19
    bl mg_release_locks
    ldr x9, [x19, #MC_IS_JSON]
    cbz x9, 71f
    mov x0, x20
    bl mg_mig_emit_json
    mov x0, #0
    b .Lmrg_done
71: ldr x9, [x19, #MC_IS_QUIET]
    cbnz x9, 72f
    ldr x9, [x20, #MG_APPLY]
    ldr x10, [x20, #MG_NO_OP]
    cmp x9, #0
    ccmp x10, #0, #0, ne
    b.ne 711f                       // a plan, or nothing to do
    mov x0, x19
    bl mg_bar
711: mov x0, x20
    bl mg_mig_emit_text
72: mov x0, #0
    b .Lmrg_done

.Lmrg_io:
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, .Lmrg_io_fb
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
    b .Lmrg_ret
.Lmrg_io_fb:
    ADDR x0, mg_err_perm
    mov x1, #mg_err_perm_len
    bl SYM(error_io)
    b .Lmrg_ret

.Lmrg_nm:
    mov x0, #NOT_MINE
.Lmrg_ret:
    mov x21, x0
    mov x0, x19
    bl mg_release_locks
    mov x0, x21
.Lmrg_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(256 + STAT_STRUCT)
    ret

// ============================================================================
// SECTION 10: sync --reconcile-additive (exact pre-flight, lock & error paths)
// ============================================================================

// mg_ra_emit_desc(x0=path_p, x1=path_n, x2=role_p, x3=role_n): emits "<role sha256=hex>"
.p2align 2
mg_ra_emit_desc:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR sha_hex
    mov x19, x2                     // role_p
    mov x20, x3                     // role_n
    add x2, sp, #32
    bl mg_wt_sha256_hex
    MG_PUT_C '<'
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    MG_PUT mg_ra_sha_mid
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    MG_PUT_C '>'
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// mg_is_below(p, n, const STR *folder) -> 1 if this path begins with the folder, else 0
//   x0 p  x1 n  x9, x10 folder
.p2align 2
mg_is_below:
    ldp x9, x10, [x2]
    cmp x1, x10
    b.ls 8f
    ldrb w11, [x0, x10]
    CMP_SEP w11
    b.ne 8f
1:  cbz x10, 7f
    sub x10, x10, #1
    ldrb w11, [x0, x10]
    ldrb w12, [x9, x10]
    cmp w11, w12
    b.eq 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// mg_ra_take_and_drop(x0=M_CTX *mc, x1=uint64_t hold_kind): if apply, takes lock then immediately releases
.p2align 2
mg_ra_take_and_drop:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, 9f
    mov x0, x19
    bl mg_release_locks
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// mg_run_rec_add(x0=M_CTX *mc) -> exit status or NOT_MINE (zero locks/writes before sure!)
.p2align 2
mg_run_rec_add:
    sub sp, sp, #(288 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR canon_dir
    // [sp, #112..127]: STR abs_db
    // [sp, #128..143]: STR abs_jsonl
    // [sp, #144..159]: STR tmp1
    // [sp, #160..175]: STR tmp2 (also parsed M_REC* at 160)
    // [sp, #176..199]: M_VEC seen_ids (24) of STR
    // [sp, #200..215]: STR msg_out
    // [sp, #216..223]: POLICY *
    // [sp, #224..231]: is_apply (0/1)
    // [sp, #240..255]: STR the database as its path is spelled
    // [sp, #288..]:    STAT_STRUCT
    mov x19, x0                     // mc
    mov x9, #-1
    str x9, [x19, #MC_BASE_LOCK_FD]
    add x0, sp, #96
    mov x1, #192
    bl mg_memzero
    ldr x9, [x19, #MC_OPTS]
    lsr x9, x9, #SO_B_APPLY
    and x9, x9, #1
    str x9, [sp, #224]

    // 1. Discover workspace (read-only, zero locks!)
    add x0, x19, #MC_SETUP
    bl SYM(setup_open_base)
    cbz x0, 1f
    bl SYM(setup_db_folder_gone)
    cbz x0, 32f
    ldr x9, [sp, #224]
    cbz x9, 31f
    add x0, x19, #MC_SETUP          // with --apply br has asked for its locks by now
    bl SYM(setup_open_fault)
    b .Lmra_ret
31: ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, .Lmra_nm
    add x0, sp, #96
    add x1, sp, #240
    bl SYM(setup_db_joined)
    cbz x0, .Lmra_nm
    b .Lmra_db_enoent
32: mov x0, #NOT_MINE
    cmn x0, #1
    b.ne .Lmra_ret
    mov x0, x19
    mov x1, #0
    bl mg_rec_setup_fallback
    cbnz x0, .Lmra_ret
1:  add x0, x19, #MC_SETUP
    bl SYM(policy_sync)
    cbnz x0, .Lmra_ret
    movz x9, #0x7530
    str x9, [x19, #MC_TIMEOUT_MS]
    add x0, x19, #MC_TIMEOUT_MS
    bl SYM(setup_lock_timeout)

    // Canonical paths: abs_db, abs_jsonl = canon_dir + "/issues.jsonl"
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .Lmra_nm
    ldr x0, [x19, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, .Lmra_nm
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #240]
    add x0, sp, #96
    add x1, sp, #240
    bl SYM(setup_db_joined)
    mov w0, #OPT_DB                 // br makes the path of --db whole, but not the name alone of a file that isn't there: that has no folder
    bl SYM(line_global)
    cbz x0, 14f
    mov x20, x0
    mov x9, x0
12: ldrb w10, [x9], #1
    CMP_SEP w10
    b.eq 14f
    cbnz w10, 12b
    add x1, sp, #288
    bl SYM(sys_stat)
    tbz x0, #63, 14f
    mov x0, x20
    bl mg_c_len
    stp x20, x0, [sp, #240]
14: add x0, x19, #MC_SETUP          // issues.jsonl, or what metadata.json calls it, or the file beside the database of --db
    add x1, sp, #128
    bl SYM(jsonl_full_path)
    cbz x0, 141f
    bl SYM(setup_jsonl_named)       // its folder isn't there
    cbz x0, .Lmra_nm
    ldp x9, x10, [x19, #(MC_SETUP + SU_JSONL)]
    stp x9, x10, [sp, #128]
141:
    // 2. Inspect beads.db via sys_statat (lstat; note: --reconcile-additive ignores --no-db!)
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_DB)]
    add x2, sp, #288
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq .Lmra_db_enoent
    tbnz x0, #63, .Lmra_nm
    add x9, sp, #288
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    mov w11, #MG_S_IFLNK
    cmp w10, w11
    b.eq .Lmra_db_syml
    mov w11, #MG_S_IFREG
    cmp w10, w11
    b.ne .Lmra_db_nonreg
    ldp x0, x1, [sp, #240]
    add x2, sp, #96
    bl mg_is_below
    cbz x0, 21f
    ldp x0, x1, [sp, #112]
    add x2, sp, #96
    bl mg_is_below
    cbz x0, .Lmra_db_out
21: add x0, x19, #MC_SETUP
    mov x1, #0
    bl SYM(file_db_unreadable)
    cbnz x0, .Lmra_db_shut
    add x0, x19, #MC_SETUP
    bl SYM(file_beside_shut)
    cbnz x0, .Lmra_db_shut
    // Empty file (size == 0) -> requires existing current-schema database!
    ldr x9, [sp, #(288 + STAT_SIZE_OFF)]
    cbz x9, .Lmra_db_schema
    // Try db_open read-only to confirm valid current schema
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    mov x1, x20
    bl SYM(db_open)
    cbz x0, 22f
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    add x1, sp, #96
    bl SYM(newdb_schema_version)
    cbnz x0, .Lmra_db_schema
    ldr w9, [sp, #96]
    cmp w9, #19                     // today's schema: something else is wrong with it, and br may read it
    b.eq .Lmra_nm
    b .Lmra_db_schema
22: ldr w9, [x20, #DB_ROOT_ISSUES]
    cbz w9, .Lmra_db_schema

    // 3. Inspect issues.jsonl via sys_statat (lstat)
    bl SYM(setup_jsonl_refused)
    cbnz x0, .Lmra_src_syml
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(MC_SETUP + SU_JSONL)]
    add x2, sp, #288
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq .Lmra_src_enoent
    tbnz x0, #63, .Lmra_nm
    add x9, sp, #288
    MG_LOAD_MODE w10, x9
    and w10, w10, #MG_S_IFMT
    mov w11, #MG_S_IFLNK
    cmp w10, w11
    b.eq 35f
    mov w11, #MG_S_IFREG
    cmp w10, w11
    b.ne .Lmra_src_syml
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq .Lmra_src_shut
    tbnz x0, #63, .Lmra_nm
    bl SYM(sys_close)
    b 4f
35: ldr x0, [x19, #(MC_SETUP + SU_JSONL)]     // a link that leads nowhere, but not out of the folder, passes br's look at the path
    add x1, sp, #288
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.ne .Lmra_src_syml
    ldr x9, [sp, #224]
    cbnz x9, .Lmra_nm
    mov x0, #1024
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x0
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    mov x2, #1024
    bl SYM(sys_readlink)
    tbnz x0, #63, .Lmra_nm
    cmp x0, #1024
    b.hs .Lmra_nm
36: cbz x0, .Lmra_src_enoent
    sub x0, x0, #1
    ldrb w9, [x20, x0]
    CMP_SEP w9
    b.ne 36b
    b .Lmra_nm

4:  // 4. Full AdditiveReconcilePlan & Apply (additive.S, fta-fyk.6.7)
    mov x0, x19                     // mc
    mov x1, x20                     // db
    add x2, sp, #96                 // &canon_dir
    add x3, sp, #112                // &abs_db
    add x4, sp, #128                // &abs_jsonl
    bl SYM(additive_run)
    b .Lmra_ret

.Lmra_db_enoent:
    ldr x9, [sp, #224]
    cbz x9, 51f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
51: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_insp
    ldp x0, x1, [sp, #240]
    ADDR x2, mg_ra_role_db
    mov x3, #mg_ra_role_db_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_enoent
    b .Lmra_emit_cfg

.Lmra_db_out:
    ldr x9, [sp, #224]
    cbz x9, 55f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
55: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_out1
    ldp x0, x1, [sp, #112]
    ADDR x2, mg_ra_role_db
    mov x3, #mg_ra_role_db_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_out2
    ldp x0, x1, [sp, #96]
    ADDR x2, mg_ra_role_ws
    mov x3, #mg_ra_role_ws_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_out3
    b .Lmra_emit_cfg

.Lmra_db_syml:
    ldr x9, [sp, #224]
    cbz x9, 52f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
52: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_syml_db
    ldp x0, x1, [sp, #240]
    ADDR x2, mg_ra_role_db
    mov x3, #mg_ra_role_db_len
    bl mg_ra_emit_desc
    b .Lmra_emit_cfg

.Lmra_db_nonreg:
    ldr x9, [sp, #224]
    cbz x9, 53f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
53: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_reg_db
    ldp x0, x1, [sp, #240]
    ADDR x2, mg_ra_role_db
    mov x3, #mg_ra_role_db_len
    bl mg_ra_emit_desc
    b .Lmra_emit_cfg

.Lmra_db_schema:
    ldr x9, [sp, #224]
    cbz x9, 54f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
54: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_schema
    ldp x0, x1, [sp, #112]
    ADDR x2, mg_ra_role_db
    mov x3, #mg_ra_role_db_len
    bl mg_ra_emit_desc
    b .Lmra_emit_cfg

.Lmra_src_syml:
    ldr x9, [sp, #224]
    cbz x9, 55f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
55: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_pol1
    bl SYM(setup_jsonl_refused)
    cbz x0, 551f
    bl SYM(setup_jsonl_named)
    ldp x9, x10, [x19, #(MC_SETUP + SU_JSONL)]  // of a file outside the tracker's folder `br` hashes the name as it is spelled,
    cbnz x0, 550f                               // but metadata.json's as a whole path
    ldrb w11, [x9]
    CMP_ABS x9, w11
    b.ne 551f
550: stp x9, x10, [sp, #128]
551: ldp x0, x1, [sp, #128]
    ADDR x2, mg_ra_role_src
    mov x3, #mg_ra_role_src_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_pol2
    b .Lmra_emit_cfg

.Lmra_db_shut:
    ldr x9, [sp, #224]
    cbnz x9, .Lmra_nm
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_opendb
    ldp x0, x1, [sp, #112]
    ADDR x2, mg_ra_role_dbf
    mov x3, #mg_ra_role_dbf_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_pol2
    b .Lmra_emit_cfg

.Lmra_src_shut:
    ldr x9, [sp, #224]
    cbnz x9, .Lmra_nm
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_opensrc
    ldp x0, x1, [sp, #128]
    ADDR x2, mg_ra_role_src
    mov x3, #mg_ra_role_src_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_eacces
    b .Lmra_emit_cfg

.Lmra_src_enoent:
    ldr x9, [sp, #224]
    cbz x9, 56f
    mov x0, x19
    mov x1, #HOLD_THREE
    bl mg_ra_take_and_drop
    cbnz x0, .Lmra_ret
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_open
    b 565f
56: ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    MG_PUT mg_ra_err_canon
565: bl SYM(setup_jsonl_named)
    cbz x0, 566f
    ldp x9, x10, [x19, #(MC_SETUP + SU_JSONL)]  // of a file that isn't there `br` hashes the name as it is spelled
    stp x9, x10, [sp, #128]
566: ldp x0, x1, [sp, #128]
    ADDR x2, mg_ra_role_src
    mov x3, #mg_ra_role_src_len
    bl mg_ra_emit_desc
    MG_PUT mg_ra_err_enoent
    b .Lmra_emit_cfg

.Lmra_emit_cfg:
    mov x0, x22
    add x1, sp, #200
    bl SYM(out_taken)
    ldp x0, x1, [sp, #200]
    bl SYM(error_config)
    b .Lmra_ret

.Lmra_nm:
    mov x0, #NOT_MINE
.Lmra_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(288 + STAT_STRUCT)
    ret

// ============================================================================
// ENTRYPOINT: int64_t cmd_sync_three(const LINE *line, uint64_t modes, uint64_t opts)
// ============================================================================
FN(cmd_sync_three)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: sys_clock scratch
    mov x20, x0                     // line
    mov x21, x1                     // modes
    mov x22, x2                     // opts

    mov x0, #MC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    str x20, [x19, #MC_LINE]
    str x21, [x19, #MC_MODES]
    str x22, [x19, #MC_OPTS]

    // Unpack common option flags
    lsr x9, x22, #SO_B_IS_JSON
    and x9, x9, #1
    str x9, [x19, #MC_IS_JSON]
    lsr x9, x22, #SO_B_IS_QUIET
    and x9, x9, #1
    str x9, [x19, #MC_IS_QUIET]
    lsr x9, x22, #SO_B_NO_COLOR
    and x9, x9, #1
    str x9, [x19, #MC_NO_COLOR]
    lsr x9, x22, #SO_B_NO_DB
    and x9, x9, #1
    str x9, [x19, #MC_NO_DB]
    lsr x9, x22, #SO_B_ENV_TOON
    and x9, x9, #1
    str x9, [x19, #MC_ENV_TOON]

    // Save orig CTX_FLAGS and clear F_TOON (sync NEVER converts output to TOON!)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    str x10, [x19, #MC_ORIG_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]

    // Initialize effective clock (g_ctx[CTX_NOW_SEC/NSEC], else sys_clock) & MC_NOW_RFC / MC_NOW_Z
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 1f
    add x0, sp, #48
    bl SYM(sys_clock)
    ldp x10, x11, [sp, #48]
1:  str x10, [x19, #MC_NOW]
    str w11, [x19, #(MC_NOW + 8)]
    str wzr, [x19, #(MC_NOW + 12)]
    add x0, x19, #MC_NOW
    add x1, x19, #MC_NOW_RFC
    bl mg_fmt_rfc_plus
    add x0, x19, #MC_NOW
    add x1, x19, #MC_NOW_Z
    bl mg_fmt_rfc_z

    // Dispatch by mode bit
    tbnz x21, #SM_B_MERGE, .Lcst_merge
    tbnz x21, #SM_B_RECONCILE, .Lcst_reconcile
    tbnz x21, #SM_B_WITNESS, .Lcst_witness
    tbnz x21, #SM_B_MIGRATE, .Lcst_migrate
    tbnz x21, #SM_B_REC_ADD, .Lcst_rec_add
    mov x0, #NOT_MINE
    b .Lcst_ret

.Lcst_merge:
    mov x0, x19
    bl mg_run_merge
    b .Lcst_ret

.Lcst_reconcile:
    mov x0, x19
    bl mg_run_reconcile
    cbnz x0, .Lcst_ret
    ldr x9, [x19, #MC_NO_DB]
    cbnz x9, .Lcst_ret
    add x0, x19, #MC_SETUP          // the lease's file stays, also after a plan
    bl SYM(file_lease_left)
    mov x0, #0
    b .Lcst_ret

.Lcst_witness:
    mov x0, x19
    bl mg_run_witness
    b .Lcst_ret

.Lcst_migrate:
    mov x0, x19
    bl mg_run_migrate
    b .Lcst_ret

.Lcst_rec_add:
    mov x0, x19
    bl mg_run_rec_add

.Lcst_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_sync_three)

// Clean forwarding exports for additive.S (reuses proven merge.S helpers with zero duplication)
FN(add_mg_hydrate_db)
    b mg_hydrate_db
END(add_mg_hydrate_db)
FN(add_mg_canonicalize_rec)
    b mg_canonicalize_additive_rec
END(add_mg_canonicalize_rec)
FN(add_mg_serde_issue_json)
    b mg_serde_issue_json
END(add_mg_serde_issue_json)
FN(add_mg_serde_opt_str)
    b mg_serde_opt_str
END(add_mg_serde_opt_str)
FN(add_mg_build_issue_vals)
    b mg_build_issue_vals
END(add_mg_build_issue_vals)
FN(add_mg_content_hash)
    b mg_content_hash
END(add_mg_content_hash)
FN(add_mg_wt_sha256_hex)
    b mg_wt_sha256_hex
END(add_mg_wt_sha256_hex)
FN(add_mg_fmt_rfc_plus)
    b mg_fmt_rfc_plus
END(add_mg_fmt_rfc_plus)
FN(add_mg_fmt_rfc_z)
    b mg_fmt_rfc_z
END(add_mg_fmt_rfc_z)
FN(add_mg_rawval_cmp)
    b mg_rawval_cmp
END(add_mg_rawval_cmp)
FN(add_mg_rawrow_cmp)
    b mg_rawrow_cmp
END(add_mg_rawrow_cmp)
FN(add_mg_raw_row_cb)
    b mg_raw_row_cb
END(add_mg_raw_row_cb)
FN(add_mg_emit_raw_val_json)
    b mg_emit_raw_val_json
END(add_mg_emit_raw_val_json)
FN(add_mg_raw_table_witness_run)
    b mg_raw_table_witness_run
END(add_mg_raw_table_witness_run)
FN(add_mg_master_roots_cb)
    b mg_master_roots_cb
END(add_mg_master_roots_cb)
FN(add_mg_capture_db_witness)
    b mg_capture_db_witness
END(add_mg_capture_db_witness)
FN(add_mg_compute_child_counters)
    b mg_compute_child_counters
END(add_mg_compute_child_counters)
FN(add_mg_rec_build_row_hashes)
    b mg_rec_build_row_hashes
END(add_mg_rec_build_row_hashes)
FN(add_mg_parse_merge_line)
    b mg_parse_merge_line
END(add_mg_parse_merge_line)
FN(add_mg_clone_rec)
    b mg_clone_rec
END(add_mg_clone_rec)
FN(add_mg_release_locks)
    b mg_release_locks
END(add_mg_release_locks)
FN(add_mg_ra_emit_desc)
    b mg_ra_emit_desc
END(add_mg_ra_emit_desc)
FN(add_mg_jsonl_lock_path)
    b mg_jsonl_lock_path
END(add_mg_jsonl_lock_path)
FN(add_mg_lock_file_ex)
    b mg_lock_file_ex
END(add_mg_lock_file_ex)
FN(add_mg_is_mutable_meta_key)
    b mg_is_mutable_meta_key
END(add_mg_is_mutable_meta_key)
FN(add_mg_str_cmp)
    b mg_str_cmp
END(add_mg_str_cmp)
FN(add_mg_str_eq)
    b mg_str_eq
END(add_mg_str_eq)
FN(add_mg_str_dup)
    b mg_str_dup
END(add_mg_str_dup)
FN(add_mg_strs_sort)
    b mg_strs_sort
END(add_mg_strs_sort)
FN(add_mg_vec_push)
    b mg_vec_push
END(add_mg_vec_push)
FN(add_mg_date_cmp)
    b mg_date_cmp
END(add_mg_date_cmp)

NOTE_STACK
