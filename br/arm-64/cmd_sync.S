// cmd_sync.S (arm64): `br sync` (--flush-only, --status, mode validation & refusals, --import-only hook).
// Rules: beads_rattle/docs/SPEC.md S15, S32, S42, S59, S82; core sync.rt, syncrest.rt, dbwrite.rt;
// shell syncrest.rt, importing.rt, dbwrite.rt, store/standing.rt, lib.rt, jsonlerr.rt.
// Zero caller-saved registers (x1..x17) live across cross-module bl calls.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "panel.h"

#define SY_S_IFMT        0170000
#define SY_S_IFIFO       0010000
#define SY_S_IFREG       0100000
#define SY_S_IFLNK       0120000

// Mode bits in SY_MODES
#define SM_B_FLUSH       0
#define SM_B_IMPORT      1
#define SM_B_MERGE       2
#define SM_B_RECONCILE   3
#define SM_B_REC_ADD     4
#define SM_B_MIGRATE     5
#define SM_B_STATUS      6
#define SM_B_WITNESS     7

// Option bits in SY_OPTS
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
#define SO_B_HAS_WCHUNK  15
#define SO_B_HAS_WPAR    16
#define SO_B_HAS_EPAR    17
#define SO_B_HAS_JSONL   18
#define SO_B_HAS_ORPHANS 19
#define SO_B_HAS_EPOL    20
#define SO_B_HAS_RSID    21
#define SO_B_HAS_EPSHA   22
#define SO_B_HAS_JLOCK   23
#define SO_B_IS_RICH     24

// Standing / metadata flag bits in ST_FLAGS
#define SF_B_NEEDS_FLUSH 0
#define SF_B_UNIMPORTED  1
#define SF_B_MERGE_PEND  2
#define SF_B_RECEIPTED   3
#define SF_B_BYPASS_META 4
#define SF_B_JSONL_NEWER 5
#define SF_B_DB_NEWER    6
#define SF_B_MARKED      7
#define SF_B_MISSING     8
#define SF_B_FOREIGN     9
#define SF_B_LONE        10
#define SF_B_TORN        11
#define SF_B_JOURNAL     12
#define SF_B_HELD        13
#define SF_B_HAS_COV     14
#define SF_B_EMPTY_DB    15
#define SF_B_FROM_DB     16
#define SF_B_DUP_META    17
#define SF_B_HAS_ROW_H   18
#define SF_B_REC_VER_1   19
#define SF_B_ISSUES_BAD  20
#define SF_B_IS_EMPTY_DB 21
#define SF_B_IS_AGED_DB  22

// SYNC_CTX struct (512 bytes, arena-allocated)
#define SY_LINE          0      // LINE (32)
#define SY_SETUP         32     // SETUP (128)
#define SY_HOLD          160    // HOLD (128)
#define SY_NOW           288    // DATE (16)
#define SY_NOW_RFC       304    // STR (16): YYYY-MM-DDTHH:MM:SS(.frac)+00:00
#define SY_MODES         320    // u64
#define SY_OPTS          328    // u64
#define SY_POLICY_RAW    336    // STR (16)
#define SY_POLICY_CANON  352    // STR (16)
#define SY_ORPHANS       368    // STR (16)
#define SY_EXPECT_SHA    384    // STR (16)
#define SY_WIT_CHUNK     400    // u64
#define SY_WIT_PAR       408    // u64
#define SY_EXP_PAR       416    // u64
#define SY_RETENTION     424    // u64
#define SY_OLD_JSONL     432    // STR (16)
#define SY_NEW_JSONL     448    // STR (16)
#define SY_DB            464    // DB *
#define SY_PAGER         472    // PAGER *
#define SY_SET           480    // SET *
#define SY_META          488    // SY_META_REC *
#define SY_RSID_PTR      496    // const char **
#define SY_RSID_CNT      504    // u64
#define SY_SIZE          512

// SY_META_REC struct (352 bytes, arena-allocated)
#define SM_DIRTY_CNT     0      // u64
#define SM_DIRTY_IDS     8      // STR *
#define SM_DIRTY_CAP     16     // u64
#define SM_ROWS_CNT      24     // u64
#define SM_OUTGOING_CNT  32     // u64
#define SM_LAST_EXPORT   40     // STR (16)
#define SM_LAST_IMPORT   56     // STR (16)
#define SM_STORED_HASH   72     // STR (16)
#define SM_ROW_HASHES    88     // STR (16)
#define SM_PURGED_RAW    104    // STR (16)
#define SM_OMITTED_RAW   120    // STR (16)
#define SM_FLAGS         136    // u64 (SF_B_*)
#define SM_JSONL_IDS     144    // u64
#define SM_EXP_ISSUES    152    // u64
#define SM_EXP_DEPS      160    // u64
#define SM_EXP_LABELS    168    // u64
#define SM_EXP_COMMENTS  176    // u64
#define SM_EXP_DIRTY     184    // u64
#define SM_EXP_ORDER     192    // uint32_t * (sorted indices into SET->issues)
#define SM_EXP_LINE_H    200    // STR * (64-hex sha256 per exported line)
#define SM_EXP_HASH_RAW  208    // uint8_t[32]
#define SM_EXP_HASH_HEX  240    // uint8_t[64]
#define SM_OBS_HASH_HEX  304    // uint8_t[64] (observed file_hash of old issues.jsonl)
#define SM_BYPASS_PTR    368    // SY_BYPASS_REC *
#define SM_BYPASS_CNT    376    // u64
#define SM_BYPASS_CAP    384    // u64
#define SM_MP_V1_CNT     392    // u64: count of sync_merge_pending_v1 rows
#define SM_MP_V2_CNT     400    // u64: count of sync_merge_pending_v2 rows
#define SM_MP_V1_VAL     408    // STR (16): first sync_merge_pending_v1 value
#define SM_MP_V2_VAL     424    // STR (16): first sync_merge_pending_v2 value
#define SM_EXP_SEEN      440    // u64: SM_EXP_ISSUES, and the tombstones that are too old for the file
#define SM_SIZE          448

// SY_BYPASS_REC (32 bytes): close_metadata bypassed_policy==1 entry
#define BY_ID            0      // STR (16)
#define BY_EXTRA         16     // STR (16)
#define BY_SIZE          32

// CHANGE struct offsets (matching api.h & tables.S)
#define CH_PAGER         0
#define CH_DB            8
#define CH_SETUP         16
#define CH_ACTOR         24
#define CH_NOW           40
#define CH_WISH          56
#define CH_SIZE          64

// Dynamic STR vector (24 bytes)
#define SV_P             0
#define SV_N             8
#define SV_CAP           16
#define SV_SIZE          24

// Raw comment accumulator entry (COMMENT_SIZE + 8 = 104, padded to 112)
#define RC_CMT           0
#define RC_IDX           96     // u64 issue index in SET
#define RC_SIZE          112

// Conflict marker entry (32 bytes)
#define CM_LINE          0      // u64
#define CM_KIND          8      // u64 (0=Start, 1=Separator, 2=End)
#define CM_BR_P          16     // const uint8_t *
#define CM_BR_N          24     // u64
#define CM_SIZE          32

// Load mode/size/mtime cleanly across macOS and Linux
.macro SY_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

RODATA
sy_env_rust_log:       .asciz "RUST_LOG="
sy_env_no_color:       .asciz "NO_COLOR="
sy_env_term:           .asciz "TERM="
sy_env_br_fmt:         .asciz "BR_OUTPUT_FORMAT="
sy_env_toon_fmt:       .asciz "TOON_DEFAULT_FORMAT="
sy_s_dumb:             .asciz "dumb"
sy_s_json:             .asciz "json"
sy_s_text:             .asciz "text"
sy_s_plain:            .asciz "plain"
sy_s_csv:              .asciz "csv"
sy_s_toon:             .asciz "toon"
sy_s_strict:           .asciz "strict"
sy_s_best_effort:      .asciz "best-effort"
sy_s_best_under:       .asciz "best_effort"
sy_s_best:             .asciz "best"
sy_s_partial:          .asciz "partial"
sy_s_req_core:         .asciz "required-core"
sy_s_req_under:        .asciz "required_core"
sy_s_core:             .asciz "core"
sy_s_true:             .ascii "true"
sy_s_false:            .ascii "false"
sy_s_one:              .ascii "1"
sy_s_wisp:             .ascii "-wisp-"
sy_s_tombstone:        .ascii "tombstone"
sy_s_sqlite_magic:     .ascii "SQLite format 3\0"
sy_s_plus00:           .ascii "+00:00"
sy_s_nl:               .byte 10
sy_s_sp:               .byte 32
sy_s_comma:            .byte ','
sy_s_colon:            .byte ':'
sy_s_lbrace:           .byte '{'
sy_s_rbrace:           .byte '}'

// Sidecar / lock file suffixes
sy_suf_wal:            .asciz "-wal"
sy_suf_shm:            .asciz "-shm"
sy_suf_journal:        .asciz "-journal"
sy_suf_wal_cert:       .asciz "-wal-cert"
sy_suf_wal_cert_head:  .asciz "-wal-cert-head"
sy_suf_mig_state:      .asciz ".fsqlite-migration-state"
sy_cert_magic:         .ascii "FSQLCERT\004\000"
sy_suf_beads_lock:     .ascii SEP_S ".beads.lock\0"
sy_suf_base_jsonl:     .ascii SEP_S "beads.base.jsonl\0"
sy_suf_manifest:       .ascii SEP_S ".manifest.json\0"
sy_suf_policy_yaml:    .ascii SEP_S "policy.yaml\0"
sy_suf_jlock_pfx:      .ascii SEP_S ".br-jsonl-write-\0"
sy_suf_olock_pfx:      .ascii SEP_S ".br-db-openers-\0"
sy_suf_lock_ext:       .asciz ".lock"
sy_auth_jsonl_v1:      .ascii "beads-rust-jsonl-write-authority-v1\0"
sy_auth_openers_v1:    .ascii "beads-rust-database-openers-v1\0"

// Metadata keys
TEXT_LIT sy_mk_last_exp,   "last_export_time"
TEXT_LIT sy_mk_last_imp,   "last_import_time"
TEXT_LIT sy_mk_nflush,     "needs_flush"
TEXT_LIT sy_mk_unimp,      "jsonl_unimported_source"
TEXT_LIT sy_mk_chash,      "jsonl_content_hash"
TEXT_LIT sy_mk_file_mtime, "jsonl_mtime"
TEXT_LIT sy_mk_file_size,  "jsonl_size"
TEXT_LIT sy_mk_file_fast,  "jsonl_fast_witness"
TEXT_LIT sy_mk_rhashes,    "jsonl_row_hashes"
TEXT_LIT sy_mk_rver,       "jsonl_row_receipt_version"
TEXT_LIT sy_mk_purged,     "purged_ids_pending_export"
TEXT_LIT sy_mk_omitted,    "import_omitted_ids"
TEXT_LIT sy_mk_mp1,        "sync_merge_pending_v1"
TEXT_LIT sy_mk_mp2,        "sync_merge_pending_v2"
TEXT_LIT sy_s_empty_obj,   "{}"
TEXT_LIT sy_base_err_u1,   "Refusing unsafe JSONL authority leaf <jsonl-authority sha256="
TEXT_LIT sy_base_err_u2,   ">: expected a regular file, not a symlink or special file"
TEXT_LIT sy_base_err_o1,   "Could not open pinned JSONL leaf <external-path sha256="
TEXT_LIT sy_base_err_o2,   ">: "
TEXT_LIT sy_t_cfg_error, "Configuration error: "
TEXT_LIT sy_t_anchor_a, "Failed to publish the merge anchor "
TEXT_LIT sy_t_anchor_b, " for the flushed JSONL; dirty/export metadata was retained so this flush can be retried"
TEXT_LIT sy_t_anchor_cfg, ": Configuration error: "
TEXT_LIT sy_t_anchor_io, ": I/O error: "
sy_ec_config: .asciz "CONFIG_ERROR"
sy_ec_io: .asciz "IO_ERROR"
sy_ec_conflict: .asciz "SYNC_CONFLICT"
sy_s_wrapper: .asciz "wrapper_context"
TEXT_LIT sy_base_err_perm, "Permission denied (os error 13)"
TEXT_LIT sy_ef_bom_1,      "Invalid JSON at line 1: expected value at line 1 column 1"
TEXT_LIT sy_pmu_j1,        "{\"level\":\"warning\",\"code\":\"sync_merge_pending_unknown\",\"message\":\"Read-only command is proceeding with automatic sync disabled because pending merge state could not be inspected\",\"inspection_error\":"
TEXT_LIT sy_pmu_j2,        ",\"remediation\":\"Run `br doctor --json` and restore read-only database-family access before mutating.\"}\n"
TEXT_LIT sy_pmu_t1,        "warning: could not prove that no sync merge is pending ("
TEXT_LIT sy_pmu_t2,        "). Read-only command will proceed with automatic sync disabled; do not mutate until `br doctor` succeeds.\n"
TEXT_LIT sy_pmu_s1,        "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT sy_pmu_s2,        "' does not have the current supported schema"
TEXT_LIT sy_pm_j1,         "{\"level\":\"warning\",\"code\":\"sync_merge_pending\",\"message\":\"Read-only command is proceeding with auto-import and auto-flush disabled because a sync merge is pending\",\"pending_sync_merge\":{\"condition\":"
TEXT_LIT sy_pm_j2,         ",\"metadata_key\":"
TEXT_LIT sy_pm_j3,         ",\"diagnostic\":"
TEXT_LIT sy_pm_j4,         "},\"remediation\":\"Run `br sync --merge` before any tracker mutation.\"}\n"
TEXT_LIT sy_pm_t1,         "warning: pending sync merge is "
TEXT_LIT sy_pm_t2,         " (phase=unknown, receipt=unvalidated): "
TEXT_LIT sy_pm_t3,         ". Read-only command will proceed with automatic sync disabled; run `br sync --merge` before mutating.\n"
TEXT_LIT sy_pm_c_malf,     "malformed"
TEXT_LIT sy_pm_c_leg,      "legacy"
TEXT_LIT sy_pm_k_both,     "sync_merge_pending_v1,sync_merge_pending_v2"
TEXT_LIT sy_pm_d_both1,    "Found both legacy ("
TEXT_LIT sy_pm_d_both2,    ") and current ("
TEXT_LIT sy_pm_d_both3,    ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT sy_pm_d_dupl1,    "Found "
TEXT_LIT sy_pm_d_dupl2,    " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT sy_pm_d_dupc2,    " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT sy_pm_d_empl,     "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT sy_pm_d_leg,      "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
TEXT_LIT sy_pm_d_empc,     "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT sy_pm_d_obj,      "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"
sy_role_jsonl_c:           .asciz "jsonl"
TEXT_LIT sy_by_pol,        ",\"bypassed_policy\":true"
TEXT_LIT sy_by_reason,     ",\"bypass_reason\":"
TEXT_LIT sy_by_gates,      ",\"policy_gates_fired\":"
TEXT_LIT sy_fk_due,        "due_at"
TEXT_LIT sy_fk_defer,      "defer_until"
TEXT_LIT sy_fk_extref,     "external_ref"
TEXT_LIT sy_fk_srcsys,     "source_system"
TEXT_LIT sy_fk_srcrepo,    "source_repo"
sy_suf_slash_jsonl:        .ascii SEP_S "issues.jsonl\0"
sy_suf_gate:               .asciz "-fsqlite-ns-gate"
sy_suf_use:                .asciz "-fsqlite-ns-use"

// Validation field names (C strings)
sy_f_skip_inv:         .asciz "skip_invalid_records"
sy_f_dry_run:          .asciz "dry_run"
sy_f_apply:            .asciz "apply"
sy_f_expect_sha:       .asciz "expect_plan_sha256"
sy_f_rec_add:          .asciz "reconcile_additive"
sy_f_rsid:             .asciz "resolve_source_ids"
sy_f_migrate:          .asciz "migrate_source_repo_path"
sy_f_mode:             .asciz "mode"
sy_f_force:            .asciz "force"
sy_f_rename_pfx:       .asciz "rename_prefix"
sy_f_orphans:          .asciz "orphans"
sy_f_wchunk:           .asciz "witness_chunk_lines"
sy_f_wpar:             .asciz "witness_parallelism"
sy_f_epar:             .asciz "export_parallelism"
sy_f_rebuild:          .asciz "rebuild"
sy_f_mres:             .asciz "merge-resolution"
sy_f_epol:             .asciz "error_policy"

// Exact validation messages (jsonlerr.rt:100-335)
TEXT_LIT sy_ev_skip_only,   "--skip-invalid-records can only be used with --import-only"
TEXT_LIT sy_ev_skip_comb,   "--skip-invalid-records is an additive recovery mode and cannot be combined with --force, --rebuild, or --rename-prefix"
TEXT_LIT sy_ev_dry_run,     "--dry-run can only be used with --reconcile, --reconcile-additive, or --migrate-source-repo-path"
TEXT_LIT sy_ev_apply,       "--apply can only be used with --reconcile-additive or --migrate-source-repo-path"
TEXT_LIT sy_ev_apply_sha,   "--apply requires --expect-plan-sha256 from the reviewed dry-run receipt"
TEXT_LIT sy_ev_sha_hex,     "--expect-plan-sha256 must be exactly 64 lowercase hexadecimal characters"
TEXT_LIT sy_ev_not_add,     " is not used by --reconcile-additive"
TEXT_LIT sy_ev_rsid,        "--resolve-source-id values must be unique, nonblank, and trimmed"
TEXT_LIT sy_ev_not_mig,     " is not used by --migrate-source-repo-path"
TEXT_LIT sy_ev_mode_gt1,    "Must specify exactly one of --flush-only, --import-only, --merge, --reconcile, --reconcile-additive, --migrate-source-repo-path, --status, or --witness"
TEXT_LIT sy_ev_mode_0,      "Must specify one of --flush-only, --import-only, --merge, --reconcile, --reconcile-additive, --migrate-source-repo-path, --status, or --witness"
TEXT_LIT sy_ev_rec_force,   "--force cannot be used with --reconcile; reconcile is always additive and guarded (use --import-only --force for a destructive import)"
TEXT_LIT sy_ev_rec_ren,     "--rename-prefix cannot be used with --reconcile; reconcile never rewrites issue ids"
TEXT_LIT sy_ev_rec_orph,    "--orphans cannot be used with --reconcile; reconcile only removes dangling dependency references from rows it just wrote"
TEXT_LIT sy_ev_wchunk,      "--witness-chunk-lines must be greater than zero"
TEXT_LIT sy_ev_wpar,        "--witness-parallelism must be greater than zero"
TEXT_LIT sy_ev_epar,        "--export-parallelism must be greater than zero"
TEXT_LIT sy_ev_rebuild,     "--rebuild can only be used with --import-only"
TEXT_LIT sy_ev_mres_only,   "--force-db and --force-jsonl can only be used with --merge"
TEXT_LIT sy_ev_mres_both,   "--force-db conflicts with --force-jsonl; choose one merge winner"
TEXT_LIT sy_ev_force_mres,  "--force conflicts with --force-db and --force-jsonl for --merge; choose one conflict resolution policy"
TEXT_LIT sy_ev_epol_pfx,    "Invalid error policy: "
TEXT_LIT sy_ev_epol_sfx,    ". Must be one of: strict, best-effort, partial, required-core"

// Flag names for irrelevant-flag messages
TEXT_LIT sy_fn_epar,        "--export-parallelism"
TEXT_LIT sy_fn_force,       "--force"
TEXT_LIT sy_fn_force_db,    "--force-db"
TEXT_LIT sy_fn_force_jsonl, "--force-jsonl"
TEXT_LIT sy_fn_manifest,    "--manifest"
TEXT_LIT sy_fn_epol,        "--error-policy"
TEXT_LIT sy_fn_orphans,     "--orphans"
TEXT_LIT sy_fn_rename,      "--rename-prefix"
TEXT_LIT sy_fn_rebuild,     "--rebuild"
TEXT_LIT sy_fn_wpar,        "--witness-parallelism"
TEXT_LIT sy_fn_skip_inv,    "--skip-invalid-records"
TEXT_LIT sy_fn_rsid,        "--resolve-source-id"

// Flush error texts (exact match to jsonlerr.rt)
TEXT_LIT sy_ef_empty_a,     "Refusing to export empty database over non-empty JSONL file.\nDatabase has 0 issues, JSONL has "
TEXT_LIT sy_ef_empty_b,     " issues.\nThis would result in data loss!\nHint: Use --force to override this safety check."
TEXT_LIT sy_ef_stale_a,     "Refusing to export stale database that would lose issues.\nDatabase has "
TEXT_LIT sy_ef_stale_b,     " issues, JSONL has "
TEXT_LIT sy_ef_stale_c,     " unique issues.\nExport would lose "
TEXT_LIT sy_ef_stale_d,     " issue(s): "
TEXT_LIT sy_ef_stale_more,  " ... and "
TEXT_LIT sy_ef_stale_more2, " more"
TEXT_LIT sy_ef_stale_e,     "\nHint: Run import first, or use --force to override."
TEXT_LIT sy_ef_coll_a,      "Refusing to export stale database: JSONL contains issues absent from the database: "
TEXT_LIT sy_ef_coll_b,      ". Run `br sync --merge` first"
TEXT_LIT sy_ef_changed,     "Refusing to export stale database: JSONL changed since the last import/export. Run `br sync --merge` to reconcile local and peer changes, or use `--force` to intentionally replace JSONL"
TEXT_LIT sy_ef_unimp,       "JSONL contains changes that have not been imported; refusing full export. Run `br sync --merge` to preserve local and peer changes"
TEXT_LIT sy_ef_noop_m1,     "Refusing a no-op flush because the JSONL changed since its last certified sync (stored hash "
TEXT_LIT sy_ef_noop_m2,     ", observed hash "
TEXT_LIT sy_ef_noop_m3,     "). The merge anchor was not changed.\nInspect/reconcile with `br sync --merge`, accept the JSONL intentionally with `br sync --import-only --force`, or replace it from the database with `br sync --flush-only --force`."
TEXT_LIT sy_ef_noop_miss,   "Cannot certify a no-op flush because the stored JSONL content hash is missing. The merge anchor was not changed.\nInspect/reconcile with `br sync --merge`, accept the JSONL intentionally with `br sync --import-only --force`, or replace it from the database with `br sync --flush-only --force`."
TEXT_LIT sy_ef_omitted_bad, "Cannot verify imported JSONL omissions: invalid metadata"
TEXT_LIT sy_ef_omitted_rep, "Full export would republish rows omitted by the imported JSONL. Run `br sync --merge` to reconcile branch-local issues and peer purges"
TEXT_LIT sy_ef_man_reg_a,   "Path '"
TEXT_LIT sy_ef_man_reg_b,   "' must be a regular file"
TEXT_LIT sy_ef_cmark_a,     "Merge conflict markers detected in "
TEXT_LIT sy_ef_cmark_b,     ".\n"
TEXT_LIT sy_ef_cmark_c,     "Resolve conflicts before importing."
TEXT_LIT sy_ef_utf8_io,     "stream did not contain valid UTF-8"
TEXT_LIT sy_ef_ret_a,       "Cannot apply retention during a clean flush: JSONL issue '"
TEXT_LIT sy_ef_ret_b,       "' differs from the database; reconcile with `br sync --merge` before exporting"
TEXT_LIT sy_ef_dup_a,       "Duplicate issue id '"
TEXT_LIT sy_ef_dup_b,       "' in "
TEXT_LIT sy_ef_dup_c,       " at line "
TEXT_LIT sy_ef_ij_a,        "Invalid JSON at line "
TEXT_LIT sy_ef_ij_int1,     ": invalid type: integer `"
TEXT_LIT sy_bad_utf8, "stream did not contain valid UTF-8"
TEXT_LIT sy_ef_ij_int2,     "`, expected struct PartialId at line 1 column "
TEXT_LIT sy_ef_ij_tc,       ": trailing characters at line 1 column "
TEXT_LIT sy_ef_ij_tk,       ": trailing comma at line 1 column "
TEXT_LIT sy_ef_ij_ev,       ": expected value at line 1 column "
TEXT_LIT sy_tbl_exphash,    "export_hashes"
TEXT_LIT sy_idx_exphash,    "sqlite_autoindex_export_hashes_1"
TEXT_LIT sy_mk_start,       " Start ("
TEXT_LIT sy_mk_sep,         " Separator\n"
TEXT_LIT sy_mk_end,         " End ("
TEXT_LIT sy_mk_close,       ")\n"
TEXT_LIT sy_c_comma_sp,     ", "

// Flush output fragments
TEXT_LIT sy_left_msg, "flush JSONL export finalization committed, but database authority changed before it could be witnessed; reconcile committed state before retrying: Sync conflict: Full-export finalization left dirty rows after exact reconciliation"
TEXT_LIT sy_left_hint, "Do not retry automatically. Reconcile the committed database state and authority first."
TEXT_LIT sy_left_ctx, "{\"operation\":\"flush JSONL export finalization\",\"primary_commit_state\":\"committed_unwitnessed\",\"primary_committed\":true,\"primary_witnessed\":false,\"retryable\":false,\"requires_reconciliation\":true,\"source_context\":{\"message\":\"Full-export finalization left dirty rows after exact reconciliation\"}}"
TEXT_LIT sy_fo_noop_txt,    "Nothing to export (no dirty issues)\n"
TEXT_LIT sy_fo_noop_j1,     "{\"exported_issues\":0,\"exported_dependencies\":0,\"exported_labels\":0,\"exported_comments\":0,\"content_hash\":\"\",\"cleared_dirty\":0,\"policy\":"
TEXT_LIT sy_fo_noop_j2,     ",\"success_rate\":1.0,\"errors\":[]}\n"
TEXT_LIT sy_fo_j_a,         "{\"exported_issues\":"
TEXT_LIT sy_fo_j_b,         ",\"exported_dependencies\":"
TEXT_LIT sy_fo_j_c,         ",\"exported_labels\":"
TEXT_LIT sy_fo_j_d,         ",\"exported_comments\":"
TEXT_LIT sy_fo_j_e,         ",\"content_hash\":"
TEXT_LIT sy_fo_j_f,         ",\"cleared_dirty\":"
TEXT_LIT sy_fo_j_g,         ",\"policy\":"
TEXT_LIT sy_fo_j_h,         ",\"success_rate\":1.0,\"errors\":[]"
TEXT_LIT sy_fo_j_mp,        ",\"manifest_path\":"
TEXT_LIT sy_fo_j_end,       "}\n"
#ifdef OS_WIN
TEXT_LIT sy_fo_j_plain,     ",\"publication_atomicity\":\"replace-under-authority\""
sy_fo_t_plain: .ascii "Publication downgraded to replace-under-authority: this filesystem does not support "
    .ascii "flagged rename, so the JSONL was installed with a witness-checked plain rename under the write lock\n"
.set sy_fo_t_plain_len, . - sy_fo_t_plain
TEXT_LIT sy_rf_plain,       "Publication   "
TEXT_LIT sy_rf_plain_how,   "replace-under-authority (filesystem lacks flagged rename)"
#endif
TEXT_LIT sy_fo_t_pol,       "Export completed with policy: "
TEXT_LIT sy_fo_t_head,      "Exported:\n  "
TEXT_LIT sy_fo_t_nl2,       "\n  "
TEXT_LIT sy_fo_t_iss1,      " issue"
TEXT_LIT sy_fo_t_issN,      " issues"
TEXT_LIT sy_fo_t_dep1,      " dependency"
TEXT_LIT sy_fo_t_depN,      " dependencies"
TEXT_LIT sy_fo_t_lbl1,      " label"
TEXT_LIT sy_fo_t_lblN,      " labels"
TEXT_LIT sy_fo_t_cmt1,      " comment"
TEXT_LIT sy_fo_t_cmtN,      " comments"
TEXT_LIT sy_fo_t_clr,       "Cleared dirty flag for "
TEXT_LIT sy_fo_t_man,       "Wrote manifest to "

// Manifest JSON fragments
TEXT_LIT sy_mj_a,           "{\n  \"export_time\": "
TEXT_LIT sy_mj_b,           ",\n  \"issues_count\": "
TEXT_LIT sy_mj_c,           ",\n  \"content_hash\": "
TEXT_LIT sy_mj_d,           ",\n  \"exported_ids\": "
TEXT_LIT sy_mj_e,           ",\n  \"policy\": "
TEXT_LIT sy_mj_f,           ",\n  \"errors\": []\n}"
TEXT_LIT sy_mj_arr_first,   "[\n    "
TEXT_LIT sy_mj_arr_next,    ",\n    "
TEXT_LIT sy_mj_arr_end,     "\n  ]"
TEXT_LIT sy_mj_arr_empty,   "[]"

// Status JSON fragments (exact match to sync.rt::status_json)
TEXT_LIT sy_sj_a,           "{\n  \"dirty_count\": "
TEXT_LIT sy_sj_nl,          ",\n"
TEXT_LIT sy_sj_ind2,        "  "
TEXT_LIT sy_sj_colsp,       ": "
TEXT_LIT sy_sj_jexists,     "  \"jsonl_exists\": "
TEXT_LIT sy_sj_jnewer,      ",\n  \"jsonl_newer\": "
TEXT_LIT sy_sj_dbnewer,     ",\n  \"db_newer\": "
TEXT_LIT sy_sj_whealth,     ",\n  \"workspace_health\": "
TEXT_LIT sy_sj_audit1,      ",\n  \"reliability_audit\": {\n    \"source\": \"sync.status\",\n    \"health\": "
TEXT_LIT sy_sj_audit2,      ",\n    \"anomaly_count\": "
TEXT_LIT sy_sj_audit3,      ",\n    \"anomalies\": "
TEXT_LIT sy_sj_audit4,      "\n  },\n"
TEXT_LIT sy_sj_cov1,        "  \"coverage\": {\n    \"db_exportable_issues\": "
TEXT_LIT sy_sj_cov2,        ",\n    \"jsonl_unique_ids\": "
TEXT_LIT sy_sj_cov3,        "\n  },\n"
TEXT_LIT sy_sj_cdrift,      "  \"coverage_drift\": "
TEXT_LIT sy_sj_git,         ",\n  \"git_export\": {\n    \"available\": false,\n    \"reason\": \"not_probed\",\n    \"diagnostic_command\": \"br vcs-status --json\"\n  }\n}\n"
TEXT_LIT sy_sj_flaw_first,  "[\n      {\n        \"code\": "
TEXT_LIT sy_sj_flaw_next,   ",\n      {\n        \"code\": "
TEXT_LIT sy_sj_flaw_sev,    ",\n        \"severity\": "
TEXT_LIT sy_sj_flaw_msg,    ",\n        \"message\": "
TEXT_LIT sy_sj_flaw_end,    "\n      }"
TEXT_LIT sy_sj_flaw_close,  "\n    ]"

// Health & anomaly strings
TEXT_LIT sy_h_unsafe,       "unsafe"
TEXT_LIT sy_h_recov,        "recoverable"
TEXT_LIT sy_h_degr,         "degraded"
TEXT_LIT sy_h_healthy,      "healthy"
TEXT_LIT sy_an_c_miss,      "database_missing"
TEXT_LIT sy_an_m_miss,      "database file missing"
TEXT_LIT sy_an_c_for,       "database_not_sqlite"
TEXT_LIT sy_an_m_for,       "database file is not SQLite"
TEXT_LIT sy_an_c_lone,      "sidecar_mismatch"
TEXT_LIT sy_an_m_lone,      "sidecar mismatch (WAL=false, SHM=true)"
TEXT_LIT sy_an_c_torn,      "truncated_wal"
TEXT_LIT sy_an_m_torn,      "truncated WAL sidecar (<32 bytes)"
TEXT_LIT sy_an_c_mark,      "jsonl_conflict_markers"
TEXT_LIT sy_an_m_mark,      "JSONL contains merge conflict markers"
TEXT_LIT sy_an_c_jour,      "journal_sidecar_present"
TEXT_LIT sy_an_m_jour,      "journal sidecar present (incomplete transaction)"
TEXT_LIT sy_an_c_held,      "orphaned_lock_file"
TEXT_LIT sy_an_m_held,      "orphaned lock file (.beads.lock) present"
TEXT_LIT sy_an_c_jnew,      "jsonl_newer"
TEXT_LIT sy_an_m_jnew,      "JSONL has newer data than database"
TEXT_LIT sy_an_c_dnew,      "db_newer"
TEXT_LIT sy_an_m_dnew,      "database has newer data than JSONL"

// Status text fragments (exact match to sync.rt::status_words)
TEXT_LIT sy_st_a,           "Sync Status:\n  Dirty issues: "
TEXT_LIT sy_st_lexp,        "  Last export: "
TEXT_LIT sy_st_limp,        "  Last import: "
TEXT_LIT sy_st_jexists,     "  JSONL exists: "
TEXT_LIT sy_st_vcs,         "\n  VCS status: not probed (run br vcs-status --json)\n  Status: "
TEXT_LIT sy_st_v_jnew,      "JSONL is newer (import recommended)\n"
TEXT_LIT sy_st_v_dnew,      "Database is newer (export recommended)\n"
TEXT_LIT sy_st_v_sync,      "In sync\n"
TEXT_LIT sy_st_v_drift1,    "COVERAGE DRIFT \xe2\x80\x94 JSONL has "
TEXT_LIT sy_st_v_drift2,    " unique ids but the database holds "
TEXT_LIT sy_st_v_drift3,    " exportable issues\n  Recover: `br sync --reconcile --dry-run` (lossless preview) or `br sync --import-only --rebuild` (JSONL-authoritative)\n"

// Rich flush panel fragments (sync.rs::render_flush_result_rich)
TEXT_LIT sy_rf_title,       "Flush (Export)"
TEXT_LIT sy_rf_chk,         "\xe2\x9c\x93 "
TEXT_LIT sy_rf_done,        "Export Complete"
TEXT_LIT sy_rf_nl2,         "\n\n"
TEXT_LIT sy_rf_dir,         "Direction     "
TEXT_LIT sy_rf_dir_v,       "SQLite \xe2\x86\x92 JSONL"
TEXT_LIT sy_rf_iss,         "Issues        "
TEXT_LIT sy_rf_dep,         "Dependencies  "
TEXT_LIT sy_rf_lbl,         "Labels        "
TEXT_LIT sy_rf_cmt,         "Comments      "
TEXT_LIT sy_rf_clr,         "Dirty cleared "
TEXT_LIT sy_rf_hash,        "Content hash  "
TEXT_LIT sy_rf_man,         "Manifest      "
TEXT_LIT sy_rf_ellip,       "\xe2\x80\xa6"

// Rich status panel fragments (sync.rs::render_status_rich)
TEXT_LIT sy_rs_title,       "Sync Status"
TEXT_LIT sy_rs_ic_dn,       "\xe2\xac\x87"
TEXT_LIT sy_rs_ic_up,       "\xe2\xac\x86"
TEXT_LIT sy_rs_ic_x,        "\xe2\x9c\x97"
TEXT_LIT sy_rs_ic_ok,       "\xe2\x9c\x93"
TEXT_LIT sy_rs_st_jnew,     "JSONL is newer (import recommended)"
TEXT_LIT sy_rs_st_dnew,     "Database is newer (export recommended)"
TEXT_LIT sy_rs_st_drift,    "Coverage drift: DB and JSONL hold different issue sets (see `br sync --reconcile --dry-run`)"
TEXT_LIT sy_rs_st_ok,       "In sync"
TEXT_LIT sy_rs_dirty,       "Dirty issues: "
TEXT_LIT sy_rs_zero,        "0"
TEXT_LIT sy_rs_vcs,         "VCS status:   "
TEXT_LIT sy_rs_notpr,       "not probed"
TEXT_LIT sy_rs_run,         " (run "
TEXT_LIT sy_rs_cmd,         "br vcs-status --json"
TEXT_LIT sy_rs_rpnl,        ")\n"
TEXT_LIT sy_rs_jex,         "JSONL exists: "
TEXT_LIT sy_rs_yes,         "yes"
TEXT_LIT sy_rs_no,          "no"
TEXT_LIT sy_rs_lexp,        "Last export:  "
TEXT_LIT sy_rs_limp,        "Last import:  "
TEXT_LIT sy_rs_hash,        "Content hash: "
TEXT_LIT sy_rs_sp,          " "

TEXT

.macro SY_PUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

// ============================================================================
// SECTION 1: Pure leaf & arena helpers
// ============================================================================

// sy_c_len(x0=cstr) -> x0=len
sy_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// sy_memcpy(x0=dst, x1=src, x2=n) -> x0=dst+n
sy_memcpy:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// sy_str_eq(x0=p1, x1=n1, x2=p2, x3=n2) -> x0 (1 equal, 0 not)
sy_str_eq:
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

// sy_str_eq_lower_c(x0=p, x1=n, x2=lower_cstr) -> x0 (1 equal ASCII case-insensitive, 0 not)
sy_str_eq_lower_c:
    mov x3, #0
1:  ldrb w4, [x2, x3]
    cmp x3, x1
    b.hs 2f
    cbz w4, 9f
    ldrb w5, [x0, x3]
    sub w6, w5, #'A'
    cmp w6, #25
    b.hi 11f
    add w5, w5, #32
11: cmp w5, w4
    b.ne 9f
    add x3, x3, #1
    b 1b
2:  cbnz w4, 9f
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// sy_has_wisp(x0=p, x1=n) -> x0 (1 if contains "-wisp-" case-insensitively, else 0)
sy_has_wisp:
    cmp x1, #6
    b.lo 9f
    sub x2, x1, #6
    mov x3, #0
    ADDR x4, sy_s_wisp
