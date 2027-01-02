// heal.S (arm64): databases of older or mismatched schemas at command startup (fta-fyk.2.5).
// Implements br 0.7.6 startup schema-mismatch handling faithfully to:
//   - beads_rust v0.7.6 src/main.rs (lines 124-475)
//   - beads_rust v0.7.6 src/cli/commands/doctor_subsystems/schema_heal.rs
//   - beads_rattle shell/src/doctordb.rt & doctor_writes.rt
//
// Exports:
//   int64_t heal_startup(SETUP *su, int64_t emit_fault)
//       0        = proceed normally (current schema 19, ignored command, or rebuilt into 19)
//       1        = read-only fallback to --no-db (g_notice already set; setup.S sets SC_NO_DB + F_NO_DB)
//       NOT_MINE = either unported (CTX_FAULT == 0) or exact br error kept via fault_keep (CTX_FAULT != 0)
//   int64_t heal_on_dir_fail(SETUP *su, int64_t emit_fault)
//       Called by setup.S only if s_check_dirs_ok fails while SU_HAS_DB != 0 && emit_fault != 0
//       (handles loose namespace sidecars on mismatched schemas and read-only observational startups).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"

#define HL_SCHEMA_VER       19
#define HL_WAL_HDR_SZ       32
#define HL_SHM_MIN_SZ       32768
#define HL_S_IFMT           0xF000
#define HL_S_IFDIR          0x4000
#define HL_S_IFREG          0x8000
#define HL_DB_ONLY_SHOWN    10

// Command classification bitmask (hl_classify_cmd)
#define HCF_IGNORED         1   // doctor, init, version, where, info, help, sync --witness/--merge/--reconcile/--migrate/--reconcile-additive
#define HCF_RO_FAST         2   // supports_read_only_fast_open(cmd)
#define HCF_OBSERVATIONAL   4   // observational_startup (never rewrites DB or takes write locks on stale schema)
#define HCF_NODB_WRITE      8   // no_db_jsonl_write_intent || pending_merge_mutation_gate_required
#define HCF_STORAGE_CMD     16  // command touches DB storage at startup
#define HCF_MERGES          64  // sync --merge: opens the database itself, and has other words for a newer one
#define HCF_LOOKS           128 // sync --reconcile --dry-run: heals nothing
#define HCF_OLD_ONLY        32  // asks only for a database of an older schema: whatever else is wrong with one is the command's own

// Probe status codes (hl_open_any_db)
#define HP_CURRENT_19       0   // effective schema == 19 (or 0-byte DB) -> normal path
#define HP_STALE            1   // hdr_ver < 19 && effective_ver < 19 && !loose_ns
#define HP_NO_UPGRADE       2   // effective_ver > 19, or hdr_ver >= 19 && effective_ver != 19, or loose_ns
#define HP_UNHANDLED        -1  // corrupt / torn WAL (non-no-db) / non-empty journal / unhandled

// DbOnlyReason values
#define DBR_ABSENT          0   // absent from JSONL
#define DBR_UNFLUSHED       1   // unflushed edit
#define DBR_NEWER           2   // newer than JSONL
#define DBR_UNREADABLE      3   // unreadable row

// Dynamic vector: 24 bytes { ptr, len, cap }
#define HV_P                0
#define HV_N                8
#define HV_CAP              16
#define HV_SIZE             24

// Legacy column map entry: 24 bytes { STR name (16); uint64_t idx (8) }
#define HC_NAME             0
#define HC_IDX              16
#define HC_SIZE             24

// Legacy decoded dep: 128 bytes (identical to DEP layout!)
// Legacy decoded comment: 96 bytes (identical to COMMENT layout!)
// Legacy issue wrapper: 48 bytes { STR id (16); ISSUE *iss (8, 0 if unreadable); uint64_t pad (8); uint64_t flags (8); uint64_t pad2 (8) }
#define HLI_ID              0
#define HLI_ISS             16
#define HLI_SIZE            32

// Legacy label row: 40 bytes { STR issue_id (16); STR label (16); uint64_t used (8) }
#define HRL_IID             0
#define HRL_VAL             16
#define HRL_USED            32
#define HRL_SIZE            40

// Legacy dep row: 144 bytes { DEP dep (128); uint64_t used (8); uint64_t bad (8) }
#define HRD_DEP             0
#define HRD_USED            128
#define HRD_BAD             136
#define HRD_SIZE            144

// Legacy comment row: 112 bytes { COMMENT cmt (96); uint64_t used (8); uint64_t bad (8) }
#define HRC_CMT             0
#define HRC_USED            96
#define HRC_BAD             104
#define HRC_SIZE            112

// DbOnlyIssue entry: 32 bytes { STR id (16); uint64_t reason (8); uint64_t restorable (8) }
#define HDO_ID              0
#define HDO_REASON          16
#define HDO_REST            24
#define HDO_SIZE            32

// HL_CTX: main arena-allocated heal context (1024 bytes)
#define HL_SU               0       // SETUP *
#define HL_EMIT_FAULT       8       // u64
#define HL_CMD_ID           16      // i64
#define HL_CF               24      // u64 (HCF_*)
#define HL_NO_DB            32      // u64
#define HL_HDR_VER          40      // u64
#define HL_EFF_VER          48      // u64
#define HL_LOOSE_NS         56      // u64
#define HL_HAS_TORN_WAL     64      // u64
#define HL_MAIN_MODE        72      // u64
#define HL_MAIN_GID         80      // u64
#define HL_RT_ISSUES        88      // u32
#define HL_RT_LABELS        92      // u32
#define HL_RT_DEPS          96      // u32
#define HL_RT_COMMENTS      100     // u32
#define HL_RT_DIRTY         104     // u32
#define HL_RT_EXPORT_H      108     // u32
#define HL_DEP_IDX_CNT      112     // u64 (non-autoindex indexes on dependencies)
#define HL_DEP_OLD_PK       120     // u64 (1 if old 2-col PK)
#define HL_HAVE_DIRTY       128     // u64 (1 if dirty_issues table present)
#define HL_SQL_ISSUES       136     // STR (16)
#define HL_SQL_LABELS       152     // STR (16)
#define HL_SQL_DEPS         168     // STR (16)
#define HL_SQL_COMMENTS     184     // STR (16)
#define HL_SQL_DIRTY        200     // STR (16)
#define HL_AUDIT_ERR        216     // STR (16) - fatal config error during audit (e.g. legacy issues.id must be nonempty text)
#define HL_UNPROVABLE       232     // STR (16) - audit.unprovable
#define HL_ORPH_LABELS      248     // u64
#define HL_ORPH_DEPS        256     // u64
#define HL_ORPH_CMTS        264     // u64
#define HL_DB_ISS_CNT       272     // u64
#define HL_JL_ISS_CNT       280     // u64
#define HL_DIRTY_VEC        288     // HVEC of STR (24)
#define HL_LABELS_VEC       312     // HVEC of HRL (24)
#define HL_DEPS_VEC         336     // HVEC of HRD (24)
#define HL_CMTS_VEC         360     // HVEC of HRC (24)
#define HL_ISS_VEC          384     // HVEC of HLI (24)
#define HL_DB_ONLY_VEC      408     // HVEC of HDO (24)
#define HL_REST_VEC         432     // HVEC of STR (24)
#define HL_CUR_COLS         456     // HVEC of HC (24) - current table columns
#define HL_CUR_TBL_NAME     480     // STR (16) - current table name for error messages
#define HL_JSONL_RAW        496     // STR (16)
#define HL_JSONL_SET        512     // SET (64 bytes: 512..575)
#define HL_DB               576     // DB (256 bytes: 576..831)
#define HL_CUR_ISS_CSEC     832     // i64: current issue created_at sec (for relation fallback)
#define HL_CUR_ISS_CNS      840     // u32: current issue created_at ns
#define HL_CUR_ISS_HAS_C    844     // u32: 1 if current issue has created_at
#define HL_HAS_ISSUES_TBL   848     // u64: 1 if issues table exists
#define HL_MIG_WOULD_RUN    856     // u64: 1 if v13..18 reviewed migration would succeed
#define HL_REV_REFUSED      864     // u64: 1 if core table column check surely refuses reviewed migration
#define HL_JL_META          872     // ptr to HJM[S_COUNT] (raw_upd_micros: i64, has_orig_sz: u64)
#define HL_JL_PARSED        880     // u64: 1 if HL_JSONL_SET was parsed successfully
#define HL_JL_CLAMPED       888     // u64: 1 if any JSONL issue had raw updated_at < created_at
#define HL_LOOK             896     // LOOK_SIZE bytes of store_look, from before the first read
#define HL_WAL_UNINDEXED    1280    // u64: 1 if hl_open_any_db used unindexed WAL scan (SHM absent/blank/stale/uninit)
#define HL_WAL_UNIDX_FRAMES 1288    // u64: committed frames seen during unindexed WAL scan (0 if 32B header-only)
#define HL_DIAG_ERR         1296    // STR (16): exact "database disk image is malformed: ..." diagnostic (no "Database error: ")
#define HL_WAL_SIZE         1312    // u64: size of mapped -wal file (0 if absent)
#define HL_OPENREAD_PAGE    1320    // u64: root page failing OpenRead (byte 0 == 0x00)
#define HL_WAL_BROKEN       1328    // u64: 1 where the head of the WAL is no head
#define HL_MIG_REFUSED      1336    // u64: 1: br refuses to migrate it, and looks whether issues.jsonl has all of it
#define HL_HURT             1344    // u64: 1: g_hurt_anew asks for it
#define HL_MIG_WHY          1360    // STR (16): with HL_MIG_REFUSED: br's words for it
#define HL_SIZE             1376
#define HL_TRIES            16      // how often it begins again if somebody else changed the tracker before the locks were taken

// Per-JSONL-issue audit metadata (64 bytes): unclamped updated_at + original_size presence
#define HJM_UPD_MICROS      0       // i64
#define HJM_HAS_ORIG        8       // u64 (1 if original_size present and non-null in JSONL)
#define HJM_RAW_UPD         16      // STR (16): raw updated_at string from JSONL
#define HJM_RAW_SEC         32      // i64
#define HJM_RAW_NS          40      // u32
#define HJM_HAS_RAW_UPD     48      // u64 (1 if raw updated_at parsed)
#define HJM_SIZE            64

// Private-recovery scratch struct (arena-allocated, 1920 bytes)
#define HPR_HOLD            0       // H_SIZE (128)
#define HPR_LOOK            128     // LOOK_SIZE (384)
#define HPR_STAT            512     // STAT_STRUCT (144)
#define HPR_NOW             656     // DATE (16)
#define HPR_RFC             672     // STR (16)
#define HPR_PAR             688     // STR (16) canon parent dir
#define HPR_BASE            704     // STR (16) db leaf name
#define HPR_CDB             720     // STR (16) canon db path
#define HPR_RUN_DIR         736     // STR (16)
#define HPR_BEFORE          752     // STR (16)
#define HPR_WRAP            768     // STR (16)
#define HPR_INNER           784     // STR (16)
#define HPR_ERR_FULL        800     // STR (16)
#define HPR_DB_J            816     // STR (16)
#define HPR_BP_J            832     // STR (16)
#define HPR_ERR_J           848     // STR (16)
#define HPR_COMP            864     // 9 * HPRC_SIZE (864 bytes -> 1728)
#define HPRC_PRESENT        0       // u64
#define HPRC_LEN            8       // u64
#define HPRC_MODE           16      // u64
#define HPRC_HEX            24      // 64 bytes lowercase hex sha256
#define HPRC_SIZE           96
#define HPR_SHA             1728    // 32 bytes raw sha256
#define HPR_MAP             1760    // STR (16)
#define HPR_PARTS           1776    // STR[3] (48)
#define HPR_JVALS           1824    // STR[2] (32)
#define HPR_KEYS            1856    // const char *[2] (16)
#define HPR_CTX             1872    // STR (16)
#define HPR_TMP             1888    // STR (16)
#define HPR_SIZE            1920

// Internal bit in db_iss.I_BITS (bit 31) tracking whether DB original_size was non-NULL
#define HL_IB_ORIG_SZ_BIT   31

// Schema validation context for hl_validate_old_schema_diag (168 bytes)
#define HVS_DB              0       // DB *
#define HVS_FREE_BM         8       // u8 *
#define HVS_ROOT_BM         16      // u8 *
#define HVS_NAMES           24      // HVEC of STR (24)
#define HVS_TABLES          48      // HVEC of HVT (24)
#define HVS_INDEXES         72      // HVEC of HVI (24)
#define HVS_IDX_NAMES       96      // HVEC of STR (24)
#define HVS_DIAG            120     // STR *diag_out (or 0)
#define HVS_DIAG_SET        128     // u64: 1 if *HVS_DIAG was populated
#define HVS_LARGEST_ROOT    136     // u64: header offset 52 (auto-vacuum)
#define HVS_ROOTS           144     // HVEC of HRO (24)
#define HVS_SIZE            168

// Root owner entry for HVS_ROOTS (40 bytes)
#define HRO_PG              0       // u64
#define HRO_KIND            8       // STR (16)
#define HRO_NAME            24      // STR (16)
#define HRO_SIZE            40

// Validated table entry (56 bytes)
#define HVT_NAME            0       // STR (16)
#define HVT_COLS            16      // HVEC of HC (24)
#define HVT_SLOTS           40      // u64: implicit autoindex slot count declared by CREATE TABLE
#define HVT_BOUND_MASK      48      // u64: bitmask of bound implicit autoindex slots (bit = ordinal - 1)
#define HVT_SIZE            56

// Validated index entry (64 bytes)
#define HVI_NAME            0       // STR (16)
#define HVI_TBL             16      // STR (16)
#define HVI_SQL             32      // STR (16)
#define HVI_HAS_SQL         48      // u64
#define HVI_ROOT            56      // i64
#define HVI_SIZE            64

// Result struct for hl_check_index_sql_diag (48 bytes)
#define HCD_DECL_IDX        0       // STR (16)
#define HCD_DECL_TBL        16      // STR (16)
#define HCD_BAD_COL         32      // STR (16)
#define HCD_SIZE            48

.macro HL_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro HL_PUT sym
    ADDR x0, \sym
    mov x1, #\sym\()_len
    bl SYM(out_bytes)
.endm

.macro HL_PUT_C ch
    mov w0, #\ch
    bl hl_out_ch
.endm

RODATA
hl_sqlite_magic:        .ascii "SQLite format 3\0"
hl_env_fast_off:        .asciz "BR_DISABLE_READ_ONLY_FAST_OPEN="
hl_env_tmpdir:          .asciz "TMPDIR="
hl_suf_wal:             .asciz "-wal"
hl_suf_shm:             .asciz "-shm"
hl_suf_journal:         .asciz "-journal"
hl_suf_gate:            .asciz "-fsqlite-ns-gate"
hl_suf_use:             .asciz "-fsqlite-ns-use"
hl_suf_cert:            .asciz "-wal-cert"
hl_suf_cert_head:       .asciz "-wal-cert-head"
hl_suf_mig:             .asciz ".fsqlite-migration-state"
hl_empty_str:           .asciz ""
hl_dir_rec:             .ascii SEP_S ".br_recovery\0"
hl_dir_sm:              .ascii SEP_S ".br_recovery" SEP_S "schema-migrations\0"
hl_suf_rec_before:      .ascii SEP_S "recovery-before\0"
hl_suf_rec_prep:        .ascii SEP_S "recovery-prepared.json\0"
hl_suf_rec_fail:        .ascii SEP_S "recovery-failed.json\0"
hl_dot:                 .asciz "."
hl_ec_schema_mismatch:  .asciz "SCHEMA_MISMATCH"
hl_ec_database:         .asciz "DATABASE_ERROR"
hl_ec_internal:         .asciz "INTERNAL_ERROR"
hl_ek_expected:         .asciz "expected"
hl_ek_found:            .asciz "found"
hl_ek_message:          .asciz "message"
hl_ek_wrapper_ctx:      .asciz "wrapper_context"
hl_s_19:                .ascii "19"
hl_hex_lo:              .ascii "0123456789abcdef"

TEXT_LIT hl_or_1,          "internal error: OpenRead failed: could not open storage cursor on root page "
TEXT_LIT hl_pr_db_pre,     "Database error: "
TEXT_LIT hl_pr_int_pre,    "Internal error: "
TEXT_LIT hl_pr_wrap,       "engine recovery failed at private-recovery; complete pre-state retained at "
TEXT_LIT hl_pr_col_db,     ": Database error: "
TEXT_LIT hl_pr_col_int,    ": Internal error: "
TEXT_LIT hl_pr_int_1,      "private engine recovery did not produce clean integrity ("
TEXT_LIT hl_pr_int_2,      "), and rebuilding every index on a private copy did not repair it, so the damage is not confined to indexes. The live database was not touched; run `br doctor` for diagnosis"
TEXT_LIT hl_ir_tbl,        "database disk image is malformed: table `"
TEXT_LIT hl_ir_idx,        "database disk image is malformed: index `"
TEXT_LIT hl_ir_mid,        "` root: page "
TEXT_LIT hl_ir_end,        " header invalid: invalid B-tree page type: 0x"
TEXT_LIT hl_pr_z_dash,     "Z-"
TEXT_LIT hl_pr_dash0,      "-0"
TEXT_LIT hl_rj_1,          "{\n  \"schema_version\": \"br.doctor.schema_migration.recovery.v1\",\n  \"database_path\": "
TEXT_LIT hl_rj_2,          ",\n  \"backup_path\": "
TEXT_LIT hl_rj_3,          ",\n  \"backup_scope\": \"complete-family\",\n  \"stage\": \"private-recovery\",\n  \"raw_before\": {\n    \"components\": [\n"
TEXT_LIT hl_rj_c1,         "      {\n        \"suffix\": \""
TEXT_LIT hl_rj_cp,         "\",\n        \"present\": true,\n        \"length\": "
TEXT_LIT hl_rj_cs,         ",\n        \"sha256\": \""
TEXT_LIT hl_rj_cm,         "\",\n        \"unix_mode\": "
TEXT_LIT hl_rj_ce,         "\n      }"
TEXT_LIT hl_rj_ca,         "\",\n        \"present\": false,\n        \"length\": null,\n        \"sha256\": null,\n        \"unix_mode\": null\n      }"
TEXT_LIT hl_rj_csep,       ",\n"
TEXT_LIT hl_rj_t1,         "\n    ]\n  },\n  \"raw_after\": null,\n  \"logical_after\": null,\n  \"error\": "
TEXT_LIT hl_rj_prep_end,   "null\n}\n"
TEXT_LIT hl_rj_fail_end,   ",\n  \"failure_kind\": \"fail-closed\"\n}\n"

TEXT_LIT hl_mk_pm_v1,      "sync_merge_pending_v1"
TEXT_LIT hl_mk_pm_v2,      "sync_merge_pending_v2"
TEXT_LIT hl_pm_k_both,     "sync_merge_pending_v1,sync_merge_pending_v2"
TEXT_LIT hl_pm_c_malf,     "malformed"
TEXT_LIT hl_pm_c_leg,      "legacy"
TEXT_LIT hl_pm_s_obj,      "{}"
TEXT_LIT hl_pm_d_both1,    "Found both legacy ("
TEXT_LIT hl_pm_d_both2,    ") and current ("
TEXT_LIT hl_pm_d_both3,    ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT hl_pm_d_dupl1,    "Found "
TEXT_LIT hl_pm_d_dupl2,    " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT hl_pm_d_dupc2,    " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT hl_pm_d_empl,     "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT hl_pm_d_leg,      "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
TEXT_LIT hl_pm_d_empc,     "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT hl_pm_d_obj,      "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"
TEXT_LIT hl_pm_d_leg0,     "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation"
TEXT_LIT hl_pm_f1,         "Refusing writable fast-open fallback because "
TEXT_LIT hl_pm_f2,         "; run `br sync --merge` to resume and verify artifact reconciliation first"
TEXT_LIT hl_pm_j1,         "{\"level\":\"warning\",\"code\":\"sync_merge_pending\",\"message\":\"Read-only command is proceeding with auto-import and auto-flush disabled because a sync merge is pending\",\"pending_sync_merge\":{\"condition\":"
TEXT_LIT hl_pm_j2,         ",\"metadata_key\":"
TEXT_LIT hl_pm_j3,         ",\"diagnostic\":"
TEXT_LIT hl_pm_j4,         "},\"remediation\":\"Run `br sync --merge` before any tracker mutation.\"}\n"
TEXT_LIT hl_pm_t1,         "warning: pending sync merge is "
TEXT_LIT hl_pm_t2,         " (phase=unknown, receipt=unvalidated): "
TEXT_LIT hl_pm_t3,         ". Read-only command will proceed with automatic sync disabled; run `br sync --merge` before mutating.\n"
TEXT_LIT hl_pmu_chg,       "Sync conflict: database changed before its no-follow schema-preflight handle could be opened: "
TEXT_LIT hl_pmu_ps,        "Database error: database disk image is malformed: invalid database header: invalid page size encoding: "
TEXT_LIT hl_pmu_enc,       "Database error: database disk image is malformed: invalid database header: invalid text encoding: "

// Exact br 0.7.6 error & warning strings (verbatim from beads_rust v0.7.6)
TEXT_LIT hl_no_upg_ctx,    "this command does not upgrade the tracker database; run `br doctor migrate-schema heal` (backs up the database, then migrates or rebuilds it from issues.jsonl, keeping database-only issues), or review `br doctor migrate-schema plan` first"
TEXT_LIT hl_sm_mid,        ": Schema version mismatch: expected 19, found "
TEXT_LIT hl_ns_1,          "cannot heal the schema-"
TEXT_LIT hl_ns_2,          " database: there is no issues.jsonl to rebuild from and no reviewed migration exists for schema "
TEXT_LIT hl_ns_21,         " database: there is no issues.jsonl to rebuild from and the reviewed migration did not complete ("
TEXT_LIT hl_ns_22,         ")"
TEXT_LIT hl_ns_3,          ". Export it with the br release that wrote it (`br sync --flush-only`), then rerun `br doctor migrate-schema heal`"
TEXT_LIT hl_obs_1,         "warning: the tracker database is on schema "
TEXT_LIT hl_obs_2,         " and explicitly read-only invocations never upgrade it; any ordinary br command upgrades it automatically when nothing exists only in the database, or run `br doctor migrate-schema heal`: Schema version mismatch: expected 19, found "
TEXT_LIT hl_obs_3,         ". This read-only command reads issues.jsonl directly instead (as with --no-db).\n"

TEXT_LIT hl_pmu_t1,        "warning: could not prove that no sync merge is pending ("
TEXT_LIT hl_pmu_t2,        "). Read-only command will proceed with automatic sync disabled; do not mutate until `br doctor` succeeds.\n"
TEXT_LIT hl_pmu_j1,        "{\"level\":\"warning\",\"code\":\"sync_merge_pending_unknown\",\"message\":\"Read-only command is proceeding with automatic sync disabled because pending merge state could not be inspected\",\"inspection_error\":"
TEXT_LIT hl_pmu_j2,        ",\"remediation\":\"Run `br doctor --json` and restore read-only database-family access before mutating.\"}\n"
TEXT_LIT hl_pmu_sch1,      "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT hl_pmu_sch2,      "' does not have the current supported schema"
TEXT_LIT hl_pmu_ns1,       "Sync conflict: Pending sync-merge state is unknown because an fsqlite namespace sidecar beside database '"
TEXT_LIT hl_pmu_ns2,       "' is group/other accessible; the repair to owner-only (0600) runs once the database-family authority is held"

TEXT_LIT hl_ref_pre,       "automatic schema upgrade refused because "
TEXT_LIT hl_ref_iss,       " issue(s) exist only in the database: "
TEXT_LIT hl_ref_orp1,      "the database holds relation rows without an owning issue ("
TEXT_LIT hl_ref_orp2,      "), which a rebuild from issues.jsonl cannot carry"
TEXT_LIT hl_ref_noiss,     "the database has no recognizable beads `issues` table, so its contents cannot be compared with the JSONL"
TEXT_LIT hl_ref_nojl1,     "there is no issues.jsonl to compare the database's "
TEXT_LIT hl_ref_nojl2,     " issue(s) against"
TEXT_LIT hl_ref_run,       ". Run `br doctor migrate-schema heal`: it "
TEXT_LIT hl_ref_what_mig,  "migrates the database in place without dropping any row, keeping a recovery bundle and printing an undo command"
TEXT_LIT hl_ref_what_unr,  "refuses a JSONL rebuild that cannot restore unreadable issues; repair those original payloads first, or use `br doctor migrate-schema heal --discard-db-only` to keep unreadable payloads and orphan relations only in the retained backup. "
TEXT_LIT hl_ref_what_orp,  "refuses a JSONL rebuild that would drop those relation rows; `br doctor migrate-schema heal --discard-db-only` is the explicit choice to rebuild and keep them only in the retained .beads/.br_recovery backup. "
TEXT_LIT hl_ref_what_reb,  "rebuilds the database from issues.jsonl, re-adds the database-only issues as unflushed changes (exported by the next flush), and keeps the old database in .beads/.br_recovery"
TEXT_LIT hl_ref_rest_none, "No recoverable database-only issues were found to re-add"
TEXT_LIT hl_ref_rest_1,    " recoverable database-only issue(s) ("
TEXT_LIT hl_ref_rest_2,    ") will still be re-added as unflushed changes, including with --discard-db-only"
TEXT_LIT hl_ref_tail,      ". `br doctor migrate-schema heal --dry-run` shows the audit without changing anything"
TEXT_LIT hl_ref_and_more,  "and "
TEXT_LIT hl_ref_more,      " more"
TEXT_LIT hl_ref_c_and_m,   ", and "
TEXT_LIT hl_warn_pfx,      "warning: "
TEXT_LIT hl_warn_ro_tail,  ". This read-only command reads issues.jsonl directly instead (as with --no-db).\n"
TEXT_LIT hl_semi_sp,       "; "
TEXT_LIT hl_comma_sp,      ", "
TEXT_LIT hl_sp_lparen,     " ("
TEXT_LIT hl_rparen,        ")"

TEXT_LIT hl_rsn_absent,    "absent from JSONL"
TEXT_LIT hl_rsn_unflushed, "unflushed edit"
TEXT_LIT hl_rsn_newer,     "newer than JSONL"
TEXT_LIT hl_rsn_unreadable,"unreadable row"

TEXT_LIT hl_orp_lbl,       " labels row(s)"
TEXT_LIT hl_orp_dep,       " dependencies row(s)"
TEXT_LIT hl_orp_cmt,       " comments row(s)"

TEXT_LIT hl_cfg_pre,       "Configuration error: "
TEXT_LIT hl_leg_pre,       "legacy "
TEXT_LIT hl_leg_nonemp,    " must be nonempty text; refusing a lossy schema heal"
TEXT_LIT hl_leg_nojson,    " cannot be represented in JSON; refusing a lossy schema heal"
TEXT_LIT hl_leg_dup_id,    "duplicate legacy issue ids cannot be preserved by schema healing"
TEXT_LIT hl_err_inv_json,  "Error: Configuration error: Invalid JSON at "
TEXT_LIT hl_err_inv_js_j,  "\"message\": \"Configuration error: Invalid JSON at "
TEXT_LIT hl_unp_jl_pre,    "issues.jsonl could not be parsed (Configuration error: "
TEXT_LIT hl_unp_jl_end,    ")"
TEXT_LIT hl_unp_jl_line,   "line "
TEXT_LIT hl_unp_jl_emp,    ": empty issue id cannot certify a schema-heal source)"
TEXT_LIT hl_unp_jl_dup,    ": duplicate issue id cannot certify a schema-heal source)"
TEXT_LIT hl_kw_create,     "CREATE"
TEXT_LIT hl_kw_table,      "TABLE"
TEXT_LIT hl_kw_index,      "INDEX"
TEXT_LIT hl_kw_if,         "IF"
TEXT_LIT hl_kw_not,        "NOT"
TEXT_LIT hl_kw_exists,     "EXISTS"
TEXT_LIT hl_kw_on,         "ON"
TEXT_LIT hl_kw_collate,    "COLLATE"
TEXT_LIT hl_kw_asc,        "ASC"
TEXT_LIT hl_kw_desc,       "DESC"
TEXT_LIT hl_kw_where,      "WHERE"
TEXT_LIT hl_kw_key,        "KEY"
TEXT_LIT hl_kw_integer,    "INTEGER"
TEXT_LIT hl_kw_without,    "WITHOUT"
TEXT_LIT hl_t_view,        "view"

// Exact fsqlite-core-0.4.10 schema-reload & page-parse diagnostic fragments
TEXT_LIT hl_dg_pfx,        "database disk image is malformed: "
TEXT_LIT hl_dg_db_pfx,     "Database error: "
TEXT_LIT hl_dg_sc_open,    "Refusing storage open because pending sync-merge state could not be inspected under database-family authority: Database error: "
TEXT_LIT hl_dg_sc_nodb,    "Refusing no-DB mutation because pending sync-merge state could not be inspected under database-family authority: Database error: "
TEXT_LIT hl_dg_unopen1,    "unable to open database file: '"
TEXT_LIT hl_dg_unopen2,    "'"
TEXT_LIT hl_dg_busy_wal,   "database is busy (recovery in progress). The WAL index (.beads/beads.db-shm) must be rebuilt before br can read the database. Run `br doctor migrate-schema recover`: it rebuilds the index, keeps the pre-recovery files under .beads/.br_recovery, and does not change issue data. If another br process is recovering the database right now, retry after it finishes."
TEXT_LIT hl_dg_snap1,      "database is busy (snapshot conflict on pages: page "
TEXT_LIT hl_dg_snap2,      " > snapshot db_size "
TEXT_LIT hl_dg_snap3,      " (latest: "
TEXT_LIT hl_dg_snap4,      "))"
TEXT_LIT hl_newer1,        "Database schema version "
TEXT_LIT hl_newer2,        " is newer than this br binary supports (19); refusing to modify or downgrade it"
TEXT_LIT hl_dg_sr1,        "short read fetching committed page 1: got "
TEXT_LIT hl_dg_srn,        "short read fetching page "
TEXT_LIT hl_dg_got,        ": got "
TEXT_LIT hl_dg_of,         " of "
TEXT_LIT hl_dg_bt1,        "failed to parse B-tree page "
TEXT_LIT hl_dg_bt2,        " at header offset "
TEXT_LIT hl_dg_bt3,        ": database disk image is malformed: invalid B-tree page type flag: 0x"
TEXT_LIT hl_dg_row1,       "sqlite_master row "
TEXT_LIT hl_dg_row2,       " payload is not a valid SQLite record"
TEXT_LIT hl_dg_ent1,       "sqlite_master entry `"
TEXT_LIT hl_dg_unsup,      "` has unsupported type `"
TEXT_LIT hl_dg_invr,       "` has invalid rootpage "
TEXT_LIT hl_dg_tbl1,       "sqlite_master table `"
TEXT_LIT hl_dg_mism,       "` has mismatched tbl_name `"
TEXT_LIT hl_dg_sh1,        "sqlite_master rootpage 1 is shared by sqlite_master and "
TEXT_LIT hl_dg_sm,         "sqlite_master "
TEXT_LIT hl_dg_hasr,       "` has rootpage "
TEXT_LIT hl_dg_excd,       ", which exceeds the visible database page count "
TEXT_LIT hl_dg_shn1,       "sqlite_master rootpage "
TEXT_LIT hl_dg_shn2,       " is shared by "
TEXT_LIT hl_dg_and,        "` and "
TEXT_LIT hl_dg_dupi,       "sqlite_master contains duplicate index entries for `"
TEXT_LIT hl_dg_andq,       "` and `"
TEXT_LIT hl_dg_idx1,       "index `"
TEXT_LIT hl_dg_misst,      "` refers to missing ordinary table `"
TEXT_LIT hl_dg_imp1,       "implicit index `"
TEXT_LIT hl_dg_imp2,       "` selects nonexistent declaration slot "
TEXT_LIT hl_dg_imp3,       "` does not have a canonical autoindex name for table `"
TEXT_LIT hl_dg_ontbl,      " on table `"
TEXT_LIT hl_dg_exp1,       "explicit index `"
TEXT_LIT hl_dg_exp2,       "` collides with logical implicit index `"
TEXT_LIT hl_dg_parse,      "could not parse CREATE INDEX SQL for `"
TEXT_LIT hl_dg_decl1,      "CREATE INDEX SQL for `"
TEXT_LIT hl_dg_decl2,      "` declares index `"
TEXT_LIT hl_dg_decl3,      "` on table `"
TEXT_LIT hl_dg_decl4,      "` instead of `"
TEXT_LIT hl_dg_mslot1,     "sqlite_master is missing implicit autoindex slot "
TEXT_LIT hl_dg_mslot2,     " for table `"
TEXT_LIT hl_dg_invx1,      "invalid explicit index `"
TEXT_LIT hl_dg_invx2,      "` during schema reload: column "
TEXT_LIT hl_dg_invx3,      " not found in table "
TEXT_LIT hl_dg_spq,        " `"
TEXT_LIT hl_dg_bq,         "`"
// Exact 58 reserved SQL keywords from fsqlite-parser-0.4.10::starts_post_dot_identifier (length-prefixed, NUL-terminated)
hl_res_kw_tbl:
    .byte 3
    .ascii "ADD"
    .byte 3
    .ascii "ALL"
    .byte 5
    .ascii "ALTER"
    .byte 3
    .ascii "AND"
    .byte 2
    .ascii "AS"
    .byte 13
    .ascii "AUTOINCREMENT"
    .byte 7
    .ascii "BETWEEN"
    .byte 4
    .ascii "CASE"
    .byte 5
    .ascii "CHECK"
    .byte 7
    .ascii "COLLATE"
    .byte 6
    .ascii "COMMIT"
    .byte 10
    .ascii "CONSTRAINT"
    .byte 6
    .ascii "CREATE"
    .byte 7
    .ascii "DEFAULT"
    .byte 10
    .ascii "DEFERRABLE"
    .byte 6
    .ascii "DELETE"
    .byte 8
    .ascii "DISTINCT"
    .byte 4
    .ascii "DROP"
    .byte 4
    .ascii "ELSE"
    .byte 6
    .ascii "ESCAPE"
    .byte 6
    .ascii "EXCEPT"
    .byte 6
    .ascii "EXISTS"
    .byte 7
    .ascii "FOREIGN"
    .byte 4
    .ascii "FROM"
    .byte 5
    .ascii "GROUP"
    .byte 6
    .ascii "HAVING"
    .byte 2
    .ascii "IN"
    .byte 5
    .ascii "INDEX"
    .byte 6
    .ascii "INSERT"
    .byte 9
    .ascii "INTERSECT"
    .byte 4
    .ascii "INTO"
    .byte 2
    .ascii "IS"
    .byte 6
    .ascii "ISNULL"
    .byte 4
    .ascii "JOIN"
    .byte 5
    .ascii "LIMIT"
    .byte 3
    .ascii "NOT"
    .byte 7
    .ascii "NOTHING"
    .byte 7
    .ascii "NOTNULL"
    .byte 4
    .ascii "NULL"
    .byte 2
    .ascii "ON"
    .byte 2
    .ascii "OR"
    .byte 5
    .ascii "ORDER"
    .byte 7
    .ascii "PRIMARY"
    .byte 10
    .ascii "REFERENCES"
    .byte 9
    .ascii "RETURNING"
    .byte 6
    .ascii "SELECT"
    .byte 3
    .ascii "SET"
    .byte 5
    .ascii "TABLE"
    .byte 4
    .ascii "THEN"
    .byte 2
    .ascii "TO"
    .byte 11
    .ascii "TRANSACTION"
    .byte 5
    .ascii "UNION"
    .byte 6
    .ascii "UNIQUE"
    .byte 6
    .ascii "UPDATE"
    .byte 5
    .ascii "USING"
    .byte 6
    .ascii "VALUES"
    .byte 4
    .ascii "WHEN"
    .byte 5
    .ascii "WHERE"
    .byte 0
// Column-constraint keywords terminating a column's optional type name (fsqlite-parser-0.4.10)
hl_col_con_kw_tbl:
    .byte 10
    .ascii "CONSTRAINT"
    .byte 7
    .ascii "PRIMARY"
    .byte 3
    .ascii "NOT"
    .byte 4
    .ascii "NULL"
    .byte 6
    .ascii "UNIQUE"
    .byte 5
    .ascii "CHECK"
    .byte 7
    .ascii "DEFAULT"
    .byte 7
    .ascii "COLLATE"
    .byte 10
    .ascii "REFERENCES"
    .byte 9
    .ascii "GENERATED"
    .byte 2
    .ascii "AS"
    .byte 0
TEXT_LIT hl_k_updated_at,  "updated_at"
TEXT_LIT hl_k_orig_size,   "original_size"
TEXT_LIT hl_k_null,        "null"
TEXT_LIT hl_reb_1,         "br: tracker database was on schema "
TEXT_LIT hl_reb_2,         " (this br uses 19); rebuilt it from the JSONL \342\200\224 backup at "
TEXT_LIT hl_reb_3,         SEP_S ".br_recovery\n"
TEXT_LIT hl_mig_2,         " (this br uses 19); migrated it in place \342\200\224 backup at "
TEXT_LIT hl_mig_3,         "\n"

// Table & column names
TEXT_LIT hl_t_table,       "table"
TEXT_LIT hl_t_index,       "index"
TEXT_LIT hl_t_trigger,     "trigger"
TEXT_LIT hl_t_issues,      "issues"
TEXT_LIT hl_t_labels,      "labels"
TEXT_LIT hl_t_deps,        "dependencies"
TEXT_LIT hl_t_comments,    "comments"
TEXT_LIT hl_t_dirty,       "dirty_issues"
TEXT_LIT hl_t_exph,        "export_hashes"
TEXT_LIT hl_s_auto_pfx,    "sqlite_autoindex_"
TEXT_LIT hl_s_pk2,         "PRIMARY KEY (issue_id, depends_on_id)"
TEXT_LIT hl_s_pk3,         "PRIMARY KEY (issue_id, depends_on_id, type)"
TEXT_LIT hl_s_tombstone,   "tombstone"
TEXT_LIT hl_s_dot,         "."
TEXT_LIT hl_s_empty_obj,   "{}"
TEXT_LIT hl_s_true,        "true"
TEXT_LIT hl_s_false,       "false"
TEXT_LIT hl_s_yes,         "yes"
TEXT_LIT hl_s_task,        "task"
TEXT_LIT hl_s_blocks,      "blocks"

// Column names
TEXT_LIT hl_c_id,                  "id"
TEXT_LIT hl_c_title,               "title"
TEXT_LIT hl_c_description,         "description"
TEXT_LIT hl_c_design,              "design"
TEXT_LIT hl_c_acceptance_criteria, "acceptance_criteria"
TEXT_LIT hl_c_prerequisites,       "prerequisites"
TEXT_LIT hl_c_notes,               "notes"
TEXT_LIT hl_c_status,              "status"
TEXT_LIT hl_c_priority,            "priority"
TEXT_LIT hl_c_issue_type,          "issue_type"
TEXT_LIT hl_c_assignee,            "assignee"
TEXT_LIT hl_c_owner,               "owner"
TEXT_LIT hl_c_estimated_minutes,   "estimated_minutes"
TEXT_LIT hl_c_created_at,          "created_at"
TEXT_LIT hl_c_created_by,          "created_by"
TEXT_LIT hl_c_updated_at,          "updated_at"
TEXT_LIT hl_c_closed_at,           "closed_at"
TEXT_LIT hl_c_close_reason,        "close_reason"
TEXT_LIT hl_c_closed_by_session,   "closed_by_session"
TEXT_LIT hl_c_due_at,              "due_at"
TEXT_LIT hl_c_defer_until,         "defer_until"
TEXT_LIT hl_c_external_ref,        "external_ref"
TEXT_LIT hl_c_source_system,       "source_system"
TEXT_LIT hl_c_source_repo,         "source_repo"
TEXT_LIT hl_c_source_repo_path,    "source_repo_path"
TEXT_LIT hl_c_agent_context,       "agent_context"
TEXT_LIT hl_c_deleted_at,          "deleted_at"
TEXT_LIT hl_c_deleted_by,          "deleted_by"
TEXT_LIT hl_c_delete_reason,       "delete_reason"
TEXT_LIT hl_c_original_type,       "original_type"
TEXT_LIT hl_c_compaction_level,    "compaction_level"
TEXT_LIT hl_c_compacted_at,        "compacted_at"
TEXT_LIT hl_c_compacted_at_commit, "compacted_at_commit"
TEXT_LIT hl_c_original_size,       "original_size"
TEXT_LIT hl_c_sender,              "sender"
TEXT_LIT hl_c_ephemeral,           "ephemeral"
TEXT_LIT hl_c_pinned,              "pinned"
TEXT_LIT hl_c_is_template,         "is_template"
TEXT_LIT hl_c_bypassed_policy,     "bypassed_policy"
TEXT_LIT hl_c_bypass_reason,       "bypass_reason"
TEXT_LIT hl_c_issue_id,            "issue_id"
TEXT_LIT hl_c_label,               "label"
TEXT_LIT hl_c_depends_on_id,       "depends_on_id"
TEXT_LIT hl_c_type,                "type"
TEXT_LIT hl_c_metadata,            "metadata"
TEXT_LIT hl_c_thread_id,           "thread_id"
TEXT_LIT hl_c_author,              "author"
TEXT_LIT hl_c_text,                "text"
TEXT_LIT hl_c_body,                "body"

TEXT

// ============================================================================
// SECTION 1: Small Utilities
// ============================================================================

// hl_out_ch(w0 = byte): appends 1 byte to g_ctx out buffer
.p2align 2
hl_out_ch:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w0, [sp, #16]
    add x0, sp, #16
    mov x1, #1
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #32
    ret

// hl_memcpy(dst, src, n) -> dst + n
.p2align 2
hl_memcpy:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// hl_memzero(dst, n)
.p2align 2
hl_memzero:
    cbz x1, 2f
1:  strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 1b
2:  ret

// hl_c_len(const char *s) -> len
.p2align 2
hl_c_len:
    mov x1, x0
1:  ldrb w9, [x0], #1
    cbnz w9, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// hl_str_eq(p1, n1, p2, n2) -> 1 if equal, else 0
.p2align 2
hl_str_eq:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
1:  ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    cmp w9, w10
    b.ne 9f
    subs x1, x1, #1
    b.ne 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// hl_str_eq_ci(p1, n1, p2, n2) -> 1 if ASCII case-insensitive equal, else 0
.p2align 2
hl_str_eq_ci:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
1:  ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    sub w11, w9, #'A'
    cmp w11, #26
    b.hs 2f
    add w9, w9, #32
2:  sub w11, w10, #'A'
    cmp w11, #26
    b.hs 3f
    add w10, w10, #32
3:  cmp w9, w10
    b.ne 9f
    subs x1, x1, #1
    b.ne 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// hl_str_contains(hay_p, hay_n, ned_p, ned_n) -> 1 if hay contains ned, else 0
.p2align 2
hl_str_contains:
    cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    sub x9, x1, x3
    mov x10, #0
1:  cmp x10, x9
    b.hi 9f
    mov x11, #0
2:  cmp x11, x3
    b.hs 8f
    add x12, x10, x11
    ldrb w13, [x0, x12]
    ldrb w14, [x2, x11]
    cmp w13, w14
    b.ne 3f
    add x11, x11, #1
    b 2b
3:  add x10, x10, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// hl_str_starts(p, n, pfx_p, pfx_n) -> 1 if p starts with pfx
.p2align 2
hl_str_starts:
    cmp x1, x3
    b.lo 9f
    mov x1, x3
    b hl_str_eq
9:  mov x0, #0
    ret

// hl_str_dup(p, n, STR *out): arena-allocates n+1 bytes (NUL-terminated)
.p2align 2
hl_str_dup:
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
    mov x1, x19
    mov x2, x20
    bl hl_memcpy
    strb wzr, [x0]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_trim_ascii(p, n, STR *out): trims ASCII whitespace (\t \n \v \f \r ' ')
.p2align 2
hl_trim_ascii:
    mov x9, x0
    add x10, x0, x1
1:  cmp x9, x10
    b.hs 3f
    ldrb w11, [x9]
    cmp w11, #' '
    b.eq 11f
    sub w12, w11, #9
    cmp w12, #5
    b.hs 2f
11: add x9, x9, #1
    b 1b
2:  cmp x10, x9
    b.ls 3f
    ldrb w11, [x10, #-1]
    cmp w11, #' '
    b.eq 21f
    sub w12, w11, #9
    cmp w12, #5
    b.hs 3f
21: sub x10, x10, #1
    b 2b
3:  sub x11, x10, x9
    stp x9, x11, [x2]
    ret

// hl_is_blank_utf8(p, n) -> 1 if trimmed (ASCII/Unicode whitespace via skip_white) is empty, else 0
.p2align 2
hl_is_blank_utf8:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    add x19, x0, x1
    mov x1, x19
    bl SYM(skip_white)
    cmp x0, x19
    cset x0, hs
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_vec_push(HVEC *v, uint64_t elem_sz) -> ptr to zeroed new slot
.p2align 2
hl_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // v
    mov x20, x1                     // elem_sz
    ldr x21, [x19, #HV_N]
    ldr x22, [x19, #HV_CAP]
    cmp x21, x22
    b.lo 2f
    lsl x23, x22, #1
    cmp x23, #8
    mov x9, #8
    csel x23, x9, x23, lo
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x19, #HV_P]
    cbz x1, 1f
    mul x2, x21, x20
    bl hl_memcpy
1:  str x24, [x19, #HV_P]
    str x23, [x19, #HV_CAP]
2:  ldr x9, [x19, #HV_P]
    madd x0, x21, x20, x9
    add x21, x21, #1
    str x21, [x19, #HV_N]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_parse_i64(p, n, int64_t *out) -> 1 ok, 0 invalid (strict optional sign + digits, no overflow)
.p2align 2
hl_parse_i64:
    cbz x1, 9f
    mov x9, #0                      // neg
    mov x10, #0                     // idx
    ldrb w11, [x0]
    cmp w11, #'-'
    b.ne 1f
    mov x9, #1
    mov x10, #1
    b 2f
1:  cmp w11, #'+'
    b.ne 2f
    mov x10, #1
2:  cmp x10, x1
    b.hs 9f
    mov x12, #0                     // accum u64
    mov x13, #10
    mov x14, #0x7fffffffffffffff
    add x15, x14, x9                // max mag: INT64_MAX if + else INT64_MAX+1
3:  cmp x10, x1
    b.hs 4f
    ldrb w11, [x0, x10]
    sub w11, w11, #'0'
    cmp w11, #10
    b.hs 9f
    udiv x16, x15, x13
    cmp x12, x16
    b.hi 9f
    mul x12, x12, x13
    uxtw x11, w11
    sub x16, x15, x12
    cmp x11, x16
    b.hi 9f
    add x12, x12, x11
    add x10, x10, #1
    b 3b
4:  cbz x9, 5f
    neg x12, x12
5:  str x12, [x2]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// hl_wal_checksum(x0=data, x1=len, w2=big, w3=s0, w4=s1) -> w0=s0, w1=s1
.p2align 2
hl_wal_checksum:
    and x1, x1, #~7
    b SYM(wal_checksum)

// hl_open_reg(x0=path, w1=flags, x2=u16 *mode_out, x3=u32 *gid_out, x4=u64 *size_out) -> fd or -errno
.p2align 2
hl_open_reg:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x2                     // mode_out
    mov x20, x3                     // gid_out
    mov x21, x4                     // size_out
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x22, x0
    add x1, sp, #64
    bl SYM(sys_fstat)
    cbnz x0, 8f
    add x9, sp, #64
    HL_LOAD_MODE w10, x9
    and w11, w10, #HL_S_IFMT
    cmp w11, #HL_S_IFREG
    b.ne 7f
    cbz x19, 1f
    strh w10, [x19]
1:  cbz x20, 2f
    ldr w11, [x9, #STAT_GID_OFF]
    str w11, [x20]
2:  cbz x21, 3f
    ldr x11, [x9, #STAT_SIZE_OFF]
    str x11, [x21]
3:  mov x0, x22
    b 9f
7:  mov x23, #-22                   // -EINVAL (not regular)
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x23
    b 9f
8:  mov x23, x0
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x23
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// hl_ns_is_loose(w0=side_mode, w1=side_gid, w2=db_mode, w3=db_gid) -> 1 if loose, else 0
// Exact match for db.S:33-34 / setup.S:6192-6204 / sqlite.rs::namespace_sidecar_mode_is_admitted
.p2align 2
hl_ns_is_loose:
    and w0, w0, #077
    cbz w0, 8f
    and w9, w2, #077
    cmp w1, w3
    b.eq 1f
    lsr w10, w2, #3
    and w10, w10, w2
    and w10, w10, #7
    orr w9, w10, w10, lsl #3
1:  bics wzr, w0, w9
    cset x0, ne
    ret
8:  mov x0, #0
    ret

// ============================================================================
// SECTION 2: Command Classification (exact match to beads_rust src/main.rs)
// ============================================================================

// hl_fast_open_disabled() -> 1 if BR_DISABLE_READ_ONLY_FAST_OPEN is truthy, else 0
.p2align 2
hl_fast_open_disabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(part_is_abroad)
    cbnz x0, 7f
    ADDR x0, hl_env_fast_off
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    bl hl_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #32
    bl hl_trim_ascii
    ldp x0, x1, [sp, #32]
    cbz x1, 8f
    cmp x1, #1
    b.ne 1f
    ldrb w9, [x0]
    cmp w9, #'1'
    b.eq 7f
    b 8f
1:  ADDR x2, hl_s_true
    mov x3, #4
    bl hl_str_eq_ci
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    ADDR x2, hl_s_yes
    mov x3, #3
    bl hl_str_eq_ci
    cbnz x0, 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_classify_cmd(x0=HL_CTX *hl): populates HL_CMD_ID and HL_CF
.p2align 2
hl_classify_cmd:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: LINE (32 bytes)
    mov x19, x0
    bl SYM(line_cmd_id)
    str x0, [x19, #HL_CMD_ID]
    mov x20, x0                     // cmd_id
    tbnz x20, #63, .Lhcc_ign

    // Doctor, Init, Version, Help, Schema, Capabilities, Completions, Agents, Upgrade, VcsStatus -> IGNORED
    cmp x20, #CMD_DOCTOR
    b.eq .Lhcc_ign
    cmp x20, #CMD_DOCTOR_CAPABILITIES
    b.lo 1f
    cmp x20, #CMD_DOCTOR_EXPLAIN
    b.ls .Lhcc_ign
1:  cmp x20, #CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER
    b.lo 2f
    cmp x20, #CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    b.ls .Lhcc_ign
2:  mov x21, #(HCF_NODB_WRITE | HCF_STORAGE_CMD)
    cmp x20, #CMD_INIT
    b.eq .Lhcc_store
    cmp x20, #CMD_VERSION
    b.eq .Lhcc_ign
    cmp x20, #CMD_SCHEMA
    b.eq .Lhcc_ign
    cmp x20, #CMD_CAPABILITIES
    b.eq .Lhcc_ign
    cmp x20, #CMD_COMPLETIONS
    b.eq .Lhcc_ign
    cmp x20, #CMD_AGENTS
    b.eq .Lhcc_agents
    cmp x20, #CMD_UPGRADE
    b.eq .Lhcc_ign
    cmp x20, #CMD_VCS_STATUS
    b.eq .Lhcc_ign
    cmp x20, #CMD_ROBOT_DOCS
    b.eq .Lhcc_ign
    cmp x20, #CMD_ROBOT_DOCS_GUIDE
    b.eq .Lhcc_ign
    cmp x20, #CMD_CONFIG_PATH
    b.eq .Lhcc_ign
    cmp x20, #CMD_CONFIG_EDIT
    b.eq .Lhcc_ign
    cmp x20, #CMD_CONFIG_SCHEMA
    b.eq .Lhcc_ign
    cmp x20, #CMD_HISTORY_LIST
    b.eq .Lhcc_ign
    cmp x20, #CMD_HISTORY_DIFF
    b.eq .Lhcc_ign
    cmp x20, #CMD_HELP
    b.hs .Lhcc_ign

    // Special case: CMD_SYNC! Inspect sync mode flags cleanly via line_command(CMD_SYNC, &line)
    // Preserve g_ctx[CTX_FLAGS] across line_command() so F_TOON cleared by import.S/merge.S and F_NO_DB from config are NOT clobbered!
    cmp x20, #CMD_SYNC
    b.ne .Lhcc_nonsync
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    mov x0, #CMD_SYNC
    add x1, sp, #48
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_FLAGS]
    cbnz x0, .Lhcc_ign
    // --witness, --reconcile-additive, --migrate-source-repo-path: br doesn't open the storage for them -> IGNORED
    add x0, sp, #48
    mov w1, #OPT_WITNESS
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign
    add x0, sp, #48
    mov w1, #OPT_RECONCILE_ADDITIVE
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign
    add x0, sp, #48
    mov w1, #OPT_MIGRATE_SOURCE_REPO_PATH
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign

    // --merge and --reconcile: which wait for merge.S with everything but an older schema
    add x0, sp, #48
    mov w1, #OPT_MERGE
    bl SYM(line_flag)
    str x0, [sp, #80]
    add x0, sp, #48
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    ldr x9, [sp, #80]
    add x9, x9, x0
    cbz x9, 05f
    cmp x9, #1
    b.ne .Lhcc_ign
    str x0, [sp, #88]
    add x0, sp, #48
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign
    add x0, sp, #48
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign
    add x0, sp, #48
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    cbnz x0, .Lhcc_ign
    ldr x9, [sp, #88]
    cbz x9, 03f
    add x0, sp, #48
    mov w1, #OPT_DRY_RUN            // it only looks
    bl SYM(line_flag)
    cbz x0, 04f
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, .Lhcc_ign
    mov x21, #(HCF_STORAGE_CMD | HCF_OLD_ONLY | HCF_LOOKS)
    b .Lhcc_store
03: mov x21, #(HCF_STORAGE_CMD | HCF_OLD_ONLY | HCF_MERGES)
    b 045f
04: mov x21, #(HCF_STORAGE_CMD | HCF_OLD_ONLY)
045: ldr x9, [x19, #HL_NO_DB]
    cbz x9, .Lhcc_store
    orr x21, x21, #HCF_NODB_WRITE
    b .Lhcc_store
05:
    // Count --status, --flush-only, --import-only (must be exactly one mode!)
    mov x21, #0                     // cf
    add x0, sp, #48
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    mov x22, x0                     // has_status
    add x0, sp, #48
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    str x0, [sp, #80]               // has_flush
    add x0, sp, #48
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    str x0, [sp, #88]               // has_import
    ldr x9, [sp, #80]
    add x10, x22, x9
    add x10, x10, x0
    cmp x10, #1
    b.ne .Lhcc_ign                  // 0 modes or conflicting modes -> sync validation handles it!

    cbz x22, 10f
    // sync --status: RO_FAST | OBSERVATIONAL | STORAGE_CMD
    mov x21, #(HCF_RO_FAST | HCF_OBSERVATIONAL | HCF_STORAGE_CMD)
    b .Lhcc_store
10: ldr x9, [sp, #80]
    cbz x9, 11f
    // sync --flush-only: NODB_WRITE | STORAGE_CMD
    mov x21, #(HCF_NODB_WRITE | HCF_STORAGE_CMD)
    b .Lhcc_store
11: // sync --import-only: NODB_WRITE (for --no-db pending-merge gate!); if !no-db, all but an older schema is import.S's, but for a file that isn't there
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, 12f
    ldr x9, [x19, #HL_SU]
    ldr w9, [x9, #SU_HAS_JSONL]
    cbz w9, 12f
    mov x21, #(HCF_STORAGE_CMD | HCF_OLD_ONLY)
    b .Lhcc_store
12: mov x21, #(HCF_NODB_WRITE | HCF_STORAGE_CMD)
    b .Lhcc_store

.Lhcc_agents:                       // --add, --remove and --update lock the tracker, and never heal it: as a write with --no-db
    mov x9, #1
    str x9, [x19, #HL_NO_DB]
    mov x21, #(HCF_NODB_WRITE | HCF_STORAGE_CMD | HCF_OLD_ONLY)
    b .Lhcc_store

.Lhcc_nonsync:
    mov x21, #HCF_STORAGE_CMD

    // Check supports_read_only_fast_open(cmd)
    cmp x20, #CMD_LIST
    b.eq .Lhcc_ro
    cmp x20, #CMD_SHOW
    b.eq .Lhcc_ro
    cmp x20, #CMD_SEARCH
    b.eq .Lhcc_ro
    cmp x20, #CMD_READY
    b.eq .Lhcc_ro
    cmp x20, #CMD_BLOCKED
    b.eq .Lhcc_ro
    cmp x20, #CMD_COUNT
    b.eq .Lhcc_ro
    cmp x20, #CMD_STALE
    b.eq .Lhcc_ro
    cmp x20, #CMD_STATS
    b.eq .Lhcc_ro
    cmp x20, #CMD_STATUS
    b.eq .Lhcc_ro
    cmp x20, #CMD_LINT
    b.eq .Lhcc_ro
    cmp x20, #CMD_CHANGELOG
    b.eq .Lhcc_ro
    cmp x20, #CMD_GRAPH
    b.eq .Lhcc_ro
    cmp x20, #CMD_SCHEDULER
    b.eq .Lhcc_ro
    cmp x20, #CMD_COORDINATION_STATUS
    b.eq .Lhcc_ro
    cmp x20, #CMD_COMMENTS
    b.eq .Lhcc_ro
    cmp x20, #CMD_COMMENTS_LIST
    b.eq .Lhcc_ro
    cmp x20, #CMD_DEP_LIST
    b.eq .Lhcc_ro
    cmp x20, #CMD_DEP_TREE
    b.eq .Lhcc_ro
    cmp x20, #CMD_DEP_CYCLES
    b.eq .Lhcc_ro
    cmp x20, #CMD_EPIC_STATUS
    b.eq .Lhcc_ro
    cmp x20, #CMD_LABEL_LIST_ALL
    b.eq .Lhcc_ro
    cmp x20, #CMD_QUERY_LIST
    b.eq .Lhcc_ro
    cmp x20, #CMD_QUERY_RUN
    b.eq .Lhcc_ro
    cmp x20, #CMD_ORPHANS
    b.ne 12f
    mov x0, x20                     // orphans is one without --fix
    bl SYM(setup_cmd_is_write)
    cbz x0, .Lhcc_ro
    b .Lhcc_chk_wr
12: cmp x20, #CMD_LABEL_LIST
    b.ne .Lhcc_chk_wr
    // label list is RO_FAST only when issue arg is absent (0 positional words)
    // Preserve g_ctx[CTX_FLAGS] across line_command()!
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    mov x0, #CMD_LABEL_LIST
    add x1, sp, #48
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_FLAGS]
    cbnz x0, .Lhcc_chk_wr
    ldr w9, [sp, #(48 + L_NWORDS)]
    cbz w9, .Lhcc_ro
    b .Lhcc_chk_wr

.Lhcc_ro:
    orr x21, x21, #HCF_RO_FAST
    // observational_startup = !fast_open_disabled && cli.no_auto_import && cli.no_auto_flush
    bl hl_fast_open_disabled
    cbnz x0, .Lhcc_store
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, .Lhcc_store
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, .Lhcc_store
    orr x21, x21, #HCF_OBSERVATIONAL
    b .Lhcc_store

.Lhcc_chk_wr:
    // Check mutating / no_db_jsonl_write_intent
    mov x0, x20
    bl SYM(setup_cmd_is_write)
    cbz x0, 13f
    orr x21, x21, #HCF_NODB_WRITE
    b .Lhcc_store
13: // config set, audit record, history prune, ..: with --no-db they change nothing beside an older schema either
    ldr x9, [x19, #HL_NO_DB]
    cbz x9, .Lhcc_store
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    bl SYM(open_refused_disposition)
    ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_FLAGS]
    cmp x0, #1
    b.ne .Lhcc_store
    orr x21, x21, #HCF_NODB_WRITE
    orr x21, x21, #HCF_OLD_ONLY
    b .Lhcc_store

.Lhcc_ign:
    mov x21, #HCF_IGNORED
.Lhcc_store:
    str x21, [x19, #HL_CF]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// SECTION 3: Schema-Agnostic SQLite + WAL + Unindexed-WAL + SHM Opener
// ============================================================================

// hl_check_sqlite_hdr(x0=buf, x1=buf_len) -> x0=page_size (or -1), x1=usable
.p2align 2
hl_check_sqlite_hdr:
    cmp x1, #100
    b.lo 9f
    ADDR x9, hl_sqlite_magic
    ldp x10, x11, [x0]
    ldp x12, x13, [x9]
    cmp x10, x12
    ccmp x11, x13, #0, eq
    b.ne 9f
    ldrh w10, [x0, #16]
    rev16 w10, w10
    uxth w10, w10
    cmp w10, #1
    b.ne 1f
    mov w10, #65536
1:  cmp w10, #512
    b.lo 9f
    sub w11, w10, #1
    tst w10, w11
    b.ne 9f
    ldrb w11, [x0, #20]             // reserved
    sub w12, w10, w11               // usable
    cmp w12, #480
    b.lo 9f
    ldr w13, [x0, #56]              // text encoding (0 or 1 = UTF-8)
    rev w13, w13
    cmp w13, #1
    b.hi 9f
    mov x0, x10
    mov x1, x12
    ret
9:  mov x0, #-1
    ret

// hl_open_any_db(x0=HL_CTX *hl) -> HP_CURRENT_19, HP_STALE, HP_NO_UPGRADE, or HP_UNHANDLED
// Maps DB + optional WAL/SHM, detects loose namespace sidecars, replays indexed OR unindexed WAL,
// computes HL_HDR_VER and HL_EFF_VER, and populates HL_DB for tree_walk/db_page.
.p2align 2
hl_open_any_db:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  u16 main_mode, [sp, #98]: u16 side_mode, [sp, #100]: u32 main_gid, [sp, #104]: u32 side_gid
    // [sp, #112]: u64 tmp_size
    // [sp, #120]: u64 wal_salts
    // [sp, #128]: u64 wal_big
    // [sp, #136]: u64 init_s0_s1 (lo32=s0, hi32=s1)
    // [sp, #144]: pbuf (char *)
    // [sp, #152]: plen (u64)
    // [sp, #160]: tmp HVEC (or scratch)
    mov x19, x0                     // hl
    add x20, x19, #HL_DB            // DB *db
    mov x0, x20
    mov x1, #DB_SIZE
    bl hl_memzero

    ldr x9, [x19, #HL_SU]
    ldr w10, [x9, #SU_HAS_DB]
    cbz w10, .Lho_curr19
    ldp x21, x22, [x9, #SU_DB]      // path, len
    cbz x21, .Lho_unh
    cbz x22, .Lho_unh
    str x22, [sp, #152]

    // Allocate sidecar path buffer (plen + 32)
    add x0, x22, #32
    bl SYM(arena_alloc)
    str x0, [sp, #144]
    mov x1, x21
    mov x2, x22
    bl hl_memcpy
    strb wzr, [x0]

    // 1. Open & map main DB (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x0, x21
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #96
    add x3, sp, #100
    add x4, sp, #112
    bl hl_open_reg
    tbnz x0, #63, .Lho_unh
    mov x23, x0                     // fd
    ldrh w9, [sp, #96]
    str x9, [x19, #HL_MAIN_MODE]
    ldr w9, [sp, #100]
    str x9, [x19, #HL_MAIN_GID]
    ldr x24, [sp, #112]             // main_size
    cbnz x24, 1f
    // 0-byte DB -> not an older schema (handled as empty DB elsewhere)
    mov x0, x23
    bl SYM(sys_close)
    b .Lho_curr19
1:  cmp x24, #100
    b.hs 11f
    mov x0, x23
    bl SYM(sys_close)
    b .Lho_unh
11: mov x0, x24
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x23
    bl SYM(sys_mmap)
    mov x25, x0
    mov x0, x23
    bl SYM(sys_close)
    tbnz x25, #63, .Lho_unh
    stp x25, x24, [x20, #DB_MAIN]

    // Validate 100-byte main header
    mov x0, x25
    mov x1, x24
    bl hl_check_sqlite_hdr
    tbnz x0, #63, .Lho_unh
    str x0, [x20, #DB_PAGE_SIZE]
    str x1, [x20, #DB_USABLE]
    mov x23, x0                     // x23 = page_size
    udiv x26, x24, x23              // main_pages
    mul x9, x26, x23
    cmp x9, x24
    b.ne .Lho_unh
    cbz x26, .Lho_unh
    str x26, [x20, #DB_MAIN_PAGES]
    str x26, [x20, #DB_PAGE_COUNT]
    ldr w9, [x25, #60]
    rev w9, w9
    str x9, [x19, #HL_HDR_VER]

    // 2. Check -journal (must be absent or 0 bytes)
    ldr x0, [sp, #144]
    ldr x1, [sp, #152]
    add x0, x0, x1
    ADDR x1, hl_suf_journal
    mov x2, #9
    bl hl_memcpy
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #98
    add x3, sp, #104
    add x4, sp, #112
    bl hl_open_reg
    cmn x0, #AT_ENOENT
    b.eq 21f
    tbnz x0, #63, .Lho_unh
    bl SYM(sys_close)
    ldr x9, [sp, #112]
    cbnz x9, .Lho_unh

21: // 3. Check -fsqlite-ns-gate and -fsqlite-ns-use for loose permissions
    ldr x0, [sp, #144]
    ldr x1, [sp, #152]
    add x0, x0, x1
    ADDR x1, hl_suf_gate
    mov x2, #17
    bl hl_memcpy
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #98
    add x3, sp, #104
    add x4, sp, #112
    bl hl_open_reg
    cmn x0, #AT_ENOENT
    b.eq 22f
    tbnz x0, #63, .Lho_unh
    bl SYM(sys_close)
    ldrh w0, [sp, #98]
    ldr w1, [sp, #104]
    ldrh w2, [sp, #96]
    ldr w3, [sp, #100]
    bl hl_ns_is_loose
    cbz x0, 22f
    mov x9, #1
    str x9, [x19, #HL_LOOSE_NS]

22: ldr x0, [sp, #144]
    ldr x1, [sp, #152]
    add x0, x0, x1
    ADDR x1, hl_suf_use
    mov x2, #16
    bl hl_memcpy
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #98
    add x3, sp, #104
    add x4, sp, #112
    bl hl_open_reg
    cmn x0, #AT_ENOENT
    b.eq 23f
    tbnz x0, #63, .Lho_unh
    bl SYM(sys_close)
    ldr x9, [sp, #112]
    cmp x9, #40
    b.hi .Lho_unh
    ldrh w0, [sp, #98]
    ldr w1, [sp, #104]
    ldrh w2, [sp, #96]
    ldr w3, [sp, #100]
    bl hl_ns_is_loose
    cbz x0, 23f
    mov x9, #1
    str x9, [x19, #HL_LOOSE_NS]

23: // 4. Map optional -wal
    ldr x0, [sp, #144]
    ldr x1, [sp, #152]
    add x0, x0, x1
    ADDR x1, hl_suf_wal
    mov x2, #5
    bl hl_memcpy
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #98
    add x3, sp, #104
    add x4, sp, #112
    bl hl_open_reg
    cmn x0, #AT_ENOENT
    b.eq 24f
    tbnz x0, #63, .Lho_unh
    mov x24, x0
    ldr x25, [sp, #112]
    cbz x25, 231f
    mov x0, x24
    mov x1, x25
    bl SYM(wal_take)
    mov x26, x0
    tbnz x26, #63, .Lho_unh
    stp x26, x25, [x20, #DB_WAL]
    b 24f
231: mov x0, x24
    bl SYM(sys_close)

24: // 5. Map optional -shm (O_RDONLY so we work even on read-only dirs!). A lost one that br has made anew by now counts as none
#ifdef OS_WIN
    b 30f                           // there the engine's index is in its memory, made from the WAL
#endif
    ADDR x9, SYM(g_rc_mended)
    ldr x9, [x9]
    cbnz x9, 30f
    ldr x0, [sp, #144]
    ldr x1, [sp, #152]
    add x0, x0, x1
    ADDR x1, hl_suf_shm
    mov x2, #5
    bl hl_memcpy
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #98
    add x3, sp, #104
    add x4, sp, #112
    bl hl_open_reg
    cmn x0, #AT_ENOENT
    b.eq 30f
    tbnz x0, #63, .Lho_unh
    mov x24, x0
    ldr x25, [sp, #112]
    cbz x25, 241f
    mov x0, x24
    mov x1, x25
    bl SYM(wal_take)
    mov x26, x0
    tbnz x26, #63, .Lho_unh
    stp x26, x25, [x20, #DB_SHM]
    b 30f
241: mov x0, x24
    bl SYM(sys_close)

30: // 6. WAL replay (indexed via valid SHM, or unindexed sequential scan)
    ldp x24, x25, [x20, #DB_WAL]    // wal.p, wal.n
    str x25, [x19, #HL_WAL_SIZE]
    ldp x26, x27, [x20, #DB_SHM]    // shm.p, shm.n
    cmp x25, #HL_WAL_HDR_SZ
    b.hs 40f
    // wal.n < 32
    cbz x25, 60f
    // 1..31 byte torn WAL! Safe to ignore under --no-db pending-merge gate, observational startup (sync --status),
    // or aged schema (< 19, where hl_rebuild_from_jsonl quarantines it under HOLD_ALL_WRITE before KEEP_REBUILT); else unhandled
    mov x9, #1
    str x9, [x19, #HL_HAS_TORN_WAL]
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, 60f
    ldr x9, [x19, #HL_CF]
    tbnz x9, #2, 60f                // HCF_OBSERVATIONAL
    ldr x9, [x19, #HL_HDR_VER]
    cmp x9, #HL_SCHEMA_VER
    b.lo 60f
    b .Lho_unh

40: // wal.n >= 32: validate WAL header
    ldr w0, [x24, #0]
    rev w0, w0
    mov w1, #0x0682
    movk w1, #0x377f, lsl #16
    mov x9, #0
    cmp w0, w1
    b.eq 41f
    add w1, w1, #1
    cmp w0, w1
    b.ne 409f
    mov x9, #1
41: str x9, [sp, #128]              // wal_big
    ldr w0, [x24, #4]
    rev w0, w0
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16         // 3007000
    cmp w0, w1
    b.ne 409f
    ldr w0, [x24, #8]
    rev w0, w0
    cmp x0, x23                     // wal page_size == main page_size
    b.ne .Lho_unh
    ldr x9, [x24, #16]
    str x9, [sp, #120]              // wal_salts (8 raw bytes)
    mov x0, x24
    mov x1, #24
    ldr w2, [sp, #128]
    mov w3, #0
    mov w4, #0
    bl hl_wal_checksum
    ldr w2, [x24, #24]
    rev w2, w2
    ldr w3, [x24, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.eq 419f
409: mov x9, #1                     // br reads the version of the main file then; wal.S has only the words for the current one
    str x9, [x19, #HL_WAL_BROKEN]
    b .Lho_unh
419: mov x9, #0
    bfi x9, x0, #0, #32
    bfi x9, x1, #32, #32
    str x9, [sp, #136]              // init_s0_s1

    // Check if SHM is valid & initialized matching this WAL
    cbz x26, 50f
    cmp x27, #HL_SHM_MIN_SZ
    b.lo 50f
    // Check blank SHM (all zero 0..48 & done==0) -> unindexed WAL scan!
    mov x9, #0
    mov x10, #0
42: ldr x11, [x26, x10]
    orr x9, x9, x11
    add x10, x10, #8
    cmp x10, #48
    b.lo 42b
    cbnz x9, 43f
    ldr w10, [x26, #96]
    cbnz w10, .Lho_unh              // non-zero done with zero header -> corrupt SHM!
    b 50f                           // blank SHM -> unindexed WAL recovery scan!

43: // Non-blank SHM: verify copy1 == copy2, ver==3007000, cksum ok
    // (Under --no-db, corrupt/mismatched SHM copies/checksums fall into BusyRecovery via 50f.)
    mov x0, x26
    mov x1, #48
    add x2, x26, #48
    mov x3, #48
    bl hl_str_eq
    cbnz x0, 431f
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, 50f
    b .Lho_unh
431: ldr w0, [x26, #0]
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16
    cmp w0, w1
    b.eq 432f
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, 50f
    b .Lho_unh
432: mov x0, x26
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl hl_wal_checksum
    ldr w2, [x26, #40]
    ldr w3, [x26, #44]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.eq 433f
    ldr x9, [x19, #HL_NO_DB]
    cbnz x9, 50f
    b .Lho_unh
433: ldrb w0, [x26, #12]            // isInit
    cbz w0, 50f                     // isInit == 0 -> unindexed WAL scan!
    cmp w0, #1
    b.ne .Lho_unh
    // Stock SQLite initialized empty SHM (is_unindexed_empty_shm): wal_len == 32, bigEnd <= 1, bytes 14..24 == 0, aSalt 32..40 == 0, nBackfill == 0 -> HEALTHY!
    cmp x25, #HL_WAL_HDR_SZ
    b.ne 434f
    ldrb w0, [x26, #13]
    cmp w0, #1
    b.hi 434f
    ldrh w0, [x26, #14]
    ldr w1, [x26, #16]
    orr w0, w0, w1
    ldr w1, [x26, #20]
    orr w0, w0, w1
    ldr w1, [x26, #96]
    orr w0, w0, w1
    cbnz w0, 434f
    ldr x0, [x26, #32]
    cbz x0, 60f
434: // Check salt & page_size & big match WAL
    ldrh w0, [x26, #14]
    cmp w0, #1
    b.ne 435f
    mov w0, #65536
435: cmp x0, x23
    b.ne 50f
    ldrb w0, [x26, #13]
    ldr w1, [sp, #128]
    cmp w0, w1
    b.ne 50f
    ldr x0, [x26, #32]
    ldr x1, [sp, #120]
    cmp x0, x1
    b.ne 50f
    // SHM matches WAL! Replay mxFrame frames
    ldr w28, [x26, #16]             // mxFrame
    ldr w0, [x26, #96]              // nBackfill (done)
    cmp w28, w0
    b.lo .Lho_unh
    cbz w28, 60f
    add x0, x23, #24
    mul x1, x28, x0
    add x1, x1, #HL_WAL_HDR_SZ
    cmp x1, x25
    b.hi .Lho_unh
    ldr w0, [x26, #20]              // nPage
    cbz w0, .Lho_unh
    mov x1, #0x100000               // 1M pages sanity cap (8MB wal_table max; allows truncated main DBs like aged_cut)
    cmp x0, x1
    b.hi .Lho_unh
    str x0, [x20, #DB_PAGE_COUNT]
    add x0, x0, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #DB_WAL_TABLE]
    mov x21, x0                     // wal_table
    add x22, x24, #HL_WAL_HDR_SZ    // frame ptr
    ldr x27, [sp, #136]             // running s0|s1
    mov x26, #0                     // last_after
44: ldr w0, [x22, #0]
    rev w0, w0                      // pgno
    cbz w0, .Lho_unh
    ldr w1, [x22, #4]
    rev w1, w1                      // after
    mov x26, x1
    ldr x2, [x22, #8]
    ldr x3, [sp, #120]
    cmp x2, x3
    b.ne .Lho_unh
    stp x0, x26, [sp, #-16]!
    mov x0, x22
    mov x1, #8
    ldr w2, [sp, #(128 + 16)]
    ubfx x3, x27, #0, #32
    ubfx x4, x27, #32, #32
    bl hl_wal_checksum
    mov w3, w0
    mov w4, w1
    add x0, x22, #24
    mov x1, x23
    ldr w2, [sp, #(128 + 16)]
    bl hl_wal_checksum
    ldr w2, [x22, #16]
    rev w2, w2
    ldr w3, [x22, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 449f
    bfi x27, x0, #0, #32
    bfi x27, x1, #32, #32
    ldp x0, x26, [sp], #16
    ldr x1, [x20, #DB_PAGE_COUNT]
    cmp x0, x1
    b.hi 445f
    add x2, x22, #24
    str x2, [x21, x0, lsl #3]
445: add x22, x22, #24
    add x22, x22, x23
    subs w28, w28, #1
    b.ne 44b
    ldr x1, [x20, #DB_PAGE_COUNT]
    cmp x26, x1
    b.ne .Lho_unh
    b 60f
449: add sp, sp, #16
    b .Lho_unh

50: // Unindexed WAL sequential scan (matches SQLite WAL recovery when SHM absent/uninitialized/mismatched)
#ifndef OS_WIN
    mov x9, #1
    str x9, [x19, #HL_WAL_UNINDEXED]
#endif
    // Max possible frames = (wal.n - 32) / (24 + page_size)
    sub x0, x25, #HL_WAL_HDR_SZ
    add x1, x23, #24
    udiv x28, x0, x1                // nframes
    cbz x28, 60f
    // Allocate pending frame list: nframes * 16 bytes { u64 pgno; const uint8_t *data }
    lsl x0, x28, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // pend[]
    // Track max_pgno across all committed frames first, and store committed frames in pend[0..ncomm)
    // Pass 1: validate frames & record committed txn boundaries
    add x22, x24, #HL_WAL_HDR_SZ    // cur frame
    ldr x27, [sp, #136]             // running s0|s1
    mov x26, #0                     // total_valid_seen
    str xzr, [sp, #160]             // ncomm (committed frame count)
    ldr x9, [x20, #DB_MAIN_PAGES]
    str x9, [sp, #168]              // comm_page_count
51: cmp x26, x28
    b.hs 52f
    ldr x0, [x22, #8]
    ldr x1, [sp, #120]
    cmp x0, x1
    b.ne 52f                        // end of current WAL generation
    ldr w0, [x22, #0]
    rev w0, w0                      // pgno
    cbz w0, 52f
    ldr w1, [x22, #4]
    rev w1, w1                      // after
    stp x0, x1, [sp, #-16]!
    mov x0, x22
    mov x1, #8
    ldr w2, [sp, #(128 + 16)]
    ubfx x3, x27, #0, #32
    ubfx x4, x27, #32, #32
    bl hl_wal_checksum
    mov w3, w0
    mov w4, w1
    add x0, x22, #24
    mov x1, x23
    ldr w2, [sp, #(128 + 16)]
    bl hl_wal_checksum
    ldr w2, [x22, #16]
    rev w2, w2
    ldr w3, [x22, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 519f
    bfi x27, x0, #0, #32
    bfi x27, x1, #32, #32
    ldp x0, x1, [sp], #16           // x0=pgno, x1=after
    add x9, x21, x26, lsl #4
    add x10, x22, #24
    stp x0, x10, [x9]
    add x26, x26, #1
    cbz x1, 515f                    // non-commit frame
    str x26, [sp, #160]             // ncomm = total seen so far
    str x1, [sp, #168]              // comm_page_count = after
515: add x22, x22, #24
    add x22, x22, x23
    b 51b
519: add sp, sp, #16
52: ldr x26, [sp, #160]             // ncomm
    str x26, [x19, #HL_WAL_UNIDX_FRAMES]
    cbz x26, 60f
    ldr x28, [sp, #168]             // comm_page_count
    cbz x28, .Lho_unh
    str x28, [x20, #DB_PAGE_COUNT]
    add x0, x28, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #DB_WAL_TABLE]
    mov x22, x0
    mov x9, #0
53: cmp x9, x26
    b.hs 60f
    add x10, x21, x9, lsl #4
    ldp x11, x12, [x10]             // pgno, data
    cmp x11, x28
    b.hi 535f
    str x12, [x22, x11, lsl #3]
535: add x9, x9, #1
    b 53b

60: // 7. Inspect effective page 1 -> HL_EFF_VER
    mov x0, x20
    mov x1, #1
    bl SYM(db_page)
    cbz x0, .Lho_unh
    mov x21, x0
    mov x1, x23
    bl hl_check_sqlite_hdr
    tbnz x0, #63, .Lho_unh
    cmp x0, x23
    b.ne .Lho_unh
    ldr w9, [x21, #60]
    rev w9, w9
    str x9, [x19, #HL_EFF_VER]
    str w9, [x20, #DB_USER_VERSION]
    ldr w10, [x21, #40]
    rev w10, w10
    str w10, [x20, #DB_SCHEMA_COOKIE]

    // Current schema 19?
    cmp x9, #HL_SCHEMA_VER
    b.eq .Lho_curr19
    // Non-19! Decide HP_STALE vs HP_NO_UPGRADE
    ldr x10, [x19, #HL_LOOSE_NS]
    cbnz x10, .Lho_noupg
    cmp x9, #HL_SCHEMA_VER
    b.hi .Lho_noupg                 // effective_ver > 19 (e.g. 20)
    ldr x10, [x19, #HL_HDR_VER]
    cmp x10, #HL_SCHEMA_VER
    b.hs .Lho_noupg                 // hdr_ver >= 19 while WAL downgraded to < 19!
    mov x0, #HP_STALE
    b .Lho_ret

.Lho_curr19:
    mov x0, #HP_CURRENT_19
    b .Lho_ret
.Lho_noupg:
    mov x0, #HP_NO_UPGRADE
    b .Lho_ret
.Lho_unh:
    mov x0, #HP_UNHANDLED
.Lho_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ============================================================================
// SECTION 4: sqlite_master Parser, DDL Column Parser & v13..18 Migration Check
// ============================================================================

// hl_ddl_is_constraint(x0=p, x1=n) -> 1 if token starts a table constraint (PRIMARY/UNIQUE/CHECK/FOREIGN/CONSTRAINT)
.p2align 2
hl_ddl_is_constraint:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, hl_kw_primary
    mov x3, #7
    bl hl_str_eq_ci
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, hl_kw_unique
    mov x3, #6
    bl hl_str_eq_ci
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, hl_kw_check
    mov x3, #5
    bl hl_str_eq_ci
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, hl_kw_foreign
    mov x3, #7
    bl hl_str_eq_ci
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, hl_kw_constraint
    mov x3, #10
    bl hl_str_eq_ci
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

RODATA
hl_kw_primary:    .ascii "PRIMARY"
hl_kw_unique:     .ascii "UNIQUE"
hl_kw_check:      .ascii "CHECK"
hl_kw_foreign:    .ascii "FOREIGN"
hl_kw_constraint: .ascii "CONSTRAINT"
TEXT

// hl_parse_ddl_cols(x0=sql_p, x1=sql_n, x2=HVEC *cols_out) -> 0 ok, -1 err
// Parses CREATE TABLE ... (col1 ..., col2 ..., ...) into HC entries { STR name; u64 idx }.
.p2align 2
hl_parse_ddl_cols:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // sql_p
    add x20, x0, x1                 // sql_end
    mov x21, x2                     // cols_out
    stp xzr, xzr, [x21, #HV_P]
    str xzr, [x21, #HV_CAP]

    // Find opening '('
    mov x22, x19
1:  cmp x22, x20
    b.hs 9f
    ldrb w9, [x22], #1
    cmp w9, #'('
    b.ne 1b

    // Scan items at paren depth 1
    mov x23, #0                     // col_idx
    mov x24, x22                    // item_start
    mov x25, #1                     // depth
    mov x26, #0                     // quote char (0, '\'', '"', '`', ']')
2:  cmp x22, x20
    b.hs 8f
    ldrb w9, [x22]
    cbz x26, 21f
    // Inside quote
    cmp w9, w26
    b.ne 205f
    // Check doubled quote escape (except ']')
    cmp w26, #']'
    b.eq 202f
    add x10, x22, #1
    cmp x10, x20
    b.hs 202f
    ldrb w11, [x10]
    cmp w11, w26
    b.ne 202f
    add x22, x22, #2
    b 2b
202: mov x26, #0
205: add x22, x22, #1
    b 2b
21: // Outside quote: check comments -- and /* */
    cmp w9, #'-'
    b.ne 22f
    add x10, x22, #1
    cmp x10, x20
    b.hs 22f
    ldrb w11, [x10]
    cmp w11, #'-'
    b.ne 22f
    add x22, x22, #2
211: cmp x22, x20
    b.hs 2b
    ldrb w11, [x22], #1
    cmp w11, #10
    b.ne 211b
    b 2b
22: cmp w9, #'/'
    b.ne 23f
    add x10, x22, #1
    cmp x10, x20
    b.hs 23f
    ldrb w11, [x10]
    cmp w11, #'*'
    b.ne 23f
    add x22, x22, #2
221: add x10, x22, #1
    cmp x10, x20
    b.hs 8f
    ldrb w11, [x22]
    ldrb w12, [x10]
    cmp w11, #'*'
    b.ne 2215f
    cmp w12, #'/'
    b.eq 222f
2215: add x22, x22, #1
    b 221b
222: add x22, x22, #2
    b 2b
23: cmp w9, #'\''
    b.eq 231f
    cmp w9, #'"'
    b.eq 231f
    cmp w9, #'`'
    b.eq 231f
    cmp w9, #'['
    b.ne 24f
    mov x26, #']'
    add x22, x22, #1
    b 2b
231: mov x26, x9
    add x22, x22, #1
    b 2b
24: cmp w9, #'('
    b.ne 25f
    add x25, x25, #1
    add x22, x22, #1
    b 2b
25: cmp w9, #')'
    b.ne 26f
    sub x25, x25, #1
    cbz x25, 3f                     // closing ')' of CREATE TABLE!
    add x22, x22, #1
    b 2b
26: cmp w9, #','
    b.ne 27f
    cmp x25, #1
    b.eq 3f                         // top-level separator!
27: add x22, x22, #1
    b 2b

3:  // Process item [x24 .. x22)
    mov x27, x24
    // Skip leading whitespace and comments
31: cmp x27, x22
    b.hs 39f
    ldrb w9, [x27]
    cmp w9, #' '
    b.eq 311f
    sub w10, w9, #9
    cmp w10, #5
    b.lo 311f
    cmp w9, #'-'
    b.ne 32f
    add x10, x27, #1
    cmp x10, x22
    b.hs 32f
    ldrb w11, [x10]
    cmp w11, #'-'
    b.ne 32f
    add x27, x27, #2
312: cmp x27, x22
    b.hs 39f
    ldrb w11, [x27], #1
    cmp w11, #10
    b.ne 312b
    b 31b
311: add x27, x27, #1
    b 31b

32: // Extract identifier at x27
    ldrb w9, [x27]
    cmp w9, #'"'
    b.eq 33f
    cmp w9, #'`'
    b.eq 33f
    cmp w9, #'['
    b.eq 34f
    // Bare identifier: scan until whitespace or '(' or ',' or ')'
    mov x28, x27
321: cmp x28, x22
    b.hs 322f
    ldrb w10, [x28]
    cmp w10, #' '
    b.ls 322f
    cmp w10, #'('
    b.eq 322f
    cmp w10, #')'
    b.eq 322f
    cmp w10, #','
    b.eq 322f
    add x28, x28, #1
    b 321b
322: sub x1, x28, x27
    cbz x1, 39f
    // Check if table constraint keyword
    mov x0, x27
    bl hl_ddl_is_constraint
    cbnz x0, 39f
    sub x1, x28, x27
    mov x0, x27
    b 36f
33: // Quoted identifier "..." or `...`
    add x27, x27, #1
    mov x28, x27
331: cmp x28, x22
    b.hs 39f
    ldrb w10, [x28]
    cmp w10, w9
    b.eq 332f
    add x28, x28, #1
    b 331b
332: mov x0, x27
    sub x1, x28, x27
    b 36f
34: // Bracketed identifier [...]
    add x27, x27, #1
    mov x28, x27
341: cmp x28, x22
    b.hs 39f
    ldrb w10, [x28]
    cmp w10, #']'
    b.eq 342f
    add x28, x28, #1
    b 341b
342: mov x0, x27
    sub x1, x28, x27

36: // Append (x0=name_p, x1=name_n, x23=col_idx) to cols_out
    mov x27, x0
    mov x28, x1
    mov x0, x21
    mov x1, #HC_SIZE
    bl hl_vec_push
    stp x27, x28, [x0, #HC_NAME]
    str x23, [x0, #HC_IDX]
    add x23, x23, #1

39: cbz x25, 8f                     // done at depth 0
    add x22, x22, #1                // skip ','
    mov x24, x22
    b 2b

8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t ddl_columns(const uint8_t *sql, uint64_t n, uint64_t out[3]): the names of a table's columns by its text: out is where they are (each a STR and its number), and how many. 0 or -1
FN(ddl_columns)
    b hl_parse_ddl_cols
END(ddl_columns)

// hl_col_find(x0=const HVEC *cols, x1=name_p, x2=name_n) -> col_idx or -1
.p2align 2
hl_col_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #HV_P]       // ptr, len
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    mov x9, #HC_SIZE
    madd x10, x23, x9, x19
    ldp x0, x1, [x10, #HC_NAME]
    mov x2, x21
    mov x3, x22
    bl hl_str_eq_ci
    cbnz x0, 2f
    add x23, x23, #1
    b 1b
2:  mov x9, #HC_SIZE
    madd x10, x23, x9, x19
    ldr x0, [x10, #HC_IDX]
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_master_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 or NOT_MINE
// Captures rootpages and SQL DDL for issues, labels, dependencies, comments, dirty_issues, export_hashes,
// plus checks dependencies PK & index count for v13..18 reviewed migration detection.
.p2align 2
hl_master_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120 bytes)
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f

    // Check type == "table" vs "index"
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq
    cbz x0, 5f

    // Table entry: must have INT rootpage and TEXT sql
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x21, [sp, #(48 + 3 * DV_SIZE + DV_INT)]     // rootpage
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    add x2, sp, #160                                // temp STR not needed, copy direct via hl_str_dup? Just point into mapped page?
    // NOTE: DB_ROW strings point into mapped DB/WAL memory (immutable for process lifetime)!
    // Check table name
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_issues
    mov x3, #hl_t_issues_len
    bl hl_str_eq
    cbz x0, 1f
    str w21, [x20, #HL_RT_ISSUES]
    mov x9, #1
    str x9, [x20, #HL_HAS_ISSUES_TBL]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #HL_SQL_ISSUES]
    b 8f
1:  ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_labels
    mov x3, #hl_t_labels_len
    bl hl_str_eq
    cbz x0, 2f
    str w21, [x20, #HL_RT_LABELS]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #HL_SQL_LABELS]
    b 8f
2:  ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_deps
    mov x3, #hl_t_deps_len
    bl hl_str_eq
    cbz x0, 3f
    str w21, [x20, #HL_RT_DEPS]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #HL_SQL_DEPS]
    // Check if dependencies DDL has old 2-col PK and NOT 3-col PK
    mov x0, x9
    mov x1, x10
    ADDR x2, hl_s_pk2
    mov x3, #hl_s_pk2_len
    bl hl_str_contains
    cbz x0, 8f
    ldp x0, x1, [x20, #HL_SQL_DEPS]
    ADDR x2, hl_s_pk3
    mov x3, #hl_s_pk3_len
    bl hl_str_contains
    cbnz x0, 8f
    mov x9, #1
    str x9, [x20, #HL_DEP_OLD_PK]
    b 8f
3:  ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_comments
    mov x3, #hl_t_comments_len
    bl hl_str_eq
    cbz x0, 4f
    str w21, [x20, #HL_RT_COMMENTS]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #HL_SQL_COMMENTS]
    b 8f
4:  ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_dirty
    mov x3, #hl_t_dirty_len
    bl hl_str_eq
    cbz x0, 45f
    str w21, [x20, #HL_RT_DIRTY]
    mov x9, #1
    str x9, [x20, #HL_HAVE_DIRTY]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #HL_SQL_DIRTY]
    b 8f
45: ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_exph
    mov x3, #hl_t_exph_len
    bl hl_str_eq
    cbz x0, 8f
    str w21, [x20, #HL_RT_EXPORT_H]
    b 8f

5:  // Check type == "index" on tbl_name == "dependencies" (non-autoindex)
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_index
    mov x3, #hl_t_index_len
    bl hl_str_eq
    cbz x0, 8f
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_deps
    mov x3, #hl_t_deps_len
    bl hl_str_eq
    cbz x0, 8f
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_auto_pfx
    mov x3, #hl_s_auto_pfx_len
    bl hl_str_starts
    cbnz x0, 8f
    ldr x9, [x20, #HL_DEP_IDX_CNT]
    add x9, x9, #1
    str x9, [x20, #HL_DEP_IDX_CNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ============================================================================
// SECTION 5: Complete Stale-Schema Audit (exact match to schema_heal.rs)
// ============================================================================

// hl_set_leg_err(x0=HL_CTX *hl, x1=tbl_p, x2=tbl_n, x3=col_p, x4=col_n, x5=is_nojson)
// Builds "legacy <tbl>.<col> must be nonempty text; refusing a lossy schema heal" (or cannot be represented in JSON)
.p2align 2
hl_set_leg_err:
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
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    HL_PUT hl_leg_pre
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    HL_PUT_C '.'
    mov x0, x22
    mov x1, x23
    bl SYM(out_bytes)
    cbnz x24, 1f
    HL_PUT hl_leg_nonemp
    b 2f
1:  HL_PUT hl_leg_nojson
2:  mov x0, x25
    add x1, x19, #HL_AUDIT_ERR
    bl SYM(out_taken)
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_legacy_epoch(x0=int64_t val, x1=DATE *out) -> 1 ok, 0 out-of-range
// Matches schema_heal.rs::legacy_epoch (sec < 1e11, ms < 1e14, us < 1e17, else ns).
// Uses unsigned udiv on magnitude (a2x.py does not translate sdiv).
.p2align 2
hl_legacy_epoch:
    cmp x0, #0
    cset x15, lt                    // x15 = is_neg
    cneg x9, x0, lt                 // x9 = u64 magnitude
    // 100_000_000_000 = 0x17_4876_E800
    movz x10, #0xE800
    movk x10, #0x4876, lsl #16
    movk x10, #0x0017, lsl #32
    cmp x9, x10
    b.hs 1f
    // Seconds
    str x0, [x1, #0]
    str wzr, [x1, #8]
    str wzr, [x1, #12]
    mov x0, #1
    ret
1:  // 100_000_000_000_000 = 0x5AF3_107A_4000
    movz x10, #0x4000
    movk x10, #0x107A, lsl #16
    movk x10, #0x5AF3, lsl #32
    cmp x9, x10
    b.hs 2f
    mov x11, #1000
    movz x14, #0x4240
    movk x14, #0x000F, lsl #16      // 1_000_000 ns/ms
    b 4f
2:  // 100_000_000_000_000_000 = 0x0163_4578_5D8A_0000
    movz x10, #0x0000
    movk x10, #0x5D8A, lsl #16
    movk x10, #0x4578, lsl #32
    movk x10, #0x0163, lsl #48
    cmp x9, x10
    b.hs 3f
    movz x11, #0x4240
    movk x11, #0x000F, lsl #16      // 1_000_000
    mov x14, #1000                  // 1000 ns/us
    b 4f
3:  movz x11, #0xCA00
    movk x11, #0x3B9A, lsl #16      // 1_000_000_000
    mov x14, #1                     // 1 ns/ns
4:  udiv x12, x9, x11               // q = mag / div
    msub x13, x12, x11, x9          // r = mag % div
    cbz x15, 5f
    neg x12, x12
    cbz x13, 5f
    sub x12, x12, #1
    sub x13, x11, x13
5:  mul x13, x13, x14
    str x12, [x1, #0]
    str w13, [x1, #8]
    str wzr, [x1, #12]
    mov x0, #1
    ret

// hl_legacy_ts_text(x0=p, x1=n, x2=DATE *out) -> 1 ok, 0 invalid
// Matches schema_heal.rs::legacy_timestamp_text
.p2align 2
hl_legacy_ts_text:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR trimmed
    // [sp, #64..159]: char buf[96]
    // [sp, #160..167]: i64 epoch
    mov x19, x2                     // DATE *out
    add x2, sp, #48
    bl hl_trim_ascii
    ldp x20, x21, [sp, #48]
    cbz x21, 9f

    // 1. Direct RFC3339 (also accepts space separator via date_parse_rfc3339)
    mov x0, x20
    mov x1, x21
    mov x2, x19
    bl SYM(date_parse_rfc3339)
    cbz x0, 8f

    // 2. Naive "YYYY-MM-DD HH:MM:SS[.f]" or "YYYY-MM-DDTHH:MM:SS[.f]" -> copy + 'T' + 'Z'
    cmp x21, #19
    b.lo 3f
    cmp x21, #64
    b.hi 3f
    add x0, sp, #64
    mov x1, x20
    mov x2, x21
    bl hl_memcpy
    mov w9, #'Z'
    strb w9, [x0]
    ldrb w10, [sp, #(64 + 10)]
    cmp w10, #' '
    b.ne 21f
    mov w10, #'T'
    strb w10, [sp, #(64 + 10)]
21: add x0, sp, #64
    add x1, x21, #1
    mov x2, x19
    bl SYM(date_parse_rfc3339)
    cbz x0, 8f

    // 3. Go time.Time: "<date> <time> <±HHMM> [TZ]"
    // Scan first 3 space-separated tokens
    mov x22, #0
    // token 1 (date, len 10)
    cmp x21, #25
    b.lo 3f
    ldrb w9, [x20, #10]
    cmp w9, #' '
    b.ne 3f
    // Find end of token 2 (time)
    mov x9, #11
25: cmp x9, x21
    b.hs 3f
    ldrb w10, [x20, x9]
    cmp w10, #' '
    b.eq 26f
    add x9, x9, #1
    b 25b
26: // x9 = end of time token; skip spaces to token 3 (offset ±HHMM)
    mov x10, x9
27: cmp x10, x21
    b.hs 3f
    ldrb w11, [x20, x10]
    cmp w11, #' '
    b.ne 28f
    add x10, x10, #1
    b 27b
28: // Need 5 bytes at x10: (+|-) D D D D followed by end or space
    add x11, x10, #5
    cmp x11, x21
    b.hi 3f
    b.eq 281f
    ldrb w12, [x20, x11]
    cmp w12, #' '
    b.ne 3f
281: ldrb w12, [x20, x10]
    cmp w12, #'+'
    b.eq 282f
    cmp w12, #'-'
    b.ne 3f
282: // Copy date(10) + 'T' + time(x9-11) + sign + HH + ':' + MM
    cmp x9, #45
    b.hi 3f
    add x0, sp, #64
    mov x1, x20
    mov x2, #10
    bl hl_memcpy
    mov w12, #'T'
    strb w12, [x0], #1
    add x1, x20, #11
    sub x2, x9, #11
    bl hl_memcpy
    ldrb w12, [x20, x10]
    strb w12, [x0], #1
    add x11, x10, #1
    ldrb w12, [x20, x11]
    strb w12, [x0], #1
    add x11, x10, #2
    ldrb w12, [x20, x11]
    strb w12, [x0], #1
    mov w12, #':'
    strb w12, [x0], #1
    add x11, x10, #3
    ldrb w12, [x20, x11]
    strb w12, [x0], #1
    add x11, x10, #4
    ldrb w12, [x20, x11]
    strb w12, [x0], #1
    add x1, sp, #64
    sub x1, x0, x1
    add x0, sp, #64
    mov x2, x19
    bl SYM(date_parse_rfc3339)
    cbz x0, 8f

3:  // 4. Integer string -> legacy_epoch
    mov x0, x20
    mov x1, x21
    add x2, sp, #160
    bl hl_parse_i64
    cbz x0, 9f
    ldr x0, [sp, #160]
    mov x1, x19
    bl hl_legacy_epoch
    cbnz x0, 8f

9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// hl_legacy_ts_val(x0=const DB_VAL *v, x1=DATE *out, x2=uint64_t is_opt) -> 1 ok, 2 empty-opt (skip), 0 invalid
.p2align 2
hl_legacy_ts_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #DV_TYPE]
    cbz x9, 7f                      // NULL -> empty
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x0, [x19, #DV_INT]
    mov x1, x20
    bl hl_legacy_epoch
    b 10f
1:  cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x19, #DV_PTR]
    mov x2, x20
    bl hl_legacy_ts_text
    cbnz x0, 10f
    // Failed to parse text: if optional && blank text -> return 2 (skip)
    cbz x21, 9f
    ldp x0, x1, [x19, #DV_PTR]
    bl hl_is_blank_utf8
    cbnz x0, 7f
9:  mov x0, #0
    b 10f
7:  mov x0, #2
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_legacy_bool_val(x0=const DB_VAL *v, x1=uint64_t *out) -> 1 ok, 0 invalid
.p2align 2
hl_legacy_bool_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x10, [x19, #DV_INT]
    cmp x10, #0
    cset x10, ne
    str x10, [x20]
    mov x0, #1
    b 10f
1:  cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x19, #DV_PTR]
    add x2, sp, #32
    bl hl_trim_ascii
    ldp x0, x1, [sp, #32]
    cbz x1, 6f                      // "" -> false
    cmp x1, #1
    b.ne 2f
    ldrb w9, [x0]
    cmp w9, #'1'
    b.eq 7f
    cmp w9, #'0'
    b.eq 6f
    b 9f
2:  ADDR x2, hl_s_true
    mov x3, #4
    bl hl_str_eq_ci
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    ADDR x2, hl_s_false
    mov x3, #5
    bl hl_str_eq_ci
    cbnz x0, 6f
9:  mov x0, #0
    b 10f
6:  str xzr, [x20]
    mov x0, #1
    b 10f
7:  mov x9, #1
    str x9, [x20]
    mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_legacy_int_val(x0=const DB_VAL *v, x1=int64_t *out, x2=allow_empty) -> 1 ok, 2 empty-skip, 0 invalid
.p2align 2
hl_legacy_int_val:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: STR trimmed
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x10, [x19, #DV_INT]
    str x10, [x20]
    mov x0, #1
    b 10f
1:  cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x19, #DV_PTR]
    add x2, sp, #48
    bl hl_trim_ascii
    ldp x0, x1, [sp, #48]
    cbnz x1, 2f
    cbnz x21, 7f
    b 9f
2:  mov x2, x20
    bl hl_parse_i64
    b 10f
7:  mov x0, #2
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_dirty_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 ok, 1 audit_err, NOT_MINE corrupt
.p2align 2
hl_dirty_cb:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..80]: DB_VAL[2] (48B)
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    bl hl_is_blank_utf8
    cbnz x0, 7f
    add x0, x20, #HL_DIRTY_VEC
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    stp x9, x10, [x0]
    mov x0, #0
    b 10f
7:  mov x0, x20
    ADDR x1, hl_t_dirty
    mov x2, #hl_t_dirty_len
    ADDR x3, hl_c_issue_id
    mov x4, #hl_c_issue_id_len
    mov x5, #0
    bl hl_set_leg_err
    mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// hl_labels_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 ok, 1 audit_err, NOT_MINE corrupt
.p2align 2
hl_labels_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..223]: DB_VAL[8] (192B)
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(8 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #8
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // Look up issue_id & label columns (or default 0, 1)
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 71f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    bl hl_is_blank_utf8
    cbnz x0, 71f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 72f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    bl hl_is_blank_utf8
    cbnz x0, 72f
    add x0, x20, #HL_LABELS_VEC
    mov x1, #HRL_SIZE
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #HRL_IID]
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #HRL_VAL]
    str xzr, [x0, #HRL_USED]
    mov x0, #0
    b 10f
71: mov x0, x20
    ADDR x1, hl_t_labels
    mov x2, #hl_t_labels_len
    ADDR x3, hl_c_issue_id
    mov x4, #hl_c_issue_id_len
    mov x5, #0
    bl hl_set_leg_err
    mov x0, #1
    b 10f
72: mov x0, x20
    ADDR x1, hl_t_labels
    mov x2, #hl_t_labels_len
    ADDR x3, hl_c_label
    mov x4, #hl_c_label_len
    mov x5, #0
    bl hl_set_leg_err
    mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// hl_check_rel_no_blob(x0=HL_CTX *hl, x1=DB_VAL *vals, x2=ncols_decoded, x3=tbl_p, x4=tbl_n) -> 0 ok, 1 audit_err
// Matches schema_heal.rs::read_related_rows BLOB check (sqlite_to_json returns None for BLOB).
.p2align 2
hl_check_rel_no_blob:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // hl
    mov x20, x1                     // vals
    mov x21, x2                     // ncols_decoded
    mov x22, x3                     // tbl_p
    mov x23, x4                     // tbl_n
    ldr x24, [x19, #(HL_CUR_COLS + HV_N)]
    cmp x21, x24
    csel x24, x21, x24, lo
    mov x9, #0
1:  cmp x9, x24
    b.hs 8f
    mov x10, #DV_SIZE
    madd x11, x9, x10, x20
    ldr x12, [x11, #DV_TYPE]
    cmp x12, #DB_VAL_BLOB
    b.eq 2f
    add x9, x9, #1
    b 1b
2:  ldr x10, [x19, #(HL_CUR_COLS + HV_P)]
    mov x11, #HC_SIZE
    madd x12, x9, x11, x10
    ldp x3, x4, [x12, #HC_NAME]
    mov x0, x19
    mov x1, x22
    mov x2, x23
    mov x5, #1
    bl hl_set_leg_err
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_deps_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 ok, 1 audit_err, NOT_MINE corrupt
.p2align 2
hl_deps_cb:
    sub sp, sp, #512
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #96..479]: DB_VAL[16] (384B)
    // [sp, #480]:     u64 ncols
    // [sp, #488..503]: DATE tmp
    mov x19, x0
    mov x20, x1
    add x0, sp, #96
    mov x1, #(16 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #96
    mov x2, #16
    add x3, sp, #480
    bl SYM(record_decode)
    cbnz x0, .Lhdc_nm

    // Required issue_id column
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_issue_id
    mov x2, #hl_c_issue_id_len
    bl hl_col_find
    tbnz x0, #63, .Lhdc_iid_err
    cmp x0, #16
    b.hs .Lhdc_iid_err
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x21, x0, x9, x10
    ldr x9, [x21, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_iid_err
    ldp x0, x1, [x21, #DV_PTR]
    bl hl_is_blank_utf8
    cbnz x0, .Lhdc_iid_err

    // Reject BLOB in any column (read_related_rows)
    mov x0, x20
    add x1, sp, #96
    ldr x2, [sp, #480]
    ADDR x3, hl_t_deps
    mov x4, #hl_t_deps_len
    bl hl_check_rel_no_blob
    cbnz x0, .Lhdc_aerr

    // Push HRD slot
    add x0, x20, #HL_DEPS_VEC
    mov x1, #HRD_SIZE
    bl hl_vec_push
    mov x22, x0                     // HRD *hrd
    ldp x9, x10, [x21, #DV_PTR]
    stp x9, x10, [x22, #(HRD_DEP + D_ISSUE_ID)]

    // Decode depends_on_id (required string -> else HRD_BAD=1)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_depends_on_id
    mov x2, #hl_c_depends_on_id_len
    bl hl_col_find
    tbnz x0, #63, .Lhdc_bad
    cmp x0, #16
    b.hs .Lhdc_bad
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRD_DEP + D_TARGET)]

    // Decode type (default "blocks" if absent/NULL; must be TEXT if present; lowercase via policy_uni_lower)
    ADDR x9, hl_s_blocks
    mov x10, #hl_s_blocks_len
    stp x9, x10, [x22, #(HRD_DEP + D_TYPE)]
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_type
    mov x2, #hl_c_type_len
    bl hl_col_find
    tbnz x0, #63, 1f
    cmp x0, #16
    b.hs 1f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 1f
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_bad
    ldp x0, x1, [x23, #DV_PTR]
    add x2, x22, #(HRD_DEP + D_TYPE)
    bl SYM(policy_uni_lower)

1:  // Decode created_at (NULL or blank -> D_CREATED_SEC = INT64_MIN sentinel for issue.created_at fallback!)
    mov x9, #0x8000000000000000
    str x9, [x22, #(HRD_DEP + D_CREATED_SEC)]
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_created_at
    mov x2, #hl_c_created_at_len
    bl hl_col_find
    tbnz x0, #63, 2f
    cmp x0, #16
    b.hs 2f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    mov x0, x23
    add x1, sp, #488
    mov x2, #1                      // allow blank -> returns 2 (fallback)
    bl hl_legacy_ts_val
    cbz x0, .Lhdc_bad
    cmp x0, #2
    b.eq 2f
    ldr x9, [sp, #488]
    ldr w10, [sp, #496]
    str x9, [x22, #(HRD_DEP + D_CREATED_SEC)]
    str w10, [x22, #(HRD_DEP + D_CREATED_NS)]

2:  // Decode optional created_by, metadata, thread_id (NULL ok; non-NULL must be TEXT!)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_created_by
    mov x2, #hl_c_created_by_len
    bl hl_col_find
    tbnz x0, #63, 3f
    cmp x0, #16
    b.hs 3f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 3f
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRD_DEP + D_CREATED_BY)]

3:  add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_metadata
    mov x2, #hl_c_metadata_len
    bl hl_col_find
    tbnz x0, #63, 4f
    cmp x0, #16
    b.hs 4f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 4f
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRD_DEP + D_METADATA)]

4:  add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_thread_id
    mov x2, #hl_c_thread_id_len
    bl hl_col_find
    tbnz x0, #63, 8f
    cmp x0, #16
    b.hs 8f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 8f
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRD_DEP + D_THREAD)]
    b 8f

.Lhdc_bad:
    mov x9, #1
    str x9, [x22, #HRD_BAD]
8:  mov x0, #0
    b .Lhdc_ret
.Lhdc_iid_err:
    mov x0, x20
    ADDR x1, hl_t_deps
    mov x2, #hl_t_deps_len
    ADDR x3, hl_c_issue_id
    mov x4, #hl_c_issue_id_len
    mov x5, #0
    bl hl_set_leg_err
.Lhdc_aerr:
    mov x0, #1
    b .Lhdc_ret
.Lhdc_nm:
    mov x0, #NOT_MINE
.Lhdc_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #512
    ret

// hl_cmts_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 ok, 1 audit_err, NOT_MINE corrupt
.p2align 2
hl_cmts_cb:
    sub sp, sp, #512
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #96..479]: DB_VAL[16] (384B)
    // [sp, #480]:     u64 ncols
    // [sp, #488..503]: DATE tmp
    mov x19, x0
    mov x20, x1
    add x0, sp, #96
    mov x1, #(16 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #96
    mov x2, #16
    add x3, sp, #480
    bl SYM(record_decode)
    cbnz x0, .Lhcc_nm

    // Required issue_id column
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_issue_id
    mov x2, #hl_c_issue_id_len
    bl hl_col_find
    tbnz x0, #63, .Lhcc_iid_err
    cmp x0, #16
    b.hs .Lhcc_iid_err
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x21, x0, x9, x10
    ldr x9, [x21, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhcc_iid_err
    ldp x0, x1, [x21, #DV_PTR]
    bl hl_is_blank_utf8
    cbnz x0, .Lhcc_iid_err

    // Reject BLOB in any column
    mov x0, x20
    add x1, sp, #96
    ldr x2, [sp, #480]
    ADDR x3, hl_t_comments
    mov x4, #hl_t_comments_len
    bl hl_check_rel_no_blob
    cbnz x0, .Lhcc_aerr

    add x0, x20, #HL_CMTS_VEC
    mov x1, #HRC_SIZE
    bl hl_vec_push
    mov x22, x0                     // HRC *hrc
    ldp x9, x10, [x21, #DV_PTR]
    stp x9, x10, [x22, #(HRC_CMT + C_ISSUE_ID)]
    ldr x9, [x19, #DR_ROWID]
    str x9, [x22, #(HRC_CMT + C_NUMBER)]

    // Optional id column (integer; if present & non-NULL must be integer!)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_id
    mov x2, #hl_c_id_len
    bl hl_col_find
    tbnz x0, #63, 1f
    cmp x0, #16
    b.hs 1f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 1f
    cmp x9, #DB_VAL_INT
    b.ne .Lhcc_bad

1:  // Required author (TEXT)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_author
    mov x2, #hl_c_author_len
    bl hl_col_find
    tbnz x0, #63, .Lhcc_bad
    cmp x0, #16
    b.hs .Lhcc_bad
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhcc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRC_CMT + C_AUTHOR)]

    // Required text or body (TEXT)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_text
    mov x2, #hl_c_text_len
    bl hl_col_find
    tbnz x0, #63, 21f
    cmp x0, #16
    b.hs 21f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cbz x9, 21f
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhcc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRC_CMT + C_TEXT)]
    b 3f
21: add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_body
    mov x2, #hl_c_body_len
    bl hl_col_find
    tbnz x0, #63, .Lhcc_bad
    cmp x0, #16
    b.hs .Lhcc_bad
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    ldr x9, [x23, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhcc_bad
    ldp x9, x10, [x23, #DV_PTR]
    stp x9, x10, [x22, #(HRC_CMT + C_TEXT)]

3:  // created_at (fallback sentinel INT64_MIN in C_ORDER)
    mov x9, #0x8000000000000000
    str x9, [x22, #(HRC_CMT + C_ORDER)]
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_created_at
    mov x2, #hl_c_created_at_len
    bl hl_col_find
    tbnz x0, #63, 8f
    cmp x0, #16
    b.hs 8f
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x23, x0, x9, x10
    mov x0, x23
    add x1, sp, #488
    mov x2, #1
    bl hl_legacy_ts_val
    cbz x0, .Lhcc_bad
    cmp x0, #2
    b.eq 8f
    ldr x9, [sp, #488]
    ldr w10, [sp, #496]
    str x9, [x22, #(HRC_CMT + C_ORDER)]
    str w10, [x22, #(HRC_CMT + C_ORDER + 8)]
    b 8f

.Lhcc_bad:
    mov x9, #1
    str x9, [x22, #HRC_BAD]
8:  mov x0, #0
    b .Lhcc_ret
.Lhcc_iid_err:
    mov x0, x20
    ADDR x1, hl_t_comments
    mov x2, #hl_t_comments_len
    ADDR x3, hl_c_issue_id
    mov x4, #hl_c_issue_id_len
    mov x5, #0
    bl hl_set_leg_err
.Lhcc_aerr:
    mov x0, #1
    b .Lhcc_ret
.Lhcc_nm:
    mov x0, #NOT_MINE
.Lhcc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #512
    ret

// hl_decode_one_issue(x0=HL_CTX *hl, x1=DB_VAL *vals, x2=ncols_decoded, x3=STR *id_str) -> ISSUE * (or 0 if unreadable)
// Matches schema_heal.rs::decode_issue over all TIMESTAMP_FIELDS, BOOL_FIELDS, INT_FIELDS, STRING_FIELDS,
// plus validates and attaches owned labels, dependencies, and comments!
.p2align 2
hl_decode_one_issue:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  DATE tmp
    // [sp, #112]:      i64 tmp_int / u64 tmp_bool
    // [sp, #120]:      u64 has_title, [sp, #128]: has_status, [sp, #136]: has_created, [sp, #144]: has_updated
    // [sp, #152]:      u64 unreadable_flag
    // [sp, #160]:      STR *id_str
    mov x19, x0                     // hl
    mov x20, x1                     // vals
    mov x21, x2                     // ncols_decoded
    str x3, [sp, #160]
    stp xzr, xzr, [sp, #120]
    stp xzr, xzr, [sp, #136]
    str xzr, [sp, #152]

    // Allocate ISSUE (640B) with defaults: priority=2, issue_type="task", source_repo="."
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // ISSUE *iss
    mov w9, #2
    str w9, [x22, #I_PRIORITY]
    ADDR x9, hl_s_task
    mov x10, #hl_s_task_len
    stp x9, x10, [x22, #I_TYPE]
    ADDR x9, hl_s_dot
    mov x10, #1
    stp x9, x10, [x22, #I_SOURCE_REPO]

    // Walk every column in HL_CUR_COLS (0..min(col_count, ncols_decoded))
    ldp x23, x24, [x19, #(HL_CUR_COLS + HV_P)]
    cmp x21, x24
    csel x24, x21, x24, lo
    mov x25, #0                     // col idx
.Lhdi_loop:
    cmp x25, x24
    b.hs .Lhdi_post_cols
    mov x9, #DV_SIZE
    madd x26, x25, x9, x20          // DB_VAL *v
    ldr x9, [x26, #DV_TYPE]
    cbz x9, .Lhdi_next              // NULL -> skip
    mov x9, #HC_SIZE
    madd x10, x25, x9, x23
    ldp x27, x28, [x10, #HC_NAME]   // col name p, n

    // ---- Helper macro for matching column name ----
    // 1. TIMESTAMP_FIELDS: created_at, updated_at, closed_at, due_at, defer_until, deleted_at, compacted_at
    mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_created_at
    mov x3, #hl_c_created_at_len
    bl hl_str_eq_ci
    cbz x0, 101f
    mov x0, x26
    add x1, sp, #96
    mov x2, #0                      // required (empty invalid!)
    bl hl_legacy_ts_val
    cmp x0, #1
    b.ne .Lhdi_unr
    ldr x9, [sp, #96]
    ldr w10, [sp, #104]
    str x9, [x22, #I_CREATED_SEC]
    str w10, [x22, #I_CREATED_NS]
    mov x9, #1
    str x9, [sp, #136]
    b .Lhdi_next

101: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_updated_at
    mov x3, #hl_c_updated_at_len
    bl hl_str_eq_ci
    cbz x0, 102f
    mov x0, x26
    add x1, sp, #96
    mov x2, #0
    bl hl_legacy_ts_val
    cmp x0, #1
    b.ne .Lhdi_unr
    ldr x9, [sp, #96]
    ldr w10, [sp, #104]
    str x9, [x22, #I_UPDATED_SEC]
    str w10, [x22, #I_UPDATED_NS]
    mov x9, #1
    str x9, [sp, #144]
    b .Lhdi_next

102: // Optional timestamps: store normalized RFC3339 into I_CLOSED_AT/I_DUE_AT/I_DEFER_UNTIL/I_DELETED_AT/I_COMPACTED_AT
    mov x9, #0
    mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_closed_at
    mov x3, #hl_c_closed_at_len
    bl hl_str_eq_ci
    cbz x0, 103f
    mov x9, #I_CLOSED_AT
    b 107f
103: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_due_at
    mov x3, #hl_c_due_at_len
    bl hl_str_eq_ci
    cbz x0, 104f
    mov x9, #I_DUE_AT
    b 107f
104: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_defer_until
    mov x3, #hl_c_defer_until_len
    bl hl_str_eq_ci
    cbz x0, 105f
    mov x9, #I_DEFER_UNTIL
    b 107f
105: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_deleted_at
    mov x3, #hl_c_deleted_at_len
    bl hl_str_eq_ci
    cbz x0, 106f
    mov x9, #I_DELETED_AT
    b 107f
106: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_compacted_at
    mov x3, #hl_c_compacted_at_len
    bl hl_str_eq_ci
    cbz x0, 200f
    mov x9, #I_COMPACTED_AT
107: str x9, [sp, #112]             // save offset
    mov x0, x26
    add x1, sp, #96
    mov x2, #1                      // optional: empty text allowed (returns 2)
    bl hl_legacy_ts_val
    cbz x0, .Lhdi_unr
    cmp x0, #2
    b.eq .Lhdi_next
    // Format DATE into arena STR at iss + offset
    add x0, sp, #96
    ldr x9, [sp, #112]
    add x1, x22, x9
    bl SYM(date_format_chrono)
    b .Lhdi_next

200: // 2. BOOL_FIELDS: ephemeral, pinned, is_template, bypassed_policy
    mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_ephemeral
    mov x3, #hl_c_ephemeral_len
    bl hl_str_eq_ci
    cbz x0, 201f
    mov x0, x26
    add x1, sp, #112
    bl hl_legacy_bool_val
    cbz x0, .Lhdi_unr
    ldr x9, [sp, #112]
    cbz x9, .Lhdi_next
    ldr w10, [x22, #I_BITS]
    orr w10, w10, #IB_WISP
    str w10, [x22, #I_BITS]
    b .Lhdi_next
201: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_pinned
    mov x3, #hl_c_pinned_len
    bl hl_str_eq_ci
    cbz x0, 202f
    mov x0, x26
    add x1, sp, #112
    bl hl_legacy_bool_val
    cbz x0, .Lhdi_unr
    ldr x9, [sp, #112]
    cbz x9, .Lhdi_next
    ldr w10, [x22, #I_BITS]
    orr w10, w10, #IB_PINNED
    str w10, [x22, #I_BITS]
    b .Lhdi_next
202: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_is_template
    mov x3, #hl_c_is_template_len
    bl hl_str_eq_ci
    cbz x0, 203f
    mov x0, x26
    add x1, sp, #112
    bl hl_legacy_bool_val
    cbz x0, .Lhdi_unr
    ldr x9, [sp, #112]
    cbz x9, .Lhdi_next
    ldr w10, [x22, #I_BITS]
    orr w10, w10, #IB_TEMPLATE
    str w10, [x22, #I_BITS]
    b .Lhdi_next
203: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_bypassed_policy
    mov x3, #hl_c_bypassed_policy_len
    bl hl_str_eq_ci
    cbz x0, 300f
    mov x0, x26
    add x1, sp, #112
    bl hl_legacy_bool_val
    cbz x0, .Lhdi_unr
    b .Lhdi_next

300: // 3. INT_FIELDS: priority (i32), estimated_minutes (i32), compaction_level (i32), original_size (i32)
    mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_priority
    mov x3, #hl_c_priority_len
    bl hl_str_eq_ci
    cbz x0, 301f
    mov x0, x26
    add x1, sp, #112
    mov x2, #0                      // priority does NOT allow empty text!
    bl hl_legacy_int_val
    cmp x0, #1
    b.ne .Lhdi_unr
    ldr x9, [sp, #112]
    sxtw x10, w9
    cmp x9, x10
    b.ne .Lhdi_unr
    str w9, [x22, #I_PRIORITY]
    b .Lhdi_next
301: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_estimated_minutes
    mov x3, #hl_c_estimated_minutes_len
    bl hl_str_eq_ci
    cbz x0, 302f
    mov x0, x26
    add x1, sp, #112
    mov x2, #1                      // allow empty text
    bl hl_legacy_int_val
    cbz x0, .Lhdi_unr
    cmp x0, #2
    b.eq .Lhdi_next
    ldr x9, [sp, #112]
    // Check fits in i32
    sxtw x10, w9
    cmp x9, x10
    b.ne .Lhdi_unr
    str x9, [x22, #I_MINUTES]
    ldr w10, [x22, #I_BITS]
    orr w10, w10, #IB_MINUTES
    str w10, [x22, #I_BITS]
    b .Lhdi_next
302: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_compaction_level
    mov x3, #hl_c_compaction_level_len
    bl hl_str_eq_ci
    cbz x0, 303f
    mov x0, x26
    add x1, sp, #112
    mov x2, #1
    bl hl_legacy_int_val
    cbz x0, .Lhdi_unr
    cmp x0, #2
    b.eq .Lhdi_next
    ldr x9, [sp, #112]
    sxtw x10, w9
    cmp x9, x10
    b.ne .Lhdi_unr
    str x9, [x22, #I_COMPACTION]
    b .Lhdi_next
303: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_original_size
    mov x3, #hl_c_original_size_len
    bl hl_str_eq_ci
    cbz x0, 400f
    mov x0, x26
    add x1, sp, #112
    mov x2, #1
    bl hl_legacy_int_val
    cbz x0, .Lhdi_unr
    cmp x0, #2
    b.eq .Lhdi_next
    ldr x9, [sp, #112]
    sxtw x10, w9
    cmp x9, x10
    b.ne .Lhdi_unr
    str x9, [x22, #I_ORIGINAL_SIZE]
    ldr w9, [x22, #I_BITS]
    orr w9, w9, #(1 << HL_IB_ORIG_SZ_BIT)
    str w9, [x22, #I_BITS]
    b .Lhdi_next

400: // 4. STRING_FIELDS (25 columns): value MUST be DB_VAL_TEXT!
    // Check special STRING_FIELDS first: id, title, status, issue_type, bypass_reason
    mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_id
    mov x3, #hl_c_id_len
    bl hl_str_eq_ci
    cbz x0, 401f
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr
    ldp x9, x10, [x26, #DV_PTR]
    stp x9, x10, [x22, #I_ID]
    b .Lhdi_next

401: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_title
    mov x3, #hl_c_title_len
    bl hl_str_eq_ci
    cbz x0, 402f
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr
    ldp x9, x10, [x26, #DV_PTR]
    stp x9, x10, [x22, #I_TITLE]
    mov x9, #1
    str x9, [sp, #120]
    b .Lhdi_next

402: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_status
    mov x3, #hl_c_status_len
    bl hl_str_eq_ci
    cbz x0, 403f
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr
    ldp x0, x1, [x26, #DV_PTR]
    cbz x1, .Lhdi_next              // empty status skipped -> serde default? Wait: status has default "open" in Issue!
    add x2, x22, #I_STATUS
    bl SYM(policy_norm_status)
    mov x9, #1
    str x9, [sp, #128]
    b .Lhdi_next

403: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_issue_type
    mov x3, #hl_c_issue_type_len
    bl hl_str_eq_ci
    cbz x0, 404f
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr
    ldp x0, x1, [x26, #DV_PTR]
    cbz x1, .Lhdi_next
    add x2, x22, #I_TYPE
    bl SYM(policy_uni_lower)
    b .Lhdi_next

404: mov x0, x27
    mov x1, x28
    ADDR x2, hl_c_bypass_reason
    mov x3, #hl_c_bypass_reason_len
    bl hl_str_eq_ci
    cbz x0, 405f
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr
    b .Lhdi_next

405: // Table-driven lookup for remaining 20 STRING_FIELDS!
    ADDR x0, hl_str_col_tbl
    mov x1, x27
    mov x2, x28
    bl hl_match_str_col
    tbnz x0, #63, .Lhdi_next        // non-STRING_FIELDS column (e.g. content_hash, extra legacy col) -> ignored by decode_issue
    ldr x9, [x26, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhdi_unr                  // non-NULL non-TEXT in STRING_FIELDS (e.g. BLOB agent_context!) -> Unreadable!
    ldp x9, x10, [x26, #DV_PTR]
    cbz x10, .Lhdi_next             // empty string skipped (same as None for norm())
    add x11, x22, x0
    stp x9, x10, [x11]

.Lhdi_next:
    add x25, x25, #1
    b .Lhdi_loop

.Lhdi_post_cols:
    // Required Issue fields: title, created_at, updated_at! (status defaults to "open" if empty/absent)
    ldr x9, [sp, #120]
    cbz x9, .Lhdi_unr
    ldr x9, [sp, #136]
    cbz x9, .Lhdi_unr
    ldr x9, [sp, #144]
    cbz x9, .Lhdi_unr
    ldr x9, [sp, #128]
    cbnz x9, 500f
    ADDR x9, hl_s_open
    mov x10, #4
    stp x9, x10, [x22, #I_STATUS]

500: // Collect owned labels, dependencies, comments for this issue (mark them used=1, check HRD_BAD/HRC_BAD!)
    ldr x26, [sp, #160]             // STR *id_str
    // 5a. Labels
    ldp x23, x24, [x19, #(HL_LABELS_VEC + HV_P)]
    mov x25, #0
    mov x27, #0                     // count
501: cmp x25, x24
    b.hs 502f
    mov x9, #HRL_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #HRL_IID]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5015f
    mov x9, #1
    str x9, [x28, #HRL_USED]
    add x27, x27, #1
5015: add x25, x25, #1
    b 501b
502: cbz x27, 510f
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    str x0, [x22, #I_LABELS]
    str w27, [x22, #I_NLABELS]
    mov x21, x0
    mov x25, #0
503: cmp x25, x24
    b.hs 510f
    mov x9, #HRL_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #HRL_IID]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5035f
    ldp x9, x10, [x28, #HRL_VAL]
    stp x9, x10, [x21], #16
5035: add x25, x25, #1
    b 503b

510: // 5b. Dependencies
    ldp x23, x24, [x19, #(HL_DEPS_VEC + HV_P)]
    mov x25, #0
    mov x27, #0
511: cmp x25, x24
    b.hs 512f
    mov x9, #HRD_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #(HRD_DEP + D_ISSUE_ID)]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5115f
    mov x9, #1
    str x9, [x28, #HRD_USED]
    ldr x9, [x28, #HRD_BAD]
    cbz x9, 5112f
    mov x9, #1
    str x9, [sp, #152]              // mark unreadable AFTER consuming all owned rows (so not double-counted as orphan!)
5112: add x27, x27, #1
5115: add x25, x25, #1
    b 511b
512: cbz x27, 520f
    lsl x0, x27, #7                 // DEP_SIZE = 128
    bl SYM(arena_alloc)
    str x0, [x22, #I_DEPS]
    str w27, [x22, #I_NDEPS]
    mov x21, x0
    mov x25, #0
513: cmp x25, x24
    b.hs 520f
    mov x9, #HRD_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #(HRD_DEP + D_ISSUE_ID)]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5135f
    mov x0, x21
    mov x1, x28
    mov x2, #DEP_SIZE
    bl hl_memcpy
    // Fill fallback created_at from issue if sentinel INT64_MIN
    ldr x9, [x21, #D_CREATED_SEC]
    mov x10, #0x8000000000000000
    cmp x9, x10
    b.ne 5134f
    ldr x9, [x22, #I_CREATED_SEC]
    ldr w10, [x22, #I_CREATED_NS]
    str x9, [x21, #D_CREATED_SEC]
    str w10, [x21, #D_CREATED_NS]
5134: add x21, x21, #DEP_SIZE
5135: add x25, x25, #1
    b 513b

520: // 5c. Comments
    ldp x23, x24, [x19, #(HL_CMTS_VEC + HV_P)]
    mov x25, #0
    mov x27, #0
521: cmp x25, x24
    b.hs 522f
    mov x9, #HRC_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #(HRC_CMT + C_ISSUE_ID)]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5215f
    mov x9, #1
    str x9, [x28, #HRC_USED]
    ldr x9, [x28, #HRC_BAD]
    cbz x9, 5212f
    mov x9, #1
    str x9, [sp, #152]
5212: add x27, x27, #1
5215: add x25, x25, #1
    b 521b
522: cbz x27, 530f
    mov x9, #COMMENT_SIZE
    mul x0, x27, x9
    bl SYM(arena_alloc)
    str x0, [x22, #I_COMMENTS]
    str w27, [x22, #I_NCOMMENTS]
    mov x21, x0
    mov x25, #0
523: cmp x25, x24
    b.hs 530f
    mov x9, #HRC_SIZE
    madd x28, x25, x9, x23
    ldp x0, x1, [x28, #(HRC_CMT + C_ISSUE_ID)]
    ldp x2, x3, [x26]
    bl hl_str_eq
    cbz x0, 5235f
    mov x0, x21
    mov x1, x28
    mov x2, #COMMENT_SIZE
    bl hl_memcpy
    ldr x9, [x21, #C_ORDER]
    mov x10, #0x8000000000000000
    cmp x9, x10
    b.ne 5234f
    ldr x9, [x22, #I_CREATED_SEC]
    ldr w10, [x22, #I_CREATED_NS]
    str x9, [x21, #C_ORDER]
    str w10, [x21, #(C_ORDER + 8)]
5234: add x21, x21, #COMMENT_SIZE
5235: add x25, x25, #1
    b 523b

530: ldr x9, [sp, #152]
    cbnz x9, .Lhdi_ret0
    mov x0, x22
    b .Lhdi_ret

.Lhdi_unr:
    // Still mark owned relations used so they are NOT falsely counted as orphan relations!
    mov x9, #1
    str x9, [sp, #152]
    b 500b

.Lhdi_ret0:
    mov x0, #0
.Lhdi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// Table of 20 remaining STRING_FIELDS -> ISSUE offset
RODATA
hl_s_open: .ascii "open"
RELRO
.p2align 3
hl_str_col_tbl:
    .quad hl_c_description,         hl_c_description_len,         I_DESCRIPTION
    .quad hl_c_design,              hl_c_design_len,              I_DESIGN
    .quad hl_c_acceptance_criteria, hl_c_acceptance_criteria_len, I_ACCEPTANCE
    .quad hl_c_prerequisites,       hl_c_prerequisites_len,       I_PREREQUISITES
    .quad hl_c_notes,               hl_c_notes_len,               I_NOTES
    .quad hl_c_assignee,            hl_c_assignee_len,            I_ASSIGNEE
    .quad hl_c_owner,               hl_c_owner_len,               I_OWNER
    .quad hl_c_created_by,          hl_c_created_by_len,          I_CREATED_BY
    .quad hl_c_close_reason,        hl_c_close_reason_len,        I_CLOSE_REASON
    .quad hl_c_closed_by_session,   hl_c_closed_by_session_len,   I_CLOSED_BY_SESSION
    .quad hl_c_external_ref,        hl_c_external_ref_len,        I_EXTERNAL_REF
    .quad hl_c_source_system,       hl_c_source_system_len,       I_SOURCE_SYSTEM
    .quad hl_c_source_repo,         hl_c_source_repo_len,         I_SOURCE_REPO
    .quad hl_c_source_repo_path,    hl_c_source_repo_path_len,    I_SOURCE_REPO_PATH
    .quad hl_c_agent_context,       hl_c_agent_context_len,       I_AGENT_CONTEXT
    .quad hl_c_deleted_by,          hl_c_deleted_by_len,          I_DELETED_BY
    .quad hl_c_delete_reason,       hl_c_delete_reason_len,       I_DELETE_REASON
    .quad hl_c_original_type,       hl_c_original_type_len,       I_ORIGINAL_TYPE
    .quad hl_c_compacted_at_commit, hl_c_compacted_at_commit_len, I_COMPACTED_AT_COMMIT
    .quad hl_c_sender,              hl_c_sender_len,              I_SENDER
    .quad 0, 0, 0
TEXT

// hl_match_str_col(x0=tbl, x1=name_p, x2=name_n) -> ISSUE offset or -1
.p2align 2
hl_match_str_col:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  ldr x2, [x19, #0]
    cbz x2, 9f
    ldr x3, [x19, #8]
    mov x0, x20
    mov x1, x21
    bl hl_str_eq_ci
    cbnz x0, 2f
    add x19, x19, #24
    b 1b
2:  ldr x0, [x19, #16]
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_issues_cb(x0=DB_ROW*, x1=HL_CTX *hl) -> 0 ok, 1 audit_err, NOT_MINE corrupt
.p2align 2
hl_issues_cb:
    sub sp, sp, #1600
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #96..1535]: DB_VAL[60] (1440B)
    // [sp, #1536]:     u64 ncols_decoded
    // [sp, #1544..1559]: STR id_str
    mov x19, x0
    mov x20, x1
    add x0, sp, #96
    mov x1, #(60 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #96
    mov x2, #60
    add x3, sp, #1536
    bl SYM(record_decode)
    cbnz x0, .Lhic_nm

    // Required id column (must be nonempty non-blank TEXT)
    add x0, x20, #HL_CUR_COLS
    ADDR x1, hl_c_id
    mov x2, #hl_c_id_len
    bl hl_col_find
    tbnz x0, #63, .Lhic_id_err
    cmp x0, #60
    b.hs .Lhic_id_err
    mov x9, #DV_SIZE
    add x10, sp, #96
    madd x21, x0, x9, x10
    ldr x9, [x21, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lhic_id_err
    ldp x0, x1, [x21, #DV_PTR]
    add x9, sp, #1544
    stp x0, x1, [x9]
    bl hl_is_blank_utf8
    cbnz x0, .Lhic_id_err

    // Duplicate ID check across already-read issues
    ldp x22, x23, [x20, #(HL_ISS_VEC + HV_P)]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    add x9, x22, x24, lsl #5        // HLI_SIZE = 32
    ldp x0, x1, [x9, #HLI_ID]
    add x10, sp, #1544
    ldp x2, x3, [x10]
    bl hl_str_eq
    cbnz x0, .Lhic_dup_err
    add x24, x24, #1
    b 1b

2:  // Decode full issue + owned relations
    mov x0, x20
    add x1, sp, #96
    ldr x2, [sp, #1536]
    add x3, sp, #1544
    bl hl_decode_one_issue
    mov x21, x0                     // ISSUE * or 0 (unreadable)

    add x0, x20, #HL_ISS_VEC
    mov x1, #HLI_SIZE
    bl hl_vec_push
    add x11, sp, #1544
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #HLI_ID]
    str x21, [x0, #HLI_ISS]
    mov x0, #0
    b .Lhic_ret

.Lhic_id_err:
    mov x0, x20
    ADDR x1, hl_t_issues
    mov x2, #hl_t_issues_len
    ADDR x3, hl_c_id
    mov x4, #hl_c_id_len
    mov x5, #0
    bl hl_set_leg_err
    mov x0, #1
    b .Lhic_ret
.Lhic_dup_err:
    ADDR x9, hl_leg_dup_id
    mov x10, #hl_leg_dup_id_len
    stp x9, x10, [x20, #HL_AUDIT_ERR]
    mov x0, #1
    b .Lhic_ret
.Lhic_nm:
    mov x0, #NOT_MINE
.Lhic_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1600
    ret

// ============================================================================
// SECTION 5B: Content Equivalence (schema_heal.rs::issues_equivalent) & Audit Driver
// ============================================================================

// hl_date_micros(x0=sec, w1=ns) -> x0 = sec * 1_000_000 + ns / 1000
.p2align 2
hl_date_micros:
    movz x9, #0x4240
    movk x9, #0x000F, lsl #16       // 1_000_000
    mul x10, x0, x9
    uxtw x11, w1
    mov x12, #1000
    udiv x11, x11, x12
    add x0, x10, x11
    ret

// hl_opt_ts_eq(x0=STR *db_ts, x1=const ISSUE *jl_iss, x2=offset) -> 1 if opt_micros match, else 0
.p2align 2
hl_opt_ts_eq:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR jl_s
    // [sp, #48..63]: DATE d1
    // [sp, #64..79]: DATE d2
    mov x19, x0                     // db_ts STR*
    mov x0, x1
    mov x1, x2
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldr x9, [x19, #8]               // db_ts.n
    ldr x10, [sp, #40]              // jl_s.n
    cbnz x9, 1f
    cbnz x10, 9f
    mov x0, #1                      // both absent
    b 10f
1:  cbz x10, 9f
    ldp x0, x1, [x19]
    add x2, sp, #48
    bl SYM(date_parse_rfc3339)
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    add x2, sp, #64
    bl SYM(date_parse_rfc3339)
    cbnz x0, 9f
    ldr x0, [sp, #48]
    ldr w1, [sp, #56]
    bl hl_date_micros
    mov x20, x0
    ldr x0, [sp, #64]
    ldr w1, [sp, #72]
    bl hl_date_micros
    cmp x20, x0
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hl_norm_str_eq(x0=const ISSUE *db_iss, x1=const ISSUE *jl_iss, x2=offset) -> 1 if norm(db) == norm(jl)
.p2align 2
hl_norm_str_eq:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR jl_s
    add x19, x0, x2                 // db STR*
    mov x0, x1
    mov x1, x2
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [x19]
    ldp x2, x3, [sp, #32]
    cbnz x1, 1f
    cmp x3, #0
    cset x0, eq
    b 10f
1:  cbz x3, 9f
    bl hl_str_eq
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_dep_eq(x0=const DEP *d1, x1=const DEP *d2) -> 1 if dependency_payload_key(d1) == dependency_payload_key(d2)
.p2align 2
hl_dep_eq:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR t2_low
    // [sp, #48..63]: STR m1
    // [sp, #64..79]: STR m2
    mov x19, x0                     // d1 (db)
    mov x20, x1                     // d2 (jsonl)
    // created_at exact (sec & ns)
    ldr x9, [x19, #D_CREATED_SEC]
    ldr x10, [x20, #D_CREATED_SEC]
    cmp x9, x10
    b.ne 9f
    ldr w9, [x19, #D_CREATED_NS]
    ldr w10, [x20, #D_CREATED_NS]
    cmp w9, w10
    b.ne 9f
    // issue_id
    ldp x0, x1, [x19, #D_ISSUE_ID]
    ldp x2, x3, [x20, #D_ISSUE_ID]
    bl hl_str_eq
    cbz x0, 9f
    // depends_on_id
    ldp x0, x1, [x19, #D_TARGET]
    ldp x2, x3, [x20, #D_TARGET]
    bl hl_str_eq
    cbz x0, 9f
    // dep_type (lowercase d2.type for comparison)
    ldp x0, x1, [x20, #D_TYPE]
    cbnz x1, 1f
    ADDR x9, hl_s_blocks
    mov x10, #hl_s_blocks_len
    stp x9, x10, [sp, #32]
    b 2f
1:  add x2, sp, #32
    bl SYM(policy_uni_lower)
2:  ldp x0, x1, [x19, #D_TYPE]
    ldp x2, x3, [sp, #32]
    bl hl_str_eq
    cbz x0, 9f
    // norm(created_by)
    ldp x0, x1, [x19, #D_CREATED_BY]
    ldp x2, x3, [x20, #D_CREATED_BY]
    cbnz x1, 3f
    cbnz x3, 9f
    b 4f
3:  cbz x3, 9f
    bl hl_str_eq
    cbz x0, 9f
4:  // metadata: trimmed empty -> "{}"
    ldp x0, x1, [x19, #D_METADATA]
    add x2, sp, #48
    bl hl_trim_ascii
    ldr x9, [sp, #56]
    cbnz x9, 41f
    ADDR x9, hl_s_empty_obj
    mov x10, #2
    stp x9, x10, [sp, #48]
41: ldp x0, x1, [x20, #D_METADATA]
    add x2, sp, #64
    bl hl_trim_ascii
    ldr x9, [sp, #72]
    cbnz x9, 42f
    ADDR x9, hl_s_empty_obj
    mov x10, #2
    stp x9, x10, [sp, #64]
42: ldp x0, x1, [sp, #48]
    ldp x2, x3, [sp, #64]
    bl hl_str_eq
    cbz x0, 9f
    // norm(thread_id)
    ldp x0, x1, [x19, #D_THREAD]
    ldp x2, x3, [x20, #D_THREAD]
    cbnz x1, 5f
    cmp x3, #0
    cset x0, eq
    b 10f
5:  cbz x3, 9f
    bl hl_str_eq
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// hl_cmt_eq(x0=const COMMENT *c1, x1=const COMMENT *c2) -> 1 if Comment::sync_key(c1) == Comment::sync_key(c2)
.p2align 2
hl_cmt_eq:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    // C_ORDER holds sec (i64) at +0, ns (u32) at +8 for both db-decoded and jsonl_read!
    ldr x9, [x19, #C_ORDER]
    ldr x10, [x20, #C_ORDER]
    cmp x9, x10
    b.ne 9f
    ldr w9, [x19, #(C_ORDER + 8)]
    ldr w10, [x20, #(C_ORDER + 8)]
    cmp w9, w10
    b.ne 9f
    ldp x0, x1, [x19, #C_ISSUE_ID]
    ldp x2, x3, [x20, #C_ISSUE_ID]
    bl hl_str_eq
    cbz x0, 9f
    ldp x0, x1, [x19, #C_AUTHOR]
    ldp x2, x3, [x20, #C_AUTHOR]
    bl hl_str_eq
    cbz x0, 9f
    ldp x0, x1, [x19, #C_TEXT]
    ldp x2, x3, [x20, #C_TEXT]
    bl hl_str_eq
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

RODATA
.p2align 3
hl_eq_str_offs:
    .quad I_TITLE, I_DESCRIPTION, I_DESIGN, I_ACCEPTANCE, I_PREREQUISITES, I_NOTES
    .quad I_ASSIGNEE, I_OWNER, I_CREATED_BY, I_CLOSE_REASON, I_CLOSED_BY_SESSION
    .quad I_EXTERNAL_REF, I_SOURCE_SYSTEM, I_AGENT_CONTEXT, I_DELETED_BY
    .quad I_DELETE_REASON, I_ORIGINAL_TYPE, I_COMPACTED_AT_COMMIT, I_SENDER
    .quad -1
hl_eq_ts_offs:
    .quad I_CLOSED_AT, I_DUE_AT, I_DEFER_UNTIL, I_DELETED_AT, I_COMPACTED_AT
    .quad -1
TEXT

// hl_issues_equivalent(x0=const ISSUE *db_iss, x1=const ISSUE *jl_iss, x2=i64 jl_raw_upd_micros, x3=u64 jl_has_orig_sz) -> 1 if equivalent, else 0
// Exact match to schema_heal.rs::issues_equivalent!
.p2align 2
hl_issues_equivalent:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   STR s1
    // [sp, #96..111]:  STR s2
    // [sp, #120]:      jl_raw_upd_micros
    // [sp, #128]:      jl_has_orig_sz
    mov x19, x0                     // db_iss
    mov x20, x1                     // jl_iss
    stp x2, x3, [sp, #120]

    // 1. Numeric/bool scalar fields: priority, estimated_minutes, compaction_level, original_size (Option<i64>), ephemeral, pinned, is_template
    ldr w9, [x19, #I_PRIORITY]
    ldr w10, [x20, #I_PRIORITY]
    cmp w9, w10
    b.ne .Lhie_no
    ldr w9, [x19, #I_BITS]
    ldr w10, [x20, #I_BITS]
    and w11, w9, #(IB_PINNED | IB_TEMPLATE | IB_WISP | IB_MINUTES)
    and w12, w10, #(IB_PINNED | IB_TEMPLATE | IB_WISP | IB_MINUTES)
    cmp w11, w12
    b.ne .Lhie_no
    tbz w11, #3, 1f                 // IB_MINUTES
    ldr x9, [x19, #I_MINUTES]
    ldr x10, [x20, #I_MINUTES]
    cmp x9, x10
    b.ne .Lhie_no
1:  ldr x9, [x19, #I_COMPACTION]
    ldr x10, [x20, #I_COMPACTION]
    cmp x9, x10
    b.ne .Lhie_no
    // original_size: Option<i64> (bit 31 of db_iss.I_BITS vs jl_has_orig_sz)
    ldr w9, [x19, #I_BITS]
    lsr w9, w9, #HL_IB_ORIG_SZ_BIT
    ldr x10, [sp, #128]
    cmp x9, x10
    b.ne .Lhie_no
    cbz x9, 15f
    ldr x9, [x19, #I_ORIGINAL_SIZE]
    ldr x10, [x20, #I_ORIGINAL_SIZE]
    cmp x9, x10
    b.ne .Lhie_no
15:

    // 2. created_at and updated_at micros (unclamped raw updated_at for JSONL!)
    ldr x0, [x19, #I_CREATED_SEC]
    ldr w1, [x19, #I_CREATED_NS]
    bl hl_date_micros
    mov x21, x0
    ldr x0, [x20, #I_CREATED_SEC]
    ldr w1, [x20, #I_CREATED_NS]
    bl hl_date_micros
    cmp x21, x0
    b.ne .Lhie_no

    ldr x0, [x19, #I_UPDATED_SEC]
    ldr w1, [x19, #I_UPDATED_NS]
    bl hl_date_micros
    ldr x10, [sp, #120]             // jl_raw_upd_micros
    cmp x0, x10
    b.ne .Lhie_no

    // 3. status (normalized) and issue_type (lowercased)
    mov x0, x20
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lhie_no
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl SYM(policy_norm_status)
    ldp x0, x1, [x19, #I_STATUS]
    ldp x2, x3, [sp, #96]
    bl hl_str_eq
    cbz x0, .Lhie_no

    mov x0, x20
    mov x1, #I_TYPE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lhie_no
    ldp x0, x1, [sp, #80]
    cbnz x1, 2f
    ADDR x9, hl_s_task
    mov x10, #hl_s_task_len
    stp x9, x10, [sp, #96]
    b 3f
2:  add x2, sp, #96
    bl SYM(policy_uni_lower)
3:  ldp x0, x1, [x19, #I_TYPE]
    ldp x2, x3, [sp, #96]
    bl hl_str_eq
    cbz x0, .Lhie_no

    // 4. source_repo (default ".")
    mov x0, x20
    mov x1, #I_SOURCE_REPO
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lhie_no
    ldp x2, x3, [sp, #80]
    cbnz x2, 4f
    ADDR x2, hl_s_dot
    mov x3, #1
4:  ldp x0, x1, [x19, #I_SOURCE_REPO]
    cbnz x0, 41f
    ADDR x0, hl_s_dot
    mov x1, #1
41: bl hl_str_eq
    cbz x0, .Lhie_no

    // 5. All 19 norm-compared string fields
    ADDR x21, hl_eq_str_offs
5:  ldr x2, [x21], #8
    tbnz x2, #63, 6f
    mov x0, x19
    mov x1, x20
    bl hl_norm_str_eq
    cbz x0, .Lhie_no
    b 5b

6:  // 6. All 5 optional timestamps (opt_micros)
    ADDR x21, hl_eq_ts_offs
61: ldr x2, [x21], #8
    tbnz x2, #63, 7f
    add x0, x19, x2
    mov x1, x20
    bl hl_opt_ts_eq
    cbz x0, .Lhie_no
    b 61b

7:  // 7. Labels: every db label must appear in jsonl.labels
    ldr w21, [x19, #I_NLABELS]
    cbz w21, 8f
    ldr x22, [x19, #I_LABELS]
    ldr w23, [x20, #I_NLABELS]
    ldr x24, [x20, #I_LABELS]
    mov x25, #0
71: cmp x25, x21
    b.hs 8f
    mov x26, #0
72: cmp x26, x23
    b.hs .Lhie_no
    add x9, x22, x25, lsl #4
    add x10, x24, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x10]
    bl hl_str_eq
    cbnz x0, 73f
    add x26, x26, #1
    b 72b
73: add x25, x25, #1
    b 71b

8:  // 8. Dependencies: multiset subset db.deps <= jsonl.deps
    ldr w21, [x19, #I_NDEPS]
    cbz w21, 9f
    ldr w23, [x20, #I_NDEPS]
    cmp w21, w23
    b.hi .Lhie_no
    // Allocate used[jl_ndeps] byte array
    mov x0, x23
    bl SYM(arena_alloc)
    str x0, [sp, #112]              // used_arr
    ldr x22, [x19, #I_DEPS]
    ldr x24, [x20, #I_DEPS]
    mov x25, #0
81: cmp x25, x21
    b.hs 9f
    mov x26, #0
82: cmp x26, x23
    b.hs .Lhie_no
    ldr x9, [sp, #112]
    ldrb w10, [x9, x26]
    cbnz w10, 825f
    add x0, x22, x25, lsl #7        // DEP_SIZE = 128
    add x1, x24, x26, lsl #7
    bl hl_dep_eq
    cbnz x0, 83f
825: add x26, x26, #1
    b 82b
83: ldr x9, [sp, #112]
    mov w10, #1
    strb w10, [x9, x26]
    add x25, x25, #1
    b 81b

9:  // 9. Comments: multiset subset db.comments <= jsonl.comments (by Comment::sync_key)
    ldr w21, [x19, #I_NCOMMENTS]
    cbz w21, .Lhie_yes
    ldr w23, [x20, #I_NCOMMENTS]
    cmp w21, w23
    b.hi .Lhie_no
    mov x0, x23
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    ldr x22, [x19, #I_COMMENTS]
    ldr x24, [x20, #I_COMMENTS]
    mov x25, #0
91: cmp x25, x21
    b.hs .Lhie_yes
    mov x26, #0
92: cmp x26, x23
    b.hs .Lhie_no
    ldr x9, [sp, #112]
    ldrb w10, [x9, x26]
    cbnz w10, 925f
    mov x9, #COMMENT_SIZE
    madd x0, x25, x9, x22
    madd x1, x26, x9, x24
    bl hl_cmt_eq
    cbnz x0, 93f
925: add x26, x26, #1
    b 92b
93: ldr x9, [sp, #112]
    mov w10, #1
    strb w10, [x9, x26]
    add x25, x25, #1
    b 91b

.Lhie_yes:
    mov x0, #1
    b .Lhie_ret
.Lhie_no:
    mov x0, #0
.Lhie_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// hl_dirty_has(x0=const HL_CTX *hl, x1=id_p, x2=id_n) -> 1 if dirty (or !have_dirty), else 0
.p2align 2
hl_dirty_has:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldr x9, [x0, #HL_HAVE_DIRTY]
    cbz x9, 8f                      // no dirty_issues table -> every differing row treated dirty!
    ldp x19, x20, [x0, #(HL_DIRTY_VEC + HV_P)]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    add x9, x19, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, x21
    mov x3, x22
    bl hl_str_eq
    cbnz x0, 8f
    add x23, x23, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 5C: General SQLite sqlite_master Validator + JSONL Audit Helpers
// ============================================================================

// hl_skip_sql_ws(x0=cur, x1=end) -> new cur skipping ASCII whitespace, `--...\n` and `/*...*/` comments
.p2align 2
hl_skip_sql_ws:
1:  cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #' '
    b.ls 2f
    cmp w9, #'-'
    b.ne 3f
    add x10, x0, #1
    cmp x10, x1
    b.hs 9f
    ldrb w11, [x10]
    cmp w11, #'-'
    b.ne 9f
    add x0, x0, #2
11: cmp x0, x1
    b.hs 9f
    ldrb w9, [x0], #1
    cmp w9, #10
    b.ne 11b
    b 1b
3:  cmp w9, #'/'
    b.ne 9f
    add x10, x0, #1
    cmp x10, x1
    b.hs 9f
    ldrb w11, [x10]
    cmp w11, #'*'
    b.ne 9f
    add x0, x0, #2
31: add x10, x0, #1
    cmp x10, x1
    b.hs 32f
    ldrb w9, [x0]
    ldrb w11, [x10]
    cmp w9, #'*'
    b.ne 315f
    cmp w11, #'/'
    b.ne 315f
    add x0, x0, #2
    b 1b
315: add x0, x0, #1
    b 31b
32: mov x0, x1
    b 9f
2:  add x0, x0, #1
    b 1b
9:  ret

// hl_match_kw_tbl(x0=p, x1=n, x2=tbl) -> 1 if (p,n) matches any uppercase entry in length-prefixed tbl (ci), else 0. Leaf.
.p2align 2
hl_match_kw_tbl:
1:  ldrb w3, [x2], #1
    cbz w3, 8f
    cmp x1, x3
    b.ne 3f
    mov x4, #0
2:  cmp x4, x3
    b.hs 7f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    sub w7, w5, #'a'
    cmp w7, #26
    b.hs 21f
    sub w5, w5, #32
21: cmp w5, w6
    b.ne 3f
    add x4, x4, #1
    b 2b
3:  add x2, x2, x3
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// hl_is_reserved_sql_kw(x0=p, x1=n) -> 1 if reserved SQL keyword (rejected unquoted by fsqlite-parser), else 0. Leaf.
.p2align 2
hl_is_reserved_sql_kw:
    ADDR x2, hl_res_kw_tbl
    b hl_match_kw_tbl

// hl_is_col_constraint_kw(x0=p, x1=n) -> 1 if column-constraint starter keyword, else 0. Leaf.
.p2align 2
hl_is_col_constraint_kw:
    ADDR x2, hl_col_con_kw_tbl
    b hl_match_kw_tbl

// hl_read_sql_ident_nonres(x0=cur, x1=end, x2=STR *out) -> new cur (or 0 on failure/reserved bare kw)
// Quoted identifiers ("...", `...`, [...]) are always accepted; unquoted identifiers reject reserved SQL keywords.
.p2align 2
hl_read_sql_ident_nonres:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x0, x1
    b.hs 9f
    ldrb w19, [x0]                  // save first char to know if quoted
    mov x20, x2                     // STR *out
    bl hl_read_sql_ident
    cbz x0, 9f
    mov x21, x0                     // next cur
    cmp w19, #'"'
    b.eq 8f
    cmp w19, #'`'
    b.eq 8f
    cmp w19, #'['
    b.eq 8f
    ldp x0, x1, [x20]
    bl hl_is_reserved_sql_kw
    cbnz x0, 9f
8:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_skip_sql_parens(x0=cur, x1=end) -> ptr past matching ')' (or 0 if unclosed). Leaf.
// Expects *cur == '('. Respects quotes (' " ` [ ]), `--...\n`, and `/*...*/`.
.p2align 2
hl_skip_sql_parens:
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'('
    b.ne 9f
    add x0, x0, #1
    mov x10, #1                     // depth
    mov x11, #0                     // quote char (0 or closing char)
1:  cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cbz x11, 2f
    cmp w9, w11
    b.ne 15f
    cmp w11, #']'
    b.eq 12f
    add x12, x0, #1
    cmp x12, x1
    b.hs 12f
    ldrb w13, [x12]
    cmp w13, w11
    b.ne 12f
    add x0, x0, #2
    b 1b
12: mov x11, #0
15: add x0, x0, #1
    b 1b
2:  cmp w9, #'-'
    b.ne 22f
    add x12, x0, #1
    cmp x12, x1
    b.hs 22f
    ldrb w13, [x12]
    cmp w13, #'-'
    b.ne 22f
    add x0, x0, #2
21: cmp x0, x1
    b.hs 9f
    ldrb w9, [x0], #1
    cmp w9, #10
    b.ne 21b
    b 1b
22: cmp w9, #'/'
    b.ne 24f
    add x12, x0, #1
    cmp x12, x1
    b.hs 24f
    ldrb w13, [x12]
    cmp w13, #'*'
    b.ne 24f
    add x0, x0, #2
23: add x12, x0, #1
    cmp x12, x1
    b.hs 9f
    ldrb w9, [x0]
    ldrb w13, [x12]
    cmp w9, #'*'
    b.ne 235f
    cmp w13, #'/'
    b.ne 235f
    add x0, x0, #2
    b 1b
235: add x0, x0, #1
    b 23b
24: cmp w9, #'\''
    b.eq 241f
    cmp w9, #'"'
    b.eq 241f
    cmp w9, #'`'
    b.eq 241f
    cmp w9, #'['
    b.ne 25f
    mov x11, #']'
    add x0, x0, #1
    b 1b
241: mov x11, x9
    add x0, x0, #1
    b 1b
25: cmp w9, #'('
    b.ne 26f
    add x10, x10, #1
    add x0, x0, #1
    b 1b
26: cmp w9, #')'
    b.ne 27f
    subs x10, x10, #1
    add x0, x0, #1
    cbz x10, 8f
    b 1b
27: add x0, x0, #1
    b 1b
8:  ret
9:  mov x0, #0
    ret

// hl_parse_autoindex_ordinal(x0=idx_p, x1=idx_n, x2=tbl_p, x3=tbl_n) -> ordinal (1..64), 0 if not canonical, or NOT_MINE for a greater one
// Matches `sqlite_autoindex_<tbl_name>_<positive_decimal_no_leading_zero>` case-insensitively (fsqlite-core-0.4.10).
.p2align 2
hl_parse_autoindex_ordinal:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // idx_p
    mov x20, x1                     // idx_n
    mov x21, x2                     // tbl_p
    mov x22, x3                     // tbl_n
    mov x9, #hl_s_auto_pfx_len
    add x10, x9, x22
    add x10, x10, #2                // min len: prefix + tbl + '_' + >=1 digit
    cmp x20, x10
    b.lo 9f
    // Check "sqlite_autoindex_" (ci)
    mov x0, x19
    mov x1, #hl_s_auto_pfx_len
    ADDR x2, hl_s_auto_pfx
    mov x3, #hl_s_auto_pfx_len
    bl hl_str_eq_ci
    cbz x0, 9f
    // Check tbl_name (ci)
    mov x9, #hl_s_auto_pfx_len
    add x0, x19, x9
    mov x1, x22
    mov x2, x21
    mov x3, x22
    bl hl_str_eq_ci
    cbz x0, 9f
    // Check '_'
    mov x9, #hl_s_auto_pfx_len
    add x9, x9, x22
    ldrb w10, [x19, x9]
    cmp w10, #'_'
    b.ne 9f
    add x9, x9, #1                  // start of digits
    // First digit must be '1'..'9' (rejects '0' and leading zeros)
    ldrb w10, [x19, x9]
    sub w11, w10, #'1'
    cmp w11, #9
    b.hs 9f
    mov x0, #0
1:  cmp x9, x20
    b.hs 8f
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.hs 9f
    mov x12, #10
    mul x0, x0, x12
    add x0, x0, x11
    cmp x0, #64
    b.hi 7f
    add x9, x9, #1
    b 1b
7:  add x9, x9, #1                  // digits to the end?
    cmp x9, x20
    b.hs 71f
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.hs 9f
    b 7b
71: mov x0, #NOT_MINE
    b 10f
8:  b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_count_table_autoindexes(x0=sql_p, x1=sql_n, x2=HVEC *cols) -> slot_count (0..63), or NOT_MINE (-1) on unsupported/error
// Exact port of fsqlite-core-0.4.10::implicit_autoindex_layout for ordinary ROWID tables.
.p2align 2
hl_count_table_autoindexes:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR tok
    // [sp, #112..127]: STR tok2
    // [sp, #128]:      u64 slots
    // [sp, #136]:      u64 int_col_mask (bit i = 1 iff col i has exact single-word INTEGER type)
    // [sp, #144]:      u64 col_idx
    // [sp, #152]:      HVEC *cols
    mov x19, x0                     // sql_p
    add x20, x0, x1                 // sql_end
    str x2, [sp, #152]
    str xzr, [sp, #128]
    str xzr, [sp, #136]
    str xzr, [sp, #144]

    // Find opening '(' of CREATE TABLE ... ( skipping whitespace, comments, and quoted table name
    mov x22, x19
.Lcta_find_lp:
    mov x0, x22
    mov x1, x20
    bl hl_skip_sql_ws
    mov x22, x0
    cmp x22, x20
    b.hs .Lcta_fail
    ldrb w9, [x22]
    cmp w9, #'('
    b.eq .Lcta_got_lp
    cmp w9, #'"'
    b.eq 11f
    cmp w9, #'`'
    b.eq 11f
    cmp w9, #'['
    b.ne 12f
    add x22, x22, #1
10: cmp x22, x20
    b.hs .Lcta_fail
    ldrb w9, [x22], #1
    cmp w9, #']'
    b.ne 10b
    b .Lcta_find_lp
11: mov w10, w9
    add x22, x22, #1
111: cmp x22, x20
    b.hs .Lcta_fail
    ldrb w9, [x22], #1
    cmp w9, w10
    b.ne 111b
    b .Lcta_find_lp
12: add x22, x22, #1
    b .Lcta_find_lp

.Lcta_got_lp:
    add x22, x22, #1                // cur inside '('
    mov x24, x22                    // item_start
    mov x25, #1                     // paren depth
    mov x26, #0                     // quote char (0, '\'', '"', '`', ']')

.Lcta_scan:
    cmp x22, x20
    b.hs .Lcta_fail
    ldrb w9, [x22]
    cbz x26, 21f
    cmp w9, w26
    b.ne 205f
    cmp w26, #']'
    b.eq 202f
    add x10, x22, #1
    cmp x10, x20
    b.hs 202f
    ldrb w11, [x10]
    cmp w11, w26
    b.ne 202f
    add x22, x22, #2
    b .Lcta_scan
202: mov x26, #0
205: add x22, x22, #1
    b .Lcta_scan
21: cmp w9, #'-'
    b.ne 22f
    add x10, x22, #1
    cmp x10, x20
    b.hs 22f
    ldrb w11, [x10]
    cmp w11, #'-'
    b.ne 22f
    add x22, x22, #2
211: cmp x22, x20
    b.hs .Lcta_fail
    ldrb w11, [x22], #1
    cmp w11, #10
    b.ne 211b
    b .Lcta_scan
22: cmp w9, #'/'
    b.ne 23f
    add x10, x22, #1
    cmp x10, x20
    b.hs 23f
    ldrb w11, [x10]
    cmp w11, #'*'
    b.ne 23f
    add x22, x22, #2
221: add x10, x22, #1
    cmp x10, x20
    b.hs .Lcta_fail
    ldrb w11, [x22]
    ldrb w12, [x10]
    cmp w11, #'*'
    b.ne 2215f
    cmp w12, #'/'
    b.eq 222f
2215: add x22, x22, #1
    b 221b
222: add x22, x22, #2
    b .Lcta_scan
23: cmp w9, #'\''
    b.eq 231f
    cmp w9, #'"'
    b.eq 231f
    cmp w9, #'`'
    b.eq 231f
    cmp w9, #'['
    b.ne 24f
    mov x26, #']'
    add x22, x22, #1
    b .Lcta_scan
231: mov x26, x9
    add x22, x22, #1
    b .Lcta_scan
24: cmp w9, #'('
    b.ne 25f
    add x25, x25, #1
    add x22, x22, #1
    b .Lcta_scan
25: cmp w9, #')'
    b.ne 26f
    sub x25, x25, #1
    cbz x25, .Lcta_item
    add x22, x22, #1
    b .Lcta_scan
26: cmp w9, #','
    b.ne 27f
    cmp x25, #1
    b.eq .Lcta_item
27: add x22, x22, #1
    b .Lcta_scan

.Lcta_item:
    // Process item [x24 .. x22); x22 = item_end, x25 = 0 if closing ')' else 1
    mov x0, x24
    mov x1, x22
    bl hl_skip_sql_ws
    mov x27, x0                     // cur inside item
    cmp x27, x22
    b.hs .Lcta_item_next
    ldrb w23, [x27]                 // first char of first token (to detect quoted vs bare)
    mov x0, x27
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0

    // Check if unquoted table constraint keyword (CONSTRAINT/PRIMARY/UNIQUE/CHECK/FOREIGN)
    cmp w23, #'"'
    b.eq .Lcta_col_def
    cmp w23, #'`'
    b.eq .Lcta_col_def
    cmp w23, #'['
    b.eq .Lcta_col_def
    ldp x0, x1, [sp, #96]
    bl hl_ddl_is_constraint
    cbz x0, .Lcta_col_def

    // ---- Table constraint ----
    // Optional: CONSTRAINT <name>
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_constraint
    mov x3, #10
    bl hl_str_eq_ci
    cbz x0, 31f
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident            // constraint name
    cbz x0, .Lcta_fail
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident            // actual constraint keyword
    cbz x0, .Lcta_fail
    mov x27, x0
31: ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_unique
    mov x3, #6
    bl hl_str_eq_ci
    cbz x0, 32f
    // Table UNIQUE (...) -> +1 slot
    ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    b .Lcta_item_next
32: ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_primary
    mov x3, #7
    bl hl_str_eq_ci
    cbz x0, .Lcta_item_next         // CHECK / FOREIGN -> 0 slots
    // Table PRIMARY KEY (...)
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_key
    mov x3, #hl_kw_key_len
    bl hl_str_eq_ci
    cbz x0, .Lcta_fail
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x27, x0
    cmp x27, x22
    b.hs .Lcta_fail
    ldrb w9, [x27]
    cmp w9, #'('
    b.ne .Lcta_fail
    add x27, x27, #1
    // Read first column in PRIMARY KEY (...)
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #96                 // tok = first col name
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    mov x28, #0                     // is_desc = 0
321: mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x27, x0
    cmp x27, x22
    b.hs .Lcta_fail
    ldrb w9, [x27]
    cmp w9, #','
    b.eq 325f                       // multi-column PK -> +1 slot
    cmp w9, #')'
    b.eq 324f                       // single-column PK -> check exact INTEGER & !DESC
    // Optional COLLATE <name> or ASC or DESC
    mov x0, x27
    mov x1, x22
    add x2, sp, #112
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    ldp x0, x1, [sp, #112]
    ADDR x2, hl_kw_desc
    mov x3, #hl_kw_desc_len
    bl hl_str_eq_ci
    cbz x0, 322f
    mov x28, #1
    b 321b
322: ldp x0, x1, [sp, #112]
    ADDR x2, hl_kw_asc
    mov x3, #hl_kw_asc_len
    bl hl_str_eq_ci
    cbnz x0, 321b
    ldp x0, x1, [sp, #112]
    ADDR x2, hl_kw_collate
    mov x3, #hl_kw_collate_len
    bl hl_str_eq_ci
    cbz x0, .Lcta_fail
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #112
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    b 321b
324: // Single-column table PRIMARY KEY (tok): rowid alias iff !is_desc && exact INTEGER col (and col_idx < 64)
    cbnz x28, 325f
    ldr x0, [sp, #152]              // HVEC *cols
    ldp x1, x2, [sp, #96]
    bl hl_col_find
    tbnz x0, #63, .Lcta_fail
    cmp x0, #64
    b.hs 325f
    ldr x9, [sp, #136]              // int_col_mask
    mov x10, #1
    lsl x10, x10, x0
    tst x9, x10
    b.ne .Lcta_item_next            // exact INTEGER PRIMARY KEY -> 0 slots!
325: ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    b .Lcta_item_next

.Lcta_col_def:
    // ---- Column definition ----
    // Parse optional type name words (stop at '(' or column-constraint kw or end)
    mov x23, #0                     // type_word_count
    mov x28, #0                     // bit 0: first_is_integer, bit 1: has_type_args
40: mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x27, x0
    cmp x27, x22
    b.hs 44f
    ldrb w9, [x27]
    cmp w9, #'('
    b.ne 41f
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_parens
    cbz x0, .Lcta_fail
    mov x27, x0
    orr x28, x28, #2                // has_type_args = 1
    b 44f
41: mov x21, x27                    // save before reading word
    ldrb w10, [x27]
    mov x0, x27
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, 44f
    mov x27, x0
    // Check if unquoted column-constraint keyword -> restore x27 and exit type loop
    ldrb w10, [x21]
    cmp w10, #'"'
    b.eq 42f
    cmp w10, #'`'
    b.eq 42f
    cmp w10, #'['
    b.eq 42f
    ldp x0, x1, [sp, #96]
    bl hl_is_col_constraint_kw
    cbz x0, 42f
    mov x27, x21
    b 44f
42: cbnz x23, 43f
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_integer
    mov x3, #hl_kw_integer_len
    bl hl_str_eq_ci
    cbz x0, 43f
    orr x28, x28, #1
43: add x23, x23, #1
    b 40b

44: // Compute exact_int = (type_word_count == 1 && x28 == 1) -> store in x23 (0 or 1)
    cmp x23, #1
    ccmp x28, #1, #0, eq
    cset x23, eq
    ldr x9, [sp, #144]              // col_idx
    cbz x23, 445f
    cmp x9, #64
    b.hs 445f
    ldr x10, [sp, #136]
    mov x11, #1
    lsl x11, x11, x9
    orr x10, x10, x11
    str x10, [sp, #136]
445: add x9, x9, #1
    str x9, [sp, #144]

    // Scan column constraints in [x27 .. x22)
45: mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x27, x0
    cmp x27, x22
    b.hs .Lcta_item_next
    ldrb w9, [x27]
    cmp w9, #'('
    b.ne 46f
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_parens
    cbz x0, .Lcta_fail
    mov x27, x0
    b 45b
46: cmp w9, #'\''
    b.eq 461f
    cmp w9, #'"'
    b.eq 461f
    cmp w9, #'`'
    b.eq 461f
    cmp w9, #'['
    b.ne 47f
    add x27, x27, #1
460: cmp x27, x22
    b.hs .Lcta_fail
    ldrb w9, [x27], #1
    cmp w9, #']'
    b.ne 460b
    b 45b
461: mov w10, w9
    add x27, x27, #1
462: cmp x27, x22
    b.hs .Lcta_fail
    ldrb w9, [x27], #1
    cmp w9, w10
    b.ne 462b
    cmp x27, x22
    b.hs 45b
    ldrb w9, [x27]
    cmp w9, w10
    b.ne 45b
    add x27, x27, #1
    b 462b
47: // Bare word?
    orr w10, w9, #32
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo 471f
    cmp w9, #'_'
    b.eq 471f
    add x27, x27, #1
    b 45b
471: mov x0, x27
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    // UNIQUE -> +1 slot
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_unique
    mov x3, #6
    bl hl_str_eq_ci
    cbz x0, 472f
    ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    b 45b
472: // PRIMARY KEY [ASC|DESC]
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_primary
    mov x3, #7
    bl hl_str_eq_ci
    cbz x0, 45b
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x27, x0
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_key
    mov x3, #hl_kw_key_len
    bl hl_str_eq_ci
    cbz x0, .Lcta_fail
    // Peek optional ASC / DESC
    mov x21, x27
    mov x28, #0                     // is_desc = 0
    mov x0, x27
    mov x1, x22
    bl hl_skip_sql_ws
    mov x1, x22
    add x2, sp, #112
    bl hl_read_sql_ident
    cbz x0, 474f
    mov x27, x0
    ldp x0, x1, [sp, #112]
    ADDR x2, hl_kw_desc
    mov x3, #hl_kw_desc_len
    bl hl_str_eq_ci
    cbz x0, 473f
    mov x28, #1
    b 475f
473: ldp x0, x1, [sp, #112]
    ADDR x2, hl_kw_asc
    mov x3, #hl_kw_asc_len
    bl hl_str_eq_ci
    cbnz x0, 475f
474: mov x27, x21
475: // Add slot unless exact_int && !is_desc
    cbz x23, 476f
    cbz x28, 45b
476: ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    b 45b

.Lcta_item_next:
    cbz x25, .Lcta_tail
    add x22, x22, #1                // skip ','
    mov x24, x22
    b .Lcta_scan

.Lcta_tail:
    // After closing ')': reject WITHOUT ROWID conservatively
    add x22, x22, #1
50: mov x0, x22
    mov x1, x20
    bl hl_skip_sql_ws
    mov x22, x0
    cmp x22, x20
    b.hs .Lcta_ok
    ldrb w9, [x22]
    cmp w9, #';'
    b.eq .Lcta_ok
    cmp w9, #','
    b.ne 51f
    add x22, x22, #1
    b 50b
51: mov x0, x22
    mov x1, x20
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcta_fail
    mov x22, x0
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_without
    mov x3, #hl_kw_without_len
    bl hl_str_eq_ci
    cbnz x0, .Lcta_fail             // WITHOUT ROWID -> refuse conservatively
    b 50b

.Lcta_ok:
    ldr x0, [sp, #128]
    cmp x0, #63
    b.hi .Lcta_fail
    b .Lcta_ret
.Lcta_fail:
    mov x0, #NOT_MINE
.Lcta_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// hl_read_sql_ident(x0=cur, x1=end, x2=STR *out) -> new cur (or 0 on failure)
// Reads bare identifier [A-Za-z_][A-Za-z0-9_]* or quoted ("...", `...`, [...]).
.p2align 2
hl_read_sql_ident:
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #'`'
    b.eq 2f
    cmp w9, #'['
    b.eq 3f
    // Bare identifier: first char must be [A-Za-z_]
    orr w10, w9, #32
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo 1f
    cmp w9, #'_'
    b.ne 9f
1:  mov x12, x0
    add x0, x0, #1
11: cmp x0, x1
    b.hs 12f
    ldrb w9, [x0]
    orr w10, w9, #32
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo 111f
    sub w11, w9, #'0'
    cmp w11, #10
    b.lo 111f
    cmp w9, #'_'
    b.ne 12f
111: add x0, x0, #1
    b 11b
12: sub x13, x0, x12
    stp x12, x13, [x2]
    ret
2:  add x0, x0, #1
    mov x12, x0
21: cmp x0, x1
    b.hs 9f
    ldrb w10, [x0]
    cmp w10, w9
    b.eq 22f
    add x0, x0, #1
    b 21b
22: sub x13, x0, x12
    cbz x13, 9f
    stp x12, x13, [x2]
    add x0, x0, #1
    ret
3:  add x0, x0, #1
    mov x12, x0
31: cmp x0, x1
    b.hs 9f
    ldrb w10, [x0]
    cmp w10, #']'
    b.eq 32f
    add x0, x0, #1
    b 31b
32: sub x13, x0, x12
    cbz x13, 9f
    stp x12, x13, [x2]
    add x0, x0, #1
    ret
9:  mov x0, #0
    ret

// hl_out_hex2(w0=byte): appends two lowercase hex digits to g_ctx out buffer
.p2align 2
hl_out_hex2:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    and w19, w0, #0xff
    lsr w0, w19, #4
    cmp w0, #10
    add w1, w0, #'0'
    add w2, w0, #('a' - 10)
    csel w0, w1, w2, lo
    bl hl_out_ch
    and w0, w19, #15
    cmp w0, #10
    add w1, w0, #'0'
    add w2, w0, #('a' - 10)
    csel w0, w1, w2, lo
    bl hl_out_ch
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_check_index_sql_diag(x0=HVI *hvi, x1=HVEC *tbl_cols, x2=HCD *out)
// Parses FULL CREATE INDEX syntax first, then checks decl_idx/decl_tbl, then reports first missing column!
// Returns:
//   0        = valid explicit index
//   1        = syntax error ("could not parse CREATE INDEX SQL for `<name>`")
//   2        = decl_idx != name or decl_tbl != tbl (HCD_DECL_IDX & HCD_DECL_TBL populated)
//   3        = valid syntax & matching names, missing column (first missing col in HCD_BAD_COL)
//   NOT_MINE = expression index / complex WHERE we leave unhandled
.p2align 2
hl_check_index_sql_diag:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   STR tok
    // [sp, #96..111]:  STR tok2
    // [sp, #112]:      HCD *out
    // [sp, #120]:      has_bad_col (0 or 1)
    mov x21, x0                     // HVI*
    mov x23, x1                     // tbl_cols HVEC*
    str x2, [sp, #112]              // HCD *out
    str xzr, [sp, #120]
    mov x0, x2
    mov x1, #HCD_SIZE
    bl hl_memzero
    ldp x19, x20, [x21, #HVI_SQL]   // cur, len
    add x20, x19, x20               // end

    // Expect CREATE
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_create
    mov x3, #hl_kw_create_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse

    // Optional UNIQUE, then INDEX
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_unique
    mov x3, #6
    bl hl_str_eq_ci
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
1:  ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_index
    mov x3, #hl_kw_index_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse

    // Optional IF NOT EXISTS, then <decl_idx> (unquoted reserved keywords or trailing '$' rejected!)
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w24, [x19]                 // first char to detect quoted vs unquoted
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    cmp w24, #'"'
    b.eq 2f
    cmp w24, #'`'
    b.eq 2f
    cmp w24, #'['
    b.eq 2f
    // Unquoted: reject trailing '$' (e.g. `more$`)
    cmp x19, x20
    b.hs 18f
    ldrb w9, [x19]
    cmp w9, #'$'
    b.eq .Lcid_parse
18: ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_if
    mov x3, #hl_kw_if_len
    bl hl_str_eq_ci
    cbz x0, 19f
    // Expect NOT EXISTS <decl_idx>
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_not
    mov x3, #hl_kw_not_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_exists
    mov x3, #hl_kw_exists_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w24, [x19]
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident_nonres
    cbz x0, .Lcid_parse
    mov x19, x0
    cmp w24, #'"'
    b.eq 2f
    cmp w24, #'`'
    b.eq 2f
    cmp w24, #'['
    b.eq 2f
    cmp x19, x20
    b.hs 2f
    ldrb w9, [x19]
    cmp w9, #'$'
    b.eq .Lcid_parse
    b 2f
19: ldp x0, x1, [sp, #80]
    bl hl_is_reserved_sql_kw
    cbnz x0, .Lcid_parse

2:  // Save HCD_DECL_IDX
    ldr x9, [sp, #112]
    ldp x10, x11, [sp, #80]
    stp x10, x11, [x9, #HCD_DECL_IDX]
    // Reject schema-qualified index name ('.' after decl_idx -> leave to NOT_MINE conservatively)
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    cmp w9, #'.'
    b.eq .Lcid_nm

    // Expect ON
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_on
    mov x3, #hl_kw_on_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse

    // Expect <decl_tbl> (non-reserved if unquoted, no trailing '$', no '.')
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w24, [x19]
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident_nonres
    cbz x0, .Lcid_parse
    mov x19, x0
    cmp w24, #'"'
    b.eq 25f
    cmp w24, #'`'
    b.eq 25f
    cmp w24, #'['
    b.eq 25f
    cmp x19, x20
    b.hs 25f
    ldrb w9, [x19]
    cmp w9, #'$'
    b.eq .Lcid_parse
25: ldr x9, [sp, #112]
    ldp x10, x11, [sp, #80]
    stp x10, x11, [x9, #HCD_DECL_TBL]
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    cmp w9, #'.'
    b.eq .Lcid_nm

    // Expect '('
    cmp w9, #'('
    b.ne .Lcid_parse
    add x19, x19, #1

    // Parse 1+ comma-separated column/integer items inside (...)
    mov x24, #0                     // item count
3:  mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    cmp w9, #')'
    b.eq .Lcid_parse                // empty `()` or trailing comma `title,)`!
    // Check expression starters like '(' or '\'' -> conservative NOT_MINE
    cmp w9, #'('
    b.eq .Lcid_nm
    cmp w9, #'\''
    b.eq .Lcid_nm
    // Integer literal (e.g., `ON issues(1)` in version_0_index_digit; `1x` rejected!)
    sub w10, w9, #'0'
    cmp w10, #10
    b.hs 31f
30: cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    sub w10, w9, #'0'
    cmp w10, #10
    b.hs 305f
    add x19, x19, #1
    b 30b
305: // Reject digit immediately followed by [A-Za-z_$] (e.g. `1x` in version_0_index_unit!)
    orr w10, w9, #32
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo .Lcid_parse
    cmp w9, #'_'
    b.eq .Lcid_parse
    cmp w9, #'$'
    b.eq .Lcid_parse
    b 34f
31: // Column identifier (non-reserved if unquoted, no trailing '$')
    ldrb w25, [x19]                 // first char to check quoted vs unquoted
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident_nonres
    cbz x0, .Lcid_parse
    mov x19, x0
    cmp w25, #'"'
    b.eq 32f
    cmp w25, #'`'
    b.eq 32f
    cmp w25, #'['
    b.eq 32f
    cmp x19, x20
    b.hs 32f
    ldrb w9, [x19]
    cmp w9, #'$'
    b.eq .Lcid_parse
32: // Peek next non-ws char: if '(' or operator (+,-,*,/,|) -> real expression index, leave to NOT_MINE!
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    cmp w9, #'('
    b.eq .Lcid_nm
    cmp w9, #'+'
    b.eq .Lcid_nm
    cmp w9, #'-'
    b.eq .Lcid_nm
    cmp w9, #'*'
    b.eq .Lcid_nm
    cmp w9, #'/'
    b.eq .Lcid_nm
    cmp w9, #'|'
    b.eq .Lcid_nm
    // Record first missing column (do NOT fail early — finish full syntax & name check first!)
    ldr x9, [sp, #120]
    cbnz x9, 34f
    mov x0, x23
    ldp x1, x2, [sp, #80]
    bl hl_col_find
    tbz x0, #63, 34f
    mov x9, #1
    str x9, [sp, #120]
    ldr x9, [sp, #112]
    ldp x10, x11, [sp, #80]
    stp x10, x11, [x9, #HCD_BAD_COL]

34: add x24, x24, #1
    // Allow optional COLLATE <name>, ASC, DESC before ',' or ')'
35: mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcid_parse
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 36f
    add x19, x19, #1
    b 3b
36: cmp w9, #')'
    b.eq 4f
    // Must be COLLATE <id> or ASC or DESC
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    mov x19, x0
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_asc
    mov x3, #hl_kw_asc_len
    bl hl_str_eq_ci
    cbnz x0, 35b
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_desc
    mov x3, #hl_kw_desc_len
    bl hl_str_eq_ci
    cbnz x0, 35b
    ldp x0, x1, [sp, #96]
    ADDR x2, hl_kw_collate
    mov x3, #hl_kw_collate_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x1, x20
    add x2, sp, #96
    bl hl_read_sql_ident_nonres
    cbz x0, .Lcid_parse
    mov x19, x0
    b 35b

4:  cbz x24, .Lcid_parse
    add x19, x19, #1                // skip ')'
    mov x0, x19
    mov x1, x20
    bl hl_skip_sql_ws
    mov x19, x0
    cmp x19, x20
    b.hs 5f
    // Allow optional semicolon (must be followed only by ws/EOF!) or WHERE clause
    ldrb w9, [x19]
    cmp w9, #';'
    b.ne 42f
    add x0, x19, #1
    mov x1, x20
    bl hl_skip_sql_ws
    cmp x0, x20
    b.ne .Lcid_parse
    b 5f
42: mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl hl_read_sql_ident
    cbz x0, .Lcid_parse
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_kw_where
    mov x3, #hl_kw_where_len
    bl hl_str_eq_ci
    cbz x0, .Lcid_parse

5:  // Full SQL syntax succeeded! Now check decl_idx == entry.name && decl_tbl == entry.tbl_name (ci)
    ldr x25, [sp, #112]             // HCD *out
    ldp x0, x1, [x25, #HCD_DECL_IDX]
    ldp x2, x3, [x21, #HVI_NAME]
    bl hl_str_eq_ci
    cbz x0, .Lcid_decl
    ldp x0, x1, [x25, #HCD_DECL_TBL]
    ldp x2, x3, [x21, #HVI_TBL]
    bl hl_str_eq_ci
    cbz x0, .Lcid_decl
    // Check if any column was missing
    ldr x9, [sp, #120]
    cbnz x9, .Lcid_col
    mov x0, #0
    b .Lcid_ret
.Lcid_parse:
    mov x0, #1
    b .Lcid_ret
.Lcid_decl:
    mov x0, #2
    b .Lcid_ret
.Lcid_col:
    mov x0, #3
    b .Lcid_ret
.Lcid_nm:
    mov x0, #NOT_MINE
.Lcid_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// hl_vsch_check_master_tree(x0=DB *db, x1=uint32_t pgno, x2=uint64_t depth, x3=STR *diag_out)
// Pre-walk check of sqlite_master B-tree pages (catches short reads like aged_cut and bad page 1 type like aged_schema_damaged).
// Returns: 0 ok, 1 malformed with *diag_out populated (if diag_out != 0), NOT_MINE unrecognized.
.p2align 2
hl_vsch_check_master_tree:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // DB*
    mov w20, w1                     // pgno
    mov x21, x2                     // depth
    mov x22, x3                     // diag_out
    cmp x21, #64
    b.hs .Lvmt_nm
    cbz w20, .Lvmt_nm

    mov x0, x19
    mov w1, w20
    bl SYM(db_page)
    cbnz x0, 10f

    // Short read fetching page pgno!
    cbz x22, .Lvmt_diag
    mov x0, x19
    bl SYM(damage_pages_seen)
    mov x24, x0
    cmp x20, x24
    b.ls 1f
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_snap1
    mov x0, x20
    bl SYM(out_u64)
    HL_PUT hl_dg_snap2
    mov x0, x24
    bl SYM(out_u64)
    HL_PUT hl_dg_snap3
    mov x0, x24
    bl SYM(out_u64)
    HL_PUT hl_dg_snap4
    mov x0, x25
    mov x1, x22
    bl SYM(out_taken)
    b .Lvmt_diag
1:  ldr x23, [x19, #DB_PAGE_SIZE]
    sub x9, x20, #1
    mul x9, x9, x23                 // start = (pgno - 1) * page_size
    ldr x10, [x19, #(DB_MAIN + 8)]  // main.n
    mov x24, #0                     // got = 0
    cmp x9, x10
    b.hs 2f
    sub x24, x10, x9
    cmp x24, x23
    csel x24, x23, x24, hi
2:  ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    cmp w20, #1
    b.ne 3f
    HL_PUT hl_dg_sr1
    b 4f
3:  HL_PUT hl_dg_srn
    mov x0, x20
    bl SYM(out_u64)
    HL_PUT hl_dg_got
4:  mov x0, x24
    bl SYM(out_u64)
    HL_PUT hl_dg_of
    mov x0, x23
    bl SYM(out_u64)
    mov x0, x25
    mov x1, x22
    bl SYM(out_taken)
    b .Lvmt_diag

10: mov x23, x0                     // page ptr
    mov x24, #0                     // hdr_off
    cmp w20, #1
    mov x9, #100
    csel x24, x9, x24, eq
    ldrb w25, [x23, x24]            // ptype
    cmp w25, #0x05
    b.eq 20f
    cmp w25, #0x0d
    b.eq 20f
    // Invalid B-tree page type flag!
    cbz x22, .Lvmt_diag
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_bt1
    mov x0, x20
    bl SYM(out_u64)
    HL_PUT hl_dg_bt2
    mov x0, x24
    bl SYM(out_u64)
    HL_PUT hl_dg_bt3
    mov w0, w25
    bl hl_out_hex2
    mov x0, x26
    mov x1, x22
    bl SYM(out_taken)
    b .Lvmt_diag

20: // Validate basic header bounds
    mov x9, #8
    mov x10, #12
    cmp w25, #0x05
    csel x9, x10, x9, eq            // hdr_sz
    add x10, x24, #3
    ldrh w26, [x23, x10]
    rev16 w26, w26
    uxth w26, w26                   // ncells
    add x27, x24, x9                // ptr_start
    add x11, x27, x26, lsl #1       // ptr_end
    ldr x12, [x19, #DB_USABLE]
    cmp x11, x12
    b.hi .Lvmt_nm
    cmp w25, #0x0d
    b.eq .Lvmt_ok                   // leaf page -> ok!

    // Interior page (0x05): check all cell child pointers + right-most child!
    mov x28, #0                     // i
    mov x25, x11                    // save ptr_end
21: cmp x28, x26
    b.hs 22f
    add x9, x27, x28, lsl #1
    ldrh w10, [x23, x9]
    rev16 w10, w10
    uxth w10, w10                   // cell offset
    cmp x10, x25
    b.lo .Lvmt_nm
    add x11, x10, #4
    ldr x12, [x19, #DB_USABLE]
    cmp x11, x12
    b.hi .Lvmt_nm
    ldr w1, [x23, x10]
    rev w1, w1                      // child pgno
    mov x0, x19
    add x2, x21, #1
    mov x3, x22
    bl hl_vsch_check_master_tree
    cbnz x0, .Lvmt_ret
    add x28, x28, #1
    b 21b
22: add x9, x24, #8
    ldr w1, [x23, x9]
    rev w1, w1                      // right_child
    mov x0, x19
    add x2, x21, #1
    mov x3, x22
    bl hl_vsch_check_master_tree
    b .Lvmt_ret

.Lvmt_ok:
    mov x0, #0
    b .Lvmt_ret
.Lvmt_diag:
    mov x0, #1
    b .Lvmt_ret
.Lvmt_nm:
    mov x0, #NOT_MINE
.Lvmt_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hl_vsch_claim_root(x0=HVS *hvs, x1=is_index (0="table",1="index"), x2=name_p, x3=name_n, x4=int64_t root)
// Returns: 0 ok, 1 diag set (*HVS_DIAG populated & HVS_DIAG_SET=1), NOT_MINE conservative refusal
.p2align 2
hl_vsch_claim_root:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // hvs
    mov x20, x1                     // is_index
    mov x21, x2                     // name_p
    mov x22, x3                     // name_n
    mov x23, x4                     // root (i64)
    ADDR x24, hl_t_table
    mov x25, #hl_t_table_len
    cbz x20, 1f
    ADDR x24, hl_t_index
    mov x25, #hl_t_index_len

1:  // root <= 0 -> invalid rootpage
    cmp x23, #0
    b.gt 2f
    mov x9, #1
    str x9, [x19, #HVS_DIAG_SET]
    ldr x26, [x19, #HVS_DIAG]
    cbz x26, .Lvcr_diag
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_ent1
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    HL_PUT hl_dg_invr
    tbz x23, #63, 11f
    HL_PUT_C '-'
    neg x23, x23
11: mov x0, x23
    bl SYM(out_u64)
    mov x0, x20
    mov x1, x26
    bl SYM(out_taken)
    b .Lvcr_diag

2:  // root == 1 -> shared with sqlite_master
    cmp x23, #1
    b.ne 3f
    mov x9, #1
    str x9, [x19, #HVS_DIAG_SET]
    ldr x26, [x19, #HVS_DIAG]
    cbz x26, .Lvcr_diag
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_sh1
    mov x0, x24
    mov x1, x25
    bl SYM(out_bytes)
    HL_PUT hl_dg_spq
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x20
    mov x1, x26
    bl SYM(out_taken)
    b .Lvcr_diag

3:  // root > page_count -> exceeds visible page count
    ldr x9, [x19, #HVS_DB]
    ldr x26, [x9, #DB_PAGE_COUNT]
    cmp x23, x26
    b.ls 4f
    mov x9, #1
    str x9, [x19, #HVS_DIAG_SET]
    ldr x10, [x19, #HVS_DIAG]
    cbz x10, .Lvcr_diag
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_sm
    mov x0, x24
    mov x1, x25
    bl SYM(out_bytes)
    HL_PUT hl_dg_spq
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    HL_PUT hl_dg_hasr
    mov x0, x23
    bl SYM(out_u64)
    HL_PUT hl_dg_excd
    mov x0, x26
    bl SYM(out_u64)
    mov x0, x20
    ldr x1, [x19, #HVS_DIAG]
    bl SYM(out_taken)
    b .Lvcr_diag

4:  // Auto-vacuum ptrmap rootpage 2 -> NOT_MINE conservatively
    ldr x9, [x19, #HVS_LARGEST_ROOT]
    cbz x9, 41f
    cmp x23, #2
    b.eq .Lvcr_nm
41: // Freelist page -> NOT_MINE conservatively
    ldr x10, [x19, #HVS_FREE_BM]
    lsr x11, x23, #3
    and w12, w23, #7
    mov w13, #1
    lsl w13, w13, w12
    ldrb w14, [x10, x11]
    tst w14, w13
    b.ne .Lvcr_nm

    // Already claimed in HVS_ROOT_BM?
    ldr x10, [x19, #HVS_ROOT_BM]
    ldrb w14, [x10, x11]
    tst w14, w13
    b.eq 6f
    // Find previous owner in HVS_ROOTS
    ldp x9, x10, [x19, #(HVS_ROOTS + HV_P)]
    mov x11, #0
5:  cmp x11, x10
    b.hs .Lvcr_nm
    mov x12, #HRO_SIZE
    madd x26, x11, x12, x9
    ldr x13, [x26, #HRO_PG]
    cmp x13, x23
    b.eq 51f
    add x11, x11, #1
    b 5b
51: mov x9, #1
    str x9, [x19, #HVS_DIAG_SET]
    ldr x10, [x19, #HVS_DIAG]
    cbz x10, .Lvcr_diag
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_shn1
    mov x0, x23
    bl SYM(out_u64)
    HL_PUT hl_dg_shn2
    ldp x0, x1, [x26, #HRO_KIND]
    bl SYM(out_bytes)
    HL_PUT hl_dg_spq
    ldp x0, x1, [x26, #HRO_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_and
    mov x0, x24
    mov x1, x25
    bl SYM(out_bytes)
    HL_PUT hl_dg_spq
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x20
    ldr x1, [x19, #HVS_DIAG]
    bl SYM(out_taken)
    b .Lvcr_diag

6:  // Claim rootpage bit and push HRO record
    orr w14, w14, w13
    strb w14, [x10, x11]
    add x0, x19, #HVS_ROOTS
    mov x1, #HRO_SIZE
    bl hl_vec_push
    str x23, [x0, #HRO_PG]
    stp x24, x25, [x0, #HRO_KIND]
    stp x21, x22, [x0, #HRO_NAME]
    mov x0, #0
    b .Lvcr_ret
.Lvcr_diag:
    mov x0, #1
    b .Lvcr_ret
.Lvcr_nm:
    mov x0, #NOT_MINE
.Lvcr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_vsch_cb(x0=DB_ROW*, x1=HVS*) -> 0 ok, NOT_MINE stop (check HVS_DIAG_SET for diag vs conservative!)
// Pass 1 (matches fsqlite-core-0.4.10 bind_pass1_tables): validates tables/views/unsupported types, queues indexes for Pass 2!
.p2align 2
hl_vsch_cb:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..183]: DB_VAL[5]
    mov x19, x0                     // DB_ROW*
    mov x20, x1                     // HVS*
    add x0, sp, #64
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #64
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbz x0, 1f
    // Invalid SQLite record payload on sqlite_master row!
    mov x9, #1
    str x9, [x20, #HVS_DIAG_SET]
    ldr x21, [x20, #HVS_DIAG]
    cbz x21, .Lvsc_fail
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_row1
    ldr x0, [x19, #DR_ROWID]
    bl SYM(out_u64)
    HL_PUT hl_dg_row2
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    b .Lvsc_fail

1:  // Require 5 columns: (TEXT, TEXT, TEXT, INT, TEXT|NULL) and non-empty name
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lvsc_fail
    ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lvsc_fail
    ldr x9, [sp, #(64 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lvsc_fail
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Lvsc_fail
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.eq 2f
    cmp x9, #DB_VAL_NULL
    b.ne .Lvsc_fail
2:  ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_LEN)]
    cbz x9, .Lvsc_fail

    // Dispatch on col 0 (type): index -> queue for Pass 2; view -> validate; table -> Pass 1; trigger -> NOT_MINE; other -> diag!
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_index
    mov x3, #hl_t_index_len
    bl hl_str_eq_ci
    cbz x0, 10f
    add x0, x20, #HVS_INDEXES
    mov x1, #HVI_SIZE
    bl hl_vec_push
    ldp x9, x10, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #HVI_NAME]
    ldp x9, x10, [sp, #(64 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #HVI_TBL]
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_INT)]
    str x9, [x0, #HVI_ROOT]
    ldr x11, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x11, #DB_VAL_TEXT
    b.ne 3f
    ldp x9, x10, [sp, #(64 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #HVI_SQL]
    mov x12, #1
    str x12, [x0, #HVI_HAS_SQL]
    b .Lvsc_ok
3:  stp xzr, xzr, [x0, #HVI_SQL]
    str xzr, [x0, #HVI_HAS_SQL]
    b .Lvsc_ok

10: // View?
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_view
    mov x3, #hl_t_view_len
    bl hl_str_eq_ci
    cbz x0, 20f
    ldr x21, [sp, #(64 + 3 * DV_SIZE + DV_INT)]
    cbnz x21, .Lvsc_fail
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lvsc_fail
    ldp x0, x1, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [sp, #(64 + 2 * DV_SIZE + DV_PTR)]
    bl hl_str_eq_ci
    cbz x0, .Lvsc_fail
    // Record schema name
    ldp x21, x22, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldp x23, x24, [x20, #(HVS_NAMES + HV_P)]
    mov x9, #0
11: cmp x9, x24
    b.hs 12f
    stp x9, xzr, [sp, #-16]!
    add x10, x23, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, x21
    mov x3, x22
    bl hl_str_eq_ci
    ldp x9, xzr, [sp], #16
    cbnz x0, .Lvsc_fail
    add x9, x9, #1
    b 11b
12: add x0, x20, #HVS_NAMES
    mov x1, #16
    bl hl_vec_push
    stp x21, x22, [x0]
    b .Lvsc_ok

20: // Table?
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq_ci
    cbnz x0, 30f
    // Trigger -> NOT_MINE conservatively; anything else -> unsupported type diagnostic!
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_trigger
    mov x3, #hl_t_trigger_len
    bl hl_str_eq_ci
    cbnz x0, .Lvsc_fail
    mov x9, #1
    str x9, [x20, #HVS_DIAG_SET]
    ldr x21, [x20, #HVS_DIAG]
    cbz x21, .Lvsc_fail
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_ent1
    ldp x0, x1, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_unsup
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    b .Lvsc_fail

30: // Table: require non-NULL sql, check name == tbl_name (BEFORE claiming rootpage!), claim rootpage, parse cols & autoindex slots!
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lvsc_fail
    ldp x0, x1, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [sp, #(64 + 2 * DV_SIZE + DV_PTR)]
    bl hl_str_eq_ci
    cbnz x0, 31f
    mov x9, #1
    str x9, [x20, #HVS_DIAG_SET]
    ldr x21, [x20, #HVS_DIAG]
    cbz x21, .Lvsc_fail
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_tbl1
    ldp x0, x1, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_mism
    ldp x0, x1, [sp, #(64 + 2 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    b .Lvsc_fail

31: // Claim rootpage for table
    mov x0, x20
    mov x1, #0                      // is_index = 0 ("table")
    ldp x2, x3, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldr x4, [sp, #(64 + 3 * DV_SIZE + DV_INT)]
    bl hl_vsch_claim_root
    cbnz x0, .Lvsc_fail

    // Check duplicate schema name (table vs table/view)
    ldp x21, x22, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldp x23, x24, [x20, #(HVS_NAMES + HV_P)]
    mov x9, #0
32: cmp x9, x24
    b.hs 33f
    stp x9, xzr, [sp, #-16]!
    add x10, x23, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, x21
    mov x3, x22
    bl hl_str_eq_ci
    ldp x9, xzr, [sp], #16
    cbnz x0, .Lvsc_fail
    add x9, x9, #1
    b 32b
33: add x0, x20, #HVS_NAMES
    mov x1, #16
    bl hl_vec_push
    stp x21, x22, [x0]

    add x0, x20, #HVS_TABLES
    mov x1, #HVT_SIZE
    bl hl_vec_push
    mov x24, x0
    stp x21, x22, [x24, #HVT_NAME]
    ldp x0, x1, [sp, #(64 + 4 * DV_SIZE + DV_PTR)]
    add x2, x24, #HVT_COLS
    bl hl_parse_ddl_cols
    cbnz x0, .Lvsc_fail
    ldr x9, [x24, #(HVT_COLS + HV_N)]
    cbz x9, .Lvsc_fail
    ldp x0, x1, [sp, #(64 + 4 * DV_SIZE + DV_PTR)]
    add x2, x24, #HVT_COLS
    bl hl_count_table_autoindexes
    tbnz x0, #63, .Lvsc_fail
    str x0, [x24, #HVT_SLOTS]
    str xzr, [x24, #HVT_BOUND_MASK]

.Lvsc_ok:
    mov x0, #0
    b .Lvsc_ret
.Lvsc_fail:
    mov x0, #NOT_MINE
.Lvsc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// hl_check_root_hdrs_cb(x0=DB_ROW*, x1=DB *db) -> 0 if every table/index rootpage has a valid B-tree page header byte, else NOT_MINE.
// Matches fsqlite validate_database_integrity (catches aged_unindexed_page_issues_status & aged_unindexed_page_events_actor!).
.p2align 2
hl_check_root_hdrs_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]: DB_VAL[5]
    mov x19, x0
    mov x20, x1                     // DB*
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]      // rootpage
    cbz x9, 8f
    cmp x9, #1
    b.eq 8f
    ldr x10, [x20, #DB_PAGE_COUNT]
    cmp x9, x10
    b.hi 9f
    mov x0, x20
    mov w1, w9
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w19, [x0]                  // rootpage B-tree type byte
    // Check type == "table" -> 0x05 or 0x0d; "index" -> 0x02 or 0x0a
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq_ci
    cbz x0, 1f
    cmp w19, #0x05
    b.eq 8f
    cmp w19, #0x0d
    b.eq 8f
    b 9f
1:  ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_index
    mov x3, #hl_t_index_len
    bl hl_str_eq_ci
    cbz x0, 8f
    cmp w19, #0x02
    b.eq 8f
    cmp w19, #0x0a
    b.eq 8f
    b 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// hl_odd_cb(const DB_ROW *, nothing): NOT_MINE at a row of the schema that schema_text_odd() finds odd
.p2align 2
hl_odd_cb:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    // [sp, #16] = columns  [sp, #32..151] = DB_VAL[5]
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #16
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    mov x2, #-1
    bl SYM(newdb_own_row)
    cbnz x0, 8f
    ldp x0, x1, [sp, #(32 + 4 * DV_SIZE + DV_PTR)]
    bl SYM(schema_text_odd)
    cbz x0, 8f
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #160
    ret

// int64_t heal_schema_opens(DB *db)
FN(heal_schema_opens)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, #0
    bl hl_validate_old_schema_diag
    cmp x0, #0
    csetm x0, ne
    ldp x29, x30, [sp], #16
    ret
END(heal_schema_opens)

// hl_validate_old_schema_diag(x0=DB *db, x1=STR *diag_out)
// Exact 4-pass port of fsqlite-core-0.4.10 reload_schema_diag (+ pre-walk page 1 / short-read check + Pass 5 rootpage hdr check).
// Returns:
//   0        = sqlite_master is engine-openable
//   1        = confirmed malformed schema (if diag_out != 0, *diag_out = "database disk image is malformed: ...")
//   NOT_MINE = unrecognized / conservative refusal (*diag_out untouched)
.p2align 2
hl_validate_old_schema_diag:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..143]:  HCD (48B)
    // [sp, #144]:      defer_hvi (HVI* or 0)
    // [sp, #152..167]: defer_tname (STR)
    // [sp, #168..183]: defer_bad_col (STR)
    // [sp, #184]:      diag_out (STR* or 0)
    mov x19, x0                     // DB*
    str x1, [sp, #184]              // diag_out
    str xzr, [sp, #144]

    // Fast path: db_old_schema accepts standard historical schemas (sqlite_master only; matches fsqlite reload_schema!)
    bl SYM(db_old_schema)
    cbz x0, .Lvos_ok
100:

    // Pre-walk check of sqlite_master B-tree pages (short read / bad B-tree page type flag!)
    mov x0, x19
    mov w1, #1
    mov x2, #0
    ldr x3, [sp, #184]
    bl hl_vsch_check_master_tree
    cbnz x0, .Lvos_ret

    // General validator matching fsqlite reload_schema_diag (handles custom indexes & leaf-aliased roots!)
    mov x0, #HVS_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // HVS*
    str x19, [x20, #HVS_DB]
    ldr x9, [sp, #184]
    str x9, [x20, #HVS_DIAG]

    ldr x21, [x19, #DB_PAGE_COUNT]
    cbz x21, .Lvos_nm
    add x22, x21, #8
    lsr x22, x22, #3                // bitmap bytes
    mov x0, x22
    bl SYM(arena_alloc)
    str x0, [x20, #HVS_FREE_BM]
    mov x0, x22
    bl SYM(arena_alloc)
    str x0, [x20, #HVS_ROOT_BM]
    // Mark page 1 owned by sqlite_master
    mov w9, #2
    strb w9, [x0]

    // Collect freelist pages & largest_root_page from page 1 header (offset 32: trunk, 36: count, 52: largest_root)
    mov x0, x19
    mov w1, #1
    bl SYM(db_page)
    cbz x0, .Lvos_nm
    ldr w9, [x0, #52]
    rev w9, w9
    str x9, [x20, #HVS_LARGEST_ROOT]
    ldr w23, [x0, #32]
    rev w23, w23                    // first_trunk
    ldr w24, [x0, #36]
    rev w24, w24                    // freelist_count
    cbz w23, 2f
    cbz w24, 2f
    ldr x25, [x20, #HVS_FREE_BM]
    mov x26, #0                     // trunk hop guard
1:  cbz w23, 2f
    cmp x23, x21
    b.hi 2f
    cmp x26, x21
    b.hs 2f
    // Check if trunk already visited
    lsr x9, x23, #3
    and w10, w23, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x25, x9]
    tst w12, w11
    b.ne 2f
    orr w12, w12, w11
    strb w12, [x25, x9]
    mov x0, x19
    mov w1, w23
    bl SYM(db_page)
    cbz x0, 2f
    ldr w23, [x0]
    rev w23, w23                    // next_trunk
    ldr w13, [x0, #4]
    rev w13, w13                    // leaf count
    ldr x14, [x19, #DB_USABLE]
    sub x14, x14, #8
    lsr x14, x14, #2                // max leaf entries on page
    cmp x13, x14
    csel x13, x14, x13, hi
    mov x15, #0
11: cmp x15, x13
    b.hs 12f
    add x16, x0, #8
    ldr w17, [x16, x15, lsl #2]
    rev w17, w17
    cbz w17, 115f
    cmp x17, x21
    b.hi 115f
    lsr x9, x17, #3
    and w10, w17, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x25, x9]
    orr w12, w12, w11
    strb w12, [x25, x9]
115: add x15, x15, #1
    b 11b
12: add x26, x26, #1
    b 1b

2:  // Pass 1: walk sqlite_master (validates records, tables, views, unsupported types; queues indexes)
    mov x0, x19
    mov w1, #1
    ADDR x2, hl_vsch_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbz x0, 25f
    ldr x9, [x20, #HVS_DIAG_SET]
    cbnz x9, .Lvos_diag
    b .Lvos_nm

25: // Pass 2: validate every index in sqlite_master row order (exact fsqlite bind_pass2_indexes!)
    ldp x21, x22, [x20, #(HVS_INDEXES + HV_P)]
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    add x24, x21, x23, lsl #6       // HVI_SIZE = 64

    // 2.1 Check duplicate index name in HVS_IDX_NAMES (ci)
    ldp x25, x26, [x20, #(HVS_IDX_NAMES + HV_P)]
    mov x27, #0
301: cmp x27, x26
    b.hs 303f
    add x28, x25, x27, lsl #4
    ldp x0, x1, [x28]
    ldp x2, x3, [x24, #HVI_NAME]
    bl hl_str_eq_ci
    cbz x0, 302f
    // Duplicate index entry diagnostic!
    ldr x25, [sp, #184]
    cbz x25, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_dupi
    ldp x0, x1, [x28]               // prev name
    bl SYM(out_bytes)
    HL_PUT hl_dg_andq
    ldp x0, x1, [x24, #HVI_NAME]    // cur name
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x26
    mov x1, x25
    bl SYM(out_taken)
    b .Lvos_diag
302: add x27, x27, #1
    b 301b
303: add x0, x20, #HVS_IDX_NAMES
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [x24, #HVI_NAME]
    stp x9, x10, [x0]

    // 2.2 Check duplicate schema name in HVS_NAMES (index colliding with table/view -> NOT_MINE)
    ldp x25, x26, [x20, #(HVS_NAMES + HV_P)]
    mov x27, #0
305: cmp x27, x26
    b.hs 307f
    add x28, x25, x27, lsl #4
    ldp x0, x1, [x28]
    ldp x2, x3, [x24, #HVI_NAME]
    bl hl_str_eq_ci
    cbnz x0, .Lvos_nm
    add x27, x27, #1
    b 305b
307: add x0, x20, #HVS_NAMES
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [x24, #HVI_NAME]
    stp x9, x10, [x0]

    // 2.3 Claim rootpage for index
    mov x0, x20
    mov x1, #1                      // is_index = 1 ("index")
    ldp x2, x3, [x24, #HVI_NAME]
    ldr x4, [x24, #HVI_ROOT]
    bl hl_vsch_claim_root
    cbnz x0, .Lvos_ret

    // 2.4 Find parent table in HVS_TABLES (ci)
    ldp x25, x26, [x20, #(HVS_TABLES + HV_P)]
    mov x27, #0
31: cmp x27, x26
    b.hs 315f
    mov x10, #HVT_SIZE
    madd x28, x27, x10, x25
    ldp x0, x1, [x28, #HVT_NAME]
    ldp x2, x3, [x24, #HVI_TBL]
    bl hl_str_eq_ci
    cbnz x0, 32f
    add x27, x27, #1
    b 31b
315: // Orphan index -> missing ordinary table diagnostic!
    ldr x25, [sp, #184]
    cbz x25, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_idx1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_misst
    ldp x0, x1, [x24, #HVI_TBL]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x26
    mov x1, x25
    bl SYM(out_taken)
    b .Lvos_diag

32: mov x25, x28                    // x25 = HVT* parent table
    ldr x9, [x24, #HVI_HAS_SQL]
    cbnz x9, 33f

    // 2.5 Implicit autoindex (sql IS NULL)
    ldp x0, x1, [x24, #HVI_NAME]
    ldp x2, x3, [x25, #HVT_NAME]
    bl hl_parse_autoindex_ordinal
    tbnz x0, #63, .Lvos_nm
    cbnz x0, 321f
    ldr x27, [sp, #184]
    cbz x27, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_imp1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_imp3
    ldp x0, x1, [x24, #HVI_TBL]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x28
    mov x1, x27
    bl SYM(out_taken)
    b .Lvos_diag
321: mov x26, x0                    // ordinal (1-based)
    ldr x9, [x25, #HVT_SLOTS]
    cmp x26, x9
    b.ls 325f
    // Nonexistent declaration slot diagnostic!
    ldr x27, [sp, #184]
    cbz x27, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_imp1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_imp2
    mov x0, x26
    bl SYM(out_u64)
    HL_PUT hl_dg_ontbl
    ldp x0, x1, [x25, #HVT_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x28
    mov x1, x27
    bl SYM(out_taken)
    b .Lvos_diag
325: sub x10, x26, #1
    mov x11, #1
    lsl x11, x11, x10
    ldr x12, [x25, #HVT_BOUND_MASK]
    tst x12, x11
    b.ne .Lvos_nm                   // duplicate implicit slot -> NOT_MINE
    orr x12, x12, x11
    str x12, [x25, #HVT_BOUND_MASK]
    b 39f

33: // 2.6 Explicit index: check collision against ANY table's logical implicit autoindex slots!
    ldp x26, x27, [x20, #(HVS_TABLES + HV_P)]
    mov x28, #0
331: cmp x28, x27
    b.hs 34f
    mov x9, #HVT_SIZE
    madd x10, x28, x9, x26
    stp x26, x27, [sp, #-16]!
    stp x28, x10, [sp, #-16]!
    ldp x0, x1, [x24, #HVI_NAME]
    ldp x2, x3, [x10, #HVT_NAME]
    bl hl_parse_autoindex_ordinal
    ldp x28, x10, [sp], #16
    ldp x26, x27, [sp], #16
    cbz x0, 332f
    ldr x9, [x10, #HVT_SLOTS]
    cmp x0, x9
    b.hi 332f
    // Explicit index collides with logical implicit index!
    mov x26, x0                     // ordinal
    mov x27, x10                    // colliding HVT*
    ldr x28, [sp, #184]
    cbz x28, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_exp1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_exp2
    HL_PUT hl_s_auto_pfx
    ldp x0, x1, [x27, #HVT_NAME]
    bl SYM(out_bytes)
    HL_PUT_C '_'
    mov x0, x26
    bl SYM(out_u64)
    HL_PUT hl_dg_bq
    mov x0, x25
    mov x1, x28
    bl SYM(out_taken)
    b .Lvos_diag
332: add x28, x28, #1
    b 331b

34: // Parse CREATE INDEX SQL with full diagnostic classification
    mov x0, x24                     // HVI*
    add x1, x25, #HVT_COLS          // parent tbl_cols
    add x2, sp, #96                 // HCD out
    bl hl_check_index_sql_diag
    cbz x0, 39f
    tbnz x0, #63, .Lvos_nm          // NOT_MINE (expression index)
    cmp x0, #1
    b.ne 35f
    // rc == 1: could not parse CREATE INDEX SQL
    ldr x27, [sp, #184]
    cbz x27, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_parse
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x28
    mov x1, x27
    bl SYM(out_taken)
    b .Lvos_diag

35: cmp x0, #2
    b.ne 36f
    // rc == 2: declares index `<decl_idx>` on table `<decl_tbl>` instead of `<tbl>`
    ldr x27, [sp, #184]
    cbz x27, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_decl1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_decl2
    ldp x0, x1, [sp, #(96 + HCD_DECL_IDX)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_decl3
    ldp x0, x1, [sp, #(96 + HCD_DECL_TBL)]
    bl SYM(out_bytes)
    HL_PUT hl_dg_decl4
    ldp x0, x1, [x24, #HVI_TBL]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x28
    mov x1, x27
    bl SYM(out_taken)
    b .Lvos_diag

36: // rc == 3: defer missing column to Pass 4 (keep first!)
    ldr x9, [sp, #144]
    cbnz x9, 39f
    str x24, [sp, #144]             // defer_hvi
    ldp x9, x10, [x25, #HVT_NAME]
    stp x9, x10, [sp, #152]         // defer_tname
    ldp x9, x10, [sp, #(96 + HCD_BAD_COL)]
    stp x9, x10, [sp, #168]         // defer_bad_col

39: add x23, x23, #1
    b 3b

4:  // Pass 3: every table MUST have all declared implicit autoindex slots 1..HVT_SLOTS bound in sqlite_master!
    ldp x21, x22, [x20, #(HVS_TABLES + HV_P)]
    mov x23, #0
41: cmp x23, x22
    b.hs 5f
    mov x9, #HVT_SIZE
    madd x24, x23, x9, x21
    ldr x25, [x24, #HVT_SLOTS]
    ldr x26, [x24, #HVT_BOUND_MASK]
    mov x27, #0
42: cmp x27, x25
    b.hs 43f
    mov x9, #1
    lsl x9, x9, x27
    tst x26, x9
    b.ne 425f
    // Missing implicit autoindex slot (x27 + 1)!
    ldr x28, [sp, #184]
    cbz x28, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_mslot1
    add x0, x27, #1
    bl SYM(out_u64)
    HL_PUT hl_dg_mslot2
    ldp x0, x1, [x24, #HVT_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_bq
    mov x0, x21
    mov x1, x28
    bl SYM(out_taken)
    b .Lvos_diag
425: add x27, x27, #1
    b 42b
43: add x23, x23, #1
    b 41b

5:  // Pass 4: deferred missing column in explicit index
    ldr x24, [sp, #144]             // defer_hvi
    cbz x24, 6f
    ldr x27, [sp, #184]
    cbz x27, .Lvos_diag
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_pfx
    HL_PUT hl_dg_invx1
    ldp x0, x1, [x24, #HVI_NAME]
    bl SYM(out_bytes)
    HL_PUT hl_dg_decl3
    ldp x0, x1, [x24, #HVI_TBL]
    bl SYM(out_bytes)
    HL_PUT hl_dg_invx2
    ldp x0, x1, [sp, #168]          // defer_bad_col
    bl SYM(out_bytes)
    HL_PUT hl_dg_invx3
    ldp x0, x1, [sp, #152]          // defer_tname
    bl SYM(out_bytes)
    mov x0, x28
    mov x1, x27
    bl SYM(out_taken)
    b .Lvos_diag

6:
.Lvos_ok:
    mov x0, #0
    b .Lvos_ret
.Lvos_diag:
    mov x0, x19
    mov w1, #1
    ADDR x2, hl_odd_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, .Lvos_nm
    mov x0, #1
    b .Lvos_ret
.Lvos_nm:
    mov x0, #NOT_MINE
.Lvos_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// int64_t heal_schema_says(DB *db, STR *out): 1 and the engine's words if it can't open a database with such a sqlite_master; 0 if it can, NOT_MINE if I can't tell
FN(heal_schema_says)
    b hl_validate_old_schema_diag
END(heal_schema_says)

// hl_validate_old_schema(x0=DB *db) -> 0 if sqlite_master is engine-openable AND rootpage headers valid, else NOT_MINE
.p2align 2
hl_validate_old_schema:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0
    bl hl_validate_old_schema_diag
    cbnz x0, 9f
    mov x0, x19
    mov w1, #1
    ADDR x2, hl_check_root_hdrs_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbz x0, 8f
9:  mov x0, #NOT_MINE
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_ir_collect_cb(x0=ROW *row, x1=ctx { HVEC tbls (24B); HVEC idxs (24B) }):
// Collects sqlite_master tables {STR name, u64 root} (24B) and indexes {STR name, STR tbl, u64 root} (40B).
.p2align 2
hl_ir_collect_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]: DB_VAL[5]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq_ci
    cbz x0, 1f
    mov x0, x20                     // &tbls
    mov x1, #24
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str x9, [x0, #16]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_index
    mov x3, #hl_t_index_len
    bl hl_str_eq_ci
    cbz x0, 8f
    add x0, x20, #24                // &idxs
    mov x1, #40
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #(32 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #16]
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str x9, [x0, #32]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// hl_diagnose_integrity_root_pages(x0=DB *db, x1=STR *diag_out) -> 0 ok, 1 bad B-tree page type (*diag_out set), NOT_MINE error
// Matches fsqlite-core::validate_database_integrity (damaged_rest.rt::diagnose_integrity_root_pages).
.p2align 2
hl_diagnose_integrity_root_pages:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  HVEC tbls (24B)
    // [sp, #120..143]: HVEC idxs (24B)
    mov x19, x0                     // db
    mov x20, x1                     // diag_out
    add x0, sp, #96
    mov x1, #48
    bl hl_memzero

    mov x0, x19
    mov w1, #1
    ADDR x2, hl_ir_collect_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, .Lir_nm

    ldp x21, x22, [sp, #96]         // tbls.p, tbls.n
    mov x23, #0                     // ti
.Lir_tloop:
    cmp x23, x22
    b.hs .Lir_ok
    mov x9, #24
    madd x24, x23, x9, x21          // &tbls[ti]
    ldr x25, [x24, #16]             // tr
    cbz x25, .Lir_iloop_init
    cmp x25, #1
    b.eq .Lir_iloop_init
    tbnz x25, #63, .Lir_nm
    ldr x9, [x19, #DB_PAGE_COUNT]
    cmp x25, x9
    b.hi .Lir_nm
    mov x0, x19
    mov w1, w25
    bl SYM(db_page)
    cbz x0, .Lir_nm
    ldrb w26, [x0]
    cmp w26, #0x02
    b.eq .Lir_iloop_init
    cmp w26, #0x05
    b.eq .Lir_iloop_init
    cmp w26, #0x0a
    b.eq .Lir_iloop_init
    cmp w26, #0x0d
    b.eq .Lir_iloop_init
    // Invalid table root page type!
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    HL_PUT hl_ir_tbl
    ldp x0, x1, [x24]
    bl SYM(out_bytes)
    HL_PUT hl_ir_mid
    mov x0, x25
    bl SYM(out_u64)
    HL_PUT hl_ir_end
    ADDR x9, hl_hex_lo
    lsr w10, w26, #4
    ldrb w0, [x9, x10]
    bl hl_out_ch
    ADDR x9, hl_hex_lo
    and w10, w26, #15
    ldrb w0, [x9, x10]
    bl hl_out_ch
    mov x0, x27
    mov x1, x20
    bl SYM(out_taken)
    b .Lir_diag

.Lir_iloop_init:
    ldp x25, x26, [sp, #120]        // idxs.p, idxs.n
    mov x27, #0                     // ii
.Lir_iloop:
    cmp x27, x26
    b.hs .Lir_tnext
    mov x9, #40
    madd x28, x27, x9, x25          // &idxs[ii]
    ldp x0, x1, [x28, #16]          // idx.tbl
    ldp x2, x3, [x24]               // tbl.name
    bl hl_str_eq_ci
    cbz x0, .Lir_inext
    ldr x9, [x28, #32]              // ir
    cbz x9, .Lir_inext
    tbnz x9, #63, .Lir_nm
    ldr x10, [x19, #DB_PAGE_COUNT]
    cmp x9, x10
    b.hi .Lir_nm
    stp x25, x26, [sp, #-16]!
    mov x25, x9                     // save ir
    mov x0, x19
    mov w1, w9
    bl SYM(db_page)
    cbz x0, .Lir_nm_pop
    cmp x25, #1
    mov x10, #100
    csel x10, x10, xzr, eq
    ldrb w26, [x0, x10]
    cmp w26, #0x02
    b.eq .Lir_iok_pop
    cmp w26, #0x05
    b.eq .Lir_iok_pop
    cmp w26, #0x0a
    b.eq .Lir_iok_pop
    cmp w26, #0x0d
    b.eq .Lir_iok_pop
    // Invalid index root page type!
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    HL_PUT hl_ir_idx
    ldp x0, x1, [x28]
    bl SYM(out_bytes)
    HL_PUT hl_ir_mid
    mov x0, x25
    bl SYM(out_u64)
    HL_PUT hl_ir_end
    ADDR x9, hl_hex_lo
    lsr w10, w26, #4
    ldrb w0, [x9, x10]
    bl hl_out_ch
    ADDR x9, hl_hex_lo
    and w10, w26, #15
    ldrb w0, [x9, x10]
    bl hl_out_ch
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    add sp, sp, #16
    b .Lir_diag
.Lir_iok_pop:
    ldp x25, x26, [sp], #16
.Lir_inext:
    add x27, x27, #1
    b .Lir_iloop
.Lir_nm_pop:
    add sp, sp, #16
    b .Lir_nm
.Lir_tnext:
    add x23, x23, #1
    b .Lir_tloop

.Lir_ok:
    mov x0, #0
    b .Lir_ret
.Lir_diag:
    mov x0, #1
    b .Lir_ret
.Lir_nm:
    mov x0, #NOT_MINE
.Lir_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// hl_skip_json_val(x0=cur, x1=end) -> new cur past one JSON value (or 0 on error)
.p2align 2
hl_skip_json_val:
1:  cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #' '
    b.ls 11f
    b 2f
11: add x0, x0, #1
    b 1b
2:  cmp w9, #'"'
    b.ne 3f
    add x0, x0, #1
21: cmp x0, x1
    b.hs 9f
    ldrb w9, [x0], #1
    cmp w9, #'\\'
    b.ne 22f
    cmp x0, x1
    b.hs 9f
    add x0, x0, #1
    b 21b
22: cmp w9, #'"'
    b.ne 21b
    ret
3:  cmp w9, #'{'
    b.eq 4f
    cmp w9, #'['
    b.eq 4f
    // Primitive (number, true, false, null): scan until ',' or '}' or ']' or ws
31: cmp x0, x1
    b.hs 8f
    ldrb w9, [x0]
    cmp w9, #','
    b.eq 8f
    cmp w9, #'}'
    b.eq 8f
    cmp w9, #']'
    b.eq 8f
    cmp w9, #' '
    b.ls 8f
    add x0, x0, #1
    b 31b
4:  // Nested { ... } or [ ... ] with string tracking
    mov x10, #1                     // depth
    add x0, x0, #1
41: cmp x0, x1
    b.hs 9f
    ldrb w9, [x0], #1
    cmp w9, #'"'
    b.ne 44f
42: cmp x0, x1
    b.hs 9f
    ldrb w9, [x0], #1
    cmp w9, #'\\'
    b.ne 43f
    cmp x0, x1
    b.hs 9f
    add x0, x0, #1
    b 42b
43: cmp w9, #'"'
    b.ne 42b
    b 41b
44: cmp w9, #'{'
    b.eq 45f
    cmp w9, #'['
    b.eq 45f
    cmp w9, #'}'
    b.eq 46f
    cmp w9, #']'
    b.eq 46f
    b 41b
45: add x10, x10, #1
    b 41b
46: subs x10, x10, #1
    b.ne 41b
8:  ret
9:  mov x0, #0
    ret

// hl_scan_jl_line_meta(x0=line_p, x1=line_n, x2=HJM *out, x3=const ISSUE *iss) -> 0 ok, -1 err
// Scans a validated JSONL object line for raw unclamped "updated_at" and non-null "original_size".
.p2align 2
hl_scan_jl_line_meta:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: sec, [sp, #72]: ns
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // HJM*
    mov x22, x3                     // ISSUE*
    // Default HJM: fallback to iss's updated_at micros, has_orig = 0
    ldr x0, [x22, #I_UPDATED_SEC]
    ldr w1, [x22, #I_UPDATED_NS]
    bl hl_date_micros
    stp x0, xzr, [x21]

    // Skip ws and expect '{'
1:  cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 11f
    cmp w9, #'{'
    b.ne 8f
    add x19, x19, #1
    b 2f
11: add x19, x19, #1
    b 1b

2:  // Top-level key loop
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 21f
    cmp w9, #','
    b.eq 21f
    cmp w9, #'}'
    b.eq 8f
    cmp w9, #'"'
    b.ne 8f
    // Key string: scan to closing quote
    add x19, x19, #1
    mov x23, x19                    // key_p
22: cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #'\\'
    b.ne 23f
    add x19, x19, #2
    b 22b
23: cmp w9, #'"'
    b.eq 24f
    add x19, x19, #1
    b 22b
21: add x19, x19, #1
    b 2b

24: sub x24, x19, x23               // key_n
    add x19, x19, #1                // skip '"'
    // Skip ws and ':'
25: cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 251f
    cmp w9, #':'
    b.ne 8f
    add x19, x19, #1
    b 26f
251: add x19, x19, #1
    b 25b

26: // Skip ws before value
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #' '
    b.hi 27f
    add x19, x19, #1
    b 26b

27: // Check key == "updated_at"
    mov x0, x23
    mov x1, x24
    ADDR x2, hl_k_updated_at
    mov x3, #hl_k_updated_at_len
    bl hl_str_eq
    cbz x0, 3f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 4f
    add x10, x19, #1
    mov x11, x10
271: cmp x11, x20
    b.hs 4f
    ldrb w9, [x11]
    cmp w9, #'\\'
    b.eq 4f
    cmp w9, #'"'
    b.eq 272f
    add x11, x11, #1
    b 271b
272: mov x0, x10
    sub x1, x11, x10
    stp x0, x1, [x21, #HJM_RAW_UPD]
    add x2, sp, #64
    add x3, sp, #72
    bl hl_legacy_ts_text
    cbz x0, 4f
    ldr x0, [sp, #64]
    ldr w1, [sp, #72]
    str x0, [x21, #HJM_RAW_SEC]
    str w1, [x21, #HJM_RAW_NS]
    mov x9, #1
    str x9, [x21, #HJM_HAS_RAW_UPD]
    bl hl_date_micros
    str x0, [x21, #HJM_UPD_MICROS]
    b 4f

3:  // Check key == "original_size"
    mov x0, x23
    mov x1, x24
    ADDR x2, hl_k_orig_size
    mov x3, #hl_k_orig_size_len
    bl hl_str_eq
    cbz x0, 4f
    // If value is not `null`, mark HJM_HAS_ORIG = 1 (else 0)
    sub x10, x20, x19
    cmp x10, #4
    b.lo 31f
    mov x0, x19
    mov x1, #4
    ADDR x2, hl_k_null
    mov x3, #4
    bl hl_str_eq
    cbnz x0, 32f
31: mov x9, #1
    str x9, [x21, #HJM_HAS_ORIG]
    b 4f
32: str xzr, [x21, #HJM_HAS_ORIG]

4:  // Advance past value
    mov x0, x19
    mov x1, x20
    bl hl_skip_json_val
    cbz x0, 8f
    mov x19, x0
    b 2b

8:  mov x0, #0
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// hl_scan_jl_line_id(x0=line_p, x1=line_n, x2=STR *out) -> 1 if top-level string "id" found, else 0
.p2align 2
hl_scan_jl_line_id:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
1:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 11f
    cmp w9, #'{'
    b.ne 9f
    add x19, x19, #1
    b 2f
11: add x19, x19, #1
    b 1b
2:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 21f
    cmp w9, #','
    b.eq 21f
    cmp w9, #'}'
    b.eq 9f
    cmp w9, #'"'
    b.ne 9f
    add x19, x19, #1
    mov x22, x19
22: cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'\\'
    b.ne 23f
    add x19, x19, #2
    b 22b
23: cmp w9, #'"'
    b.eq 24f
    add x19, x19, #1
    b 22b
21: add x19, x19, #1
    b 2b
24: sub x23, x19, x22
    add x19, x19, #1
25: cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #' '
    b.ls 251f
    cmp w9, #':'
    b.ne 9f
    add x19, x19, #1
    b 26f
251: add x19, x19, #1
    b 25b
26: cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #' '
    b.hi 27f
    add x19, x19, #1
    b 26b
27: cmp x23, #2
    b.ne 4f
    ldrb w9, [x22]
    cmp w9, #'i'
    b.ne 4f
    ldrb w9, [x22, #1]
    cmp w9, #'d'
    b.ne 4f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 9f
    add x22, x19, #1
    mov x24, x22
28: cmp x24, x20
    b.hs 9f
    ldrb w9, [x24]
    cmp w9, #'\\'
    b.ne 29f
    add x24, x24, #2
    b 28b
29: cmp w9, #'"'
    b.eq 30f
    add x24, x24, #1
    b 28b
30: mov x0, x22
    sub x1, x24, x22
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, #1
    b 10f
4:  mov x0, x19
    mov x1, x20
    bl hl_skip_json_val
    cbz x0, 9f
    mov x19, x0
    b 2b
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// hl_check_raw_jl_dup_or_empty(x0=HL_CTX *hl) -> 0 if HL_UNPROVABLE set for empty/duplicate id, else NOT_MINE
.p2align 2
hl_check_raw_jl_dup_or_empty:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]:  HVEC seen (24B)
    // [sp, #104..119]: STR trimmed
    // [sp, #120..135]: STR id
    mov x19, x0                     // hl
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldp x20, x21, [x19, #HL_JSONL_RAW]
    add x21, x20, x21               // end
    mov x22, #0                     // line_num
1:  cmp x20, x21
    b.hs 9f
    mov x23, x20
2:  cmp x20, x21
    b.hs 3f
    ldrb w9, [x20]
    cmp w9, #10
    b.eq 3f
    add x20, x20, #1
    b 2b
3:  sub x1, x20, x23
    cmp x20, x21
    b.hs 4f
    add x20, x20, #1
4:  add x22, x22, #1
    mov x0, x23
    add x2, sp, #104
    bl hl_trim_ascii
    ldp x0, x1, [sp, #104]
    cbz x1, 1b
    add x2, sp, #120
    bl hl_scan_jl_line_id
    cbz x0, 9f
    ldp x0, x1, [sp, #120]
    bl hl_is_blank_utf8
    cbz x0, 5f
    // Empty id at line x22!
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    HL_PUT hl_unp_jl_line
    mov x0, x22
    bl SYM(out_u64)
    HL_PUT hl_unp_jl_emp
    mov x0, x26
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    mov x0, #0
    b 10f
5:  ldp x24, x25, [sp, #80]
    mov x26, #0
51: cmp x26, x25
    b.hs 52f
    add x9, x24, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #120]
    bl hl_str_eq
    cbz x0, 515f
    // Duplicate id at line x22!
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    HL_PUT hl_unp_jl_line
    mov x0, x22
    bl SYM(out_u64)
    HL_PUT hl_unp_jl_dup
    mov x0, x26
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    mov x0, #0
    b 10f
515: add x26, x26, #1
    b 51b
52: add x0, sp, #80
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0]
    b 1b
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// hl_diagnose_jsonl_err(x0=HL_CTX *hl) -> 0 if HL_UNPROVABLE populated, NOT_MINE otherwise
// Reuses errors.S::error_jsonl(file, path, 0) cleanly for both JSON and plain-text modes!
.p2align 2
hl_diagnose_jsonl_err:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:  saved CTX_NOTE (16B)
    // [sp, #80..95]:  STR captured
    // [sp, #96..111]: STR unescaped
    mov x19, x0                     // hl
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    ldr x22, [x20, #CTX_FLAGS]
    ldp x9, x10, [x20, #CTX_NOTE]
    stp x9, x10, [sp, #64]
    stp xzr, xzr, [x20, #CTX_NOTE]

    add x0, x19, #HL_JSONL_RAW
    ldr x1, [x19, #HL_SU]
    add x1, x1, #SU_JSONL
    mov x2, #0                      // direct mode (non-preflight)
    bl SYM(error_jsonl)
    mov x23, x0                     // save rc

    // Capture either CTX_OUT (JSON mode) or CTX_NOTE (plain text mode), then restore g_ctx!
    bl SYM(error_is_json)
    mov x24, x0                     // is_json
    cbz x24, 10f
    // JSON mode: error_put_retry reset CTX_OUT_LEN to 0 and wrote JSON into CTX_OUT
    mov x0, #0
    add x1, sp, #80
    bl SYM(out_taken)
    b 11f
10: // Plain text mode: error_put_retry wrote to CTX_NOTE
    ldp x9, x10, [x20, #CTX_NOTE]
    stp x9, x10, [sp, #80]
11: // Restore CTX_OUT_LEN, CTX_FLAGS, CTX_NOTE!
    str x21, [x20, #CTX_OUT_LEN]
    str x22, [x20, #CTX_FLAGS]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x20, #CTX_NOTE]
    tbnz x23, #63, 9f               // error_jsonl returned NOT_MINE

    cbnz x24, 20f
    // Plain text: must start with "Error: Configuration error: Invalid JSON at "
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_err_inv_json
    mov x3, #hl_err_inv_json_len
    bl hl_str_starts
    cbz x0, 9f
    ldp x9, x10, [sp, #80]
    mov x12, #hl_err_inv_json_len
    add x9, x9, x12
    sub x10, x10, x12
    mov x11, #0
12: cmp x11, x10
    b.hs 13f
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 13f
    add x11, x11, #1
    b 12b
13: cbz x11, 9f
    stp x9, x11, [sp, #96]
    b 30f

20: // JSON mode: find `"message": "Configuration error: Invalid JSON at ` inside captured JSON
    ldp x9, x10, [sp, #80]
    mov x11, #0
    mov x12, #hl_err_inv_js_j_len
    cmp x10, x12
    b.lo 9f
    sub x13, x10, x12
21: cmp x11, x13
    b.hi 9f
    stp x9, x10, [sp, #-16]!
    stp x11, x13, [sp, #-16]!
    add x0, x9, x11
    mov x1, x12
    ADDR x2, hl_err_inv_js_j
    mov x3, x12
    bl hl_str_eq
    ldp x11, x13, [sp], #16
    ldp x9, x10, [sp], #16
    cbnz x0, 22f
    add x11, x11, #1
    b 21b
22: add x9, x9, x11
    add x9, x9, x12                 // start of JSON-escaped `line N: ...`
    sub x10, x10, x11
    sub x10, x10, x12               // remaining len
    // Find unescaped closing '"'
    mov x11, #0
23: cmp x11, x10
    b.hs 9f
    ldrb w12, [x9, x11]
    cmp w12, #'\\'
    b.ne 24f
    add x11, x11, #2
    b 23b
24: cmp w12, #'"'
    b.eq 25f
    add x11, x11, #1
    b 23b
25: cbz x11, 9f
    // Unescape JSON string via json_unescape(p, n, &out)
    mov x0, x9
    mov x1, x11
    add x2, sp, #96
    bl SYM(json_unescape)
    cbnz x0, 9f

30: // Build HL_UNPROVABLE: "issues.jsonl could not be parsed (Configuration error: " + line_err + ")"
    ldr x21, [x20, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    HL_PUT hl_unp_jl_end
    mov x0, x21
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    mov x0, #0
    b 99f
9:  // Not a syntax error -> check empty/duplicate id directly on raw JSONL lines!
    mov x0, x19
    bl hl_check_raw_jl_dup_or_empty
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// hl_audit_stale(x0=HL_CTX *hl) -> 0 clean, 1 refused (HL_UNPROVABLE/HL_DB_ONLY/HL_ORPH_* set),
//                                  2 fatal config err (HL_AUDIT_ERR set), NOT_MINE unhandled/migrated-in-place
.p2align 2
hl_audit_stale:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR tmp
    // [sp, #96]:     cur_jl_idx (used in loop 33)
    mov x19, x0                     // hl

    // 1. Verify old schema is engine-openable via hl_validate_old_schema_diag
    add x0, x19, #HL_DB
    add x1, x19, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    ldr x9, [x19, #HL_WAL_UNINDEXED]
    cbz x9, 12f
    // Unindexed WAL: for 32-byte frame-free WAL outside doctor audit, report exact private-recovery failure!
    ldr x10, [x19, #HL_MIG_WOULD_RUN]
    cbnz x10, 11f
    ldr x10, [x19, #HL_WAL_SIZE]
    cmp x10, #HL_WAL_HDR_SZ
    b.ne 11f
    cmp x0, #1
    b.eq .Lhas_pr_sch
    cbnz x0, .Lhas_nm
    add x0, x19, #HL_DB
    add x1, x19, #HL_DIAG_ERR
    bl hl_diagnose_integrity_root_pages
    cmp x0, #1
    b.eq .Lhas_pr_int
    cbnz x0, .Lhas_nm
    b 15f
11: cbnz x0, .Lhas_nm
    b 15f
12: cbz x0, 15f
    cmp x0, #1
    b.ne .Lhas_nm
    ldr x9, [x19, #HL_MIG_WOULD_RUN]
    cbnz x9, .Lhas_nm
    mov x0, #3                      // audit_rc 3 = malformed schema diagnostic in HL_DIAG_ERR!
    b .Lhas_ret
15:

    // 2. Walk sqlite_master (root = 1) to locate tables and check v13..18 reviewed migration
    add x0, x19, #HL_DB
    mov w1, #1
    ADDR x2, hl_master_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, .Lhas_nm

    // If 13 <= eff_ver <= 18 and reviewed migration would succeed (old 2-col PK + 6 indexes + required tables) -> NOT_MINE!
    // (Unless HL_MIG_WOULD_RUN != 0, set by heal_doctor_audit to keep auditing for doctor migrate-schema heal!)
    ldr x9, [x19, #HL_MIG_WOULD_RUN]
    cbnz x9, 20f
    ldr x9, [x19, #HL_MIG_REFUSED]
    cbnz x9, 20f
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #13
    b.lo 20f
    cmp x9, #18
    b.hi 20f
    ldr w9, [x19, #HL_RT_ISSUES]
    cbz w9, 20f
    ldr w9, [x19, #HL_RT_DIRTY]
    cbz w9, 20f
    ldr w9, [x19, #HL_RT_EXPORT_H]
    cbz w9, 20f
    ldr x9, [x19, #HL_DEP_OLD_PK]
    cbz x9, 20f
    ldr x9, [x19, #HL_DEP_IDX_CNT]
    cmp x9, #6
    b.eq .Lhas_nm                   // genuine reviewed v13..18 DB -> br migrates in place!

20: // 3. Check recognizable `issues` table (must exist and have columns id, title, status, updated_at)
    ldr x9, [x19, #HL_HAS_ISSUES_TBL]
    cbz x9, .Lhas_no_iss_tbl
    ldp x0, x1, [x19, #HL_SQL_ISSUES]
    add x2, x19, #HL_CUR_COLS
    bl hl_parse_ddl_cols
    cbnz x0, .Lhas_no_iss_tbl
    add x0, x19, #HL_CUR_COLS
    ADDR x1, hl_c_id
    mov x2, #hl_c_id_len
    bl hl_col_find
    tbnz x0, #63, .Lhas_no_iss_tbl
    add x0, x19, #HL_CUR_COLS
    ADDR x1, hl_c_title
    mov x2, #hl_c_title_len
    bl hl_col_find
    tbnz x0, #63, .Lhas_no_iss_tbl
    add x0, x19, #HL_CUR_COLS
    ADDR x1, hl_c_status
    mov x2, #hl_c_status_len
    bl hl_col_find
    tbnz x0, #63, .Lhas_no_iss_tbl
    add x0, x19, #HL_CUR_COLS
    ADDR x1, hl_c_updated_at
    mov x2, #hl_c_updated_at_len
    bl hl_col_find
    tbnz x0, #63, .Lhas_no_iss_tbl

    // 3.5 Check root pages of labels, dependencies, comments, issues (in schema_heal.rs read_legacy_issues order)
    // for zeroed B-tree page-type byte (0x00 -> fsqlite OpenRead failed: could not open storage cursor on root page N)!
    ldr x9, [x19, #HL_MIG_WOULD_RUN]
    cbnz x9, 205f
    ldr x9, [x19, #HL_WAL_UNINDEXED]
    cbnz x9, 205f
    ldr w20, [x19, #HL_RT_LABELS]
    cmp w20, #2
    b.lo 201f
    add x0, x19, #HL_DB
    mov w1, w20
    bl SYM(db_page)
    cbz x0, .Lhas_nm
    ldrb w9, [x0]
    cbz w9, .Lhas_openread
201: ldr w20, [x19, #HL_RT_DEPS]
    cmp w20, #2
    b.lo 202f
    add x0, x19, #HL_DB
    mov w1, w20
    bl SYM(db_page)
    cbz x0, .Lhas_nm
    ldrb w9, [x0]
    cbz w9, .Lhas_openread
202: ldr w20, [x19, #HL_RT_COMMENTS]
    cmp w20, #2
    b.lo 203f
    add x0, x19, #HL_DB
    mov w1, w20
    bl SYM(db_page)
    cbz x0, .Lhas_nm
    ldrb w9, [x0]
    cbz w9, .Lhas_openread
203: ldr w20, [x19, #HL_RT_ISSUES]
    cmp w20, #2
    b.lo 205f
    add x0, x19, #HL_DB
    mov w1, w20
    bl SYM(db_page)
    cbz x0, .Lhas_nm
    ldrb w9, [x0]
    cbz w9, .Lhas_openread
205:
    // 4. Read labels, dependencies, comments, dirty_issues (in schema_heal.rs order!)
    ldr w20, [x19, #HL_RT_LABELS]
    cbz w20, 21f
    add x0, x19, #HL_DB
    mov w1, w20
    ADDR x2, hl_labels_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq .Lhas_aerr
    cbnz x0, .Lhas_nm

21: ldr w20, [x19, #HL_RT_DEPS]
    cbz w20, 22f
    ldp x0, x1, [x19, #HL_SQL_DEPS]
    add x2, x19, #HL_CUR_COLS
    bl hl_parse_ddl_cols
    cbnz x0, .Lhas_nm
    add x0, x19, #HL_DB
    mov w1, w20
    ADDR x2, hl_deps_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq .Lhas_aerr
    cbnz x0, .Lhas_nm

22: ldr w20, [x19, #HL_RT_COMMENTS]
    cbz w20, 23f
    ldp x0, x1, [x19, #HL_SQL_COMMENTS]
    add x2, x19, #HL_CUR_COLS
    bl hl_parse_ddl_cols
    cbnz x0, .Lhas_nm
    add x0, x19, #HL_DB
    mov w1, w20
    ADDR x2, hl_cmts_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq .Lhas_aerr
    cbnz x0, .Lhas_nm

23: // Re-parse issues columns and walk issues!
    ldp x0, x1, [x19, #HL_SQL_ISSUES]
    add x2, x19, #HL_CUR_COLS
    bl hl_parse_ddl_cols
    cbnz x0, .Lhas_nm
    add x0, x19, #HL_DB
    ldr w1, [x19, #HL_RT_ISSUES]
    ADDR x2, hl_issues_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq .Lhas_aerr
    cbnz x0, .Lhas_nm

    ldr x9, [x19, #(HL_ISS_VEC + HV_N)]
    str x9, [x19, #HL_DB_ISS_CNT]

    // 5. Count orphan relations (any label/dep/comment row with used == 0)
    ldp x20, x21, [x19, #(HL_LABELS_VEC + HV_P)]
    mov x22, #0
    mov x23, #0
24: cmp x22, x21
    b.hs 245f
    mov x9, #HRL_SIZE
    madd x10, x22, x9, x20
    ldr x11, [x10, #HRL_USED]
    cbnz x11, 241f
    add x23, x23, #1
241: add x22, x22, #1
    b 24b
245: str x23, [x19, #HL_ORPH_LABELS]

    ldp x20, x21, [x19, #(HL_DEPS_VEC + HV_P)]
    mov x22, #0
    mov x23, #0
25: cmp x22, x21
    b.hs 255f
    mov x9, #HRD_SIZE
    madd x10, x22, x9, x20
    ldr x11, [x10, #HRD_USED]
    cbnz x11, 251f
    add x23, x23, #1
251: add x22, x22, #1
    b 25b
255: str x23, [x19, #HL_ORPH_DEPS]

    ldp x20, x21, [x19, #(HL_CMTS_VEC + HV_P)]
    mov x22, #0
    mov x23, #0
26: cmp x22, x21
    b.hs 265f
    mov x9, #HRC_SIZE
    madd x10, x22, x9, x20
    ldr x11, [x10, #HRC_USED]
    cbnz x11, 261f
    add x23, x23, #1
261: add x22, x22, #1
    b 26b
265: str x23, [x19, #HL_ORPH_CMTS]

    // 6. Walk dirty_issues (if present)
    ldr w20, [x19, #HL_RT_DIRTY]
    cbz w20, 27f
    add x0, x19, #HL_DB
    mov w1, w20
    ADDR x2, hl_dirty_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #1
    b.eq .Lhas_aerr
    cbnz x0, .Lhas_nm

27: // 7. Read & parse issues.jsonl (or record unprovable if missing with db_issues > 0)
    ldr x9, [x19, #HL_SU]
    ldr w10, [x9, #SU_HAS_JSONL]
    cbnz w10, 28f
    ldr x20, [x19, #HL_DB_ISS_CNT]
    cbz x20, 30f                    // 0 db issues + no jsonl -> check orphans then refused on rebuild!
    // unprovable = "there is no issues.jsonl to compare the database's <N> issue(s) against"
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    HL_PUT hl_ref_nojl1
    mov x0, x20
    bl SYM(out_u64)
    HL_PUT hl_ref_nojl2
    mov x0, x21
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    b .Lhas_refused

28: ldr x0, [x9, #SU_JSONL]
    add x1, x19, #HL_JSONL_RAW
    bl SYM(file_map)
    tbnz x0, #63, .Lhas_nm
    add x0, x19, #HL_JSONL_RAW
    add x1, x19, #HL_JSONL_SET
    bl SYM(jsonl_read)
    cbz x0, 280f
    // Unparseable JSONL: diagnose exact serde_json line error via error_jsonl!
    mov x0, x19
    bl hl_diagnose_jsonl_err
    cbz x0, .Lhas_refused
    mov x0, x19
    bl hl_lines_checked
    cbz x0, .Lhas_refused
    tbnz x0, #63, .Lhas_nm
    ldr x9, [x19, #HL_DB_ISS_CNT]   // the port's reader doesn't take such a file, so nothing can be compared with it
    cbnz x9, .Lhas_nm
    b 30f
280: mov x9, #1
    str x9, [x19, #HL_JL_PARSED]
    ldr x9, [x19, #(HL_JSONL_SET + S_COUNT)]
    str x9, [x19, #HL_JL_ISS_CNT]
    // Allocate HJM[S_COUNT] for raw unclamped updated_at & original_size presence
    add x0, x9, #1
    lsl x0, x0, #6
    bl SYM(arena_alloc)
    str x0, [x19, #HL_JL_META]
    // Walk raw JSONL lines in lockstep with S_ISSUES[0..S_COUNT), checking empty/dup IDs & extracting meta!
    ldp x23, x24, [x19, #HL_JSONL_RAW]
    add x24, x23, x24               // raw_end
    mov x25, #0                     // line_num (1-based)
    ldr x20, [x19, #(HL_JSONL_SET + S_ISSUES)]
    mov x21, #0                     // issue idx
281: ldr x9, [x19, #(HL_JSONL_SET + S_COUNT)]
    cmp x21, x9
    b.hs 30f
    // Advance to next non-blank raw line
282: cmp x23, x24
    b.hs .Lhas_nm
    mov x26, x23                    // line_start
283: cmp x23, x24
    b.hs 284f
    ldrb w9, [x23]
    cmp w9, #10
    b.eq 284f
    add x23, x23, #1
    b 283b
284: sub x1, x23, x26               // line_len
    cmp x23, x24
    b.hs 285f
    add x23, x23, #1                // skip '\n'
285: add x25, x25, #1               // line_num++
    mov x0, x26
    add x2, sp, #80
    bl hl_trim_ascii
    ldp x0, x1, [sp, #80]
    cbz x1, 282b                    // skip blank line!
    // Check empty/duplicate ID on issue x21
    mov x10, #ISSUE_SIZE
    madd x22, x21, x10, x20         // ISSUE*
    ldp x0, x1, [x22, #I_ID]
    bl hl_is_blank_utf8
    cbz x0, 286f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    HL_PUT hl_unp_jl_line
    mov x0, x25
    bl SYM(out_u64)
    HL_PUT hl_unp_jl_emp
    mov x0, x26
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    b .Lhas_refused
286: add x0, x19, #HL_JSONL_SET
    ldp x1, x2, [x22, #I_ID]
    bl SYM(set_find)
    cmp x0, x21
    b.eq 287f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    HL_PUT hl_unp_jl_line
    mov x0, x25
    bl SYM(out_u64)
    HL_PUT hl_unp_jl_dup
    mov x0, x26
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    b .Lhas_refused
287: // Scan raw line for unclamped updated_at & original_size presence
    ldp x0, x1, [sp, #80]
    ldr x2, [x19, #HL_JL_META]
    add x2, x2, x21, lsl #6
    mov x3, x22
    bl hl_scan_jl_line_meta
    // Track if raw_upd_micros < created_micros (jsonl_read clamped updated_at!)
    ldr x0, [x22, #I_CREATED_SEC]
    ldr w1, [x22, #I_CREATED_NS]
    bl hl_date_micros
    ldr x9, [x19, #HL_JL_META]
    add x9, x9, x21, lsl #6
    ldr x10, [x9, #HJM_UPD_MICROS]
    cmp x10, x0
    b.ge 288f
    mov x11, #1
    str x11, [x19, #HL_JL_CLAMPED]
288: add x21, x21, #1
    b 281b

30: // 8. Classify every DB issue in HL_ISS_VEC against HL_JSONL_SET!
    ldp x20, x21, [x19, #(HL_ISS_VEC + HV_P)]
    mov x22, #0
31: cmp x22, x21
    b.hs 40f
    add x23, x20, x22, lsl #5       // HLI_SIZE = 32
    ldr x24, [x23, #HLI_ISS]        // db_iss (or 0 if unreadable)
    cbnz x24, 32f
    // Unreadable row!
    add x0, x19, #HL_DB_ONLY_VEC
    mov x1, #HDO_SIZE
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0, #HDO_ID]
    mov x9, #DBR_UNREADABLE
    str x9, [x0, #HDO_REASON]
    str xzr, [x0, #HDO_REST]
    b 39f

32: // Look up id in HL_JSONL_SET
    add x0, x19, #HL_JSONL_SET
    ldp x1, x2, [x23, #HLI_ID]
    bl SYM(set_find)
    tbz x0, #63, 33f
    // Absent from JSONL -> (AbsentFromJsonl, restorable=true)
    add x0, x19, #HL_DB_ONLY_VEC
    mov x1, #HDO_SIZE
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0, #HDO_ID]
    mov x9, #DBR_ABSENT
    mov x10, #1
    stp x9, x10, [x0, #HDO_REASON]
    add x0, x19, #HL_REST_VEC
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0]
    b 39f

33: // Found in JSONL: jl_idx = x0, jl_iss = x25
    str x0, [sp, #96]               // save jl_idx
    ldr x9, [x19, #(HL_JSONL_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x25, x0, x10, x9
    // Tombstone in JSONL wins!
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lhas_nm
    ldp x0, x1, [sp, #80]
    ADDR x2, hl_s_tombstone
    mov x3, #hl_s_tombstone_len
    bl hl_str_eq_ci
    cbnz x0, 39f
    // Content-equivalent (with unclamped updated_at & original_size presence)?
    ldr x9, [sp, #96]               // jl_idx
    ldr x10, [x19, #HL_JL_META]
    add x10, x10, x9, lsl #6
    ldp x2, x3, [x10]               // x2 = jl_raw_upd_micros, x3 = jl_has_orig_sz
    mov x0, x24
    mov x1, x25
    bl hl_issues_equivalent
    cbnz x0, 39f
    // Not equivalent: check db_newer = micros(db.updated_at) > jl_raw_upd_micros
    ldr x0, [x24, #I_UPDATED_SEC]
    ldr w1, [x24, #I_UPDATED_NS]
    bl hl_date_micros
    ldr x9, [sp, #96]
    ldr x10, [x19, #HL_JL_META]
    add x10, x10, x9, lsl #6
    ldr x11, [x10, #HJM_UPD_MICROS]
    cmp x0, x11
    cset x26, gt                    // x26 = db_newer (0 or 1)
    // Check is_dirty
    mov x0, x19
    ldp x1, x2, [x23, #HLI_ID]
    bl hl_dirty_has
    cbz x0, 34f
    // Dirty -> (UnflushedEdit, restorable = db_newer)
    add x0, x19, #HL_DB_ONLY_VEC
    mov x1, #HDO_SIZE
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0, #HDO_ID]
    mov x9, #DBR_UNFLUSHED
    stp x9, x26, [x0, #HDO_REASON]
    cbz x26, 39f
    add x0, x19, #HL_REST_VEC
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0]
    b 39f
34: // Not dirty: if db_newer -> (NewerThanJsonl, restorable=true), else OK!
    cbz x26, 39f
    add x0, x19, #HL_DB_ONLY_VEC
    mov x1, #HDO_SIZE
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0, #HDO_ID]
    mov x9, #DBR_NEWER
    mov x10, #1
    stp x9, x10, [x0, #HDO_REASON]
    add x0, x19, #HL_REST_VEC
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [x23, #HLI_ID]
    stp x9, x10, [x0]

39: add x22, x22, #1
    b 31b

40: // 9. Final verdict: refused if db_only > 0 or orphan_relations > 0!
    ldr x9, [x19, #(HL_DB_ONLY_VEC + HV_N)]
    ldr x10, [x19, #HL_ORPH_LABELS]
    ldr x11, [x19, #HL_ORPH_DEPS]
    ldr x12, [x19, #HL_ORPH_CMTS]
    orr x9, x9, x10
    orr x9, x9, x11
    orr x9, x9, x12
    cbnz x9, .Lhas_refused
    // Final safety check before clean rebuild: verify all rootpage headers are valid B-tree types
    add x0, x19, #HL_DB
    mov w1, #1
    ADDR x2, hl_check_root_hdrs_cb
    add x3, x19, #HL_DB
    bl SYM(tree_walk)
    cbnz x0, .Lhas_nm
    mov x0, #0                      // CLEAN!
    b .Lhas_ret

.Lhas_openread:
    str x20, [x19, #HL_OPENREAD_PAGE]
    mov x0, #4
    b .Lhas_ret
.Lhas_pr_sch:
    mov x0, #5
    b .Lhas_ret
.Lhas_pr_int:
    mov x0, #6
    b .Lhas_ret
.Lhas_no_iss_tbl:
    ADDR x9, hl_ref_noiss
    mov x10, #hl_ref_noiss_len
    stp x9, x10, [x19, #HL_UNPROVABLE]
.Lhas_refused:
    mov x0, #1
    b .Lhas_ret
.Lhas_aerr:
    mov x0, #2
    b .Lhas_ret
.Lhas_nm:
    mov x0, #NOT_MINE
.Lhas_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ============================================================================
// SECTION 6: Exact Error & Warning Emitters + Lock Discipline
// ============================================================================

// hl_touch_locks(x0=SETUP *su, x1=uint64_t hold_kind) -> 0 ok, -1 failed
.p2align 2
hl_touch_locks:
    sub sp, sp, #(32 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    orr x1, x1, #HOLD_OPENERS_SH    // br has that one before it looks at the schema
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE)
    ret

// hl_sort_str_vec(x0=HVEC *v): lexicographical insertion sort of STR[v->n]
.p2align 2
hl_sort_str_vec:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #HV_P]
    cmp x20, #2
    b.lo 9f
    mov x21, #1
1:  cmp x21, x20
    b.hs 9f
    add x9, x19, x21, lsl #4
    ldp x23, x24, [x9]              // key STR
    sub x22, x21, #1
2:  tbnz x22, #63, 3f
    add x0, x19, x22, lsl #4
    sub sp, sp, #16
    stp x23, x24, [sp]
    mov x1, sp
    bl SYM(k_compare)
    add sp, sp, #16
    cmp x0, #0
    b.le 3f
    add x9, x19, x22, lsl #4
    ldp x10, x11, [x9]
    add x12, x22, #1
    add x9, x19, x12, lsl #4
    stp x10, x11, [x9]
    sub x22, x22, #1
    b 2b
3:  add x12, x22, #1
    add x9, x19, x12, lsl #4
    stp x23, x24, [x9]
    add x21, x21, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_emit_schema_mismatch_fault(x0=ctx_p, x1=ctx_n, x2=found_ver)
// Builds SCHEMA_MISMATCH via error_put with exact JSON context {"expected":19,"found":N,"wrapper_context":ctx}
// and registers via fault_keep!
.p2align 2
hl_emit_schema_mismatch_fault:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]:   STR jvals[3] (expected, found, wrapper_context)
    // [sp, #96..119]:  const char *keys[3]
    // [sp, #128..175]: STR parts[3] (ctx, ": Schema version mismatch: expected 19, found ", found_str)
    // [sp, #176..191]: STR ctx_obj
    // [sp, #192..207]: STR found_str
    mov x19, x0                     // ctx_p
    mov x20, x1                     // ctx_n
    mov x21, x2                     // found_ver

    // Format found_ver decimal string
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    mov x0, x21
    bl SYM(out_u64)
    mov x0, x22
    add x1, sp, #192
    bl SYM(out_taken)

    // jvals[0] = "19", jvals[1] = found_str, jvals[2] = err_jtext(ctx)
    ADDR x9, hl_s_19
    mov x10, #2
    stp x9, x10, [sp, #48]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [sp, #64]
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl SYM(err_jtext)

    // keys[3] = ["expected", "found", "wrapper_context"]
    ADDR x9, hl_ek_expected
    ADDR x10, hl_ek_found
    ADDR x11, hl_ek_wrapper_ctx
    stp x9, x10, [sp, #96]
    str x11, [sp, #112]
    add x0, sp, #96
    add x1, sp, #48
    mov x2, #3
    add x3, sp, #176
    bl SYM(err_ctx_object)

    // parts[3]
    stp x19, x20, [sp, #128]
    ADDR x9, hl_sm_mid
    mov x10, #hl_sm_mid_len
    stp x9, x10, [sp, #144]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [sp, #160]

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, hl_ec_schema_mismatch
    add x1, sp, #128
    mov x2, #3
    mov x3, #0
    add x4, sp, #176
    bl SYM(error_put)
    mov x1, x22
    bl SYM(fault_keep)

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// hl_emit_pm_unknown_notice(x0=HL_CTX *hl)
// Writes exact sync_merge_pending_unknown warning (JSON if error_is_json(), else text) into g_notice!
.p2align 2
hl_emit_pm_unknown_notice:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR abs_db
    // [sp, #64..79]: STR insp_msg
    mov x19, x0                     // hl
    ldr x20, [x19, #HL_SU]
    ldr x0, [x20, #SU_DB]
    add x1, sp, #48
    bl SYM(policy_canonical_path)
    cbz x0, 1f
    ldp x9, x10, [x20, #SU_DB]
    stp x9, x10, [sp, #48]
1:  ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    ldr x9, [x19, #HL_LOOSE_NS]
    cbnz x9, 15f
    HL_PUT hl_pmu_sch1
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_sch2
    b 2f
15: HL_PUT hl_pmu_ns1
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_ns2
2:  mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)

    bl SYM(error_is_json)
    cbz x0, 3f
    HL_PUT hl_pmu_j1
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    HL_PUT hl_pmu_j2
    b 4f
3:  HL_PUT hl_pmu_t1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_t2
4:  mov x0, x22
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hl_put_refusing(x0=HL_CTX *hl): br's words in front of why it writes nothing with --no-db. `agents` comes here too, without it (.Lhcc_agents)
.p2align 2
hl_put_refusing:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #HL_CMD_ID]
    cmp x9, #CMD_AGENTS
    b.ne 1f
    mov w0, #OPT_NO_DB
    bl SYM(line_global)
    cbnz x0, 1f
    bl SYM(setup_no_db)
    cbnz x0, 1f
    HL_PUT hl_dg_sc_open
    b 2f
1:  HL_PUT hl_dg_sc_nodb
2:  ldp x29, x30, [sp], #16
    ret

// hl_emit_schema_diag_fault(x0=HL_CTX *hl)
// Emits exact br 0.7.6 fault (+ sync_merge_pending_unknown warning + exact lock footprint) for HL_DIAG_ERR!
// Leaves CTX_FAULT unset (so caller falls through to NOT_MINE cleanly) if locks fail or non-fast-open RO.
.p2align 2
hl_emit_schema_diag_fault:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR tmp_msg
    // [sp, #64..79]: STR insp_err
    mov x19, x0                     // hl
    ldr x9, [x19, #HL_EMIT_FAULT]
    cbz x9, .Lhsd_ret
    ldr x9, [x19, #(HL_DIAG_ERR + 8)]
    cbz x9, .Lhsd_ret
    ldr x20, [x19, #HL_SU]          // su
    ldr x21, [x19, #HL_CF]          // cf

    // Case 1: --no-db write (Branch 1) -> HOLD_TWO + SYNC_CONFLICT("Refusing no-DB mutation ...: Database error: " + diag)
    ldr x9, [x19, #HL_NO_DB]
    cbz x9, 10f
    mov x0, x20
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, .Lhsd_ret
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    mov x0, x19
    bl hl_put_refusing
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_sync_conflict)
    mov x1, x22
    bl SYM(fault_keep)
    b .Lhsd_ret

10: // Case 2: !HCF_RO_FAST: only mutating commands (RF_DISP_REFUSE) refuse storage open;
    // the other reads (gate list, label list, audit log/summary ...) warn, go on, and fail where they open it.
    tbnz x21, #1, 20f               // HCF_RO_FAST
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // reads only
    b.eq 22f
    cmp x0, #1                      // RF_DISP_REFUSE
    b.ne .Lhsd_ret
    mov x0, x20
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, .Lhsd_ret
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_sc_open
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_sync_conflict)
    mov x1, x22
    bl SYM(fault_keep)
    b .Lhsd_ret

20: // Case 3: HCF_RO_FAST: it warns first, then it opens the database under both locks, and fails
    ldr x9, [x19, #HL_CMD_ID]
    cmp x9, #CMD_SYNC
    b.eq 22f
21: bl hl_fast_open_disabled
    cbnz x0, .Lhsd_ret

22: // Build insp_err = "Database error: " + HL_DIAG_ERR
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_db_pfx
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)

    // Emit sync_merge_pending_unknown warning (JSON or text) into g_notice!
    bl SYM(error_is_json)
    cbz x0, 23f
    HL_PUT hl_pmu_j1
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    HL_PUT hl_pmu_j2
    b 24f
23: HL_PUT hl_pmu_t1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_t2
24: mov x0, x22
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x20
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, .Lhsd_ret

    // Emit DATABASE_ERROR via fault_keep!
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(error_database)
    mov x1, x22
    bl SYM(fault_keep)

.Lhsd_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hl_emit_diag_pm_notice(x0=HL_CTX *hl)
// Emits sync_merge_pending_unknown warning with "Database error: " + HL_DIAG_ERR into g_notice (without failing).
.p2align 2
hl_emit_diag_pm_notice:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR insp_err
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_db_pfx
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #32
    bl SYM(out_taken)
    bl SYM(error_is_json)
    cbz x0, 1f
    HL_PUT hl_pmu_j1
    ldp x0, x1, [sp, #32]
    bl SYM(out_quoted)
    HL_PUT hl_pmu_j2
    b 2f
1:  HL_PUT hl_pmu_t1
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_t2
2:  mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_emit_obs_unindexed_fault(x0=HL_CTX *hl)
// Emits sync_merge_pending_unknown + DATABASE_ERROR (database is busy / recovery in progress) for
// observational startup (sync --status or fixed-RO list) on a stale schema beside an unindexed 32B WAL.
.p2align 2
hl_emit_obs_unindexed_fault:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #HL_EMIT_FAULT]
    cbz x9, 9f
    ldr x9, [x19, #HL_WAL_SIZE]
    cmp x9, #HL_WAL_HDR_SZ
    b.ne 9f
    ldr x20, [x19, #HL_SU]
    ldr x9, [x19, #HL_CMD_ID]
    cmp x9, #CMD_SYNC
    b.ne 1f
    mov x0, x20
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 9f
    b 2f
1:  bl hl_fast_open_disabled
    cbnz x0, 9f
2:  mov x0, x19
    bl hl_emit_pm_unknown_notice
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    bl SYM(error_database_busy_recovery)
    mov x1, x21
    bl SYM(fault_keep)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_emit_nodb_unindexed_fault(x0=HL_CTX *hl)
// Emits exact SYNC_CONFLICT for --no-db mutations beside an unindexed WAL:
//   - SHM absent (DB_SHM.p == 0): "unable to open database file: '<canon_db_path>'"
//   - SHM present (DB_SHM.p != 0) & 32B WAL (no unvalidated frames): "database is busy (recovery in progress). The WAL index ..."
.p2align 2
hl_emit_nodb_unindexed_fault:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR canon_db
    // [sp, #64..79]: STR msg
    mov x19, x0                     // hl
    ldr x20, [x19, #HL_SU]          // su
    ldr x21, [x19, #(HL_DB + DB_SHM)]
    cbz x21, 1f
    // SHM present: only emit BusyRecovery if WAL has no frames (wal.n == 32; avoids masking corrupt frame errors!)
    ldr x9, [x19, #(HL_DB + DB_WAL + 8)]
    cmp x9, #HL_WAL_HDR_SZ
    b.eq 12f
    ldp x0, x1, [x20, #SU_DB]
    bl SYM(wal_marked)
    mov x1, x0
    mov x0, x19
    bl hl_lost_frames
    b 9f
1:  ldp x0, x1, [x20, #SU_DB]
    bl SYM(recover_ours)
    cbz x0, 13f
    ldp x0, x1, [x20, #SU_DB]
    bl SYM(wal_marked)
    mov x1, x0
    mov x0, x19
    bl hl_copy_mended
    cbnz x0, 9f
    add x0, x19, #HL_DB             // the engine knows this database: it makes an index in memory, or says what is wrong with the WAL
    add x1, sp, #64
    bl SYM(wal_frames_refused)
    mov x1, #(1 | 32)               // REFUSE_KIND_CONFLICT | REFUSE_FAULT
    add x2, sp, #64
    cbnz x0, 14f
    mov x1, #(4 | 32)               // REFUSE_BUSY | REFUSE_FAULT
    mov x2, #0
14: mov x0, x20
    bl SYM(open_refused)
    b 9f
13: ldr x0, [x20, #SU_DB]           // br's engine mends its private copy first, and then that one's index is what is missing
    bl SYM(recover_unsound)
    mov x21, x0
    cbnz x0, 12f
    ldr x9, [x19, #(HL_DB + DB_USER_VERSION)]
    cmp x9, #19
    b.lo 9f                         // an older one: whether all its indexes are whole isn't known here
12: mov x0, x20
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    cbnz x21, 2f
    // SHM absent -> unable to open database file: '<canon_db_path>'
    ldr x0, [x20, #SU_DB]
    add x1, sp, #48
    bl SYM(policy_canonical_path)
    cbz x0, 15f
    ldp x9, x10, [x20, #SU_DB]
    stp x9, x10, [sp, #48]
15: mov x0, x19
    bl hl_put_refusing
    HL_PUT hl_dg_unopen1
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_dg_unopen2
    b 3f
2:  // SHM present -> database is busy (recovery in progress). The WAL index (...)
    mov x0, x19
    bl hl_put_refusing
    HL_PUT hl_dg_busy_wal
3:  mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl SYM(error_sync_conflict)
    mov x1, x22
    bl SYM(fault_keep)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// hl_build_audit_refusal_ctx(x0=HL_CTX *hl, x1=STR *out): formats exact refusal_error(&audit) context!
.p2align 2
hl_build_audit_refusal_ctx:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // hl
    mov x20, x1                     // STR *out
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]

    HL_PUT hl_ref_pre
    // why: unprovable, OR db_only + "; " + orphan_relations
    ldp x0, x1, [x19, #HL_UNPROVABLE]
    cbz x1, 1f
    bl SYM(out_bytes)
    b 3f

1:  mov x25, #0                     // printed_why
    ldp x22, x23, [x19, #(HL_DB_ONLY_VEC + HV_P)]
    cbz x23, 2f
    mov x25, #1
    mov x0, x23
    bl SYM(out_u64)
    HL_PUT hl_ref_iss
    // Print up to HL_DB_ONLY_SHOWN (10) items: "<id> (<reason>)"
    mov x24, #0
11: cmp x24, x23
    b.hs 15f
    cmp x24, #HL_DB_ONLY_SHOWN
    b.hs 14f
    cbz x24, 12f
    HL_PUT hl_comma_sp
12: add x9, x22, x24, lsl #5        // HDO_SIZE = 32
    ldp x0, x1, [x9, #HDO_ID]
    bl SYM(out_bytes)
    HL_PUT hl_sp_lparen
    add x9, x22, x24, lsl #5
    ldr x10, [x9, #HDO_REASON]
    cmp x10, #DBR_ABSENT
    b.ne 121f
    HL_PUT hl_rsn_absent
    b 129f
121: cmp x10, #DBR_UNFLUSHED
    b.ne 122f
    HL_PUT hl_rsn_unflushed
    b 129f
122: cmp x10, #DBR_NEWER
    b.ne 123f
    HL_PUT hl_rsn_newer
    b 129f
123: HL_PUT hl_rsn_unreadable
129: HL_PUT hl_rparen
    add x24, x24, #1
    b 11b
14: HL_PUT hl_comma_sp
    HL_PUT hl_ref_and_more
    sub x0, x23, #HL_DB_ONLY_SHOWN
    bl SYM(out_u64)
    HL_PUT hl_ref_more
15:
2:  // Orphan relations
    ldr x22, [x19, #HL_ORPH_LABELS]
    ldr x23, [x19, #HL_ORPH_DEPS]
    ldr x24, [x19, #HL_ORPH_CMTS]
    orr x9, x22, x23
    orr x9, x9, x24
    cbz x9, 3f
    cbz x25, 21f
    HL_PUT hl_semi_sp
21: HL_PUT hl_ref_orp1
    mov x25, #0                     // sep flag
    cbz x22, 22f
    mov x0, x22
    bl SYM(out_u64)
    HL_PUT hl_orp_lbl
    mov x25, #1
22: cbz x23, 23f
    cbz x25, 221f
    HL_PUT hl_comma_sp
221: mov x0, x23
    bl SYM(out_u64)
    HL_PUT hl_orp_dep
    mov x25, #1
23: cbz x24, 24f
    cbz x25, 231f
    HL_PUT hl_comma_sp
231: mov x0, x24
    bl SYM(out_u64)
    HL_PUT hl_orp_cmt
24: HL_PUT hl_ref_orp2

3:  // ". Run `br doctor migrate-schema heal`: it " + what
    HL_PUT hl_ref_run
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #13
    b.lo 31f
    cmp x9, #18
    b.hi 31f
    // 13..=18 -> reviewed migration wording!
    HL_PUT hl_ref_what_mig
    b 5f

31: // Check if any db_only has DBR_UNREADABLE
    ldp x22, x23, [x19, #(HL_DB_ONLY_VEC + HV_P)]
    mov x24, #0
32: cmp x24, x23
    b.hs 33f
    add x9, x22, x24, lsl #5
    ldr x10, [x9, #HDO_REASON]
    cmp x10, #DBR_UNREADABLE
    b.eq 325f
    add x24, x24, #1
    b 32b
325: HL_PUT hl_ref_what_unr
    b 4f

33: // Check if has_orphan_relations
    ldr x9, [x19, #HL_ORPH_LABELS]
    ldr x10, [x19, #HL_ORPH_DEPS]
    ldr x11, [x19, #HL_ORPH_CMTS]
    orr x9, x9, x10
    orr x9, x9, x11
    cbz x9, 34f
    HL_PUT hl_ref_what_orp
    b 4f

34: // Default rebuild wording
    HL_PUT hl_ref_what_reb
    b 5f

4:  // restoration_notice() (sorted unique IDs in HL_REST_VEC)
    ldr x23, [x19, #(HL_REST_VEC + HV_N)]
    cbnz x23, 41f
    HL_PUT hl_ref_rest_none
    b 5f
41: add x0, x19, #HL_REST_VEC
    bl hl_sort_str_vec
    mov x0, x23
    bl SYM(out_u64)
    HL_PUT hl_ref_rest_1
    ldr x22, [x19, #(HL_REST_VEC + HV_P)]
    mov x24, #0
42: cmp x24, x23
    b.hs 44f
    cmp x24, #HL_DB_ONLY_SHOWN
    b.hs 43f
    cbz x24, 421f
    HL_PUT hl_comma_sp
421: add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x24, x24, #1
    b 42b
43: HL_PUT hl_ref_c_and_m
    sub x0, x23, #HL_DB_ONLY_SHOWN
    bl SYM(out_u64)
    HL_PUT hl_ref_more
44: HL_PUT hl_ref_rest_2

5:  HL_PUT hl_ref_tail
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)

    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_repair_loose_ns(x0=HL_CTX *hl): the modes of -fsqlite-ns-gate and -fsqlite-ns-use put right where they are too open
.p2align 2
hl_repair_loose_ns:
    ldr x9, [x0, #HL_LOOSE_NS]
    cbz x9, 9f
    ldr x9, [x0, #HL_SU]
    ldr x0, [x9, #SU_DB]
    b SYM(commit_tighten_ns)
9:  ret

// hl_only_newer(x0 = HL_CTX *) -> 1: the database has a newer schema, and nothing else is odd about it
.p2align 2
hl_only_newer:
    ldr x9, [x0, #HL_EFF_VER]
    ldr x10, [x0, #HL_LOOSE_NS]
    ldr x11, [x0, #HL_WAL_UNINDEXED]
    ldr x12, [x0, #HL_HAS_TORN_WAL]
    orr x10, x10, x11
    orr x10, x10, x12
    cmp x10, #0
    cset x0, eq
    cmp x9, #HL_SCHEMA_VER
    csel x0, x0, xzr, hi
    ret

// hl_gate_alone(x0 = HL_CTX *) -> 1: `gate list` where nothing is imported: br asks for no lock then and doesn't look beforehand, but opens the database as
// who writes does
.p2align 2
hl_gate_alone:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #HL_CMD_ID]
    mov x0, #0
    cmp x9, #CMD_GATE_LIST
    b.ne 9f
    bl SYM(setup_no_auto_import)
    cbnz x0, 1f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 9f
1:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret

// hl_newer_said(x0 = HL_CTX *) -> NOT_MINE, with br's words for a command that opens the database itself (`sync --merge`) and finds a newer schema
.p2align 2
hl_newer_said:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR
    mov x19, x0
    ldr x0, [x19, #HL_SU]
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_newer1
    ldr x0, [x19, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_newer2
    mov x0, x20
    add x1, sp, #32
    bl SYM(out_taken)
    ldp x0, x1, [sp, #32]
    bl SYM(error_config)
    mov x1, x20
    bl SYM(fault_keep)
8:  mov x0, #NOT_MINE
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_info_shows() -> 0: `info` has nothing of the tracker to show (--thanks, --whats-new), 1: it has, or that isn't known
.p2align 2
hl_info_shows:
    stp x29, x30, [sp, #-(32 + L_SIZE)]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    mov x0, #CMD_INFO
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x19, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_THANKS
    bl SYM(line_flag)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_WHATS_NEW
    bl SYM(line_flag)
    cbz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #(32 + L_SIZE)
    ret

// hl_newer_loose(x0=HL_CTX *hl) -> 1 if modes would have to be tightened beside a schema that is newer than br's. It refuses then, and the
// error is kept (behind the locks: the caller has asked for them, or they are asked for here)
.p2align 2
hl_newer_loose:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR
    mov x19, x0
    ldr x9, [x19, #HL_LOOSE_NS]
    cbz x9, 8f
    ldr x20, [x19, #HL_HDR_VER]
    cmp x20, #HL_SCHEMA_VER
    b.hi 1f
    ldr x20, [x19, #HL_EFF_VER]
    cmp x20, #HL_SCHEMA_VER
    b.ls 8f
1:  ldr x0, [x19, #HL_SU]
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    HL_PUT hl_newer1
    mov x0, x20
    bl SYM(out_u64)
    HL_PUT hl_newer2
    mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    mov x1, x21
    bl SYM(fault_keep)
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_said_nodb(x0=HL_CTX *hl): the same behind an error with --no-db, if one was kept: br does it before it looks
.p2align 2
hl_said_nodb:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, hl_repair_loose_ns
    ret

// hl_seed_nodb_cache(x0=HL_CTX *hl):
// Prepares SU_CACHE when falling back to --no-db:
//   - If SU_HAS_JSONL == 0: seed empty SET (br treats missing JSONL as 0 issues).
//   - If SU_HAS_JSONL != 0 and TMPDIR is unset: seed parsed SET so macOS & Linux behave identically
//     even when TMPDIR isn't in env (if TMPDIR IS set, leave SU_CACHE=0 so store.S validates TMPDIR!).
.p2align 2
hl_seed_nodb_cache:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40..55]: STR mapped
    mov x19, x0                     // hl
    ldr x20, [x19, #HL_SU]          // su
    ldr w9, [x20, #SU_HAS_JSONL]
    cbnz w9, 1f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #SU_CACHE]
    b 9f
1:  // If TMPDIR is explicitly set in env, defer to store.S::st_has_temp validation
    ADDR x0, hl_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 9f
    // Reuse HL_JSONL_SET if already parsed cleanly!
    ldr x9, [x19, #HL_JL_PARSED]
    cbz x9, 2f
    // For `show` fallback to --no-db, br parses JSONL directly without clamping updated_at < created_at!
    ldr x9, [x19, #HL_JL_CLAMPED]
    cbz x9, 15f
    ldr x9, [x19, #HL_CMD_ID]
    cmp x9, #CMD_SHOW
    b.ne 15f
    add x9, x19, #HL_JSONL_SET
    ldp x9, x10, [x9, #S_ISSUES]
    ldr x11, [x19, #HL_JL_META]
    mov x12, #0
14: cmp x12, x10
    b.hs 15f
    add x13, x11, x12, lsl #6
    ldr x14, [x13, #HJM_HAS_RAW_UPD]
    cbz x14, 145f
    mov x14, #ISSUE_SIZE
    madd x15, x12, x14, x9
    ldp x0, x1, [x13, #HJM_RAW_UPD]
    stp x0, x1, [x15, #I_UPDATED_AT]
    ldr x0, [x13, #HJM_RAW_SEC]
    ldr w1, [x13, #HJM_RAW_NS]
    str x0, [x15, #I_UPDATED_SEC]
    str w1, [x15, #I_UPDATED_NS]
145: add x12, x12, #1
    b 14b
15: mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    add x1, x19, #HL_JSONL_SET
    mov x2, #SET_SIZE
    bl hl_memcpy
    str x21, [x20, #SU_CACHE]
    b 9f
2:  // Parse issues.jsonl into arena SET (if invalid, leave SU_CACHE=0 so read_failed handles it!)
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #40
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, sp, #40
    mov x1, x21
    bl SYM(jsonl_read)
    cbnz x0, 9f
    str x21, [x20, #SU_CACHE]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_rebuild_from_jsonl(x0=HL_CTX *hl) -> 0 on crash-safe rebuild into schema 19 (g_notice set), 1 if somebody else changed the
// database or issues.jsonl between the audit and the locks (nothing is done then, and the caller begins again), else NOT_MINE.
// Builds the COMPLETE fresh schema-19 DB in memory BEFORE acquiring locks or moving/creating any file;
// then commits via commit.S::pager_commit with KEEP_REBUILT (moves old family to .br_recovery/*.bak with rollback).
.p2align 2
hl_rebuild_from_jsonl:
    sub sp, sp, #(160 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   DATE now (16B)
    // [sp, #96..111]:  STR pfx (16B)
    // [sp, #112..127]: STR canon_dir (16B)
    // [sp, #160..]:    HOLD (H_SIZE)
    mov x19, x0                     // hl
    ldr x20, [x19, #HL_SU]          // su

    // 1. Preconditions: issues.jsonl exists, hdr_ver == eff_ver (< 19), no loose ns sidecars
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, .Lhr_nm
    ldr x9, [x19, #HL_HDR_VER]
    ldr x10, [x19, #HL_EFF_VER]
    cmp x9, x10
    b.ne .Lhr_nm
    ldr x9, [x19, #HL_LOOSE_NS]
    cbnz x9, .Lhr_nm

    // 2. Canonicalize DB parent folder BEFORE locking or touching disk
    ldp x21, x22, [x20, #SU_DB]
1:  cbz x22, .Lhr_nm
    sub x22, x22, #1
    ldrb w9, [x21, x22]
    CMP_SEP w9
    b.ne 1b
    cbz x22, .Lhr_nm
    add x0, x22, #16
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x21
    mov x2, x22
    bl hl_memcpy
    strb wzr, [x0]
    mov x0, x23
    add x1, sp, #112                // &canon_dir
    bl SYM(file_canon_dir)
    cbnz x0, .Lhr_nm

    // 3. Resolve effective clock into [sp, #80] (DATE)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 2f
    add x0, sp, #80
    bl SYM(sys_clock)
    b 3f
2:  str x10, [sp, #80]
    str w11, [sp, #88]
    str wzr, [sp, #92]

3:  // 4. Determine bootstrap prefix (settings -> first non-tombstone id -> parent dir name)
    add x0, x20, #SU_PREFIX
    ldr x1, [x20, #SU_DIR]
    add x2, x19, #HL_JSONL_RAW
    add x3, sp, #96                 // &pfx
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lhr_nm

    // 5. Build COMPLETE fresh schema-19 DB in memory BEFORE taking locks or touching disk!
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // new_db
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.eq 51f
    add x0, x19, #HL_JSONL_RAW
    add x1, sp, #80                 // &now
    add x2, sp, #96                 // &pfx
    add x3, x20, #SU_JSONL
    mov x4, x21                     // pager_out
    mov x5, x22                     // db_out
    mov x6, #0                      // res_out = NULL
    bl SYM(import_build_fresh)
    cbnz x0, .Lhr_nm
    b 59f
51: mov x0, #(IMA_SIZE + IK_SIZE)   // the same schema: what is deleted or unsaved there stays so
    bl SYM(arena_alloc)
    add x9, x19, #HL_DB
    str x9, [x0, #IMA_OLD_DB]
    add x9, x19, #HL_JSONL_RAW
    str x9, [x0, #IMA_JSONL]
    add x9, x20, #SU_JSONL
    str x9, [x0, #IMA_JSONL_PATH]
    add x9, sp, #80
    str x9, [x0, #IMA_NOW]
    add x9, sp, #96
    str x9, [x0, #IMA_PREFIX]
    str x21, [x0, #IMA_PAGER_OUT]
    str x22, [x0, #IMA_DB_OUT]
    add x9, x0, #IMA_SIZE
    str x9, [x0, #IMA_RES_OUT]
    str x20, [x0, #IMA_SETUP]
    bl SYM(import_build_recovered)
    cbnz x0, .Lhr_nm
59:

    // 6. Acquire HOLD_ALL_WRITE (workspace write + db + jsonl + exclusive opener lease)
    add x23, sp, #160               // &hold
    mov x0, x20
    mov x1, #HOLD_ALL_WRITE
    mov x2, x23
    bl SYM(hold_take)
    cbnz x0, .Lhr_nm

    // Nobody else writes from here on. What was audited has to be what is there: another process may have rebuilt the database in the
    // meantime, and stored its change in it.
    mov x0, #LOOK_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x0
    mov x0, x20
    bl SYM(store_look)
    add x0, x19, #HL_LOOK
    mov x1, x25
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    cbz x0, .Lhr_again
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #96                 // the prefix isn't needed any more
    bl SYM(file_map)
    cbnz x0, .Lhr_again
    ldp x0, x2, [sp, #96]
    ldp x1, x9, [x19, #HL_JSONL_RAW]
    cmp x2, x9
    b.ne .Lhr_again
    bl SYM(k_equal)
    cbz x0, .Lhr_again

    // 6b. If a 1..31B torn WAL was present, quarantine it under HOLD_ALL_WRITE BEFORE KEEP_REBUILT (matches br open_storage order!)
    ldr x9, [x19, #HL_HAS_TORN_WAL]
    cbz x9, 69f
    mov x0, x20
    bl SYM(wal_quarantine_torn_locked)
    cbnz x0, .Lhr_drop_nm
69:
    // 7. Commit atomically with KEEP_REBUILT (writes+fsyncs new_tmp -> moves old family to .br_recovery/*.bak -> renames new_tmp -> beads.db; rolls back on error!)
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    stp x10, xzr, [x9]
    mov x0, x21                     // pager
    mov x1, x20                     // su
    mov x2, x23                     // &hold
    bl SYM(pager_commit)
    mov x24, x0                     // save commit rc
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]

    // Release locks immediately
    mov x0, x23
    bl SYM(hold_drop)
    cbnz x24, .Lhr_nm

    // 8. Clear stale caches and append exact br rebuild notice to g_notice (preserving any torn_wal_quarantined warning)!
    str xzr, [x20, #SU_CACHE]
    str xzr, [x20, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    ldr x10, [x19, #HL_EFF_VER]
    cmp x10, #HL_SCHEMA_VER
    b.eq 89f                        // the same schema: `br` doesn't say anything
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbz x1, 81f
    bl SYM(out_bytes)
81: HL_PUT hl_reb_1
    ldr x0, [x19, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_reb_2
    ldp x0, x1, [sp, #112]          // canon_dir
    bl SYM(out_bytes)
    HL_PUT hl_reb_3
    mov x0, x25
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
89: bl SYM(changes_done)            // the new database is whole: the command may begin again on it
    mov x0, #0
    b .Lhr_ret

.Lhr_drop_nm:
    mov x0, x23
    bl SYM(hold_drop)
    b .Lhr_nm
.Lhr_again:
    mov x0, x23
    bl SYM(hold_drop)
    mov x0, #1
    b .Lhr_ret
.Lhr_nm:
    mov x0, #NOT_MINE
.Lhr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + H_SIZE)
    ret

// hl_write_all(x0=fd, x1=buf, x2=len) -> 0 ok, -1 err
.p2align 2
hl_write_all:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 8f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(sys_write)
    cmn x0, #E_INTR
    b.eq 1b
    tbnz x0, #63, 9f
    cbz x0, 9f
    add x20, x20, x0
    sub x21, x21, x0
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_mkdir_dir(x0=path_cstr) -> 0 ok (created or existing dir), -1 err
.p2align 2
hl_mkdir_dir:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0755
    bl SYM(sys_mkdir)
    cbz x0, 8f
    cmn x0, #E_EXIST
    b.ne 9f
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #32
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    HL_LOAD_MODE w10, x9
    and w10, w10, #HL_S_IFMT
    cmp w10, #HL_S_IFDIR
    b.ne 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// hl_dir_has_entries(x0=path_cstr) -> 0 absent/empty, 1 non-empty, -1 err/non-dir
.p2align 2
hl_dir_has_entries:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_NOENT
    b.eq 7f
    tbnz x0, #63, 9f
    mov x19, x0
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x20, x0
1:  mov x0, x19
    mov x1, x20
    mov x2, #4096
    bl SYM(sys_entries)
    tbnz x0, #63, 89f
    cbz x0, 80f
    mov x21, x20
    add x22, x20, x0
2:  cmp x21, x22
    b.hs 1b
    add x9, x21, #DE_NAME
    ldrb w10, [x9]
    cmp w10, #'.'
    b.ne 81f
    ldrb w10, [x9, #1]
    cbz w10, 3f
    cmp w10, #'.'
    b.ne 81f
    ldrb w10, [x9, #2]
    cbnz w10, 81f
3:  ldrh w10, [x21, #DE_LENGTH]
    cbz w10, 89f
    add x21, x21, x10
    b 2b
7:  mov x0, #0
    b 10f
80: mov x0, x19
    bl SYM(sys_close)
    mov x0, #0
    b 10f
81: mov x0, x19
    bl SYM(sys_close)
    mov x0, #1
    b 10f
89: mov x0, x19
    bl SYM(sys_close)
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_write_new_file(x0=path_cstr, x1=buf, x2=len, x3=mode) -> 0 ok, -1 err
.p2align 2
hl_write_new_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    mov x20, x2
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW)
    mov x2, x3
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl hl_write_all
    mov x19, x0
    mov x0, x21
    bl SYM(sys_close)
    cbnz x19, 9f
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hl_rec_suf(x0=idx 0..8) -> x0=cstr (PIC-safe, no pointer table in RODATA)
.p2align 2
hl_rec_suf:
    cbz x0, 0f
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    cmp x0, #5
    b.eq 5f
    cmp x0, #6
    b.eq 6f
    cmp x0, #7
    b.eq 7f
    ADDR x0, hl_suf_mig
    ret
0:  ADDR x0, hl_empty_str
    ret
1:  ADDR x0, hl_suf_wal
    ret
2:  ADDR x0, hl_suf_shm
    ret
3:  ADDR x0, hl_suf_journal
    ret
4:  ADDR x0, hl_suf_cert
    ret
5:  ADDR x0, hl_suf_cert_head
    ret
6:  ADDR x0, hl_suf_gate
    ret
7:  ADDR x0, hl_suf_use
    ret

// hl_write_rec_receipt(x0=HPR *pr, x1=path_cstr, x2=is_failed) -> 0 ok, -1 err
// Writes br's exact EngineRecoveryReceipt JSON (recovery-prepared.json or recovery-failed.json).
.p2align 2
hl_write_rec_receipt:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR json_doc
    mov x19, x0                     // pr
    mov x20, x1                     // path_cstr
    mov x21, x2                     // is_failed
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]

    HL_PUT hl_rj_1
    add x9, x19, #HPR_DB_J
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_rj_2
    add x9, x19, #HPR_BP_J
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_rj_3

    mov x23, #0                     // i = 0..8
1:  cmp x23, #9
    b.hs 2f
    cbz x23, 10f
    HL_PUT hl_rj_csep
10: HL_PUT hl_rj_c1
    mov x0, x23
    bl hl_rec_suf
    mov x24, x0
    bl hl_c_len
    mov x1, x0
    mov x0, x24
    bl SYM(out_bytes)
    add x24, x19, #HPR_COMP
    mov x9, #HPRC_SIZE
    madd x24, x23, x9, x24
    ldr x9, [x24, #HPRC_PRESENT]
    cbz x9, 15f
    HL_PUT hl_rj_cp
    ldr x0, [x24, #HPRC_LEN]
    bl SYM(out_u64)
    HL_PUT hl_rj_cs
    add x0, x24, #HPRC_HEX
    mov x1, #64
    bl SYM(out_bytes)
    HL_PUT hl_rj_cm
    ldr x0, [x24, #HPRC_MODE]
    bl SYM(out_u64)
    HL_PUT hl_rj_ce
    b 19f
15: HL_PUT hl_rj_ca
19: add x23, x23, #1
    b 1b

2:  HL_PUT hl_rj_t1
    cbnz x21, 3f
    HL_PUT hl_rj_prep_end
    b 4f
3:  add x9, x19, #HPR_ERR_J
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_rj_fail_end

4:  mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    mov x0, x20
    ldp x1, x2, [sp, #64]
    mov x3, #0644
    bl hl_write_new_file
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_emit_private_recovery_fail(x0=HL_CTX *hl, x1=uint64_t is_integrity) -> 0 (fault kept), 1 (retry), NOT_MINE
// Acquires HOLD_TWO, re-checks store_look, writes complete recovery-before backup + recovery-prepared.json +
// recovery-failed.json (matching br 0.7.6 schema_migration.rs::recover_engine_admission_with_complete_backup),
// drops HOLD_TWO, and keeps br's exact DATABASE_ERROR or INTERNAL_ERROR via error_put + fault_keep.
.p2align 2
hl_emit_private_recovery_fail:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87]: char usec[8]
    mov x19, x0                     // hl
    mov x20, x1                     // is_integrity (0=schema DATABASE_ERROR, 1=integrity INTERNAL_ERROR)
    ldr x9, [x19, #HL_EMIT_FAULT]
    cbz x9, .Lpr_nm
    ldr x9, [x19, #(HL_DIAG_ERR + 8)]
    cbz x9, .Lpr_nm

    mov x0, #HPR_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // pr (zero-initialized by arena_alloc)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]     // saved out_len for fault_keep and scratch out_taken

    // 1. Acquire HOLD_TWO and re-verify store_look under locks!
    ldr x0, [x19, #HL_SU]
    mov x1, #HOLD_TWO
    add x2, x21, #HPR_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lpr_nm

    ldr x0, [x19, #HL_SU]
    add x1, x21, #HPR_LOOK
    bl SYM(store_look)
    add x0, x19, #HL_LOOK
    add x1, x21, #HPR_LOOK
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    cbnz x0, 10f
    add x0, x21, #HPR_HOLD
    bl SYM(hold_drop)
    mov x0, #1                      // retry!
    b .Lpr_ret

10: // 2. Canonicalize parent dir of SU_DB and extract db_base
    ldr x23, [x19, #HL_SU]
    ldp x24, x25, [x23, #SU_DB]     // db_p, db_n
    mov x9, x25
11: cbz x9, 12f
    sub x9, x9, #1
    ldrb w10, [x24, x9]
    CMP_SEP w10
    b.ne 11b
    // Found '/' at x9
    add x10, x9, #1
    add x11, x24, x10               // base_p
    sub x12, x25, x10               // base_n
    add x13, x21, #HPR_BASE
    stp x11, x12, [x13]
    // Copy parent (or "/" if x9 == 0)
    cbnz x9, 115f
    mov x9, #1
115: mov x0, x24
    mov x1, x9
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    add x1, x21, #HPR_PAR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lpr_drop_nm
    b 13f
12: // No '/' -> parent is "."
    add x13, x21, #HPR_BASE
    stp x24, x25, [x13]
    ADDR x0, hl_dot
    add x1, x21, #HPR_PAR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lpr_drop_nm

13: // Build canon_db = HPR_PAR + "/" + HPR_BASE
    add x9, x21, #HPR_PAR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT_C '/'
    add x9, x21, #HPR_BASE
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_CDB
    bl SYM(out_taken)

    // 3. Check <HPR_PAR>/.br_recovery/schema-migrations has no prior runs (never bypass fail-closed latch!)
    add x9, x21, #HPR_PAR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_dir_sm
    mov x1, #31                     // "/.br_recovery/schema-migrations"
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    bl hl_dir_has_entries
    cbnz x0, .Lpr_drop_nm

    // 4. Format run_dir = <HPR_PAR>/.br_recovery/schema-migrations/<YYYYMMDDTHHMMSS.uuuuuuZ>-<pid>-0
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    add x12, x21, #HPR_NOW
    cbnz x10, 14f
    mov x0, x12
    bl SYM(sys_clock)
    b 15f
14: str x10, [x12]
    str w11, [x12, #8]
    str wzr, [x12, #12]
15: add x0, x21, #HPR_NOW
    add x1, x21, #HPR_RFC
    bl SYM(date_format_chrono)

    add x9, x21, #HPR_PAR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_dir_sm
    mov x1, #31
    bl SYM(out_bytes)
    HL_PUT_C '/'
    add x9, x21, #HPR_RFC
    ldp x23, x24, [x9]
    cmp x24, #19
    b.lo .Lpr_drop_nm
    mov x25, #0
16: cmp x25, #19
    b.hs 17f
    ldrb w0, [x23, x25]
    add x25, x25, #1
    cmp w0, #'-'
    b.eq 16b
    cmp w0, #':'
    b.eq 16b
    bl hl_out_ch
    b 16b
17: HL_PUT_C '.'
    add x9, x21, #HPR_NOW
    ldr w9, [x9, #8]                // ns
    mov w10, #1000
    udiv w9, w9, w10                // usec
    mov w10, #10
    mov x11, #6
18: sub x11, x11, #1
    udiv w12, w9, w10
    msub w13, w12, w10, w9
    add w13, w13, #'0'
    add x14, sp, #80
    strb w13, [x14, x11]
    mov w9, w12
    cbnz x11, 18b
    add x0, sp, #80
    mov x1, #6
    bl SYM(out_bytes)
    HL_PUT hl_pr_z_dash
    bl SYM(sys_getpid)
    bl SYM(out_u64)
    HL_PUT hl_pr_dash0
    mov x0, x22
    add x1, x21, #HPR_RUN_DIR
    bl SYM(out_taken)

    // Build before_dir = HPR_RUN_DIR + "/recovery-before"
    add x9, x21, #HPR_RUN_DIR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_suf_rec_before
    mov x1, #16
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_BEFORE
    bl SYM(out_taken)

    // 5. Create .br_recovery, .br_recovery/schema-migrations, run_dir, recovery-before
    add x9, x21, #HPR_PAR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_dir_rec
    mov x1, #13
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    bl hl_mkdir_dir
    cbnz x0, .Lpr_drop_nm

    add x9, x21, #HPR_PAR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_dir_sm
    mov x1, #31
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    bl hl_mkdir_dir
    cbnz x0, .Lpr_drop_nm

    add x9, x21, #HPR_RUN_DIR
    ldr x0, [x9]
    mov x1, #0755
    bl SYM(sys_mkdir)
    cbnz x0, .Lpr_drop_nm

    add x9, x21, #HPR_BEFORE
    ldr x0, [x9]
    mov x1, #0755
    bl SYM(sys_mkdir)
    cbnz x0, .Lpr_drop_nm

    // 6. Snapshot & copy all 9 family components into recovery-before/
    mov x23, #0                     // i = 0..8
20: cmp x23, #9
    b.hs 30f
    mov x0, x23
    bl hl_rec_suf
    mov x24, x0                     // suf cstr
    bl hl_c_len
    mov x25, x0                     // suf len
    // src = HPR_CDB + suf
    add x9, x21, #HPR_CDB
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x25
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)

    mov x0, #AT_FDCWD
    add x9, x21, #HPR_TMP
    ldr x1, [x9]
    add x2, x21, #HPR_STAT
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 29f                        // present stays 0
    tbnz x0, #63, .Lpr_drop_nm
    add x9, x21, #HPR_STAT
    HL_LOAD_MODE w26, x9
    and w10, w26, #HL_S_IFMT
    cmp w10, #HL_S_IFREG
    b.ne .Lpr_drop_nm

    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    add x1, x21, #HPR_MAP
    bl SYM(file_map)
    cbnz x0, .Lpr_drop_nm

    // Record component witness (present=1, len, unix_mode, sha256 hex)
    add x9, x21, #HPR_COMP
    mov x10, #HPRC_SIZE
    madd x9, x23, x10, x9
    mov x10, #1
    str x10, [x9, #HPRC_PRESENT]
    add x10, x21, #HPR_MAP
    ldp x0, x1, [x10]
    str x1, [x9, #HPRC_LEN]
    str x26, [x9, #HPRC_MODE]
    cbnz x0, 21f
    ADDR x0, hl_empty_str           // non-null ptr for 0-byte sha256
21: add x2, x21, #HPR_SHA
    bl SYM(sha256)
    // Hex-encode 32 raw bytes into HPRC_HEX (64 bytes)
    add x9, x21, #HPR_COMP
    mov x10, #HPRC_SIZE
    madd x9, x23, x10, x9
    add x9, x9, #HPRC_HEX
    add x10, x21, #HPR_SHA
    ADDR x11, hl_hex_lo
    mov x12, #0
22: cmp x12, #32
    b.hs 23f
    ldrb w13, [x10, x12]
    lsr w14, w13, #4
    ldrb w14, [x11, x14]
    strb w14, [x9], #1
    and w14, w13, #15
    ldrb w14, [x11, x14]
    strb w14, [x9], #1
    add x12, x12, #1
    b 22b

23: // dst = HPR_BEFORE + "/" + HPR_BASE + suf
    add x9, x21, #HPR_BEFORE
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT_C '/'
    add x9, x21, #HPR_BASE
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, x25
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    add x9, x21, #HPR_TMP
    ldr x0, [x9]
    add x10, x21, #HPR_MAP
    ldp x1, x2, [x10]
    and x3, x26, #0777
    bl hl_write_new_file
    cbnz x0, .Lpr_drop_nm

29: add x23, x23, #1
    b 20b

30: // 7. Build JSON-quoted strings and inner/full error strings
    add x9, x21, #HPR_CDB
    ldp x0, x1, [x9]
    add x2, x21, #HPR_DB_J
    bl SYM(err_jtext)
    add x9, x21, #HPR_BEFORE
    ldp x0, x1, [x9]
    add x2, x21, #HPR_BP_J
    bl SYM(err_jtext)

    cbnz x20, 32f
    // is_integrity == 0: err_full = "Database error: " + HL_DIAG_ERR
    HL_PUT hl_pr_db_pre
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_ERR_FULL
    bl SYM(out_taken)
    b 34f
32: // is_integrity == 1: inner = hl_pr_int_1 + HL_DIAG_ERR + hl_pr_int_2
    HL_PUT hl_pr_int_1
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_pr_int_2
    mov x0, x22
    add x1, x21, #HPR_INNER
    bl SYM(out_taken)
    HL_PUT hl_pr_int_pre
    add x9, x21, #HPR_INNER
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_ERR_FULL
    bl SYM(out_taken)

34: add x9, x21, #HPR_ERR_FULL
    ldp x0, x1, [x9]
    add x2, x21, #HPR_ERR_J
    bl SYM(err_jtext)

    // 8. Write recovery-prepared.json and recovery-failed.json
    add x9, x21, #HPR_RUN_DIR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_suf_rec_prep
    mov x1, #23
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    mov x0, x21
    add x9, x21, #HPR_TMP
    ldr x1, [x9]
    mov x2, #0
    bl hl_write_rec_receipt
    cbnz x0, .Lpr_drop_nm

    add x9, x21, #HPR_RUN_DIR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, hl_suf_rec_fail
    mov x1, #21
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_TMP
    bl SYM(out_taken)
    mov x0, x21
    add x9, x21, #HPR_TMP
    ldr x1, [x9]
    mov x2, #1
    bl hl_write_rec_receipt
    cbnz x0, .Lpr_drop_nm

    // 9. Drop HOLD_TWO before emitting error
    add x0, x21, #HPR_HOLD
    bl SYM(hold_drop)

    // 10. Emit exact br error via error_put + fault_keep!
    HL_PUT hl_pr_wrap
    add x9, x21, #HPR_BEFORE
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, x21, #HPR_WRAP
    bl SYM(out_taken)

    cbnz x20, 40f
    // DATABASE_ERROR: context = {"wrapper_context": wrap_j}
    add x9, x21, #HPR_WRAP
    ldp x0, x1, [x9]
    add x2, x21, #HPR_JVALS
    bl SYM(err_jtext)
    ADDR x9, hl_ek_wrapper_ctx
    add x10, x21, #HPR_KEYS
    str x9, [x10]
    mov x0, x10
    add x1, x21, #HPR_JVALS
    mov x2, #1
    add x3, x21, #HPR_CTX
    bl SYM(err_ctx_object)

    add x10, x21, #HPR_PARTS
    add x9, x21, #HPR_WRAP
    ldp x0, x1, [x9]
    stp x0, x1, [x10]
    ADDR x0, hl_pr_col_db
    mov x1, #hl_pr_col_db_len
    stp x0, x1, [x10, #16]
    add x9, x19, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    stp x0, x1, [x10, #32]

    ADDR x0, hl_ec_database
    mov x1, x10
    mov x2, #3
    mov x3, #0
    add x4, x21, #HPR_CTX
    bl SYM(error_put)
    mov x1, x22
    bl SYM(fault_keep)
    mov x0, #0
    b .Lpr_ret

40: // INTERNAL_ERROR: context = {"message": inner_j, "wrapper_context": wrap_j}
    add x9, x21, #HPR_INNER
    ldp x0, x1, [x9]
    add x2, x21, #HPR_JVALS
    bl SYM(err_jtext)
    add x9, x21, #HPR_WRAP
    ldp x0, x1, [x9]
    add x2, x21, #(HPR_JVALS + 16)
    bl SYM(err_jtext)
    ADDR x9, hl_ek_message
    ADDR x10, hl_ek_wrapper_ctx
    add x11, x21, #HPR_KEYS
    stp x9, x10, [x11]
    mov x0, x11
    add x1, x21, #HPR_JVALS
    mov x2, #2
    add x3, x21, #HPR_CTX
    bl SYM(err_ctx_object)

    add x10, x21, #HPR_PARTS
    add x9, x21, #HPR_WRAP
    ldp x0, x1, [x9]
    stp x0, x1, [x10]
    ADDR x0, hl_pr_col_int
    mov x1, #hl_pr_col_int_len
    stp x0, x1, [x10, #16]
    add x9, x21, #HPR_INNER
    ldp x0, x1, [x9]
    stp x0, x1, [x10, #32]

    ADDR x0, hl_ec_internal
    mov x1, x10
    mov x2, #3
    mov x3, #0
    add x4, x21, #HPR_CTX
    bl SYM(error_put)
    mov x1, x22
    bl SYM(fault_keep)
    mov x0, #0
    b .Lpr_ret

.Lpr_drop_nm:
    add x0, x21, #HPR_HOLD
    bl SYM(hold_drop)
.Lpr_nm:
    mov x0, #NOT_MINE
.Lpr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// SECTION 7: Public Entry Points (heal_startup & heal_on_dir_fail)
// ============================================================================

// hl_beside(x0 = db path, x1 = "-shm") -> x0 = its size, -1 where there is no such regular file
.p2align 2
hl_beside:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl SYM(c_length)
    mov x21, x0
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x9, #0
1:  ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x21
    b.ls 1b
    add x9, x0, x21
    ldr w10, [x20]
    str w10, [x9]
    strb wzr, [x9, #4]
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #48
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne 8f
    ldr x0, [x9, #STAT_SIZE_OFF]
    b 9f
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

FN(heal_shm_short)
#ifdef OS_WIN
    mov x0, #0                      // the engine keeps its index in memory there, and never reads that file
    ret
#endif
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, hl_x_shm
    bl hl_beside
    mov x9, #32768
    cmp x0, x9
    b.hs 8f                         // none, too
    str x0, [sp, #32]
    mov x0, x20
    bl SYM(wal_head_good)           // without a good head there is no WAL for br
    cbz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #96
    b.lo 1f
    ldr x9, [x20, #DB_SHM]
    cbz x9, 8f
    mov x0, x20
    bl SYM(wal_index_cut)
    b 9f
1:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(heal_shm_short)

// hl_complete(x0 = HL_CTX *), whose database is of this schema -> 1: something was missing there, it is made, and the command begins again; 0: nothing to do, or nothing that can be done here;
// NOT_MINE: it can't be made
.p2align 2
hl_complete:
    ldr x9, [x0, #HL_EMIT_FAULT]
    cbnz x9, 1f
    ldr x9, [x0, #HL_CMD_ID]        // not sure yet, but for this one, which has read its line by then
    cmp x9, #CMD_CONFIG_DELETE
    b.ne 8f
1:
    ldr x9, [x0, #HL_NO_DB]
    ldr x10, [x0, #HL_LOOSE_NS]
    orr x9, x9, x10
    ldr x10, [x0, #HL_HAS_TORN_WAL]
    orr x9, x9, x10
    ldr x10, [x0, #HL_WAL_UNINDEXED]
    orr x9, x9, x10
    cbnz x9, 8f
    ldr x9, [x0, #HL_HDR_VER]
    ldr x10, [x0, #HL_EFF_VER]
    cmp x9, x10
    b.ne 8f
    ldr x9, [x0, #HL_CMD_ID]        // these read what is there
    cmp x9, #CMD_WHERE
    b.eq 8f
    cmp x9, #CMD_INFO
    b.eq 8f
    cmp x9, #CMD_INIT
    b.eq 8f
    cmp x9, #CMD_CONFIG_LIST
    b.eq 8f
    cmp x9, #CMD_CONFIG_GET
    b.eq 8f
    cmp x9, #CMD_CONFIG_SET
    b.eq 8f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #HL_SU]
    str x9, [sp, #16]
    add x0, x0, #HL_DB
    str x0, [sp, #24]
    bl SYM(schema_short)
    cbz x0, 7f
    ldr x0, [sp, #24]
    ldr x1, [sp, #16]
    bl hl_merge_waits
    cmp x0, #1
    b.eq 6f
    cbnz x0, 7f
    ldr x0, [sp, #16]
    bl SYM(schema_complete)
    b 7f
6:  mov x0, #0
7:  ldp x29, x30, [sp], #32
    ret
8:  mov x0, #0
    ret

BSS_SYM(g_pm_why, 16, 3)
TEXT
// hl_merge_waits(x0 = a DB of this schema, which lacks something) -> 0: no merge waits in it, and `br` completes it; 1: one does, and the command will be refused for it before that; NOT_MINE: the
// command only reads, and for that br refuses to open the database to write. Its error is kept, with the warning before it
//   x1 SETUP  x19 DB, a copy with all the roots that there are  x20 CTX_OUT_LEN  x21 SETUP  [sp, #48] STR
.p2align 2
hl_merge_waits:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x0
    mov x21, x1
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x1, x20
    mov x2, #DB_SIZE
    bl hl_memcpy
    mov x0, x19
    mov w1, #1
    ADDR x2, hl_any_master_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr w9, [x19, #DB_ROOT_METADATA]
    cbz w9, 8f
    mov x0, x19
    bl SYM(db_unmerged)
    cbz x0, 9f
    bl SYM(open_refused_disposition)
    cmp x0, #1                      // RF_DISP_REFUSE
    b.eq 7f
    cbz x0, 8f                      // `sync --merge`, say
    mov x0, x19
    bl SYM(heal_emit_pending_merge_ro)
    cmp x0, #1
    b.ne 6f
    mov x0, x21
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 6f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_pm_f1
    ADDR x9, SYM(g_pm_why)
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_pm_f2
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_sync_conflict)
    mov x1, x20
    bl SYM(fault_keep)
6:  mov x0, #NOT_MINE
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// hl_migrate(x0 = HL_CTX *) -> 0: the database was of schema 13 to 18, and it is migrated in place (g_notice says so); 1: it isn't one that br migrates; NOT_MINE: an error, with br's words
.p2align 2
hl_migrate:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR the copy of before  [sp, #48]: STR why not  [sp, #64]: the old version
    mov x19, x0
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #13
    b.lo 1f
    cmp x9, #18
    b.hi 1f
    ldr x9, [x19, #HL_WAL_UNINDEXED]
    ldr x10, [x19, #HL_HAS_TORN_WAL]
    orr x9, x9, x10
    cbnz x9, 1f
    ldr x9, [x19, #HL_CMD_ID]
    cmp x9, #CMD_INFO               // it lists what a migration leaves behind, and br leaves other files than the port
    b.eq 1f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [sp, #48]
    ldr x0, [x19, #HL_SU]
    mov x1, #0
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl SYM(doc_migrate_startup)
    cbz x0, 2f
    cmn x0, #1
    b.eq 1f
    cmp x0, #1
    b.ne 3f
    str x0, [x19, #HL_MIG_REFUSED]
    ldp x9, x10, [sp, #48]
    add x11, x19, #HL_MIG_WHY
    stp x9, x10, [x11]
1:  mov x0, #1
    b 9f
2:  ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbz x1, 21f
    bl SYM(out_bytes)
21: HL_PUT hl_reb_1
    ldr x0, [sp, #64]
    bl SYM(out_u64)
    HL_PUT hl_mig_2
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    HL_PUT hl_mig_3
    mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    bl SYM(changes_done)            // the new database is whole: the command may begin again on it
    mov x0, #0
    b 9f
3:  sub x0, x0, #0x100
    mov x1, x20
    bl SYM(fault_keep)
    mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hl_said_first(): what g_notice says already, put out before the next words of it
.p2align 2
hl_said_first:
    ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbnz x1, 1f
    ret
1:  stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #16
    ret

// hl_observable(x0 = HL_CTX *) -> 0: the older schema opens for a command that only looks (`sync --status`, `sync --reconcile --dry-run`, lists that mustn't import); NOT_MINE: it
// doesn't, with br's words if they are known
.p2align 2
hl_observable:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    // If unindexed WAL has committed frames (> 0), observational read-only open hits BusyRecovery (NOT_MINE).
    // If unindexed WAL has 0 frames (32B header-only), fsqlite reloads sqlite_master first: emit exact diag if malformed, else NOT_MINE!
    ldr x9, [x19, #HL_WAL_UNINDEXED]
    cbz x9, 5f
    ldr x10, [x19, #HL_WAL_SIZE]
    cmp x10, #HL_WAL_HDR_SZ
    b.eq 5f
    bl hl_fast_open_disabled
    cbnz x0, 9f
    ldr x9, [x19, #HL_SU]
    ldp x0, x1, [x9, #SU_DB]
    bl SYM(wal_marked)
    mov x1, x0
    mov x0, x19
    bl hl_lost_frames
    b 9f
5:  add x0, x19, #HL_DB
    add x1, x19, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cbz x0, 6f
    cmp x0, #1
    b.ne 9f
    mov x0, x19
    bl hl_emit_schema_diag_fault
    b 9f
6:  ldr x9, [x19, #HL_WAL_UNINDEXED]
    cbz x9, 7f
    ldr x9, [x19, #HL_SU]
    ldp x0, x1, [x9, #SU_DB]
    bl SYM(wal_marked)
    cbz x0, 9f
    mov x0, x19
    bl hl_emit_obs_unindexed_fault
    b 9f
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_copy_mended(x0 = HL_CTX *, x1 = has the engine marked this database) -> 0 if its engine has nothing to repair in the copy of it that it looks through
.p2align 2
hl_copy_mended:
    cbnz x1, 1f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x19, [x0, #HL_SU]
    ldr x0, [x19, #SU_DB]
    bl SYM(recover_unsound)
    cbnz x0, 9f
    add x0, x19, #SU_DB
    bl SYM(copy_index_fault)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
1:  mov x0, #0
    ret

// hl_lost_frames(x0 = HL_CTX *, x1 = has the engine marked this database) -> nothing. An older schema, a WAL with frames, and no index for them, for a command that
// only looks or writes with --no-db: br indexes a copy of the frames, says what is wrong with them or with the schema, and otherwise it is busy. Without the mark
// the engine first looks that copy through, and says what it repairs: where there is something to repair, that is left out.
.p2align 2
hl_lost_frames:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: what is wrong, [sp, #48]: the engine's mark
    mov x19, x0
    str x1, [sp, #48]
    ldr x9, [x19, #HL_EMIT_FAULT]
    cbz x9, 9f
    add x0, x19, #HL_DB
    add x1, sp, #32
    bl SYM(wal_frames_refused)
    cbz x0, 1f
    ldr x0, [x19, #HL_SU]
    mov x1, #(1 | 32)               // REFUSE_KIND_CONFLICT | REFUSE_FAULT
    add x2, sp, #32
    bl SYM(open_refused)
    b 9f
1:  ldr x9, [x19, #HL_NO_DB]
    cbz x9, 2f
    mov x0, x19
    ldr x1, [sp, #48]
    bl hl_copy_mended
    cbnz x0, 9f
    ldr x0, [x19, #HL_SU]
    mov x1, #(4 | 32)               // REFUSE_BUSY | REFUSE_FAULT
    mov x2, #0
    bl SYM(open_refused)
    b 9f
2:  add x0, x19, #HL_DB
    add x1, x19, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cbz x0, 3f
    cmp x0, #1
    b.ne 9f
    mov x0, x19
    bl hl_emit_schema_diag_fault
    b 9f
3:  mov x0, x19
    ldr x1, [sp, #48]
    bl hl_copy_mended
    cbnz x0, 9f
    ldr x9, [x19, #HL_SU]
    ldr x0, [x9, #SU_DB]
    add x1, x19, #HL_DB
    bl SYM(heal_shm_short)          // with such an index the engine is busy before anybody reads the schema
    cbz x0, 4f
    ldr x0, [x19, #HL_SU]
    mov x1, #(4 | 32)               // REFUSE_BUSY | REFUSE_FAULT
    mov x2, #0
    bl SYM(open_refused)
    b 9f
4:  ldr x0, [x19, #HL_SU]
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 9f
    mov x0, x19
    bl hl_emit_pm_unknown_notice
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl SYM(error_database_busy_recovery)
    mov x1, x20
    bl SYM(fault_keep)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
FN(heal_look_open)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: what is wrong with the frames
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DB]
    ADDR x1, hl_x_shm
    bl hl_beside
    mov x9, #32768
    cmp x0, x9
    b.hs 8f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x0, [x19, #SU_DB]
    mov x1, x21
    bl SYM(heal_open_any_schema)
    cbnz x0, 8f
    ldr x0, [x19, #SU_DB]
    mov x1, x21
    bl SYM(heal_shm_short)
    cbz x0, 8f
    ldr x9, [x21, #DB_WAL]
    cbz x9, 8f
    mov x0, x21
    add x1, sp, #48
    bl SYM(wal_frames_refused)
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 1f
    mov x0, x19
    mov x1, #(4 | 8)                // REFUSE_BUSY | REFUSE_WARN_ONLY
    mov x2, #0
    bl SYM(open_refused)
    cbnz x0, 8f
1:  mov x9, #0
2:  ldr x10, [x21, x9]
    str x10, [x20, x9]
    add x9, x9, #8
    cmp x9, #DB_SIZE
    b.lo 2b
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(heal_look_open)
RODATA
hl_x_shm: .ascii "-shm"
TEXT
.p2align 2

// hl_no_source(x0 = HL_CTX *) -> 2 with HL_AUDIT_ERR: there is nothing to rebuild the database from. NOT_MINE where br tries its migration first
hl_no_source:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #13
    b.lo 1f
    ldr x9, [x19, #HL_MIG_REFUSED]
    cbz x9, 8f
    ldr x9, [x19, #(HL_MIG_WHY + 8)]
    cbz x9, 8f
1:  ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_ns_1
    ldr x0, [x19, #HL_EFF_VER]
    bl SYM(out_u64)
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #13
    b.hs 2f
    HL_PUT hl_ns_2
    ldr x0, [x19, #HL_EFF_VER]
    bl SYM(out_u64)
    b 3f
2:  HL_PUT hl_ns_21
    add x9, x19, #HL_MIG_WHY
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    HL_PUT hl_ns_22
3:  HL_PUT hl_ns_3
    mov x0, x20
    add x1, x19, #HL_AUDIT_ERR
    bl SYM(out_taken)
    mov x0, #2
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_source_refused(x0 = HL_CTX *) -> 2 with HL_AUDIT_ERR: the check before the import doesn't take issues.jsonl. NOT_MINE if it isn't that
hl_source_refused:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_je_checked)
    stp xzr, xzr, [x9]
    ADDR x9, SYM(g_je_unread)
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    add x0, x19, #HL_JSONL_RAW
    ldr x1, [x19, #HL_SU]
    add x1, x1, #SU_JSONL
    mov x2, #1
    bl SYM(error_jsonl)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ADDR x9, SYM(g_je_checked)
    ldp x10, x11, [x9]
    cbz x11, 8f
    stp x10, x11, [x19, #HL_AUDIT_ERR]
    mov x0, #2
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// hl_lines_checked(x0 = HL_CTX *) -> 0 with HL_UNPROVABLE: a line of issues.jsonl is no issue. 1: each of them is one, though the check before an
// import refuses some. NOT_MINE if neither can be said. An empty id and an id that comes twice are asked for before
hl_lines_checked:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl hl_source_refused
    tbnz x0, #63, 9f
    stp xzr, xzr, [x19, #HL_AUDIT_ERR]
    mov x0, #1
    ADDR x9, SYM(g_je_unread)
    ldr x10, [x9]
    cbz x10, 9f
    mov x0, #NOT_MINE
    ldr x10, [x9, #16]
    cbz x10, 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_unp_jl_pre
    ADDR x9, SYM(g_je_unread)
    ldp x0, x1, [x9, #8]
    bl SYM(out_bytes)
    HL_PUT hl_unp_jl_end
    mov x0, x20
    add x1, x19, #HL_UNPROVABLE
    bl SYM(out_taken)
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// 1: heal_startup left a database of an older schema as it is, without words of its own. No command may answer from it then
BSS_SYM(g_heal_left, 8, 3)

// hl_dup_cfg_cb(x0 = DB_ROW *, x1 = st { u64 count; u64 dup; STR keys[32] }) -> 0, 1 (dup found), NOT_MINE.
.p2align 2
hl_dup_cfg_cb:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] = DB_VAL[1] (24B), [sp, #80] = ncols
    mov x19, x1                     // st
    add x1, sp, #48
    stp xzr, xzr, [x1]
    str xzr, [x1, #16]
    mov x2, #1
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cbz x9, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x20, x21, [sp, #(48 + DV_PTR)]
    ldr x22, [x19, #0]              // count
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    add x10, x19, #16
    add x10, x10, x9, lsl #4
    str x9, [sp, #88]
    mov x0, x20
    mov x1, x21
    ldp x2, x3, [x10]
    bl hl_str_eq
    ldr x9, [sp, #88]
    cbnz x0, 7f                     // duplicate key!
    add x9, x9, #1
    b 1b
2:  cmp x22, #32
    b.hs 9f
    add x10, x19, #16
    add x10, x10, x22, lsl #4
    stp x20, x21, [x10]
    add x22, x22, #1
    str x22, [x19, #0]
    mov x0, #0
    b 10f
7:  mov x9, #1
    str x9, [x19, #8]
    mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// hl_opens_to_write(x0 = HCF_*) -> 1 if `br` opens a database of this schema for writing though nothing is to be imported. It only reads for the commands with
// HCF_RO_FAST, but for orphans, lint with ids, and stats and status, which show the activity (supports_auto_import_read_only_probe). where, info and config look at it in another way
.p2align 2
hl_opens_to_write:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    tbnz x19, #2, 8f                // HCF_OBSERVATIONAL
    bl SYM(line_cmd_id)
    str x0, [sp, #24]
    cmp x0, #CMD_SYNC
    b.eq 7f
    bl SYM(setup_cmd_opens_storage)
    cbz x0, 9f
    tbz x19, #1, 7f                 // HCF_RO_FAST
    ldr x0, [sp, #24]
    cmp x0, #CMD_STATS
    b.eq 1f
    cmp x0, #CMD_STATUS
    b.eq 1f
    cmp x0, #CMD_ORPHANS
    b.eq 7f
    cmp x0, #CMD_LINT
    b.ne 8f
1:  ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    add x1, sp, #32                 // LINE
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x19, [x9, #CTX_FLAGS]       // line_command has set them back to those of the line alone
    cbnz x0, 8f
    ldr x0, [sp, #24]
    cmp x0, #CMD_LINT
    b.ne 2f
    ldr w0, [sp, #(32 + L_NWORDS)]
    cmp w0, #0
    cset x0, ne
    b 9f
2:  add x0, sp, #32
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, eq
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

.p2align 2
hl_v19_pm_cb:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL[1] (24B), [sp, #64] = ncols
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    str xzr, [x1, #16]
    mov x2, #1
    add x3, sp, #64
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cbz x9, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, hl_mk_pm_v1
    mov x3, #hl_mk_pm_v1_len
    bl hl_str_eq
    cbnz x0, 7f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, hl_mk_pm_v2
    mov x3, #hl_mk_pm_v2_len
    bl hl_str_eq
    cbz x0, 8f
7:  mov x9, #1
    str x9, [x19]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// hl_v19_dup_cfg_rebuild_ok(x0 = HL_CTX *hl) -> 1 if a schema-19 database has a key twice in `config` or `metadata`, and may be made anew of issues.jsonl, 2 if br wouldn't, and says so,
// 3 if it would and there is no issues.jsonl, else 0.
// Uses HL_DB (already mapped by hl_open_any_db) so db_open/wal_load globals (g_wal_opened_ok etc.) are never perturbed!
.p2align 2
hl_v19_dup_cfg_rebuild_ok:
    sub sp, sp, #576
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..559] = cfg_st (528B: count, dup, keys[32])
    // [sp, #560..567] = flag u64
    mov x19, x0                     // hl
    add x20, x19, #HL_DB            // DB * already populated by hl_open_any_db
    ldr x9, [x20, #(DB_MAIN + 8)]
    cbz x9, 9f                      // 0-byte or unmapped DB
    // Walk sqlite_master (root 1) to locate config, dirty_issues, metadata without touching db_open globals
    mov x0, x20
    mov w1, #1
    ADDR x2, hl_any_master_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [x19, #HL_HURT]
    cbnz x9, 1f
    ldr w1, [x20, #DB_ROOT_CONFIG]
    cbz w1, 9f
    stp xzr, xzr, [sp, #32]         // count=0, dup=0
    ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_READ]
    mov x0, x20
    ADDR x2, hl_dup_cfg_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbz x0, #63, 11f
    ADDR x9, SYM(g_hurt)            // the table's own first page is hurt: `br` can't look for doubled keys in it, and makes the database anew, too
    ldr x9, [x9, #HU_READ]
    ldr w10, [x20, #DB_ROOT_CONFIG]
    cmp x9, x10
    b.ne 9f
    mov x0, x20
    mov x1, x9
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w9, [x0]
    cbz w9, 9f                      // a page of zeros is an error that `br` ends with, and one of an index, too
    cmp w9, #2
    b.eq 9f
    cmp w9, #10
    b.eq 9f
    b 1f
11:
    ldr x9, [sp, #40]               // dup
    cbnz x9, 1f
    ldr w1, [x20, #DB_ROOT_METADATA]
    cbz w1, 9f
    stp xzr, xzr, [sp, #32]
    mov x0, x20
    ADDR x2, hl_dup_cfg_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    ldr x9, [sp, #40]
    cbz x9, 9f
1:  mov x0, x20
    bl SYM(hurt_hides_marks)
    mov x9, x0
    mov x0, #2
    cbnz x9, 10f
    // Refuse silent rebuild if pending sync-merge marker exists in metadata
    ldr w1, [x20, #DB_ROOT_METADATA]
    cbz w1, 2f
    str xzr, [sp, #560]
    mov x0, x20
    ADDR x2, hl_v19_pm_cb
    add x3, sp, #560
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    ldr x9, [sp, #560]
    cbnz x9, 9f
2:  // Map SU_JSONL into HL_JSONL_RAW
    ldr x9, [x19, #HL_SU]
    ldr w10, [x9, #SU_HAS_JSONL]
    cbnz w10, 3f
    ldr x10, [x19, #HL_HURT]
    cbnz x10, 9f
    ldr x10, [sp, #40]              // not for a hurt page: a key that stands there twice
    cbz x10, 9f
    mov x0, #3
    b 10f
3:
    ldr x0, [x9, #SU_JSONL]
    add x1, x19, #HL_JSONL_RAW
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #576
    ret

// hl_line_renames() -> 1 if the line has --rename-prefix, else 0
.p2align 2
hl_line_renames:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    // [sp, #32..63]: LINE
    str x19, [sp, #16]
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.ne 8f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    mov x0, #CMD_SYNC
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x19, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_RENAME_PREFIX
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t heal_startup(SETUP *su, int64_t emit_fault)
// Returns:
//   0        = proceed normally (schema 19, ignored command, or clean stale DB handed to Part 2 / existing path)
//   1        = read-only fallback to --no-db (g_notice already set; setup.S sets SC_NO_DB=1 & F_NO_DB)
//   NOT_MINE = unported (CTX_FAULT == 0) or exact br error emitted via fault_keep (CTX_FAULT != 0)
FN(heal_startup)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR tmp_ctx
    // [sp, #64]:     how often it began
    mov x19, x0                     // su
    mov x20, x1                     // emit_fault
    str xzr, [sp, #64]

    // Fast path: no DB -> nothing to do
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .Lhs_ok

.Lhs_begin:
    // Allocate HL_CTX
    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // hl
    mov x0, x19
    add x1, x21, #HL_LOOK
    bl SYM(store_look)
    str x19, [x21, #HL_SU]
    str x20, [x21, #HL_EMIT_FAULT]
    bl SYM(setup_no_db)
    str x0, [x21, #HL_NO_DB]
    mov x0, x21
    bl hl_classify_cmd

    ldr x22, [x21, #HL_CF]
    tbnz x22, #0, .Lhs_ok           // HCF_IGNORED -> skip
    tbz x22, #4, .Lhs_ok            // !HCF_STORAGE_CMD -> skip

    // Under --no-db, ONLY commands with HCF_NODB_WRITE inspect the DB for the pending-merge/schema gate!
    ldr x9, [x21, #HL_NO_DB]
    cbz x9, 1f
    tbz x22, #3, .Lhs_ok            // read-only --no-db -> never inspect DB!

1:  // Probe DB (handles schema 0..20+, WAL, unindexed WAL, SHM, loose ns sidecars)
    mov x0, x21
    bl hl_open_any_db
    tbz x22, #5, 103f               // HCF_OLD_ONLY
    cmp x0, #HP_STALE
    b.eq 1035f
    cmp x0, #HP_NO_UPGRADE
    b.eq 1034f
    cmp x0, #HP_CURRENT_19
    b.ne .Lhs_ok
    mov x0, x21                     // whatever else it lacks, a sync makes as well
    bl hl_complete
    cmp x0, #1
    b.eq .Lhs_retry
    tbnz x0, #63, .Lhs_nm
    b .Lhs_ok
1034:
    ldr x9, [x21, #HL_NO_DB]
    cbnz x9, 1036f
    mov x0, x21
    bl hl_only_newer
    cbz x0, .Lhs_ok
    cbz x20, .Lhs_nm
    tbz x22, #6, 1036f              // HCF_MERGES
    mov x0, x21
    bl hl_newer_said
    b .Lhs_nm
1035: tbnz x22, #7, .Lhs_ok         // HCF_LOOKS
    b 103f
1036: mov x0, #HP_NO_UPGRADE
    b 103f
103: cmp x0, #HP_CURRENT_19
    b.eq .Lhs_v19_dup
    cmp x0, #HP_UNHANDLED
    b.ne 104f
    ldr x9, [x21, #HL_WAL_BROKEN]
    cbz x9, .Lhs_ok
    ldr x9, [x21, #HL_HDR_VER]
    cmp x9, #HL_SCHEMA_VER
    b.lo .Lhs_nm
    b .Lhs_ok
104:
    cmp x0, #HP_UNHANDLED
    b.eq .Lhs_ok                    // let downstream / existing code handle corrupt DB or torn WAL

    // `br` can't open it at all where the index is too short for its head, and never comes to the version
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbz x9, 105f
    str x0, [sp, #72]
    ldr x0, [x19, #SU_DB]
    add x1, x21, #HL_DB
    bl SYM(heal_shm_short)
    mov x9, x0
    ldr x0, [sp, #72]
    cbz x9, 105f
    ldr x9, [x21, #HL_NO_DB]
    cbz x9, .Lhs_ok                 // wal.S has the words
    cbz x20, .Lhs_nm
    mov x0, x19
    mov x1, #(4 | 32)               // REFUSE_BUSY | REFUSE_FAULT
    mov x2, #0
    bl SYM(open_refused)
    b .Lhs_nm
105:
    // `gate list` and `capacity exemptions` read an older schema as it is where its WAL has frames and nobody has asked for it before
    ldr x9, [x21, #HL_WAL_SIZE]
    cmp x9, #HL_WAL_HDR_SZ
    b.ls 1051f
    ldr x9, [x21, #HL_NO_DB]
    cbnz x9, 1051f
    str x0, [sp, #72]
    bl SYM(recover_unasked)
    cbz x0, 1050f
    cbz x20, .Lhs_nm                // where the engine can't open it, br's words don't depend on that
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs .Lhs_nm
    add x0, x21, #HL_DB
    add x1, x21, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cmp x0, #1
    b.ne .Lhs_nm
    b 40017f
1050:
    ldr x0, [sp, #72]
1051:
    // We have a non-19 schema! (HP_STALE or HP_NO_UPGRADE)
    // Must only emit errors if emit_fault != 0 (otherwise return NOT_MINE cleanly)
    cbz x20, .Lhs_nm
    str x0, [sp, #72]
    bl SYM(setup_jsonl_outside)     // it isn't made anew from a file elsewhere
    mov x9, x0
    ldr x2, [sp, #72]               // probe_rc
    ldr x10, [x21, #HL_NO_DB]
    cbnz x10, 106f
    cmp x2, #HP_NO_UPGRADE          // a newer one is never made anew
    b.eq 106f
    cbnz x9, .Lhs_nm
106:

    // ---- Branch 1: --no-db with HCF_NODB_WRITE ----
    ldr x9, [x21, #HL_NO_DB]
    cbz x9, 2f
    // Under --no-db, br inspects the DB read-only under the lock first: if the WAL is unindexed (no valid SHM index),
    // br refuses with SYNC_CONFLICT ("unable to open database file" when SHM absent, or "database is busy (recovery in progress)" when SHM stale/blank)!
    mov x0, x21
    bl hl_newer_loose
    cbnz x0, .Lhs_nm
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbz x9, 11f
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs 10f
    add x0, x21, #HL_DB
    add x1, x21, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cmp x0, #1
    b.eq 13f                        // whether its WAL has an index doesn't matter then
10: mov x0, x21
    bl hl_emit_nodb_unindexed_fault
    mov x0, x21
    bl hl_said_nodb
    b .Lhs_nm
11: // Verify sqlite_master is engine-openable when schema < 19 (emit exact malformed-schema diagnostic if rc == 1!)
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs 12f
    add x0, x21, #HL_DB
    add x1, x21, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cbz x0, 12f
    cmp x0, #1
    b.ne .Lhs_nm
13: mov x0, x21
    bl hl_emit_schema_diag_fault
    mov x0, x21
    bl hl_said_nodb
    b .Lhs_nm
12: mov x0, x19
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, .Lhs_nm
    mov x0, x21
    bl hl_repair_loose_ns
    ADDR x0, hl_no_upg_ctx
    mov x1, #hl_no_upg_ctx_len
    ldr x2, [x21, #HL_EFF_VER]
    bl hl_emit_schema_mismatch_fault
    b .Lhs_nm

2:  // ---- Branch 2: !no_db && HP_NO_UPGRADE (schema > 19, hdr>=19 with WAL<19, or loose ns) ----
    cmp x2, #HP_NO_UPGRADE
    b.eq 201f
    ldr x9, [x21, #HL_CMD_ID]
    cmp x9, #CMD_INIT               // it never heals one
    b.ne 3f
201:
    mov x0, x19
    bl SYM(refused_elsewhere)       // br warns only, and answers from the tracker that the id leads to
    cbnz x0, .Lhs_nm
    // If WAL is unindexed, br hits read-only open/recovery error before schema version refusal!
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbnz x9, .Lhs_nm
    // `config list` and `config get` never fail on newer schema (> 19): they emit sync_merge_pending_unknown warning and fall back to forced read-only mode!
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.ls 205f
    ldr x10, [x21, #HL_LOOSE_NS]
    cbnz x10, 205f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_WHERE
    b.eq 204f
    cmp x0, #CMD_INFO
    b.eq 204f
    cmp x0, #CMD_CONFIG_LIST
    b.eq 204f
    cmp x0, #CMD_CONFIG_GET
    b.ne 2045f
204: mov x0, x21
    bl hl_emit_pm_unknown_notice
4003: mov x9, #1
    ADDR x10, SYM(g_heal_warned)
    str x9, [x10]
    b .Lhs_ok
2045: ldr x9, [x21, #HL_EFF_VER]
205: // Verify sqlite_master opens cleanly before answering!
    cmp x9, #HL_SCHEMA_VER
    b.hs 21f
    add x0, x21, #HL_DB
    add x1, x21, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cbz x0, 21f
    cmp x0, #1
    b.ne .Lhs_nm
    ldr x9, [x21, #HL_LOOSE_NS]
    cbnz x9, .Lhs_nm
    mov x0, x21
    bl hl_emit_schema_diag_fault
    b .Lhs_nm
21: mov x0, x21
    bl hl_gate_alone
    cbz x0, 2101f
    mov x0, x21
    bl hl_only_newer
    cbz x0, 2101f
    mov x0, x21
    bl hl_newer_said
    b .Lhs_nm
2101: // Take HOLD_TWO first (fail cleanly before emitting warning if locks unavailable!)
    mov x0, x19
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, .Lhs_nm
    ldr x9, [x21, #HL_LOOSE_NS]
    cbz x9, 22f
    ldr x9, [x21, #HL_HDR_VER]
    ldr x10, [x21, #HL_EFF_VER]
    cmp x9, x10
    csel x9, x9, x10, hi
    cmp x9, #HL_SCHEMA_VER
    b.hi 22f                        // it tightens nothing beside a newer one
    mov x0, x21
    bl hl_repair_loose_ns
22: // each command that changes nothing says first that it could not look for a pending merge
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // reads only
    b.ne 23f
    mov x0, x21
    bl hl_emit_pm_unknown_notice
23: mov x0, x21
    bl hl_newer_loose
    cbnz x0, .Lhs_nm
    ADDR x0, hl_no_upg_ctx
    mov x1, #hl_no_upg_ctx_len
    ldr x2, [x21, #HL_EFF_VER]
    bl hl_emit_schema_mismatch_fault
    b .Lhs_nm

3:  // ---- Branch 3: !no_db && HP_STALE (hdr_ver < 19 && eff_ver < 19 && !loose_ns) ----
    // 3a. Observational startup (sync --status, or ro_fast && --no-auto-import && --no-auto-flush)
    tbz x22, #2, 4f                 // HCF_OBSERVATIONAL
    mov x0, x21
    bl hl_observable
    cbnz x0, .Lhs_nm
    // ZERO locks acquired! Emit exact observational warning into g_notice and fall back to --no-db!
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    HL_PUT hl_obs_1
    ldr x0, [x21, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_obs_2
    ldr x0, [x21, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_obs_3
    mov x0, x22
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x21
    bl hl_seed_nodb_cache
    mov x0, #1                      // fallback to --no-db!
    b .Lhs_ret

4:  // 3b. Ordinary command on stale schema: br migrates it. Where it doesn't: run COMPLETE audit in memory BEFORE taking any locks!
    mov x0, x21
    bl hl_migrate
    cbz x0, .Lhs_retry
    tbnz x0, #63, .Lhs_nm
    mov x0, x21
    bl hl_audit_stale
    cbnz x0, 400f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 4000f
    mov x0, x21
    bl hl_no_source
    b 400f
4000: // Clean stale DB -> crash-safe rebuild from issues.jsonl into schema 19!
    ldr x9, [x21, #HL_CMD_ID]
    cmp x9, #CMD_INFO               // it lists what a rebuild leaves behind, and br leaves other files than the port: only br's refusals
    b.ne 40001f
    bl hl_info_shows
    cbnz x0, 40005f
40001:
    mov x0, x21
    bl hl_rebuild_from_jsonl
    cbz x0, .Lhs_ok
    cmp x0, #1
    b.eq .Lhs_retry                 // DB or issues.jsonl moved before locks -> re-read from start!
40005: mov x0, x21
    bl hl_source_refused
400: tbnz x0, #63, .Lhs_nm          // NOT_MINE (corrupt / reviewed v13..18 in-place migration / invalid JSONL)
    ldr x9, [x21, #HL_HAS_TORN_WAL]
    cbnz x9, .Lhs_nm                // aged refusal with torn WAL would quarantine before refusing -> NOT_MINE before touching disk!
    cmp x0, #3
    b.ne 4002f
    // these four never fail on malformed stale schema: emit sync_merge_pending_unknown warning and continue RO!
    ldr x9, [x21, #HL_CMD_ID]
    cmp x9, #CMD_CONFIG_LIST
    b.eq 4001f
    cmp x9, #CMD_WHERE
    b.eq 4001f
    cmp x9, #CMD_INFO
    b.eq 4001f
    cmp x9, #CMD_CONFIG_GET
    b.ne 40015f
4001: mov x0, x21
    bl hl_emit_diag_pm_notice
    b 4003b
40015: tbnz x22, #6, 40017f         // HCF_MERGES
    mov x0, x21
    bl hl_gate_alone
    cbz x0, 40016f
40017: cbz x20, .Lhs_nm
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_dg_db_pfx
    add x9, x21, #HL_DIAG_ERR
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    mov x0, x19
    add x1, sp, #48
    bl SYM(recovery_refused)
    b .Lhs_nm
40016: mov x0, x21
    bl hl_emit_schema_diag_fault
    b .Lhs_nm
4002: cmp x0, #5
    b.eq 4004f
    cmp x0, #6
    b.ne 4006f
4004: sub x1, x0, #5                // 0 = schema error (DATABASE_ERROR), 1 = integrity error (INTERNAL_ERROR)
    mov x0, x21
    bl hl_emit_private_recovery_fail
    cmp x0, #1
    b.eq .Lhs_retry
    b .Lhs_nm
4006: cmp x0, #4
    b.ne 401f
    // audit_rc == 4: OpenRead failed on root page HL_OPENREAD_PAGE!
    ldr w9, [x19, #SU_HAS_JSONL]
    mov x1, #HOLD_TWO
    mov x10, #HOLD_THREE
    cmp w9, #0
    csel x1, x10, x1, ne
    mov x0, x19
    bl hl_touch_locks
    cbnz x0, .Lhs_nm
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_or_1
    ldr x0, [x21, #HL_OPENREAD_PAGE]
    bl SYM(out_u64)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    tbz x22, #1, 4008f
    // HCF_RO_FAST: emit warning + fallback to --no-db!
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl hl_said_first
    HL_PUT hl_warn_pfx
    HL_PUT hl_pr_db_pre
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_warn_ro_tail
    mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x21
    bl hl_seed_nodb_cache
    mov x0, #1
    b .Lhs_ret
4008: ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #48]
    bl SYM(error_database)
    mov x1, x20
    bl SYM(fault_keep)
    b .Lhs_nm
401: mov x20, x0                    // save audit_rc: 1 = refused (SCHEMA_MISMATCH), 2 = fatal CONFIG_ERROR

    // If RO fallback would return clamped updated_at (< created_at) via jsonl.S, only `show` (restored) and `query list/run` (rejects --no-db) proceed!
    tbz x22, #1, 405f
    ldr x9, [x21, #HL_JL_CLAMPED]
    cbz x9, 405f
    ldr x10, [x21, #HL_CMD_ID]
    cmp x10, #CMD_SHOW
    b.eq 405f
    cmp x10, #CMD_QUERY_LIST
    b.eq 405f
    cmp x10, #CMD_QUERY_RUN
    b.ne .Lhs_nm
405: // Acquire & release locks matching br: HOLD_TWO always, plus HOLD_JSONL if SU_HAS_JSONL == 1
    ldr w9, [x19, #SU_HAS_JSONL]
    mov x1, #HOLD_TWO
    mov x10, #HOLD_THREE
    cmp w9, #0
    csel x1, x10, x1, ne
    mov x0, x19
    bl hl_touch_locks
    cbnz x0, .Lhs_nm

    cmp x20, #2
    b.eq 45f

    // audit_rc == 1: build refusal context string
    mov x0, x21
    add x1, sp, #48
    bl hl_build_audit_refusal_ctx
    // If HCF_RO_FAST -> print warning to g_notice and fall back to --no-db!
    tbz x22, #1, 42f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl hl_said_first
    HL_PUT hl_warn_pfx
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_sm_mid
    ldr x0, [x21, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_warn_ro_tail
    mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x21
    bl hl_seed_nodb_cache
    mov x0, #1                      // fallback to --no-db!
    b .Lhs_ret

42: // Non-RO command -> emit SCHEMA_MISMATCH via fault_keep!
    ldp x0, x1, [sp, #48]
    ldr x2, [x21, #HL_EFF_VER]
    bl hl_emit_schema_mismatch_fault
    b .Lhs_nm

45: // audit_rc == 2: fatal CONFIG_ERROR (e.g. legacy issues.id must be nonempty text)
    tbz x22, #1, 46f
    // RO_FAST command -> warning + fallback to --no-db!
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl hl_said_first
    HL_PUT hl_warn_pfx
    HL_PUT hl_cfg_pre
    ldp x0, x1, [x21, #HL_AUDIT_ERR]
    bl SYM(out_bytes)
    HL_PUT hl_warn_ro_tail
    mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x21
    bl hl_seed_nodb_cache
    mov x0, #1
    b .Lhs_ret
46: ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [x21, #HL_AUDIT_ERR]
    bl SYM(error_config)
    mov x1, x20
    bl SYM(fault_keep)
    b .Lhs_nm

.Lhs_v19_dup:
    // Schema-19 DB with duplicate config keys on a write command -> silent JSONL rebuild (matching br open_storage)
    ldr x9, [x21, #HL_NO_DB]
    cbnz x9, .Lhs_ok
    bl SYM(elsewhere_gated)
    cbnz x0, .Lhs_ok                // the line leads to another tracker, and br never opens this one
    mov x0, x21
    bl hl_complete
    cmp x0, #1
    b.eq .Lhs_retry
    tbnz x0, #63, .Lhs_nm
    mov x0, x22
    bl hl_opens_to_write
    cbz x0, .Lhs_ok
    ldr x9, [x21, #HL_LOOSE_NS]
    cbnz x9, .Lhs_ok
    ldr x9, [x21, #HL_HAS_TORN_WAL]
    cbnz x9, .Lhs_ok
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbnz x9, .Lhs_ok
    ldr x9, [x21, #HL_HDR_VER]
    ldr x10, [x21, #HL_EFF_VER]
    cmp x9, x10
    b.ne .Lhs_ok
    ADDR x9, SYM(g_hurt_anew)
    ldr x10, [x9]
    and x10, x10, #1
    str x10, [x21, #HL_HURT]
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 106f
    cbnz x10, .Lhs_ok
106:
    mov x0, x21
    bl hl_v19_dup_cfg_rebuild_ok
    cmp x0, #2
    b.eq .Lhs_nm
    cmp x0, #3
    b.eq .Lhs_v19_gone
    cbz x0, .Lhs_hurt_seen
    bl SYM(setup_jsonl_outside)
    cbnz x0, .Lhs_nm
    mov x0, x21
    bl hl_rebuild_from_jsonl
    cbz x0, .Lhs_hurt_seen
    cmp x0, #1
    b.ne .Lhs_hurt_seen
    ldr x9, [sp, #64]
    add x9, x9, #1
    cmp x9, #HL_TRIES
    b.hs .Lhs_ok
    str x9, [sp, #64]
    ldr x20, [x21, #HL_EMIT_FAULT]
    b .Lhs_begin

.Lhs_v19_gone:
    bl SYM(setup_jsonl_outside)
    cbnz x0, .Lhs_nm
    mov x0, x19
    add x1, sp, #48
    bl SYM(jsonl_full_path)
    cbnz x0, .Lhs_nm
    bl hl_line_renames              // there it begins with an empty database
    cbnz x0, .Lhs_nm
    add x0, sp, #48
    add x1, sp, #72
    bl SYM(setup_gone_says)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #72]
    bl SYM(error_config)
    mov x1, x20
    bl SYM(fault_keep)
    b .Lhs_nm

.Lhs_hurt_seen:
    ldr x9, [x21, #HL_HURT]
    cbz x9, .Lhs_ok
    ADDR x0, SYM(g_hurt_anew)
    mov x9, #4
    str x9, [x0]
    mov x1, #8
    bl SYM(run_keep)
.Lhs_ok:
    mov x0, #0
    b .Lhs_ret
.Lhs_retry:
    ldr x9, [sp, #64]
    add x9, x9, #1
    str x9, [sp, #64]
    cmp x9, #HL_TRIES
    b.hs 5f
    ldr x20, [x21, #HL_EMIT_FAULT]
    b .Lhs_begin
.Lhs_nm:                            // without an error of its own: did somebody else change the database while it was read?
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 5f
    ldr x9, [sp, #64]
    add x9, x9, #1
    str x9, [sp, #64]
    cmp x9, #HL_TRIES
    b.hs 5f
    mov x0, #LOOK_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x0
    mov x0, x19
    bl SYM(store_look)
    add x0, x21, #HL_LOOK
    mov x1, x22
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    ldr x20, [x21, #HL_EMIT_FAULT]
    cbz x0, .Lhs_begin

5:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cmp x9, #0
    cset x10, eq
    ADDR x9, SYM(g_heal_left)
    str x10, [x9]
    mov x0, #NOT_MINE
.Lhs_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(heal_startup)

// int64_t heal_on_dir_fail(SETUP *su, int64_t emit_fault)
// Called by setup.S ONLY when s_check_dirs_ok fails while SU_HAS_DB != 0 && !F_NO_DB && emit_fault != 0.
// Handles:
//   1) Loose -fsqlite-ns-* sidecars on a non-19 DB -> exact sync_merge_pending_unknown + SCHEMA_MISMATCH!
//   2) Observational startup (sync --status) on a stale DB in a read-only dir -> warning + --no-db fallback!
// Returns: 1 for --no-db fallback, NOT_MINE otherwise (with CTX_FAULT set if handled as error).
FN(heal_on_dir_fail)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // su
    mov x20, x1                     // emit_fault
    cbz x20, 9f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 9f

    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x19, [x21, #HL_SU]
    str x20, [x21, #HL_EMIT_FAULT]
    bl SYM(setup_no_db)
    str x0, [x21, #HL_NO_DB]
    mov x0, x21
    bl hl_classify_cmd
    ldr x9, [x21, #HL_CF]
    tbnz x9, #0, 9f                 // HCF_IGNORED
    tbz x9, #4, 9f                  // !HCF_STORAGE_CMD

    mov x0, x21
    bl hl_open_any_db
    cmp x0, #HP_NO_UPGRADE
    b.eq 1f
    cmp x0, #HP_STALE
    b.eq 2f
    b 9f

1:  // Loose ns sidecars on non-19 DB! Only handle if HL_LOOSE_NS != 0 and WAL is indexed!
    ldr x9, [x21, #HL_LOOSE_NS]
    cbz x9, 9f
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbnz x9, 9f
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs 11f
    add x0, x21, #HL_DB
    bl hl_validate_old_schema
    cbnz x0, 9f
11: mov x0, x19
    mov x1, #HOLD_TWO
    bl hl_touch_locks
    cbnz x0, 9f
    mov x0, x21
    bl hl_repair_loose_ns
    ldr x9, [x21, #HL_CF]
    tbz x9, #1, 12f                 // HCF_RO_FAST
    mov x0, x21
    bl hl_emit_pm_unknown_notice
12: ADDR x0, hl_no_upg_ctx
    mov x1, #hl_no_upg_ctx_len
    ldr x2, [x21, #HL_EFF_VER]
    bl hl_emit_schema_mismatch_fault
    b 9f

2:  // Observational startup (sync --status) on stale DB even if dir/locks failed s_check_dirs_ok!
    ldr x9, [x21, #HL_CF]
    tbz x9, #2, 9f                  // HCF_OBSERVATIONAL
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbnz x9, 9f
    add x0, x21, #HL_DB
    bl hl_validate_old_schema
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    HL_PUT hl_obs_1
    ldr x0, [x21, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_obs_2
    ldr x0, [x21, #HL_EFF_VER]
    bl SYM(out_u64)
    HL_PUT hl_obs_3
    mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, x21
    bl hl_seed_nodb_cache
    mov x0, #1
    b 10f

9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(heal_on_dir_fail)

// int64_t heal_observed(SETUP *su, uint32_t *found) -> 0: the database has the older schema *found and opens; NOT_MINE. For a command that never upgrades it. Takes no
// lock. Where it doesn't open, br's words are kept, if they are known
FN(heal_observed)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x19
    add x1, x21, #HL_LOOK
    bl SYM(store_look)
    str x19, [x21, #HL_SU]
    mov x0, x21
    bl hl_classify_cmd
    mov x0, x21
    bl hl_open_any_db
    cmp x0, #HP_STALE
    b.ne 9f
    mov x9, #1
    str x9, [x21, #HL_EMIT_FAULT]
    mov x9, #2                      // HCF_RO_FAST
    str x9, [x21, #HL_CF]
    mov x0, x21
    bl hl_observable
    cbnz x0, 9f
    add x0, x21, #HL_DB
    bl hl_validate_old_schema
    cbnz x0, 9f
    ldr x9, [x21, #HL_EFF_VER]
    str w9, [x20]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(heal_observed)

// int64_t heal_engine_says(SETUP *su, STR *said) -> 1: the engine can't look into the database before somebody makes the index of its WAL anew; 2: it can't open such a
// schema, and `said` is why; 0: neither, as far as it is known. For who opens the database itself, of whatever schema, and only looks
FN(heal_engine_says)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x19, [x21, #HL_SU]
    mov x9, #1                      // an index that doesn't fit counts as none
    str x9, [x21, #HL_NO_DB]
    mov x0, x21
    bl hl_open_any_db
    cmp x0, #HP_UNHANDLED
    b.eq 8f
    ldr x9, [x21, #HL_WAL_UNINDEXED]
    cbnz x9, 1f
    add x0, x21, #HL_DB
    mov x1, x20
    bl hl_validate_old_schema_diag
    cmp x0, #1
    b.ne 8f
    mov x0, #2
    b 9f
1:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(heal_engine_says)

// hl_any_master_cb(x0=DB_ROW*, x1=DB *db) -> 0 ok, NOT_MINE corrupt
// Populates DB_ROOT_* table rootpages for any schema version (used by heal_open_any_schema).
RODATA
TEXT_LIT hl_t_metadata,    "metadata"
TEXT_LIT hl_t_config,      "config"
TEXT_LIT hl_t_blocked,     "blocked_issues_cache"
TEXT_LIT hl_t_sequence,    "sqlite_sequence"
TEXT_LIT hl_t_close_meta,  "close_metadata"
TEXT_LIT hl_t_events,      "events"
TEXT_LIT hl_t_child_cnt,   "child_counters"
RELRO
.p2align 3
hl_any_tbl_map:
    .quad hl_t_issues,     hl_t_issues_len,     DB_ROOT_ISSUES
    .quad hl_t_labels,     hl_t_labels_len,     DB_ROOT_LABELS
    .quad hl_t_deps,       hl_t_deps_len,       DB_ROOT_DEPS
    .quad hl_t_comments,   hl_t_comments_len,   DB_ROOT_COMMENTS
    .quad hl_t_metadata,   hl_t_metadata_len,   DB_ROOT_METADATA
    .quad hl_t_dirty,      hl_t_dirty_len,      DB_ROOT_DIRTY
    .quad hl_t_config,     hl_t_config_len,     DB_ROOT_CONFIG
    .quad hl_t_blocked,    hl_t_blocked_len,    DB_ROOT_BLOCKED
    .quad hl_t_sequence,   hl_t_sequence_len,   DB_ROOT_SEQUENCE
    .quad hl_t_close_meta, hl_t_close_meta_len, DB_ROOT_CLOSE_META
    .quad hl_t_events,     hl_t_events_len,     DB_ROOT_EVENTS
    .quad hl_t_child_cnt,  hl_t_child_cnt_len,  DB_ROOT_CHILD_COUNTERS
    .quad 0, 0, 0
TEXT

.p2align 2
hl_any_master_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167]: DB_VAL[5]
    mov x19, x0
    mov x20, x1                     // DB *db
    add x0, sp, #48
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq
    cbz x0, 8f
    ldr x21, [sp, #(48 + 3 * DV_SIZE + DV_INT)]     // rootpage
    cmp x21, #2
    b.lt 8f
    ldr x9, [x20, #DB_PAGE_COUNT]
    cmp x21, x9
    b.hi 9f
    ADDR x0, hl_any_tbl_map
    ldp x1, x2, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl hl_match_str_col
    tbnz x0, #63, 8f
    str w21, [x20, x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// int64_t heal_open_any_schema(const char *path, DB *out)
// Read-only opener accepting any SQLite schema version (0..18, 19, 20+) without upgrading.
// Contract:
//   - If schema == 19: delegates to db_open(path, out) (full v19 validation & g_pending support).
//   - If schema != 19: opens main DB + WAL (indexed SHM or unindexed recovery scan), refuses loose
//     namespace sidecars / non-empty journal / torn WAL / corrupt sqlite_master (db_old_schema for <19),
//     populates DB_MAIN/WAL/SHM/WAL_TABLE/PAGE_SIZE/USABLE/PAGE_COUNT/MAIN_PAGES/USER_VERSION/SCHEMA_COOKIE
//     and all known table DB_ROOT_* fields (0 if absent), ready for db_page / tree_walk / record_decode.
//   - Returns 0 on success, NOT_MINE on error or unreadable database. Never writes, creates, or locks.
FN(heal_open_any_schema)
    sub sp, sp, #(80 + SU_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: 16-byte magic probe
    // [sp, #80..]:   SU_SIZE
    // [sp, #80+SU_SIZE..]: STAT_STRUCT
    mov x19, x0                     // path
    mov x20, x1                     // DB *out
    cbz x19, 9f
    cbz x20, 9f

    // Pre-check regular file >= 100 bytes with SQLite magic BEFORE calling db_open (prevents wal_take faults/locks on foreign/empty files!)
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x21, x0
    add x1, sp, #(80 + SU_SIZE)
    bl SYM(sys_fstat)
    cbnz x0, 88f
    add x9, sp, #(80 + SU_SIZE)
    HL_LOAD_MODE w10, x9
    and w10, w10, #HL_S_IFMT
    cmp w10, #HL_S_IFREG
    b.ne 88f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #100
    b.lo 88f
    mov x0, x21
    add x1, sp, #48
    mov x2, #16
    bl SYM(sys_read)
    cmp x0, #16
    b.ne 88f
    mov x0, x21
    bl SYM(sys_close)
    add x0, sp, #48
    ADDR x1, hl_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 9f
    b 0f
88: mov x0, x21
    bl SYM(sys_close)
    b 9f
BSS_SYM(g_heal_warned, 8, 3)        // 1: heal_startup has warned of this database, and the command goes on: it takes no write lock for it
BSS_SYM(g_heal_mute, 8, 3)          // 1: br's engine finds a fault in the schema of the database that heal_open_any_schema was asked for, and answers nothing
TEXT

0:  // Fast path: try db_open first (handles schema 19 + g_pending identically!)
    mov x0, x19
    mov x1, x20
    bl SYM(db_open)
    cbz x0, 8f

    // Build minimal SETUP & HL_CTX in arena/stack for hl_open_any_db
    add x0, sp, #80
    mov x1, #SU_SIZE
    bl hl_memzero
    mov x0, x19
    bl hl_c_len
    cbz x0, 9f
    stp x19, x0, [sp, #(80 + SU_DB)]
    mov w9, #1
    str w9, [sp, #(80 + SU_HAS_DB)]

    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    add x9, sp, #80
    str x9, [x21, #HL_SU]
    mov x0, x21
    bl hl_open_any_db
    tbnz x0, #63, 9f                // HP_UNHANDLED
    // Refuse loose namespace sidecars, torn WAL, or 0-byte DB (DB_MAIN len == 0)
    ldr x9, [x21, #HL_LOOSE_NS]
    cbnz x9, 9f
    ldr x9, [x21, #HL_HAS_TORN_WAL]
    cbnz x9, 9f
    ldr x9, [x21, #(HL_DB + DB_MAIN + 8)]
    cbz x9, 9f
    // For schema < 19 verify sqlite_master with hl_validate_old_schema
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs 1f
    add x0, x21, #HL_DB
    bl hl_validate_old_schema
    cbz x0, 1f
    add x0, x21, #HL_DB
    add x1, x21, #HL_DIAG_ERR
    bl hl_validate_old_schema_diag
    cmp x0, #1
    b.ne 9f
    ADDR x9, SYM(g_heal_mute)
    str x0, [x9]
    b 9f
1:  // Walk sqlite_master to fill DB_ROOT_* table rootpages
    add x0, x21, #HL_DB
    mov w1, #1
    ADDR x2, hl_any_master_cb
    add x3, x21, #HL_DB
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Copy DB (256 bytes) into *out
    mov x0, x20
    add x1, x21, #HL_DB
    mov x2, #DB_SIZE
    bl hl_memcpy
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + SU_SIZE + STAT_STRUCT)
    ret
END(heal_open_any_schema)

// uint64_t heal_mute(SETUP *su): 1 if its database has an older schema, and the engine finds a fault in it, so that every question to it fails
FN(heal_mute)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, SYM(g_heal_mute)
    str xzr, [x20]
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 1f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    bl SYM(heal_open_any_schema)
1:  ldr x0, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(heal_mute)

// ============================================================================
// SECTION 8: Doctor Migrate-Schema Heal Exports (heal_doctor_audit & heal_doctor_rebuild)
// Matches the exact interface requested on fta-fyk.2.5.
// ============================================================================

RODATA
hl_s_view:          .ascii "view"
.equ hl_s_view_len, 4
hl_s_exph_idx:      .ascii "sqlite_autoindex_export_hashes_1"
.equ hl_s_exph_idx_len, 32
hl_s_mk_chash:      .ascii "jsonl_content_hash"
.equ hl_s_mk_chash_len, 18
hl_s_mk_fast:       .ascii "jsonl_fast_witness"
.equ hl_s_mk_fast_len, 18
hl_s_mk_rhash:      .ascii "jsonl_row_hashes"
.equ hl_s_mk_rhash_len, 16
TEXT

// HEAL_INFO offsets (256 bytes)
#define HI_CTX              0
#define HI_HDR_VER          8
#define HI_EFF_VER          16
#define HI_PROBE_RC         24
#define HI_AUDIT_RC         32
#define HI_DB_ISS_CNT       40
#define HI_JL_ISS_CNT       48
#define HI_ORPH_LBL         56
#define HI_ORPH_DEP         64
#define HI_ORPH_CMT         72
#define HI_V13_18_REF       80
#define HI_REF_TBL          88
#define HI_UNPROVABLE       104
#define HI_AUDIT_ERR        120
#define HI_MAL_IDX          136
#define HI_MAL_TBL          152
#define HI_DB_ONLY_P        168
#define HI_DB_ONLY_N        176
#define HI_ISS_P            184
#define HI_ISS_N            192
#define HI_JSONL_RAW        200
#define HI_HAS_JSONL        216
#define HI_LOOSE_NS         224
#define HI_SIZE             256

// hl_orph_scan_cb(x0=DB_ROW*, x1=ctx { HVEC tbls (0..23), HVEC idxs (24..47) }) -> 0
// Each idxs entry is 32 bytes: STR idx_name (0), STR tbl_name (16).
.p2align 2
hl_orph_scan_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]: DB_VAL[5]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f

    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_table
    mov x3, #hl_t_table_len
    bl hl_str_eq
    cbnz x0, 1f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_view
    mov x3, #hl_s_view_len
    bl hl_str_eq
    cbz x0, 2f
1:  // table or view: push name STR into ctx->tbls (offset 0)
    mov x0, x20
    mov x1, #16
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
    b 8f
2:  ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_t_index
    mov x3, #hl_t_index_len
    bl hl_str_eq
    cbz x0, 8f
    add x0, x20, #24
    mov x1, #32
    bl hl_vec_push
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #0]
    ldp x9, x10, [sp, #(32 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #16]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// hl_find_orphan_index(x0=DB *db, x1=STR *idx_out, x2=STR *tbl_out) -> 1 if found, 0 else
.p2align 2
hl_find_orphan_index:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111]: ctx (48B: HVEC tbls + HVEC idxs)
    mov x19, x1                     // idx_out
    mov x20, x2                     // tbl_out
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    mov w1, #1
    ADDR x2, hl_orph_scan_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldp x21, x22, [sp, #(64 + 24 + HV_P)]   // idxs ptr, n
    mov x23, #0
1:  cmp x23, x22
    b.hs 9f
    add x24, x21, x23, lsl #5       // entry { idx_name(0), tbl_name(16) }
    ldp x11, x12, [sp, #(64 + HV_P)]        // tbls ptr, n
    mov x13, #0
2:  cmp x13, x12
    b.hs 3f                         // not found -> orphan index!
    stp x11, x12, [sp, #-16]!
    stp x13, xzr, [sp, #-16]!
    add x9, x11, x13, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x24, #16]
    bl hl_str_eq_ci
    ldp x13, xzr, [sp], #16
    ldp x11, x12, [sp], #16
    cbnz x0, 4f
    add x13, x13, #1
    b 2b
3:  ldp x9, x10, [x24, #0]
    stp x9, x10, [x19]
    ldp x9, x10, [x24, #16]
    stp x9, x10, [x20]
    mov x0, #1
    b 10f
4:  add x23, x23, #1
    b 1b
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// int64_t heal_doctor_audit(SETUP *su, void *info_out) -> 0 ok, NOT_MINE on unreadable/unhandled DB
FN(heal_doctor_audit)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // su
    mov x20, x1                     // info_out (256B)

    mov x0, x20
    mov x1, #HI_SIZE
    bl hl_memzero

    mov x0, #HL_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // hl
    str x21, [x20, #HI_CTX]
    str x19, [x21, #HL_SU]
    mov x9, #1
    str x9, [x21, #HL_MIG_WOULD_RUN]

    mov x0, x19
    add x1, x21, #HL_LOOK
    bl SYM(store_look)

    mov x0, x21
    bl hl_open_any_db
    mov x22, x0                     // probe_rc
    str x22, [x20, #HI_PROBE_RC]
    ldr x9, [x21, #HL_HDR_VER]
    str x9, [x20, #HI_HDR_VER]
    ldr x9, [x21, #HL_EFF_VER]
    str x9, [x20, #HI_EFF_VER]
    ldr x9, [x21, #HL_LOOSE_NS]
    str x9, [x20, #HI_LOOSE_NS]
    ldr w9, [x19, #SU_HAS_JSONL]
    str x9, [x20, #HI_HAS_JSONL]

    cmn x22, #1
    b.eq .Lhda_nm

    // If hdr_ver >= 19 or eff_ver >= 19 -> no stale audit needed
    ldr x9, [x21, #HL_HDR_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs .Lhda_ok
    ldr x9, [x21, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs .Lhda_ok

    // Validate old schema first so we can report orphan-index malformed detail!
    add x0, x21, #HL_DB
    bl hl_validate_old_schema
    cbz x0, 10f
    add x0, x21, #HL_DB
    add x1, x20, #HI_MAL_IDX        // 4: the whole text of what br says
    bl hl_validate_old_schema_diag
    mov x9, #4
    cmp x0, #1
    b.eq .Lhda_mal
    add x0, x21, #HL_DB
    add x1, x20, #HI_MAL_IDX
    add x2, x20, #HI_MAL_TBL
    bl hl_find_orphan_index
    cbz x0, .Lhda_nm
    mov x9, #3                      // malformed_schema
.Lhda_mal:
    str x9, [x20, #HI_AUDIT_RC]
    b .Lhda_ok

10: // Run full stale audit (HL_MIG_WOULD_RUN == 1 so v13..18 is NOT short-circuited!)
    mov x0, x21
    bl hl_audit_stale
    str x0, [x20, #HI_AUDIT_RC]
    tbnz x0, #63, .Lhda_nm

    // Populate v13_18_refused
    ldr w9, [x21, #HL_RT_ISSUES]
    cbnz w9, 11f
    mov x9, #1
    str x9, [x20, #HI_V13_18_REF]
    ADDR x9, hl_t_issues
    mov x10, #hl_t_issues_len
    stp x9, x10, [x20, #HI_REF_TBL]
    b 15f
11: ldr w9, [x21, #HL_RT_DIRTY]
    cbnz w9, 12f
    mov x9, #1
    str x9, [x20, #HI_V13_18_REF]
    ADDR x9, hl_t_dirty
    mov x10, #hl_t_dirty_len
    stp x9, x10, [x20, #HI_REF_TBL]
    b 15f
12: ldr w9, [x21, #HL_RT_EXPORT_H]
    cbnz w9, 13f
    mov x9, #1
    str x9, [x20, #HI_V13_18_REF]
    ADDR x9, hl_t_exph
    mov x10, #hl_t_exph_len
    stp x9, x10, [x20, #HI_REF_TBL]
    b 15f
13: ldr x9, [x21, #HL_DEP_OLD_PK]
    cbz x9, 14f
    ldr x9, [x21, #HL_DEP_IDX_CNT]
    cmp x9, #6
    b.eq 15f                        // eligible (0)
14: mov x9, #2
    str x9, [x20, #HI_V13_18_REF]

15: // Copy audit counts, strings, vectors into info_out
    ldr x9, [x21, #HL_DB_ISS_CNT]
    str x9, [x20, #HI_DB_ISS_CNT]
    ldr x9, [x21, #HL_JL_ISS_CNT]
    str x9, [x20, #HI_JL_ISS_CNT]
    ldr x9, [x21, #HL_ORPH_LABELS]
    str x9, [x20, #HI_ORPH_LBL]
    ldr x9, [x21, #HL_ORPH_DEPS]
    str x9, [x20, #HI_ORPH_DEP]
    ldr x9, [x21, #HL_ORPH_CMTS]
    str x9, [x20, #HI_ORPH_CMT]
    ldp x9, x10, [x21, #HL_UNPROVABLE]
    stp x9, x10, [x20, #HI_UNPROVABLE]
    ldp x9, x10, [x21, #HL_AUDIT_ERR]
    stp x9, x10, [x20, #HI_AUDIT_ERR]
    ldp x9, x10, [x21, #(HL_DB_ONLY_VEC + HV_P)]
    stp x9, x10, [x20, #HI_DB_ONLY_P]
    ldp x9, x10, [x21, #(HL_ISS_VEC + HV_P)]
    stp x9, x10, [x20, #HI_ISS_P]
    ldp x9, x10, [x21, #HL_JSONL_RAW]
    stp x9, x10, [x20, #HI_JSONL_RAW]

.Lhda_ok:
    mov x0, #0
    b .Lhda_ret
.Lhda_nm:
    mov x9, #-1
    str x9, [x20, #HI_AUDIT_RC]
    mov x0, #NOT_MINE
.Lhda_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(heal_doctor_audit)

// Helpers for heal_doctor_rebuild when n_dirty > 0:
// hl_exph_roots_cb(x0=DB_ROW*, x1=uint32_t out[2] { tbl_root, idx_root }) -> 0
.p2align 2
hl_exph_roots_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(5 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #5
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
    ADDR x2, hl_t_exph
    mov x3, #hl_t_exph_len
    bl hl_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #0]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_exph_idx
    mov x3, #hl_s_exph_idx_len
    bl hl_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #4]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// hl_copy_meta_cb(x0=DB_ROW*, x1=ctx { PAGER *dst_p (0), DB *dst_db (8) }) -> 0 or NOT_MINE
.p2align 2
hl_copy_meta_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2]
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #(2 * DV_SIZE)
    bl hl_memzero
    mov x0, x19
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_mk_chash
    mov x3, #hl_s_mk_chash_len
    bl hl_str_eq
    cbnz x0, 1f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_mk_fast
    mov x3, #hl_s_mk_fast_len
    bl hl_str_eq
    cbnz x0, 1f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, hl_s_mk_rhash
    mov x3, #hl_s_mk_rhash_len
    bl hl_str_eq
    cbz x0, 8f
1:  ldr x0, [x20, #0]               // dst_pager
    ldr x1, [x20, #8]               // dst_db
    ldp x2, x3, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ldp x4, x5, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    bl SYM(newdb_set_metadata)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// hl_collect_exph_cb(x0=DB_ROW*, x1=HVEC *out of 40B { rowid(0), STR rec(8), STR id(24) }) -> 0
.p2align 2
hl_collect_exph_cb:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56..79]: DB_VAL[1]
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #56
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(56 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    // Copy payload and id to arena so pager mutations never alias them
    ldr x21, [x19, #DR_LEN]
    mov x0, x21
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x19, #DR_PTR]
    mov x2, x21
    bl hl_memcpy
    mov x0, x20
    mov x1, #40
    bl hl_vec_push
    mov x23, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x23, #0]
    stp x22, x21, [x23, #8]
    ldp x21, x22, [sp, #(56 + DV_PTR)]
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x23, #24]
    mov x1, x21
    mov x2, x22
    bl hl_memcpy
8:  mov x0, #0
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// int64_t heal_doctor_rebuild(void *hl_ctx, const STR *combined_jsonl_or_0,
//                             const STR *dirty_ids, uint64_t n_dirty, const DATE *now_or_0)
// -> 0 ok, 1 retry (tracker changed before locks), NOT_MINE on error.
FN(heal_file_builds)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: DATE now  [sp, #48]: STR prefix  [sp, #64]: PAGER *
    mov x19, x0
    ldr x20, [x19, #HL_SU]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    stp x10, x11, [sp, #32]
    cbnz x10, 1f
    add x0, sp, #32
    bl SYM(sys_clock)
1:  add x0, x20, #SU_PREFIX
    ldr x1, [x20, #SU_DIR]
    add x2, x19, #HL_JSONL_RAW
    add x3, sp, #48
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, 8f
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x5, x0
    ldr x4, [sp, #64]
    add x0, x19, #HL_JSONL_RAW
    add x1, sp, #32
    add x2, sp, #48
    add x3, x20, #SU_JSONL
    mov x6, #0
    bl SYM(import_build_fresh)
    cbz x0, 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(heal_file_builds)

FN(heal_doctor_rebuild)
    sub sp, sp, #(480 + H_SIZE + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:   DATE now (16B)
    // [sp, #112..127]:  STR pfx (16B)
    // [sp, #128..143]:  STR now_rfc (16B)
    // [sp, #144..159]:  STR tmp_rec (16B)
    // [sp, #160..207]:  DB_VAL[2] (48B)
    // [sp, #208..215]:  u32 new_eh[2]
    // [sp, #216..223]:  u32 tmp_eh[2]
    // [sp, #224..239]:  copy_meta_ctx { pager, db }
    // [sp, #240..263]:  HVEC old_eh (24B)
    // [sp, #264..287]:  HVEC src_eh (24B)
    // [sp, #288..303]:  STR cur_jl (16B)
    // [sp, #304..319]:  saved combined_jsonl_or_0, dirty_ids
    // [sp, #320..335]:  saved n_dirty, now_or_0
    // [sp, #480..480+H_SIZE-1]: HOLD
    // [sp, #480+H_SIZE..]: DB view_buf (DB_SIZE)
    mov x19, x0                     // hl
    stp x1, x2, [sp, #304]          // combined_or_0, dirty_ids
    stp x3, x4, [sp, #320]          // n_dirty, now_or_0
    str x5, [sp, #336]              // issues
    ldr x20, [x19, #HL_SU]          // su

    // 1. Preconditions: issues.jsonl exists, hdr_ver < 19, eff_ver < 19, no loose ns sidecars
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, .Lhdr_nm
    ldr x9, [x19, #HL_HDR_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs .Lhdr_nm
    ldr x9, [x19, #HL_EFF_VER]
    cmp x9, #HL_SCHEMA_VER
    b.hs .Lhdr_nm
    ldr x9, [x19, #HL_LOOSE_NS]
    cbnz x9, .Lhdr_nm

    // 2. Resolve effective clock into [sp, #96]
    ldr x9, [sp, #328]              // now_or_0
    cbz x9, 1f
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #96]
    b 3f
1:  ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 2f
    add x0, sp, #96
    bl SYM(sys_clock)
    b 3f
2:  str x10, [sp, #96]
    str w11, [sp, #104]
    str wzr, [sp, #108]

3:  // 3. Bootstrap prefix from orig_jsonl
    add x0, x20, #SU_PREFIX
    ldr x1, [x20, #SU_DIR]
    add x2, x19, #HL_JSONL_RAW
    add x3, sp, #112
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lhdr_nm

    // 4. Build fresh schema-19 DB from combined_jsonl (or orig_jsonl) in memory BEFORE locking!
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // new_db
    ldr x0, [sp, #304]              // combined_or_0
    add x9, x19, #HL_JSONL_RAW
    cmp x0, #0
    csel x0, x9, x0, eq
    add x1, sp, #96                 // &now
    add x2, sp, #112                // &pfx
    add x3, x20, #SU_JSONL
    mov x4, x21
    mov x5, x22
    mov x6, #0
    bl SYM(import_build_fresh)
    cbnz x0, .Lhdr_nm

    // 5. If n_dirty > 0: that was a test. Of orig_jsonl alone, then, with the issues on top, and dirty_issues (+ its 2 indexes)
    ldr x9, [sp, #320]              // n_dirty
    cbz x9, 40f

    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // tmp_pager
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // tmp_db
    add x0, x19, #HL_JSONL_RAW
    add x1, sp, #96
    add x2, sp, #112
    add x3, x20, #SU_JSONL
    mov x4, x23
    mov x5, x24
    mov x6, #0
    bl SYM(import_build_fresh)
    cbnz x0, .Lhdr_nm

    mov x21, x23
    mov x22, x24
    mov x0, x21
    mov x1, x22
    add x2, sp, #96
    ldr x3, [sp, #336]
    ldr x4, [sp, #320]
    bl SYM(import_carry)
    cbnz x0, .Lhdr_nm

25: // 5b. Insert dirty_ids[0..n_dirty) into dirty_issues + its 2 indexes!
    add x0, sp, #96                 // &now
    add x1, sp, #128                // &now_rfc (+00:00)
    bl SYM(date_format_chrono)
    ldr x25, [sp, #312]             // dirty_ids
    ldr x26, [sp, #320]             // n_dirty
    mov x27, #0
26: cmp x27, x26
    b.hs 40f
    add x28, x27, #1                // rowid = i + 1
    // Table record: [TEXT id, TEXT now_rfc]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(160 + 0*DV_SIZE + DV_TYPE)]
    add x11, x25, x27, lsl #4
    ldp x9, x10, [x11]
    stp x9, x10, [sp, #(160 + 0*DV_SIZE + DV_PTR)]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(160 + 1*DV_SIZE + DV_TYPE)]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #(160 + 1*DV_SIZE + DV_PTR)]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x21
    ldr w1, [x22, #DB_ROOT_DIRTY]
    mov x2, x28
    add x3, sp, #144
    bl SYM(table_put)
    cbnz x0, .Lhdr_nm
    // Index 1: sqlite_autoindex_dirty_issues_1 [TEXT id, INT rowid]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(160 + 1*DV_SIZE + DV_TYPE)]
    str x28, [sp, #(160 + 1*DV_SIZE + DV_INT)]
    str xzr, [sp, #(160 + 1*DV_SIZE + DV_LEN)]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x21
    ldr w1, [x22, #DB_ROOT_IDX_DIRTY_AUTO]
    add x2, sp, #144
    bl SYM(index_put)
    cbnz x0, .Lhdr_nm
    // Index 2: idx_dirty_issues_marked_at [TEXT now_rfc, INT rowid]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(160 + 0*DV_SIZE + DV_TYPE)]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #(160 + 0*DV_SIZE + DV_PTR)]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x21
    ldr w1, [x22, #DB_ROOT_IDX_DIRTY_MARKED]
    add x2, sp, #144
    bl SYM(index_put)
    cbnz x0, .Lhdr_nm
    add x27, x27, #1
    b 26b

40: // 6. Acquire HOLD_ALL_WRITE
    add x23, sp, #480               // &hold
    mov x0, x20
    mov x1, #HOLD_ALL_WRITE
    mov x2, x23
    bl SYM(hold_take)
    cbnz x0, .Lhdr_nm

    // 7. Re-verify under locks that store_look and issues.jsonl are unchanged since audit!
    mov x0, #LOOK_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x0
    mov x0, x20
    bl SYM(store_look)
    add x0, x19, #HL_LOOK
    mov x1, x25
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    cbz x0, .Lhdr_again
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #288
    bl SYM(file_map)
    cbnz x0, .Lhdr_again
    ldp x0, x2, [sp, #288]
    ldp x1, x9, [x19, #HL_JSONL_RAW]
    cmp x2, x9
    b.ne .Lhdr_again
    bl SYM(k_equal)
    cbz x0, .Lhdr_again

    // 8. Commit atomically with KEEP_REBUILT (moves old family to .br_recovery/*.bak, atomic rename!)
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_REBUILT
    stp x10, xzr, [x9]
    mov x0, x21
    mov x1, x20
    mov x2, x23
    bl SYM(pager_commit)
    mov x24, x0
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]

    mov x0, x23
    bl SYM(hold_drop)
    cbnz x24, .Lhdr_nm

    // 9. Clear stale caches (do NOT touch g_notice!)
    str xzr, [x20, #SU_CACHE]
    str xzr, [x20, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    mov x0, #0
    b .Lhdr_ret

.Lhdr_again:
    mov x0, x23
    bl SYM(hold_drop)
    mov x0, #1
    b .Lhdr_ret
.Lhdr_nm:
    mov x0, #NOT_MINE
.Lhdr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(480 + H_SIZE + DB_SIZE)
    ret
END(heal_doctor_rebuild)

// hl_pm_meta_cb(x0=ROW*, x1=ctx { u64 v1_cnt, u64 v2_cnt, STR v1_val, STR v2_val }):
// Scans metadata table rows for sync_merge_pending_v1 / sync_merge_pending_v2.
.p2align 2
hl_pm_meta_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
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
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, hl_mk_pm_v1
    mov x3, #hl_mk_pm_v1_len
    bl hl_str_eq
    cbz x0, 1f
    ldr x9, [x19, #0]
    cbnz x9, 10f
    ldr x10, [sp, #80]
    cmp x10, #2
    b.lo 10f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 10f
    ldp x10, x11, [sp, #(32 + DV_SIZE + DV_PTR)]
    stp x10, x11, [x19, #16]
10: add x9, x9, #1
    str x9, [x19, #0]
    b 8f
1:  ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, hl_mk_pm_v2
    mov x3, #hl_mk_pm_v2_len
    bl hl_str_eq
    cbz x0, 8f
    ldr x9, [x19, #8]
    cbnz x9, 20f
    ldr x10, [sp, #80]
    cmp x10, #2
    b.lo 20f
    ldr x10, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 20f
    ldp x10, x11, [sp, #(32 + DV_SIZE + DV_PTR)]
    stp x10, x11, [x19, #32]
20: add x9, x9, #1
    str x9, [x19, #8]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t heal_emit_pending_merge_ro(const DB *db)
// Returns: 0 = no pending sync-merge key, 1 = pending key classified & warning put in g_notice, NOT_MINE = unhandled
FN(heal_emit_pending_merge_ro)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111]:  ctx { v1_cnt(8), v2_cnt(8), v1_val(16), v2_val(16) } (48B)
    // [sp, #112..127]: STR cond
    // [sp, #128..143]: STR key
    // [sp, #144..159]: STR diag
    // [sp, #160..175]: STR trim
    mov x19, x0                     // db
    ldr w1, [x19, #DB_ROOT_METADATA]
    cbz w1, .Lpmr_none
    bl SYM(hurt_key_seen)
    cbnz x0, .Lpmr_nm
    add x0, sp, #64
    mov x1, #48
    bl hl_memzero
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, hl_pm_meta_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, .Lpmr_nm

    ldp x21, x22, [sp, #64]         // v1_cnt, v2_cnt
    orr x9, x21, x22
    cbz x9, .Lpmr_none
    ADDR x9, SYM(mg_ro_pend_warned) // merge_warn_pending_ro says the same, and br says it once
    ldr x9, [x9]
    cbnz x9, .Lpmr_said

    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]

    cbz x21, .Lpmr_v2
    cbz x22, .Lpmr_v1
    // Both v1 & v2
    ADDR x9, hl_pm_c_malf
    mov x10, #hl_pm_c_malf_len
    stp x9, x10, [sp, #112]
    ADDR x9, hl_pm_k_both
    mov x10, #hl_pm_k_both_len
    stp x9, x10, [sp, #128]
    HL_PUT hl_pm_d_both1
    mov x0, x21
    bl SYM(out_u64)
    HL_PUT hl_pm_d_both2
    mov x0, x22
    bl SYM(out_u64)
    HL_PUT hl_pm_d_both3
    mov x0, x24
    add x1, sp, #144
    bl SYM(out_taken)
    b .Lpmr_emit

.Lpmr_v1:
    ADDR x9, hl_mk_pm_v1
    mov x10, #hl_mk_pm_v1_len
    stp x9, x10, [sp, #128]
    cmp x21, #1
    b.ls 1f
    ADDR x9, hl_pm_c_malf
    mov x10, #hl_pm_c_malf_len
    stp x9, x10, [sp, #112]
    HL_PUT hl_pm_d_dupl1
    mov x0, x21
    bl SYM(out_u64)
    HL_PUT hl_pm_d_dupl2
    mov x0, x24
    add x1, sp, #144
    bl SYM(out_taken)
    b .Lpmr_emit
1:  ldp x0, x1, [sp, #80]           // v1_val
    cbz x0, 11f
    add x2, sp, #160
    bl hl_trim_ascii
    ldr x9, [sp, #168]
    cbnz x9, 12f
11: ADDR x9, hl_pm_c_malf
    mov x10, #hl_pm_c_malf_len
    stp x9, x10, [sp, #112]
    ADDR x9, hl_pm_d_empl
    mov x10, #hl_pm_d_empl_len
    stp x9, x10, [sp, #144]
    b .Lpmr_emit
12: ADDR x9, hl_pm_c_leg
    mov x10, #hl_pm_c_leg_len
    stp x9, x10, [sp, #112]
    ADDR x9, hl_pm_d_leg
    mov x10, #hl_pm_d_leg_len
    stp x9, x10, [sp, #144]
    b .Lpmr_emit

.Lpmr_v2:
    ADDR x9, hl_mk_pm_v2
    mov x10, #hl_mk_pm_v2_len
    stp x9, x10, [sp, #128]
    ADDR x9, hl_pm_c_malf
    mov x10, #hl_pm_c_malf_len
    stp x9, x10, [sp, #112]
    cmp x22, #1
    b.ls 2f
    HL_PUT hl_pm_d_dupl1
    mov x0, x22
    bl SYM(out_u64)
    HL_PUT hl_pm_d_dupc2
    mov x0, x24
    add x1, sp, #144
    bl SYM(out_taken)
    b .Lpmr_emit
2:  ldp x0, x1, [sp, #96]           // v2_val
    cbz x0, 21f
    add x2, sp, #160
    bl hl_trim_ascii
    ldp x0, x1, [sp, #160]
    cbnz x1, 22f
21: ADDR x9, hl_pm_d_empc
    mov x10, #hl_pm_d_empc_len
    stp x9, x10, [sp, #144]
    b .Lpmr_emit
22: ADDR x2, hl_pm_s_obj
    mov x3, #hl_pm_s_obj_len
    bl hl_str_eq
    cbz x0, .Lpmr_nm                // non-trivial v2 JSON -> NOT_MINE
    ADDR x9, hl_pm_d_obj
    mov x10, #hl_pm_d_obj_len
    stp x9, x10, [sp, #144]

.Lpmr_emit:
    ldp x9, x10, [sp, #144]
    ADDR x11, hl_pm_d_leg
    cmp x9, x11
    b.ne 30f
    ADDR x9, hl_pm_d_leg0
    mov x10, #hl_pm_d_leg0_len
30: ADDR x11, SYM(g_pm_why)
    stp x9, x10, [x11]
    bl SYM(error_is_json)
    cbz x0, 3f
    HL_PUT hl_pm_j1
    ldp x0, x1, [sp, #112]
    bl SYM(out_quoted)
    HL_PUT hl_pm_j2
    ldp x0, x1, [sp, #128]
    bl SYM(out_quoted)
    HL_PUT hl_pm_j3
    ldp x0, x1, [sp, #144]
    bl SYM(out_quoted)
    HL_PUT hl_pm_j4
    b 4f
3:  HL_PUT hl_pm_t1
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    HL_PUT hl_pm_t2
    ldp x0, x1, [sp, #144]
    bl SYM(out_bytes)
    HL_PUT hl_pm_t3
4:  mov x0, x24
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    ADDR x9, SYM(mg_ro_pend_warned)
    mov x10, #1
    str x10, [x9]
.Lpmr_said:
    mov x0, #1
    b .Lpmr_ret

.Lpmr_none:
    mov x0, #0
    b .Lpmr_ret
.Lpmr_nm:
    mov x0, #NOT_MINE
.Lpmr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(heal_emit_pending_merge_ro)

// int64_t heal_emit_pm_unknown_for_db(const char *db_path)
// Inspects an unreadable/empty/header-corrupt DB read-only and puts br's exact sync_merge_pending_unknown warning in g_notice.
// Returns 0 if emitted, NOT_MINE otherwise.
FN(heal_emit_pm_unknown_for_db)
    sub sp, sp, #(288 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:   STR insp_err
    // [sp, #64..79]:   STR canon_db
    // [sp, #80..95]:   STR tmp
    // [sp, #96..111]:  STR os_err
    // [sp, #112..211]: u8 hdr[100]
    // [sp, #288..]:    STAT_STRUCT
    mov x19, x0                     // db_path
    cbz x19, .Lpmu_nm
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]     // saved out_len

    // 1. Try O_RDONLY | O_NONBLOCK | O_NOFOLLOW
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 10f
    cmn x0, #E_ACCES
    b.ne .Lpmu_nm
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, .Lpmu_nm
    HL_PUT hl_pmu_chg
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    b .Lpmu_emit

10: mov x21, x0                     // fd
    add x1, sp, #288
    bl SYM(sys_fstat)
    cbnz x0, .Lpmu_close_nm
    add x9, sp, #288
    HL_LOAD_MODE w10, x9
    and w10, w10, #HL_S_IFMT
    cmp w10, #HL_S_IFREG
    b.ne .Lpmu_close_nm
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_LINKS_OFF]
#endif
    cmp w10, #1
    b.ne .Lpmu_close_nm
    ldr x22, [x9, #STAT_SIZE_OFF]
    cbnz x22, 20f

    // 0-byte empty / <100-byte / non-SQLite DB! Close fd (at 105:), canonicalize db_path, emit "... does not have the current supported schema"
105: mov x0, x21
    bl SYM(sys_close)
106: mov x0, x19
    bl hl_c_len
    mov x21, x0                     // db_path len
    bl SYM(setup_db_spelled)
    cbnz x0, 13f
    mov x9, x21
11: cbz x9, 12f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 11b
    add x22, x9, #1                 // base offset
    cbnz x9, 115f
    mov x9, #1
115: mov x0, x19
    mov x1, x9
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #80
    bl SYM(out_taken)
    ldr x0, [sp, #80]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 13f
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    HL_PUT_C '/'
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #64
    bl SYM(out_taken)
    b 14f
12: ADDR x0, hl_dot
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 13f
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    HL_PUT_C '/'
    mov x0, x19
    mov x1, x21
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #64
    bl SYM(out_taken)
    b 14f
13: stp x19, x21, [sp, #64]
14: HL_PUT hl_pmu_sch1
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_sch2
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    b .Lpmu_emit

20: // Non-empty DB: read 100-byte SQLite header
    cmp x22, #100
    b.lo 105b
    mov x0, x21
    add x1, sp, #112
    mov x2, #100
    bl SYM(sys_read)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cmp x22, #100
    b.ne .Lpmu_nm
    add x0, sp, #112
    ADDR x1, hl_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 106b
    // Check page size encoding at offset 16..17 BE (must be 1 or power of 2 in 512..32768)
    ldrb w9, [sp, #(112 + 16)]
    ldrb w10, [sp, #(112 + 17)]
    orr w21, w10, w9, lsl #8        // raw_ps
    cmp w21, #1
    b.eq 22f
    cmp w21, #512
    b.lo 21f
    sub w11, w21, #1
    tst w21, w11
    b.eq 22f
21: HL_PUT hl_pmu_ps
    mov x0, x21
    bl SYM(out_u64)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    b .Lpmu_emit
22: // Check text encoding at offset 56..59 BE (must be <= 3)
    ldr w21, [sp, #(112 + 56)]
    rev w21, w21
    cmp w21, #3
    b.ls .Lpmu_nm
    HL_PUT hl_pmu_enc
    mov x0, x21
    bl SYM(out_u64)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)

.Lpmu_emit:
    ADDR x9, SYM(g_read_unlocked)
    ldr x9, [x9]
    cbnz x9, .Lpmu_said             // once
    ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbz x1, 32f
    bl SYM(out_bytes)               // behind what was said before
32: bl SYM(error_is_json)
    cbz x0, 30f
    HL_PUT hl_pmu_j1
    ldp x0, x1, [sp, #48]
    bl SYM(out_quoted)
    HL_PUT hl_pmu_j2
    b 31f
30: HL_PUT hl_pmu_t1
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    HL_PUT hl_pmu_t2
31: mov x0, x20
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    ADDR x9, SYM(g_read_unlocked)
    mov x10, #1
    str x10, [x9]
.Lpmu_said:
    mov x0, #0
    b .Lpmu_ret

.Lpmu_close_nm:
    mov x0, x21
    bl SYM(sys_close)
.Lpmu_nm:
    mov x0, #NOT_MINE
.Lpmu_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(288 + STAT_STRUCT)
    ret
END(heal_emit_pm_unknown_for_db)

NOTE_STACK