1:  cmp x3, x2
    b.hi 9f
    mov x5, #0
2:  cmp x5, #6
    b.hs 8f
    add x6, x3, x5
    ldrb w7, [x0, x6]
    sub w8, w7, #'A'
    cmp w8, #25
    b.hi 21f
    add w7, w7, #32
21: ldrb w8, [x4, x5]
    cmp w7, w8
    b.ne 3f
    add x5, x5, #1
    b 2b
3:  add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// sy_is_lower_hex64(x0=p, x1=n) -> x0 (1 if len==64 && all [0-9a-f], else 0)
sy_is_lower_hex64:
    cmp x1, #64
    b.ne 9f
    mov x2, #0
1:  cmp x2, #64
    b.hs 8f
    ldrb w3, [x0, x2]
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 2f
    sub w4, w3, #'a'
    cmp w4, #5
    b.hi 9f
2:  add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// sy_join_cstr(x0=base_p, x1=base_n, x2=suf_cstr) -> x0=NUL-terminated arena cstr
sy_join_cstr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl sy_c_len
    mov x22, x0
    add x0, x20, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // save start (re-compute suf len below? No, use x21 directly)
    mov x1, x19
    mov x2, x20
    bl sy_memcpy
1:  ldrb w3, [x21], #1
    strb w3, [x0], #1
    cbnz w3, 1b
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_u64_to_str(x0=val, x1=STR *out): formats decimal u64 in arena
sy_u64_to_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, x19
    mov x11, #10
    cbnz x10, 1f
    mov w12, #'0'
    strb w12, [x9]
    mov x12, #1
    stp x9, x12, [x20]
    b 9f
1:  mov x12, x9
2:  cbz x10, 3f
    udiv x13, x10, x11
    msub x14, x13, x11, x10
    add w14, w14, #'0'
    strb w14, [x12], #1
    mov x10, x13
    b 2b
3:  sub x15, x12, x9
    stp x9, x15, [x20]
    sub x12, x12, #1
4:  cmp x9, x12
    b.hs 9f
    ldrb w13, [x9]
    ldrb w14, [x12]
    strb w14, [x9], #1
    strb w13, [x12], #-1
    b 4b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sy_fmt_rfc_plus(x0=const DATE *d, x1=STR *out): formats YYYY-MM-DDTHH:MM:SS(.frac)+00:00 in arena using out_date.
sy_fmt_rfc_plus:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1                     // STR *out
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(out_date)                // appends "...Z" to g_ctx out buffer
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21                // len including trailing 'Z'
    str x21, [x20, #CTX_OUT_LEN]
    sub x22, x22, #1                // drop 'Z'
    add x0, x22, #7                 // + "+00:00" + NUL
    bl SYM(arena_alloc)
    mov x23, x0
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl sy_memcpy
    ADDR x1, sy_s_plus00
    mov x2, #6
    bl sy_memcpy
    strb wzr, [x0]
    add x9, x22, #6
    stp x23, x9, [x19]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_trim_uni(x0=p, x1=n, x2=STR *out): trims leading and trailing Unicode White_Space via skip_white/white.
sy_trim_uni:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x2                     // out
    add x20, x0, x1                 // end
    mov x1, x20
    bl SYM(skip_white)
    mov x21, x0                     // start
    mov x22, x0                     // cur
    mov x23, x0                     // last_end
1:  cmp x22, x20
    b.hs 2f
    mov x0, x22
    mov x1, x20
    bl SYM(white)
    cbnz x0, 11f
    add x22, x22, #1
    mov x23, x22
    b 1b
11: add x22, x22, x0
    b 1b
2:  sub x9, x23, x21
    stp x21, x9, [x19]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_env_fmt_kind(x0=env_name) -> 0 unset/other, 1 text/plain/csv, 2 json, 3 toon
sy_env_fmt_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: trimmed STR
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl sy_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #32
    bl sy_trim_uni
    ldp x19, x20, [sp, #32]
    cbz x20, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_json
    bl sy_str_eq_lower_c
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_toon
    bl sy_str_eq_lower_c
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_text
    bl sy_str_eq_lower_c
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_plain
    bl sy_str_eq_lower_c
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_csv
    bl sy_str_eq_lower_c
    cbnz x0, 1f
9:  mov x0, #0
    b 10f
1:  mov x0, #1
    b 10f
2:  mov x0, #2
    b 10f
3:  mov x0, #3
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_check_rich_tty(x0=SYNC_CTX *sc) -> 0 ok (sets SO_B_IS_RICH in SY_OPTS if rich), or NOT_MINE.
// Must be called BEFORE any lock/write!
sy_check_rich_tty:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_IS_JSON, 8f
    tbnz x9, #SO_B_IS_QUIET, 8f
    tbnz x9, #SO_B_ENV_TOON, 8f
    tbnz x9, #SO_B_NO_COLOR, 8f
    bl SYM(rich_mode)
    cmp x0, #0
    b.lt 9f
    cbz x0, 8f
    bl SYM(rich_width)
    cmp x0, #0
    b.lt 9f
    ldr x9, [x19, #SY_OPTS]
    orr x9, x9, #(1 << SO_B_IS_RICH)
    str x9, [x19, #SY_OPTS]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sy_is_7repeat(x0=p, w1=ch) -> 1 if p[0..6] == ch, else 0. Leaf.
sy_is_7repeat:
    mov x2, #0
1:  cmp x2, #7
    b.hs 8f
    ldrb w3, [x0, x2]
    cmp w3, w1
    b.ne 9f
    add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// sy_has_mark(x0=p, x1=n) -> 1 if any line begins with <<<<<<<, =======, >>>>>>>, or |||||||.
sy_has_mark:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // idx
    mov x22, #1                     // at_line_start
1:  cmp x21, x20
    b.hs 8f
    cbz x22, 2f
    sub x9, x20, x21
    cmp x9, #7
    b.lo 2f
    add x0, x19, x21
    mov w1, #'<'
    bl sy_is_7repeat
    cbnz x0, 7f
    add x0, x19, x21
    mov w1, #'='
    bl sy_is_7repeat
    cbnz x0, 7f
    add x0, x19, x21
    mov w1, #'>'
    bl sy_is_7repeat
    cbnz x0, 7f
    add x0, x19, x21
    mov w1, #'|'
    bl sy_is_7repeat
    cbnz x0, 7f
2:  ldrb w9, [x19, x21]
    cmp w9, #10
    cset x22, eq
    add x21, x21, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_scan_conflict_markers(x0=p, x1=n, x2=CM *buf5, x3=uint64_t *cnt_out) -> 0 ok, -1 invalid UTF-8.
// Collects up to 5 conflict markers (<<<<<<< Start, ======= Separator, >>>>>>> End) matching jsonlerr.rt.
sy_scan_conflict_markers:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // buf5
    mov x22, x3                     // cnt_out
    str xzr, [x22]
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x23, #0                     // pos
    mov x24, #1                     // line_no
    mov x25, #0                     // count (up to 5)
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23
    sub x1, x20, x23
    bl SYM(k_line)
    mov x26, x0                     // raw line len (excluding '\n')
    // Strip trailing '\r'
    mov x9, x26
    cbz x9, 11f
    sub x10, x9, #1
    add x11, x19, x23
    ldrb w12, [x11, x10]
    cmp w12, #13
    b.ne 11f
    sub x9, x9, #1
11: cmp x9, #7
    b.lo 5f
    cmp x25, #5
    b.hs 5f
    add x0, x19, x23
    mov w1, #'<'
    bl sy_is_7repeat
    cbnz x0, 2f
    add x0, x19, x23
    mov w1, #'='
    bl sy_is_7repeat
    cbnz x0, 3f
    add x0, x19, x23
    mov w1, #'>'
    bl sy_is_7repeat
    cbnz x0, 4f
    b 5f
2:  mov x10, #0                     // Start
    b 21f
3:  // Separator (no branch)
    lsl x11, x25, #5
    add x11, x21, x11
    str x24, [x11, #CM_LINE]
    mov x10, #1
    str x10, [x11, #CM_KIND]
    stp xzr, xzr, [x11, #CM_BR_P]
    add x25, x25, #1
    b 5f
4:  mov x10, #2                     // End
21: lsl x11, x25, #5
    add x11, x21, x11
    str x24, [x11, #CM_LINE]
    str x10, [x11, #CM_KIND]
    add x0, x19, x23
    add x0, x0, #7
    // Recompute stripped len x9:
    mov x9, x26
    cbz x9, 22f
    sub x12, x9, #1
    add x13, x19, x23
    ldrb w14, [x13, x12]
    cmp w14, #13
    b.ne 22f
    sub x9, x9, #1
22: sub x1, x9, #7
    add x2, x11, #CM_BR_P
    bl sy_trim_uni
    add x25, x25, #1
5:  add x23, x23, x26
    cmp x23, x20
    b.hs 8f
    add x23, x23, #1                // skip '\n'
    add x24, x24, #1
    b 1b
8:  str x25, [x22]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_emit_conflict_markers(x0=SETUP *setup, x1=CM *markers, x2=cnt) -> br error status
sy_emit_conflict_markers:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR display path
    mov x19, x0                     // setup
    mov x20, x1                     // markers
    mov x21, x2                     // cnt
    bl SYM(setup_no_db)             // with --no-db `br` meets them while it opens the file, and names one of BEADS_JSONL as it's spelled
    cbz x0, 11f
    bl SYM(setup_jsonl_named)
    cbz x0, 11f
    ldp x9, x10, [x19, #SU_JSONL]
    stp x9, x10, [sp, #64]
    b 1f
11: mov x0, x19                     // the file as `br` names it: also one that BEADS_JSONL or metadata.json gives
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, 9f
1:  // Build message in g_ctx out buffer, then copy to arena and restore CTX_OUT_LEN
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    SY_PUT sy_ef_cmark_a
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    SY_PUT sy_ef_cmark_b
    mov x24, #0
2:  cmp x24, x21
    b.hs 3f
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ADDR x0, sy_s_colon
    mov x1, #1
    bl SYM(out_bytes)
    lsl x9, x24, #5
    add x9, x20, x9
    ldr x0, [x9, #CM_LINE]
    bl SYM(out_u64)
    lsl x9, x24, #5
    add x9, x20, x9
    ldr x10, [x9, #CM_KIND]
    cmp x10, #1
    b.eq 22f
    cbnz x10, 21f
    SY_PUT sy_mk_start
    b 23f
21: SY_PUT sy_mk_end
23: lsl x9, x24, #5
    add x9, x20, x9
    ldp x0, x1, [x9, #CM_BR_P]
    bl SYM(out_bytes)
    SY_PUT sy_mk_close
    b 24f
22: SY_PUT sy_mk_sep
24: add x24, x24, #1
    b 2b
3:  SY_PUT sy_ef_cmark_c
    ldr x9, [x22, #CTX_OUT_LEN]
    sub x24, x9, x23                // msg len
    str x23, [x22, #CTX_OUT_LEN]
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl sy_memcpy
    mov x0, x21
    mov x1, x24
    bl SYM(error_config)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// An SV's memory: SV_CAP STRs, and behind them an index with twice as many places: u32, the number of a text + 1, or 0. SV_CAP is a power of two

// sy_sv_enter(x0=SV *v, x1=i): its text i gets a place in the index.
sy_sv_enter:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #SV_P]
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    bl SYM(k_hash)
    ldr x9, [x19, #SV_P]
    ldr x10, [x19, #SV_CAP]
    add x9, x9, x10, lsl #4
    lsl x10, x10, #1
    sub x10, x10, #1
1:  and x0, x0, x10
    ldr w11, [x9, x0, lsl #2]
    cbz w11, 2f
    add x0, x0, #1
    b 1b
2:  add w11, w20, #1
    str w11, [x9, x0, lsl #2]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sy_sv_push(x0=SV *v, x1=p, x2=n): appends STR to dynamic vector in arena.
//   x22 the new SV_CAP  x23 its memory  x24 which text
sy_sv_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x10, [x19, #SV_N]
    ldr x11, [x19, #SV_CAP]
    cmp x10, x11
    b.lo 3f
    lsl x22, x11, #1
    mov x12, #16
    cmp x22, x12
    csel x22, x22, x12, hs
    mov x9, #24
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0
    ldp x1, x2, [x19, #SV_P]
    lsl x2, x2, #4
    bl sy_memcpy
    str x23, [x19, #SV_P]
    str x22, [x19, #SV_CAP]
    mov x24, #0
1:  ldr x9, [x19, #SV_N]
    cmp x24, x9
    b.hs 3f
    mov x0, x19
    mov x1, x24
    bl sy_sv_enter
    add x24, x24, #1
    b 1b
3:  ldp x9, x1, [x19, #SV_P]
    add x11, x9, x1, lsl #4
    stp x20, x21, [x11]
    add x10, x1, #1
    str x10, [x19, #SV_N]
    mov x0, x19
    bl sy_sv_enter
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_sv_contains(x0=SV *v, x1=p, x2=n) -> 1 if found, 0 else. Not behind sy_sv_sort.
//   x22 the place in the index
sy_sv_contains:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #SV_N]
    cbz x9, 8f
    mov x0, x20
    mov x1, x21
    bl SYM(k_hash)
    mov x22, x0
1:  ldr x9, [x19, #SV_P]
    ldr x10, [x19, #SV_CAP]
    add x11, x9, x10, lsl #4
    lsl x10, x10, #1
    sub x10, x10, #1
    and x22, x22, x10
    ldr w12, [x11, x22, lsl #2]
    cbz w12, 8f
    sub w12, w12, #1
    add x9, x9, x12, lsl #4
    ldp x0, x1, [x9]
    mov x2, x20
    mov x3, x21
    bl sy_str_eq
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_sv_sort(x0=SV *v): sorts STR array in-place by unsigned byte order (k_compare) via shell sort.
sy_sv_sort:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: tmp STR
    ldp x19, x20, [x0, #SV_P]       // arr, n
    cmp x20, #2
    b.lo 9f
    lsr x21, x20, #1                // gap = n / 2
1:  cbz x21, 9f
    mov x22, x21                    // i = gap
2:  cmp x22, x20
    b.hs 4f
    lsl x9, x22, #4
    add x9, x19, x9
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #64]         // key = arr[i]
    mov x23, x22                    // j = i
3:  cmp x23, x21
    b.lo 35f
    sub x24, x23, x21               // j - gap
    lsl x9, x24, #4
    add x0, x19, x9                 // &arr[j - gap]
    add x1, sp, #64                 // &key
    bl SYM(k_compare)
    cmp x0, #0
    b.le 35f
    lsl x9, x24, #4
    add x9, x19, x9
    ldp x10, x11, [x9]
    lsl x9, x23, #4
    add x9, x19, x9
    stp x10, x11, [x9]
    mov x23, x24
    b 3b
35: lsl x9, x23, #4
    add x9, x19, x9
    ldp x10, x11, [sp, #64]
    stp x10, x11, [x9]
    add x22, x22, #1
    b 2b
4:  lsr x21, x21, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_jsonl_lock_path(x0=SETUP *setup, x1=rel_suf_cstr e.g. "/beads.base.jsonl") -> x0 = arena C string lock path
sy_jsonl_lock_path:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:   STR canon_dir
    // [sp, #64..95]:   sha256[32]
    // [sp, #96..159]:  hex[64]
    mov x19, x0                     // setup
    mov x20, x1                     // rel_suf_cstr
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbz x0, 1f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #48]
1:  mov x0, x20
    bl sy_c_len
    mov x21, x0                     // suf_len
    ldr x9, [sp, #56]               // canon_dir.n
    add x0, x9, x21
    add x0, x0, #36                 // len("beads-rust-jsonl-write-authority-v1\0") = 36
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, sy_auth_jsonl_v1
    mov x2, #36
    bl sy_memcpy
    ldp x1, x2, [sp, #48]
    bl sy_memcpy
    mov x1, x20
    mov x2, x21
    bl sy_memcpy
    sub x1, x0, x22                 // total key len
    mov x0, x22
    add x2, sp, #64
    LOCK_SHA256 #36
    add x0, sp, #64
    add x1, sp, #96
    bl SYM(hex32)
    // Build "<setup.dir>/.br-jsonl-write-<24hex>.lock\0"
    ldr x9, [x19, #(SU_DIR + 8)]
    add x0, x9, #64
    bl SYM(arena_alloc)
    mov x22, x0
    ldp x1, x2, [x19, #SU_DIR]
    bl sy_memcpy
    ADDR x1, sy_suf_jlock_pfx
    mov x2, #17                     // "/.br-jsonl-write-"
    bl sy_memcpy
    add x1, sp, #96
    mov x2, #24
    bl sy_memcpy
    ADDR x1, sy_suf_lock_ext
    mov x2, #6                      // ".lock\0"
    bl sy_memcpy
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// sy_lock_file_ex(x0=lock_path, x1=timeout_ms) -> fd >= 0 or -errno on timeout/err.
sy_lock_file_ex:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // path
    mov x20, x1                     // timeout_ms
    NUMBER w1, (O_WRONLY | O_CREAT | O_CLOEXEC)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 10f
    mov x21, x0                     // fd
    mov x22, #0                     // waited_ms
1:  mov x0, x21
    NUMBER w1, (LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cbz x0, 8f
    cmn x0, #4                      // EINTR
    b.eq 1b
    cmn x0, #E_WOULDBLOCK
    b.ne 7f
    cmp x22, x20
    b.hs 7f
    mov x0, #10
    bl SYM(sys_sleep)
    add x22, x22, #10
    b 1b
7:  mov x19, x0                     // preserve -errno
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x19
    b 10f
8:  mov x0, x21
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_write_base(x0=SETUP *setup, x1=const STR *bytes, x2=timeout_ms, x3=keep_only) -> 0 ok, <0 err (-errno or -1).
// Exact match to write.rt::keep_base (keep_only=1) and write.rt::write_base (keep_only=0).
sy_write_base:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR old_base
    // [sp, #80..]:   STAT_STRUCT
    mov x19, x0                     // setup
    mov x20, x1                     // bytes STR*
    mov x21, x2                     // timeout_ms
    mov x22, x3                     // keep_only
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, sy_suf_base_jsonl
    bl sy_join_cstr
    mov x23, x0                     // base_path C str
    // Check base_path is not a symlink or non-regular file (lstat)
    mov x0, #AT_FDCWD
    mov x1, x23
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 1f
    tbnz x0, #63, 10f
    add x9, sp, #80
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 9f                         // symlink / dir / fifo -> fail (-1)
1:  mov x24, #0                     // map_err = 0 (readable)
    mov x0, x23
    add x1, sp, #64
    bl SYM(file_map)
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 15f
    cbz x22, 2f
    // keep_only: if readable and equal to bytes, return 0 without taking base lock!
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x20]
    bl sy_str_eq
    cbnz x0, 8f                     // identical -> nothing to write!
    b 2f
15: mov x24, x0                     // unreadable (-errno): still take lock, then fail (matches keep_base!)
2:  mov x0, x19
    ADDR x1, sy_suf_base_jsonl
    bl sy_jsonl_lock_path
    mov x1, x21
    bl sy_lock_file_ex
    tbnz x0, #63, 10f
    mov x21, x0                     // lock fd
    cbnz x24, 7f
    mov x0, x23
    ldp x1, x2, [x20]
    bl SYM(file_put)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x22
    b 10f
8:  mov x0, #0
    b 10f
7:  mov x0, x21
    bl SYM(sys_close)
    mov x0, x24
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// ============================================================================
// Minimal JSON helpers for metadata string arrays & lenient JSONL ID extraction
// ============================================================================

// sy_j_ws(x0=cur, x1=end) -> x0=cur'
sy_j_ws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #9
    b.eq 11f
    cmp w2, #10
    b.eq 11f
    cmp w2, #13
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// sy_j_skip_str(x0=cur [at '"'], x1=end, x2=STR *raw_inside_out [or 0]) -> x0=after '"', or 0 on err.
sy_j_skip_str:
    cmp x0, x1
    b.hs 9f
    ldrb w3, [x0]
    cmp w3, #'"'
    b.ne 9f
    add x0, x0, #1
    mov x4, x0                      // start inside
1:  cmp x0, x1
    b.hs 9f
    ldrb w3, [x0]
    cmp w3, #0x20
    b.lo 9f
    cmp w3, #'"'
    b.eq 8f
    cmp w3, #'\\'
    b.ne 2f
    add x0, x0, #1
    cmp x0, x1
    b.hs 9f
    ldrb w3, [x0]
    cmp w3, #'u'
    b.ne 2f
    // Skip 4 hex digits
    add x5, x0, #5
    cmp x5, x1
    b.hi 9f
    mov x6, #1
11: cmp x6, #5
    b.hs 12f
    ldrb w7, [x0, x6]
    sub w8, w7, #'0'
    cmp w8, #9
    b.ls 115f
    orr w7, w7, #0x20
    sub w8, w7, #'a'
    cmp w8, #5
    b.hi 9f
115:
    add x6, x6, #1
    b 11b
12: add x0, x0, #4
2:  add x0, x0, #1
    b 1b
8:  cbz x2, 81f
    sub x5, x0, x4
    stp x4, x5, [x2]
81: add x0, x0, #1
    ret
9:  mov x0, #0
    ret

// sy_parse_str_array_json(x0=const STR *raw, x1=SV *out) -> 0 ok, -1 invalid.
// Parses JSON array of strings ["a","b",...] (or empty/absent raw -> empty SV, 0 ok).
sy_parse_str_array_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR raw_inside
    // [sp, #64..79]: STR unescaped
    mov x19, x1                     // SV *out
    stp xzr, xzr, [x19, #SV_P]
    str xzr, [x19, #SV_CAP]
    ldp x20, x21, [x0]
    cbz x20, 8f
    cbz x21, 8f
    add x21, x20, x21               // end
    mov x0, x20
    mov x1, x21
    bl sy_j_ws
    cmp x0, x21
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'['
    b.ne 9f
    add x0, x0, #1
    mov x1, x21
    bl sy_j_ws
    cmp x0, x21
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #']'
    b.eq 7f
1:  mov x22, x0
    mov x1, x21
    add x2, sp, #48
    bl sy_j_skip_str
    cbz x0, 9f
    mov x22, x0
    ldp x0, x1, [sp, #48]
    add x2, sp, #64
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [sp, #64]
    bl sy_sv_push
    mov x0, x22
    mov x1, x21
    bl sy_j_ws
    cmp x0, x21
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #']'
    b.eq 7f
    cmp w9, #','
    b.ne 9f
    add x0, x0, #1
    mov x1, x21
    bl sy_j_ws
    b 1b
7:  add x0, x0, #1
    mov x1, x21
    bl sy_j_ws
    cmp x0, x21
    b.ne 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_j_skip_val(x0=cur, x1=end, x2=depth) -> x0=after val, or 0 on err.
sy_j_skip_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x1                     // end
    mov x21, x2                     // depth
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.eq .Ljv_s
    cmp w9, #'['
    b.eq .Ljv_a
    cmp w9, #'{'
    b.eq .Ljv_o
    cmp w9, #'t'
    b.eq .Ljv_t
    cmp w9, #'f'
    b.eq .Ljv_f
    cmp w9, #'n'
    b.eq .Ljv_n
    cmp w9, #'-'
    b.eq .Ljv_num
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls .Ljv_num
    b 9f
.Ljv_s:
    mov x1, x20
    mov x2, #0
    bl sy_j_skip_str
    b 10f
.Ljv_t:
    sub x9, x20, x0
    cmp x9, #4
    b.lo 9f
    ldrb w9, [x0, #1]
    cmp w9, #'r'
    b.ne 9f
    ldrb w9, [x0, #2]
    cmp w9, #'u'
    b.ne 9f
    ldrb w9, [x0, #3]
    cmp w9, #'e'
    b.ne 9f
    add x0, x0, #4
    b 10f
.Ljv_n:
    sub x9, x20, x0
    cmp x9, #4
    b.lo 9f
    ldrb w9, [x0, #1]
    cmp w9, #'u'
    b.ne 9f
    ldrb w9, [x0, #2]
    cmp w9, #'l'
    b.ne 9f
    ldrb w9, [x0, #3]
    cmp w9, #'l'
    b.ne 9f
    add x0, x0, #4
    b 10f
.Ljv_f:
    sub x9, x20, x0
    cmp x9, #5
    b.lo 9f
    ldrb w9, [x0, #1]
    cmp w9, #'a'
    b.ne 9f
    ldrb w9, [x0, #2]
    cmp w9, #'l'
    b.ne 9f
    ldrb w9, [x0, #3]
    cmp w9, #'s'
    b.ne 9f
    ldrb w9, [x0, #4]
    cmp w9, #'e'
    b.ne 9f
    add x0, x0, #5
    b 10f
.Ljv_num:
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 1f
    add x0, x0, #1
    cmp x0, x20
    b.hs 9f
1:  ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 11f
    add x0, x0, #1
    cmp x0, x20
    b.hs 2f
    ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 9f
    b 2f
11: sub w10, w9, #'1'
    cmp w10, #8
    b.hi 9f
    add x0, x0, #1
12: cmp x0, x20
    b.hs 2f
    ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 2f
    add x0, x0, #1
    b 12b
2:  cmp x0, x20
    b.hs 3f
    ldrb w9, [x0]
    cmp w9, #'.'
    b.ne 3f
    add x0, x0, #1
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 9f
    add x0, x0, #1
21: cmp x0, x20
    b.hs 3f
    ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 3f
    add x0, x0, #1
    b 21b
3:  cmp x0, x20
    b.hs 10f
    ldrb w9, [x0]
    cmp w9, #'e'
    b.eq 31f
    cmp w9, #'E'
    b.ne 10f
31: add x0, x0, #1
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'+'
    b.eq 32f
    cmp w9, #'-'
    b.ne 33f
32: add x0, x0, #1
    cmp x0, x20
    b.hs 9f
33: ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 9f
    add x0, x0, #1
34: cmp x0, x20
    b.hs 10f
    ldrb w9, [x0]
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 10f
    add x0, x0, #1
    b 34b
.Ljv_a:
    cbz x21, 9f
    add x0, x0, #1
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #']'
    b.eq 49f
41: mov x1, x20
    sub x2, x21, #1
    bl sy_j_skip_val
    cbz x0, 9f
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #']'
    b.eq 49f
    cmp w9, #','
    b.ne 9f
    add x0, x0, #1
    b 41b
49: add x0, x0, #1
    b 10f
.Ljv_o:
    cbz x21, 9f
    add x0, x0, #1
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq 59f
51: mov x1, x20
    bl sy_j_ws
    mov x1, x20
    mov x2, #0
    bl sy_j_skip_str
    cbz x0, 9f
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne 9f
    add x0, x0, #1
    mov x1, x20
    sub x2, x21, #1
    bl sy_j_skip_val
    cbz x0, 9f
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq 59f
    cmp w9, #','
    b.ne 9f
    add x0, x0, #1
    b 51b
59: add x0, x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_line_extract_id(x0=p, x1=n, x2=STR *id_out, x3=as) -> 0 ok (id_out filled; p==0 if blank line), -1 invalid.
// as 0: the line is JSON of any kind, and the last "id" counts. as 1: it is a PartialId, with one "id", and nobody looks at the rest.
sy_line_extract_id:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR raw_key
    // [sp, #64..79]: STR raw_val
    // [sp, #80..95]: STR unesc_key
    mov x19, x2                     // id_out
    mov x22, x3
    stp xzr, xzr, [x19]
    add x20, x0, x1                 // end
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 8f                         // blank line
    ldrb w9, [x0]
    cmp w9, #'{'
    b.ne 9f
    add x0, x0, #1
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq 9f                         // empty object has no "id"
1:  mov x1, x20
    bl sy_j_ws
    mov x1, x20
    add x2, sp, #48
    bl sy_j_skip_str
    cbz x0, 9f
    mov x21, x0
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne 9f
    add x21, x0, #1
    // Check if key unescapes to "id"
    ldp x0, x1, [sp, #48]
    add x2, sp, #80
    bl SYM(json_unescape)
    cbnz x0, 9f
    ldp x9, x10, [sp, #80]
    cmp x10, #2
    b.ne 2f
    ldrb w11, [x9]
    cmp w11, #'i'
    b.ne 2f
    ldrb w11, [x9, #1]
    cmp w11, #'d'
    b.ne 2f
    // Key is "id": its value has to be a string, unless another "id" follows
    cbz x22, 15f
    ldr x9, [x19]
    cbnz x9, 9f
15: stp xzr, xzr, [x19]
    mov x0, x21
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.eq 16f
    cbz x22, 2f
    b 9f
16: mov x1, x20
    add x2, sp, #64
    bl sy_j_skip_str
    cbz x0, 9f
    mov x21, x0
    ldp x0, x1, [sp, #64]
    mov x2, x19                     // write directly to id_out
    bl SYM(json_unescape)
    cbnz x0, 9f
    b 3f
2:  mov x0, x21
    mov x1, x20
    cbz x22, 25f
    bl SYM(json_pass)
    b 26f
25: mov x2, #1
    bl SYM(json_skip)
26: cbz x0, 9f
    mov x21, x0
3:  mov x0, x21
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq 7f
    cmp w9, #','
    b.ne 9f
    add x0, x0, #1
    b 1b
7:  add x0, x0, #1
    mov x1, x20
    bl sy_j_ws
    cmp x0, x20
    b.ne 9f
    ldr x9, [x19]                   // id_out->p must be non-null
    cbz x9, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sy_fnv1a(x0=p, x1=n) -> x0 = 64-bit FNV-1a hash. Leaf; clobbers x0-x4.
sy_fnv1a:
    movz x2, #0x2325
    movk x2, #0x8422, lsl #16
    movk x2, #0x9ce4, lsl #32
    movk x2, #0xcbf2, lsl #48       // 0xcbf29ce484222325
    movz x3, #0x01b3
    movk x3, #0x0100, lsl #32       // 0x00000100000001b3
1:  cbz x1, 2f
    ldrb w4, [x0], #1
    eor x2, x2, x4
    mul x2, x2, x3
    sub x1, x1, #1
    b 1b
2:  mov x0, x2
    ret

// sy_lenient_jsonl_ids(x0=p, x1=n, x2=SV *ids_out, x3=uint64_t *nonblank_out [or 0]) -> 0 ok, -1 err.
// With nonblank_out as an export reads the lines, without it as `coverage` does (sy_line_extract_id).
// Uses an O(1) open-addressed FNV-1a hash table for dedup while preserving exact insertion order in ids_out.
sy_lenient_jsonl_ids:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR line_id
    // [sp, #112..135]: scratch (mask, slot, arr) across sy_str_eq
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // ids_out
    mov x22, x3                     // nonblank_out
    stp xzr, xzr, [x21, #SV_P]
    str xzr, [x21, #SV_CAP]
    cbz x22, 90f
    str xzr, [x22]
90: mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl sy_has_mark
    cbnz x0, 9f
    mov x27, #128                   // ht_cap (power of 2)
    lsl x0, x27, #2                 // 128 * 4 bytes (zeroed by arena_alloc)
    bl SYM(arena_alloc)
    mov x26, x0                     // uint32_t *ht (0 = empty, else idx + 1)
    mov x23, #0                     // pos
    mov x24, #0                     // nonblank count
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23
    sub x1, x20, x23
    bl SYM(k_line)
    mov x25, x0                     // line len
    add x0, x19, x23
    mov x1, x25
    add x2, sp, #96
    cmp x22, #0
    cset x3, ne
    bl sy_line_extract_id
    tbnz x0, #63, 9f
    ldr x9, [sp, #96]
    cbz x9, 2f                      // blank line
    add x24, x24, #1
    // O(1) hash lookup in ht
    ldp x0, x1, [sp, #96]
    bl sy_fnv1a
    sub x10, x27, #1                // mask
    and x11, x0, x10                // slot
    ldr x12, [x21, #SV_P]           // arr
11: ldr w13, [x26, x11, lsl #2]
    cbz w13, 15f                    // empty slot -> unique!
    sub x13, x13, #1                // idx
    add x14, x12, x13, lsl #4       // &arr[idx]
    ldp x0, x1, [x14]
    ldp x2, x3, [sp, #96]
    cmp x1, x3
    b.ne 12f
    stp x10, x11, [sp, #112]
    str x12, [sp, #128]
    bl sy_str_eq
    ldp x10, x11, [sp, #112]
    ldr x12, [sp, #128]
    cbnz x0, 2f                     // duplicate -> skip!
12: add x11, x11, #1
    and x11, x11, x10
    b 11b
15: // Insert into ids_out and ht[slot]
    ldr x28, [x21, #SV_N]           // new_idx
    add w13, w28, #1
    str w13, [x26, x11, lsl #2]
    mov x0, x21
    ldp x1, x2, [sp, #96]
    bl sy_sv_push
    // Rehash if (SV_N * 2) >= ht_cap
    ldr x9, [x21, #SV_N]
    lsl x10, x9, #1
    cmp x10, x27
    b.lo 2f
    lsl x27, x27, #1
    lsl x0, x27, #2
    bl SYM(arena_alloc)
    mov x26, x0
    sub x10, x27, #1                // new mask
    ldp x12, x28, [x21, #SV_P]      // arr, n
    mov x13, #0                     // i = 0..n-1
16: cmp x13, x28
    b.hs 2f
    add x14, x12, x13, lsl #4
    ldp x0, x1, [x14]
    bl sy_fnv1a
    and x11, x0, x10
17: ldr w15, [x26, x11, lsl #2]
    cbz w15, 18f
    add x11, x11, #1
    and x11, x11, x10
    b 17b
18: add w15, w13, #1
    str w15, [x26, x11, lsl #2]
    add x13, x13, #1
    b 16b
2:  add x23, x23, x25
    cmp x23, x20
    b.hs 8f
    add x23, x23, #1
    b 1b
8:  cbz x22, 81f
    str x24, [x22]
81: mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 2: Exact sync mode-argument validation (jsonlerr.rt:100-335)
// ============================================================================

// sy_val_irrel(x0=field_cstr, x1=flag_p, x2=flag_n, x3=suf_p, x4=suf_n) -> error_validation exit status
sy_val_irrel:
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
    add x0, x21, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x20
    mov x2, x21
    bl sy_memcpy
    mov x1, x22
    mov x2, x23
    bl sy_memcpy
    mov x0, x19
    mov x1, x24
    add x2, x21, x23
    bl SYM(error_validation)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_validate_mode_args(x0=SYNC_CTX *sc) -> -2 if valid, else exit status (4 or NOT_MINE) after emitting error!
sy_validate_mode_args:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: trimmed STR scratch
    mov x19, x0
    ldr x20, [x19, #SY_MODES]
    ldr x21, [x19, #SY_OPTS]

    // 1. skip_invalid_records && !import_only
    tbz x21, #SO_B_SKIP_INV, 2f
    tbnz x20, #SM_B_IMPORT, 11f
    ADDR x0, sy_f_skip_inv
    ADDR x1, sy_ev_skip_only
    mov x2, #sy_ev_skip_only_len
    bl SYM(error_validation)
    b .Lvma_ret
11: // 2. skip_invalid_records && (force || rebuild || rename_prefix)
    mov x9, #((1 << SO_B_FORCE) | (1 << SO_B_REBUILD) | (1 << SO_B_RENAME_PFX))
    tst x21, x9
    b.eq 2f
    ADDR x0, sy_f_skip_inv
    ADDR x1, sy_ev_skip_comb
    mov x2, #sy_ev_skip_comb_len
    bl SYM(error_validation)
    b .Lvma_ret

2:  // 3. dry_run && !(reconcile || reconcile_additive || migrate)
    tbz x21, #SO_B_DRY_RUN, 3f
    mov x9, #((1 << SM_B_RECONCILE) | (1 << SM_B_REC_ADD) | (1 << SM_B_MIGRATE))
    tst x20, x9
    b.ne 3f
    ADDR x0, sy_f_dry_run
    ADDR x1, sy_ev_dry_run
    mov x2, #sy_ev_dry_run_len
    bl SYM(error_validation)
    b .Lvma_ret

3:  // 4. apply && !(reconcile_additive || migrate)
    tbz x21, #SO_B_APPLY, 4f
    mov x9, #((1 << SM_B_REC_ADD) | (1 << SM_B_MIGRATE))
    tst x20, x9
    b.ne 31f
    ADDR x0, sy_f_apply
    ADDR x1, sy_ev_apply
    mov x2, #sy_ev_apply_len
    bl SYM(error_validation)
    b .Lvma_ret
31: // 5. apply && !expect_plan_sha256
    tbnz x21, #SO_B_HAS_EPSHA, 4f
    ADDR x0, sy_f_expect_sha
    ADDR x1, sy_ev_apply_sha
    mov x2, #sy_ev_apply_sha_len
    bl SYM(error_validation)
    b .Lvma_ret

4:  // 6. expect_plan_sha256 && !is_lower_hex64
    tbz x21, #SO_B_HAS_EPSHA, 5f
    ldp x0, x1, [x19, #SY_EXPECT_SHA]
    bl sy_is_lower_hex64
    cbnz x0, 5f
    ADDR x0, sy_f_expect_sha
    ADDR x1, sy_ev_sha_hex
    mov x2, #sy_ev_sha_hex_len
    bl SYM(error_validation)
    b .Lvma_ret

5:  // 7. reconcile_additive irrelevant flags & resolve_source_ids check
    tbz x20, #SM_B_REC_ADD, 6f
    tbz x21, #SO_B_HAS_EPAR, 501f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_epar
    mov x2, #sy_fn_epar_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
501: tbz x21, #SO_B_FORCE, 502f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_force
    mov x2, #sy_fn_force_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
502: tbz x21, #SO_B_FORCE_DB, 503f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_force_db
    mov x2, #sy_fn_force_db_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
503: tbz x21, #SO_B_FORCE_JSONL, 504f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_force_jsonl
    mov x2, #sy_fn_force_jsonl_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
504: tbz x21, #SO_B_MANIFEST, 505f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_manifest
    mov x2, #sy_fn_manifest_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
505: tbz x21, #SO_B_HAS_EPOL, 506f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_epol
    mov x2, #sy_fn_epol_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
506: tbz x21, #SO_B_HAS_ORPHANS, 507f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_orphans
    mov x2, #sy_fn_orphans_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
507: tbz x21, #SO_B_RENAME_PFX, 508f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_rename
    mov x2, #sy_fn_rename_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
508: tbz x21, #SO_B_REBUILD, 509f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_rebuild
    mov x2, #sy_fn_rebuild_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
509: tbz x21, #SO_B_HAS_WPAR, 510f
    ADDR x0, sy_f_rec_add
    ADDR x1, sy_fn_wpar
    mov x2, #sy_fn_wpar_len
    ADDR x3, sy_ev_not_add
    mov x4, #sy_ev_not_add_len
    bl sy_val_irrel
    b .Lvma_ret
510: // Check resolve_source_ids unique, nonblank, trimmed
    ldr x22, [x19, #SY_RSID_CNT]
    cbz x22, 6f
    ldr x23, [x19, #SY_RSID_PTR]
    mov x24, #0
511: cmp x24, x22
    b.hs 6f
    ldr x0, [x23, x24, lsl #3]
    bl sy_c_len
    cbz x0, 515f
    mov x1, x0
    ldr x0, [x23, x24, lsl #3]
    add x2, sp, #64
    bl sy_trim_uni
    ldr x9, [sp, #72]
    cbz x9, 515f
    ldr x0, [x23, x24, lsl #3]
    bl sy_c_len
    ldr x9, [sp, #72]
    cmp x9, x0
    b.ne 515f
    // Check duplicate against 0..x24-1
    mov x9, #0
512: cmp x9, x24
    b.hs 514f
    ldr x0, [x23, x9, lsl #3]
    ldr x1, [x23, x24, lsl #3]
    str x9, [sp, #64]
    bl SYM(c_equal)
    ldr x9, [sp, #64]
    cbnz x0, 515f
    add x9, x9, #1
    b 512b
514: add x24, x24, #1
    b 511b
515: ADDR x0, sy_f_rsid
    ADDR x1, sy_ev_rsid
    mov x2, #sy_ev_rsid_len
    bl SYM(error_validation)
    b .Lvma_ret

6:  // 8. migrate_source_repo_path irrelevant flags
    tbz x20, #SM_B_MIGRATE, 7f
    tbz x21, #SO_B_FORCE, 601f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_force
    mov x2, #sy_fn_force_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
601: tbz x21, #SO_B_FORCE_DB, 602f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_force_db
    mov x2, #sy_fn_force_db_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
602: tbz x21, #SO_B_FORCE_JSONL, 603f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_force_jsonl
    mov x2, #sy_fn_force_jsonl_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
603: tbz x21, #SO_B_MANIFEST, 604f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_manifest
    mov x2, #sy_fn_manifest_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
604: tbz x21, #SO_B_HAS_EPOL, 605f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_epol
    mov x2, #sy_fn_epol_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
605: tbz x21, #SO_B_HAS_ORPHANS, 606f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_orphans
    mov x2, #sy_fn_orphans_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
606: tbz x21, #SO_B_RENAME_PFX, 607f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_rename
    mov x2, #sy_fn_rename_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
607: tbz x21, #SO_B_REBUILD, 608f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_rebuild
    mov x2, #sy_fn_rebuild_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
608: tbz x21, #SO_B_SKIP_INV, 609f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_skip_inv
    mov x2, #sy_fn_skip_inv_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret
609: tbz x21, #SO_B_HAS_RSID, 7f
    ADDR x0, sy_f_migrate
    ADDR x1, sy_fn_rsid
    mov x2, #sy_fn_rsid_len
    ADDR x3, sy_ev_not_mig
    mov x4, #sy_ev_not_mig_len
    bl sy_val_irrel
    b .Lvma_ret

7:  // 9-10. Count set mode bits (must be == 1)
    mov x9, x20
    mov x10, #0
71: cbz x9, 72f
    and x11, x9, #1
    add x10, x10, x11
    lsr x9, x9, #1
    b 71b
72: cmp x10, #1
    b.eq 8f
    b.hi 73f
    ADDR x0, sy_f_mode
    ADDR x1, sy_ev_mode_0
    mov x2, #sy_ev_mode_0_len
    bl SYM(error_validation)
    b .Lvma_ret
73: ADDR x0, sy_f_mode
    ADDR x1, sy_ev_mode_gt1
    mov x2, #sy_ev_mode_gt1_len
    bl SYM(error_validation)
    b .Lvma_ret

8:  // 11. reconcile checks
    tbz x20, #SM_B_RECONCILE, 81f
    tbz x21, #SO_B_FORCE, 801f
    ADDR x0, sy_f_force
    ADDR x1, sy_ev_rec_force
    mov x2, #sy_ev_rec_force_len
    bl SYM(error_validation)
    b .Lvma_ret
801: tbz x21, #SO_B_RENAME_PFX, 802f
    ADDR x0, sy_f_rename_pfx
    ADDR x1, sy_ev_rec_ren
    mov x2, #sy_ev_rec_ren_len
    bl SYM(error_validation)
    b .Lvma_ret
802: tbz x21, #SO_B_HAS_ORPHANS, 81f
    ADDR x0, sy_f_orphans
    ADDR x1, sy_ev_rec_orph
    mov x2, #sy_ev_rec_orph_len
    bl SYM(error_validation)
    b .Lvma_ret

81: // 12. witness && witness_chunk_lines == 0
    tbz x20, #SM_B_WITNESS, 82f
    tbz x21, #SO_B_HAS_WCHUNK, 82f
    ldr x9, [x19, #SY_WIT_CHUNK]
    cbnz x9, 82f
    ADDR x0, sy_f_wchunk
    ADDR x1, sy_ev_wchunk
    mov x2, #sy_ev_wchunk_len
    bl SYM(error_validation)
    b .Lvma_ret

82: // 13. witness_parallelism == 0
    tbz x21, #SO_B_HAS_WPAR, 83f
    ldr x9, [x19, #SY_WIT_PAR]
    cbnz x9, 83f
    ADDR x0, sy_f_wpar
    ADDR x1, sy_ev_wpar
    mov x2, #sy_ev_wpar_len
    bl SYM(error_validation)
    b .Lvma_ret

83: // 14. export_parallelism == 0
    tbz x21, #SO_B_HAS_EPAR, 84f
    ldr x9, [x19, #SY_EXP_PAR]
    cbnz x9, 84f
    ADDR x0, sy_f_epar
    ADDR x1, sy_ev_epar
    mov x2, #sy_ev_epar_len
    bl SYM(error_validation)
    b .Lvma_ret

84: // 15. rebuild && !import_only
    tbz x21, #SO_B_REBUILD, 85f
    tbnz x20, #SM_B_IMPORT, 85f
    ADDR x0, sy_f_rebuild
    ADDR x1, sy_ev_rebuild
    mov x2, #sy_ev_rebuild_len
    bl SYM(error_validation)
    b .Lvma_ret

85: // 16. (force_db || force_jsonl) && !merge
    mov x9, #((1 << SO_B_FORCE_DB) | (1 << SO_B_FORCE_JSONL))
    tst x21, x9
    b.eq 89f
    tbnz x20, #SM_B_MERGE, 86f
    ADDR x0, sy_f_mres
    ADDR x1, sy_ev_mres_only
    mov x2, #sy_ev_mres_only_len
    bl SYM(error_validation)
    b .Lvma_ret
86: // 17. force_db && force_jsonl
    tbz x21, #SO_B_FORCE_DB, 87f
    tbz x21, #SO_B_FORCE_JSONL, 87f
    ADDR x0, sy_f_mres
    ADDR x1, sy_ev_mres_both
    mov x2, #sy_ev_mres_both_len
    bl SYM(error_validation)
    b .Lvma_ret
87: // 18. force && (force_db || force_jsonl)
    tbz x21, #SO_B_FORCE, 89f
    ADDR x0, sy_f_force
    ADDR x1, sy_ev_force_mres
    mov x2, #sy_ev_force_mres_len
    bl SYM(error_validation)
    b .Lvma_ret

89: mov x0, #-2                     // valid!
.Lvma_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_validate_error_policy(x0=SYNC_CTX *sc) -> -2 if valid (sets SY_POLICY_CANON), else error_validation exit status.
sy_validate_error_policy:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x19, #SY_POLICY_RAW]
    cbnz x20, 1f
    ADDR x9, sy_s_strict
    mov x10, #6
    stp x9, x10, [x19, #SY_POLICY_CANON]
    b 8f
1:  mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_strict
    bl sy_str_eq_lower_c
    cbnz x0, 21f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_best_effort
    bl sy_str_eq_lower_c
    cbnz x0, 22f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_best_under
    bl sy_str_eq_lower_c
    cbnz x0, 22f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_best
    bl sy_str_eq_lower_c
    cbnz x0, 22f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_partial
    bl sy_str_eq_lower_c
    cbnz x0, 23f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_req_core
    bl sy_str_eq_lower_c
    cbnz x0, 24f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_req_under
    bl sy_str_eq_lower_c
    cbnz x0, 24f
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_s_core
    bl sy_str_eq_lower_c
    cbnz x0, 24f
    // Invalid policy -> "Invalid error policy: <lower>. Must be one of: strict, best-effort, partial, required-core"
    mov x9, #sy_ev_epol_pfx_len
    mov x10, #sy_ev_epol_sfx_len
    add x9, x9, x10
    add x0, x9, x21
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, sy_ev_epol_pfx
    mov x2, #sy_ev_epol_pfx_len
    bl sy_memcpy
    // Copy lowercased raw policy
    mov x9, #0
3:  cmp x9, x21
    b.hs 4f
    ldrb w10, [x20, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 31f
    add w10, w10, #32
31: strb w10, [x0], #1
    add x9, x9, #1
    b 3b
4:  ADDR x1, sy_ev_epol_sfx
    mov x2, #sy_ev_epol_sfx_len
    bl sy_memcpy
    sub x2, x0, x22
    ADDR x0, sy_f_epol
    mov x1, x22
    bl SYM(error_validation)
    b 9f
21: ADDR x9, sy_s_strict
    mov x10, #6
    b 7f
22: ADDR x9, sy_s_best_effort
    mov x10, #11
    b 7f
23: ADDR x9, sy_s_partial
    mov x10, #7
    b 7f
24: ADDR x9, sy_s_req_core
    mov x10, #13
7:  stp x9, x10, [x19, #SY_POLICY_CANON]
8:  mov x0, #-2
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret


// ============================================================================
// SECTION 3: DB/PAGER helpers and `sync --flush-only`
// ============================================================================

// sy_meta_walk_cb(x0=const DB_ROW *row, x1=void *ctx [SY_META_REC *]) -> 0 or NOT_MINE
sy_meta_walk_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]: DB_VAL[2] (48 bytes)
    mov x19, x1                     // SY_META_REC *m
    add x1, sp, #48
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(48 + DV_PTR)]  // key.p, key.n
    ldr x9, [sp, #(48 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.eq 1f
    // Non-TEXT value (e.g. NULL): still check sync_merge_pending_v1 / v2!
    mov x22, #0
    str xzr, [sp, #96]
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_mp1
    mov x3, #sy_mk_mp1_len
    bl sy_str_eq
    cbnz x0, .Lmw_mp1
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_mp2
    mov x3, #sy_mk_mp2_len
    bl sy_str_eq
    cbnz x0, .Lmw_mp2
    b 8f
1:  ldp x22, x9, [sp, #(48 + DV_SIZE + DV_PTR)] // val.p, val.n
    str x9, [sp, #96]               // val.n saved in [sp, #96]

    // Match metadata keys
    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_last_exp
    mov x3, #sy_mk_last_exp_len
    bl sy_str_eq
    cbnz x0, .Lmw_lexp

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_last_imp
    mov x3, #sy_mk_last_imp_len
    bl sy_str_eq
    cbnz x0, .Lmw_limp

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_nflush
    mov x3, #sy_mk_nflush_len
    bl sy_str_eq
    cbnz x0, .Lmw_nflush

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_unimp
    mov x3, #sy_mk_unimp_len
    bl sy_str_eq
    cbnz x0, .Lmw_unimp

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_chash
    mov x3, #sy_mk_chash_len
    bl sy_str_eq
    cbnz x0, .Lmw_chash

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_rhashes
    mov x3, #sy_mk_rhashes_len
    bl sy_str_eq
    cbnz x0, .Lmw_rhashes

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_rver
    mov x3, #sy_mk_rver_len
    bl sy_str_eq
    cbnz x0, .Lmw_rver

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_purged
    mov x3, #sy_mk_purged_len
    bl sy_str_eq
    cbnz x0, .Lmw_purged

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_omitted
    mov x3, #sy_mk_omitted_len
    bl sy_str_eq
    cbnz x0, .Lmw_omitted

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_mp1
    mov x3, #sy_mk_mp1_len
    bl sy_str_eq
    cbnz x0, .Lmw_mp1

    mov x0, x20
    mov x1, x21
    ADDR x2, sy_mk_mp2
    mov x3, #sy_mk_mp2_len
    bl sy_str_eq
    cbnz x0, .Lmw_mp2
    b 8f

.Lmw_lexp:
    ldr x10, [x19, #SM_LAST_EXPORT]
    cbz x10, 1f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_DUP_META)
    str x11, [x19, #SM_FLAGS]
1:  ldr x9, [sp, #96]
    cbz x9, 8f
    stp x22, x9, [x19, #SM_LAST_EXPORT]
    b 8f

.Lmw_limp:
    ldr x10, [x19, #SM_LAST_IMPORT]
    cbz x10, 2f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_DUP_META)
    str x11, [x19, #SM_FLAGS]
2:  ldr x9, [sp, #96]
    cbz x9, 8f
    stp x22, x9, [x19, #SM_LAST_IMPORT]
    b 8f

.Lmw_nflush:
    mov x0, x22
    ldr x1, [sp, #96]
    ADDR x2, sy_s_true
    mov x3, #4
    bl sy_str_eq
    cbz x0, 8f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_NEEDS_FLUSH)
    str x11, [x19, #SM_FLAGS]
    b 8f

.Lmw_unimp:
    mov x0, x22
    ldr x1, [sp, #96]
    ADDR x2, sy_s_true
    mov x3, #4
    bl sy_str_eq
    cbz x0, 8f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_UNIMPORTED)
    str x11, [x19, #SM_FLAGS]
    b 8f

.Lmw_chash:
    ldr x9, [sp, #96]
    cbz x9, 8f
    stp x22, x9, [x19, #SM_STORED_HASH]
    b 8f

.Lmw_rhashes:
    ldr x9, [sp, #96]
    stp x22, x9, [x19, #SM_ROW_HASHES]
    cbz x9, 8f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_HAS_ROW_H)
    str x11, [x19, #SM_FLAGS]
    b 8f

.Lmw_rver:
    mov x0, x22
    ldr x1, [sp, #96]
    ADDR x2, sy_s_one
    mov x3, #1
    bl sy_str_eq
    cbz x0, 8f
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_REC_VER_1)
    str x11, [x19, #SM_FLAGS]
    b 8f

.Lmw_purged:
    ldr x9, [sp, #96]
    stp x22, x9, [x19, #SM_PURGED_RAW]
    b 8f

.Lmw_omitted:
    ldr x9, [sp, #96]
    stp x22, x9, [x19, #SM_OMITTED_RAW]
    b 8f

.Lmw_mp1:
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_MERGE_PEND)
    str x11, [x19, #SM_FLAGS]
    ldr x10, [x19, #SM_MP_V1_CNT]
    cbnz x10, 81f
    ldr x9, [sp, #96]
    stp x22, x9, [x19, #SM_MP_V1_VAL]
81: add x10, x10, #1
    str x10, [x19, #SM_MP_V1_CNT]
    b 8f

.Lmw_mp2:
    ldr x11, [x19, #SM_FLAGS]
    orr x11, x11, #(1 << SF_B_MERGE_PEND)
    str x11, [x19, #SM_FLAGS]
    ldr x10, [x19, #SM_MP_V2_CNT]
    cbnz x10, 82f
    ldr x9, [sp, #96]
    stp x22, x9, [x19, #SM_MP_V2_VAL]
82: add x10, x10, #1
    str x10, [x19, #SM_MP_V2_CNT]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sy_dirty_walk_cb(x0=const DB_ROW *row, x1=void *ctx [SY_META_REC *]) -> 0 or NOT_MINE
sy_dirty_walk_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL (24 bytes)
    // [sp, #56..79]: SV scratch mapped directly onto SM_DIRTY_IDS/CNT/CAP? No: grow SM_DIRTY_IDS directly!
    mov x19, x1                     // m
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [x19, #SM_DIRTY_CNT]   // cnt, ptr
    ldr x11, [x19, #SM_DIRTY_CAP]
    cmp x9, x11
    b.lo 2f
    lsl x11, x11, #1
    mov x12, #16
    cmp x11, x12
    csel x11, x11, x12, hs
    str x11, [x19, #SM_DIRTY_CAP]
    lsl x0, x11, #4
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x1, [x19, #SM_DIRTY_IDS]
    ldr x2, [x19, #SM_DIRTY_CNT]
    lsl x2, x2, #4
    bl sy_memcpy
    str x20, [x19, #SM_DIRTY_IDS]
    mov x10, x20
    ldr x9, [x19, #SM_DIRTY_CNT]
2:  lsl x11, x9, #4
    add x11, x10, x11
    ldp x12, x13, [sp, #(32 + DV_PTR)]
    stp x12, x13, [x11]
    add x9, x9, #1
    str x9, [x19, #SM_DIRTY_CNT]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_abs_jsonl_path(x0=SETUP *setup, x1=STR *out): canonical absolute path to setup->jsonl (required by error_jsonl).
sy_abs_jsonl_path:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR canon_dir
    mov x19, x0                     // setup
    mov x20, x1                     // out
    ldp x21, x22, [x19, #SU_JSONL]
    cbz x22, 1f
    ldrb w9, [x21]
    CMP_ABS x21, w9
    b.ne 1f
    // Already absolute
    stp x21, x22, [x20]
    b 9f
1:  // Find basename of setup->jsonl (after last '/')
    mov x9, x22
2:  cbz x9, 3f
    sub x9, x9, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.ne 2b
    add x21, x21, x9                // points to "/basename"
    sub x22, x22, x9                // len of "/basename"
    b 4f
3:  // No slash -> default "/issues.jsonl"
    ADDR x21, sy_suf_slash_jsonl
    mov x22, #13
4:  ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbz x0, 5f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #48]
5:  ldr x9, [sp, #56]
    add x0, x9, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    ldp x1, x2, [sp, #48]
    bl sy_memcpy
    mov x1, x21
    mov x2, x22
    bl sy_memcpy
    strb wzr, [x0]
    sub x10, x0, x9
    stp x9, x10, [x20]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_check_db_trees(x0=DB *db, x1=is_flush) -> 0 ok, NOT_MINE corrupt
// Walks the exact B-trees required by store.rt::needs_table & needs_index for Use::Status / Use::Flush.
sy_check_db_trees:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // db
    mov x20, x1                     // is_flush
    // sqlite_sequence (table)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    // idx_metadata_key (index)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    // sqlite_autoindex_dirty_issues_1 (index)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    cbz x20, 8f
    // idx_dirty_issues_marked_at (index)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_MARKED]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    // Use::Flush additionally requires sqlite_autoindex_issues_1 and issues table
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19                     // and it takes new pages from the list of free ones
    mov x1, #0
    bl SYM(trees_check)
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_check_orphan_unmakeable(x0=SETUP *setup, x1=has_file) -> 0 ok to create DB, NOT_MINE if orphaned/unmakeable
sy_check_orphan_unmakeable:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // setup
    mov x20, x1                     // has_file
    // Check orphaned -wal (>32 bytes or non-regular) and -journal (>0 bytes or non-regular)
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_wal
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 1f
    tbnz x0, #63, 9f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 9f
    ldr x10, [sp, #(48 + STAT_SIZE_OFF)]
    cmp x10, #32
    b.hi 9f
1:  ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_journal
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 9f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 9f
    ldr x10, [sp, #(48 + STAT_SIZE_OFF)]
    cbnz x10, 9f
2:  // Check leftover sidecars that block creating a DB (shm, wal-cert, wal-cert-head, ns-gate, ns-use, mig-state).
    // When has_file != 0 (SU_HAS_JSONL), br moves readable regular & non-regular orphans into .br_recovery/*.bak!
    cbnz x20, 25f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_shm
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f                         // leftover -shm -> orphan/recovery needed -> NOT_MINE
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_wal_cert
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_wal_cert_head
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_gate
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_use
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_mig_state
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
25: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// sy_find_bypass_pos(x0=line_p, x1=line_n) -> x0 = byte offset of ',' before due_at/defer_until/external_ref/source_system/source_repo, or NOT_MINE
sy_find_bypass_pos:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // base
    cmp x1, #2
    b.lo 9f
    add x20, x0, x1                 // end_ptr
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne 9f
    add x21, x19, #1                // cur_ptr after '{'
    mov x24, #0                     // comma_ptr
1:  cmp x21, x20
    b.hs 9f
    ldrb w9, [x21]
    cmp w9, #'}'
    b.eq 9f
    cmp w9, #','
    b.ne 2f
    mov x24, x21
    add x21, x21, #1
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x21]
2:  cmp w9, #'"'
    b.ne 9f
    add x22, x21, #1                // key_start ptr
    mov x0, x21
    mov x1, x20
    mov x2, #0
    bl sy_j_skip_val
    cbz x0, 9f
    sub x23, x0, #1                 // closing '"' ptr
    mov x21, x0                     // cur_ptr after closing '"'
    sub x23, x23, x22               // key_len
    cbz x24, 3f
    mov x0, x22
    mov x1, x23
    ADDR x2, sy_fk_due
    mov x3, #sy_fk_due_len
    bl sy_str_eq
    cbnz x0, 8f
    mov x0, x22
    mov x1, x23
    ADDR x2, sy_fk_defer
    mov x3, #sy_fk_defer_len
    bl sy_str_eq
    cbnz x0, 8f
    mov x0, x22
    mov x1, x23
    ADDR x2, sy_fk_extref
    mov x3, #sy_fk_extref_len
    bl sy_str_eq
    cbnz x0, 8f
    mov x0, x22
    mov x1, x23
    ADDR x2, sy_fk_srcsys
    mov x3, #sy_fk_srcsys_len
    bl sy_str_eq
    cbnz x0, 8f
    mov x0, x22
    mov x1, x23
    ADDR x2, sy_fk_srcrepo
    mov x3, #sy_fk_srcrepo_len
    bl sy_str_eq
    cbnz x0, 8f
3:  cmp x21, x20
    b.hs 9f
    ldrb w9, [x21]
    cmp w9, #':'
    b.ne 9f
    add x21, x21, #1
    mov x0, x21
    mov x1, x20
    mov x2, #0
    bl sy_j_skip_val
    cbz x0, 9f
    mov x21, x0
    b 1b
8:  sub x0, x24, x19                // byte offset of ','
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_close_meta_cb(x0=const DB_ROW *row, x1=void *ctx [SY_META_REC *]) -> 0 or NOT_MINE
sy_close_meta_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..231]: DB_VAL[7] (168 bytes): issue_id(0), ..., bypassed_policy(4), bypass_reason(5), policy_gates_fired(6)
    mov x19, x1                     // m
    add x1, sp, #64
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    // Only bypassed_policy == INT(1)
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 8f
    // col 0 = issue_id (TEXT)
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // Render extra suffix into g_ctx scratch out buffer
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    SY_PUT sy_by_pol
    // col 5 = bypass_reason (TEXT, even if empty!)
    ldr x9, [sp, #(64 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    SY_PUT sy_by_reason
    ldp x0, x1, [sp, #(64 + 5 * DV_SIZE + DV_PTR)]
    bl SYM(out_quoted)
1:  // col 6 = policy_gates_fired (TEXT -> raw JSON array)
    ldr x9, [sp, #(64 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    SY_PUT sy_by_gates
    ldp x0, x1, [sp, #(64 + 6 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
2:  // Capture extra into arena and restore CTX_OUT_LEN
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21                // extra_len
    str x21, [x20, #CTX_OUT_LEN]
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // extra_ptr
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl sy_memcpy
    // Append (id, extra) to m->bypass array
    ldp x9, x10, [x19, #SM_BYPASS_PTR]  // ptr, cnt
    ldr x11, [x19, #SM_BYPASS_CAP]
    cmp x10, x11
    b.lo 3f
    lsl x11, x11, #1
    mov x12, #8
    cmp x11, x12
    csel x11, x11, x12, hs
    str x11, [x19, #SM_BYPASS_CAP]
    lsl x0, x11, #5                 // * 32
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x19, #SM_BYPASS_PTR]
    ldr x2, [x19, #SM_BYPASS_CNT]
    lsl x2, x2, #5
    bl sy_memcpy
    str x24, [x19, #SM_BYPASS_PTR]
    mov x9, x24
    ldr x10, [x19, #SM_BYPASS_CNT]
3:  lsl x11, x10, #5
    add x11, x9, x11
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    stp x0, x1, [x11, #BY_ID]
    stp x23, x22, [x11, #BY_EXTRA]
    add x10, x10, #1
    str x10, [x19, #SM_BYPASS_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// sy_issue_count_cb(x0=const DB_ROW *row, x1=void *ctx [SY_META_REC *]) -> 0 or NOT_MINE
sy_issue_count_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL col 0 (id)
    // [sp, #56..79]: DB_VAL col 33 (ephemeral)
    mov x19, x0                     // row
    mov x20, x1                     // m
    ldr x9, [x20, #SM_ROWS_CNT]
    add x9, x9, #1
    str x9, [x20, #SM_ROWS_CNT]
    // Check col 33 (ephemeral == 1 -> not outgoing)
    mov x0, x19
    mov x1, #33
    add x2, sp, #56
    bl SYM(record_column)
    cbnz x0, 1f
    ldr x9, [sp, #(56 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x9, [sp, #(56 + DV_INT)]
    cmp x9, #1
    b.eq 8f                         // ephemeral -> not outgoing
1:  mov x0, x19
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    bl sy_has_wisp
    cbnz x0, 8f
    ldr x9, [x20, #SM_OUTGOING_CNT]
    add x9, x9, #1
    str x9, [x20, #SM_OUTGOING_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_read_db_meta(x0=DB *db, x1=SY_META_REC *m) -> 0 ok, NOT_MINE on bad table/index (strict dirty_issues)
sy_read_db_meta:
    mov x2, #0
    b sy_read_db_meta_ex

// sy_read_db_meta_ex(x0=DB *db, x1=SY_META_REC *m, x2=allow_dirty_idx) -> 0 ok, NOT_MINE on bad table/index
sy_read_db_meta_ex:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // m
    mov x21, x2                     // allow_dirty_idx
    // Check critical roots exist and are valid B-trees
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    // Walk metadata
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, sy_meta_walk_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_DUP_META, 9f
    tbz x9, #SF_B_REC_VER_1, 1f
    orr x9, x9, #(1 << SF_B_RECEIPTED)
    str x9, [x20, #SM_FLAGS]
1:  // Walk dirty_issues (for sync --status, SELECT COUNT(*) uses sqlite_autoindex_dirty_issues_1 if table root is corrupt)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DIRTY]
    ADDR x2, sy_dirty_walk_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbz x0, 15f
    cbz x21, 9f
    stp xzr, xzr, [x20, #SM_DIRTY_CNT]
    str xzr, [x20, #SM_DIRTY_CAP]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
    ADDR x2, sy_dirty_walk_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
15: // Walk close_metadata (optional)
    ldr w1, [x19, #DB_ROOT_CLOSE_META]
    cbz w1, 8f
    mov x0, x19
    ADDR x2, sy_close_meta_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_cmt_walk_cb(x0=const DB_ROW *row, x1=void *ctx: {SET* set, RC* buf, u64 cnt, u64 cap}) -> 0 or NOT_MINE
sy_cmt_walk_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120 bytes): id, issue_id, author, text, created_at
    mov x19, x0                     // DB_ROW *
    mov x20, x1                     // acc *
    add x1, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // col 1 = issue_id (TEXT)
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x20, #0]               // SET *
    ldp x1, x2, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl SYM(set_find)
    tbnz x0, #63, 8f                // comment for unknown issue -> skip
    mov x21, x0                     // issue idx
    // Grow RC buf if needed
    ldp x9, x10, [x20, #8]          // buf, cnt
    ldr x11, [x20, #24]             // cap
    cmp x10, x11
    b.lo 2f
    lsl x11, x11, #1
    mov x12, #32
    cmp x11, x12
    csel x11, x11, x12, hs
    str x11, [x20, #24]
    mov x12, #RC_SIZE
    mul x0, x11, x12
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x20, #8]
    ldr x2, [x20, #16]
    mov x12, #RC_SIZE
    mul x2, x2, x12
    bl sy_memcpy
    str x22, [x20, #8]
    mov x9, x22
    ldr x10, [x20, #16]
2:  mov x12, #RC_SIZE
    madd x22, x10, x12, x9          // RC *dst
    add x10, x10, #1
    str x10, [x20, #16]
    // C_NUMBER = rowid (col 0 is INTEGER PRIMARY KEY -> NULL in payload, real value in DR_ROWID!)
    ldr x9, [x19, #DR_ROWID]
    str x9, [x22, #C_NUMBER]
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #C_ISSUE_ID]
    // col 2 = author
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #C_AUTHOR]
    // col 3 = text
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #C_TEXT]
    // col 4 = created_at
    add x0, sp, #(48 + 4 * DV_SIZE)
    mov x1, #1
    bl SYM(row_date_usual)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #C_CREATED_AT]
    str x21, [x22, #RC_IDX]
    // Bump issue->ncomments (will reset and fill in pass 2)
    ldr x9, [x20, #0]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x21, x10, x9
    ldr w10, [x9, #I_NCOMMENTS]
    add w10, w10, #1
    str w10, [x9, #I_NCOMMENTS]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// sy_load_comments(x0=DB *db, x1=SET *set) -> 0 ok, NOT_MINE on error
sy_load_comments:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: acc = {SET*, RC*, cnt, cap}
    mov x19, x0
    mov x20, x1
    str x20, [sp, #48]
    str xzr, [sp, #56]
    stp xzr, xzr, [sp, #64]
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    cbz w1, 8f
    mov x0, x19
    ADDR x2, sy_cmt_walk_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldp x21, x22, [sp, #56]         // rc_buf, rc_cnt
    cbz x22, 8f
    // Allocate total COMMENT_SIZE * rc_cnt in arena and slice per issue
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]   // issues, n_issues
1:  cbz x10, 2f
    str x0, [x9, #I_COMMENTS]
    ldr w11, [x9, #I_NCOMMENTS]
    str wzr, [x9, #I_NCOMMENTS]
    mov x12, #COMMENT_SIZE
    madd x0, x11, x12, x0
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  // Distribute RC entries to their issues
    mov x9, #0
3:  cmp x9, x22
    b.hs 8f
    mov x10, #RC_SIZE
    madd x11, x9, x10, x21          // &rc[i]
    ldr x12, [x11, #RC_IDX]
    ldr x13, [x20, #S_ISSUES]
    mov x14, #ISSUE_SIZE
    madd x13, x12, x14, x13         // &issues[idx]
    ldr x14, [x13, #I_COMMENTS]
    ldr w15, [x13, #I_NCOMMENTS]
    add w16, w15, #1
    str w16, [x13, #I_NCOMMENTS]
    mov x16, #COMMENT_SIZE
    madd x14, x15, x16, x14         // COMMENT *dst
    // Copy COMMENT_SIZE (96 bytes)
    ldp x0, x1, [x11, #0]
    stp x0, x1, [x14, #0]
    ldp x0, x1, [x11, #16]
    stp x0, x1, [x14, #16]
    ldp x0, x1, [x11, #32]
    stp x0, x1, [x14, #32]
    ldp x0, x1, [x11, #48]
    stp x0, x1, [x14, #48]
    ldp x0, x1, [x11, #64]
    stp x0, x1, [x14, #64]
    ldp x0, x1, [x11, #80]
    stp x0, x1, [x14, #80]
    add x9, x9, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sy_pager_view(x0=PAGER *pager, x1=DB *orig_db, x2=DB *view_out): overlays dirty pager pages onto orig_db.
sy_pager_view:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // orig_db
    mov x21, x2                     // view_out
    // Copy DB_SIZE (256 bytes)
    mov x0, x21
    mov x1, x20
    mov x2, #DB_SIZE
    bl sy_memcpy
    ldr w22, [x19, #PG_PAGE_COUNT]
    str x22, [x21, #DB_PAGE_COUNT]
    add x0, x22, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #DB_WAL_TABLE]
    ldr w9, [x21, #DB_FLAGS]
    orr w9, w9, #DBF_HAS_WAL
    str w9, [x21, #DB_FLAGS]
    // Copy orig_db->wal_table[1..min(orig_pc, cur_pc)]
    ldr x10, [x20, #DB_WAL_TABLE]
    cbz x10, 2f
    ldr x11, [x20, #DB_PAGE_COUNT]
    cmp x11, x22
    csel x11, x22, x11, hi
    mov x12, #1
1:  cmp x12, x11
    b.hi 2f
    ldr x13, [x10, x12, lsl #3]
    str x13, [x0, x12, lsl #3]
    add x12, x12, #1
    b 1b
2:  // Overlay pager->pages[pgno] for each dirty page
    ldr x10, [x19, #PG_DIRTY]
    ldr w11, [x19, #PG_NDIRTY]
    ldr x12, [x19, #PG_PAGES]
    mov x13, #0
3:  cmp x13, x11
    b.hs 4f
    ldr w14, [x10, x13, lsl #2]     // pgno
    cmp x14, x22
    b.hi 31f
    ldr x15, [x12, x14, lsl #3]
    cbz x15, 31f
    str x15, [x0, x14, lsl #3]
31: add x13, x13, #1
    b 3b
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_meta_find_cb(x0=const DB_ROW *row, x1=void *ctx: {STR key, i64 rowid_out, u64 found})
sy_meta_find_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #24]              // already found?
    cbnz x9, 8f
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ldp x2, x3, [x20, #0]
    bl sy_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    mov x9, #1
    str x9, [x20, #24]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_pager_meta_upsert(x0=PAGER *, x1=DB *orig_db, x2=key_p, x3=key_n, x4=val_p, x5=val_n) -> 0 or NOT_MINE
sy_pager_meta_upsert:
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]:   find ctx {STR key, i64 rowid, u64 found}
    // [sp, #96..143]:  DB_VAL[2] (48 bytes)
    // [sp, #144..159]: STR rec
    // [sp, #160..167]: i64 new_rowid
    // [sp, #176..431]: DB view (256 bytes)
    mov x19, x0                     // pager
    mov x20, x1                     // orig_db
    mov x21, x2                     // key_p
    mov x22, x3                     // key_n
    mov x23, x4                     // val_p
    mov x24, x5                     // val_n
    // Build table record [TEXT(key), TEXT(val)]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(96 + DV_TYPE)]
    stp x21, x22, [sp, #(96 + DV_PTR)]
    str x9, [sp, #(96 + DV_SIZE + DV_TYPE)]
    stp x23, x24, [sp, #(96 + DV_SIZE + DV_PTR)]
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    // Build live view and find existing key rowid
    mov x0, x19
    mov x1, x20
    add x2, sp, #176
    bl sy_pager_view
    stp x21, x22, [sp, #64]
    stp xzr, xzr, [sp, #80]
    add x0, sp, #176
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, sy_meta_find_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #88]               // found?
    cbz x9, 2f
    // Update in place (idx_metadata_key untouched!)
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_METADATA]
    ldr x2, [sp, #80]
    add x3, sp, #144
    bl SYM(table_put)
    b 10f
2:  // Insert new row + idx_metadata_key
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_METADATA]
    add x2, sp, #160
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    add x9, x9, #1
    str x9, [sp, #160]
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_METADATA]
    mov x2, x9
    add x3, sp, #144
    bl SYM(table_put)
    cbnz x0, 9f
    // Build index key [TEXT(key), INT(new_rowid)]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(96 + DV_TYPE)]
    stp x21, x22, [sp, #(96 + DV_PTR)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(96 + DV_SIZE + DV_TYPE)]
    ldr x10, [sp, #160]
    str x10, [sp, #(96 + DV_SIZE + DV_INT)]
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    add x2, sp, #144
    bl SYM(index_put)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret

// sy_pager_meta_delete(x0=PAGER *, x1=DB *orig_db, x2=key_p, x3=key_n) -> 0 or NOT_MINE
sy_pager_meta_delete:
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]:   find ctx
    // [sp, #80..127]:  DB_VAL[2]
    // [sp, #128..143]: STR idx_rec
    // [sp, #160..415]: DB view (256)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x19
    mov x1, x20
    add x2, sp, #160
    bl sy_pager_view
    stp x21, x22, [sp, #48]
    stp xzr, xzr, [sp, #64]
    add x0, sp, #160
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, sy_meta_find_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #72]               // found?
    cbz x9, 8f
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(80 + DV_TYPE)]
    stp x21, x22, [sp, #(80 + DV_PTR)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(80 + DV_SIZE + DV_TYPE)]
    ldr x10, [sp, #64]
    str x10, [sp, #(80 + DV_SIZE + DV_INT)]
    add x0, sp, #80
    mov x1, #2
    add x2, sp, #128
    bl SYM(record_make)
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    add x2, sp, #128
    bl SYM(index_drop)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_METADATA]
    ldr x2, [sp, #64]
    bl SYM(table_drop)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret

// sy_find_eh_roots_cb(x0=DB_ROW *row, x1=u32 roots[2]): finds export_hashes & sqlite_autoindex_export_hashes_1 roots.
sy_find_eh_roots_cb:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #4
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, sy_tbl_exphash
    mov x3, #sy_tbl_exphash_len
    bl sy_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19, #0]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, sy_idx_exphash
    mov x3, #sy_idx_exphash_len
    bl sy_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19, #4]
8:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// sy_eh_stale_cb(x0=DB_ROW *row, x1=ctx {SV *exp_ids, void *p, u64 n, u64 cap}):
// collects (rowid, copied STR id) (24B each) for export_hashes rows not in exp_ids.
sy_eh_stale_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..103]: DB_VAL
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    mov x1, #0
    add x2, sp, #80
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(80 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x0, [x20, #0]               // exp_ids SV*
    ldp x1, x2, [sp, #(80 + DV_PTR)]
    bl sy_sv_contains
    cbnz x0, 8f                     // still exported -> keep!
    // Copy issue_id bytes into arena (table_drop mutates pages)
    ldp x21, x22, [sp, #(80 + DV_PTR)]
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // copied ptr
    mov x1, x21
    mov x2, x22
    bl sy_memcpy
    mov x21, x23
    // Grow stale array if needed (entry = 24 bytes: {i64 rowid, STR id})
    ldp x23, x24, [x20, #8]         // old p, n
    ldr x11, [x20, #24]             // cap
    cmp x24, x11
    b.lo 2f
    mov x25, #16
    lsl x13, x11, #1
    cmp x11, #0
    csel x25, x25, x13, eq          // new cap
    mov x14, #24
    mul x0, x25, x14
    bl SYM(arena_alloc)
    mov x19, x19                    // x19 preserved; x0 = new buf
    str x0, [x20, #8]
    str x25, [x20, #24]
    cbz x24, 2f
    mov x1, x23
    mov x14, #24
    mul x2, x24, x14
    bl sy_memcpy
2:  ldp x9, x10, [x20, #8]          // p, n
    mov x14, #24
    madd x11, x10, x14, x9
    ldr x12, [x19, #DR_ROWID]
    str x12, [x11, #0]
    stp x21, x22, [x11, #8]
    add x10, x10, #1
    str x10, [x20, #16]
8:  mov x0, #0
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sy_exported_hashes(x0 = SYNC_CTX *sc, x1 = CHANGE *) -> 0 or NOT_MINE: the hash of each issue in this export, as change_hashes writes it.
sy_exported_hashes:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = ISSUES
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #SY_META]
    ldr x22, [x21, #SM_EXP_ISSUES]
    lsl x0, x22, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    stp x0, x22, [sp, #48]
    ldr x10, [x21, #SM_EXP_ORDER]
    ldr x11, [x19, #SY_SET]
    ldr x11, [x11, #S_ISSUES]
    mov x12, #ISSUE_SIZE
1:  cbz x22, 2f
    ldr w9, [x10], #4
    madd x9, x9, x12, x11
    str x9, [x0], #8
    sub x22, x22, #1
    b 1b
2:  mov x0, x20
    add x1, sp, #48
    bl SYM(change_hashes)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_reconcile_export_hashes(x0=SYNC_CTX *sc) -> 0 ok, NOT_MINE err.
// Removes any export_hashes rows whose issue_id was NOT included in the current export (e.g., expired tombstones).
sy_reconcile_export_hashes:
    sub sp, sp, #480
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..71]:   u32 roots[2] (eh_root, eh_idx_root)
    // [sp, #72..95]:   SV exp_ids (24B)
    // [sp, #96..127]:  stale ctx {SV *exp_ids, void *p, u64 n, u64 cap} (32B)
    // [sp, #128..175]: DB_VAL[2] (48B)
    // [sp, #176..191]: STR idx_rec (16B)
    // [sp, #192..447]: DB view (256B)
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]        // m
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    add x2, sp, #192
    bl sy_pager_view
    // Find export_hashes table + autoindex rootpages
    str xzr, [sp, #64]
    add x0, sp, #192
    mov w1, #1
    ADDR x2, sy_find_eh_roots_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w9, [sp, #64]
    cbz w9, 9f
    ldr w9, [sp, #68]
    cbz w9, 9f
    // Build exp_ids SV from SM_EXP_ORDER[0..SM_EXP_ISSUES-1]
    stp xzr, xzr, [sp, #(72 + SV_P)]
    str xzr, [sp, #(72 + SV_CAP)]
    ldr x21, [x20, #SM_EXP_ISSUES]
    cbz x21, 2f
    ldr x22, [x20, #SM_EXP_ORDER]
    ldr x9, [x19, #SY_SET]
    ldr x23, [x9, #S_ISSUES]
    mov x24, #0
1:  cmp x24, x21
    b.hs 2f
    ldr w9, [x22, x24, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x9, x9, x10, x23
    add x0, sp, #72
    ldp x1, x2, [x9, #I_ID]
    bl sy_sv_push
    add x24, x24, #1
    b 1b
2:  // Walk export_hashes to collect stale rows
    add x9, sp, #72
    str x9, [sp, #96]
    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]
    add x0, sp, #192
    ldr w1, [sp, #64]
    ADDR x2, sy_eh_stale_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Delete every stale row from sqlite_autoindex_export_hashes_1 and export_hashes
    ldp x21, x22, [sp, #104]        // stale_p, stale_n
    mov x23, #0
3:  cmp x23, x22
    b.hs 8f
    mov x9, #24
    madd x24, x23, x9, x21
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(128 + DV_TYPE)]
    ldp x10, x11, [x24, #8]         // id STR
    stp x10, x11, [sp, #(128 + DV_PTR)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(128 + DV_SIZE + DV_TYPE)]
    ldr x10, [x24, #0]              // rowid
    str x10, [sp, #(128 + DV_SIZE + DV_INT)]
    add x0, sp, #128
    mov x1, #2
    add x2, sp, #176
    bl SYM(record_make)
    ldr x0, [x19, #SY_PAGER]
    ldr w1, [sp, #68]
    add x2, sp, #176
    bl SYM(index_drop)
    cbnz x0, 9f
    ldr x0, [x19, #SY_PAGER]
    ldr w1, [sp, #64]
    ldr x2, [x24, #0]
    bl SYM(table_drop)
    cbnz x0, 9f
    add x23, x23, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #480
    ret

// sy_manifest_dangling(x0=SETUP *setup) -> 1 if .manifest.json is a dangling symlink, 0 else.
// Checked BEFORE Step 4 writes (dangling symlink returns auxiliary-artifact SYNC_CONFLICT + .tmp in br 0.7.6).
sy_manifest_dangling:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    ldp x0, x1, [x0, #SU_DIR]
    ADDR x2, sy_suf_manifest
    bl sy_join_cstr
    mov x19, x0
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFLNK
    b.ne 8f
    mov x0, x19
    add x1, sp, #48
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// sy_issue_is_exportable(x0=const ISSUE *iss, x1=now_sec, x2=retention_days) -> 1 yes, 0 no, -1 err
sy_issue_is_exportable:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: DATE scratch
    mov x19, x0
    mov x20, x1                     // now_sec
    mov x21, x2                     // retention_days
    ldr w9, [x19, #I_BITS]
    tbnz w9, #2, 7f                 // IB_WISP
    ldp x0, x1, [x19, #I_ID]
    bl sy_has_wisp
    cbnz x0, 7f
    cbz x21, 8f                     // no retention expiry
    // Check if status == "tombstone"
    ldp x0, x1, [x19, #I_STATUS]
    ADDR x2, sy_s_tombstone
    mov x3, #9
    bl sy_str_eq
    cbz x0, 8f
    // Tombstone with retention_days > 0: check deleted_at < now_sec - retention_days * 86400
    ldp x0, x1, [x19, #I_DELETED_AT]
    cbz x0, 8f
    cbz x1, 8f
    add x2, sp, #48
    bl SYM(date_read)
    cbnz x0, 8f
    movz x9, #0x5180
    movk x9, #1, lsl #16            // 86400
    mul x9, x21, x9
    sub x10, x20, x9                // cutoff sec
    ldr x11, [sp, #48]              // deleted_at.sec
    cmp x11, x10
    b.lt 7f                         // expired tombstone!
8:  mov x0, #1
    b 9f
7:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_left_dirty(x0 = SYNC_CTX *sc, x1 = const SY_META_REC *m) -> 1 if a row of dirty_issues names an issue that the database hasn't, else 0
sy_left_dirty:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldr x19, [x0, #SY_SET]
    ldp x20, x21, [x1, #SM_DIRTY_CNT]   // how many, the ids
1:  cbz x20, 8f
    mov x0, x19
    ldp x1, x2, [x21], #16
    bl SYM(set_find)
    sub x20, x20, #1
    tbz x0, #63, 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_emit_left_dirty() -> what br says of such a row at the end of a flush
sy_emit_left_dirty:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    ADDR x9, sy_left_msg
    mov x10, #sy_left_msg_len
    stp x9, x10, [sp, #16]
    ADDR x9, sy_left_hint
    mov x10, #sy_left_hint_len
    stp x9, x10, [sp, #32]
    ADDR x9, sy_left_ctx
    mov x10, #sy_left_ctx_len
    stp x9, x10, [sp, #48]
    ADDR x0, sy_ec_conflict
    add x1, sp, #16
    mov x2, #1
    add x3, sp, #32
    add x4, sp, #48
    bl SYM(error_put)
    ldp x29, x30, [sp], #64
    ret

// sy_file_rows(x0 = SY *, x1 = SM *): the rows of metadata about issues.jsonl, which is in its place now (as commit_export has them, commit.S).
// Where the file can't be looked at any more they stay as they are, and the next command looks again.
.p2align 2
sy_file_rows:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR hash, [sp, #48] = STR mtime, [sp, #64] = STR size, [sp, #80] = STR witness
    mov x19, x0
    add x9, x1, #SM_EXP_HASH_HEX
    mov x10, #64
    stp x9, x10, [sp, #32]
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    add x1, sp, #32
    add x2, sp, #80
    add x3, sp, #48
    add x4, sp, #64
    bl SYM(jsonl_witness)
    cbnz x0, 9f
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_file_mtime
    mov x3, #sy_mk_file_mtime_len
    ldp x4, x5, [sp, #48]
    bl sy_pager_meta_upsert
    cbnz x0, 9f
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_file_size
    mov x3, #sy_mk_file_size_len
    ldp x4, x5, [sp, #64]
    bl sy_pager_meta_upsert
    cbnz x0, 9f
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_file_fast
    mov x3, #sy_mk_file_fast_len
    ldp x4, x5, [sp, #80]
    bl sy_pager_meta_upsert
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sy_build_export(x0=SYNC_CTX *sc, x1=SET *set) -> 0 ok, NOT_MINE err.
// Sorts exportable issues by ID, emits canonical JSONL into SY_NEW_JSONL, populates SM_EXP_* & SM_EXP_HASH_*.
sy_build_export:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]:  sha256[32] scratch
    // [sp, #128..135]: orig CTX_OUT_LEN
    // [sp, #136..143]: line start out_len
    mov x19, x0                     // sc
    mov x20, x1                     // set
    ldr x21, [x19, #SY_META]        // m
    ldp x22, x23, [x20, #S_ISSUES]  // issues, total_count
    // Allocate uint32_t order[total_count]
    lsl x0, x23, #2
    add x0, x0, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // order ptr
    str x24, [x21, #SM_EXP_ORDER]
    str xzr, [x21, #SM_EXP_SEEN]
    mov x25, #0                     // n_exp
    mov x26, #0                     // i
    ldr x27, [x19, #SY_NOW]         // now_sec
    ldr x28, [x19, #SY_RETENTION]   // retention_days
1:  cmp x26, x23
    b.hs 2f
    mov x9, #ISSUE_SIZE
    madd x0, x26, x9, x22
    mov x1, x27
    mov x2, x28
    bl sy_issue_is_exportable
    mov x9, #ISSUE_SIZE             // a wisp isn't even looked at
    madd x9, x26, x9, x22
    ldr w9, [x9, #I_BITS]
    ubfx x9, x9, #2, #1             // IB_WISP
    ldr x10, [x21, #SM_EXP_SEEN]
    add x10, x10, #1
    sub x10, x10, x9
    str x10, [x21, #SM_EXP_SEEN]
    cbz x0, 11f
    str w26, [x24, x25, lsl #2]
    add x25, x25, #1
11: add x26, x26, #1
    b 1b

2:  str x25, [x21, #SM_EXP_ISSUES]
    // Shell-sort order[0..n_exp) by issues[idx].id using k_compare
    cmp x25, #2
    b.lo 3f
    lsr x26, x25, #1                // gap
21: cbz x26, 3f
    mov x27, x26                    // i = gap
22: cmp x27, x25
    b.hs 25f
    ldr w28, [x24, x27, lsl #2]     // key_idx
    mov x9, x27                     // j
23: cmp x9, x26
    b.lo 24f
    sub x10, x9, x26
    ldr w11, [x24, x10, lsl #2]
    mov x12, #ISSUE_SIZE
    madd x0, x11, x12, x22          // &issues[order[j-gap]].id (I_ID == 0)
    madd x1, x28, x12, x22          // &issues[key_idx].id
    str x9, [sp, #128]
    bl SYM(k_compare)
    ldr x9, [sp, #128]
    cmp x0, #0
    b.le 24f
    sub x10, x9, x26
    ldr w11, [x24, x10, lsl #2]
    str w11, [x24, x9, lsl #2]
    mov x9, x10
    b 23b
24: str w28, [x24, x9, lsl #2]
    add x27, x27, #1
    b 22b
25: lsr x26, x26, #1
    b 21b

3:  // Allocate SM_EXP_LINE_H[n_exp] (STR per line)
    lsl x0, x25, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x21, #SM_EXP_LINE_H]
    mov x26, x0                     // line_hashes ptr

    // Emit each exported line via export_line + '\n' into g_ctx out buffer
    ADDR x27, SYM(g_ctx)
    ldr x9, [x27, #CTX_OUT_LEN]
    str x9, [sp, #128]              // orig out_len
    str xzr, [x21, #SM_EXP_DEPS]
    str xzr, [x21, #SM_EXP_LABELS]
    str xzr, [x21, #SM_EXP_COMMENTS]
    mov x28, #0                     // i = 0
31: cmp x28, x25
    b.hs 4f
    ldr x9, [x27, #CTX_OUT_LEN]
    str x9, [sp, #136]              // line start
    ldr w9, [x24, x28, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x0, x9, x10, x22           // &issues[order[i]]
    // Under --no-db or absent DB (--force export): drop dangling non-external: dependencies!
    ldr x11, [x19, #SY_OPTS]
    tbnz x11, #SO_B_NO_DB, 3102f
    ldr w11, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbnz w11, 3105f
3102:
    ldr w11, [x0, #I_NDEPS]
    cbz w11, 3105f
    str x0, [sp, #96]               // save issue ptr
    mov x1, x20                     // SET *
    bl sy_filter_nodb_deps
    ldr x0, [sp, #96]
3105:
    // Tally labels, deps, comments
    ldr w11, [x0, #I_NLABELS]
    ldr x12, [x21, #SM_EXP_LABELS]
    add x12, x12, x11
    str x12, [x21, #SM_EXP_LABELS]
    ldr w11, [x0, #I_NDEPS]
    ldr x12, [x21, #SM_EXP_DEPS]
    add x12, x12, x11
    str x12, [x21, #SM_EXP_DEPS]
    ldr w11, [x0, #I_NCOMMENTS]
    ldr x12, [x21, #SM_EXP_COMMENTS]
    add x12, x12, x11
    str x12, [x21, #SM_EXP_COMMENTS]
    bl SYM(export_line)
    cbnz x0, .Lbe_fail
    // If close_metadata has bypassed_policy==1 for this issue, splice it right before due_at/../source_repo!
    ldr x9, [x21, #SM_BYPASS_CNT]
    cbz x9, 32f
    ldr w9, [x24, x28, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x9, x9, x10, x22           // &issues[order[i]]
    ldp x10, x11, [x9, #I_ID]
    stp x10, x11, [sp, #96]         // save target id
    mov x9, #0
    str x9, [sp, #112]              // bypass scan idx
312: ldr x9, [sp, #112]
    ldr x10, [x21, #SM_BYPASS_CNT]
    cmp x9, x10
    b.hs 32f
    ldr x10, [x21, #SM_BYPASS_PTR]
    lsl x11, x9, #5
    add x10, x10, x11
    ldp x0, x1, [x10, #BY_ID]
    ldp x2, x3, [sp, #96]
    bl sy_str_eq
    cbnz x0, 314f
    ldr x9, [sp, #112]
    add x9, x9, #1
    str x9, [sp, #112]
    b 312b
314: // Found matching bypass entry at index [sp, #112]
    ldr x9, [sp, #112]
    ldr x10, [x21, #SM_BYPASS_PTR]
    lsl x11, x9, #5
    add x10, x10, x11
    ldp x12, x13, [x10, #BY_EXTRA]
    stp x12, x13, [sp, #96]         // extra.p, extra.n
    ldr x9, [x27, #CTX_OUT_PTR]
    ldr x10, [sp, #136]             // line start
    ldr x11, [x27, #CTX_OUT_LEN]
    add x0, x9, x10
    sub x1, x11, x10                // line len
    bl sy_find_bypass_pos
    tbnz x0, #63, .Lbe_fail
    str x0, [sp, #112]              // splice offset inside line
    ldr x9, [x27, #CTX_OUT_LEN]
    ldr x10, [sp, #136]
    sub x11, x9, x10                // line_len
    sub x12, x11, x0                // tail_len
    str x12, [sp, #120]             // save tail_len
    mov x0, x12
    bl SYM(arena_alloc)
    // Save tail_buf into [sp, #120]? No, reuse x0 right away? Need across out_bytes -> stash at [sp, #96] after copying extra?
    // Wait: we have sp+96..127 (32 bytes): [96]=extra.p, [104]=extra.n, [112]=tail_buf, [120]=tail_len!
    ldr x9, [x27, #CTX_OUT_PTR]
    ldr x10, [sp, #136]
    ldr x11, [sp, #112]             // splice_off
    add x1, x9, x10
    add x1, x1, x11                 // src = line + splice_off
    ldr x2, [sp, #120]              // tail_len
    add x10, x10, x11               // new out_len = line_start + splice_off
    str x10, [x27, #CTX_OUT_LEN]
    str x0, [sp, #112]              // save tail_buf
    bl sy_memcpy
    ldp x0, x1, [sp, #96]           // extra.p, extra.n
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]          // tail_buf, tail_len
    bl SYM(out_bytes)
32: // Hash the emitted line (before '\n') for jsonl_row_hashes
    ldr x9, [x27, #CTX_OUT_PTR]
    ldr x10, [sp, #136]
    ldr x11, [x27, #CTX_OUT_LEN]
    add x0, x9, x10
    sub x1, x11, x10
    add x2, sp, #96
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    add x9, x26, x28, lsl #4
    mov x10, #64
    stp x0, x10, [x9]
    mov x1, x0
    add x0, sp, #96
    bl SYM(hex32)
    // Append '\n'
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x28, x28, #1
    b 31b

4:  // Copy full exported JSONL into arena and restore CTX_OUT_LEN
    ldr x9, [x27, #CTX_OUT_LEN]
    ldr x10, [sp, #128]
    sub x28, x9, x10                // exp_len
    str x10, [x27, #CTX_OUT_LEN]
    add x0, x28, #1
    bl SYM(arena_alloc)
    mov x26, x0                     // exp_ptr
    ldr x1, [x27, #CTX_OUT_PTR]
    ldr x10, [sp, #128]
    add x1, x1, x10
    mov x2, x28
    bl sy_memcpy
    stp x26, x28, [x19, #SY_NEW_JSONL]

    // Compute normalized jsonl_content_hash
    mov x0, x26
    mov x1, x28
    add x2, x21, #SM_EXP_HASH_RAW
    bl SYM(jsonl_content_hash)
    add x0, x21, #SM_EXP_HASH_RAW
    add x1, x21, #SM_EXP_HASH_HEX
    bl SYM(hex32)

    // Count exported_dirty_count (dirty IDs present in exported order[0..n_exp))
    str xzr, [x21, #SM_EXP_DIRTY]
    ldp x26, x27, [x21, #SM_DIRTY_CNT]  // dirty_cnt, dirty_ids
    mov x28, #0                     // d = 0
5:  cmp x28, x26
    b.hs 8f
    add x9, x27, x28, lsl #4
    ldp x0, x1, [x9]                // dirty_id.p, .n
    // Binary search order[0..n_exp) by ID!
    // Wait: linear or binary? Binary search is O(log N) and 20 lines!
    mov x9, #0                      // lo
    mov x10, x25                    // hi
51: cmp x9, x10
    b.hs 55f
    add x11, x9, x10
    lsr x11, x11, #1                // mid
    ldr w12, [x24, x11, lsl #2]
    mov x13, #ISSUE_SIZE
    madd x1, x12, x13, x22          // &issues[order[mid]].id
    lsl x14, x28, #4
    add x0, x27, x14                // &dirty_ids[d]
    stp x9, x10, [sp, #96]
    str x11, [sp, #112]
    bl SYM(k_compare)
    ldp x9, x10, [sp, #96]
    ldr x11, [sp, #112]
    cbz x0, 54f
    tbnz x0, #63, 52f
    add x9, x11, #1
    b 51b
52: mov x10, x11
    b 51b
54: ldr x9, [x21, #SM_EXP_DIRTY]
    add x9, x9, #1
    str x9, [x21, #SM_EXP_DIRTY]
55: add x28, x28, #1
    b 5b

8:  mov x0, #0
    b .Lbe_ret
.Lbe_fail:
    ldr x10, [sp, #128]
    str x10, [x27, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lbe_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// sy_build_row_hashes_json(x0=SYNC_CTX *sc, x1=STR *out): builds {"id1":"hash1",...} sorted by ID in arena.
sy_build_row_hashes_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // sc
    mov x20, x1                     // out
    ldr x21, [x19, #SY_META]
    ldr x22, [x19, #SY_SET]
    ldr x22, [x22, #S_ISSUES]
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]    // saved out_len
    ADDR x0, sy_s_lbrace
    mov x1, #1
    bl SYM(out_bytes)
    ldr x25, [x21, #SM_EXP_ISSUES]
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    cbz x26, 11f
    ADDR x0, sy_s_comma
    mov x1, #1
    bl SYM(out_bytes)
11: ldr x9, [x21, #SM_EXP_ORDER]
    ldr w9, [x9, x26, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x9, x9, x10, x22
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_quoted)
    ADDR x0, sy_s_colon
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x21, #SM_EXP_LINE_H]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x26, x26, #1
    b 1b
2:  ADDR x0, sy_s_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x25, x9, x24                // len
    str x24, [x23, #CTX_OUT_LEN]
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x26, x0
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x25
    bl sy_memcpy
    stp x26, x25, [x20]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_emit_flush_output(x0=SYNC_CTX *sc, x1=is_noop, x2=const STR *manifest_abs [or 0]) -> 0
// Clears F_JSON | F_TOON in g_ctx when emitting plain text!
sy_emit_flush_output:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sc
    mov x20, x1                     // is_noop
    mov x21, x2                     // manifest_abs
    ldr x22, [x19, #SY_META]
    ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_IS_JSON, .Lfo_json
    // Plain text: strip F_JSON and F_TOON from CTX_FLAGS so toon_finish does not touch stdout!
    ADDR x10, SYM(g_ctx)
    ldr x11, [x10, #CTX_FLAGS]
    mov x12, #(F_JSON | F_TOON)
    bic x11, x11, x12
    str x11, [x10, #CTX_FLAGS]
    tbnz x9, #SO_B_IS_QUIET, .Lfo_done
    cbz x20, .Lfo_txt_exp
    SY_PUT sy_fo_noop_txt
    b .Lfo_done

.Lfo_txt_exp:
    ldr x0, [x22, #SM_EXP_SEEN]
    bl SYM(bars_exported)
    ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_IS_RICH, .Lfo_rich
    // If policy != "strict", print "Export completed with policy: <policy>\n"
    ldp x0, x1, [x19, #SY_POLICY_CANON]
    ADDR x2, sy_s_strict
    mov x3, #6
    bl sy_str_eq
    cbnz x0, 1f
    SY_PUT sy_fo_t_pol
    ldp x0, x1, [x19, #SY_POLICY_CANON]
    bl SYM(out_bytes)
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
1:  SY_PUT sy_fo_t_head
    ldr x0, [x22, #SM_EXP_ISSUES]
    bl SYM(out_u64)
    ldr x9, [x22, #SM_EXP_ISSUES]
    cmp x9, #1
    b.ne 11f
    SY_PUT sy_fo_t_iss1
    b 12f
11: SY_PUT sy_fo_t_issN
12: SY_PUT sy_fo_t_nl2
    ldr x0, [x22, #SM_EXP_DEPS]
    bl SYM(out_u64)
    ldr x9, [x22, #SM_EXP_DEPS]
    cmp x9, #1
    b.ne 13f
    SY_PUT sy_fo_t_dep1
    b 14f
13: SY_PUT sy_fo_t_depN
14: SY_PUT sy_fo_t_nl2
    ldr x0, [x22, #SM_EXP_LABELS]
    bl SYM(out_u64)
    ldr x9, [x22, #SM_EXP_LABELS]
    cmp x9, #1
    b.ne 15f
    SY_PUT sy_fo_t_lbl1
    b 16f
15: SY_PUT sy_fo_t_lblN
16: SY_PUT sy_fo_t_nl2
    ldr x0, [x22, #SM_EXP_COMMENTS]
    bl SYM(out_u64)
    ldr x9, [x22, #SM_EXP_COMMENTS]
    cmp x9, #1
    b.ne 17f
    SY_PUT sy_fo_t_cmt1
    b 18f
17: SY_PUT sy_fo_t_cmtN
18: ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x22, #SM_EXP_DIRTY]
    cbz x9, 19f
    SY_PUT sy_fo_t_clr
    ldr x0, [x22, #SM_EXP_DIRTY]
    bl SYM(out_u64)
    ldr x9, [x22, #SM_EXP_DIRTY]
    cmp x9, #1
    b.ne 185f
    SY_PUT sy_fo_t_iss1
    b 186f
185: SY_PUT sy_fo_t_issN
186: ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
19:
#ifdef OS_WIN
    cbz x21, 191f
#else
    cbz x21, .Lfo_done
#endif
    SY_PUT sy_fo_t_man
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
#ifdef OS_WIN
191: ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, .Lfo_done
    SY_PUT sy_fo_t_plain
#endif
    b .Lfo_done

.Lfo_rich:
    mov x0, x19
    mov x1, x21
    bl sy_emit_flush_rich
    b .Lfo_done

.Lfo_json:
    // Clear F_TOON defensively (sync never outputs TOON)
    ADDR x10, SYM(g_ctx)
    ldr x11, [x10, #CTX_FLAGS]
    bic x11, x11, #F_TOON
    str x11, [x10, #CTX_FLAGS]
    cbz x20, .Lfo_json_exp
    SY_PUT sy_fo_noop_j1
    ldp x0, x1, [x19, #SY_POLICY_CANON]
    bl SYM(out_quoted)
    SY_PUT sy_fo_noop_j2
    b .Lfo_done

.Lfo_json_exp:
    SY_PUT sy_fo_j_a
    ldr x0, [x22, #SM_EXP_ISSUES]
    bl SYM(out_u64)
    SY_PUT sy_fo_j_b
    ldr x0, [x22, #SM_EXP_DEPS]
    bl SYM(out_u64)
    SY_PUT sy_fo_j_c
    ldr x0, [x22, #SM_EXP_LABELS]
    bl SYM(out_u64)
    SY_PUT sy_fo_j_d
    ldr x0, [x22, #SM_EXP_COMMENTS]
    bl SYM(out_u64)
    SY_PUT sy_fo_j_e
    add x0, x22, #SM_EXP_HASH_HEX
    mov x1, #64
    bl SYM(out_quoted)
    SY_PUT sy_fo_j_f
    ldr x0, [x22, #SM_EXP_DIRTY]
    bl SYM(out_u64)
    SY_PUT sy_fo_j_g
    ldp x0, x1, [x19, #SY_POLICY_CANON]
    bl SYM(out_quoted)
    SY_PUT sy_fo_j_h
    cbz x21, 21f
    SY_PUT sy_fo_j_mp
    ldp x0, x1, [x21]
    bl SYM(out_quoted)
21:
#ifdef OS_WIN
    cbnz x20, 22f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 22f
    SY_PUT sy_fo_j_plain
22:
#endif
    SY_PUT sy_fo_j_end

.Lfo_done:
    mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_emit_flush_rich(x0=SYNC_CTX *sc, x1=const STR *manifest_abs [or 0]) -> 0
// Matches sync.rs::render_flush_result_rich.
sy_emit_flush_rich:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sc
    mov x20, x1                     // manifest_abs
    ldr x21, [x19, #SY_META]        // m
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0                     // body TXT*

    mov x0, x22
    mov x1, #ST_SUCCESS
    ADDR x2, sy_rf_chk
    mov x3, #sy_rf_chk_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_SUCCESS
    ADDR x2, sy_rf_done
    mov x3, #sy_rf_done_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_rf_nl2
    mov x3, #sy_rf_nl2_len
    bl SYM(txt_add)

    // Direction
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_dir
    mov x3, #sy_rf_dir_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_INFO
    ADDR x2, sy_rf_dir_v
    mov x3, #sy_rf_dir_v_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // Issues
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_iss
    mov x3, #sy_rf_iss_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_ACCENT
    bl SYM(txt_open)
    mov x0, x22
    ldr x1, [x21, #SM_EXP_ISSUES]
    bl SYM(txt_number)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // Dependencies
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_dep
    mov x3, #sy_rf_dep_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x22
    ldr x1, [x21, #SM_EXP_DEPS]
    bl SYM(txt_number)
    mov x0, x22
    ADDR x1, sy_s_nl
    mov x2, #1
    bl SYM(txt_put)

    // Labels
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_lbl
    mov x3, #sy_rf_lbl_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x22
    ldr x1, [x21, #SM_EXP_LABELS]
    bl SYM(txt_number)
    mov x0, x22
    ADDR x1, sy_s_nl
    mov x2, #1
    bl SYM(txt_put)

    // Comments
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_cmt
    mov x3, #sy_rf_cmt_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x22
    ldr x1, [x21, #SM_EXP_COMMENTS]
    bl SYM(txt_number)
    mov x0, x22
    ADDR x1, sy_s_nl
    mov x2, #1
    bl SYM(txt_put)

    // Dirty cleared (only if > 0)
    ldr x9, [x21, #SM_EXP_DIRTY]
    cbz x9, 1f
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_clr
    mov x3, #sy_rf_clr_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_SUCCESS
    bl SYM(txt_open)
    mov x0, x22
    ldr x1, [x21, #SM_EXP_DIRTY]
    bl SYM(txt_number)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

1:  // Content hash (always 64 hex bytes -> first 12 + "…")
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_hash
    mov x3, #sy_rf_hash_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_MUTED
    add x2, x21, #SM_EXP_HASH_HEX
    mov x3, #12
    bl SYM(txt_add)
    mov x0, x22
    ADDR x1, sy_rf_ellip
    mov x2, #sy_rf_ellip_len
    bl SYM(txt_put)

    // Manifest path (if present)
    cbz x20, 2f
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_man
    mov x3, #sy_rf_man_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_MUTED
    ldp x2, x3, [x20]
    bl SYM(txt_add)

2:
#ifdef OS_WIN
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 3f
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, sy_rf_plain
    mov x3, #sy_rf_plain_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_WARNING
    ADDR x2, sy_rf_plain_how
    mov x3, #sy_rf_plain_how_len
    bl SYM(txt_add)
3:
#endif
    mov x0, #ST_NONE
    ADDR x1, sy_rf_title
    mov x2, #sy_rf_title_len
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x22
    mov x2, #ST_NONE
    bl SYM(panel_out)
    mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_emit_io_err(x0=neg_errno) -> br exit status (NEVER NOT_MINE; used in Step 4 after writes began!)
sy_emit_io_err:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    tbz x0, #63, 8f
    add x1, sp, #16
    bl SYM(error_os)
    cbnz x0, 7f
    ldp x0, x1, [sp, #16]
    bl SYM(error_io)
    cmn x0, #1
    b.ne 8f
7:  mov x0, #1
8:  ldp x29, x30, [sp], #32
    ret

// sy_abs_db_path(x0=SETUP *setup, x1=STR *out): canonical absolute path to setup->db (NUL-terminated).
sy_abs_db_path:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR canon_dir
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #SU_DB]
    cbz x22, 1f
    ldrb w9, [x21]
    CMP_ABS x21, w9
    b.ne 1f
    stp x21, x22, [x20]
    b 9f
1:  mov x9, x22
2:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.ne 2b
    add x21, x21, x9                // "/basename"
    sub x22, x22, x9
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbz x0, 3f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #48]
3:  ldr x9, [sp, #56]
    add x0, x9, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    ldp x1, x2, [sp, #48]
    bl sy_memcpy
    mov x1, x21
    mov x2, x22
    bl sy_memcpy
    strb wzr, [x0]
    sub x10, x0, x9
    stp x9, x10, [x20]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_put_base_err(x0 = 0 a configuration error, 1 an error of the system, x1 = its words, x2 = their length, x3 = 1 behind an export that is done,
// x4 = const STR *base, its path) -> br's status, or NOT_MINE. Behind an export br says around it that the changes stay marked
sy_put_base_err:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..127]: STR parts[5]. [sp, #128]: STR of the wrapper's words. [sp, #144]: STR context
    mov x19, x0
    cbnz x3, 1f
    mov x0, x1
    mov x1, x2
    cbnz x19, 05f
    bl SYM(error_config)
    b 9f
05: bl SYM(error_io)
    b 9f
1:  stp x1, x2, [sp, #112]
    ADDR x9, sy_t_anchor_a
    mov x10, #sy_t_anchor_a_len
    stp x9, x10, [sp, #48]
    ldp x9, x10, [x4]
    stp x9, x10, [sp, #64]
    ADDR x9, sy_t_anchor_b
    mov x10, #sy_t_anchor_b_len
    stp x9, x10, [sp, #80]
    ADDR x9, sy_t_anchor_cfg
    mov x10, #sy_t_anchor_cfg_len
    cbz x19, 2f
    ADDR x9, sy_t_anchor_io
    mov x10, #sy_t_anchor_io_len
2:  stp x9, x10, [sp, #96]
    // the context: {"wrapper_context":"..."}
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    mov x22, #0
3:  add x9, sp, #48
    add x9, x9, x22, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x22, x22, #1
    cmp x22, #3
    b.lo 3b
    mov x0, x21
    add x1, sp, #128
    bl SYM(out_taken)
    ldp x0, x1, [sp, #128]
    add x2, sp, #128
    bl SYM(err_jtext)
    ADDR x0, sy_wrapper_keys
    add x1, sp, #128
    mov x2, #1
    add x3, sp, #144
    bl SYM(err_ctx_object)
    ADDR x0, sy_ec_config
    cbz x19, 4f
    ADDR x0, sy_ec_io
4:  add x1, sp, #48
    mov x2, #5
    mov x3, #0
    add x4, sp, #144
    bl SYM(error_put)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// sy_report_base_err(x0=SETUP *setup, x1=last_err, x2 = 1 behind an export that is done, 0 where nothing was to export) -> br exit status (NEVER NOT_MINE!)
// Exact match to dbwrite.rt::report_base_write_err + doctordb.rt::diagnose_base_leaf_err(false).
sy_report_base_err:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   STR canon_dir
    // [sp, #80..95]:   STR abs_base
    // [sp, #96..111]:  STR os_err
    // [sp, #112..143]: sha256 raw (32B)
    // [sp, #144..207]: sha256 hex (64B)
    // [sp, #208]:      x2
    // [sp, #224..]:    STAT_STRUCT
    mov x19, x0                     // setup
    mov x20, x1                     // last_err
    str x2, [sp, #208]
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbz x0, 1f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #64]
1:  ldp x0, x1, [sp, #64]
    ADDR x2, sy_suf_base_jsonl
    bl sy_join_cstr
    mov x21, x0
    bl sy_c_len
    stp x21, x0, [sp, #80]          // abs_base STR
    // lstat abs_base
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 4f                // ENOENT or stat err -> fallback IO error
    add x9, sp, #224
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.eq 2f
    // Non-regular file or symlink -> CONFIG_ERROR(unsafe JSONL authority leaf)
    ldp x0, x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sha256)
    add x0, sp, #112
    add x1, sp, #144
    bl SYM(hex32)
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    SY_PUT sy_base_err_u1
    add x0, sp, #144
    mov x1, #64
    bl SYM(out_bytes)
    SY_PUT sy_base_err_u2
    b 3f
2:  // Regular file: try open O_RDONLY | O_NONBLOCK
    mov x0, x21
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 25f
    // Open failed -> CONFIG_ERROR(Could not open pinned JSONL leaf)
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
    SY_PUT sy_base_err_o1
    add x0, sp, #144
    mov x1, #64
    bl SYM(out_bytes)
    SY_PUT sy_base_err_o2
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
    bl sy_memcpy
    mov x0, #0
    mov x1, x21
    mov x2, x24
    ldr x3, [sp, #208]
    add x4, sp, #80
    bl sy_put_base_err
    cmn x0, #1
    b.ne 9f
    mov x0, #7
    b 9f
4:  // Its lock may be what failed: the check for the lock of issues.jsonl, asked about this file
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x9, #0
5:  ldr x10, [x19, x9]
    str x10, [x0, x9]
    add x9, x9, #8
    cmp x9, #SU_SIZE
    b.lo 5b
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0, #SU_JSONL]
    add x1, sp, #64
    bl SYM(file_check_jsonl_lock_err)
    cbz x0, 6f
    ldp x1, x2, [sp, #64]
    mov x9, #sy_t_cfg_error_len     // which are written behind the wrapper
    add x1, x1, x9
    sub x2, x2, x9
    mov x0, #0
    ldr x3, [sp, #208]
    add x4, sp, #80
    bl sy_put_base_err
    b 9f
6:  // Fallback: last_err if < -1, else Permission denied (os error 13)
    cmn x20, #1
    b.eq 41f
    tbnz x20, #63, 42f
41: ADDR x9, sy_base_err_perm
    mov x10, #sy_base_err_perm_len
    stp x9, x10, [sp, #64]
    b 43f
42: mov x0, x20
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, 44f
43: mov x0, #1
    ldp x1, x2, [sp, #64]
    ldr x3, [sp, #208]
    add x4, sp, #80
    bl sy_put_base_err
    cmn x0, #1
    b.ne 9f
44: mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// sy_set_empty_flush_meta(x0=PAGER *pager, x1=DB *db, x2=empty_sha_hex64, x3=const STR *now_rfc) -> 0 or NOT_MINE.
// Updates a newdb_fresh DB with post-empty-flush metadata (matching br sync --flush-only on empty/absent DB).
sy_set_empty_flush_meta:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // db
    mov x21, x2                     // empty_sha_hex64
    mov x22, x3                     // now_rfc STR*
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_chash
    mov x3, #sy_mk_chash_len
    mov x4, x21
    mov x5, #64
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_rhashes
    mov x3, #sy_mk_rhashes_len
    ADDR x4, sy_s_empty_obj
    mov x5, #sy_s_empty_obj_len
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_rver
    mov x3, #sy_mk_rver_len
    ADDR x4, sy_s_one
    mov x5, #1
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_unimp
    mov x3, #sy_mk_unimp_len
    ADDR x4, sy_s_false
    mov x5, #5
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_last_exp
    mov x3, #sy_mk_last_exp_len
    ldp x4, x5, [x22]
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_mk_nflush
    mov x3, #sy_mk_nflush_len
    ADDR x4, sy_s_false
    mov x5, #5
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
    // Refresh page 1 db_size_pages
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 9f
    ldr w9, [x19, #PG_PAGE_COUNT]
    str x9, [x20, #DB_PAGE_COUNT]
    rev w9, w9
    str w9, [x0, #28]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_is_empty_db_file(x0=SETUP *setup) -> 1 if 0-byte regular beads.db with no -shm and no non-empty -wal/-journal, else 0.
// Exact match to store.rt::is_empty_db_file.
sy_is_empty_db_file:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 8f
    // Must have no -shm (even 0-byte or symlink)
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_shm
    bl sy_join_cstr
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 8f
    // -wal must be absent or 0-byte regular file
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_wal
    bl sy_join_cstr
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 1f
    tbnz x0, #63, 8f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 8f
1:  // -journal must be absent or 0-byte regular file
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_journal
    bl sy_join_cstr
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 7f
    tbnz x0, #63, 8f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// sy_emit_pending_unknown_warn(x0=SYNC_CTX *sc): emits br's sync_merge_pending_unknown stderr warning to CTX_NOTE.
sy_emit_pending_unknown_warn:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR abs_db
    // [sp, #64..79]: STR insp_msg
    mov x19, x0                     // sc
    add x0, x19, #SY_SETUP
    add x1, sp, #48
    bl sy_abs_db_path
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    // Build inspection_error string in scratch out buffer
    SY_PUT sy_pmu_s1
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    SY_PUT sy_pmu_s2
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [sp, #64]
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl sy_memcpy
    // Format warning line (JSON if error_is_json(), else plain text)
    bl SYM(error_is_json)
    cbz x0, 1f
    SY_PUT sy_pmu_j1
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    SY_PUT sy_pmu_j2
    b 2f
1:  SY_PUT sy_pmu_t1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    SY_PUT sy_pmu_t2
2:  mov x0, x21
    bl SYM(out_as_note)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sy_emit_pending_merge_warn(x0=SYNC_CTX *sc) -> 0 ok (warning in CTX_NOTE), NOT_MINE if unhandled v2 JSON.
sy_emit_pending_merge_warn:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:  STR cond
    // [sp, #80..95]:  STR key
    // [sp, #96..111]: STR diag
    // [sp, #112..127]: STR trimmed
    mov x19, x0
    ldr x20, [x19, #SY_META]
    ldp x21, x22, [x20, #SM_MP_V1_CNT]  // x21=v1_cnt (legacy), x22=v2_cnt (current)
    orr x9, x21, x22
    cbz x9, 8f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    cbz x21, .Lpm_v2_only
    cbz x22, .Lpm_v1_only
    // Both v1 and v2 present -> malformed
    ADDR x9, sy_pm_c_malf
    mov x10, #sy_pm_c_malf_len
    stp x9, x10, [sp, #64]
    ADDR x9, sy_pm_k_both
    mov x10, #sy_pm_k_both_len
    stp x9, x10, [sp, #80]
    SY_PUT sy_pm_d_both1
    mov x0, x21
    bl SYM(out_u64)
    SY_PUT sy_pm_d_both2
    mov x0, x22
    bl SYM(out_u64)
    SY_PUT sy_pm_d_both3
    b .Lpm_cap_diag

.Lpm_v1_only:
    ADDR x9, sy_mk_mp1
    mov x10, #sy_mk_mp1_len
    stp x9, x10, [sp, #80]
    cmp x21, #1
    b.ls 1f
    ADDR x9, sy_pm_c_malf
    mov x10, #sy_pm_c_malf_len
    stp x9, x10, [sp, #64]
    SY_PUT sy_pm_d_dupl1
    mov x0, x21
    bl SYM(out_u64)
    SY_PUT sy_pm_d_dupl2
    b .Lpm_cap_diag
1:  ldp x0, x1, [x20, #SM_MP_V1_VAL]
    cbz x0, 11f
    add x2, sp, #112
    bl sy_trim_uni
    ldr x9, [sp, #120]
    cbnz x9, 12f
11: ADDR x9, sy_pm_c_malf
    mov x10, #sy_pm_c_malf_len
    stp x9, x10, [sp, #64]
    ADDR x9, sy_pm_d_empl
    mov x10, #sy_pm_d_empl_len
    stp x9, x10, [sp, #96]
    b .Lpm_emit
12: ADDR x9, sy_pm_c_leg
    mov x10, #sy_pm_c_leg_len
    stp x9, x10, [sp, #64]
    ADDR x9, sy_pm_d_leg
    mov x10, #sy_pm_d_leg_len
    stp x9, x10, [sp, #96]
    b .Lpm_emit

.Lpm_v2_only:
    ADDR x9, sy_mk_mp2
    mov x10, #sy_mk_mp2_len
    stp x9, x10, [sp, #80]
    ADDR x9, sy_pm_c_malf
    mov x10, #sy_pm_c_malf_len
    stp x9, x10, [sp, #64]
    cmp x22, #1
    b.ls 2f
    SY_PUT sy_pm_d_dupl1
    mov x0, x22
    bl SYM(out_u64)
    SY_PUT sy_pm_d_dupc2
    b .Lpm_cap_diag
2:  ldp x0, x1, [x20, #SM_MP_V2_VAL]
    cbz x0, 21f
    add x2, sp, #112
    bl sy_trim_uni
    ldp x0, x1, [sp, #112]
    cbnz x1, 22f
21: ADDR x9, sy_pm_d_empc
    mov x10, #sy_pm_d_empc_len
    stp x9, x10, [sp, #96]
    b .Lpm_emit
22: ADDR x2, sy_s_empty_obj
    mov x3, #sy_s_empty_obj_len
    bl sy_str_eq
    cbz x0, 9f                      // non-trivial v2 JSON -> NOT_MINE (matches conflict.rt)
    ADDR x9, sy_pm_d_obj
    mov x10, #sy_pm_d_obj_len
    stp x9, x10, [sp, #96]
    b .Lpm_emit

.Lpm_cap_diag:
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x21, x9, x24
    str x24, [x23, #CTX_OUT_LEN]
    add x0, x21, #1
    bl SYM(arena_alloc)
    stp x0, x21, [sp, #96]
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x21
    bl sy_memcpy

.Lpm_emit:
    bl SYM(error_is_json)
    cbz x0, 3f
    SY_PUT sy_pm_j1
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    SY_PUT sy_pm_j2
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    SY_PUT sy_pm_j3
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    SY_PUT sy_pm_j4
    b 4f
3:  SY_PUT sy_pm_t1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    SY_PUT sy_pm_t2
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    SY_PUT sy_pm_t3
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

// sy_check_ephemeral_and_ret(x0=SYNC_CTX *sc, x1=SET *set) -> -2 ok, >=0 error status, NOT_MINE err.
// Shared by --no-db, absent-DB, and aged-schema non-force flush (ephemeral_stale_err + first_expired_tombstone_id).
sy_check_ephemeral_and_ret:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:   SV jsonl_ids (24B)
    // [sp, #88..95]:   nonblank_cnt
    // [sp, #96..119]:  SV missing_ids (24B)
    mov x19, x0                     // sc
    mov x20, x1                     // set
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #64
    add x3, sp, #88
    bl sy_lenient_jsonl_ids
    tbnz x0, #63, 9f
    ldr x9, [sp, #88]               // nonblank
    ldr x10, [x20, #S_COUNT]        // non-ephemeral count
    cmp x10, x9
    b.hs 2f
    // Ephemeral/wisp lines were skipped!
    cbnz x10, 1f
    mov x0, x9
    bl sy_emit_empty_db_err
    b 10f
1:  stp xzr, xzr, [sp, #(96 + SV_P)]
    str xzr, [sp, #(96 + SV_CAP)]
    ldp x21, x22, [sp, #(64 + SV_P)]
    mov x23, #0
11: cmp x23, x22
    b.hs 13f
    mov x0, x20
    add x9, x21, x23, lsl #4
    ldp x1, x2, [x9]
    bl SYM(set_find)
    tbz x0, #63, 12f
    add x0, sp, #96
    add x9, x21, x23, lsl #4
    ldp x1, x2, [x9]
    bl sy_sv_push
12: add x23, x23, #1
    b 11b
13: add x0, sp, #96
    bl sy_sv_sort
    ldr x0, [x20, #S_COUNT]
    ldr x1, [sp, #(64 + SV_N)]
    add x2, sp, #96
    bl sy_emit_stale_err
    b 10f

2:  // Check expired tombstones under retention
    ldr x9, [x19, #SY_RETENTION]
    cbz x9, 8f
    ldp x21, x22, [x20, #S_ISSUES]
    mov x23, #0
    mov x24, #0                     // found_expired = 0
21: cmp x23, x22
    b.hs 23f
    mov x9, #ISSUE_SIZE
    madd x0, x23, x9, x21
    ldr x1, [x19, #SY_NOW]
    ldr x2, [x19, #SY_RETENTION]
    bl sy_issue_is_exportable
    cbnz x0, 22f
    mov x24, #1
    b 23f
22: add x23, x23, #1
    b 21b
23: cbz x24, 8f
    // Retention export needed! Verify every terminal issue in JSONL has explicit closed_at (matches br 0.7.6);
    // otherwise emit retention conflict on the first differing issue; if all match, return -3 to trigger export!
    mov x23, #0
24: cmp x23, x22
    b.hs 7f
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x21
    ldr w9, [x24, #I_BITS]
    tbz w9, #4, 25f                 // !IB_TERMINAL -> ok
    ldr x9, [x24, #(I_CLOSED_AT + 8)]
    cbnz x9, 25f                    // has explicit closed_at -> matches DB!
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    SY_PUT sy_ef_ret_a
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    SY_PUT sy_ef_ret_b
    ldr x9, [x21, #CTX_OUT_LEN]
    sub x23, x9, x22
    str x22, [x21, #CTX_OUT_LEN]
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x21, #CTX_OUT_PTR]
    add x1, x1, x22
    mov x2, x23
    bl sy_memcpy
    mov x0, x24
    mov x1, x23
    bl SYM(error_sync_conflict)
    b 10f
25: add x23, x23, #1
    b 24b
7:  mov x0, #-3                     // clean retention export certified!
    b 10f
8:  mov x0, #-2
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// sy_finish_manifest(x0=SYNC_CTX *sc) -> exit status (NEVER NOT_MINE!)
sy_finish_manifest:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   STR canon_dir
    // [sp, #80..95]:   STR abs_manifest
    // [sp, #96..103]:  orig out_len
    // [sp, #104..111]: lock_path ptr
    // [sp, #128..]:    STAT_STRUCT
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]
    // Canonical abs path "<canon_dir>/.manifest.json"
    ldr x0, [x19, #(SY_SETUP + SU_DIR)]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbz x0, 1f
    ldp x9, x10, [x19, #(SY_SETUP + SU_DIR)]
    stp x9, x10, [sp, #64]
1:  ldp x0, x1, [sp, #64]
    ADDR x2, sy_suf_manifest
    bl sy_join_cstr
    mov x21, x0
    bl sy_c_len
    stp x21, x0, [sp, #80]          // abs_manifest STR
    // Relative path "<SU_DIR>/.manifest.json"
    ldp x0, x1, [x19, #(SY_SETUP + SU_DIR)]
    ADDR x2, sy_suf_manifest
    bl sy_join_cstr
    mov x22, x0                     // rel manifest C str
    // Check lstat: if exists and not regular file -> error_config("Path '<abs>' must be a regular file")
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #128
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 91f
    add x9, sp, #128
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.eq 2f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    SY_PUT sy_ef_man_reg_a
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    SY_PUT sy_ef_man_reg_b
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x21, x9, x24
    str x24, [x23, #CTX_OUT_LEN]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x21
    bl sy_memcpy
    mov x0, x22
    mov x1, x21
    bl SYM(error_config)
    b 10f

2:  // Take .manifest.json family lock
    add x0, x19, #SY_SETUP
    ADDR x1, sy_suf_manifest
    bl sy_jsonl_lock_path
    str x0, [sp, #104]
    ldr x1, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    bl sy_lock_file_ex
    tbnz x0, #63, 92f
    mov x23, x0                     // lock fd
    // Build manifest JSON body in g_ctx out buffer
    ADDR x24, SYM(g_ctx)
    ldr x9, [x24, #CTX_OUT_LEN]
    str x9, [sp, #96]
    SY_PUT sy_mj_a
    ldp x0, x1, [x19, #SY_NOW_RFC]
    bl SYM(out_quoted)
    SY_PUT sy_mj_b
    ldr x0, [x20, #SM_EXP_ISSUES]
    bl SYM(out_u64)
    SY_PUT sy_mj_c
    add x0, x20, #SM_EXP_HASH_HEX
    mov x1, #64
    bl SYM(out_quoted)
    SY_PUT sy_mj_d
    ldr x21, [x20, #SM_EXP_ISSUES]
    cbnz x21, 3f
    SY_PUT sy_mj_arr_empty
    b 4f
3:  // Pretty exported_ids array
    mov x24, #0                     // idx
31: cmp x24, x21
    b.hs 35f
    cbnz x24, 32f
    SY_PUT sy_mj_arr_first
    b 33f
32: SY_PUT sy_mj_arr_next
33: ldr x9, [x20, #SM_EXP_ORDER]
    ldr w9, [x9, x24, lsl #2]
    ldr x10, [x19, #SY_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x9, x9, x11, x10
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_quoted)
    add x24, x24, #1
    b 31b
35: SY_PUT sy_mj_arr_end
4:  SY_PUT sy_mj_e
    ldp x0, x1, [x19, #SY_POLICY_CANON]
    bl SYM(out_quoted)
    SY_PUT sy_mj_f
    // Extract manifest bytes from out buffer and write mode 0600
    ADDR x24, SYM(g_ctx)
    ldr x9, [x24, #CTX_OUT_LEN]
    ldr x10, [sp, #96]
    sub x21, x9, x10                // len
    str x10, [x24, #CTX_OUT_LEN]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x9, SYM(g_ctx)
    ldr x1, [x9, #CTX_OUT_PTR]
    ldr x10, [sp, #96]
    add x1, x1, x10
    mov x2, x21
    bl sy_memcpy
    mov x0, x22                     // rel path
    mov x1, x24                     // bytes
    mov x2, x21                     // len
    mov x3, #0600
    bl SYM(file_put_mode)
    mov x21, x0
    mov x0, x23
    bl SYM(sys_close)
    cbnz x21, 93f
    mov x0, x19
    mov x1, #0
    add x2, sp, #80
    bl sy_emit_flush_output
    b 10f
91: bl sy_emit_io_err
    b 10f
92: cmn x0, #E_WOULDBLOCK
    b.ne 91b
    ldr x0, [sp, #104]
    bl sy_c_len
    mov x2, x0
    ldr x1, [sp, #104]
    ADDR x0, sy_role_jsonl_c
    ldr x3, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x4, #0
    bl SYM(error_write_lock_timeout)
    cmn x0, #1
    b.ne 10f
    mov x0, #7
    b 10f
93: mov x0, x21
    bl sy_emit_io_err
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// ---- Flush error builders (all copy message into arena, restore CTX_OUT_LEN, emit via error_config / error_sync_conflict)

// sy_emit_empty_db_err(x0=existing_count) -> exit status
sy_emit_empty_db_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    SY_PUT sy_ef_empty_a
    mov x0, x19
    bl SYM(out_u64)
    SY_PUT sy_ef_empty_b
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x19, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    add x0, x19, #1
    bl SYM(arena_alloc)
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x21, x0
    mov x2, x19
    bl sy_memcpy
    mov x0, x21
    mov x1, x19
    bl SYM(error_config)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_emit_stale_err(x0=db_count, x1=jsonl_unique, x2=SV *missing_sorted) -> exit status
sy_emit_stale_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // db_count
    mov x20, x1                     // jsonl_unique
    mov x21, x2                     // SV *missing_sorted
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    SY_PUT sy_ef_stale_a
    mov x0, x19
    bl SYM(out_u64)
    SY_PUT sy_ef_stale_b
    mov x0, x20
    bl SYM(out_u64)
    SY_PUT sy_ef_stale_c
    ldr x0, [x21, #SV_N]
    bl SYM(out_u64)
    SY_PUT sy_ef_stale_d
    ldp x24, x25, [x21, #SV_P]      // ptr, total
    mov x9, #10
    cmp x25, x9
    csel x26, x25, x9, lo           // show = min(total, 10)
    mov x19, #0
1:  cmp x19, x26
    b.hs 2f
    cbz x19, 11f
    SY_PUT sy_c_comma_sp
11: add x9, x24, x19, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x19, x19, #1
    b 1b
2:  cmp x25, #10
    b.ls 3f
    SY_PUT sy_ef_stale_more
    sub x0, x25, #10
    bl SYM(out_u64)
    SY_PUT sy_ef_stale_more2
3:  SY_PUT sy_ef_stale_e
    ldr x9, [x22, #CTX_OUT_LEN]
    sub x24, x9, x23
    str x23, [x22, #CTX_OUT_LEN]
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x25, x0
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl sy_memcpy
    mov x0, x25
    mov x1, x24
    bl SYM(error_config)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_emit_collided_err(x0=SV *unknown_ids) -> exit status
sy_emit_collided_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // SV *
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    SY_PUT sy_ef_coll_a
    ldp x22, x23, [x19, #SV_P]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    cbz x24, 11f
    SY_PUT sy_c_comma_sp
11: add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x24, x24, #1
    b 1b
2:  SY_PUT sy_ef_coll_b
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl sy_memcpy
    mov x0, x23
    mov x1, x22
    bl SYM(error_sync_conflict)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_emit_noop_mismatch_err(x0=stored_p, x1=stored_n, x2=obs_p, x3=obs_n) -> exit status
sy_emit_noop_mismatch_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    SY_PUT sy_ef_noop_m1
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    SY_PUT sy_ef_noop_m2
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    SY_PUT sy_ef_noop_m3
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x19, x9, x24
    str x24, [x23, #CTX_OUT_LEN]
    add x0, x19, #1
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x19
    bl sy_memcpy
    mov x0, x20
    mov x1, x19
    bl SYM(error_config)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_check_policy_yaml(x0=SETUP *setup) -> 1 if .beads/policy.yaml exists (may emit stderr warnings -> NOT_MINE), 0 else
sy_check_policy_yaml:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    ldp x0, x1, [x0, #SU_DIR]
    ADDR x2, sy_suf_policy_yaml
    bl sy_join_cstr
    add x1, sp, #32
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 1f
    mov x0, #1
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// sy_crc32c(x0=buf, x1=len) -> w0=crc32c (leaf)
sy_crc32c:
    mov w2, #0xFFFFFFFF
    movz w5, #0x3b78
    movk w5, #0x82f6, lsl #16
1:  cbz x1, 3f
    ldrb w3, [x0], #1
    eor w2, w2, w3
    mov w4, #8
2:  and w6, w2, #1
    neg w6, w6
    and w6, w6, w5
    lsr w2, w2, #1
    eor w2, w2, w6
    subs w4, w4, #1
    b.ne 2b
    sub x1, x1, #1
    b 1b
3:  mvn w0, w2
    ret

// sy_cert_record_at(x0=buf, x1=len, x2=at) -> x0=size or 0
sy_cert_record_at:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x2, x1
    b.hs 9f
    sub x21, x1, x2                 // rem
    cmp x21, #16
    b.lo 9f
    add x19, x0, x2                 // p
    mov x0, x19
    mov x1, #10
    ADDR x2, sy_cert_magic
    mov x3, #10
    bl sy_str_eq
    cbz x0, 9f
    // Unaligned u32 LE at p+10
    ldrb w9, [x19, #10]
    ldrb w10, [x19, #11]
    orr w9, w9, w10, lsl #8
    ldrb w10, [x19, #12]
    orr w9, w9, w10, lsl #16
    ldrb w10, [x19, #13]
    orr w9, w9, w10, lsl #24
    mov x20, x9                     // size
    cmp x20, #156
    b.lo 9f
    cmp x20, x21
    b.hi 9f
    // Trailing size at p + size - 4
    sub x9, x20, #4
    ldrb w10, [x19, x9]
    add x9, x9, #1
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #8
    add x9, x9, #1
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #16
    add x9, x9, #1
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #24
    cmp x10, x20
    b.ne 9f
    // CRC32C at p + size - 8
    sub x22, x20, #8
    mov x0, x19
    mov x1, x22
    bl sy_crc32c
    ldrb w10, [x19, x22]
    add x9, x22, #1
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #8
    add x9, x22, #2
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #16
    add x9, x22, #3
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #24
    cmp w0, w10
    b.ne 9f
    mov x0, x20
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_cert_record_size(x0=buf, x1=len) -> x0=size or 0
sy_cert_record_size:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x1, #16
    b.lo 9f
    sub x9, x1, #4
    ldrb w10, [x0, x9]
    add x9, x9, #1
    ldrb w11, [x0, x9]
    orr w10, w10, w11, lsl #8
    add x9, x9, #1
    ldrb w11, [x0, x9]
    orr w10, w10, w11, lsl #16
    add x9, x9, #1
    ldrb w11, [x0, x9]
    orr w10, w10, w11, lsl #24
    mov x20, x10                    // size
    cmp x20, #16
    b.lo 9f
    cmp x20, x1
    b.hi 9f
    sub x9, x1, x20
    add x19, x0, x9                 // one = buf + len - size
    mov x0, x19
    mov x1, #10
    ADDR x2, sy_cert_magic
    mov x3, #10
    bl sy_str_eq
    cbz x0, 9f
    ldrb w10, [x19, #10]
    ldrb w11, [x19, #11]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x19, #12]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x19, #13]
    orr w10, w10, w11, lsl #24
    cmp x10, x20
    b.ne 9f
    sub x22, x20, #8
    mov x0, x19
    mov x1, x22
    bl sy_crc32c
    ldrb w10, [x19, x22]
    add x9, x22, #1
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #8
    add x9, x22, #2
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #16
    add x9, x22, #3
    ldrb w11, [x19, x9]
    orr w10, w10, w11, lsl #24
    cmp w0, w10
    b.ne 9f
    mov x0, x20
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_cert_is_legible(x0=buf, x1=len) -> 1 legible, 0 broken
sy_cert_is_legible:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    cbz x20, 7f
    bl sy_cert_record_size
    cbnz x0, 7f
    // is_torn_cert
    mov x21, #0                     // at = 0
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl sy_cert_record_at
    cbz x0, 2f
    add x21, x21, x0
    b 1b
2:  cmp x21, x20
    b.hi 8f
    add x22, x19, x21               // rest
    sub x9, x20, x21                // rlen
    cmp x9, #8
    b.hs 3f
    cbnz x21, 7f
    mov x0, x22
    mov x1, x9
    ADDR x2, sy_cert_magic
    mov x3, x9
    bl sy_str_eq
    b 9f
3:  cmp x9, #156
    b.hs 8f
    mov x21, x9                     // save rlen across bl
    mov x0, x22
    mov x1, #8
    ADDR x2, sy_cert_magic
    mov x3, #8
    bl sy_str_eq
    cbz x0, 8f
    cmp x21, #10
    b.lo 7f
    ldrb w9, [x22, #8]
    cmp w9, #4
    b.ne 8f
    ldrb w9, [x22, #9]
    cbnz w9, 8f
    cmp x21, #14
    b.lo 7f
    ldrb w10, [x22, #10]
    ldrb w11, [x22, #11]
    orr w10, w10, w11, lsl #8
    ldrb w11, [x22, #12]
    orr w10, w10, w11, lsl #16
    ldrb w11, [x22, #13]
    orr w10, w10, w11, lsl #24
    cmp x10, x21
    b.hi 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_filter_nodb_deps(x0=ISSUE *iss, x1=SET *set): drops dangling non-external: deps in-place on an arena copy.
sy_filter_nodb_deps:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // iss
    mov x20, x1                     // set
    ldr x21, [x19, #I_DEPS]
    ldr w22, [x19, #I_NDEPS]
    cbz w22, 9f
    mov x9, #DEP_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // out_deps
    mov x24, #0                     // out_n
    mov x25, #0                     // i
1:  cmp x25, x22
    b.hs 8f
    mov x9, #DEP_SIZE
    madd x26, x25, x9, x21          // &deps[i]
    ldp x0, x1, [x26, #D_TARGET]
    bl SYM(id_like_external)
    cbnz x0, 3f
    // Else keep only if target is in SET
    mov x0, x20
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 4f
3:  mov x9, #DEP_SIZE
    madd x0, x24, x9, x23
    mov x1, x26
    mov x2, #DEP_SIZE
    bl sy_memcpy
    add x24, x24, #1
4:  add x25, x25, #1
    b 1b
8:  str x23, [x19, #I_DEPS]
    str w24, [x19, #I_NDEPS]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_check_openers_lock(x0=SETUP *setup) -> 0 ok, NOT_MINE if .br-db-openers-<hash>.lock is link/dir/unwritable
sy_check_openers_lock:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:   STR canon_dir
    // [sp, #64..95]:   sha256[32]
    // [sp, #96..159]:  hex[64]
    // [sp, #192..]:    struct stat
    mov x19, x0                     // setup
    // Extract "/basename" of SU_DB (e.g. "/beads.db")
    ldp x20, x21, [x19, #SU_DB]
    mov x9, x21
1:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x20, x9]
    CMP_SEP w10
    b.ne 1b
    add x20, x20, x9                // "/basename"
    sub x21, x21, x9                // len
    // Canonicalize SU_DIR
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbz x0, 2f
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #48]
2:  // Build sha256 key: "beads-rust-database-openers-v1\0" (31 bytes) + canon_dir + "/basename"
    ldr x9, [sp, #56]
    add x0, x9, x21
    add x0, x0, #32
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, sy_auth_openers_v1
    mov x2, #31
    bl sy_memcpy
    ldp x1, x2, [sp, #48]
    bl sy_memcpy
    mov x1, x20
    mov x2, x21
    bl sy_memcpy
    sub x1, x0, x22
    mov x0, x22
    add x2, sp, #64
    LOCK_SHA256 #31
    add x0, sp, #64
    add x1, sp, #96
    bl SYM(hex32)
    // Build "<setup.dir>/.br-db-openers-<24hex>.lock\0"
    ldr x9, [x19, #(SU_DIR + 8)]
    add x0, x9, #64
    bl SYM(arena_alloc)
    mov x22, x0
    ldp x1, x2, [x19, #SU_DIR]
    bl sy_memcpy
    ADDR x1, sy_suf_olock_pfx
    mov x2, #16                     // "/.br-db-openers-"
    bl sy_memcpy
    add x1, sp, #96
    mov x2, #24
    bl sy_memcpy
    ADDR x1, sy_suf_lock_ext
    mov x2, #6                      // ".lock\0"
    bl sy_memcpy
    // lstat: ENOENT -> ok; else must be regular file AND openable O_RDWR | O_NONBLOCK | O_NOFOLLOW
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #192
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 8f
    tbnz x0, #63, 9f
    add x9, sp, #192
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 9f
    mov x0, x22
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    bl SYM(sys_close)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// sy_check_db_write_health(x0=SYNC_CTX *sc) -> 0 ok (if !no_db && SU_HAS_DB, SY_DB is opened & meta read or SF_B_IS_EMPTY_DB/AGED set), NOT_MINE bad
// Runs BEFORE hold_take so we NEVER create lock files when returning NOT_MINE on a damaged/unsupported DB!
sy_check_db_write_health:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..163]:  100-byte DB header buffer
    // [sp, #176..191]: STR main_map (for --no-db torn WAL)
    // [sp, #192..195]: u32 old_ver (for import_old_schema_safe)
    // [sp, #200..207]: wal_size (for --no-db torn WAL)
    // [sp, #240..]:    struct stat
    mov x19, x0                     // sc
    mov x24, #0                     // opened DB* (0 until db_open succeeds)
    ldr x20, [x19, #SY_OPTS]
    ldr w9, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbz w9, 8f                      // no DB file -> nothing to inspect here

    // 1. Open SU_DB O_RDWR | O_NONBLOCK | O_NOFOLLOW (store.rt::is_open)
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x21, x0                     // fd
    add x1, sp, #240
    bl SYM(sys_fstat)
    tbnz x0, #63, 91f
    add x9, sp, #240
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 91f
    ldr x22, [sp, #(240 + STAT_SIZE_OFF)]
    // Read first 100 bytes if size >= 100
    mov x23, #0                     // is_database
    cmp x22, #100
    b.lo 11f
    mov x0, x21
    add x1, sp, #64
    mov x2, #100
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #100
    b.ne 91f
    add x0, sp, #64
    mov x1, #16
    ADDR x2, sy_s_sqlite_magic
    mov x3, #16
    bl sy_str_eq
    mov x23, x0
11: mov x0, x21
    bl SYM(sys_close)
    // If --no-db and NOT a SQLite database: ignore non-DB beads.db (write.rt:1359)
    tbnz x20, #SO_B_NO_DB, 12f
    cbnz x23, 2f
    // !no_db and not SQLite: check 0-byte empty DB (store.rt::is_empty_db_file)!
    add x0, x19, #SY_SETUP
    bl sy_is_empty_db_file
    cbz x0, 95f
    add x0, x19, #SY_SETUP
    bl sy_check_openers_lock
    cbnz x0, 9f
    ldr x9, [x19, #SY_META]
    ldr x10, [x9, #SM_FLAGS]
    orr x10, x10, #(1 << SF_B_IS_EMPTY_DB)
    str x10, [x9, #SM_FLAGS]
    b 8f
12: cbz x23, 8f

2:  // 2a. Check .br-db-openers-<hash>.lock is not a symlink/dir/read-only (write.rt::is_opener_shut)
    add x0, x19, #SY_SETUP
    bl sy_check_openers_lock
    cbnz x0, 9f

    // 2b. Check -journal (both --no-db with valid DB and !no_db): must be absent or 0-byte regular file (writable if !no_db)
    ldp x0, x1, [x19, #(SY_SETUP + SU_DB)]
    ADDR x2, sy_suf_journal
    bl sy_join_cstr
    mov x21, x0
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 3f
    tbnz x0, #63, 9f
    add x9, sp, #240
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 95f
    ldr x10, [sp, #(240 + STAT_SIZE_OFF)]
    cbnz x10, 95f                   // non-empty -journal -> check damage_open_failed!
    tbnz x20, #SO_B_NO_DB, 3f
    mov x0, x21
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    bl SYM(sys_close)

3:  // 3. When !no_db: check header write/read version (is_of_one_format: byte[18]==byte[19] && 1<=byte[18]<=2)
    tbnz x20, #SO_B_NO_DB, 4f
    ldrb w9, [sp, #(64 + 18)]
    ldrb w10, [sp, #(64 + 19)]
    cmp w9, w10
    b.ne 95f
    sub w11, w9, #1
    cmp w11, #1
    b.hi 95f

    // 4. Check .fsqlite-migration-state not a FIFO
    ldp x0, x1, [x19, #(SY_SETUP + SU_DB)]
    ADDR x2, sy_suf_mig_state
    bl sy_join_cstr
    add x1, sp, #240
    bl SYM(sys_stat)
    tbnz x0, #63, 31f
    add x9, sp, #240
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFIFO
    b.eq 9f

31: // 5. Check -wal is writable if present (store.rt::is_open(wal))
    ldp x0, x1, [x19, #(SY_SETUP + SU_DB)]
    ADDR x2, sy_suf_wal
    bl sy_join_cstr
    NUMBER w1, (O_RDWR | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 4f
    tbnz x0, #63, 95f
    bl SYM(sys_close)

4:  // 6. Open DB via db_open (also lets wal.S::w_check_certs_on_ok emit AUTO_REC_REFUSED on broken/dir -wal-cert)
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    mov x1, x24
    bl SYM(db_open)
    cbnz x0, 44f
    tbnz x20, #SO_B_NO_DB, 42f
    // 7. If active WAL frames exist (DB_WAL_TABLE != 0), verify -wal-cert is absent/dangling or legible regular file (via wal_take, never mmap!)
    ldr x9, [x24, #DB_WAL_TABLE]
    cbz x9, 41f
    ldp x0, x1, [x19, #(SY_SETUP + SU_DB)]
    ADDR x2, sy_suf_wal_cert
    bl sy_join_cstr
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 41f
    tbnz x0, #63, 9f
    mov x21, x0
    add x1, sp, #240
    bl SYM(sys_fstat)
    tbnz x0, #63, 91f
    add x9, sp, #240
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 91f
    ldr x22, [sp, #(240 + STAT_SIZE_OFF)]
    cbz x22, 33f
    mov x0, x21
    mov x1, x22
    bl SYM(wal_take)                // reads & closes fd
    tbnz x0, #63, 9f
    mov x1, x22
    bl sy_cert_is_legible
    cbz x0, 9f
    b 41f
33: mov x0, x21
    bl SYM(sys_close)

41: mov x0, x24
    add x1, x19, #SY_SETUP
    bl SYM(mend_look)
    // If schema has user-added indexes on flush-modified tables, defer to NOT_MINE
    ldr w9, [x24, #DB_FLAGS]
    tbnz w9, #6, 9f                 // DBF_ADDED_FLUSH_UNSAFE
    // Save opened DB for .Lf_with_db and verify required tables/indexes (Use::Flush) BEFORE locking!
    mov x0, x24
    mov x1, #1                      // is_flush = 1
    bl sy_check_db_trees
    cbnz x0, 95f
    mov x0, x24
    add x1, x19, #SY_SETUP
    bl SYM(config_once)
    cbnz x0, 9f
    str x24, [x19, #SY_DB]
    str x24, [x19, #(SY_SETUP + SU_OPENED)]
    mov x0, x24
    ldr x1, [x19, #SY_META]
    bl sy_read_db_meta
    cbnz x0, 95f
    ldr x9, [x19, #SY_META]
    ldr x9, [x9, #SM_FLAGS]
    tbnz x9, #SF_B_MERGE_PEND, 95f
    b 8f

44: // db_open failed: under --no-db with torn -wal (1..31B), open main DB image alone to check merge_pending!
    // (!no_db aged/corrupt/bad-WAL DB -> check damage_open_failed!)
    mov x24, #0
    tbz x20, #SO_B_NO_DB, 95f
45: // --no-db and db_open failed: if -wal is torn (<32 bytes), open main DB image alone to check merge_pending!
    ldp x0, x1, [x19, #(SY_SETUP + SU_DB)]
    ADDR x2, sy_suf_wal
    bl sy_join_cstr
    str xzr, [sp, #200]
    add x1, sp, #200
    mov x2, #0
    bl sy_stat_is_reg_follow
    cbz x0, 95f
    ldr x9, [sp, #200]
    cbz x9, 95f
    cmp x9, #32
    b.hs 95f
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    add x1, sp, #176
    bl SYM(file_map)
    cbnz x0, 95f
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    mov x1, x24
    add x2, sp, #176
    bl SYM(db_open_image)
    cbnz x0, 95f

42: // Under --no-db with valid DB: check no merge_pending in metadata
    mov x0, #SM_SIZE
    bl SYM(arena_alloc)
    mov x23, x0
    mov x0, x24
    mov x1, x23
    bl sy_read_db_meta
    cbnz x0, 95f
    ldr x9, [x23, #SM_FLAGS]
    tbnz x9, #SF_B_MERGE_PEND, 95f
8:  mov x0, #0
    b 99f
91: mov x0, x21
    bl SYM(sys_close)
    b 9f
95: add x0, x19, #SY_SETUP
    mov x1, #0
    mov x9, #2                      // DMG_NO_DB
    tst x20, #(1 << SO_B_NO_DB)
    csel x1, x9, x1, ne
    bl SYM(damage_open_failed)
    tbnz x20, #SO_B_NO_DB, 9f
    cbz x24, 9f
    add x0, x19, #SY_SETUP
    mov x1, x24
    bl SYM(damage_flush_page_err)
9:  mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// sy_is_error_policy_valid(x0=SYNC_CTX *sc) -> 1 valid (or omitted), 0 invalid (pure peek, emits nothing)
sy_is_error_policy_valid:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x9, [x0, #SY_OPTS]
    tbz x9, #SO_B_HAS_EPOL, 7f
    ldp x19, x20, [x0, #SY_POLICY_RAW]
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_strict
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_best_effort
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_best_under
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_best
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_partial
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_req_core
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_req_under
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, sy_s_core
    bl sy_str_eq_lower_c
    cbnz x0, 7f
    mov x0, #0
    b 8f
7:  mov x0, #1
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sy_analyze_partial_ids(x0=SYNC_CTX *sc, x1=SV *ids_out, x2=u64 *nonblank_out) -> -2 ok, >=0 error exit code, NOT_MINE
.macro SY_SKIP_WS at, end, byte
901: cmp \at, \end
    b.hs 903f
    ldrb \byte, [\at]
    cmp \byte, #32
    b.eq 902f
    cmp \byte, #9
    b.eq 902f
    cmp \byte, #13
    b.ne 903f
902: add \at, \at, #1
    b 901b
903:
.endm
// Matches jsonlerr.rt::analyze_partial_ids (untrimmed line columns, struct PartialId integer error, duplicate ID check).
sy_analyze_partial_ids:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR id
    // [sp, #112..127]: STR abs_jsonl
    // [sp, #128]:      nonblank_out ptr
    // [sp, #136]:      line_num (1-based)
    mov x19, x0                     // sc
    mov x20, x1                     // ids_out
    str x2, [sp, #128]
    stp xzr, xzr, [x20, #SV_P]
    str xzr, [x20, #SV_CAP]
    cbz x2, 1f
    str xzr, [x2]
1:  ldp x21, x22, [x19, #SY_OLD_JSONL]
    add x22, x21, x22               // end_ptr
    str xzr, [sp, #136]             // line_num = 0
2:  cmp x21, x22
    b.hs 80f
    ldr x9, [sp, #136]
    add x9, x9, #1
    str x9, [sp, #136]              // line_num++
    mov x23, x21                    // line_start
3:  cmp x21, x22
    b.hs 4f
    ldrb w9, [x21]
    cmp w9, #10
    b.eq 4f
    add x21, x21, #1
    b 3b
4:  mov x24, x21                    // line_end (before '\n')
    cmp x21, x22
    b.hs 41f
    add x21, x21, #1                // advance past '\n'
41: // Strip trailing '\r'
    cmp x24, x23
    b.ls 42f
    ldrb w9, [x24, #-1]
    cmp w9, #13
    b.ne 42f
    sub x24, x24, #1
42: // Check if line is blank (sy_trim_uni takes x0=p, x1=n, x2=STR *out)
    mov x0, x23
    sub x1, x24, x23
    add x2, sp, #96
    bl sy_trim_uni
    ldr x9, [sp, #104]
    cbz x9, 2b                      // blank line -> skip
    mov x0, x23
    sub x1, x24, x23
    bl SYM(k_utf8)
    cbnz x0, 425f
    ADDR x0, sy_bad_utf8
    mov x1, #sy_bad_utf8_len
    bl SYM(error_io)
    b 99f
425: // Advance from RAW line_start over ASCII JSON whitespace (' ', '\t', '\r') to get exact 1-based column!
    mov x25, x23
43: cmp x25, x24
    b.hs 2b
    ldrb w9, [x25]
    cmp w9, #32
    b.eq 431f
    cmp w9, #9
    b.eq 431f
    cmp w9, #13
    b.ne 44f
431: add x25, x25, #1
    b 43b
44: sub x26, x25, x23
    add x26, x26, #1                // x26 = 1-based col of first non-ws byte!
    ldrb w9, [x25]
    cmp w9, #'{'
    b.eq 50f
    // Non-object first byte: check integer literal (optional '-' + digits + trailing ws)
    mov x27, x25
    cmp w9, #'-'
    b.ne 45f
    add x27, x27, #1
    cmp x27, x24
    b.hs 47f
    ldrb w9, [x27]
45: sub w10, w9, #'0'
    cmp w10, #9
    b.hi 47f
    // Scan remaining digits
451: add x27, x27, #1
    cmp x27, x24
    b.hs 452f
    ldrb w10, [x27]
    sub w11, w10, #'0'
    cmp w11, #9
    b.ls 451b
452: // Ensure rest of line is only ASCII ws
    mov x28, x27
453: cmp x28, x24
    b.hs 46f
    ldrb w10, [x28]
    cmp w10, #32
    b.eq 454f
    cmp w10, #9
    b.eq 454f
    cmp w10, #13
    b.ne 70f                        // fallback to error_jsonl
454: add x28, x28, #1
    b 453b
46: // Emit: Invalid JSON at line N: invalid type: integer `<tok>`, expected struct PartialId at line 1 column C
    sub x26, x27, x23               // where the number ends
    ADDR x28, SYM(g_ctx)
    ldr x23, [x28, #CTX_OUT_LEN]
    SY_PUT sy_ef_ij_a
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    SY_PUT sy_ef_ij_int1
    mov x0, x25
    sub x1, x27, x25
    bl SYM(out_bytes)
    SY_PUT sy_ef_ij_int2
    mov x0, x26
    bl SYM(out_u64)
    b 65f

47: // Check if invalid JSON starter byte (not '[', '"', 't', 'f', 'n') -> expected value at line 1 column C
    cmp w9, #'['
    b.eq 60f
    cmp w9, #'"'
    b.eq 70f
    cmp w9, #'t'
    b.eq 70f
    cmp w9, #'f'
    b.eq 70f
    cmp w9, #'n'
    b.eq 70f
    ADDR x28, SYM(g_ctx)
    ldr x23, [x28, #CTX_OUT_LEN]
    SY_PUT sy_ef_ij_a
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    SY_PUT sy_ef_ij_ev
    mov x0, x26
    bl SYM(out_u64)
    b 65f

50: // Object line: extract "id" via sy_line_extract_id
    mov x0, x25
    sub x1, x24, x25
    add x2, sp, #96
    mov x3, #1
    bl sy_line_extract_id
    tbnz x0, #63, 70f
    // Check duplicate ID!
    mov x0, x20
    ldp x1, x2, [sp, #96]
    bl sy_sv_contains
    cbz x0, 55f
    // Duplicate ID -> Duplicate issue id '<id>' in <abs_jsonl> at line <line_num>
    add x0, x19, #SY_SETUP
    add x1, sp, #112
    bl sy_abs_jsonl_path
    ADDR x28, SYM(g_ctx)
    ldr x23, [x28, #CTX_OUT_LEN]
    SY_PUT sy_ef_dup_a
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    SY_PUT sy_ef_dup_b
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    SY_PUT sy_ef_dup_c
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    b 65f

55: mov x0, x20
    ldp x1, x2, [sp, #96]
    bl sy_sv_push
    ldr x9, [sp, #128]
    cbz x9, 2b
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    b 2b

60: // An array: serde takes its first element for the id, and wants the end of it there. An id with escapes or not in ASCII isn't told here
    add x27, x25, #1
    SY_SKIP_WS x27, x24, w9
    cmp x27, x24
    b.hs 69f
    ldrb w9, [x27], #1
    cmp w9, #'"'
    b.ne 69f
61: cmp x27, x24
    b.hs 69f
    ldrb w9, [x27], #1
    cmp w9, #'"'
    b.eq 62f
    cmp w9, #'\\'
    b.eq 69f
    sub w10, w9, #32
    cmp w10, #95
    b.lo 61b
    b 69f
62: SY_SKIP_WS x27, x24, w9
    cmp x27, x24
    b.hs 69f
    ldrb w9, [x27], #1
    cmp w9, #','
    b.ne 69f
    SY_SKIP_WS x27, x24, w9
    sub x26, x27, x23               // the column of what stands behind the comma, or of the comma if that is the end
    mov w10, #0
    cmp x27, x24
    b.hs 63f
    add x26, x26, #1
    ldrb w10, [x27]
63: mov x27, x10
    ADDR x28, SYM(g_ctx)
    ldr x23, [x28, #CTX_OUT_LEN]
    SY_PUT sy_ef_ij_a
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    cmp x27, #']'
    b.eq 64f
    SY_PUT sy_ef_ij_tc
    b 641f
64: SY_PUT sy_ef_ij_tk
641: mov x0, x26
    bl SYM(out_u64)
    b 65f
69: mov x0, #NOT_MINE
    b 99f

65: // Capture formatted config error message from g_ctx[x23..out_len] and emit error_config
    ldr x9, [x28, #CTX_OUT_LEN]
    sub x24, x9, x23
    str x23, [x28, #CTX_OUT_LEN]
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x25, x0
    ldr x1, [x28, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl sy_memcpy
    mov x0, x25
    mov x1, x24
    bl SYM(error_config)
    b 99f

70: // What serde says of this one line
    add x0, x19, #SY_SETUP
    add x1, sp, #112
    bl sy_abs_jsonl_path
    ldr x9, [sp, #136]
    ADDR x10, SYM(g_je_line)
    str x9, [x10]
    sub x9, x24, x23
    stp x23, x9, [sp, #96]
    add x0, sp, #96
    add x1, sp, #112
    mov x2, #2
    bl SYM(error_jsonl)
    ADDR x10, SYM(g_je_line)
    str xzr, [x10]
    b 99f

80: mov x0, #-2
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// int64_t jsonl_ids_refused(const SETUP *setup, const STR *file): 0 if each line has an id of its own, for which `br` reads the whole file where it
// only wants the ids. Else the status of what it says, or NOT_MINE
FN(jsonl_ids_refused)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = SV the ids
    mov x19, x0
    mov x20, x1
    mov x0, #SY_SIZE
    bl SYM(arena_alloc)
    add x9, x0, #SY_SETUP
    mov x10, #0
1:  ldr x11, [x19, x10]
    str x11, [x9, x10]
    add x10, x10, #8
    cmp x10, #SU_SIZE
    b.lo 1b
    ldp x10, x11, [x20]
    stp x10, x11, [x0, #SY_OLD_JSONL]
    add x1, sp, #32
    mov x2, #0
    bl sy_analyze_partial_ids
    cmn x0, #2
    b.ne 2f
    mov x0, #0
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(jsonl_ids_refused)

// sy_find_exphash_cb(x0=DB_ROW *row, x1=u32 *root_out): sqlite_master walk to find export_hashes rootpage
sy_find_exphash_cb:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #4
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, sy_tbl_exphash
    mov x3, #sy_tbl_exphash_len
    bl sy_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19]
8:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// sy_exphash_id_cb(x0=DB_ROW *row, x1=SV *ids_out): collects issue_id col 0 from export_hashes
sy_exphash_id_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x19
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl sy_sv_push
8:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_check_omitted_ids(x0=SYNC_CTX *sc, x1=SV *omitted) -> -2 ok, >=0 sync_conflict exit code, NOT_MINE err
sy_check_omitted_ids:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]: SV eh_ids (24 bytes)
    // [sp, #96..99]: u32 eh_root
    mov x19, x0                     // sc
    mov x20, x1                     // omitted SV*
    ldr x9, [x20, #SV_N]
    cbz x9, 8f
    stp xzr, xzr, [sp, #(64 + SV_P)]
    str xzr, [sp, #(64 + SV_CAP)]
    str wzr, [sp, #96]
    // Find export_hashes rootpage via sqlite_master (page 1)
    ldr x0, [x19, #SY_DB]
    mov w1, #1
    ADDR x2, sy_find_exphash_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w1, [sp, #96]
    cbz w1, 9f
    ldr x0, [x19, #SY_DB]
    ADDR x2, sy_exphash_id_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Check each omitted ID
    ldp x21, x22, [x20, #SV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #4
    ldp x1, x2, [x9]                // oid
    ldr x0, [x19, #SY_SET]
    bl SYM(set_find)
    tbnz x0, #63, 4f                // not in DB -> ok
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x24, x0, x10, x9
    ldr w9, [x24, #I_BITS]
    tbnz w9, #2, 4f                 // wisp -> ok
    ldp x0, x1, [x24, #I_ID]
    bl sy_has_wisp
    cbnz x0, 4f
    // Is it dirty?
    ldr x9, [x19, #SY_META]
    ldp x10, x11, [x9, #SM_DIRTY_CNT]   // cnt, ptr
    mov x12, #0
2:  cmp x12, x10
    b.hs 3f
    add x13, x11, x12, lsl #4
    ldp x0, x1, [x13]
    ldp x2, x3, [x24, #I_ID]
    stp x10, x11, [sp, #96]         // wait: sp+96..111 is 16 bytes -> safe!
    // Use callee-saved? Don't clobber sp+96..111 past frame (frame=112 -> 96..111 is valid!). Need x12 too -> use x0-x3 with inline scan?
    // Actually sy_str_eq is a leaf function! Wait: calls.py checks cross-module calls only, sy_str_eq is local leaf,
    // AND let's verify: sy_str_eq only clobbers x0-x5! Still keep loop cleanly without touching stack past 112.
    bl sy_str_eq
    cbnz x0, 4f                     // dirty -> ok
    ldr x9, [x19, #SY_META]
    ldp x10, x11, [x9, #SM_DIRTY_CNT]
    add x12, x12, #1
    b 2b
3:  // Is it in export_hashes?
    add x0, sp, #64
    ldp x1, x2, [x24, #I_ID]
    bl sy_sv_contains
    cbnz x0, 4f                     // in export_hashes -> ok
    // Would republish an omitted row!
    ADDR x0, sy_ef_omitted_rep
    mov x1, #sy_ef_omitted_rep_len
    bl SYM(error_sync_conflict)
    b 10f
4:  add x23, x23, #1
    b 1b
8:  mov x0, #-2
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sy_certify_clean_retention(x0=SYNC_CTX *sc) -> -2 certified ok (export!), >=0 conflict exit code, NOT_MINE
sy_certify_clean_retention:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]: STR s1 (db line)
    mov x19, x0                     // sc
    ldr x9, [x19, #SY_META]
    ldr x9, [x9, #SM_BYPASS_CNT]
    cbnz x9, 9f                     // bypass metadata present -> conservative NOT_MINE
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // src_set
    add x0, x19, #SY_OLD_JSONL
    mov x1, x20
    bl SYM(jsonl_read)
    cbnz x0, 9f
    ADDR x26, SYM(g_ctx)
    ldp x21, x22, [x20, #S_ISSUES]  // src_issues, src_cnt
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x21          // inc issue *
    ldr x0, [x19, #SY_SET]
    ldp x1, x2, [x24, #I_ID]
    bl SYM(set_find)
    tbnz x0, #63, 5f                // missing in DB -> differs!
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x25, x0, x10, x9           // actual DB issue *
    // Verify closed_at presence matches (br does not backfill missing closed_at on JSONL during clean retention check!)
    ldr x9, [x24, #I_BYPASS]
    cbnz x9, 5f                     // the database has no such row, or we wouldn't be here
    ldr x9, [x25, #(I_CLOSED_AT + 8)]
    ldr x10, [x24, #(I_CLOSED_AT + 8)]
    cmp x9, #0
    cset w11, ne
    cmp x10, #0
    cset w12, ne
    cmp w11, w12
    b.ne 5f
    // Render export_line(actual) -> arena s1
    ldr x27, [x26, #CTX_OUT_LEN]
    mov x0, x25
    bl SYM(export_line)
    cbnz x0, 91f
    ldr x9, [x26, #CTX_OUT_LEN]
    sub x28, x9, x27
    str x27, [x26, #CTX_OUT_LEN]
    add x0, x28, #1
    bl SYM(arena_alloc)
    stp x0, x28, [sp, #96]
    ldr x1, [x26, #CTX_OUT_PTR]
    add x1, x1, x27
    mov x2, x28
    bl sy_memcpy
    // Render export_line(inc) into g_ctx[x27..out_len] and compare with s1
    mov x0, x24
    bl SYM(export_line)
    cbnz x0, 91f
    ldr x9, [x26, #CTX_OUT_LEN]
    sub x28, x9, x27
    ldr x0, [x26, #CTX_OUT_PTR]
    add x0, x0, x27
    mov x1, x28
    ldp x2, x3, [sp, #96]
    bl sy_str_eq
    str x27, [x26, #CTX_OUT_LEN]
    cbz x0, 5f
    add x23, x23, #1
    b 1b
5:  // Emit: Cannot apply retention during a clean flush: JSONL issue '<id>' differs from the database; reconcile with `br sync --merge` before exporting
    ldr x27, [x26, #CTX_OUT_LEN]
    SY_PUT sy_ef_ret_a
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    SY_PUT sy_ef_ret_b
    ldr x9, [x26, #CTX_OUT_LEN]
    sub x28, x9, x27
    str x27, [x26, #CTX_OUT_LEN]
    add x0, x28, #1
    bl SYM(arena_alloc)
    mov x25, x0
    ldr x1, [x26, #CTX_OUT_PTR]
    add x1, x1, x27
    mov x2, x28
    bl sy_memcpy
    mov x0, x25
    mov x1, x28
    bl SYM(error_sync_conflict)
    b 10f
8:  mov x0, #-2
    b 10f
91: str x27, [x26, #CTX_OUT_LEN]
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// sy_run_flush_only(x0=SYNC_CTX *sc) -> exit status or NOT_MINE
// ============================================================================
sy_run_flush_only:
    sub sp, sp, #624
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..255]:  CM markers[5] (160 bytes)
    // [sp, #256..263]: marker_cnt
    // [sp, #264..287]: SV jsonl_ids (24 bytes)
    // [sp, #288..295]: jsonl_nonblank_cnt
    // [sp, #296..319]: SV purged_ids (24 bytes)
    // [sp, #320..343]: SV omitted_ids (24 bytes)
    // [sp, #344..367]: SV missing_ids (24 bytes)
    // [sp, #368..399]: empty_sha raw (32 bytes)
    // [sp, #400..463]: empty_sha hex (64 bytes)
    // [sp, #464..479]: STR row_hashes_json / abs_jsonl
    // [sp, #480..495]: STR prefix
    // [sp, #496..503]: post_backup_rc (i64: -2 ok, >=0 pre-buffered error)
    // [sp, #504..511]: not 0 where the lines couldn't be made
    // [sp, #512..591]: IMPORT_RESULT (80 bytes)
    // [sp, #592..607]: STR: what is said of a date of a marked issue that can't be read, or 0
    // [sp, #608..623]: STR: and of the first one of all issues
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]        // m
    mov x28, #0                     // hold_active flag (1 once hold_take succeeded)

    // 1. Discover tracker via setup_open (also guards non-empty policy.yaml!)
    add x0, x19, #SY_SETUP
    bl SYM(setup_open)
    cbnz x0, .Lf_notmine
    // Update is_no_db from config/env (setup_open sets F_NO_DB in CTX_FLAGS if config sets no_db!)
    bl SYM(setup_no_db)
    cbz x0, 1f
    ldr x9, [x19, #SY_OPTS]
    orr x9, x9, #(1 << SO_B_NO_DB)
    str x9, [x19, #SY_OPTS]
1:  // Query retention_days
    add x0, x19, #SY_RETENTION
    bl SYM(setup_retention_days)
    cbnz x0, 11f
    str xzr, [x19, #SY_RETENTION]
11: // Query lock_timeout into SY_HOLD + H_TIMEOUT_MS
    add x0, x19, #(SY_HOLD + H_TIMEOUT_MS)
    bl SYM(setup_lock_timeout)
    cbnz x0, 12f
    mov x9, #30000
    str x9, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
12: ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_NO_DB, 121f
    add x0, x19, #SY_SETUP
    mov x1, #0
    bl SYM(wal_not_database)
    cbz x0, 121f
    add x0, x19, #SY_SETUP
    mov x1, #0
    bl SYM(wal_not_database_says)
    b .Lf_ret
121: // Check existing DB write health BEFORE acquiring any locks (so broken DB returns NOT_MINE with zero side effects!)
    mov x0, x19
    bl sy_check_db_write_health
    cbnz x0, .Lf_notmine
    ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_FORCE, 120f      // --force asks nothing about it
    ldr x0, [x19, #SY_META]         // a row import_omitted_ids that br can't read: it says why, in serde_json's words
    add x0, x0, #SM_OMITTED_RAW
    add x1, sp, #320
    bl SYM(omitted_ids_read)
    cbnz x0, .Lf_notmine
120:
    // Check rich TTY mode & width BEFORE acquiring any locks!
    mov x0, x19
    bl sy_check_rich_tty
    cbnz x0, .Lf_notmine

    // If !no_db && !SU_HAS_DB (absent DB): pre-validate before taking locks!
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_NO_DB, 13f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbnz w9, 13f
    // Check orphaned/unmakeable sidecars BEFORE locking
    add x0, x19, #SY_SETUP
    ldr w1, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    bl sy_check_orphan_unmakeable
    cbnz x0, .Lf_notmine
    mov x0, x19
    bl sy_is_error_policy_valid
    cbz x0, 13f                     // invalid policy -> take locks + emit VALIDATION_FAILED!
    bl SYM(setup_prefix_unusable)
    cbnz x0, .Lf_notmine
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 125f                    // absent DB + absent JSONL -> check rich TTY then handle natively!
    // Absent DB + present JSONL: map and check preflight error or valid jsonl_read BEFORE locking!
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    add x1, x19, #SY_OLD_JSONL
    bl SYM(file_map)
    cbnz x0, .Lf_notmine
    orr x21, x21, #(1 << SO_B_HAS_JSONL)
    str x21, [x19, #SY_OPTS]
    add x0, x19, #SY_SETUP
    add x1, sp, #464
    bl sy_abs_jsonl_path
    add x0, x19, #SY_OLD_JSONL
    add x1, sp, #464
    mov x2, #1                      // use_preflight = 1 (absent DB!)
    bl SYM(error_jsonl)
    tbnz x0, #63, 123f              // no preflight error -> verify jsonl_read succeeds before locking!
    mov x22, x0                     // save exit code (in-memory error already buffered in g_ctx!)
    // Acquire HOLD_TWO + HOLD_JSONL matching br's lock creation before returning the buffered error
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 124f
    mov x28, #1
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 124f
    mov x0, x22
    b .Lf_ret
123: // Valid JSONL on absent DB: verify jsonl_read succeeds BEFORE taking any locks!
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_SET]
    add x0, x19, #SY_OLD_JSONL
    ldr x1, [x19, #SY_SET]
    bl SYM(jsonl_read)
    cbnz x0, .Lf_notmine
    // If --force, check rich TTY before locking
    tbz x21, #SO_B_FORCE, 13f
    b 126f
124: // Lock failed -> clear buffered error and return NOT_MINE
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    b .Lf_notmine
125: // Absent DB + absent JSONL
126:
13: // Acquire HOLD_TWO (.write.lock + .br-db-write-*.lock)
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret                // already emitted lock error or NOT_MINE
    mov x28, #1                     // hold is active!

    // Per write.rt::locked_for_at_inner:
    //   no_db -> ALWAYS acquire HOLD_JSONL BEFORE --error-policy (even when issues.jsonl is absent!)
    //   !no_db && !SU_HAS_DB && SU_HAS_JSONL -> acquire HOLD_JSONL BEFORE --error-policy!
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_NO_DB, 135f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 14f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbnz w9, 14f
135: add x0, x19, #SY_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    orr x21, x21, #(1 << SO_B_HAS_JLOCK)
    str x21, [x19, #SY_OPTS]

14: // Under --no-db: check conflict markers BEFORE --error-policy validation (dbwrite.rt:1750)
    tbz x21, #SO_B_NO_DB, 2f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 2f
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    add x1, x19, #SY_OLD_JSONL
    bl SYM(file_map)
    cbnz x0, .Lf_notmine
    orr x21, x21, #(1 << SO_B_HAS_JSONL)
    str x21, [x19, #SY_OPTS]
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #96
    add x3, sp, #256
    bl sy_scan_conflict_markers
    tbnz x0, #63, 2f
    ldr x9, [sp, #256]
    cbz x9, 2f
    add x0, x19, #SY_SETUP
    add x1, sp, #96
    mov x2, x9
    bl sy_emit_conflict_markers
    b .Lf_ret

2:  // Validate --error-policy
    mov x0, x19
    bl sy_validate_error_policy
    cmn x0, #2
    b.ne .Lf_ret

    // Map issues.jsonl if present (if not already mapped above)
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_HAS_JSONL, 25f
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 25f
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    add x1, x19, #SY_OLD_JSONL
    bl SYM(file_map)
    cbnz x0, .Lf_notmine
    orr x21, x21, #(1 << SO_B_HAS_JSONL)
    str x21, [x19, #SY_OPTS]

25: // Acquire HOLD_JSONL | HOLD_ADD (.br-jsonl-write-*.lock) if not already held
    tbnz x21, #SO_B_HAS_JLOCK, 26f
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    orr x21, x21, #(1 << SO_B_HAS_JLOCK)
    str x21, [x19, #SY_OPTS]
26:

    // Compute empty_sha hex into [sp, #400..463]
    ADDR x0, sy_s_nl
    mov x1, #0
    add x2, sp, #368
    bl SYM(jsonl_content_hash)
    add x0, sp, #368
    add x1, sp, #400
    bl SYM(hex32)

    // ---- Dispatch: --no-db / 0-byte-DB / absent-DB / schema-19 DB ----
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_NO_DB, .Lf_nodb
    ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_IS_EMPTY_DB, .Lf_empty_db
    ldr w9, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbnz w9, .Lf_with_db
    tbnz x21, #SO_B_HAS_JSONL, .Lf_rebuild_from_jsonl
    b .Lf_empty_db

// ---- Case B1/B2: Absent DB + absent JSONL, OR 0-byte beads.db ----
// Builds pristine schema-19 DB (cookie-61) in memory BEFORE writing anything; zero NOT_MINE after Step 4!
.Lf_empty_db:
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    bl SYM(newdb_fresh)
    cbnz x0, .Lf_notmine
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_FORCE, .Lf_empty_export
    tbz x21, #SO_B_HAS_JSONL, .Lf_empty_export

    // 0-byte DB + present JSONL + !force:
    // Pre-analyze partial IDs in memory BEFORE committing empty DB (so NOT_MINE leaves zero files touched!)
    mov x0, x19
    add x1, sp, #264
    add x2, sp, #288
    bl sy_analyze_partial_ids
    cmn x0, #1
    b.eq .Lf_notmine
    str x0, [sp, #496]              // -2 ok, or >=0 pre-buffered error
    // Acquire HOLD_OPENERS_EX before committing DB
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    // Step 4 (NO NOT_MINE!): commit empty schema-19 DB
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    cbz x0, 271f
    bl sy_emit_io_err
    b .Lf_ret
271: ldr x0, [sp, #496]
    cmn x0, #2
    b.ne .Lf_ret                    // return pre-buffered JSONL error
    ldr x9, [sp, #288]              // existing_count
    cbz x9, 272f
    mov x0, x9
    bl sy_emit_empty_db_err
    b .Lf_ret
272: // Empty/blank JSONL beside 0-byte DB -> keep_base + noop!
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #1                      // keep_base
    bl sy_write_base
    cbz x0, 273f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #0
    bl sy_report_base_err
    b .Lf_ret
273: mov x0, x19
    mov x1, #1
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_empty_export:
    // Absent DB + absent JSONL, OR 0-byte DB + (--force or absent JSONL):
    // Export 0 issues (""), commit pristine DB even if flush/anchor fails (matching br!), else update flush metadata & commit.
275: // Check dangling .manifest.json symlink BEFORE writing anything
    tbz x21, #SO_B_MANIFEST, 2751f
    add x0, x19, #SY_SETUP
    bl sy_manifest_dangling
    cbnz x0, .Lf_notmine
2751: add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    // Set SY_NEW_JSONL = "" and SM_EXP_HASH_HEX = empty_sha
    ADDR x9, sy_s_nl
    stp x9, xzr, [x19, #SY_NEW_JSONL]
    add x0, x20, #SM_EXP_HASH_HEX
    add x1, sp, #400
    mov x2, #64
    bl sy_memcpy
    // Step 4 (NO NOT_MINE!): optional history_keep, file_put(""), write_base(""), pager_commit, optional manifest!
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_HAS_JSONL, 276f
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    add x2, x19, #SY_NOW
    bl SYM(history_keep)
    cbz x0, 276f
    mov x22, x0
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    add x0, x19, #SY_SETUP
    mov x1, x22
    bl SYM(history_failed)
    b .Lf_ret
276: ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    ADDR x1, sy_s_nl
    mov x2, #0
    bl SYM(file_put)
    cbz x0, 277f
    mov x22, x0
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    mov x0, x22
    bl sy_emit_io_err
    b .Lf_ret
277: add x0, x19, #SY_SETUP
    add x1, x19, #SY_NEW_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #0                      // write_base
    bl sy_write_base
    cbz x0, 278f
    mov x22, x0
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    add x0, x19, #SY_SETUP
    mov x1, x22
    mov x2, #1
    bl sy_report_base_err
    b .Lf_ret
278: ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    add x2, sp, #400                // empty_sha hex
    add x3, x19, #SY_NOW_RFC
    bl sy_set_empty_flush_meta
    mov x0, x19
    mov x1, x20
    bl sy_file_rows
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    cbz x0, 279f
    bl sy_emit_io_err
    b .Lf_ret
279: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_MANIFEST, .Lf_do_manifest
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

// ---- Case A / B3: Absent DB + valid JSONL, OR Aged schema (<19) + valid JSONL ----
// Rebuilds complete schema-19 DB in memory via import_build_fresh; zero NOT_MINE after Step 4!
.Lf_rebuild_from_jsonl:
    // Ensure SY_SET is parsed from SY_OLD_JSONL
    ldr x9, [x19, #SY_SET]
    cbnz x9, 281f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_SET]
    add x0, x19, #SY_OLD_JSONL
    ldr x1, [x19, #SY_SET]
    bl SYM(jsonl_read)
    cbnz x0, .Lf_old_jsonl_err
281: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_FORCE, .Lf_rebuild_force
    // Non-force on absent DB: compute bootstrap prefix & build schema-19 DB in memory from SY_OLD_JSONL
    add x0, x19, #(SY_SETUP + SU_PREFIX)
    ldr x1, [x19, #(SY_SETUP + SU_DIR)]
    add x2, x19, #SY_OLD_JSONL
    add x3, sp, #480
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lf_notmine
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    add x0, x19, #SY_OLD_JSONL
    add x1, x19, #SY_NOW
    add x2, sp, #480                // prefix STR*
    add x3, x19, #(SY_SETUP + SU_JSONL)
    ldr x4, [x19, #SY_PAGER]
    ldr x5, [x19, #SY_DB]
    add x6, sp, #512                // IMPORT_RESULT*
    bl SYM(import_build_fresh)
    cbnz x0, .Lf_notmine
    // Acquire HOLD_OPENERS_EX before check/commit!
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    // Check ephemeral/wisp stale and retention AFTER import_build_fresh & hold_take, BEFORE pager_commit!
    mov x0, x19
    ldr x1, [x19, #SY_SET]
    bl sy_check_ephemeral_and_ret
    cmn x0, #1
    b.eq .Lf_notmine
    cmn x0, #3
    b.eq .Lf_rebuild_force          // certified clean retention export!
    str x0, [sp, #496]              // -2 ok (noop), or >=0 pre-buffered error (br still commits DB first!)
    // Step 4 (NO NOT_MINE!): pager_commit, then return error OR keep_base + noop!
    add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    cbz x0, 282f
    bl sy_emit_io_err
    b .Lf_ret
282: ldr x0, [sp, #496]
    cmn x0, #2
    b.ne .Lf_ret                    // return pre-buffered wisp/retention error (beads.db committed, matching br!)
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #1                      // keep_base
    bl sy_write_base
    cbz x0, 283f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #0
    bl sy_report_base_err
    b .Lf_ret
283: mov x0, x19
    mov x1, #1
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_rebuild_force:
    // Check dangling .manifest.json symlink BEFORE any writes
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_MANIFEST, 285f
    add x0, x19, #SY_SETUP
    bl sy_manifest_dangling
    cbnz x0, .Lf_notmine
285: // Build canonical sorted export SY_NEW_JSONL in memory
    mov x0, x19
    ldr x1, [x19, #SY_SET]
    bl sy_build_export
    cbnz x0, .Lf_notmine
    // Compute bootstrap prefix & build schema-19 DB from SY_OLD_JSONL (preserves expired tombstones in issues table!)
    add x0, x19, #(SY_SETUP + SU_PREFIX)
    ldr x1, [x19, #(SY_SETUP + SU_DIR)]
    add x2, x19, #SY_OLD_JSONL
    add x3, sp, #480
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lf_notmine
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    add x0, x19, #SY_OLD_JSONL
    add x1, x19, #SY_NOW
    add x2, sp, #480
    add x3, x19, #(SY_SETUP + SU_JSONL)
    ldr x4, [x19, #SY_PAGER]
    ldr x5, [x19, #SY_DB]
    add x6, sp, #512
    bl SYM(import_build_fresh)
    cbnz x0, .Lf_notmine
    mov x0, x19
    add x1, sp, #464
    bl sy_build_row_hashes_json
    // Acquire HOLD_OPENERS_EX before Step 4!
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    // Step 4 (NO NOT_MINE!): history_keep -> file_put -> write_base -> post-flush metadata + pager_commit!
    // If history_keep, file_put, or write_base fails, commit the pre-flush imported DB (matching br, which keeps the imported DB).
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    add x2, x19, #SY_NOW
    bl SYM(history_keep)
    cbz x0, 286f
    mov x22, x0
    add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    add x0, x19, #SY_SETUP
    mov x1, x22
    bl SYM(history_failed)
    b .Lf_ret
286: ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    ldp x1, x2, [x19, #SY_NEW_JSONL]
    bl SYM(file_put)
    cbz x0, 287f
    mov x22, x0
    add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    mov x0, x22
    bl sy_emit_io_err
    b .Lf_ret
287: add x0, x19, #SY_SETUP
    add x1, x19, #SY_NEW_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #0
    bl sy_write_base
    cbz x0, 288f
    mov x22, x0
    add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    add x0, x19, #SY_SETUP
    mov x1, x22
    mov x2, #1
    bl sy_report_base_err
    b .Lf_ret
288: // Anchor published: apply post-flush export_hashes & metadata to SY_PAGER before committing!
    mov x0, x19
    bl sy_reconcile_export_hashes
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_chash
    mov x3, #sy_mk_chash_len
    add x4, x20, #SM_EXP_HASH_HEX
    mov x5, #64
    bl sy_pager_meta_upsert
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_rhashes
    mov x3, #sy_mk_rhashes_len
    ldp x4, x5, [sp, #464]
    bl sy_pager_meta_upsert
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_last_exp
    mov x3, #sy_mk_last_exp_len
    ldp x4, x5, [x19, #SY_NOW_RFC]
    bl SYM(newdb_set_metadata)
    mov x0, x19
    mov x1, x20
    bl sy_file_rows
    // Refresh page 1 db_size_pages
    ldr x0, [x19, #SY_PAGER]
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 2885f
    ldr x9, [x19, #SY_PAGER]
    ldr w9, [x9, #PG_PAGE_COUNT]
    ldr x10, [x19, #SY_DB]
    str x9, [x10, #DB_PAGE_COUNT]
    rev w9, w9
    str w9, [x0, #28]
2885: add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    cbz x0, 289f
    bl sy_emit_io_err
    b .Lf_ret
289: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_MANIFEST, .Lf_do_manifest
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_nodb:
    tbnz x21, #SO_B_HAS_JSONL, .Lf_nodb_has_file
    // --no-db and missing issues.jsonl: export empty tracker (0 issues), no .br_history!
302:
    tbz x21, #SO_B_MANIFEST, 3021f
    add x0, x19, #SY_SETUP
    bl sy_manifest_dangling
    cbnz x0, .Lf_notmine
3021:
    ADDR x9, sy_s_nl
    stp x9, xzr, [x19, #SY_NEW_JSONL]
    add x0, x20, #SM_EXP_HASH_HEX
    add x1, sp, #400
    mov x2, #64
    bl sy_memcpy
    // Step 4 (NO NOT_MINE!)
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    ADDR x1, sy_s_nl
    mov x2, #0
    bl SYM(file_put)
    cbz x0, 303f
    bl sy_emit_io_err
    b .Lf_ret
303: add x0, x19, #SY_SETUP
    add x1, x19, #SY_NEW_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #0                      // write_base
    bl sy_write_base
    cbz x0, 304f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #1
    bl sy_report_base_err
    b .Lf_ret
304: tbnz x21, #SO_B_MANIFEST, .Lf_do_manifest
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_nodb_has_file:
    // Read issues.jsonl via jsonl_read
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_SET]
    add x0, x19, #SY_OLD_JSONL
    ldr x1, [x19, #SY_SET]
    bl SYM(jsonl_read)
    cbz x0, 31f
    // Malformed JSONL -> error_jsonl(&old, &abs_jsonl, use_preflight=0)
    b .Lf_old_jsonl_err
31: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_FORCE, .Lf_nodb_force
    // Non-force --no-db with valid JSONL: check ephemeral/wisp stale and retention!
    mov x0, x19
    ldr x1, [x19, #SY_SET]
    bl sy_check_ephemeral_and_ret
    cmn x0, #3
    b.eq .Lf_nodb_force
    cmn x0, #2
    b.ne .Lf_ret
    // Clean --no-db no-op: keep_base and emit noop (NO NOT_MINE on base write err!)
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #1                      // keep_base
    bl sy_write_base
    cbz x0, 315f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #0
    bl sy_report_base_err
    b .Lf_ret
315: mov x0, x19
    mov x1, #1
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_nodb_force:
    // Check dangling .manifest.json symlink BEFORE any writes
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_MANIFEST, 322f
    add x0, x19, #SY_SETUP
    bl sy_manifest_dangling
    cbnz x0, .Lf_notmine
322: // Re-export sorted issues from SET in memory FIRST!
    mov x0, x19
    ldr x1, [x19, #SY_SET]
    bl sy_build_export
    cbnz x0, .Lf_notmine
    // Step 4 (NO NOT_MINE!): history_keep -> file_put -> write_base -> optional manifest!
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    add x2, x19, #SY_NOW
    bl SYM(history_keep)
    cbz x0, 323f
    mov x1, x0
    add x0, x19, #SY_SETUP
    bl SYM(history_failed)
    b .Lf_ret
323: ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    ldp x1, x2, [x19, #SY_NEW_JSONL]
    bl SYM(file_put)
    cbz x0, 324f
    bl sy_emit_io_err
    b .Lf_ret
324: add x0, x19, #SY_SETUP
    add x1, x19, #SY_NEW_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #0                      // write_base
    bl sy_write_base
    cbz x0, 325f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #1
    bl sy_report_base_err
    b .Lf_ret
325: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_MANIFEST, .Lf_do_manifest
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

// ---- Case C: Existing schema-19 beads.db (already opened & meta-checked in sy_check_db_write_health!) ----
.Lf_with_db:
    // Under HOLD_TWO, tighten any loose -fsqlite-ns-{gate,use} sidecars (matching br SqliteStorage::open before no-op checks)
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    bl SYM(commit_tighten_ns)
    // If !force and old JSONL exists: scan conflict markers first (dbwrite.rt:1960)
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_FORCE, 40f
    tbz x21, #SO_B_HAS_JSONL, 40f
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #96
    add x3, sp, #256
    bl sy_scan_conflict_markers
    tbnz x0, #63, 39f
    ldr x9, [sp, #256]
    cbz x9, 40f
    add x0, x19, #SY_SETUP
    add x1, sp, #96
    mov x2, x9
    bl sy_emit_conflict_markers
    b .Lf_ret
39: // Invalid UTF-8 in JSONL -> IO_ERROR("stream did not contain valid UTF-8")
    ADDR x0, sy_ef_utf8_io
    mov x1, #sy_ef_utf8_io_len
    bl SYM(error_io)
    b .Lf_ret

40: // Load all DB issues + labels + deps via rows_set, plus comments via sy_load_comments
    add x0, x19, #SY_SETUP
    bl SYM(rows_set)
    cbz x0, .Lf_notmine             // ephemeral row or unsupported DB value -> NOT_MINE safely
    str x0, [x19, #SY_SET]
    ldr x0, [x19, #SY_DB]
    ldr x1, [x19, #SY_SET]
    bl sy_load_comments
    cbnz x0, .Lf_notmine

    // Build canonical export in memory (pure, writes nothing yet)
    mov x0, x19
    ldr x1, [x19, #SY_SET]
    bl sy_build_export
    str x0, [sp, #504]
    cbz x0, 401f
    bl SYM(unread_given)            // a date that `br` can't read: it makes no lines yet
    cbz x0, .Lf_notmine
401: // Parse purged_ids_pending_export (if invalid, empty set)
    add x0, x20, #SM_PURGED_RAW
    add x1, sp, #296
    bl sy_parse_str_array_json

    // Observed file_hash of old JSONL (if present) into SM_OBS_HASH_HEX
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_HAS_JSONL, 41f
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #96                 // scratch 32B
    bl SYM(jsonl_content_hash)
    add x0, sp, #96
    add x1, x20, #SM_OBS_HASH_HEX
    bl SYM(hex32)

41: // Determine must_export = force || dirty_cnt > 0 || needs_flush || !has_jsonl
    mov x22, #0                     // must_export
    tbnz x21, #SO_B_FORCE, 411f
    ldr x9, [x20, #SM_DIRTY_CNT]
    cbnz x9, 411f
    ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_NEEDS_FLUSH, 411f
    tbz x21, #SO_B_HAS_JSONL, 411f
    b .Lf_clean_check
411: mov x22, #1
    b .Lf_export_guards

// ---- Clean path (!must_export): run all pre-noop safety checks ----
.Lf_clean_check:
    // Analyze partial IDs of old JSONL (exact PartialId / duplicate / untrimmed col check!)
    mov x0, x19
    add x1, sp, #264                // SV jsonl_ids
    add x2, sp, #288                // existing_count (non-blank lines)
    bl sy_analyze_partial_ids
    cmn x0, #2
    b.ne .Lf_ret

    // 1. existing_count > 0 && db_issue_rows == 0 -> empty_db_export_err
    ldr x9, [sp, #288]
    cbz x9, 42f
    ldr x10, [x19, #SY_SET]
    ldr x10, [x10, #S_COUNT]
    cbnz x10, 42f
    mov x0, x9
    bl sy_emit_empty_db_err
    b .Lf_ret

42: // 2. Any jsonl_id missing from DB all IDs and not in purged_ids -> stale_export_err
    stp xzr, xzr, [sp, #(344 + SV_P)]
    str xzr, [sp, #(344 + SV_CAP)]
    ldp x23, x24, [sp, #(264 + SV_P)]
    mov x25, #0
421: cmp x25, x24
    b.hs 425f
    add x9, x23, x25, lsl #4
    ldp x26, x27, [x9]              // jid
    ldr x0, [x19, #SY_SET]
    mov x1, x26
    mov x2, x27
    bl SYM(set_find)
    tbz x0, #63, 422f
    add x0, sp, #296                // purged_ids
    mov x1, x26
    mov x2, x27
    bl sy_sv_contains
    cbnz x0, 422f
    add x0, sp, #344
    mov x1, x26
    mov x2, x27
    bl sy_sv_push
422: add x25, x25, #1
    b 421b
425: ldr x9, [sp, #(344 + SV_N)]
    cbz x9, 43f
    add x0, sp, #344
    bl sy_sv_sort
    ldr x9, [x19, #SY_SET]
    ldr x0, [x9, #S_COUNT]
    ldr x1, [sp, #(264 + SV_N)]
    add x2, sp, #344
    bl sy_emit_stale_err
    b .Lf_ret

43: // 3. stored_h vs observed fhash
    ldp x23, x24, [x20, #SM_STORED_HASH]
    cbz x23, 435f
    mov x0, x23
    mov x1, x24
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    cbnz x0, 44f
    mov x0, x23
    mov x1, x24
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_emit_noop_mismatch_err
    b .Lf_ret
435: // stored_h is None: allowed iff existing_count == 0 && db_rows == 0
    ldr x9, [sp, #288]
    cbnz x9, 436f
    ldr x10, [x19, #SY_SET]
    ldr x10, [x10, #S_COUNT]
    cbz x10, 44f
436: ADDR x0, sy_ef_noop_miss
    mov x1, #sy_ef_noop_miss_len
    bl SYM(error_config)
    b .Lf_ret

44: // 4. Parse import_omitted_ids (invalid metadata -> sync_conflict)
    add x0, x20, #SM_OMITTED_RAW
    add x1, sp, #320
    bl sy_parse_str_array_json
    cbz x0, 441f
    ADDR x0, sy_ef_omitted_bad
    mov x1, #sy_ef_omitted_bad_len
    bl SYM(error_sync_conflict)
    b .Lf_ret

441: // 5. Check if tombstone retention export is needed on any DB tombstone
    ldr x9, [x19, #SY_SET]
    ldp x23, x24, [x9, #S_ISSUES]
    mov x25, #0
442: cmp x25, x24
    b.hs 45f
    mov x9, #ISSUE_SIZE
    madd x26, x25, x9, x23
    ldp x0, x1, [x26, #I_STATUS]
    ADDR x2, sy_s_tombstone
    mov x3, #9
    bl sy_str_eq
    cbz x0, 444f
    ldr w9, [x26, #I_BITS]
    tbnz w9, #2, 444f
    ldp x0, x1, [x26, #I_ID]
    bl sy_has_wisp
    cbnz x0, 444f
    mov x0, x26
    ldr x1, [x19, #SY_NOW]
    ldr x2, [x19, #SY_RETENTION]
    bl sy_issue_is_exportable
    mov x27, x0                     // is_retained
    add x0, sp, #264                // jsonl_ids
    ldp x1, x2, [x26, #I_ID]
    bl sy_sv_contains               // in_jsonl
    cbz x27, 443f
    // is_retained == 1: need export if !in_jsonl && !omitted
    cbnz x0, 444f
    add x0, sp, #320
    ldp x1, x2, [x26, #I_ID]
    bl sy_sv_contains
    cbz x0, 445f
    b 444f
443: // !is_retained: need export if in_jsonl
    cbnz x0, 445f
444: add x25, x25, #1
    b 442b
445: // Clean retention export needed: certify JSONL against DB!
    mov x0, x19
    bl sy_certify_clean_retention
    cmn x0, #2
    b.ne .Lf_ret
    mov x22, #1
    b .Lf_export_guards

45: // 6. Check unverified (stale / !receipted) when exp_hash != obs_hash
    // fresh_empty = (stored_h == None && obs_hash == empty_sha)
    mov x23, #0                     // fresh_empty
    ldr x9, [x20, #SM_STORED_HASH]
    cbnz x9, 451f
    add x0, x20, #SM_OBS_HASH_HEX
    mov x1, #64
    add x2, sp, #400
    mov x3, #64
    bl sy_str_eq
    mov x23, x0
451: mov x24, #0                    // unverified
    ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_UNIMPORTED, 452f
    cbnz x23, 453f
    tbz x9, #SF_B_RECEIPTED, 452f
    b 453f
452: mov x24, #1
453: cbz x24, 46f
    ldr x9, [sp, #504]
    cbnz x9, .Lf_notmine
    add x0, x20, #SM_EXP_HASH_HEX
    mov x1, #64
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    cbnz x0, 46f
    ADDR x0, sy_ef_unimp
    mov x1, #sy_ef_unimp_len
    bl SYM(error_sync_conflict)
    b .Lf_ret

46: // CLEAN NO-OP! Keep beads.base.jsonl and emit noop output (NO NOT_MINE on base error!).
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #1                      // keep_base
    bl sy_write_base
    cbz x0, 461f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #0
    bl sy_report_base_err
    b .Lf_ret
461: mov x0, x19
    mov x1, #1
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

// ---- Active export path (must_export == 1) ----
.Lf_export_guards:
    ldp x10, x9, [x20, #SM_DIRTY_CNT]
    stp x9, x10, [sp, #464]
    str xzr, [sp, #592]
    str xzr, [sp, #600]
    add x0, x19, #SY_SETUP
    mov x1, #0
    add x2, sp, #464
    mov x3, #0
    add x4, sp, #592
    bl SYM(unread_marked)
    tbnz x0, #63, .Lf_notmine
    str xzr, [sp, #608]
    str xzr, [sp, #616]
    bl SYM(unread_given)            // `br` reads the marked ones, and only then the others
    cbz x0, 499f
    add x0, x19, #SY_SETUP
    add x1, sp, #608
    mov x2, #1
    bl SYM(unread_all)
    tbnz x0, #63, .Lf_notmine
    ldr x9, [sp, #504]
    cbz x0, 498f
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_HAS_EPOL, .Lf_notmine       // it may go on without links and comments
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_COUNT]
    NUMBER w10, 20000               // EXPORT_FULL_SCAN_ISSUE_THRESHOLD: more of them it reads in parts
    cmp x9, x10
    b.hi .Lf_notmine
    b 499f
498: str xzr, [sp, #608]
    str xzr, [sp, #616]
    cbnz x9, .Lf_notmine
499:
    ldr x21, [x19, #SY_OPTS]
50: ldp x24, x23, [x20, #SM_DIRTY_CNT]
500: cbz x24, 505f
    ldr x0, [x19, #SY_SET]
    ldp x1, x2, [x23], #16
    bl SYM(set_find)
    sub x24, x24, #1
    tbz x0, #63, 500b
    b .Lf_notmine                   // the mark of an issue that is gone: br writes the file and then ends with an error
505: tbnz x21, #SO_B_FORCE, .Lf_do_export
    tbz x21, #SO_B_HAS_JSONL, .Lf_do_export
    // !force && has_jsonl: pre-backup conflict checks (dbwrite.rt:2178-2260)
    mov x23, #0                     // fresh_empty
    ldr x9, [x20, #SM_STORED_HASH]
    cbnz x9, 501f
    add x0, x20, #SM_OBS_HASH_HEX
    mov x1, #64
    add x2, sp, #400
    mov x3, #64
    bl sy_str_eq
    mov x23, x0
501: // Check stored_h != obs_hash && exp_hash != obs_hash
    mov x24, #0                     // stored_matches_obs
    ldp x0, x1, [x20, #SM_STORED_HASH]
    cbz x0, 502f
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    mov x24, x0
502: cbnz x24, 52f
    ldr x9, [sp, #608]              // it makes all lines to compare them
    cbnz x9, .Lf_unread
    add x0, x20, #SM_EXP_HASH_HEX
    mov x1, #64
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    cbnz x0, 52f
    // JSONL differs from both stored_h and exp_hash: check unknown_ids!
    mov x0, x19
    add x1, sp, #264
    add x2, sp, #288
    bl sy_analyze_partial_ids
    cmn x0, #2
    b.ne .Lf_ret
    stp xzr, xzr, [sp, #(344 + SV_P)]
    str xzr, [sp, #(344 + SV_CAP)]
    ldp x25, x26, [sp, #(264 + SV_P)]
    mov x27, #0
51: cmp x27, x26
    b.hs 515f
    add x9, x25, x27, lsl #4
    ldp x0, x1, [x9]                // sid
    ldr x9, [x19, #SY_SET]
    mov x2, x1
    mov x1, x0
    mov x0, x9
    bl SYM(set_find)
    tbnz x0, #63, 512f
    // Present in DB: check non-wisp
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_BITS]
    tbnz w10, #2, 512f
    ldp x0, x1, [x9, #I_ID]
    bl sy_has_wisp
    cbz x0, 513f
512: add x0, sp, #296               // purged_ids
    add x9, x25, x27, lsl #4
    ldp x1, x2, [x9]
    bl sy_sv_contains
    cbnz x0, 513f
    add x0, sp, #344
    add x9, x25, x27, lsl #4
    ldp x1, x2, [x9]
    bl sy_sv_push
513: add x27, x27, #1
    b 51b
515: ldr x9, [sp, #(344 + SV_N)]
    cbz x9, 516f
    add x0, sp, #344
    bl sy_emit_collided_err
    b .Lf_ret
516: cbnz x23, 52f                  // fresh_empty allowed!
    ADDR x0, sy_ef_changed
    mov x1, #sy_ef_changed_len
    bl SYM(error_sync_conflict)
    b .Lf_ret

52: // Check import_omitted_ids preservation
    add x0, x20, #SM_OMITTED_RAW
    add x1, sp, #320
    bl sy_parse_str_array_json
    cbz x0, 521f
    ADDR x0, sy_ef_omitted_bad
    mov x1, #sy_ef_omitted_bad_len
    bl SYM(error_sync_conflict)
    b .Lf_ret
521: mov x0, x19
    add x1, sp, #320
    bl sy_check_omitted_ids
    cmn x0, #2
    b.ne .Lf_ret

    // Check unverified (stored != obs && !fresh_empty) || is_stale || (!fresh_empty && !is_receipted)
    mov x25, #0
    cbnz x24, 522f
    cbz x23, 523f
522: ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_UNIMPORTED, 523f
    cbnz x23, 524f
    tbz x9, #SF_B_RECEIPTED, 523f
    b 524f
523: mov x25, #1
524: cbz x25, .Lf_do_export
    ldr x9, [sp, #608]
    cbnz x9, .Lf_unread
    add x0, x20, #SM_EXP_HASH_HEX
    mov x1, #64
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    cbnz x0, .Lf_do_export
    ADDR x0, sy_ef_unimp
    mov x1, #sy_ef_unimp_len
    bl SYM(error_sync_conflict)
    b .Lf_ret

.Lf_do_export:
    // ---- Step 3 (ALL IN MEMORY — zero files written yet; NOT_MINE still safe here!) ----
    // 1. The openers' lease before mutating any file or DB!
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_OPENERS_TRY | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lf_ret
    ldr x9, [sp, #592]
    cbz x9, 5051f
    ldr x21, [x19, #SY_OPTS]        // it keeps the old file, and then can't go on
    tbnz x21, #SO_B_HAS_JSONL, 54f
    b 546f
5051:
    ldr x9, [sp, #608]              // and here with the checks behind the copy of the old file
    cbnz x9, 536f

    // 2. Build entire updated DB in memory via PAGER (pager_open + meta_delete + change_done + row_hashes)
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x1, x0
    ldr x0, [x19, #SY_DB]
    bl SYM(pager_open)
    cbnz x0, .Lf_notmine

    // Delete purged_ids_pending_export and (if no merge pending) import_omitted_ids
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_purged
    mov x3, #sy_mk_purged_len
    bl sy_pager_meta_delete
    cbnz x0, .Lf_notmine
    ldr x9, [x20, #SM_FLAGS]
    tbnz x9, #SF_B_MERGE_PEND, 53f
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_omitted
    mov x3, #sy_mk_omitted_len
    bl sy_pager_meta_delete
    cbnz x0, .Lf_notmine

53: // Call change_done(&change, exp_hash_raw) (clears dirty_issues, updates export_hashes, metadata, blocked_cache)
    // Build CHANGE (64 bytes) in [sp, #96..159]
    ldr x9, [x19, #SY_PAGER]
    ldr x10, [x19, #SY_DB]
    stp x9, x10, [sp, #(96 + CH_PAGER)]
    add x9, x19, #SY_SETUP
    str x9, [sp, #(96 + CH_SETUP)]
    stp xzr, xzr, [sp, #(96 + CH_ACTOR)]
    ldp x9, x10, [x19, #SY_NOW]
    stp x9, x10, [sp, #(96 + CH_NOW)]
    str xzr, [sp, #(96 + CH_WISH)]
    add x0, sp, #96
    add x1, x20, #SM_EXP_HASH_RAW
    bl SYM(change_done)
    cbnz x0, .Lf_notmine

    // Overwrite metadata['jsonl_row_hashes'] with full exported row hashes JSON
    mov x0, x19
    add x1, sp, #464
    bl sy_build_row_hashes_json
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    ADDR x2, sy_mk_rhashes
    mov x3, #sy_mk_rhashes_len
    ldp x4, x5, [sp, #464]
    bl sy_pager_meta_upsert
    cbnz x0, .Lf_notmine

    // Reconcile export_hashes (drops any expired tombstones not in SY_NEW_JSONL!)
    mov x0, x19
    bl sy_reconcile_export_hashes
    cbnz x0, .Lf_notmine
    mov x0, x19
    add x1, sp, #96
    bl sy_exported_hashes
    cbnz x0, .Lf_notmine

    // Check dangling .manifest.json symlink BEFORE Step 4 writes!
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_MANIFEST, 535f
    add x0, x19, #SY_SETUP
    bl sy_manifest_dangling
    cbnz x0, .Lf_notmine
535:
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbz x0, 536f
    bl sy_emit_io_err
    b .Lf_ret
536:

    // 3. Pre-run partial ID analysis in memory BEFORE history_keep (so NOT_MINE leaves zero files touched!)
    mov x9, #-2
    str x9, [sp, #496]
    ldr x21, [x19, #SY_OPTS]
    tbz x21, #SO_B_HAS_JSONL, 60f
    tbnz x21, #SO_B_FORCE, 54f
    mov x0, x19
    add x1, sp, #264
    add x2, sp, #288
    bl sy_analyze_partial_ids
    cmn x0, #1
    b.eq .Lf_notmine                // unhandled JSONL error -> NOT_MINE with ZERO files written!
    str x0, [sp, #496]              // -2 ok, or >=0 pre-buffered error

54: // ---- Step 4 (POINT OF NO RETURN — ZERO NOT_MINE FROM HERE ON!) ----
    // Back up old JSONL to .br_history FIRST, then run post-backup safety checks if !force
    add x0, x19, #SY_SETUP
    add x1, x19, #SY_OLD_JSONL
    add x2, x19, #SY_NOW
    bl SYM(history_keep)
    cbz x0, 545f
    mov x1, x0
    add x0, x19, #SY_SETUP
    bl SYM(history_failed)
    b .Lf_ret
545: ldr x0, [sp, #592]
    cbz x0, 547f
546: ldr x0, [sp, #592]
    ldr x1, [sp, #600]
    add x0, x0, #21                 // error_config says "Configuration error: "
    sub x1, x1, #21
    bl SYM(error_config)
    b .Lf_ret
547: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_FORCE, 60f
    // Post-backup check: return pre-buffered partial_ids error if any
    ldr x0, [sp, #496]
    cmn x0, #2
    b.ne .Lf_ret
    // Count non-wisp DB issues
    ldr x9, [x19, #SY_SET]
    ldp x23, x24, [x9, #S_ISSUES]
    mov x25, #0                     // db_non_eph_cnt
    mov x26, #0
55: cmp x26, x24
    b.hs 56f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x23
    ldr w9, [x27, #I_BITS]
    tbnz w9, #2, 551f
    ldp x0, x1, [x27, #I_ID]
    bl sy_has_wisp
    cbnz x0, 551f
    add x25, x25, #1
551: add x26, x26, #1
    b 55b
56: // Collect missing JSONL IDs (not in DB non-wisp & not in purged_ids)
    stp xzr, xzr, [sp, #(344 + SV_P)]
    str xzr, [sp, #(344 + SV_CAP)]
    ldp x23, x24, [sp, #(264 + SV_P)]
    mov x26, #0
561: cmp x26, x24
    b.hs 565f
    add x9, x23, x26, lsl #4
    ldp x0, x1, [x9]
    str x0, [sp, #96]
    str x1, [sp, #104]
    mov x2, x1
    mov x1, x0
    add x0, sp, #296
    bl sy_sv_contains
    cbnz x0, 563f
    ldr x0, [x19, #SY_SET]
    ldp x1, x2, [sp, #96]
    bl SYM(set_find)
    tbnz x0, #63, 562f
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_BITS]
    tbnz w10, #2, 562f
    ldp x0, x1, [x9, #I_ID]
    bl sy_has_wisp
    cbz x0, 563f
562: add x0, sp, #344
    ldp x1, x2, [sp, #96]
    bl sy_sv_push
563: add x26, x26, #1
    b 561b
565: ldr x9, [sp, #(344 + SV_N)]
    cbz x9, 60f
    cbnz x25, 566f
    ldr x0, [sp, #288]
    bl sy_emit_empty_db_err
    b .Lf_ret
566: add x0, sp, #344
    bl sy_sv_sort
    mov x0, x25
    ldr x1, [sp, #(264 + SV_N)]
    add x2, sp, #344
    bl sy_emit_stale_err
    b .Lf_ret

.Lf_unread:
    ldr x0, [sp, #608]
    ldr x1, [sp, #616]
    bl SYM(error_config)
    b .Lf_ret

601: str xzr, [sp, #96]             // the new file is open by then, and stays there without a line
    str xzr, [sp, #104]
    add x0, x19, #SY_SETUP
    add x1, sp, #96
    bl SYM(import_leaves_copy)
    b .Lf_unread

60: // Write issues.jsonl, beads.base.jsonl, and commit beads.db! (ZERO NOT_MINE!)
    ldr x9, [sp, #608]
    cbnz x9, 601b
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    ldp x1, x2, [x19, #SY_NEW_JSONL]
    bl SYM(file_put)
    cbz x0, 61f
    bl sy_emit_io_err
    b .Lf_ret
61: add x0, x19, #SY_SETUP
    add x1, x19, #SY_NEW_JSONL
    ldr x2, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
    mov x3, #0                      // write_base
    bl sy_write_base
    cbz x0, 62f
    mov x1, x0
    add x0, x19, #SY_SETUP
    mov x2, #1
    bl sy_report_base_err
    b .Lf_ret
62: mov x0, x19
    mov x1, x20
    bl sy_left_dirty
    cbz x0, 625f
    bl sy_emit_left_dirty           // the files are written by now, and the database stays as it was: so it is with br
    b .Lf_ret
625: mov x0, x19
    mov x1, x20
    bl sy_file_rows
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    cbz x0, 63f
    bl sy_emit_io_err
    b .Lf_ret

63: ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_MANIFEST, .Lf_do_manifest
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl sy_emit_flush_output
    b .Lf_ret

.Lf_do_manifest:
    mov x0, x19
    bl sy_finish_manifest
    b .Lf_ret

.Lf_old_jsonl_err:
    add x0, x19, #SY_SETUP
    add x1, sp, #464
    bl sy_abs_jsonl_path
    add x0, x19, #SY_OLD_JSONL
    add x1, sp, #464
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lf_ret

.Lf_notmine:
    mov x0, #NOT_MINE
.Lf_ret:
    mov x22, x0
    cbz x28, 99f
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
99: mov x0, x22
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #624
    ret

// ============================================================================
// SECTION 4: `sync --status` (S15.3-S15.8, S42.1)
// ============================================================================

// sy_stat_is_reg_follow(x0=path_cstr, x1=size_out [or 0], x2=mtime_out [or 0]) -> 1 if regular file, 0 else.
sy_stat_is_reg_follow:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // size_out
    mov x20, x2                     // mtime_out
    add x1, sp, #48
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    SY_LOAD_MODE w10, x9
    and w10, w10, #SY_S_IFMT
    cmp w10, #SY_S_IFREG
    b.ne 8f
    cbz x19, 1f
    ldr x10, [x9, #STAT_SIZE_OFF]
    str x10, [x19]
1:  cbz x20, 2f
    ldr x10, [x9, #STAT_MTIME_OFF]
    str x10, [x20]
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// sy_beside(x0=SETUP *setup, x1=has_file, x2=SY_META_REC *m): fills SF_B_MISSING..SF_B_HELD (write.rt::beside + is_held).
sy_beside:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:  16-byte header read buf
    // [sp, #80..87]:  wal_size / lock_mtime
    // [sp, #88..103]: sys_clock now[2]
    mov x19, x0                     // setup
    mov x20, x1                     // has_file
    mov x21, x2                     // m
    ldr x22, [x21, #SM_FLAGS]

    // 1. db_is_file
    ldr x0, [x19, #SU_DB]
    mov x1, #0
    mov x2, #0
    bl sy_stat_is_reg_follow
    mov x23, x0                     // db_is_file
    cbnz x23, 1f
    cbz x20, 2f
    orr x22, x22, #(1 << SF_B_MISSING)
    b 2f
1:  // Check foreign: open & read 16 bytes, compare to "SQLite format 3\0"
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 2f
    mov x23, x0                     // fd
    add x1, sp, #64
    mov x2, #16
    mov x3, #0
    bl SYM(sys_pread)
    mov x24, x0
    mov x0, x23
    bl SYM(sys_close)
    cmp x24, #16
    b.ne 11f
    add x0, sp, #64
    mov x1, #16
    ADDR x2, sy_s_sqlite_magic
    mov x3, #16
    bl sy_str_eq
    cbnz x0, 2f
11: orr x22, x22, #(1 << SF_B_FOREIGN)

2:  // 2. -wal and -shm
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_wal
    bl sy_join_cstr
    str xzr, [sp, #80]
    add x1, sp, #80                 // wal_size
    mov x2, #0
    bl sy_stat_is_reg_follow
    mov x23, x0                     // wal_is_file
    cbz x23, 21f
    ldr x9, [sp, #80]
    cbz x9, 21f
    cmp x9, #32
    b.hs 21f
    orr x22, x22, #(1 << SF_B_TORN)
21: ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_shm
    bl sy_join_cstr
    mov x1, #0
    mov x2, #0
    bl sy_stat_is_reg_follow
    cbz x0, 3f
    cbnz x23, 3f
    orr x22, x22, #(1 << SF_B_LONE)

3:  // 3. -journal
    ldp x0, x1, [x19, #SU_DB]
    ADDR x2, sy_suf_journal
    bl sy_join_cstr
    mov x1, #0
    mov x2, #0
    bl sy_stat_is_reg_follow
    cbz x0, 4f
    orr x22, x22, #(1 << SF_B_JOURNAL)

4:  // 4. .beads.lock orphaned (>= 1800s old vs SystemTime::now)
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, sy_suf_beads_lock
    bl sy_join_cstr
    mov x1, #0
    add x2, sp, #80                 // mtime sec
    bl sy_stat_is_reg_follow
    cbz x0, 5f
    add x0, sp, #88
    bl SYM(sys_clock)
    ldr x9, [sp, #88]               // sys_now_sec
    ldr x10, [sp, #80]              // lock_mtime_sec
    cmp x9, x10
    b.lt 5f
    sub x9, x9, x10
    cmp x9, #1800
    b.lo 5f
    orr x22, x22, #(1 << SF_B_HELD)

5:  str x22, [x21, #SM_FLAGS]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sy_put_truth(x0=bool): emits "true" or "false"
sy_put_truth:
    cbz x0, 1f
    ADDR x0, sy_s_true
    mov x1, #4
    b SYM(out_bytes)
1:  ADDR x0, sy_s_false
    mov x1, #5
    b SYM(out_bytes)

// sy_put_health_quoted(x0=sm_flags): emits quoted health string matching sync.rt::push_health
sy_put_health_quoted:
    tbnz x0, #SF_B_MARKED, 1f
    mov x9, #((1 << SF_B_MISSING) | (1 << SF_B_FOREIGN) | (1 << SF_B_TORN))
    tst x0, x9
    b.ne 2f
    mov x9, #((1 << SF_B_LONE) | (1 << SF_B_JOURNAL) | (1 << SF_B_HELD) | (1 << SF_B_JSONL_NEWER) | (1 << SF_B_DB_NEWER))
    tst x0, x9
    b.ne 3f
    ADDR x0, sy_h_healthy
    mov x1, #sy_h_healthy_len
    b SYM(out_quoted)
1:  ADDR x0, sy_h_unsafe
    mov x1, #sy_h_unsafe_len
    b SYM(out_quoted)
2:  ADDR x0, sy_h_recov
    mov x1, #sy_h_recov_len
    b SYM(out_quoted)
3:  ADDR x0, sy_h_degr
    mov x1, #sy_h_degr_len
    b SYM(out_quoted)

// sy_put_flaw(x0=is_first_ptr, x1=code_p, x2=code_n, x3=sev_p, x4=sev_n, x5=msg_p, x6=msg_n)
sy_put_flaw:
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
    mov x24, x5
    mov x25, x6
    ldr x9, [x19]
    cbnz x9, 1f
    SY_PUT sy_sj_flaw_first
    mov x9, #1
    str x9, [x19]
    b 2f
1:  SY_PUT sy_sj_flaw_next
2:  mov x0, x20
    mov x1, x21
    bl SYM(out_quoted)
    SY_PUT sy_sj_flaw_sev
    mov x0, x22
    mov x1, x23
    bl SYM(out_quoted)
    SY_PUT sy_sj_flaw_msg
    mov x0, x24
    mov x1, x25
    bl SYM(out_quoted)
    SY_PUT sy_sj_flaw_end
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_emit_status_json(x0=SYNC_CTX *sc) -> 0
sy_emit_status_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: flaw emitted flag
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]        // m
    ldr x21, [x20, #SM_FLAGS]
    ldr x22, [x19, #SY_OPTS]
    // Clear F_TOON defensively
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]

    SY_PUT sy_sj_a
    ldr x0, [x20, #SM_DIRTY_CNT]
    bl SYM(out_u64)
    SY_PUT sy_sj_nl

    // Optional entries: last_export_time, last_import_time, jsonl_content_hash
    ldp x9, x10, [x20, #SM_LAST_EXPORT]
    cbz x9, 1f
    SY_PUT sy_sj_ind2
    ADDR x0, sy_mk_last_exp
    mov x1, #sy_mk_last_exp_len
    bl SYM(out_quoted)
    SY_PUT sy_sj_colsp
    ldp x0, x1, [x20, #SM_LAST_EXPORT]
    bl SYM(out_quoted)
    SY_PUT sy_sj_nl
1:  ldp x9, x10, [x20, #SM_LAST_IMPORT]
    cbz x9, 2f
    SY_PUT sy_sj_ind2
    ADDR x0, sy_mk_last_imp
    mov x1, #sy_mk_last_imp_len
    bl SYM(out_quoted)
    SY_PUT sy_sj_colsp
    ldp x0, x1, [x20, #SM_LAST_IMPORT]
    bl SYM(out_quoted)
    SY_PUT sy_sj_nl
2:  ldp x9, x10, [x20, #SM_STORED_HASH]
    cbz x9, 3f
    SY_PUT sy_sj_ind2
    ADDR x0, sy_mk_chash
    mov x1, #sy_mk_chash_len
    bl SYM(out_quoted)
    SY_PUT sy_sj_colsp
    ldp x0, x1, [x20, #SM_STORED_HASH]
    bl SYM(out_quoted)
    SY_PUT sy_sj_nl

3:  SY_PUT sy_sj_jexists
    ubfx x0, x22, #SO_B_HAS_JSONL, #1
    bl sy_put_truth
    SY_PUT sy_sj_jnewer
    ubfx x0, x21, #SF_B_JSONL_NEWER, #1
    bl sy_put_truth
    SY_PUT sy_sj_dbnewer
    ubfx x0, x21, #SF_B_DB_NEWER, #1
    bl sy_put_truth
    SY_PUT sy_sj_whealth
    mov x0, x21
    bl sy_put_health_quoted
    SY_PUT sy_sj_audit1
    mov x0, x21
    bl sy_put_health_quoted
    SY_PUT sy_sj_audit2
    // Count flaws across bits 5..13 (JSONL_NEWER, DB_NEWER, MARKED, MISSING, FOREIGN, LONE, TORN, JOURNAL, HELD)
    lsr x9, x21, #5
    and x9, x9, #0x1FF
    mov x23, #0
31: cbz x9, 32f
    and x10, x9, #1
    add x23, x23, x10
    lsr x9, x9, #1
    b 31b
32: mov x0, x23
    bl SYM(out_u64)
    SY_PUT sy_sj_audit3
    cbnz x23, 33f
    SY_PUT sy_mj_arr_empty
    b 4f
33: str xzr, [sp, #64]
    // Exact order of sync.rt::push_flaw_rows
    tbz x21, #SF_B_MISSING, 331f
    add x0, sp, #64
    ADDR x1, sy_an_c_miss
    mov x2, #sy_an_c_miss_len
    ADDR x3, sy_h_recov
    mov x4, #sy_h_recov_len
    ADDR x5, sy_an_m_miss
    mov x6, #sy_an_m_miss_len
    bl sy_put_flaw
331: tbz x21, #SF_B_FOREIGN, 332f
    add x0, sp, #64
    ADDR x1, sy_an_c_for
    mov x2, #sy_an_c_for_len
    ADDR x3, sy_h_recov
    mov x4, #sy_h_recov_len
    ADDR x5, sy_an_m_for
    mov x6, #sy_an_m_for_len
    bl sy_put_flaw
332: tbz x21, #SF_B_LONE, 333f
    add x0, sp, #64
    ADDR x1, sy_an_c_lone
    mov x2, #sy_an_c_lone_len
    ADDR x3, sy_h_degr
    mov x4, #sy_h_degr_len
    ADDR x5, sy_an_m_lone
    mov x6, #sy_an_m_lone_len
    bl sy_put_flaw
333: tbz x21, #SF_B_TORN, 334f
    add x0, sp, #64
    ADDR x1, sy_an_c_torn
    mov x2, #sy_an_c_torn_len
    ADDR x3, sy_h_recov
    mov x4, #sy_h_recov_len
    ADDR x5, sy_an_m_torn
    mov x6, #sy_an_m_torn_len
    bl sy_put_flaw
334: tbz x21, #SF_B_MARKED, 335f
    add x0, sp, #64
    ADDR x1, sy_an_c_mark
    mov x2, #sy_an_c_mark_len
    ADDR x3, sy_h_unsafe
    mov x4, #sy_h_unsafe_len
    ADDR x5, sy_an_m_mark
    mov x6, #sy_an_m_mark_len
    bl sy_put_flaw
335: tbz x21, #SF_B_JOURNAL, 336f
    add x0, sp, #64
    ADDR x1, sy_an_c_jour
    mov x2, #sy_an_c_jour_len
    ADDR x3, sy_h_degr
    mov x4, #sy_h_degr_len
    ADDR x5, sy_an_m_jour
    mov x6, #sy_an_m_jour_len
    bl sy_put_flaw
336: tbz x21, #SF_B_HELD, 337f
    add x0, sp, #64
    ADDR x1, sy_an_c_held
    mov x2, #sy_an_c_held_len
    ADDR x3, sy_h_degr
    mov x4, #sy_h_degr_len
    ADDR x5, sy_an_m_held
    mov x6, #sy_an_m_held_len
    bl sy_put_flaw
337: tbz x21, #SF_B_JSONL_NEWER, 338f
    add x0, sp, #64
    ADDR x1, sy_an_c_jnew
    mov x2, #sy_an_c_jnew_len
    ADDR x3, sy_h_degr
    mov x4, #sy_h_degr_len
    ADDR x5, sy_an_m_jnew
    mov x6, #sy_an_m_jnew_len
    bl sy_put_flaw
338: tbz x21, #SF_B_DB_NEWER, 339f
    add x0, sp, #64
    ADDR x1, sy_an_c_dnew
    mov x2, #sy_an_c_dnew_len
    ADDR x3, sy_h_degr
    mov x4, #sy_h_degr_len
    ADDR x5, sy_an_m_dnew
    mov x6, #sy_an_m_dnew_len
    bl sy_put_flaw
339: SY_PUT sy_sj_flaw_close

4:  SY_PUT sy_sj_audit4
    mov x24, #0                     // coverage_drift
    tbz x21, #SF_B_HAS_COV, 5f
    SY_PUT sy_sj_cov1
    ldr x0, [x20, #SM_OUTGOING_CNT]
    bl SYM(out_u64)
    SY_PUT sy_sj_cov2
    ldr x0, [x20, #SM_JSONL_IDS]
    bl SYM(out_u64)
    SY_PUT sy_sj_cov3
    ldr x9, [x20, #SM_OUTGOING_CNT]
    ldr x10, [x20, #SM_JSONL_IDS]
    cmp x9, x10
    cset x24, ne
5:  SY_PUT sy_sj_cdrift
    mov x0, x24
    bl sy_put_truth
    SY_PUT sy_sj_git
    mov x0, #0
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sy_emit_status_words(x0=SYNC_CTX *sc) -> 0
sy_emit_status_words:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #SY_META]
    ldr x21, [x20, #SM_FLAGS]
    ldr x22, [x19, #SY_OPTS]
    // Plain text: strip F_JSON | F_TOON from CTX_FLAGS so toon_finish does not touch stdout!
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    mov x11, #(F_JSON | F_TOON)
    bic x10, x10, x11
    str x10, [x9, #CTX_FLAGS]
    tbnz x22, #SO_B_IS_QUIET, 9f
    tbnz x22, #SO_B_IS_RICH, 8f

    SY_PUT sy_st_a
    ldr x0, [x20, #SM_DIRTY_CNT]
    bl SYM(out_u64)
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)

    ldp x9, x10, [x20, #SM_LAST_EXPORT]
    cbz x9, 1f
    SY_PUT sy_st_lexp
    ldp x0, x1, [x20, #SM_LAST_EXPORT]
    bl SYM(out_bytes)
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
1:  ldp x9, x10, [x20, #SM_LAST_IMPORT]
    cbz x9, 2f
    SY_PUT sy_st_limp
    ldp x0, x1, [x20, #SM_LAST_IMPORT]
    bl SYM(out_bytes)
    ADDR x0, sy_s_nl
    mov x1, #1
    bl SYM(out_bytes)
2:  SY_PUT sy_st_jexists
    ubfx x0, x22, #SO_B_HAS_JSONL, #1
    bl sy_put_truth
    SY_PUT sy_st_vcs
    tbnz x21, #SF_B_JSONL_NEWER, 31f
    tbnz x21, #SF_B_DB_NEWER, 32f
    tbz x21, #SF_B_HAS_COV, 33f
    ldr x9, [x20, #SM_OUTGOING_CNT]
    ldr x10, [x20, #SM_JSONL_IDS]
    cmp x9, x10
    b.eq 33f
    SY_PUT sy_st_v_drift1
    ldr x0, [x20, #SM_JSONL_IDS]
    bl SYM(out_u64)
    SY_PUT sy_st_v_drift2
    ldr x0, [x20, #SM_OUTGOING_CNT]
    bl SYM(out_u64)
    SY_PUT sy_st_v_drift3
    b 9f
31: SY_PUT sy_st_v_jnew
    b 9f
32: SY_PUT sy_st_v_dnew
    b 9f
33: SY_PUT sy_st_v_sync
9:  mov x0, #0
    b 10f
8:  mov x0, x19
    bl sy_emit_status_rich
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sy_emit_status_rich(x0=SYNC_CTX *sc) -> 0 or NOT_MINE
// Matches sync.rs::render_status_rich.
sy_emit_status_rich:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]        // m
    ldr x21, [x20, #SM_FLAGS]
    ldr x22, [x19, #SY_OPTS]

    // Guard non-ASCII byte 12 boundary in SM_STORED_HASH (if len > 12)
    ldp x9, x10, [x20, #SM_STORED_HASH]
    cbz x9, 1f
    cmp x10, #12
    b.ls 1f
    ldrb w11, [x9, #12]
    and w11, w11, #0xC0
    cmp w11, #0x80
    b.eq 99f                        // NOT_MINE (mid-UTF-8 cut)

1:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0                     // body TXT*

    // State icon, text, style
    tbnz x21, #SF_B_JSONL_NEWER, 11f
    tbnz x21, #SF_B_DB_NEWER, 12f
    tbz x21, #SF_B_HAS_COV, 13f
    ldr x9, [x20, #SM_OUTGOING_CNT]
    ldr x10, [x20, #SM_JSONL_IDS]
    cmp x9, x10
    b.eq 13f
    // Coverage drift
    mov x24, #ST_ERROR
    ADDR x2, sy_rs_ic_x
    mov x3, #sy_rs_ic_x_len
    mov x0, x23
    mov x1, x24
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    mov x1, x24
    ADDR x2, sy_rs_st_drift
    mov x3, #sy_rs_st_drift_len
    bl SYM(txt_add)
    b 20f
11: // JSONL newer
    mov x24, #ST_INFO
    ADDR x2, sy_rs_ic_dn
    mov x3, #sy_rs_ic_dn_len
    mov x0, x23
    mov x1, x24
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    mov x1, x24
    ADDR x2, sy_rs_st_jnew
    mov x3, #sy_rs_st_jnew_len
    bl SYM(txt_add)
    b 20f
12: // DB newer
    mov x24, #ST_WARNING
    ADDR x2, sy_rs_ic_up
    mov x3, #sy_rs_ic_up_len
    mov x0, x23
    mov x1, x24
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    mov x1, x24
    ADDR x2, sy_rs_st_dnew
    mov x3, #sy_rs_st_dnew_len
    bl SYM(txt_add)
    b 20f
13: // In sync
    mov x24, #ST_SUCCESS
    ADDR x2, sy_rs_ic_ok
    mov x3, #sy_rs_ic_ok_len
    mov x0, x23
    mov x1, x24
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    mov x1, x24
    ADDR x2, sy_rs_st_ok
    mov x3, #sy_rs_st_ok_len
    bl SYM(txt_add)

20: mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rf_nl2
    mov x3, #sy_rf_nl2_len
    bl SYM(txt_add)

    // Dirty issues
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_dirty
    mov x3, #sy_rs_dirty_len
    bl SYM(txt_add)
    ldr x9, [x20, #SM_DIRTY_CNT]
    cbz x9, 21f
    mov x0, x23
    mov x1, #ST_WARNING
    bl SYM(txt_open)
    mov x0, x23
    ldr x1, [x20, #SM_DIRTY_CNT]
    bl SYM(txt_number)
    b 22f
21: mov x0, x23
    mov x1, #ST_SUCCESS
    ADDR x2, sy_rs_zero
    mov x3, #1
    bl SYM(txt_add)
22: mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // VCS status
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_vcs
    mov x3, #sy_rs_vcs_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_MUTED
    ADDR x2, sy_rs_notpr
    mov x3, #sy_rs_notpr_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_run
    mov x3, #sy_rs_run_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_ACCENT
    ADDR x2, sy_rs_cmd
    mov x3, #sy_rs_cmd_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_rs_rpnl
    mov x3, #sy_rs_rpnl_len
    bl SYM(txt_add)

    // JSONL exists
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_jex
    mov x3, #sy_rs_jex_len
    bl SYM(txt_add)
    tbz x22, #SO_B_HAS_JSONL, 23f
    mov x0, x23
    mov x1, #ST_SUCCESS
    ADDR x2, sy_rs_yes
    mov x3, #sy_rs_yes_len
    bl SYM(txt_add)
    b 24f
23: mov x0, x23
    mov x1, #ST_MUTED
    ADDR x2, sy_rs_no
    mov x3, #sy_rs_no_len
    bl SYM(txt_add)
24: mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // Last export
    ldp x9, x10, [x20, #SM_LAST_EXPORT]
    cbz x9, 25f
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_lexp
    mov x3, #sy_rs_lexp_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_MUTED
    ldp x2, x3, [x20, #SM_LAST_EXPORT]
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

25: // Last import
    ldp x9, x10, [x20, #SM_LAST_IMPORT]
    cbz x9, 26f
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_limp
    mov x3, #sy_rs_limp_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_MUTED
    ldp x2, x3, [x20, #SM_LAST_IMPORT]
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, sy_s_nl
    mov x3, #1
    bl SYM(txt_add)

26: // Content hash (truncated to 12 + "…", NO trailing newline)
    ldp x9, x10, [x20, #SM_STORED_HASH]
    cbz x9, 28f
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, sy_rs_hash
    mov x3, #sy_rs_hash_len
    bl SYM(txt_add)
    ldp x2, x3, [x20, #SM_STORED_HASH]
    cmp x3, #12
    b.ls 27f
    mov x0, x23
    mov x1, #ST_MUTED
    mov x3, #12
    bl SYM(txt_add)
    mov x0, x23
    ADDR x1, sy_rf_ellip
    mov x2, #sy_rf_ellip_len
    bl SYM(txt_put)
    b 28f
27: mov x0, x23
    mov x1, #ST_MUTED
    bl SYM(txt_add)

28: mov x0, #ST_NONE
    ADDR x1, sy_rs_title
    mov x2, #sy_rs_title_len
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x23
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 98f
99: mov x0, #NOT_MINE
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sy_run_status(x0=SYNC_CTX *sc) -> exit status or NOT_MINE
sy_run_status:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]:   SV jsonl_ids (24 bytes)
    // [sp, #72..103]:  sha256 raw (32 bytes)
    // [sp, #104..119]: STR abs_jsonl (16 bytes)
    // [sp, #128..143]: STR prefix (16 bytes)
    // [sp, #144..223]: IMPORT_RESULT (80 bytes)
    mov x19, x0                     // sc
    ldr x20, [x19, #SY_META]        // m

    add x0, x19, #SY_SETUP
    bl SYM(setup_open)
    cbnz x0, .Ls_notmine
    bl SYM(setup_no_db)
    cbz x0, 1f
    ldr x9, [x19, #SY_OPTS]
    orr x9, x9, #(1 << SO_B_NO_DB)
    str x9, [x19, #SY_OPTS]
1:  // Check rich TTY mode & width before proceeding
    mov x0, x19
    bl sy_check_rich_tty
    cbnz x0, .Ls_notmine
    ldr x21, [x19, #SY_OPTS]

2:  // Map issues.jsonl if present
    ldr w9, [x19, #(SY_SETUP + SU_HAS_JSONL)]
    cbz w9, 3f
    ldr x0, [x19, #(SY_SETUP + SU_JSONL)]
    add x1, x19, #SY_OLD_JSONL
    bl SYM(file_map)
    cbnz x0, .Ls_notmine
    orr x21, x21, #(1 << SO_B_HAS_JSONL)
    str x21, [x19, #SY_OPTS]

3:  // Branch: --no-db vs existing DB vs absent DB
    tbnz x21, #SO_B_NO_DB, .Ls_nodb
    ldr w9, [x19, #(SY_SETUP + SU_HAS_DB)]
    cbz w9, .Ls_absent_db

    // Existing DB: open via db_open
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    mov x1, x0
    ldr x0, [x19, #(SY_SETUP + SU_DB)]
    bl SYM(db_open)
    cbz x0, 305f
    // db_open failed: check 0-byte empty DB (store.rt::is_empty_db_file)!
    add x0, x19, #SY_SETUP
    bl sy_is_empty_db_file
    cbnz x0, .Ls_empty_db
    add x0, x19, #SY_SETUP
    mov x1, #0
    bl SYM(damage_open_failed)
    b .Ls_notmine
305: ldr x0, [x19, #SY_DB]
    mov x1, #0                      // is_flush = 0 (Use::Status)
    bl sy_check_db_trees
    cbz x0, 306f
    add x0, x19, #SY_SETUP
    mov x1, #0
    bl SYM(damage_open_failed)
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_IDX_METADATA_KEY]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_IDX_DIRTY_AUTO]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_IDX_DIRTY_MARKED]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b .Ls_notmine
306: ldr x0, [x19, #SY_DB]
    mov x1, x20
    mov x2, #1                      // allow covering sqlite_autoindex_dirty_issues_1 for dirty_count
    bl sy_read_db_meta_ex
    cbz x0, 307f
    add x0, x19, #SY_SETUP
    mov x1, #0
    bl SYM(damage_open_failed)
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_METADATA]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b .Ls_notmine
307: // Pending sync merge: emit exact stderr warning (or NOT_MINE for non-trivial v2 JSON)!
    ldr x9, [x20, #SM_FLAGS]
    tbz x9, #SF_B_MERGE_PEND, 308f
    mov x0, x19
    bl sy_emit_pending_merge_warn
    cbnz x0, .Ls_notmine
308: // Count rows & outgoing from DB_ROOT_ISSUES (if walk fails & file exists -> S40.7 status_uncovered!)
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, sy_issue_count_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbz x0, 309f
    tbz x21, #SO_B_HAS_JSONL, .Ls_notmine
    stp xzr, xzr, [x20, #SM_ROWS_CNT]   // zero SM_ROWS_CNT & SM_OUTGOING_CNT
    ldr x9, [x20, #SM_FLAGS]
    orr x9, x9, #(1 << SF_B_ISSUES_BAD)
    str x9, [x20, #SM_FLAGS]
309:
    // Inspect issues.jsonl if present: hash, jsonl_newer, conflict markers, lenient coverage
    ldr x22, [x20, #SM_FLAGS]
    orr x22, x22, #(1 << SF_B_FROM_DB)
    tbz x21, #SO_B_HAS_JSONL, 4f
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #72
    bl SYM(jsonl_content_hash)
    add x0, sp, #72
    add x1, x20, #SM_OBS_HASH_HEX
    bl SYM(hex32)
    // jsonl_newer = is_unimported || (stored_hash != obs_hash)
    tbnz x22, #SF_B_UNIMPORTED, 31f
    ldp x0, x1, [x20, #SM_STORED_HASH]
    cbz x0, 31f
    add x2, x20, #SM_OBS_HASH_HEX
    mov x3, #64
    bl sy_str_eq
    cbnz x0, 32f
31: orr x22, x22, #(1 << SF_B_JSONL_NEWER)
32: // Check conflict markers
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    bl sy_has_mark
    cbz x0, 33f
    orr x22, x22, #(1 << SF_B_MARKED)
33: // Lenient IDs for coverage (omit if issues table was damaged)
    tbz x22, #SF_B_ISSUES_BAD, 34f
    ldr x0, [x19, #SY_DB]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    mov w2, #0
    bl SYM(root_check)
    cbz x0, .Ls_notmine
    b 4f
34:
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #48
    mov x3, #0
    bl sy_lenient_jsonl_ids
    tbnz x0, #63, 4f
    ldr x9, [sp, #(48 + SV_N)]
    str x9, [x20, #SM_JSONL_IDS]
    orr x22, x22, #(1 << SF_B_HAS_COV)

4:  // db_newer = dirty > 0 || needs_flush || (!has_file && rows > 0)
    ldr x9, [x20, #SM_DIRTY_CNT]
    cbnz x9, 41f
    tbnz x22, #SF_B_NEEDS_FLUSH, 41f
    tbnz x21, #SO_B_HAS_JSONL, 42f
    ldr x9, [x20, #SM_ROWS_CNT]
    cbz x9, 42f
41: orr x22, x22, #(1 << SF_B_DB_NEWER)
42: str x22, [x20, #SM_FLAGS]
    // Sidecars & .beads.lock
    add x0, x19, #SY_SETUP
    ubfx x1, x21, #SO_B_HAS_JSONL, #1
    mov x2, x20
    bl sy_beside
    b .Ls_emit

// 0-byte empty beads.db: write empty schema-19 DB (cookie-61) under locks + emit sync_merge_pending_unknown warning!
.Ls_empty_db:
    add x0, x19, #(SY_HOLD + H_TIMEOUT_MS)
    bl SYM(setup_lock_timeout)
    cbnz x0, 45f
    mov x9, #30000
    str x9, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
45: // Build empty DB in memory BEFORE acquiring locks/writing!
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    bl SYM(newdb_fresh)
    cbnz x0, .Ls_notmine
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Ls_ret
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbz x0, 46f
    mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    mov x0, x22
    b .Ls_ret
46: // Step 4 (NO NOT_MINE!): commit empty schema-19 DB!
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    cbz x22, 47f
    mov x0, x22
    bl sy_emit_io_err
    b .Ls_ret
47: // Emit sync_merge_pending_unknown warning to stderr!
    mov x0, x19
    bl sy_emit_pending_unknown_warn
    ldr x22, [x20, #SM_FLAGS]
    orr x22, x22, #(1 << SF_B_FROM_DB)
    tbz x21, #SO_B_HAS_JSONL, 48f
    orr x22, x22, #(1 << SF_B_JSONL_NEWER)
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    bl sy_has_mark
    cbz x0, 475f
    orr x22, x22, #(1 << SF_B_MARKED)
475: ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #48
    mov x3, #0
    bl sy_lenient_jsonl_ids
    tbnz x0, #63, 48f
    ldr x9, [sp, #(48 + SV_N)]
    str x9, [x20, #SM_JSONL_IDS]
    orr x22, x22, #(1 << SF_B_HAS_COV)
48: str x22, [x20, #SM_FLAGS]
    b 55f

.Ls_nodb:
    // --no-db standing: read issues.jsonl strictly if present
    tbz x21, #SO_B_HAS_JSONL, 55f
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    bl sy_has_mark
    cbz x0, 51f
    // Conflict markers in --no-db: emit JSONL error via error_jsonl
    b 54f
51: mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_SET]
    add x0, x19, #SY_OLD_JSONL
    ldr x1, [x19, #SY_SET]
    bl SYM(jsonl_read)
    cbnz x0, 54f
    ldr x9, [x19, #SY_SET]
    ldr x9, [x9, #S_COUNT]
    str x9, [x20, #SM_OUTGOING_CNT]
    // jsonl_unique_ids counts ALL unique IDs in issues.jsonl (including wisps!), matching br!
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #48
    mov x3, #0
    bl sy_lenient_jsonl_ids
    cbnz x0, 53f                    // no `coverage`
    ldr x9, [sp, #(48 + SV_N)]
    str x9, [x20, #SM_JSONL_IDS]
    ldr x22, [x20, #SM_FLAGS]
    orr x22, x22, #(1 << SF_B_HAS_COV)
    str x22, [x20, #SM_FLAGS]
53:
    // Hash & imported timestamp = SY_NOW_RFC
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #72
    bl SYM(jsonl_content_hash)
    add x0, sp, #72
    add x1, x20, #SM_OBS_HASH_HEX
    bl SYM(hex32)
    add x9, x20, #SM_OBS_HASH_HEX
    mov x10, #64
    stp x9, x10, [x20, #SM_STORED_HASH]
    ldp x9, x10, [x19, #SY_NOW_RFC]
    stp x9, x10, [x20, #SM_LAST_IMPORT]
    b 55f
54: add x0, x19, #SY_SETUP
    add x1, sp, #104
    bl sy_abs_jsonl_path
    add x0, x19, #SY_OLD_JSONL
    add x1, sp, #104
    mov x2, #0
    bl SYM(error_jsonl)
    cmn x0, #1
    b.ne .Ls_ret
    // Check UTF-8 BOM at start of file (0xEF 0xBB 0xBF -> Invalid JSON at line 1: expected value at line 1 column 1)
    ldp x9, x10, [x19, #SY_OLD_JSONL]
    cmp x10, #3
    b.lo .Ls_notmine
    ldrb w11, [x9]
    cmp w11, #0xEF
    b.ne .Ls_notmine
    ldrb w11, [x9, #1]
    cmp w11, #0xBB
    b.ne .Ls_notmine
    ldrb w11, [x9, #2]
    cmp w11, #0xBF
    b.ne .Ls_notmine
    ADDR x0, sy_ef_bom_1
    mov x1, #sy_ef_bom_1_len
    bl SYM(error_config)
    b .Ls_ret

.Ls_absent_db:
    // Absent DB (!no_db && !SU_HAS_DB): check orphaned/unmakeable and prefix usability BEFORE locking!
    add x0, x19, #SY_SETUP
    ubfx x1, x21, #SO_B_HAS_JSONL, #1
    bl sy_check_orphan_unmakeable
    cbnz x0, .Ls_notmine
    bl SYM(setup_prefix_unusable)
    cbnz x0, .Ls_notmine
    // Lock timeout
    add x0, x19, #(SY_HOLD + H_TIMEOUT_MS)
    bl SYM(setup_lock_timeout)
    cbnz x0, 71f
    mov x9, #30000
    str x9, [x19, #(SY_HOLD + H_TIMEOUT_MS)]
71: tbnz x21, #SO_B_HAS_JSONL, 75f
    // Absent DB + absent JSONL (sync_status_alone_gone*): build empty DB (cookie-61) in memory BEFORE locking!
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    ldr x0, [x19, #SY_PAGER]
    ldr x1, [x19, #SY_DB]
    bl SYM(newdb_fresh)
    cbnz x0, .Ls_notmine
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Ls_ret
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbz x0, 72f
    mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    mov x0, x22
    b .Ls_ret
72: // Step 4 (NO NOT_MINE!): commit empty DB!
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    cbz x22, 725f
    mov x0, x22
    bl sy_emit_io_err
    b .Ls_ret
725: ldr x9, [x20, #SM_FLAGS]
    orr x9, x9, #(1 << SF_B_FROM_DB)
    str x9, [x20, #SM_FLAGS]
    b 55f

75: // Absent DB + present JSONL: probe preflight error first, else build fresh DB via import_build_fresh!
    add x0, x19, #SY_SETUP
    add x1, sp, #104
    bl sy_abs_jsonl_path
    add x0, x19, #SY_OLD_JSONL
    add x1, sp, #104
    mov x2, #1                      // use_preflight = 1
    bl SYM(error_jsonl)
    tbnz x0, #63, 78f               // no preflight error -> import_build_fresh!
    mov x22, x0                     // save exit code (in-memory error already buffered in g_ctx!)
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 76f
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 77f
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    mov x0, x22
    b .Ls_ret
77: add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
76: ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    b .Ls_notmine

78: // Absent DB + valid JSONL: build fresh DB in memory BEFORE locking (zero files/locks on NOT_MINE!)
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #48
    mov x3, #0
    bl sy_lenient_jsonl_ids
    cbz x0, 781f
    str x0, [sp, #(48 + SV_N)]      // -1: no `coverage` then
781: add x0, x19, #(SY_SETUP + SU_PREFIX)
    ldr x1, [x19, #(SY_SETUP + SU_DIR)]
    add x2, x19, #SY_OLD_JSONL
    add x3, sp, #128
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Ls_notmine
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_PAGER]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_DB]
    add x0, x19, #SY_OLD_JSONL
    add x1, x19, #SY_NOW
    add x2, sp, #128                // prefix STR*
    add x3, x19, #(SY_SETUP + SU_JSONL)
    ldr x4, [x19, #SY_PAGER]
    ldr x5, [x19, #SY_DB]
    add x6, sp, #144                // IMPORT_RESULT*
    bl SYM(import_build_fresh)
    cbnz x0, .Ls_notmine
    // Acquire HOLD_TWO + HOLD_JSONL + HOLD_OPENERS_EX
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, .Ls_ret
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 785f
    add x0, x19, #SY_SETUP
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x19, #SY_HOLD
    bl SYM(hold_take)
    cbnz x0, 785f
    // Step 4 (NO NOT_MINE!): commit fresh DB!
    add x0, x19, #SY_SETUP
    bl SYM(write_prep_orphan_rebuild)
    ldr x0, [x19, #SY_PAGER]
    add x1, x19, #SY_SETUP
    add x2, x19, #SY_HOLD
    bl SYM(pager_commit)
    mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    cbz x22, 786f
    mov x0, x22
    bl sy_emit_io_err
    b .Ls_ret
785: mov x22, x0
    add x0, x19, #SY_HOLD
    bl SYM(hold_drop)
    mov x0, x22
    b .Ls_ret
786: // Populate SY_META_REC from imported DB result
    ldr x9, [sp, #(144 + IR_CREATED)]
    str x9, [x20, #SM_OUTGOING_CNT]
    ldp x0, x1, [x19, #SY_OLD_JSONL]
    add x2, sp, #72
    bl SYM(jsonl_content_hash)
    add x0, sp, #72
    add x1, x20, #SM_OBS_HASH_HEX
    bl SYM(hex32)
    add x9, x20, #SM_OBS_HASH_HEX
    mov x10, #64
    stp x9, x10, [x20, #SM_STORED_HASH]
    ldp x9, x10, [x19, #SY_NOW_RFC]
    stp x9, x10, [x20, #SM_LAST_IMPORT]
    ldr x9, [x20, #SM_FLAGS]
    orr x9, x9, #(1 << SF_B_FROM_DB)
    ldr x10, [sp, #(48 + SV_N)]
    tbnz x10, #63, 787f
    str x10, [x20, #SM_JSONL_IDS]
    orr x9, x9, #(1 << SF_B_HAS_COV)
787: str x9, [x20, #SM_FLAGS]

55: add x0, x19, #SY_SETUP
    ubfx x1, x21, #SO_B_HAS_JSONL, #1
    mov x2, x20
    bl sy_beside

.Ls_emit:
    ldr x21, [x19, #SY_OPTS]
    tbnz x21, #SO_B_IS_JSON, 61f
    mov x0, x19
    bl sy_emit_status_words
    b .Ls_ret
61: mov x0, x19
    bl sy_emit_status_json
    b .Ls_ret

.Ls_notmine:
    mov x0, #NOT_MINE
.Ls_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// ============================================================================
// SECTION 5: `cmd_sync(void)` entrypoint
// ============================================================================

FN(cmd_sync)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: sys_clock scratch
    // Allocate SYNC_CTX and SY_META_REC zeroed in arena
    mov x0, #SY_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // sc
    mov x0, #SM_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SY_META]

    // 1. Parse command line via line_command(CMD_SYNC, &sc->line)
    mov x0, #CMD_SYNC
    add x1, x19, #SY_LINE
    bl SYM(line_command)
    tbnz x0, #63, .Lcs_notmine
    ldr w9, [x19, #(SY_LINE + L_NWORDS)]
    cbnz w9, .Lcs_notmine

    // Reject port-only --jsonl
    add x0, x19, #SY_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_flag)
    cbnz x0, .Lcs_notmine

    // Reject non-empty RUST_LOG
    ADDR x0, sy_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .Lcs_notmine

1:  // Initialize effective clock (g_ctx[CTX_NOW_SEC/NSEC], else sys_clock) & SY_NOW_RFC
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 11f
    add x0, sp, #64
    bl SYM(sys_clock)
    ldp x10, x11, [sp, #64]
11: str x10, [x19, #SY_NOW]
    str w11, [x19, #(SY_NOW + 8)]
    str wzr, [x19, #(SY_NOW + 12)]
    add x0, x19, #SY_NOW
    add x1, x19, #SY_NOW_RFC
    bl sy_fmt_rfc_plus

    // 2. Collect mode bits into x20 and option bits into x21
    mov x20, #0
    mov x21, #0
    add x0, x19, #SY_LINE
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    cbz x0, 201f
    orr x20, x20, #(1 << SM_B_FLUSH)
201: add x0, x19, #SY_LINE
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    cbz x0, 202f
    orr x20, x20, #(1 << SM_B_IMPORT)
202: add x0, x19, #SY_LINE
    mov w1, #OPT_MERGE
    bl SYM(line_flag)
    cbz x0, 203f
    orr x20, x20, #(1 << SM_B_MERGE)
203: add x0, x19, #SY_LINE
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbz x0, 204f
    orr x20, x20, #(1 << SM_B_RECONCILE)
204: add x0, x19, #SY_LINE
    mov w1, #OPT_RECONCILE_ADDITIVE
    bl SYM(line_flag)
    cbz x0, 205f
    orr x20, x20, #(1 << SM_B_REC_ADD)
205: add x0, x19, #SY_LINE
    mov w1, #OPT_MIGRATE_SOURCE_REPO_PATH
    bl SYM(line_flag)
    cbz x0, 206f
    orr x20, x20, #(1 << SM_B_MIGRATE)
206: add x0, x19, #SY_LINE
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbz x0, 207f
    orr x20, x20, #(1 << SM_B_STATUS)
207: add x0, x19, #SY_LINE
    mov w1, #OPT_WITNESS
    bl SYM(line_flag)
    cbz x0, 208f
    orr x20, x20, #(1 << SM_B_WITNESS)
208: str x20, [x19, #SY_MODES]

    // Modifiers
    add x0, x19, #SY_LINE
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cbz x0, 211f
    orr x21, x21, #(1 << SO_B_FORCE)
211: add x0, x19, #SY_LINE
    mov w1, #OPT_FORCE_DB
    bl SYM(line_flag)
    cbz x0, 212f
    orr x21, x21, #(1 << SO_B_FORCE_DB)
212: add x0, x19, #SY_LINE
    mov w1, #OPT_FORCE_JSONL
    bl SYM(line_flag)
    cbz x0, 213f
    orr x21, x21, #(1 << SO_B_FORCE_JSONL)
213: add x0, x19, #SY_LINE
    mov w1, #OPT_MANIFEST
    bl SYM(line_flag)
    cbz x0, 214f
    orr x21, x21, #(1 << SO_B_MANIFEST)
214: add x0, x19, #SY_LINE
    mov w1, #OPT_RENAME_PREFIX
    bl SYM(line_flag)
    cbz x0, 215f
    orr x21, x21, #(1 << SO_B_RENAME_PFX)
215: add x0, x19, #SY_LINE
    mov w1, #OPT_REBUILD
    bl SYM(line_flag)
    cbz x0, 216f
    orr x21, x21, #(1 << SO_B_REBUILD)
216: add x0, x19, #SY_LINE
    mov w1, #OPT_SKIP_INVALID_RECORDS
    bl SYM(line_flag)
    cbz x0, 217f
    orr x21, x21, #(1 << SO_B_SKIP_INV)
217: add x0, x19, #SY_LINE
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbz x0, 218f
    orr x21, x21, #(1 << SO_B_DRY_RUN)
218: add x0, x19, #SY_LINE
    mov w1, #OPT_APPLY
    bl SYM(line_flag)
    cbz x0, 219f
    orr x21, x21, #(1 << SO_B_APPLY)
219: add x0, x19, #SY_LINE
    mov w1, #OPT_ALLOW_EXTERNAL_JSONL
    bl SYM(line_flag)
    cbz x0, 220f
    orr x21, x21, #(1 << SO_B_ALLOW_EXT)
220: add x0, x19, #SY_LINE
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cbz x0, 221f
    orr x21, x21, #(1 << SO_B_IS_QUIET)
221: add x0, x19, #SY_LINE
    mov w1, #OPT_NO_COLOR
    bl SYM(line_flag)
    cbz x0, 222f
    orr x21, x21, #(1 << SO_B_NO_COLOR)
222: add x0, x19, #SY_LINE
    mov w1, #OPT_NO_DB
    bl SYM(line_flag)
    cbz x0, 223f
    orr x21, x21, #(1 << SO_B_NO_DB)

223: // Global CTX_FLAGS (F_QUIET, F_NO_COLOR, F_NO_DB, F_JSON, F_TOON)
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    tbz x22, #1, 224f
    orr x21, x21, #(1 << SO_B_NO_DB)
224: tbz x22, #2, 225f
    orr x21, x21, #(1 << SO_B_IS_QUIET)
225: tbz x22, #3, 226f
    orr x21, x21, #(1 << SO_B_NO_COLOR)

226: // Resolve effective JSON & env_toon for sync (sync NEVER outputs TOON; JSON comes from --json, --robot, or env=json!)
    // Also ensure CTX_FLAGS has F_JSON set if env=json|toon (even when -q is set!) so errors.S renders JSON errors!
    ADDR x0, sy_env_br_fmt
    bl sy_env_fmt_kind
    cbnz x0, 227f
    ADDR x0, sy_env_toon_fmt
    bl sy_env_fmt_kind
227: mov x23, x0                    // env_kind: 0 none, 1 text/plain/csv, 2 json, 3 toon
    cmp x23, #3
    b.ne 228f
    orr x21, x21, #(1 << SO_B_ENV_TOON)
    // Ensure F_JSON is set for error_is_json() even under -q
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_JSON
    str x10, [x9, #CTX_FLAGS]
    b 229f
228: cmp x23, #2
    b.ne 229f
    tbnz x21, #SO_B_IS_QUIET, 2280f // --quiet counts more than the environment, but not for an error
    orr x21, x21, #(1 << SO_B_IS_JSON)
2280:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_JSON
    str x10, [x9, #CTX_FLAGS]
229: // Explicit --json or --robot always enables IS_JSON
    add x0, x19, #SY_LINE
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cbnz x0, 230f
    add x0, x19, #SY_LINE
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    cbz x0, 231f
230: orr x21, x21, #(1 << SO_B_IS_JSON)

231: // Option values
    add x0, x19, #SY_LINE
    mov w1, #OPT_ERROR_POLICY
    bl SYM(line_value)
    cbz x0, 232f
    mov x22, x0
    bl sy_c_len
    stp x22, x0, [x19, #SY_POLICY_RAW]
    orr x21, x21, #(1 << SO_B_HAS_EPOL)
232: add x0, x19, #SY_LINE
    mov w1, #OPT_ORPHANS
    bl SYM(line_value)
    cbz x0, 233f
    mov x22, x0
    bl sy_c_len
    stp x22, x0, [x19, #SY_ORPHANS]
    orr x21, x21, #(1 << SO_B_HAS_ORPHANS)
233: add x0, x19, #SY_LINE
    mov w1, #OPT_EXPECT_PLAN_SHA256
    bl SYM(line_value)
    cbz x0, 234f
    mov x22, x0
    bl sy_c_len
    stp x22, x0, [x19, #SY_EXPECT_SHA]
    orr x21, x21, #(1 << SO_B_HAS_EPSHA)
234: add x0, x19, #SY_LINE
    mov w1, #OPT_RESOLVE_SOURCE_ID
    add x2, x19, #SY_RSID_PTR
    bl SYM(line_values)
    cbz x0, 235f
    str x0, [x19, #SY_RSID_CNT]
    orr x21, x21, #(1 << SO_B_HAS_RSID)
235: // Numeric options (must parse as valid u64, else NOT_MINE for clap exit 2)
    add x0, x19, #SY_LINE
    mov w1, #OPT_WITNESS_CHUNK_LINES
    bl SYM(line_value)
    cbz x0, 236f
    add x1, x19, #SY_WIT_CHUNK
    bl SYM(natural_read)
    cbnz x0, .Lcs_notmine
    orr x21, x21, #(1 << SO_B_HAS_WCHUNK)
236: add x0, x19, #SY_LINE
    mov w1, #OPT_WITNESS_PARALLELISM
    bl SYM(line_value)
    cbz x0, 237f
    add x1, x19, #SY_WIT_PAR
    bl SYM(natural_read)
    cbnz x0, .Lcs_notmine
    orr x21, x21, #(1 << SO_B_HAS_WPAR)
237: add x0, x19, #SY_LINE
    mov w1, #OPT_EXPORT_PARALLELISM
    bl SYM(line_value)
    cbz x0, 238f
    add x1, x19, #SY_EXP_PAR
    bl SYM(natural_read)
    cbnz x0, .Lcs_notmine
    orr x21, x21, #(1 << SO_B_HAS_EPAR)
238: str x21, [x19, #SY_OPTS]

    // 3. Validate mode arguments BEFORE .beads discovery!
    mov x0, x19
    bl sy_validate_mode_args
    cmn x0, #2
    b.ne .Lcs_ret
    mov x0, #1
    bl SYM(folder_gone)
    cbnz x0, .Lcs_ret

    // 4. Dispatch valid mode
    ldr x20, [x19, #SY_MODES]
    tbnz x20, #SM_B_FLUSH, .Lcs_flush
    tbnz x20, #SM_B_STATUS, .Lcs_status
    tbnz x20, #SM_B_IMPORT, .Lcs_import
    add x0, x19, #SY_LINE           // const LINE *
    ldp x1, x2, [x19, #SY_MODES]    // x1 = modes, x2 = opts
    bl SYM(cmd_sync_three)          // merge.S
    b .Lcs_ret

.Lcs_flush:
    mov x0, x19
    bl sy_run_flush_only
    b 24f

.Lcs_status:
    mov x0, x19
    bl sy_run_status
24: cbnz x0, .Lcs_ret
    ldr x9, [x19, #SY_OPTS]
    tbnz x9, #SO_B_NO_DB, .Lcs_ret
    add x0, x19, #SY_SETUP          // the lease that br has had stays there as a file, also where nothing is written
    bl SYM(file_lease_left)
    mov x0, #0
    b .Lcs_ret

.Lcs_import:
    bl SYM(cmd_sync_import)         // import.S
    b .Lcs_ret

.Lcs_notmine:
    mov x0, #NOT_MINE
.Lcs_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_sync)

RELRO
.p2align 3
sy_wrapper_keys: .quad sy_s_wrapper

NOTE_STACK
