// additive.S (arm64): `br sync --reconcile-additive` — full plan, witnesses, digests, and transactional apply (fta-fyk.6.7).
// Rules: beads_rust v0.7.6 (src/cli/commands/sync.rs 65-130, 655-710, 1504-1665; src/sync/mod.rs 3848-9600),
//        beads_rattle shell/src/additive.rt.
// Zero caller-saved registers (x1..x17) live across cross-module bl calls.
// Zero files written, created, or locked before every preflight check has passed.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"
#include "hold.h"

#define AD_S_IFMT        0170000
#define AD_S_IFREG       0100000
#define AD_S_IFLNK       0120000

// JSONV kinds (matching api.h)
#define JSONV_SIZE       24
#define JSONV_ERR_SIZE   32
#define JV_NULL          0
#define JV_BOOL          1
#define JV_U64           2
#define JV_I64           3
#define JV_F64           4
#define JV_STR           5
#define JV_ARRAY         6
#define JV_OBJECT        7

// Option bits matching merge.S / cmd_sync.S
#define SO_B_APPLY       8
#define SO_B_ALLOW_EXT   9
#define SO_B_IS_JSON     10

// M_VEC (24 bytes): ptr, len, cap (matches merge.S)
#define MV_P             0
#define MV_N             8
#define MV_CAP           16
#define MV_SIZE          24

// M_KV (32 bytes): STR k, STR v (matches merge.S)
#define MKV_K            0
#define MKV_V            16
#define MKV_SIZE         32

// M_REC offsets matching merge.S (ISSUE embedded at 0)
#define MR_CHASH         640
#define MR_BYPASS        656
#define MR_BY_REASON     664
#define MR_BY_GATES      680
#define MR_ORIG_SIZE_SET 696
#define MR_COMP_SET      704
#define MR_FLAGS         712
#define MR_SIZE          784
#define MF_FROM_FILE     2
#define MF_HAS_NOTE      16

// M_CTX offsets matching merge.S
#define MC_LINE          0
#define MC_OPTS          16
#define MC_IS_JSON       32
#define MC_NOW           80
#define MC_ACTOR         128
#define MC_TIMEOUT_MS    160
#define MC_SETUP         328
#define MC_HOLD          456

// CHANGE struct offsets matching tables.S
#define CH_PAGER         0
#define CH_DB            8
#define CH_SETUP         16
#define CH_ACTOR         24
#define CH_NOW           40
#define CH_WISH          56
#define CH_SIZE          64

// ADD_APPLY_PLAN offsets matching tables.S::change_additive_apply
#define AAP_ROWS         0
#define AAP_NROWS        8
#define AAP_REPAIRS      16
#define AAP_NREPAIRS     24
#define AAP_EH           32
#define AAP_NEH          40
#define AAP_SYNC_IDS     48
#define AAP_NSYNC_IDS    56
#define AAP_REBUILD      64
#define AAP_BLOCKED      72
#define AAP_NBLOCKED     80
#define AAP_COUNTERS     88
#define AAP_NCOUNTERS    96
#define AAP_MARKS        104
#define AAP_NMARKS       112
#define AAP_MTIME        120
#define AAP_SIZE         144

#define ISSUE_COLS       39
#define AD_WIT_LIMIT     32

// AD_COUNTS (24 bytes): labels, dependencies, comments
#define AC_LBL           0
#define AC_DEP           8
#define AC_CMT           16
#define AC_SIZE          24

// AD_PLACE (80 bytes): display STR, path_sha STR, id_sha STR, canonical STR, dev u64, ino u64
#define AP_SHOWN         0
#define AP_PATH_SHA      16
#define AP_ID_SHA        32
#define AP_CANON         48
#define AP_DEV           64
#define AP_INO           72
#define AP_SIZE          80

// AD_RAW_WIT (24 bytes): count u64, sha STR (matches merge.S RAW_WIT_OUT)
#define RW_CNT           0
#define RW_SHA           8
#define RW_SIZE          24

// AD_DETAIL (112 bytes): one AdditiveConflictDetailWitness
#define DT_REASON        0      // STR
#define DT_KIND          16     // STR
#define DT_HAS_ORD       32     // u64 (0/1)
#define DT_ORD           40     // u64
#define DT_RELATED       48     // M_VEC of STR (24: sorted deduped sha256 hex)
#define DT_SUBCODES      72     // M_VEC of STR (24: sorted deduped subcodes)
#define DT_VAL_SHA       96     // STR (p==0 if None)
#define DT_DIGEST        112    // STR (detail_sha256)
#define DT_SIZE          128

// AD_CONF_ISS (64 bytes): per-issue conflict witness entry
#define CI_ID            0      // STR
#define CI_REASONS       16     // M_VEC of STR (24: sorted unique reasons)
#define CI_DETAILS       40     // M_VEC of AD_DETAIL (24)
#define CI_SIZE          64

// AD_CNT_KV (24 bytes): (STR key, u64 count)
#define CK_K             0
#define CK_N             16
#define CK_SIZE          24

// AD_SDIFF (112 bytes): AdditiveScalarUpdateWitness / AdditiveConflictScalarDiffWitness
#define SD_ID            0      // STR
#define SD_FIELDS        16     // M_VEC of STR (24)
#define SD_DIFF_SHA      40     // STR
#define SD_BEFORE_SHA    56     // STR
#define SD_AFTER_SHA     72     // STR
#define SD_REL_SHA       88     // STR (for scalar_updates only)
#define SD_IS_CLOSURE    104    // u64 (1=monotonic_closure, 0=explicit_source_resolution)
#define SD_SIZE          112

// AD_RDIFF (176 bytes): AdditiveConflictRelationDiffWitness
#define RD_ID            0      // STR
#define RD_CLASSES       16     // M_VEC of STR (24)
#define RD_BEF_CNT       40     // AD_COUNTS (24)
#define RD_AFT_CNT       64     // AD_COUNTS (24)
#define RD_BEF_SHA       88     // STR
#define RD_AFT_SHA       104    // STR
#define RD_ADDED         120    // M_VEC of STR (24)
#define RD_REMOVED       144    // M_VEC of STR (24)
#define RD_DIFF_SHA      168    // STR
#define RD_SIZE          192

// AD_MUT (32 bytes): planned mutation (Create or UpdateScalars)
#define AM_IS_NEW        0      // u64 (1=Create, 0=UpdateScalars)
#define AM_REC           8      // M_REC * (persisted_issue)
#define AM_CHASH         16     // STR (computed content_hash)
#define AM_SIZE          32

// AD_REMAP (48 bytes): AdditiveCommentIdRemap
#define RM_ID            0      // STR
#define RM_OLD           16     // i64
#define RM_NEW           24     // i64
#define RM_SHA           32     // STR
#define RM_SIZE          48

// AD_REPAIR (48 bytes): AdditiveContentHashRepairWitness
#define RP_ID            0      // STR
#define RP_BEFORE        16     // STR (p==0 if None)
#define RP_AFTER         32     // STR
#define ARP_SIZE          48

// AD_RAW_ROW (16 bytes): { DB_VAL *vals; uint64_t ncols; }
#define ARR_VALS         0
#define ARR_NCOLS        8
#define ARR_SIZE         16

// AD_EH_ROW (48 bytes): { STR id; STR hash; STR exported_at; }
#define AEH_ID           0
#define AEH_HASH         16
#define AEH_AT           32
#define AEH_SIZE         48

// AD_SEQ_ENT (24 bytes): { STR name; i64 seq; }
#define ASQ_NAME         0
#define ASQ_SEQ          16
#define ASQ_SIZE         24

// AD_CC_ENT (32 bytes): { STR parent; u64 last_child; u64 pad; } (matches mg_compute_child_counters 32B!)
#define ACC_PARENT       0
#define ACC_LAST         16
#define ACC_SIZE         32

// AD_BC_ENT (40 bytes): { STR id; M_VEC blockers of STR (24); }
#define ABC_ID           0
#define ABC_BLK          16
#define ABC_SIZE         40

// AD_CTX: master state allocated in arena (4096 bytes)
#define AD_MC            0      // M_CTX *
#define AD_DB            8      // DB *
#define AD_IS_APPLY      16     // u64
#define AD_IS_JSON       24     // u64
#define AD_SRC_FD        32     // i64 (-1 if closed)
#define AD_EXPECT_SHA    40     // STR (16)
#define AD_ASKED         56     // M_VEC of STR (24): sorted unique --resolve-source-id
#define AD_WS            80     // AD_PLACE (80 -> 80..159)
#define AD_SRC           160    // AD_PLACE (80 -> 160..239)
#define AD_DBP           240    // AD_PLACE (80 -> 240..319)
#define AD_LOCK_SHA      320    // STR (16): write_lock_authority_sha256
#define AD_SRC_RAW       336    // STR (16): exact source bytes
#define AD_SRC_RAW_SHA   352    // STR (16)
#define AD_SRC_CNT_SHA   368    // STR (16)
#define AD_SRC_PROJ_SHA  384    // STR (16)
#define AD_SRC_SIZE      400    // u64
#define AD_SRC_MTIME     408    // STR (16)
#define AD_SRC_MT_SEC    424    // i64
#define AD_SRC_MT_NS     432    // i64
#define AD_SRC_ISSUES    440    // M_VEC of M_REC * (24): sorted by id
#define AD_SRC_ROWS      464    // M_VEC of M_KV (24): (id, trimmed_line) for jsonl_row_hashes
#define AD_DB_ROOTS      488    // uint32_t[16] (64 -> 488..551)
#define AD_DB_ISSUES     552    // M_VEC of M_REC * (24): sorted by id
#define AD_DB_RAW_ISS    576    // M_VEC of AD_RAW_ROW (24): sorted by id
#define AD_DB_ICH        600    // M_VEC of M_KV (24): (id, opt content_hash), sorted by id
#define AD_DB_EH         624    // M_VEC of AEH_SIZE (24): sorted by id
#define AD_DB_DIRTY      648    // M_VEC of M_KV (24): sorted (id, marked_at)
#define AD_DB_META       672    // M_VEC of M_KV (24): sorted by key
#define AD_DB_SEQ        696    // M_VEC of ASQ_SIZE (24): sorted by name
#define AD_DB_CC         720    // M_VEC of ACC_SIZE (24): sorted by parent
#define AD_DB_BC_RAW     744    // M_VEC of AD_RAW_ROW (24): blocked_issues_cache raw rows
#define AD_DB_LBL_RAW    768    // M_VEC of AD_RAW_ROW (24): labels raw rows
#define AD_DB_DEP_RAW    792    // M_VEC of AD_RAW_ROW (24): dependencies raw rows
#define AD_DB_CMT_RAW    816    // M_VEC of AD_RAW_ROW (24): comments raw rows
#define AD_DB_PREFIX     840    // STR (16): config['issue_prefix'] (p==0 if absent)
#define AD_DB_EVENTS     856    // u64
#define AD_DB_EV_SHA     864    // STR (16)
#define AD_DB_REL_BEF    880    // AD_COUNTS (24 -> 880..903)
#define AD_WIT_BEF_JSON  904    // STR (16): target_before full JSON
#define AD_WIT_BEF_TAIL  920    // STR (16): invariant tail of target_before (events..schema_catalog)
#define AD_MUTS          936    // M_VEC of AM_SIZE (24)
#define AD_REPAIRS       960    // M_VEC of ARP_SIZE (24)
#define AD_REMAPS        984    // M_VEC of RM_SIZE (24)
#define AD_SYNC_EH       1008   // M_VEC of M_KV (24): synchronized (id, chash)
#define AD_UPD_EH        1032   // M_VEC of M_KV (24): changed (id, chash) to write
#define AD_CREATED_IDS   1056   // M_VEC of STR (24)
#define AD_UPDATED_IDS   1080   // M_VEC of STR (24)
#define AD_EQUAL_IDS     1104   // M_VEC of STR (24)
#define AD_DBONLY_IDS    1128   // M_VEC of STR (24)
#define AD_RES_USED_IDS  1152   // M_VEC of STR (24)
#define AD_SCALAR_UPDS   1176   // M_VEC of SD_SIZE (24)
#define AD_CONF_COUNTS   1200   // M_VEC of CK_SIZE (24): sorted by reason
#define AD_CONF_ISSUES   1224   // M_VEC of CI_SIZE (24): sorted by issue_id
#define AD_CONF_SDIFFS   1248   // M_VEC of SD_SIZE (24): sorted by issue_id
#define AD_CONF_RDIFFS   1272   // M_VEC of RD_SIZE (24): sorted by issue_id
#define AD_SKIP_EPH      1296   // u64
#define AD_REL_AFT       1304   // AD_COUNTS (24 -> 1304..1327)
#define AD_REL_PLAN      1328   // AD_COUNTS (24 -> 1328..1351)
#define AD_REL_APP       1352   // AD_COUNTS (24 -> 1352..1375)
#define AD_PRE_CYCLES    1376   // u64
#define AD_PROJ_CYCLES   1384   // u64
#define AD_NEW_CYCLES    1392   // u64
#define AD_DIRTY_CLR     1400   // u64
#define AD_CACHE_REB     1408   // u64 (0/1)
#define AD_META_UPD      1416   // u64 (0/1)
#define AD_IS_IDLE       1424   // u64 (0/1)
#define AD_IS_MARKS_ONLY 1432   // u64 (0/1)
#define AD_CONF_OCC      1440   // u64
#define AD_STATUS_STR    1448   // STR (16)
#define AD_PLAN_SHA      1464   // STR (16)
#define AD_EXP_ISS_JSON  1480   // STR (16): expected_issues semantic JSON
#define AD_EXP_RAW_JSON  1496   // STR (16): expected_raw_issue_rows JSON
#define AD_EXP_ICH_JSON  1512   // STR (16): expected_issue_content_hashes JSON
#define AD_EXP_EH_MAP    1528   // STR (16): expected_export_hashes map JSON
#define AD_EXP_EH_ROWS   1544   // STR (16): expected_raw_export_hash_rows JSON
#define AD_EXP_DIRTY     1560   // STR (16): expected_dirty_issues JSON
#define AD_EXP_META_MAP  1576   // STR (16): expected_metadata map JSON
#define AD_EXP_BC_MAP    1592   // STR (16): expected_blocked_cache map JSON
#define AD_EXP_BC_ROWS   1608   // STR (16): expected_raw_blocked_cache_rows JSON
#define AD_EXP_CC_MAP    1624   // STR (16): expected_child_counters map JSON
#define AD_EXP_SEQ_MAP   1640   // STR (16): expected_sqlite_sequence map JSON
#define AD_EXP_WIT_JSON  1656   // STR (16): expected_target_after full JSON
#define AD_AFT_WIT_JSON  1672   // STR (16): target_after full JSON (p==0 in dry-run)
#define AD_EXP_BC_PAIRS  1688   // M_VEC of M_KV (24): (id, blockers_json) for apply
#define AD_EXP_CC_VEC    1712   // M_VEC of ACC_SIZE (24): for apply
#define AD_MARKS_VEC     1736   // M_VEC of M_KV (24): metadata upserts for apply
// Expected poststate digests & manifest digests (for receipt JSON & text)
#define AD_D_ISS_RAW     1760   // STR
#define AD_D_ISS_SEM     1776   // STR
#define AD_D_ISS_ICH     1792   // STR
#define AD_D_EH          1808   // STR
#define AD_D_DIRTY       1824   // STR
#define AD_D_META        1840   // STR
#define AD_D_BC          1856   // STR
#define AD_D_CC          1872   // STR
#define AD_D_SEQ         1888   // STR
#define AD_M_CREATED     1904   // STR (id list JSON + sha stored below)
#define AD_M_UPDATED     1920   // STR
#define AD_M_REQ_RES     1936   // STR
#define AD_M_USED_RES    1952   // STR
#define AD_M_SCALARS     1968   // STR
#define AD_M_REPAIRS     1984   // STR
#define AD_M_REP_IDS     2000   // STR
#define AD_M_EQUAL       2016   // STR
#define AD_M_DBONLY      2032   // STR
#define AD_M_CONF_IDS    2048   // STR
#define AD_M_CONF_WIT    2064   // STR
#define AD_M_CONF_SD     2080   // STR
#define AD_M_CONF_RD     2096   // STR
#define AD_M_REMAPS      2112   // STR
#define AD_J_CREATED     2128   // STR (JSON arrays for receipt)
#define AD_J_UPDATED     2144   // STR
#define AD_J_REQ_RES     2160   // STR
#define AD_J_USED_RES    2176   // STR
#define AD_J_SCALARS     2192   // STR
#define AD_J_REPAIRS     2208   // STR
#define AD_J_REP_IDS     2224   // STR
#define AD_J_EQUAL       2240   // STR
#define AD_J_DBONLY      2256   // STR
#define AD_J_CONF_REAS   2272   // STR
#define AD_J_CONF_IDS    2288   // STR
#define AD_J_CONF_WIT    2304   // STR
#define AD_J_CONF_SD     2320   // STR
#define AD_J_CONF_RD     2336   // STR
#define AD_J_REMAPS      2352   // STR
// Postcommit check fields (0=None, 1=Some(false), 2=Some(true))
#define AD_PC_DB_AUTH    2368   // u64
#define AD_PC_DB_POST    2376   // u64
#define AD_PC_WS_AUTH    2384   // u64
#define AD_PC_SRC        2392   // u64
#define AD_PC_FK         2400   // u64
#define AD_PC_FAIL_BITS  2408   // u64 bitmask: 0=fk,1=db_auth,2=db_post,3=ws_auth,4=src
#define AD_APPLIED_REP   2416   // u64
#define AD_APPLIED_EH    2424   // u64
#define AD_APPLIED_DIRTY 2432   // u64
#define AD_CACHE_PERF    2440   // u64
#define AD_META_CHG      2448   // u64
#define AD_HAS_HLTH_AFT  2456   // u64
#define AD_DB_WIT_SLOTS  2464   // AD_RAW_WIT[17] (408 -> 2464..2871)
#define AD_DB_STBL_META  2872   // AD_RAW_WIT (24)
#define AD_DB_SCH_CAT    2896   // AD_RAW_WIT (24)
#define AD_DB_CFG_WIT    2920   // AD_RAW_WIT (24)
#define AD_DB_CM_WIT     2944   // AD_RAW_WIT (24)
#define AD_DB_GR_WIT     2968   // AD_RAW_WIT (24)
#define AD_DB_GH_WIT     2992   // AD_RAW_WIT (24)
#define AD_CTX_SIZE      3072

.macro AD_PUT label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

.macro AD_PUT_C ch
    mov w9, #\ch
    strb w9, [sp, #-16]!
    mov x0, sp
    mov x1, #1
    bl SYM(out_bytes)
    add sp, sp, #16
.endm

.macro AD_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro AD_LOAD_DEV dst, base
#ifdef OS_MAC
    ldrsw \dst, [\base]
#else
    ldr \dst, [\base]
#endif
.endm

RODATA
TEXT_LIT ad_schema_name,  "br.sync.additive-reconciliation.v2"
TEXT_LIT ad_algorithm,    "exact-id-additive-create-monotonic-closure-explicit-scalar-v2"
TEXT_LIT ad_tool_ver,     "0.7.6"
TEXT_LIT ad_authority,    "terminal_workspace_lock+canonical_database_family_lock+database_inode_lock"
TEXT_LIT ad_db_auth_tag,  "beads-rust-database-write-authority-v1\0"
TEXT_LIT ad_lock_pfx,     SEP_S ".br-db-write-"
TEXT_LIT ad_lock_sfx,     ".lock"
TEXT_LIT ad_ext_pfx,      "<external-"
TEXT_LIT ad_ext_col,      "external:"
TEXT_LIT ad_wisp_sub,     "-wisp-"
TEXT_LIT ad_true,         "true"
TEXT_LIT ad_false,        "false"
TEXT_LIT ad_null,         "null"
TEXT_LIT ad_none,         "none"
TEXT_LIT ad_ok,           "ok"
TEXT_LIT ad_one,          "1"
TEXT_LIT ad_empty_arr,    "[]"
TEXT_LIT ad_empty_obj,    "{}"
TEXT_LIT ad_dot,          "."
TEXT_LIT ad_import,       "import"
TEXT_LIT ad_comments_s,   "comments"
TEXT_LIT ad_open,         "open"
TEXT_LIT ad_in_prog,      "in_progress"
TEXT_LIT ad_closed,       "closed"
TEXT_LIT ad_tombstone,    "tombstone"
TEXT_LIT ad_epic,         "epic"
TEXT_LIT ad_parent_child, "parent-child"
TEXT_LIT ad_blocks,       "blocks"
TEXT_LIT ad_cond_blocks,  "conditional-blocks"
TEXT_LIT ad_waits_for,    "waits-for"
TEXT_LIT ad_par_blocked,  ":parent-blocked"
TEXT_LIT ad_child_open,   ":child-open"

// Status strings
TEXT_LIT ad_st_conf,      "conflicted"
TEXT_LIT ad_st_meta,      "metadata_only_ready"
TEXT_LIT ad_st_nochg,     "no_changes"
TEXT_LIT ad_st_ready,     "ready"
TEXT_LIT ad_st_app_meta,  "applied_metadata_only"
TEXT_LIT ad_st_applied,   "applied"
TEXT_LIT ad_st_pcfail,    "committed_with_postcondition_failures"

// Resolution strings
TEXT_LIT ad_res_mono,     "monotonic_closure"
TEXT_LIT ad_res_expl,     "explicit_source_resolution"

// Metadata keys
TEXT_LIT ad_mk_chash,     "jsonl_content_hash"
TEXT_LIT ad_mk_mtime,     "jsonl_mtime"
TEXT_LIT ad_mk_size,      "jsonl_size"
TEXT_LIT ad_mk_nflush,    "needs_flush"
TEXT_LIT ad_mk_rhashes,   "jsonl_row_hashes"
TEXT_LIT ad_mk_rver,      "jsonl_row_receipt_version"
TEXT_LIT ad_mk_unimp,     "jsonl_unimported_source"
TEXT_LIT ad_mk_bcstate,   "blocked_cache_state"
TEXT_LIT ad_cfg_pfx,      "issue_prefix"

// Conflict reason & detail_kind strings
TEXT_LIT ad_k_issue,      "issue"
TEXT_LIT ad_k_extref,     "external_ref"
TEXT_LIT ad_k_label,      "label"
TEXT_LIT ad_k_dep,        "dependency"
TEXT_LIT ad_k_dep_meta,   "dependency_metadata"
TEXT_LIT ad_k_pc_dep,     "parent_child_dependency"
TEXT_LIT ad_k_pc_set,     "parent_child_set"
TEXT_LIT ad_k_cmt,        "comment"
TEXT_LIT ad_k_cmt_val,    "comment_validation"
TEXT_LIT ad_k_blk_cyc,    "blocking_cycle"

TEXT_LIT ad_r_eph,        "ephemeral_source_issue"
TEXT_LIT ad_r_dup_ext,    "duplicate_source_external_ref"
TEXT_LIT ad_r_amb_ext,    "ambiguous_database_external_ref"
TEXT_LIT ad_r_own_ext,    "external_ref_owned_by_other_id"
TEXT_LIT ad_r_dup_lbl,    "duplicate_label"
TEXT_LIT ad_r_dep_src,    "dependency_source_id_mismatch"
TEXT_LIT ad_r_self_dep,   "self_dependency"
TEXT_LIT ad_r_dup_dep,    "duplicate_dependency_target"
TEXT_LIT ad_r_bad_dmeta,  "invalid_dependency_metadata"
TEXT_LIT ad_r_ext_pc,     "external_parent_child_endpoint"
TEXT_LIT ad_r_orp_dep,    "orphan_dependency_target"
TEXT_LIT ad_r_multi_pc,   "multiple_parent_child_dependencies"
TEXT_LIT ad_r_cmt_src,    "comment_source_id_mismatch"
TEXT_LIT ad_r_bad_cmt,    "invalid_comment"
TEXT_LIT ad_r_tomb_res,   "tombstone_resurrection"
TEXT_LIT ad_r_rel_drift,  "shared_relation_drift"
TEXT_LIT ad_r_not_req,    "source_authoritative_resolution_not_required"
TEXT_LIT ad_r_live_tomb,  "live_to_tombstone_forbidden"
TEXT_LIT ad_r_db_newer,   "database_newer_shared_scalar_drift"
TEXT_LIT ad_r_src_newer,  "source_newer_scalar_drift_requires_resolution"
TEXT_LIT ad_r_eq_ts,      "equal_timestamp_shared_scalar_drift"
TEXT_LIT ad_r_dbn_res,    "database_newer_source_resolution_forbidden"
TEXT_LIT ad_r_forb_scal,  "source_resolution_contains_forbidden_scalar"
TEXT_LIT ad_r_not_app,    "source_authoritative_resolution_not_applicable"
TEXT_LIT ad_r_proj_cyc,   "projected_blocking_cycle"

// Comment validation subcodes (alphabetical)
TEXT_LIT ad_sc_auth_emp,  "author_empty"
TEXT_LIT ad_sc_auth_long, "author_too_long"
TEXT_LIT ad_sc_body_nul,  "body_contains_nul"
TEXT_LIT ad_sc_body_emp,  "body_empty"

// Relation classes
TEXT_LIT ad_rc_labels,    "labels"
TEXT_LIT ad_rc_deps,      "dependencies"
TEXT_LIT ad_rc_comments,  "comments"

// Role strings
TEXT_LIT ad_role_ws,      "workspace"
TEXT_LIT ad_role_src,     "source"
TEXT_LIT ad_role_db,      "database"

// Postcommit failure names (alphabetical/enum order)
TEXT_LIT ad_pf_fk,        "foreign_key_restoration"
TEXT_LIT ad_pf_db_auth,   "database_authority_changed"
TEXT_LIT ad_pf_db_post,   "database_poststate_changed"
TEXT_LIT ad_pf_ws_auth,   "workspace_authority_changed"
TEXT_LIT ad_pf_src,       "source_witness_changed"
TEXT_LIT ad_pf_t_fk,      "ForeignKeyRestoration"
TEXT_LIT ad_pf_t_dba,     "DatabaseAuthorityChanged"
TEXT_LIT ad_pf_t_dbp,     "DatabasePoststateChanged"
TEXT_LIT ad_pf_t_wsa,     "WorkspaceAuthorityChanged"
TEXT_LIT ad_pf_t_src,     "SourceWitnessChanged"

// Error message fragments
TEXT_LIT ad_e_utf8,       "stream did not contain valid UTF-8"
TEXT_LIT ad_e_sync_lk,    "Reviewed additive reconciliation cannot start while another sync owns .sync.lock"
TEXT_LIT ad_s_sync_lk_path, SEP_S ".sync.lock\0"
TEXT_LIT ad_e_src_busy1,  "Reviewed reconciliation source "
TEXT_LIT ad_e_src_busy2,  " is being modified by another process"
TEXT_LIT ad_e_stale_sha,  "Reviewed additive reconciliation plan SHA-256 is stale or mismatched; rerun the read-only plan and review its complete receipt before applying"
TEXT_LIT ad_e_conf1,      "Additive reconciliation has "
TEXT_LIT ad_e_conf2,      " conflicted issue(s) across "
TEXT_LIT ad_e_conf3,      " observation(s); refusing to apply"
TEXT_LIT ad_e_ref_comp,   "Additive reconciliation requires a referentially complete database; missing issue references in dependencies.depends_on_id"
TEXT_LIT ad_e_hlth1,      "Additive reconciliation preflight database health gate failed: integrity=[\"ok\"], foreign_key_violations=["
TEXT_LIT ad_e_hlth_mid,   ", \"issues\", \"0\"]"
TEXT_LIT ad_e_pos_cmt1,   "Additive reconciliation requires positive persisted comment IDs; issue "
TEXT_LIT ad_e_pos_cmt2,   " has "
TEXT_LIT ad_e_neg_seq,    "Additive reconciliation refuses a negative comments AUTOINCREMENT high-water mark"
TEXT_LIT ad_e_src_drift,  "JSONL changed while additive reconciliation was reading it; retry from a stable source"
TEXT_LIT ad_e_ws_drift,   "Reviewed workspace, database, or source authority changed while producing the read-only reconciliation plan"
TEXT_LIT ad_e_lk_drift,   "Reviewed additive reconciliation workspace or database identity changed while acquiring the database authority lock"
TEXT_LIT ad_e_bad_json1,  "Invalid JSON at line "
TEXT_LIT ad_e_col_sp,     ": "
TEXT_LIT ad_e_must_obj1,  "Additive reconciliation source record at line "
TEXT_LIT ad_e_must_obj2,  " must be a JSON object"
TEXT_LIT ad_e_unk1,       "Unknown "
TEXT_LIT ad_e_unk2,       " field '"
TEXT_LIT ad_e_unk3,       "' in additive reconciliation source at line "
TEXT_LIT ad_e_ign_ch1,    "Additive reconciliation source must not contain ignored field 'content_hash' at line "
TEXT_LIT ad_e_bad_iss1,   "Invalid issue at line "
TEXT_LIT ad_e_place,      " at line 1 column "
TEXT_LIT ad_e_req_str1,   "Additive reconciliation requires '"
TEXT_LIT ad_e_req_str2,   "' to be a string at line "
TEXT_LIT ad_e_norm_st1,   "Status '"
TEXT_LIT ad_e_norm_tp1,   "Issue type '"
TEXT_LIT ad_e_norm_dt1,   "Dependency type '"
TEXT_LIT ad_e_norm_mid1,  "' at line "
TEXT_LIT ad_e_norm_mid2,  " would be normalized to '"
TEXT_LIT ad_e_norm_end,   "'; additive reconciliation refuses lossy repairs"
TEXT_LIT ad_e_ext_bl1,    "External reference for issue '"
TEXT_LIT ad_e_ext_bl2,    "' at line "
TEXT_LIT ad_e_ext_bl3,    " is blank or not trimmed"
TEXT_LIT ad_e_unemp1,     "Optional field '"
TEXT_LIT ad_e_unemp2,     "' for issue '"
TEXT_LIT ad_e_unemp3,     " is an empty string that storage would read back as null"
TEXT_LIT ad_e_actx1,      "Agent context for issue '"
TEXT_LIT ad_e_actx_dup,   " is not duplicate-free JSON: "
TEXT_LIT ad_e_actx_can,   " is valid but not canonical JSON"
TEXT_LIT ad_e_dep_arr1,   "Issue dependencies at line "
TEXT_LIT ad_e_arr_end,    " must be an array"
TEXT_LIT ad_e_dep_obj1,   "Dependency "
TEXT_LIT ad_e_at_line,    " at line "
TEXT_LIT ad_e_obj_end,    " must be an object"
TEXT_LIT ad_e_dep_mt,     " is missing 'type'"
TEXT_LIT ad_e_dep_bm1,    "Dependency metadata at line "
TEXT_LIT ad_e_dep_bm2,    " is blank and would be normalized away"
TEXT_LIT ad_e_cmt_arr1,   "Issue comments at line "
TEXT_LIT ad_e_cmt_obj1,   "Comment "
TEXT_LIT ad_e_dup_id1,    "Duplicate issue id '"
TEXT_LIT ad_e_dup_id2,    "' in additive reconciliation source at line "
TEXT_LIT ad_e_val1,       "Validation failed for issue "
TEXT_LIT ad_e_bc_json1,   "Blocked-cache row for "
TEXT_LIT ad_e_bc_json2,   " contains invalid JSON: "
TEXT_LIT ad_e_bc_emp2,    " is empty or duplicated"
TEXT_LIT ad_e_dup_key1,   "duplicate JSON object member '"
TEXT_LIT ad_e_dup_key2,   "' at line "
TEXT_LIT ad_e_upd_bef,    "updated_at: cannot be before created_at"
TEXT_LIT ad_e_est_pfx,    "estimated_minutes:"
TEXT_LIT ad_e_cls_pfx,    "closed_at:"

// JSON key literals for receipt & sub-objects
TEXT_LIT ad_j_hlth_ok,    "{\"integrity_messages\":[\"ok\"],\"foreign_key_violations\":[]}"
TEXT_LIT ad_j_cnt1,       "{\"labels\":"
TEXT_LIT ad_j_cnt2,       ",\"dependencies\":"
TEXT_LIT ad_j_cnt3,       ",\"comments\":"
TEXT_LIT ad_t_cnt1,       "AdditiveRelationCounts { labels: "
TEXT_LIT ad_t_cnt2,       ", dependencies: "
TEXT_LIT ad_t_cnt3,       ", comments: "
TEXT_LIT ad_t_cnt4,       " }"

// Receipt JSON keys in exact AdditiveReconcileReceipt struct order
TEXT_LIT ad_rj_01,        "{\"schema\":"
TEXT_LIT ad_rj_02,        ",\"algorithm\":"
TEXT_LIT ad_rj_03,        ",\"tool_version\":"
TEXT_LIT ad_rj_04,        ",\"plan_sha256\":"
TEXT_LIT ad_rj_05,        ",\"status\":"
TEXT_LIT ad_rj_06,        ",\"workspace_path\":"
TEXT_LIT ad_rj_07,        ",\"workspace_path_sha256\":"
TEXT_LIT ad_rj_08,        ",\"workspace_identity_sha256\":"
TEXT_LIT ad_rj_09,        ",\"source_path\":"
TEXT_LIT ad_rj_10,        ",\"source_path_sha256\":"
TEXT_LIT ad_rj_11,        ",\"source_identity_sha256\":"
TEXT_LIT ad_rj_12,        ",\"database_path\":"
TEXT_LIT ad_rj_13,        ",\"database_path_sha256\":"
TEXT_LIT ad_rj_14,        ",\"database_identity_sha256\":"
TEXT_LIT ad_rj_15,        ",\"write_lock_authority\":"
TEXT_LIT ad_rj_16,        ",\"write_lock_authority_sha256\":"
TEXT_LIT ad_rj_17,        ",\"database_authority_preserved_after_commit\":"
TEXT_LIT ad_rj_18,        ",\"database_poststate_preserved_after_commit\":"
TEXT_LIT ad_rj_19,        ",\"workspace_authority_preserved_after_commit\":"
TEXT_LIT ad_rj_20,        ",\"source_preserved_after_commit\":"
TEXT_LIT ad_rj_21,        ",\"foreign_keys_restored_after_commit\":"
TEXT_LIT ad_rj_22,        ",\"postcommit_failures\":"
TEXT_LIT ad_rj_23,        ",\"database_user_version\":19"
TEXT_LIT ad_rj_24,        ",\"project_prefix\":"
TEXT_LIT ad_rj_25,        ",\"source_raw_sha256\":"
TEXT_LIT ad_rj_26,        ",\"source_content_sha256\":"
TEXT_LIT ad_rj_27,        ",\"source_storage_projection_sha256\":"
TEXT_LIT ad_rj_28,        ",\"source_size\":"
TEXT_LIT ad_rj_29,        ",\"source_mtime\":"
TEXT_LIT ad_rj_30,        ",\"poststate_timestamp\":"
TEXT_LIT ad_rj_31,        ",\"source_issues\":"
TEXT_LIT ad_rj_32,        ",\"target_before\":"
TEXT_LIT ad_rj_33,        ",\"expected_target_after\":"
TEXT_LIT ad_rj_34,        ",\"target_after\":"
TEXT_LIT ad_rj_35,        ",\"health_before\":"
TEXT_LIT ad_rj_36,        ",\"health_after\":"
TEXT_LIT ad_rj_37,        ",\"created\":"
TEXT_LIT ad_rj_38,        ",\"created_issue_ids\":"
TEXT_LIT ad_rj_39,        ",\"created_issue_ids_sha256\":"
TEXT_LIT ad_rj_40,        ",\"updated\":"
TEXT_LIT ad_rj_41,        ",\"updated_issue_ids\":"
TEXT_LIT ad_rj_42,        ",\"updated_issue_ids_sha256\":"
TEXT_LIT ad_rj_43,        ",\"requested_source_authoritative_issue_ids\":"
TEXT_LIT ad_rj_44,        ",\"requested_source_authoritative_issue_ids_sha256\":"
TEXT_LIT ad_rj_45,        ",\"source_authoritative_issue_ids\":"
TEXT_LIT ad_rj_46,        ",\"source_authoritative_issue_ids_sha256\":"
TEXT_LIT ad_rj_47,        ",\"scalar_updates\":"
TEXT_LIT ad_rj_48,        ",\"scalar_updates_sha256\":"
TEXT_LIT ad_rj_49,        ",\"content_hash_repairs_planned\":"
TEXT_LIT ad_rj_50,        ",\"content_hash_repairs\":"
TEXT_LIT ad_rj_51,        ",\"content_hash_repairs_sha256\":"
TEXT_LIT ad_rj_52,        ",\"content_hash_repair_issue_ids\":"
TEXT_LIT ad_rj_53,        ",\"content_hash_repair_issue_ids_sha256\":"
TEXT_LIT ad_rj_54,        ",\"content_hash_repairs_applied\":"
TEXT_LIT ad_rj_55,        ",\"skipped_equal\":"
TEXT_LIT ad_rj_56,        ",\"equal_issue_ids\":"
TEXT_LIT ad_rj_57,        ",\"equal_issue_ids_sha256\":"
TEXT_LIT ad_rj_58,        ",\"skipped_ephemeral\":"
TEXT_LIT ad_rj_59,        ",\"synchronized\":"
TEXT_LIT ad_rj_60,        ",\"export_hash_updates_planned\":"
TEXT_LIT ad_rj_61,        ",\"export_hashes_updated\":"
TEXT_LIT ad_rj_62,        ",\"dirty_markers_clear_planned\":"
TEXT_LIT ad_rj_63,        ",\"dirty_markers_cleared\":"
TEXT_LIT ad_rj_64,        ",\"conflicted\":"
TEXT_LIT ad_rj_65,        ",\"conflict_occurrences\":"
TEXT_LIT ad_rj_66,        ",\"deleted\":0,\"db_only_preserved\":"
TEXT_LIT ad_rj_67,        ",\"db_only_issue_ids\":"
TEXT_LIT ad_rj_68,        ",\"db_only_issue_ids_sha256\":"
TEXT_LIT ad_rj_69,        ",\"conflict_reasons\":"
TEXT_LIT ad_rj_70,        ",\"conflict_issue_ids\":"
TEXT_LIT ad_rj_71,        ",\"conflict_issue_ids_sha256\":"
TEXT_LIT ad_rj_72,        ",\"conflict_issue_ids_truncated\":false,\"conflict_witnesses\":"
TEXT_LIT ad_rj_73,        ",\"conflict_witnesses_sha256\":"
TEXT_LIT ad_rj_74,        ",\"conflict_scalar_diffs\":"
TEXT_LIT ad_rj_75,        ",\"conflict_scalar_diffs_sha256\":"
TEXT_LIT ad_rj_76,        ",\"conflict_relation_diffs\":"
TEXT_LIT ad_rj_77,        ",\"conflict_relation_diffs_sha256\":"
TEXT_LIT ad_rj_78,        ",\"comment_id_remaps\":"
TEXT_LIT ad_rj_79,        ",\"comment_id_remaps_sha256\":"
TEXT_LIT ad_rj_80,        ",\"preexisting_blocking_cycles\":"
TEXT_LIT ad_rj_81,        ",\"projected_blocking_cycles\":"
TEXT_LIT ad_rj_82,        ",\"new_blocking_cycles\":"
TEXT_LIT ad_rj_83,        ",\"relations_before\":"
TEXT_LIT ad_rj_84,        ",\"relations_after\":"
TEXT_LIT ad_rj_85,        ",\"relation_rows_planned\":"
TEXT_LIT ad_rj_86,        ",\"relation_rows_applied\":"
TEXT_LIT ad_rj_87,        ",\"expected_issue_raw_payload_sha256\":"
TEXT_LIT ad_rj_88,        ",\"expected_issue_semantic_payload_sha256\":"
TEXT_LIT ad_rj_89,        ",\"expected_issue_content_hash_payload_sha256\":"
TEXT_LIT ad_rj_90,        ",\"expected_export_hash_payload_sha256\":"
TEXT_LIT ad_rj_91,        ",\"expected_dirty_payload_sha256\":"
TEXT_LIT ad_rj_92,        ",\"expected_metadata_payload_sha256\":"
TEXT_LIT ad_rj_93,        ",\"expected_blocked_cache_payload_sha256\":"
TEXT_LIT ad_rj_94,        ",\"expected_child_counter_payload_sha256\":"
TEXT_LIT ad_rj_95,        ",\"expected_sqlite_sequence_payload_sha256\":"
TEXT_LIT ad_rj_96,        ",\"events_before\":"
TEXT_LIT ad_rj_97,        ",\"events_after\":"
TEXT_LIT ad_rj_98,        ",\"event_payload_sha256_before\":"
TEXT_LIT ad_rj_99,        ",\"event_payload_sha256_after\":"
TEXT_LIT ad_rj_100,       ",\"cache_rebuild_planned\":"
TEXT_LIT ad_rj_101,       ",\"cache_rebuild_performed\":"
TEXT_LIT ad_rj_102,       ",\"metadata_update_planned\":"
TEXT_LIT ad_rj_103,       ",\"metadata_changed\":"
TEXT_LIT ad_rj_104,       ",\"jsonl_written\":false,\"base_snapshot_used\":false,\"merge_note_written\":false}"

// Witness JSON fragments
TEXT_LIT ad_wj_iid,       "{\"issue_id\":"
TEXT_LIT ad_wj_res,       ",\"resolution\":"
TEXT_LIT ad_wj_cf,        ",\"changed_fields\":"
TEXT_LIT ad_wj_dsha,      ",\"diff_sha256\":"
TEXT_LIT ad_wj_bsha,      ",\"before_payload_sha256\":"
TEXT_LIT ad_wj_asha,      ",\"after_payload_sha256\":"
TEXT_LIT ad_wj_rsha,      ",\"relation_payload_sha256\":"
TEXT_LIT ad_wj_bef,       ",\"before\":"
TEXT_LIT ad_wj_aft,       ",\"after\":"
TEXT_LIT ad_wj_oid,       ",\"old_id\":"
TEXT_LIT ad_wj_nid,       ",\"new_id\":"
TEXT_LIT ad_wj_lpsha,     ",\"logical_payload_sha256\":"
TEXT_LIT ad_wj_reas,      ",\"reasons\":"
TEXT_LIT ad_wj_dets,      ",\"details\":"
TEXT_LIT ad_wj_d_reas,    "{\"reason\":"
TEXT_LIT ad_wj_d_kind,    ",\"detail_kind\":"
TEXT_LIT ad_wj_d_ord,     ",\"ordinal\":"
TEXT_LIT ad_wj_d_rel,     ",\"related_value_sha256\":"
TEXT_LIT ad_wj_d_sub,     ",\"validation_subcodes\":"
TEXT_LIT ad_wj_d_val,     ",\"value_sha256\":"
TEXT_LIT ad_wj_d_sha,     ",\"detail_sha256\":"
TEXT_LIT ad_wj_r_cls,     ",\"changed_relation_classes\":"
TEXT_LIT ad_wj_r_bcnt,    ",\"before_counts\":"
TEXT_LIT ad_wj_r_acnt,    ",\"after_counts\":"
TEXT_LIT ad_wj_r_add,     ",\"added_element_sha256\":"
TEXT_LIT ad_wj_r_rem,     ",\"removed_element_sha256\":"
TEXT_LIT ad_wj_create,    "{\"Create\":"
TEXT_LIT ad_wj_upds,      "{\"UpdateScalars\":"

// AdditiveDatabaseWitness JSON keys (exact struct order)
TEXT_LIT ad_dw_1,         "{\"issues\":"
TEXT_LIT ad_dw_2,         ",\"issue_payload_sha256\":"
TEXT_LIT ad_dw_3,         ",\"issue_semantic_payload_sha256\":"
TEXT_LIT ad_dw_4,         ",\"issue_content_hashes\":"
TEXT_LIT ad_dw_5,         ",\"issue_content_hash_payload_sha256\":"
TEXT_LIT ad_dw_6,         ",\"relations\":"
TEXT_LIT ad_dw_7,         ",\"label_payload_sha256\":"
TEXT_LIT ad_dw_8,         ",\"dependency_payload_sha256\":"
TEXT_LIT ad_dw_9,         ",\"comment_payload_sha256\":"
TEXT_LIT ad_dw_10,        ",\"export_hashes\":"
TEXT_LIT ad_dw_11,        ",\"export_hash_payload_sha256\":"
TEXT_LIT ad_dw_12,        ",\"events\":"
TEXT_LIT ad_dw_13,        ",\"event_payload_sha256\":"
TEXT_LIT ad_dw_14,        ",\"dirty_issues\":"
TEXT_LIT ad_dw_15,        ",\"dirty_payload_sha256\":"
TEXT_LIT ad_dw_16,        ",\"metadata_rows\":"
TEXT_LIT ad_dw_17,        ",\"metadata_payload_sha256\":"
TEXT_LIT ad_dw_18,        ",\"stable_metadata\":{\"rows\":"
TEXT_LIT ad_dw_psha,      ",\"payload_sha256\":"
TEXT_LIT ad_dw_19,        "},\"blocked_cache_entries\":"
TEXT_LIT ad_dw_20,        ",\"blocked_cache_payload_sha256\":"
TEXT_LIT ad_dw_21,        ",\"child_counter_entries\":"
TEXT_LIT ad_dw_22,        ",\"child_counter_payload_sha256\":"
TEXT_LIT ad_dw_23,        ",\"config\":{\"rows\":"
TEXT_LIT ad_dw_24,        "},\"close_metadata\":{\"rows\":"
TEXT_LIT ad_dw_25,        "},\"gate_results\":{\"rows\":"
TEXT_LIT ad_dw_26,        "},\"gate_result_history\":{\"rows\":"
TEXT_LIT ad_dw_27,        "},\"schema_catalog\":{\"rows\":"
TEXT_LIT ad_dw_28,        "},\"sqlite_sequence\":{\"rows\":"
TEXT_LIT ad_dw_29,        ",\"stored_jsonl_content_hash\":"
TEXT_LIT ad_dw_30,        ",\"stored_jsonl_mtime\":"
TEXT_LIT ad_dw_31,        ",\"stored_jsonl_size\":"
TEXT_LIT ad_dw_32,        ",\"needs_flush\":"

// Human text receipt literals
TEXT_LIT ad_ht_1a,        "additive reconciliation: status="
TEXT_LIT ad_ht_1b,        " plan_sha256="
TEXT_LIT ad_ht_1c,        " source="
TEXT_LIT ad_ht_1d,        " target_before="
TEXT_LIT ad_ht_1e,        " created="
TEXT_LIT ad_ht_1f,        " updated="
TEXT_LIT ad_ht_1g,        " equal="
TEXT_LIT ad_ht_1h,        " synchronized="
TEXT_LIT ad_ht_1i,        " conflicted_issues="
TEXT_LIT ad_ht_1j,        " conflict_observations="
TEXT_LIT ad_ht_1k,        " deleted=0\nsync bookkeeping: export_hashes="
TEXT_LIT ad_ht_2b,        " dirty_markers="
TEXT_LIT ad_ht_2c,        " metadata_update_planned="
TEXT_LIT ad_ht_2d,        " metadata_changed="
TEXT_LIT ad_ht_3a,        "\naudit events: "
TEXT_LIT ad_ht_3b,        " preserved; database-only issues preserved="
TEXT_LIT ad_ht_3c,        "; jsonl_written=false\nblocking cycles: preexisting="
TEXT_LIT ad_ht_4b,        " projected="
TEXT_LIT ad_ht_4c,        " new="
TEXT_LIT ad_ht_5a,        "\nauthority witnesses: workspace_path_sha256="
TEXT_LIT ad_ht_5b,        " workspace_identity_sha256="
TEXT_LIT ad_ht_5c,        " source_path_sha256="
TEXT_LIT ad_ht_5d,        " source_identity_sha256="
TEXT_LIT ad_ht_5e,        " database_path_sha256="
TEXT_LIT ad_ht_5f,        " database_identity_sha256="
TEXT_LIT ad_ht_5g,        " write_lock_authority_sha256="
TEXT_LIT ad_ht_5h,        " schema_version=19\nsource witnesses: raw_sha256="
TEXT_LIT ad_ht_6b,        " content_sha256="
TEXT_LIT ad_ht_6c,        " storage_projection_sha256="
TEXT_LIT ad_ht_6d,        " size="
TEXT_LIT ad_ht_6e,        " mtime="
TEXT_LIT ad_ht_7a,        "\nrelation proof: before="
TEXT_LIT ad_ht_7b,        " after="
TEXT_LIT ad_ht_7c,        " planned="
TEXT_LIT ad_ht_7d,        " applied="
TEXT_LIT ad_ht_8a,        "\nexpected poststate digests: issue_raw="
TEXT_LIT ad_ht_8b,        " issue_semantic="
TEXT_LIT ad_ht_8c,        " issue_content_hash="
TEXT_LIT ad_ht_8d,        " export_hash="
TEXT_LIT ad_ht_8e,        " dirty="
TEXT_LIT ad_ht_8f,        " metadata="
TEXT_LIT ad_ht_8g,        " blocked_cache="
TEXT_LIT ad_ht_8h,        " child_counter="
TEXT_LIT ad_ht_8i,        " sqlite_sequence="
TEXT_LIT ad_ht_9a,        "\nmanifest digests: created="
TEXT_LIT ad_ht_9b,        " updated="
TEXT_LIT ad_ht_9c,        " equal="
TEXT_LIT ad_ht_9d,        " db_only="
TEXT_LIT ad_ht_9e,        " scalar_updates="
TEXT_LIT ad_ht_9f,        " content_hash_repairs="
TEXT_LIT ad_ht_9g,        " comment_remaps="
TEXT_LIT ad_ht_9h,        " conflict_issue_ids="
TEXT_LIT ad_ht_9i,        " conflict_witnesses="
TEXT_LIT ad_ht_9j,        " conflict_scalar_diffs="
TEXT_LIT ad_ht_9k,        " conflict_relation_diffs="
TEXT_LIT ad_ht_10_nc,     "\nhealth: before_integrity=1 before_fk_violations=0 after=not_checked\npostcommit checks: database_authority="
TEXT_LIT ad_ht_10_ok,     "\nhealth: before_integrity=1 before_fk_violations=0 after_integrity=1 after_fk_violations=0\npostcommit checks: database_authority="
TEXT_LIT ad_ht_11b,       " database_poststate="
TEXT_LIT ad_ht_11c,       " workspace_authority="
TEXT_LIT ad_ht_11d,       " source="
TEXT_LIT ad_ht_11e,       " foreign_keys="
TEXT_LIT ad_ht_11f,       " failures=["
TEXT_LIT ad_ht_none,      "None"
TEXT_LIT ad_ht_some_t,    "Some(true)"
TEXT_LIT ad_ht_some_f,    "Some(false)"
TEXT_LIT ad_ht_sw1,       "scalar witness: issue="
TEXT_LIT ad_ht_sw2,       " resolution="
TEXT_LIT ad_ht_sw3,       " fields="
TEXT_LIT ad_ht_sw4,       " diff_sha256="
TEXT_LIT ad_ht_sw5,       " before_sha256="
TEXT_LIT ad_ht_sw6,       " after_sha256="
TEXT_LIT ad_ht_sw7,       " relations_sha256="
TEXT_LIT ad_ht_tr_sw,     "scalar witness output: total="
TEXT_LIT ad_ht_tr_rep,    "content-hash repair output: total="
TEXT_LIT ad_ht_tr_rm,     "comment remap output: total="
TEXT_LIT ad_ht_tr_mid1,   " shown=32 manifest_sha256="
TEXT_LIT ad_ht_tr_end,    " truncated=true; use --robot for the complete manifest\n"
TEXT_LIT ad_ht_chr1,      "content-hash repair witness: issue="
TEXT_LIT ad_ht_chr2,      " before_len="
TEXT_LIT ad_ht_chr3,      " before_sha256="
TEXT_LIT ad_ht_chr4,      " after_len="
TEXT_LIT ad_ht_chr5,      " after_sha256="
TEXT_LIT ad_ht_rm1,       "comment remap witness: issue="
TEXT_LIT ad_ht_rm2,       " old_id="
TEXT_LIT ad_ht_rm3,       " new_id="
TEXT_LIT ad_ht_rm4,       " logical_payload_sha256="
TEXT_LIT ad_ht_ci1,       "conflict issue IDs: total="
TEXT_LIT ad_ht_ci2,       " shown="
TEXT_LIT ad_ht_ci3,       " manifest_sha256="
TEXT_LIT ad_ht_ci4,       " truncated="
TEXT_LIT ad_ht_cr1,       "conflict reasons: "
TEXT_LIT ad_ht_cw1,       "conflict witness: issue="
TEXT_LIT ad_ht_cw2,       " reasons="
TEXT_LIT ad_ht_cd1,       "conflict detail: issue="
TEXT_LIT ad_ht_cd2,       " reason="
TEXT_LIT ad_ht_cd3,       " kind="
TEXT_LIT ad_ht_cd4,       " ordinal="
TEXT_LIT ad_ht_cd5,       " validation_subcodes="
TEXT_LIT ad_ht_cd6,       " related_value_sha256="
TEXT_LIT ad_ht_cd7,       " value_sha256="
TEXT_LIT ad_ht_cd8,       " detail_sha256="
TEXT_LIT ad_ht_some_o,    "Some("
TEXT_LIT ad_ht_csd1,      "conflict scalar witness: issue="
TEXT_LIT ad_ht_crd1,      "conflict relation witness: issue="
TEXT_LIT ad_ht_crd2,      " classes="
TEXT_LIT ad_ht_crd3,      " before_counts="
TEXT_LIT ad_ht_crd4,      " after_counts="
TEXT_LIT ad_ht_crd5,      " added="
TEXT_LIT ad_ht_crd6,      " removed="
TEXT_LIT ad_ht_cwo1,      "conflict witness output: issue_ids="
TEXT_LIT ad_ht_cwo2,      " witnesses="
TEXT_LIT ad_ht_cwo3,      " details="
TEXT_LIT ad_ht_cwo4,      " scalar_diffs="
TEXT_LIT ad_ht_cwo5,      " relation_diffs="
TEXT_LIT ad_ht_cwo6,      " witness_manifest_sha256="
TEXT_LIT ad_ht_cwo7,      " scalar_diff_manifest_sha256="
TEXT_LIT ad_ht_cwo8,      " relation_diff_manifest_sha256="
TEXT_LIT ad_ht_cwo9,      " truncated=true; use --robot for complete manifests\n"
TEXT_LIT ad_ht_hint,      "review hint: inspect each scalar diff, then re-plan with a separate --resolve-source-id <ISSUE_ID> for every source-authoritative resolution\n"
TEXT_LIT ad_csp,          ", "

// Strict field allowlists (length-prefixed packed tables ending with 0)
ad_issue_fields:
    .byte 2
    .ascii "id"
    .byte 5
    .ascii "title"
    .byte 11
    .ascii "description"
    .byte 6
    .ascii "design"
    .byte 19
    .ascii "acceptance_criteria"
    .byte 13
    .ascii "prerequisites"
    .byte 5
    .ascii "notes"
    .byte 6
    .ascii "status"
    .byte 8
    .ascii "priority"
    .byte 10
    .ascii "issue_type"
    .byte 8
    .ascii "assignee"
    .byte 5
    .ascii "owner"
    .byte 17
    .ascii "estimated_minutes"
    .byte 10
    .ascii "created_at"
    .byte 10
    .ascii "created_by"
    .byte 10
    .ascii "updated_at"
    .byte 9
    .ascii "closed_at"
    .byte 12
    .ascii "close_reason"
    .byte 17
    .ascii "closed_by_session"
    .byte 15
    .ascii "bypassed_policy"
    .byte 13
    .ascii "bypass_reason"
    .byte 18
    .ascii "policy_gates_fired"
    .byte 6
    .ascii "due_at"
    .byte 11
    .ascii "defer_until"
    .byte 12
    .ascii "external_ref"
    .byte 13
    .ascii "source_system"
    .byte 11
    .ascii "source_repo"
    .byte 16
    .ascii "source_repo_path"
    .byte 13
    .ascii "agent_context"
    .byte 10
    .ascii "deleted_at"
    .byte 10
    .ascii "deleted_by"
    .byte 13
    .ascii "delete_reason"
    .byte 13
    .ascii "original_type"
    .byte 16
    .ascii "compaction_level"
    .byte 12
    .ascii "compacted_at"
    .byte 19
    .ascii "compacted_at_commit"
    .byte 13
    .ascii "original_size"
    .byte 6
    .ascii "sender"
    .byte 9
    .ascii "ephemeral"
    .byte 6
    .ascii "pinned"
    .byte 11
    .ascii "is_template"
    .byte 6
    .ascii "labels"
    .byte 12
    .ascii "dependencies"
    .byte 8
    .ascii "comments"
    .byte 12
    .ascii "content_hash"
    .byte 0

ad_dep_fields:
    .byte 8
    .ascii "issue_id"
    .byte 13
    .ascii "depends_on_id"
    .byte 4
    .ascii "type"
    .byte 10
    .ascii "created_at"
    .byte 10
    .ascii "created_by"
    .byte 8
    .ascii "metadata"
    .byte 9
    .ascii "thread_id"
    .byte 0

ad_cmt_fields:
    .byte 2
    .ascii "id"
    .byte 8
    .ascii "issue_id"
    .byte 6
    .ascii "author"
    .byte 4
    .ascii "text"
    .byte 10
    .ascii "created_at"
    .byte 0

ad_unempty_fields:
    .byte 11
    .ascii "description"
    .byte 6
    .ascii "design"
    .byte 19
    .ascii "acceptance_criteria"
    .byte 13
    .ascii "prerequisites"
    .byte 5
    .ascii "notes"
    .byte 8
    .ascii "assignee"
    .byte 5
    .ascii "owner"
    .byte 10
    .ascii "created_by"
    .byte 12
    .ascii "close_reason"
    .byte 17
    .ascii "closed_by_session"
    .byte 13
    .ascii "source_system"
    .byte 11
    .ascii "source_repo"
    .byte 10
    .ascii "deleted_by"
    .byte 13
    .ascii "delete_reason"
    .byte 13
    .ascii "original_type"
    .byte 6
    .ascii "sender"
    .byte 16
    .ascii "source_repo_path"
    .byte 13
    .ascii "agent_context"
    .byte 0

ad_resolved_fields:
    .byte 5
    .ascii "title"
    .byte 11
    .ascii "description"
    .byte 6
    .ascii "design"
    .byte 19
    .ascii "acceptance_criteria"
    .byte 13
    .ascii "prerequisites"
    .byte 5
    .ascii "notes"
    .byte 8
    .ascii "priority"
    .byte 10
    .ascii "issue_type"
    .byte 8
    .ascii "assignee"
    .byte 5
    .ascii "owner"
    .byte 17
    .ascii "estimated_minutes"
    .byte 10
    .ascii "updated_at"
    .byte 6
    .ascii "due_at"
    .byte 11
    .ascii "defer_until"
    .byte 12
    .ascii "external_ref"
    .byte 13
    .ascii "source_system"
    .byte 11
    .ascii "source_repo"
    .byte 16
    .ascii "source_repo_path"
    .byte 13
    .ascii "agent_context"
    .byte 0

ad_closure_fields:
    .byte 6
    .ascii "status"
    .byte 10
    .ascii "updated_at"
    .byte 9
    .ascii "closed_at"
    .byte 12
    .ascii "close_reason"
    .byte 0

// 14 owned tables for FK health check: (col_idx, name_len, name_bytes...) ending with 255
ad_owned_tables:
    .byte 0, 12
    .ascii "dependencies"
    .byte 0, 6
    .ascii "labels"
    .byte 1, 8
    .ascii "comments"
    .byte 1, 6
    .ascii "events"
    .byte 0, 12
    .ascii "dirty_issues"
    .byte 0, 13
    .ascii "export_hashes"
    .byte 0, 20
    .ascii "blocked_issues_cache"
    .byte 0, 14
    .ascii "child_counters"
    .byte 0, 14
    .ascii "close_metadata"
    .byte 0, 12
    .ascii "gate_results"
    .byte 1, 19
    .ascii "gate_result_history"
    .byte 0, 19
    .ascii "capacity_exemptions"
    .byte 1, 26
    .ascii "capacity_exemption_history"
    .byte 0, 18
    .ascii "capacity_occupancy"
    .byte 255

// Field key literals for strict parsing
TEXT_LIT ad_fk_chash,     "content_hash"
TEXT_LIT ad_fk_status,    "status"
TEXT_LIT ad_fk_type,      "issue_type"
TEXT_LIT ad_fk_extref,    "external_ref"
TEXT_LIT ad_fk_actx,      "agent_context"
TEXT_LIT ad_fk_deps,      "dependencies"
TEXT_LIT ad_fk_cmts,      "comments"
TEXT_LIT ad_fk_dtype,     "type"
TEXT_LIT ad_fk_dmeta,     "metadata"
TEXT_LIT ad_fk_labels,    "labels"

TEXT
// ============================================================================
// SECTION 1: Core Utilities, JSON/Digest Builders, Provenance & Lock Authority
// ============================================================================

// ad_memzero(x0=dst, x1=n)
.p2align 2
ad_memzero:
    mov x9, #0
1:  cmp x9, x1
    b.hs 2f
    strb wzr, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ret

// ad_memcpy(x0=dst, x1=src, x2=n)
.p2align 2
ad_memcpy:
    mov x9, #0
1:  cmp x9, x2
    b.hs 2f
    ldrb w10, [x1, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ret

// ad_c_len(x0=cstr) -> len
.p2align 2
ad_c_len:
    mov x9, #0
1:  ldrb w10, [x0, x9]
    cbz w10, 2f
    add x9, x9, #1
    b 1b
2:  mov x0, x9
    ret

// ad_in_packed(x0=p, x1=n, x2=packed_table) -> 1 if match, else 0
.p2align 2
ad_in_packed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  ldrb w9, [x21]
    cbz w9, 9f
    add x10, x21, #1
    cmp x20, x9
    b.ne 2f
    mov x0, x19
    mov x1, x10
    mov x2, x20
    bl SYM(k_equal)
    cbnz x0, 8f
    ldrb w9, [x21]
2:  add x21, x21, #1
    add x21, x21, x9
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_starts_ext(x0=p, x1=n) -> 1 if starts with "external:"
.p2align 2
ad_starts_ext:
    cmp x1, #9
    b.lo 9f
    ADDR x1, ad_ext_col
    mov x2, #9
    b SYM(k_equal)
9:  mov x0, #0
    ret

// ad_has_wisp_sub(x0=p, x1=n) -> 1 if contains "-wisp-"
.p2align 2
ad_has_wisp_sub:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x1, #6
    b.lo 9f
    mov x19, x0
    sub x20, x1, #5                 // limit
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    add x0, x19, x21
    ADDR x1, ad_wisp_sub
    mov x2, #6
    bl SYM(k_equal)
    cbnz x0, 8f
    add x21, x21, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_strvec_has(x0=const M_VEC *v of STR, x1=const STR *key) -> 1 or 0
.p2align 2
ad_strvec_has:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    add x0, x19, x22, lsl #4
    mov x1, x21
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_strvec_add_uniq(x0=M_VEC *v of STR, x1=const STR *key) -> 1 if added, 0 if existed
.p2align 2
ad_strvec_add_uniq:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl ad_strvec_has
    cbnz x0, 9f
    mov x0, x19
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20]
    stp x9, x10, [x0]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_strvec_dedup(x0=M_VEC *v of STR): sorts and deduplicates STR vector in-place
.p2align 2
ad_strvec_dedup:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x0, x1, [x19, #MV_P]
    cmp x1, #2
    b.lo 9f
    bl SYM(add_mg_strs_sort)
    ldp x20, x21, [x19, #MV_P]
    mov x22, #1                     // dst
    mov x23, #1                     // src
1:  cmp x23, x21
    b.hs 2f
    sub x9, x22, #1
    add x0, x20, x9, lsl #4
    add x1, x20, x23, lsl #4
    bl SYM(add_mg_str_cmp)
    cbz x0, 15f
    add x9, x20, x23, lsl #4
    ldp x10, x11, [x9]
    add x9, x20, x22, lsl #4
    stp x10, x11, [x9]
    add x22, x22, #1
15: add x23, x23, #1
    b 1b
2:  str x22, [x19, #MV_N]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_out_bool(x0=val != 0)
.p2align 2
ad_out_bool:
    cbz x0, 1f
    ADDR x0, ad_true
    mov x1, #4
    b SYM(out_bytes)
1:  ADDR x0, ad_false
    mov x1, #5
    b SYM(out_bytes)

// ad_out_str_arr(x0=const STR *arr, x1=n): emits ["a","b",...]
.p2align 2
ad_out_str_arr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    AD_PUT_C '['
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    cbz x21, 11f
    AD_PUT_C ','
11: add x9, x19, x21, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 1b
2:  AD_PUT_C ']'
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_out_pairs_arr(x0=const M_KV *arr, x1=n): emits [["k","v"],...]
.p2align 2
ad_out_pairs_arr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    AD_PUT_C '['
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    cbz x21, 11f
    AD_PUT_C ','
11: AD_PUT_C '['
    add x9, x19, x21, lsl #5
    ldp x0, x1, [x9, #MKV_K]
    bl SYM(out_quoted)
    AD_PUT_C ','
    add x9, x19, x21, lsl #5
    ldp x0, x1, [x9, #MKV_V]
    bl SYM(out_quoted)
    AD_PUT_C ']'
    add x21, x21, #1
    b 1b
2:  AD_PUT_C ']'
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_out_kv_map(x0=const M_KV *arr, x1=n): emits {"k":"v",...}
.p2align 2
ad_out_kv_map:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    AD_PUT_C '{'
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    cbz x21, 11f
    AD_PUT_C ','
11: add x9, x19, x21, lsl #5
    ldp x0, x1, [x9, #MKV_K]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    add x9, x19, x21, lsl #5
    ldp x0, x1, [x9, #MKV_V]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 1b
2:  AD_PUT_C '}'
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_out_counts_json(x0=const AD_COUNTS *c)
.p2align 2
ad_out_counts_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT ad_j_cnt1
    ldr x0, [x19, #AC_LBL]
    bl SYM(out_u64)
    AD_PUT ad_j_cnt2
    ldr x0, [x19, #AC_DEP]
    bl SYM(out_u64)
    AD_PUT ad_j_cnt3
    ldr x0, [x19, #AC_CMT]
    bl SYM(out_u64)
    AD_PUT_C '}'
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_out_counts_text(x0=const AD_COUNTS *c)
.p2align 2
ad_out_counts_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT ad_t_cnt1
    ldr x0, [x19, #AC_LBL]
    bl SYM(out_u64)
    AD_PUT ad_t_cnt2
    ldr x0, [x19, #AC_DEP]
    bl SYM(out_u64)
    AD_PUT ad_t_cnt3
    ldr x0, [x19, #AC_CMT]
    bl SYM(out_u64)
    AD_PUT ad_t_cnt4
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_out_clean_inline(x0=p, x1=n): sanitize_terminal_inline via out_clean(p, n, 0)
.p2align 2
ad_out_clean_inline:
    mov x2, #0
    b SYM(out_clean)

// ad_out_raw_rows_json(x0=const AD_RAW_ROW *arr, x1=n): emits [["text:...", ...], ...]
.p2align 2
ad_out_raw_rows_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    AD_PUT_C '['
    mov x21, #0
1:  cmp x21, x20
    b.hs 4f
    cbz x21, 11f
    AD_PUT_C ','
11: AD_PUT_C '['
    add x9, x19, x21, lsl #4
    ldp x22, x23, [x9]              // DB_VAL *vals, ncols
    mov x24, #0
2:  cmp x24, x23
    b.hs 3f
    cbz x24, 21f
    AD_PUT_C ','
21: mov x9, #DV_SIZE
    madd x0, x24, x9, x22
    mov x1, #0
    bl SYM(add_mg_emit_raw_val_json)
    add x24, x24, #1
    b 2b
3:  AD_PUT_C ']'
    add x21, x21, #1
    b 1b
4:  AD_PUT_C ']'
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_sort_raw_rows(x0=AD_RAW_ROW *arr, x1=n, x2=sort_cols): insertion sort by mg_rawrow_cmp
.p2align 2
ad_sort_raw_rows:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cmp x1, #2
    b.lo 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2                     // sort_cols
    mov x22, #1
1:  cmp x22, x20
    b.hs 9f
    mov x23, x22
2:  cbz x23, 3f
    sub x9, x23, #1
    add x10, x19, x9, lsl #4
    add x11, x19, x23, lsl #4
    ldr x0, [x10, #ARR_VALS]
    ldr x1, [x11, #ARR_VALS]
    mov x2, x21
    bl SYM(add_mg_rawrow_cmp)
    cmp x0, #0
    b.le 3f
    sub x9, x23, #1
    add x10, x19, x9, lsl #4
    add x11, x19, x23, lsl #4
    ldp x12, x13, [x10]
    ldp x14, x15, [x11]
    stp x14, x15, [x10]
    stp x12, x13, [x11]
    mov x23, x9
    b 2b
3:  add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_sort_kv(x0=M_KV *arr, x1=n): insertion sort by key, then val
.p2align 2
ad_sort_kv:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x1, #2
    b.lo 9f
    mov x19, x0
    mov x20, x1
    mov x21, #1
1:  cmp x21, x20
    b.hs 9f
    mov x22, x21
2:  cbz x22, 3f
    sub x9, x22, #1
    add x0, x19, x9, lsl #5
    add x1, x19, x22, lsl #5
    bl SYM(add_mg_str_cmp)
    cbnz x0, 21f
    sub x9, x22, #1
    add x0, x19, x9, lsl #5
    add x0, x0, #MKV_V
    add x1, x19, x22, lsl #5
    add x1, x1, #MKV_V
    bl SYM(add_mg_str_cmp)
21: cmp x0, #0
    b.le 3f
    sub x9, x22, #1
    add x10, x19, x9, lsl #5
    add x11, x19, x22, lsl #5
    ldp x12, x13, [x10]
    ldp x14, x15, [x10, #16]
    ldp x16, x17, [x11]
    ldp x0, x1, [x11, #16]
    stp x16, x17, [x10]
    stp x0, x1, [x10, #16]
    stp x12, x13, [x11]
    stp x14, x15, [x11, #16]
    mov x22, x9
    b 2b
3:  add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_kv_find(x0=const M_VEC *v of M_KV, x1=const STR *k) -> M_KV * or 0
.p2align 2
ad_kv_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    add x0, x19, x22, lsl #5
    mov x1, x21
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    add x22, x22, #1
    b 1b
8:  add x0, x19, x22, lsl #5
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_rec_find(x0=const M_VEC *v of M_REC *, x1=const STR *id) -> M_REC * or 0
.p2align 2
ad_rec_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    ldr x0, [x19, x22, lsl #3]
    mov x1, x21
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    add x22, x22, #1
    b 1b
8:  ldr x0, [x19, x22, lsl #3]
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_sort_recs(x0=M_VEC *v of M_REC *): sorts by I_ID ascending
.p2align 2
ad_sort_recs:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    cmp x20, #2
    b.lo 9f
    mov x21, #1
1:  cmp x21, x20
    b.hs 9f
    mov x22, x21
2:  cbz x22, 3f
    sub x9, x22, #1
    ldr x0, [x19, x9, lsl #3]
    ldr x1, [x19, x22, lsl #3]
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 3f
    sub x9, x22, #1
    ldr x10, [x19, x9, lsl #3]
    ldr x11, [x19, x22, lsl #3]
    str x11, [x19, x9, lsl #3]
    str x10, [x19, x22, lsl #3]
    mov x22, x9
    b 2b
3:  add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_place_of(x0=const char *path, x1=const STR *root_or_null, x2=role_p, x3=role_n, x4=AD_PLACE *out) -> 0 or NOT_MINE
// Computes exact canonical path, display path (relative to root else <external-role>), path_sha256, identity_sha256, dev, ino.
.p2align 2
ad_place_of:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   STR canon
    // [sp, #96..111]:  STR quoted_canon
    // [sp, #112..127]: STR tmp
    // [sp, #160..]:    STAT_STRUCT
    mov x19, x1                     // root STR* (or 0)
    mov x20, x2                     // role_p
    mov x21, x3                     // role_n
    mov x22, x4                     // AD_PLACE *out
    mov x23, x0                     // path C-str

    // Canonicalize path via path_real
    mov x0, x23
    add x1, sp, #80
    bl SYM(path_real)
    cbnz x0, .Lapo_nm
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x22, #AP_CANON]

    // stat canonical path for dev, ino
    ldr x0, [sp, #80]
    add x1, sp, #160
    bl SYM(sys_stat)
    tbnz x0, #63, .Lapo_nm
    add x9, sp, #160
    AD_LOAD_DEV x24, x9
    ldr x25, [sp, #(160 + STAT_INO_OFF)]
    str x24, [x22, #AP_DEV]
    str x25, [x22, #AP_INO]

    // quoted_canon = json_quote(canon); path_sha256 = sha256(quoted_canon)
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    mov x0, x26
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    add x2, x22, #AP_PATH_SHA
    bl SYM(add_mg_wt_sha256_hex)

    // identity_sha256 = sha256("[" + quoted_canon + ",[" + dev + "," + ino + "]]")
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    AD_PUT_C ','
    AD_PUT_C '['
    mov x0, x24
    bl SYM(out_u64)
    AD_PUT_C ','
    mov x0, x25
    bl SYM(out_u64)
    AD_PUT_C ']'
    AD_PUT_C ']'
    mov x0, x26
    add x1, sp, #112
    bl SYM(out_taken)
    ldp x0, x1, [sp, #112]
    add x2, x22, #AP_ID_SHA
    bl SYM(add_mg_wt_sha256_hex)

    // Display path: strip_prefix(canon, root) if root != 0 and prefix matches on path boundary
    cbz x19, 3f
    ldp x24, x25, [x19]             // root_p, root_n
    cbz x25, 3f
    ldp x9, x10, [sp, #80]          // canon_p, canon_n
    cmp x10, x25
    b.lo 3f
    mov x0, x9
    mov x1, x24
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, 3f
    ldp x9, x10, [sp, #80]
    cmp x10, x25
    b.ne 1f
    // Equal to root -> ""
    str x9, [x22, #AP_SHOWN]
    str xzr, [x22, #(AP_SHOWN + 8)]
    b 8f
1:  // If root == "/", strip 1 char (root_n == 1 && root[0] == '/')
    cmp x25, #1
    b.ne 2f
    ldrb w11, [x24]
    CMP_SEP w11
    b.ne 2f
    add x9, x9, #1
    sub x10, x10, #1
    stp x9, x10, [x22, #AP_SHOWN]
    b 8f
2:  ldrb w11, [x9, x25]
    CMP_SEP w11
    b.ne 3f
    add x9, x9, x25
    add x9, x9, #1
    sub x10, x10, x25
    sub x10, x10, #1
    stp x9, x10, [x22, #AP_SHOWN]
    b 8f

3:  // "<external-" + role + ">"
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_ext_pfx
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    AD_PUT_C '>'
    mov x0, x26
    add x1, x22, #AP_SHOWN
    bl SYM(out_taken)

8:  mov x0, #0
    b .Lapo_ret
.Lapo_nm:
    mov x0, #NOT_MINE
.Lapo_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// ad_lock_authority_sha(x0=const STR *canon_db, x1=STR *sha_out) -> 0
// Computes sha256(the database's folder + "/.br-db-write-" + first24hex(sha256("beads-rust-database-write-authority-v1\0" || canon_db)) + ".lock")
.p2align 2
ad_lock_authority_sha:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR tmp1
    // [sp, #64..79]: STR h64
    // [sp, #80..95]: STR lock_path
    // [sp, #96..111]: STR the database's folder
    mov x20, x0                     // canon_db STR*
    mov x21, x1                     // sha_out STR*
    add x1, sp, #96
    bl ad_parent_dir
    ldr x9, [sp, #104]
    cmp x9, #1                      // "/" alone: the lock's name brings its own
    b.ne 1f
    str xzr, [sp, #104]
1:
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT ad_db_auth_tag
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
#ifdef OS_WIN
    mov x2, #ad_db_auth_tag_len
    add x3, sp, #48
    bl SYM(lock_key)
    ldp x0, x1, [sp, #48]
#endif
    add x2, sp, #64
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    AD_PUT ad_lock_pfx
    ldr x0, [sp, #64]
    mov x1, #24
    bl SYM(out_bytes)
    AD_PUT ad_lock_sfx
    mov x0, x22
    add x1, sp, #80
    bl SYM(out_taken)
    ldp x0, x1, [sp, #80]
#ifdef OS_WIN
    mov x2, #0
    add x3, sp, #80
    bl SYM(lock_key)
    ldp x0, x1, [sp, #80]
#endif
    mov x2, x21
    bl SYM(add_mg_wt_sha256_hex)
    mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret


// ============================================================================
// SECTION 2: DB Health Gate, DB State Loader, Strict Source Loader
// ============================================================================
RODATA
TEXT_LIT ad_s_at_line,     " at line "
TEXT_LIT ad_s_col_sp,      " column "
TEXT_LIT ad_s_table,       "table"
TEXT_LIT ad_s_unknown,     "unknown"
TEXT_LIT ad_s_text_pfx,    "text:"
TEXT_LIT ad_s_int_pfx,     "integer:"
TEXT_LIT ad_s_sync_auth1,  "Could not acquire sync authority for reviewed workspace "
TEXT_LIT ad_s_jsonl_auth1, "Could not acquire JSONL-family authority for reviewed source "
TEXT_LIT ad_s_path_supp,   " (path-sensitive detail suppressed)"
TEXT_LIT ad_s_bad_date,    "a date that can't be kept"
TEXT_LIT ad_s_issue_role,  "issue"
TEXT_LIT ad_s_dep_role,    "dependency"
TEXT_LIT ad_s_cmt_role,    "comment"

TEXT

// ad_err_cfg_from(x0=out_mark) -> exit status via error_config
.p2align 2
ad_err_cfg_from:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    bl SYM(out_taken)
    ldp x0, x1, [sp, #16]
    bl SYM(error_config)
    ldp x29, x30, [sp], #32
    ret

// ad_err_sc_from(x0=out_mark) -> exit status via error_sync_conflict
.p2align 2
ad_err_sc_from:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    bl SYM(out_taken)
    ldp x0, x1, [sp, #16]
    bl SYM(error_sync_conflict)
    ldp x29, x30, [sp], #32
    ret

// ad_trim_ascii(x0=STR *s): trims Rust ASCII whitespace (\t \n \x0c \r ' ')
.p2align 2
ad_trim_ascii:
    ldp x9, x10, [x0]
    cbz x10, 9f
1:  cbz x10, 3f
    ldrb w11, [x9]
    cmp w11, #' '
    b.eq 11f
    cmp w11, #9
    b.eq 11f
    cmp w11, #10
    b.eq 11f
    cmp w11, #12
    b.eq 11f
    cmp w11, #13
    b.ne 2f
11: add x9, x9, #1
    sub x10, x10, #1
    b 1b
2:  cbz x10, 3f
    sub x12, x10, #1
    ldrb w11, [x9, x12]
    cmp w11, #' '
    b.eq 21f
    cmp w11, #9
    b.eq 21f
    cmp w11, #10
    b.eq 21f
    cmp w11, #12
    b.eq 21f
    cmp w11, #13
    b.ne 3f
21: sub x10, x10, #1
    b 2b
3:  stp x9, x10, [x0]
9:  ret

// ad_master_owned_cb(x0=const DB_ROW *row, x1=uint32_t roots[14]) -> 0 or NOT_MINE
.p2align 2
ad_master_owned_cb:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..183]: DB_VAL[5] (120)
    mov x19, x1                     // uint32_t *roots
    str x0, [sp, #192]
    add x0, sp, #64
    mov x1, #(5 * DV_SIZE)
    bl ad_memzero
    ldr x0, [sp, #192]
    add x1, sp, #64
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, ad_s_table
    mov x3, #ad_s_table_len
    bl SYM(add_mg_str_eq)
    cbz x0, 8f
    ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + 1 * DV_SIZE + DV_PTR)]
    ldr x22, [sp, #(64 + 3 * DV_SIZE + DV_INT)] // rootpage
    ADDR x23, ad_owned_tables
    mov x24, #0                     // idx 0..13
1:  ldrb w9, [x23]
    cmp w9, #255
    b.eq 8f
    ldrb w10, [x23, #1]             // name_len
    add x11, x23, #2                // name_ptr
    cmp x21, x10
    b.ne 2f
    mov x0, x20
    mov x1, x11
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 3f
    ldrb w10, [x23, #1]
2:  add x23, x23, #2
    add x23, x23, x10
    add x24, x24, #1
    b 1b
3:  str w22, [x19, x24, lsl #2]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// ad_id_collect_cb(x0=const DB_ROW *row, x1=M_VEC *ids of STR) -> 0 or NOT_MINE
.p2align 2
ad_id_collect_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL (24)
    mov x19, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x19
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x20, x0
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    mov x2, x20
    bl SYM(add_mg_str_dup)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// FK_CTX (64 bytes): { M_VEC *ids; STR tbl_name; u64 col_idx; M_VEC viols (24) of {STR tbl, i64 rowid}; }
#define FKC_IDS    0
#define FKC_TBL    8
#define FKC_COL    24
#define FKC_VIOLS  32
#define FKC_SIZE   64

// ad_fk_walk_cb(x0=const DB_ROW *row, x1=FK_CTX *fc) -> 0 or NOT_MINE
.p2align 2
ad_fk_walk_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL (24)
    mov x19, x1                     // fc
    ldr x20, [x0, #DR_ROWID]
    ldr x1, [x19, #FKC_COL]
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x0, [x19, #FKC_IDS]
    add x1, sp, #(32 + DV_PTR)
    bl ad_strvec_has
    cbnz x0, 8f
    add x0, x19, #FKC_VIOLS
    mov x1, #24
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x19, #FKC_TBL]
    stp x9, x10, [x0]
    str x20, [x0, #16]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_cmt_pos_cb(x0=const DB_ROW *row, x1=struct { u64 bad; i64 id; STR iid; } *st) -> 0 or NOT_MINE
.p2align 2
ad_cmt_pos_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]: DB_VAL (24)
    mov x19, x1
    ldr x9, [x19]
    cbnz x9, 8f
    ldr x20, [x0, #DR_ROWID]
    cmp x20, #0
    b.gt 8f
    mov x9, #1
    str x9, [x19]
    str x20, [x19, #8]
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    add x2, x19, #16
    bl SYM(add_mg_str_dup)
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_seq_neg_cb(x0=const DB_ROW *row, x1=u64 *is_neg) -> 0 or NOT_MINE
.p2align 2
ad_seq_neg_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48)
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, ad_comments_s
    mov x3, #ad_comments_s_len
    bl SYM(add_mg_str_eq)
    cbz x0, 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x10, [sp, #(32 + DV_SIZE + DV_INT)]
    cmp x10, #0
    b.ge 8f
    mov x9, #1
    str x9, [x19]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ad_check_db_health(x0=AD_CTX *ad, x1=DB *db, x2=uint64_t check_refs) -> 0 ok, >0 emitted error, or NOT_MINE
.p2align 2
ad_check_db_health:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..135]:  uint32_t owned_roots[14] (56)
    // [sp, #144..167]: M_VEC ids (24)
    // [sp, #176..239]: FK_CTX fc (64)
    // [sp, #240..271]: cmt_pos_st (32) / seq_neg (8)
    mov x19, x0                     // ad
    mov x20, x1                     // db
    mov x21, x2                     // check_refs
    add x0, sp, #80
    mov x1, #192
    bl ad_memzero

    // Structural B-tree & row order integrity check
    mov x0, x20
    mov x1, #1
    bl SYM(trees_check)
    cbnz x0, .Lch_nm
    mov x0, x20
    bl SYM(rows_check)
    cbnz x0, .Lch_nm

    // Collect all issue IDs
    ldr w1, [x20, #DB_ROOT_ISSUES]
    cbz w1, 1f
    mov x0, x20
    ADDR x2, ad_id_collect_cb
    add x3, sp, #144
    bl SYM(tree_walk)
    cbnz x0, .Lch_nm
1:  // Find all 14 owned table rootpages
    mov x0, x20
    mov w1, #1
    ADDR x2, ad_master_owned_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    cbnz x0, .Lch_nm

    add x9, sp, #144
    str x9, [sp, #(176 + FKC_IDS)]
    ADDR x22, ad_owned_tables
    mov x23, #0                     // idx 0..13
2:  ldrb w24, [x22]                 // col_idx
    cmp w24, #255
    b.eq 3f
    ldrb w25, [x22, #1]             // name_len
    add x26, x22, #2                // name_ptr
    add x9, sp, #80
    ldr w1, [x9, x23, lsl #2]       // rootpage
    cbz w1, 25f
    stp x26, x25, [sp, #(176 + FKC_TBL)]
    str x24, [sp, #(176 + FKC_COL)]
    mov x0, x20
    ADDR x2, ad_fk_walk_cb
    add x3, sp, #176
    bl SYM(tree_walk)
    cbnz x0, .Lch_nm
25: add x22, x22, #2
    add x22, x22, x25
    add x23, x23, #1
    b 2b

3:  // Any FK violations?
    ldp x22, x23, [sp, #(176 + FKC_VIOLS + MV_P)]
    cbz x23, 4f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_hlth1
    mov x25, #0
31: cmp x25, x23
    b.hs 32f
    cbz x25, 311f
    AD_PUT ad_csp
311: AD_PUT_C '['
    mov x9, #24
    madd x26, x25, x9, x22
    ldp x0, x1, [x26]
    bl SYM(out_quoted)
    AD_PUT ad_csp
    AD_PUT_C '"'
    ldr x0, [x26, #16]
    bl SYM(out_i64)
    AD_PUT_C '"'
    AD_PUT ad_e_hlth_mid
    add x25, x25, #1
    b 31b
32: AD_PUT_C ']'
    mov x0, x24
    bl ad_err_cfg_from
    b .Lch_ret

4:  // Check positive comment IDs
    ldr w1, [x20, #DB_ROOT_COMMENTS]
    cbz w1, 5f
    mov x0, x20
    ADDR x2, ad_cmt_pos_cb
    add x3, sp, #240
    bl SYM(tree_walk)
    cbnz x0, .Lch_nm
    ldr x9, [sp, #240]
    cbz x9, 5f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_pos_cmt1
    ldp x0, x1, [sp, #256]
    bl SYM(out_bytes)
    AD_PUT ad_e_pos_cmt2
    ldr x0, [sp, #248]
    bl SYM(out_i64)
    mov x0, x24
    bl ad_err_cfg_from
    b .Lch_ret

5:  // Check non-negative sqlite_sequence['comments']
    str xzr, [sp, #240]
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    cbz w1, 6f
    mov x0, x20
    ADDR x2, ad_seq_neg_cb
    add x3, sp, #240
    bl SYM(tree_walk)
    cbnz x0, .Lch_nm
    ldr x9, [sp, #240]
    cbz x9, 6f
    ADDR x0, ad_e_neg_seq
    mov x1, #ad_e_neg_seq_len
    bl SYM(error_config)
    b .Lch_ret

6:  // Optional referential completeness check (dependencies.depends_on_id)
    cbz x21, 8f
    ldr x22, [x19, #(AD_DB_ISSUES + MV_P)]
    ldr x23, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x24, #0
61: cmp x24, x23
    b.hs 8f
    ldr x25, [x22, x24, lsl #3]     // M_REC *
    ldr w26, [x25, #I_NDEPS]
    ldr x25, [x25, #I_DEPS]
62: cbz x26, 65f
    ldp x0, x1, [x25, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 64f
    add x0, x19, #AD_DB_ISSUES
    add x1, x25, #D_TARGET
    bl ad_rec_find
    cbnz x0, 64f
    ADDR x0, ad_e_ref_comp
    mov x1, #ad_e_ref_comp_len
    bl SYM(error_config)
    b .Lch_ret
64: add x25, x25, #DEP_SIZE
    sub x26, x26, #1
    b 62b
65: add x24, x24, #1
    b 61b

8:  mov x0, #0
    b .Lch_ret
.Lch_nm:
    mov x0, #NOT_MINE
.Lch_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// Raw-row collector context (32 bytes): { M_VEC *vec; u64 ncols; u64 col0_is_rowid; }
#define ARCC_VEC   0
#define ARCC_NCOLS 8
#define ARCC_RID   16

// ad_raw_collect_cb(x0=const DB_ROW *row, x1=ARCC *ctx) -> 0 or NOT_MINE
.p2align 2
ad_raw_collect_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    ldr x21, [x20, #ARCC_NCOLS]
    mov x9, #DV_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // DB_VAL *vals
    mov x0, x19
    mov x1, x22
    mov x2, x21
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    // If col0_is_rowid, set vals[0] = INT(row->rowid)
    ldr x9, [x20, #ARCC_RID]
    cbz x9, 1f
    mov x9, #DB_VAL_INT
    str x9, [x22, #DV_TYPE]
    ldr x9, [x19, #DR_ROWID]
    str x9, [x22, #DV_INT]
1:  // Deep-copy TEXT/BLOB payloads into arena so they survive DB reopen
    mov x23, #0
2:  cmp x23, x21
    b.hs 3f
    mov x9, #DV_SIZE
    madd x24, x23, x9, x22
    ldr x9, [x24, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.eq 21f
    cmp x9, #DB_VAL_BLOB
    b.ne 22f
21: ldp x0, x1, [x24, #DV_PTR]
    add x2, x24, #DV_PTR
    bl SYM(add_mg_str_dup)
22: add x23, x23, #1
    b 2b
3:  ldr x0, [x20, #ARCC_VEC]
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    stp x22, x21, [x0]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_load_raw_table(x0=DB *db, x1=uint32_t root, x2=u64 ncols, x3=u64 col0_rid, x4=M_VEC *out) -> 0 or NOT_MINE
.p2align 2
ad_load_raw_table:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    // [sp, #16..47]: ARCC (24)
    cbz w1, 8f
    str x4, [sp, #(16 + ARCC_VEC)]
    str x2, [sp, #(16 + ARCC_NCOLS)]
    str x3, [sp, #(16 + ARCC_RID)]
    ADDR x2, ad_raw_collect_cb
    add x3, sp, #16
    bl SYM(tree_walk)
    b 10f
8:  mov x0, #0
10: ldp x29, x30, [sp], #64
    ret

// ad_load_db_state(x0=AD_CTX *ad, x1=DB *db) -> 0 or NOT_MINE
.p2align 2
ad_load_db_state:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_VEC tmp_raw (24)
    // [sp, #120..143]: AD_RAW_WIT tmp_ev (24)
    mov x19, x0                     // ad
    mov x20, x1                     // db

    // 1. Discover rootpages of all 15 witnessed tables
    mov x0, x20
    mov w1, #1
    ADDR x2, SYM(add_mg_master_roots_cb)
    add x3, x19, #AD_DB_ROOTS
    bl SYM(tree_walk)
    cbnz x0, .Llds_nm

    // 2. Hydrate all DB issues (including ephemeral), canonicalize, sort by id, sum relation counts
    ldr x0, [x19, #AD_MC]
    mov x1, x20
    add x2, x19, #AD_DB_ISSUES
    mov x3, #0
    bl SYM(add_mg_hydrate_db)
    cbnz x0, .Llds_nm
    add x0, x19, #AD_DB_ISSUES
    bl ad_sort_recs
    ldr x21, [x19, #(AD_DB_ISSUES + MV_P)]
    ldr x22, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x23, #0                     // lbls
    mov x24, #0                     // deps
    mov x25, #0                     // cmts
    mov x26, #0
1:  cmp x26, x22
    b.hs 2f
    ldr x0, [x21, x26, lsl #3]
    bl SYM(add_mg_canonicalize_rec)
    ldr x9, [x21, x26, lsl #3]
    ldr w10, [x9, #I_NLABELS]
    add x23, x23, x10
    ldr w10, [x9, #I_NDEPS]
    add x24, x24, x10
    ldr w10, [x9, #I_NCOMMENTS]
    add x25, x25, x10
    add x26, x26, #1
    b 1b
2:  str x23, [x19, #(AD_DB_REL_BEF + AC_LBL)]
    str x24, [x19, #(AD_DB_REL_BEF + AC_DEP)]
    str x25, [x19, #(AD_DB_REL_BEF + AC_CMT)]

    // 3. Load raw issues (sorted by col 0) and build AD_DB_ICH (id, opt content_hash)
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 0)]
    mov x2, #39
    mov x3, #0
    add x4, x19, #AD_DB_RAW_ISS
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldr x0, [x19, #(AD_DB_RAW_ISS + MV_P)]
    ldr x1, [x19, #((AD_DB_RAW_ISS + MV_P) + 8)]
    mov x2, #1
    bl ad_sort_raw_rows
    ldr x21, [x19, #(AD_DB_RAW_ISS + MV_P)]
    ldr x22, [x19, #((AD_DB_RAW_ISS + MV_P) + 8)]
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    add x0, x19, #AD_DB_ICH
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    mov x25, x0
    ldp x9, x10, [x24, #DV_PTR]
    stp x9, x10, [x25, #MKV_K]
    ldr x9, [x24, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 31f
    ldp x9, x10, [x24, #(1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x25, #MKV_V]
31: add x23, x23, #1
    b 3b

4:  // 4. Load raw labels, dependencies, comments, blocked_issues_cache
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 4)]
    mov x2, #2
    mov x3, #0
    add x4, x19, #AD_DB_LBL_RAW
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldr x0, [x19, #(AD_DB_LBL_RAW + MV_P)]
    ldr x1, [x19, #((AD_DB_LBL_RAW + MV_P) + 8)]
    mov x2, #2
    bl ad_sort_raw_rows

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 8)]
    mov x2, #7
    mov x3, #0
    add x4, x19, #AD_DB_DEP_RAW
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldr x0, [x19, #(AD_DB_DEP_RAW + MV_P)]
    ldr x1, [x19, #((AD_DB_DEP_RAW + MV_P) + 8)]
    mov x2, #7
    bl ad_sort_raw_rows

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 12)]
    mov x2, #5
    mov x3, #1
    add x4, x19, #AD_DB_CMT_RAW
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldr x0, [x19, #(AD_DB_CMT_RAW + MV_P)]
    ldr x1, [x19, #((AD_DB_CMT_RAW + MV_P) + 8)]
    mov x2, #5
    bl ad_sort_raw_rows

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 32)]
    mov x2, #3
    mov x3, #0
    add x4, x19, #AD_DB_BC_RAW
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldr x0, [x19, #(AD_DB_BC_RAW + MV_P)]
    ldr x1, [x19, #((AD_DB_BC_RAW + MV_P) + 8)]
    mov x2, #3
    bl ad_sort_raw_rows

    // 5. Load export_hashes -> AD_DB_EH (sorted by id)
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 16)]
    mov x2, #3
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x0, x1, [sp, #(96 + MV_P)]
    mov x2, #3
    bl ad_sort_raw_rows
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
5:  cmp x23, x22
    b.hs 6f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    add x0, x19, #AD_DB_EH
    mov x1, #AEH_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #AEH_ID]
    ldp x9, x10, [x24, #(1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #AEH_HASH]
    ldp x9, x10, [x24, #(2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #AEH_AT]
    add x23, x23, #1
    b 5b

6:  // 6. Load dirty_issues -> AD_DB_DIRTY (sorted)
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 24)]
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
61: cmp x23, x22
    b.hs 62f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    add x0, x19, #AD_DB_DIRTY
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #(1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #MKV_V]
    add x23, x23, #1
    b 61b
62: ldr x0, [x19, #(AD_DB_DIRTY + MV_P)]
ldr x1, [x19, #((AD_DB_DIRTY + MV_P) + 8)]
    bl ad_sort_kv

    // 7. Load metadata -> AD_DB_META (sorted by key)
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 28)]
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
71: cmp x23, x22
    b.hs 72f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    ldr x9, [x24, #(0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Llds_nm
    ldr x9, [x24, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Llds_nm
    add x0, x19, #AD_DB_META
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #(1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #MKV_V]
    add x23, x23, #1
    b 71b
72: ldr x0, [x19, #(AD_DB_META + MV_P)]
ldr x1, [x19, #((AD_DB_META + MV_P) + 8)]
    bl ad_sort_kv

    // 8. Load sqlite_sequence -> AD_DB_SEQ (sorted by name)
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 56)]
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x0, x1, [sp, #(96 + MV_P)]
    mov x2, #2
    bl ad_sort_raw_rows
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
81: cmp x23, x22
    b.hs 82f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    ldr x9, [x24, #(0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Llds_nm
    ldr x9, [x24, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Llds_nm
    add x0, x19, #AD_DB_SEQ
    mov x1, #ASQ_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #ASQ_NAME]
    ldr x9, [x24, #(1 * DV_SIZE + DV_INT)]
    str x9, [x0, #ASQ_SEQ]
    add x23, x23, #1
    b 81b

82: // 9. Load child_counters -> AD_DB_CC (sorted by parent)
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 36)]
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x0, x1, [sp, #(96 + MV_P)]
    mov x2, #2
    bl ad_sort_raw_rows
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
91: cmp x23, x22
    b.hs 92f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    ldr x9, [x24, #(0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Llds_nm
    ldr x9, [x24, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Llds_nm
    add x0, x19, #AD_DB_CC
    mov x1, #ACC_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #ACC_PARENT]
    ldr x9, [x24, #(1 * DV_SIZE + DV_INT)]
    str x9, [x0, #ACC_LAST]
    add x23, x23, #1
    b 91b

92: // 10. Load config -> extract issue_prefix
    add x0, sp, #96
    mov x1, #MV_SIZE
    bl ad_memzero
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 40)]
    mov x2, #2
    mov x3, #0
    add x4, sp, #96
    bl ad_load_raw_table
    cbnz x0, .Llds_nm
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
101: cmp x23, x22
    b.hs 102f
    add x9, x21, x23, lsl #4
    ldr x24, [x9, #ARR_VALS]
    ldr x9, [x24, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1015f
    ldp x0, x1, [x24, #DV_PTR]
    ADDR x2, ad_cfg_pfx
    mov x3, #ad_cfg_pfx_len
    bl SYM(add_mg_str_eq)
    cbz x0, 1015f
    ldr x9, [x24, #(DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1015f
    ldp x9, x10, [x24, #(DV_SIZE + DV_PTR)]
    str x9, [x19, #AD_DB_PREFIX]
    str x10, [x19, #(AD_DB_PREFIX + 8)]
    b 102f
1015: add x23, x23, #1
    b 101b

102: // 11. Capture exact target_before AdditiveDatabaseWitness JSON
    ldr x0, [x19, #AD_MC]
    mov x1, x20
    add x2, x19, #AD_WIT_BEF_JSON
    bl SYM(add_mg_capture_db_witness)
    cbnz x0, .Llds_nm

    // 12. Capture invariant raw table witnesses for expected_target_after
    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 20)]
    mov x2, #11
    mov x3, #1
    add x4, sp, #120
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm
    ldr x9, [sp, #120]
    str x9, [x19, #AD_DB_EVENTS]
    ldp x9, x10, [sp, #128]
    str x9, [x19, #AD_DB_EV_SHA]
    str x10, [x19, #(AD_DB_EV_SHA + 8)]

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 28)]
    mov x2, #2
    mov x3, #16                     // stable_metadata
    add x4, x19, #AD_DB_STBL_META
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 40)]
    mov x2, #2
    mov x3, #0
    add x4, x19, #AD_DB_CFG_WIT
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 44)]
    mov x2, #8
    mov x3, #0
    add x4, x19, #AD_DB_CM_WIT
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 48)]
    mov x2, #7
    mov x3, #0
    add x4, x19, #AD_DB_GR_WIT
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, x20
    ldr w1, [x19, #(AD_DB_ROOTS + 52)]
    mov x2, #11
    mov x3, #1
    add x4, x19, #AD_DB_GH_WIT
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, x20
    mov w1, #1
    mov x2, #5
    mov x3, #2                      // schema_catalog
    add x4, x19, #AD_DB_SCH_CAT
    bl SYM(add_mg_raw_table_witness_run)
    cbnz x0, .Llds_nm

    mov x0, #0
    b .Llds_ret
.Llds_nm:
    mov x0, #NOT_MINE
.Llds_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ad_skip_jws(x0=cur, x1=end) -> new cur
.p2align 2
ad_skip_jws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 11f
    cmp w9, #9
    b.eq 11f
    cmp w9, #10
    b.eq 11f
    cmp w9, #13
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// ad_skip_jstr(x0=cur at '"', x1=end) -> ptr past closing '"', or 0 on error
.p2align 2
ad_skip_jstr:
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne 9f
    add x0, x0, #1
1:  cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.eq 8f
    cmp w9, #'\\'
    b.ne 2f
    add x0, x0, #2
    cmp x0, x1
    b.hi 9f
    b 1b
2:  add x0, x0, #1
    b 1b
8:  add x0, x0, #1
    ret
9:  mov x0, #0
    ret

// ad_dup_val(x0=cur, x1=end, x2=depth, x3=STR *dup_out, x4=const uint8_t **next_out) -> 0 ok, 1 dup found, -1 err
.p2align 2
ad_dup_val:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]:  M_VEC keys (24)
    // [sp, #104..119]: STR unesc_key (16)
    mov x20, x1                     // end
    mov x21, x2                     // depth
    mov x22, x3                     // dup_out
    mov x23, x4                     // next_out
    cmp x21, #128
    b.hi .Ldv_err
    bl ad_skip_jws
    mov x19, x0                     // cur
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #'{'
    b.eq .Ldv_obj
    cmp w9, #'['
    b.eq .Ldv_arr
    cmp w9, #'"'
    b.eq .Ldv_str
    // Primitive token: scan until delimiter
1:  cmp x19, x20
    b.hs 2f
    ldrb w9, [x19]
    cmp w9, #' '
    b.eq 2f
    cmp w9, #9
    b.eq 2f
    cmp w9, #10
    b.eq 2f
    cmp w9, #13
    b.eq 2f
    cmp w9, #','
    b.eq 2f
    cmp w9, #']'
    b.eq 2f
    cmp w9, #'}'
    b.eq 2f
    add x19, x19, #1
    b 1b
2:  str x19, [x23]
    mov x0, #0
    b .Ldv_ret

.Ldv_str:
    mov x0, x19
    mov x1, x20
    bl ad_skip_jstr
    cbz x0, .Ldv_err
    str x0, [x23]
    mov x0, #0
    b .Ldv_ret

.Ldv_arr:
    add x0, x19, #1
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 3f
    add x19, x19, #1
    str x19, [x23]
    mov x0, #0
    b .Ldv_ret
3:  mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, x22
    add x4, sp, #120
    bl ad_dup_val
    cbnz x0, .Ldv_ret
    ldr x0, [sp, #120]
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq 31f
    cmp w9, #','
    b.ne .Ldv_err
    add x19, x19, #1
    b 3b
31: add x19, x19, #1
    str x19, [x23]
    mov x0, #0
    b .Ldv_ret

.Ldv_obj:
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    add x0, x19, #1
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.ne 4f
    add x19, x19, #1
    str x19, [x23]
    mov x0, #0
    b .Ldv_ret
4:  mov x0, x19
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    mov x24, x19                    // key start at '"'
    mov x0, x19
    mov x1, x20
    bl ad_skip_jstr
    cbz x0, .Ldv_err
    mov x25, x0                     // past closing '"'
    // Unescape key inner bytes [x24+1 .. x25-1]
    add x0, x24, #1
    sub x1, x25, x24
    sub x1, x1, #2
    add x2, sp, #104
    bl SYM(json_unescape)
    cbnz x0, .Ldv_err
    // Check if already in keys
    add x0, sp, #80
    add x1, sp, #104
    bl ad_strvec_has
    cbz x0, 41f
    ldp x9, x10, [sp, #104]
    stp x9, x10, [x22]
    str x25, [x23]                  // end of duplicate key string (past closing '"')
    mov x0, #1
    b .Ldv_ret
41: add x0, sp, #80
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [sp, #104]
    stp x9, x10, [x0]
    // Expect ':'
    mov x0, x25
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne .Ldv_err
    add x0, x19, #1
    mov x1, x20
    add x2, x21, #1
    mov x3, x22
    add x4, sp, #120
    bl ad_dup_val
    cbnz x0, .Ldv_ret
    ldr x0, [sp, #120]
    mov x1, x20
    bl ad_skip_jws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldv_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq 42f
    cmp w9, #','
    b.ne .Ldv_err
    add x19, x19, #1
    b 4b
42: add x19, x19, #1
    str x19, [x23]
    mov x0, #0
    b .Ldv_ret

.Ldv_err:
    mov x0, #-1
.Ldv_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ad_check_no_dup_keys(x0=p, x1=n, x2=dup_out[32]: STR key, u64 line, u64 col) -> 0 ok, 1 dup found, -1 err
.p2align 2
ad_check_no_dup_keys:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: next_out (ptr past closing '"' on dup)
    mov x19, x0                     // start
    mov x20, x2                     // dup_out (32B)
    add x1, x0, x1                  // end
    mov x3, x2                      // dup_out (STR at 0..15)
    mov x2, #0                      // depth
    add x4, sp, #32                 // next_out
    bl ad_dup_val
    cmp x0, #1
    b.ne 9f
    // Compute 1-indexed (line, col) of closing '"' at (next_out - 1)
    ldr x9, [sp, #32]
    sub x9, x9, #1                  // ptr to closing '"'
    mov x10, #1                     // line
    mov x11, #0                     // col (counts UTF-8 chars including closing '"')
    mov x12, x19
1:  cmp x12, x9
    b.hi 2f
    ldrb w13, [x12], #1
    cmp w13, #10
    b.ne 11f
    add x10, x10, #1
    mov x11, #0
    b 1b
11: and w14, w13, #0xC0
    cmp w14, #0x80
    b.eq 1b
    add x11, x11, #1
    b 1b
2:  str x10, [x20, #16]
    str x11, [x20, #24]
    mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_norm_opt_date(x0=STR *field) -> 0 ok, -1 err
.p2align 2
ad_norm_opt_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: DATE
    mov x19, x0
    ldp x0, x1, [x19]
    cbz x0, 8f
    cbz x1, 8f
    add x2, sp, #32
    bl SYM(date_read)
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    bl SYM(add_mg_fmt_rfc_z)
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_normalize_rec_dates(x0=M_REC *rec) -> 0 ok, -1 err
.p2align 2
ad_normalize_rec_dates:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: DATE
    mov x19, x0
    // created_at & updated_at
    ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x19, #I_CREATED_AT
    bl SYM(add_mg_fmt_rfc_z)

    ldr x9, [x19, #I_UPDATED_SEC]
    ldr w10, [x19, #I_UPDATED_NS]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x19, #I_UPDATED_AT
    bl SYM(add_mg_fmt_rfc_z)

    // Optional issue dates
    add x0, x19, #I_CLOSED_AT
    bl ad_norm_opt_date
    cbnz x0, 9f
    add x0, x19, #I_DUE_AT
    bl ad_norm_opt_date
    cbnz x0, 9f
    add x0, x19, #I_DEFER_UNTIL
    bl ad_norm_opt_date
    cbnz x0, 9f
    add x0, x19, #I_DELETED_AT
    bl ad_norm_opt_date
    cbnz x0, 9f
    add x0, x19, #I_COMPACTED_AT
    bl ad_norm_opt_date
    cbnz x0, 9f

    // Dep dates
    ldr x20, [x19, #I_DEPS]
    ldr w21, [x19, #I_NDEPS]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    mov x9, #DEP_SIZE
    madd x10, x22, x9, x20
    ldr x11, [x10, #D_CREATED_SEC]
    ldr w12, [x10, #D_CREATED_NS]
    str x11, [sp, #48]
    str w12, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x10, #D_CREATED_AT
    bl SYM(add_mg_fmt_rfc_z)
    add x22, x22, #1
    b 1b

2:  // Comment dates
    ldr x20, [x19, #I_COMMENTS]
    ldr w21, [x19, #I_NCOMMENTS]
    mov x22, #0
3:  cmp x22, x21
    b.hs 8f
    mov x9, #COMMENT_SIZE
    madd x10, x22, x9, x20
    ldr x11, [x10, #C_ORDER]
    ldr w12, [x10, #(C_ORDER + 8)]
    str x11, [sp, #48]
    str w12, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x10, #C_CREATED_AT
    bl SYM(add_mg_fmt_rfc_z)
    add x22, x22, #1
    b 3b

8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_without_place(x0, x1: the reader's error) -> the same without " at line 1 column N" at its end. `br` reads the line as a value first, and
// makes the issue out of that, where no place is known. Changes x9..x14
.p2align 2
ad_without_place:
    mov x9, x1
1:  cbz x9, 9f                      // the digits
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    sub w11, w11, #'0'
    cmp w11, #9
    b.hi 2f
    mov x9, x10
    b 1b
2:  cmp x9, x1
    b.eq 9f
    mov x12, #ad_e_place_len
    cmp x9, x12
    b.lo 9f
    sub x9, x9, x12
    ADDR x13, ad_e_place
    add x14, x0, x9
3:  sub x12, x12, #1
    ldrb w10, [x14, x12]
    ldrb w11, [x13, x12]
    cmp w10, w11
    b.ne 9f
    cbnz x12, 3b
    mov x1, x9
9:  ret


// ad_strict_issue(x0=AD_CTX *ad, x1=line_p, x2=line_n, x3=line_no, x4=M_REC **out) -> 0 ok, >0 emitted err, NOT_MINE
.p2align 2
ad_strict_issue:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  JSONV root (24)
    // [sp, #120..151]: JSONV_ERR jerr (32)
    // [sp, #152..167]: STR tmp1 / dup_key
    // [sp, #168..183]: STR line_str
    // [sp, #184..263]: SALVAGE sg (80)
    mov x19, x0                     // ad
    mov x20, x1                     // line_p
    mov x21, x2                     // line_n
    mov x22, x3                     // line_no
    mov x23, x4                     // out M_REC**
    stp x20, x21, [sp, #168]

    // 1. Check duplicate JSON keys before jsonv_parse (which dedups)
    // Use [sp, #120..151] (32B, reused before jsonv_parse) for dup_out {STR key, line, col}
    mov x0, x20
    mov x1, x21
    add x2, sp, #120
    bl ad_check_no_dup_keys
    cmp x0, #1
    b.ne 1f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bad_json1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp
    AD_PUT ad_e_dup_key1
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    AD_PUT ad_e_dup_key2
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    AD_PUT ad_s_col_sp
    ldr x0, [sp, #144]
    bl SYM(out_u64)
    mov x0, x24
    bl ad_err_cfg_from
    b .Lsi_ret

1:  // 2. Parse JSON via jsonv_parse
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    add x3, sp, #120
    bl SYM(jsonv_parse)
    cbz x0, 2f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bad_json1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    mov x0, x24
    bl ad_err_cfg_from
    b .Lsi_ret

2:  // 3. Must be a JSON object
    ldr x9, [sp, #96]
    cmp x9, #JV_OBJECT
    b.eq 3f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_must_obj1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_must_obj2
    mov x0, x24
    bl ad_err_cfg_from
    b .Lsi_ret

3:  // 4. Refuse unknown issue fields
    ldp x24, x25, [sp, #104]        // JSONV_KV *entries, count
    mov x26, #0
31: cmp x26, x25
    b.hs 4f
    mov x9, #40
    madd x27, x26, x9, x24
    ldp x0, x1, [x27]
    ADDR x2, ad_issue_fields
    bl ad_in_packed
    cbnz x0, 32f
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_unk1
    AD_PUT ad_s_issue_role
    AD_PUT ad_e_unk2
    ldp x0, x1, [x27]
    bl SYM(out_bytes)
    AD_PUT ad_e_unk3
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x28
    bl ad_err_cfg_from
    b .Lsi_ret
32: add x26, x26, #1
    b 31b

4:  // 5. Refuse ignored field 'content_hash'
    add x0, sp, #96
    ADDR x1, ad_fk_chash
    mov x2, #ad_fk_chash_len
    bl SYM(jsonv_get)
    cbz x0, 5f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_ign_ch1
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x24
    bl ad_err_cfg_from
    b .Lsi_ret

5:  // 6. Run jsonl_check on this single line to match exact serde Issue deserialization + IssueValidator
    add x0, sp, #184
    mov x1, #SG_SIZE
    bl ad_memzero
    add x0, sp, #168
    add x1, sp, #184
    mov x2, #JC_SALVAGE
    bl SYM(jsonl_check)
    tbnz x0, #63, .Lsi_nm
    ldr x9, [sp, #(184 + SG_NREJECTED)]
    cbz x9, 6f
    ldr x24, [sp, #(184 + SG_REJECTED)]
    ldr x10, [x24, #SGR_KIND]
    cmp x10, #SGK_NOT_ISSUE
    b.ne 6f
    // Serde issue parse error
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bad_iss1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp
    ldp x0, x1, [x24, #SGR_ERROR]
    bl ad_without_place
    bl SYM(out_bytes)
    mov x0, x25
    bl ad_err_cfg_from
    b .Lsi_ret

6:  // 7. Parse into M_REC via add_mg_parse_merge_line
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl SYM(add_mg_parse_merge_line)
    cbz x0, 61f
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bad_iss1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp
    AD_PUT ad_s_bad_date
    mov x0, x25
    bl ad_err_cfg_from
    b .Lsi_ret
61: ldr x24, [x23]                  // M_REC *rec

    // 8. Check strict status (if present: string & no lossy normalization)
    add x0, sp, #96
    ADDR x1, ad_fk_status
    mov x2, #ad_fk_status_len
    bl SYM(jsonv_get)
    cbz x0, 7f
    mov x25, x0
    ldr x9, [x25]
    cmp x9, #JV_STR
    b.eq 62f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_req_str1
    AD_PUT ad_fk_status
    AD_PUT ad_e_req_str2
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret
62: ldp x0, x1, [x25, #8]
    ldp x2, x3, [x24, #I_STATUS]
    bl SYM(add_mg_str_eq)
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_norm_st1
    ldp x0, x1, [x25, #8]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_mid1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_norm_mid2
    ldp x0, x1, [x24, #I_STATUS]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_end
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret

7:  // 9. Check strict issue_type (if present: string & no lossy normalization)
    add x0, sp, #96
    ADDR x1, ad_fk_type
    mov x2, #ad_fk_type_len
    bl SYM(jsonv_get)
    cbz x0, 8f
    mov x25, x0
    ldr x9, [x25]
    cmp x9, #JV_STR
    b.eq 72f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_req_str1
    AD_PUT ad_fk_type
    AD_PUT ad_e_req_str2
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret
72: ldp x0, x1, [x25, #8]
    ldp x2, x3, [x24, #I_TYPE]
    bl SYM(add_mg_str_eq)
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_norm_tp1
    ldp x0, x1, [x25, #8]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_mid1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_norm_mid2
    ldp x0, x1, [x24, #I_TYPE]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_end
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret

8:  // 10. Check external_ref (if string: non-empty and trimmed)
    add x0, sp, #96
    ADDR x1, ad_fk_extref
    mov x2, #ad_fk_extref_len
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x25, x26, [x0, #8]
    cbz x26, 81f
    stp x25, x26, [sp, #152]
    add x0, sp, #152
    bl SYM(text_trim)
    ldp x9, x10, [sp, #152]
    cmp x10, x26
    b.eq 9f
81: ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_ext_bl1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_ext_bl2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_ext_bl3
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret

9:  // 11. Check all 18 unempty optional string fields
    ADDR x25, ad_unempty_fields
91: ldrb w26, [x25]
    cbz w26, 10f
    add x27, x25, #1
    add x0, sp, #96
    mov x1, x27
    mov x2, x26
    bl SYM(jsonv_get)
    cbz x0, 92f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 92f
    ldr x10, [x0, #16]
    cbnz x10, 92f
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_unemp1
    mov x0, x27
    mov x1, x26
    bl SYM(out_bytes)
    AD_PUT ad_e_unemp2
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_ext_bl2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_unemp3
    mov x0, x28
    bl ad_err_cfg_from
    b .Lsi_ret
92: add x25, x25, #1
    add x25, x25, x26
    b 91b

10: // 12. Check agent_context (if string: duplicate-free & canonical JSON)
    add x0, sp, #96
    ADDR x1, ad_fk_actx
    mov x2, #ad_fk_actx_len
    bl SYM(jsonv_get)
    cbz x0, 11f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 11f
    ldp x25, x26, [x0, #8]
    mov x0, x25
    mov x1, x26
    add x2, sp, #120
    bl ad_check_no_dup_keys
    cmp x0, #1
    b.ne 101f
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_actx1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_ext_bl2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_actx_dup
    AD_PUT ad_e_dup_key1
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    AD_PUT ad_e_dup_key2
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    AD_PUT ad_s_col_sp
    ldr x0, [sp, #144]
    bl SYM(out_u64)
    mov x0, x28
    bl ad_err_cfg_from
    b .Lsi_ret
101: mov x0, x25
    mov x1, x26
    add x2, sp, #152
    add x3, sp, #120
    bl SYM(jsonv_canonical)
    cbz x0, 102f
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_actx1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_ext_bl2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_actx_dup
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    mov x0, x28
    bl ad_err_cfg_from
    b .Lsi_ret
102: ldp x0, x1, [sp, #152]
    mov x2, x25
    mov x3, x26
    bl SYM(add_mg_str_eq)
    cbnz x0, 11f
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_actx1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_ext_bl2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_actx_can
    mov x0, x28
    bl ad_err_cfg_from
    b .Lsi_ret

11: // 13. Check dependencies array strictly (object, allowlist, type string + no lossy norm, non-blank metadata)
    add x0, sp, #96
    ADDR x1, ad_fk_deps
    mov x2, #ad_fk_deps_len
    bl SYM(jsonv_get)
    cbz x0, 12f
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne 12f
    ldp x25, x26, [x0, #8]          // JSONV *elems, count
    mov x27, #0                     // idx
111: cmp x27, x26
    b.hs 12f
    mov x9, #24
    madd x28, x27, x9, x25          // JSONV *dep_obj
    ldr x9, [x28]
    cmp x9, #JV_OBJECT
    b.eq 112f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_dep_obj1
    mov x0, x27
    bl SYM(out_u64)
    AD_PUT ad_e_at_line
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_obj_end
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
112: // Check dep allowlist
    ldp x9, x10, [x28, #8]          // JSONV_KV *entries, count
    str x9, [sp, #152]
    str x10, [sp, #160]
    mov x20, #0
113: ldr x10, [sp, #160]
    cmp x20, x10
    b.hs 114f
    ldr x9, [sp, #152]
    mov x11, #40
    madd x21, x20, x11, x9
    ldp x0, x1, [x21]
    ADDR x2, ad_dep_fields
    bl ad_in_packed
    cbnz x0, 1135f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_unk1
    AD_PUT ad_s_dep_role
    AD_PUT ad_e_unk2
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    AD_PUT ad_e_unk3
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
1135: add x20, x20, #1
    b 113b
114: // Check dep 'type'
    mov x0, x28
    ADDR x1, ad_fk_dtype
    mov x2, #ad_fk_dtype_len
    bl SYM(jsonv_get)
    cbnz x0, 1141f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_dep_obj1
    mov x0, x27
    bl SYM(out_u64)
    AD_PUT ad_e_at_line
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_dep_mt
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
1141: mov x20, x0
    ldr x9, [x20]
    cmp x9, #JV_STR
    b.eq 1142f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_req_str1
    AD_PUT ad_fk_dtype
    AD_PUT ad_e_req_str2
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
1142: // Compare raw dep type vs rec->deps[idx].D_TYPE
    ldr x9, [x24, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x21, x27, x10, x9
    ldp x0, x1, [x20, #8]
    ldp x2, x3, [x21, #D_TYPE]
    bl SYM(add_mg_str_eq)
    cbnz x0, 115f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_norm_dt1
    ldp x0, x1, [x20, #8]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_mid1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_norm_mid2
    ldp x0, x1, [x21, #D_TYPE]
    bl SYM(out_bytes)
    AD_PUT ad_e_norm_end
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
115: // Check dep 'metadata' if string -> must not be blank
    mov x0, x28
    ADDR x1, ad_fk_dmeta
    mov x2, #ad_fk_dmeta_len
    bl SYM(jsonv_get)
    cbz x0, 116f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 116f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [sp, #152]
    add x0, sp, #152
    bl SYM(text_trim)
    ldr x10, [sp, #160]
    cbnz x10, 116f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_dep_bm1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_dep_bm2
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
116: add x27, x27, #1
    b 111b

12: // 14. Check comments array allowlist
    add x0, sp, #96
    ADDR x1, ad_fk_cmts
    mov x2, #ad_fk_cmts_len
    bl SYM(jsonv_get)
    cbz x0, 13f
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne 13f
    ldp x25, x26, [x0, #8]
    mov x27, #0
121: cmp x27, x26
    b.hs 13f
    mov x9, #24
    madd x28, x27, x9, x25
    ldr x9, [x28]
    cmp x9, #JV_OBJECT
    b.eq 122f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_cmt_obj1
    mov x0, x27
    bl SYM(out_u64)
    AD_PUT ad_e_at_line
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_obj_end
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
122: ldp x9, x10, [x28, #8]
    str x9, [sp, #152]
    str x10, [sp, #160]
    mov x20, #0
123: ldr x10, [sp, #160]
    cmp x20, x10
    b.hs 124f
    ldr x9, [sp, #152]
    mov x11, #40
    madd x21, x20, x11, x9
    ldp x0, x1, [x21]
    ADDR x2, ad_cmt_fields
    bl ad_in_packed
    cbnz x0, 1235f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_unk1
    AD_PUT ad_s_cmt_role
    AD_PUT ad_e_unk2
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    AD_PUT ad_e_unk3
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x19
    bl ad_err_cfg_from
    b .Lsi_ret
1235: add x20, x20, #1
    b 123b
124: add x27, x27, #1
    b 121b

13: // 15. Check IssueValidator result from Step 6 + strict updated_at < created_at check
    // (jsonl_check normalizes updated_at = max(updated_at, created_at) before validate, so check raw dates here!)
    ldr x0, [x24, #I_UPDATED_SEC]
    ldr w1, [x24, #I_UPDATED_NS]
    ldr x2, [x24, #I_CREATED_SEC]
    ldr w3, [x24, #I_CREATED_NS]
    bl SYM(add_mg_date_cmp)
    cmp x0, #0
    cset x27, lt                    // x27 = 1 if updated_at < created_at

    mov x25, #0                     // SGR* if SGK_NOT_VALID
    ldr x9, [sp, #(184 + SG_NREJECTED)]
    cbz x9, 130f
    ldr x10, [sp, #(184 + SG_REJECTED)]
    ldr x11, [x10, #SGR_KIND]
    cmp x11, #SGK_NOT_VALID
    b.ne 130f
    mov x25, x10
130: orr x9, x27, x25
    cbz x9, 14f

    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_val1
    ldp x0, x1, [x24, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_at_line
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp

    cbnz x25, 131f
    // Only updated_at < created_at
    AD_PUT ad_e_upd_bef
    b 138f
131: cbnz x27, 132f
    // Only SGR_ERROR
    ldp x0, x1, [x25, #SGR_ERROR]
    bl SYM(out_bytes)
    b 138f
132: // Both: splice "updated_at: cannot be before created_at" before "estimated_minutes:" or "closed_at:", else at end
    ldp x20, x21, [x25, #SGR_ERROR] // p, len
    mov x28, #0                     // scan idx
133: cmp x28, x21
    b.hs 136f
    sub x9, x21, x28
    mov x10, #ad_e_est_pfx_len
    cmp x9, x10
    b.lo 134f
    add x0, x20, x28
    ADDR x1, ad_e_est_pfx
    mov x2, #ad_e_est_pfx_len
    bl SYM(k_equal)
    cbnz x0, 135f
134: sub x9, x21, x28
    mov x10, #ad_e_cls_pfx_len
    cmp x9, x10
    b.lo 1345f
    add x0, x20, x28
    ADDR x1, ad_e_cls_pfx
    mov x2, #ad_e_cls_pfx_len
    bl SYM(k_equal)
    cbnz x0, 135f
1345: add x28, x28, #1
    b 133b
135: // Found split point at x28!
    cbz x28, 1355f
    mov x0, x20
    mov x1, x28
    bl SYM(out_bytes)
1355: AD_PUT ad_e_upd_bef
    AD_PUT ad_csp
    add x0, x20, x28
    sub x1, x21, x28
    bl SYM(out_bytes)
    b 138f
136: mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    AD_PUT ad_csp
    AD_PUT ad_e_upd_bef
138: mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret

14: // 16. Normalize dates to canonical Z format and canonicalize additive storage fields
    mov x0, x24
    bl ad_normalize_rec_dates
    cbz x0, 141f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bad_iss1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_e_col_sp
    AD_PUT ad_s_bad_date
    mov x0, x26
    bl ad_err_cfg_from
    b .Lsi_ret
141: mov x0, x24
    bl SYM(add_mg_canonicalize_rec)
    mov x0, #0
    b .Lsi_ret
.Lsi_nm:
    mov x0, #NOT_MINE
.Lsi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// ad_emit_issues_json(x0=const M_VEC *recs of M_REC *, x1=STR *out_json): emits {"id":issue_json,...}
.p2align 2
ad_emit_issues_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    mov x23, #0
1:  cmp x23, x20
    b.hs 2f
    cbz x23, 11f
    AD_PUT_C ','
11: ldr x10, [x19, x23, lsl #3]
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldr x0, [x19, x23, lsl #3]
    mov x1, #1
    bl SYM(add_mg_serde_issue_json)
    add x23, x23, #1
    b 1b
2:  AD_PUT_C '}'
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_load_source(x0=AD_CTX *ad, x1=const char *src_path, x2=int64_t locked_fd) -> 0 ok, >0 emitted err, NOT_MINE
.p2align 2
ad_load_source:
    sub sp, sp, #(224 + 2 * STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR line_str
    // [sp, #112..127]: DATE mtime_d
    // [sp, #128..143]: STR tmp_json
    // [sp, #144..151]: M_REC *parsed
    // [sp, #152..159]: own_fd (1 if opened here)
    // [sp, #160..167]: fd
    // [sp, #168..175]: saved_content_mark
    // [sp, #224..]:    STAT_STRUCT st1, STAT_STRUCT st2
    mov x19, x0                     // ad
    mov x20, x1                     // src_path
    mov x21, x2                     // locked_fd
    str xzr, [sp, #152]
    cmp x21, #0
    b.ge 1f
    mov x0, x20
    NUMBER x1, (O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lls_nm
    mov x21, x0
    mov x9, #1
    str x9, [sp, #152]
1:  str x21, [sp, #160]

    // fstat before read
    mov x0, x21
    add x1, sp, #224
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lls_nm_close
    ldr x22, [sp, #(224 + STAT_SIZE_OFF)] // file size
    str x22, [x19, #AD_SRC_SIZE]
    add x0, x22, #16
    bl SYM(arena_alloc)
    mov x23, x0                     // raw buf
    mov x24, #0                     // bytes read
2:  cmp x24, x22
    b.hs 3f
    mov x0, x21
    add x1, x23, x24
    sub x2, x22, x24
    mov x3, x24
    bl SYM(sys_pread)
    tbnz x0, #63, .Lls_nm_close
    cbz x0, 25f                     // short read -> drift!
    add x24, x24, x0
    b 2b
25: // Drift detected (file shrank)
    ldr x9, [sp, #152]
    cbz x9, 26f
    str xzr, [sp, #152]
    ldr x0, [sp, #160]
    bl SYM(sys_close)
26: ADDR x0, ad_e_src_drift
    mov x1, #ad_e_src_drift_len
    bl SYM(error_sync_conflict)
    b .Lls_ret

3:  // fstat after read & verify dev, ino, size, mtime_sec, mtime_ns unchanged
    mov x0, x21
    add x1, sp, #(224 + STAT_STRUCT)
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lls_nm_close
    ldr x9, [sp, #152]
    cbz x9, 31f
    str xzr, [sp, #152]
    ldr x0, [sp, #160]
    bl SYM(sys_close)
31: add x9, sp, #224
    add x10, sp, #(224 + STAT_STRUCT)
    AD_LOAD_DEV x11, x9
    AD_LOAD_DEV x12, x10
    cmp x11, x12
    b.ne 35f
    ldr x11, [x9, #STAT_INO_OFF]
    ldr x12, [x10, #STAT_INO_OFF]
    cmp x11, x12
    b.ne 35f
    ldr x11, [x9, #STAT_SIZE_OFF]
    ldr x12, [x10, #STAT_SIZE_OFF]
    cmp x11, x12
    b.ne 35f
    ldr x11, [x9, #STAT_MTIME_OFF]
    ldr x12, [x10, #STAT_MTIME_OFF]
    cmp x11, x12
    b.ne 35f
    ldr x11, [x9, #(STAT_MTIME_OFF + 8)]
    ldr x12, [x10, #(STAT_MTIME_OFF + 8)]
    cmp x11, x12
    b.eq 4f
35: ADDR x0, ad_e_src_drift
    mov x1, #ad_e_src_drift_len
    bl SYM(error_sync_conflict)
    b .Lls_ret

4:  // Save raw, mtime, raw_sha256
    stp x23, x22, [x19, #AD_SRC_RAW]
    ldr x9, [sp, #(224 + STAT_MTIME_OFF)]
    ldr x10, [sp, #(224 + STAT_MTIME_OFF + 8)]
    str x9, [x19, #AD_SRC_MT_SEC]
    str x10, [x19, #AD_SRC_MT_NS]
    str x9, [sp, #112]
    str w10, [sp, #120]
    str wzr, [sp, #124]
    add x0, sp, #112
    add x1, x19, #AD_SRC_MTIME
    bl SYM(add_mg_fmt_rfc_plus)
    mov x0, x23
    mov x1, x22
    add x2, x19, #AD_SRC_RAW_SHA
    bl SYM(add_mg_wt_sha256_hex)

5:  // Parse each line strictly (UTF-8 per line) & accumulate normalized content buffer for source_content_sha256
    add x0, x22, #16
    bl SYM(arena_alloc)
    mov x24, x0                     // content_buf
    mov x25, #0                     // content_len
    mov x26, x23                    // cur
    add x27, x23, x22               // end
    mov x28, #0                     // line_no
51: cmp x26, x27
    b.hs 6f
    add x28, x28, #1
    mov x20, x26                    // line start
52: cmp x26, x27
    b.hs 53f
    ldrb w9, [x26]
    cmp w9, #10
    b.eq 525f
    add x26, x26, #1
    b 52b
525: mov x9, x26
    add x26, x26, #1
    b 535f
53: mov x9, x26
535: sub x10, x9, x20
    stp x20, x10, [sp, #96]
    mov x0, x20
    mov x1, x10
    bl SYM(k_utf8)
    cbnz x0, 536f
    ADDR x0, ad_e_utf8
    mov x1, #ad_e_utf8_len
    bl SYM(error_io)
    b .Lls_ret
536: add x0, sp, #96
    bl ad_trim_ascii
    ldp x20, x21, [sp, #96]
    cbz x21, 51b
    // Append trimmed + '\n' to content_buf
    add x0, x24, x25
    mov x1, x20
    mov x2, x21
    bl ad_memcpy
    add x25, x25, x21
    mov w9, #10
    strb w9, [x24, x25]
    add x25, x25, #1
    // Strict parse issue
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x28
    add x4, sp, #144
    bl ad_strict_issue
    cbnz x0, .Lls_ret
    // Check duplicate issue ID in AD_SRC_ISSUES
    ldr x21, [sp, #144]             // M_REC *rec
    add x0, x19, #AD_SRC_ISSUES
    mov x1, x21                     // &rec->I_ID
    bl ad_rec_find
    cbz x0, 54f
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_dup_id1
    ldp x0, x1, [x21, #I_ID]
    bl SYM(out_bytes)
    AD_PUT ad_e_dup_id2
    mov x0, x28
    bl SYM(out_u64)
    mov x0, x25
    bl ad_err_cfg_from
    b .Lls_ret
54: // Push rec to AD_SRC_ISSUES and (id, trimmed_line) to AD_SRC_ROWS
    add x0, x19, #AD_SRC_ISSUES
    mov x1, #8
    bl SYM(add_mg_vec_push)
    str x21, [x0]
    add x0, x19, #AD_SRC_ROWS
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x21, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0, #MKV_V]
    b 51b

6:  // Compute source_content_sha256, sort AD_SRC_ISSUES, compute source_storage_projection_sha256
    mov x0, x24
    mov x1, x25
    add x2, x19, #AD_SRC_CNT_SHA
    bl SYM(add_mg_wt_sha256_hex)
    add x0, x19, #AD_SRC_ISSUES
    bl ad_sort_recs
    add x0, x19, #AD_SRC_ISSUES
    add x1, sp, #128
    bl ad_emit_issues_json
    ldp x0, x1, [sp, #128]
    add x2, x19, #AD_SRC_PROJ_SHA
    bl SYM(add_mg_wt_sha256_hex)
    mov x0, #0
    b .Lls_ret

.Lls_nm_close:
    ldr x9, [sp, #152]
    cbz x9, .Lls_nm
    str xzr, [sp, #152]
    ldr x0, [sp, #160]
    bl SYM(sys_close)
.Lls_nm:
    mov x0, #NOT_MINE
.Lls_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + 2 * STAT_STRUCT)
    ret


// ============================================================================
// SECTION 3: Scalar/Relation Diffs, Conflict Engine, Comparison, Cycles, Caches
// ============================================================================
RODATA
TEXT_LIT ad_dj_iid,        "{\"issue_id\":"
TEXT_LIT ad_dj_dep,        ",\"depends_on_id\":"
TEXT_LIT ad_dj_type,       ",\"type\":"
TEXT_LIT ad_dj_cat,        ",\"created_at\":"
TEXT_LIT ad_dj_cby,        ",\"created_by\":"
TEXT_LIT ad_dj_meta,       ",\"metadata\":"
TEXT_LIT ad_dj_thr,        ",\"thread_id\":"
TEXT_LIT ad_cj_id,         "{\"id\":"
TEXT_LIT ad_cj_iid,        ",\"issue_id\":"
TEXT_LIT ad_cj_auth,       ",\"author\":"
TEXT_LIT ad_cj_text,       ",\"text\":"
TEXT_LIT ad_cj_cat,        ",\"created_at\":"
TEXT_LIT ad_el_lbl,        "[\"label\","
TEXT_LIT ad_el_dep,        "[\"dependency\","
TEXT_LIT ad_el_cmt,        "[\"comment\","

TEXT

// ad_emit_dep_json(x0=const DEP *d): emits canonical Dependency JSON to out buffer
.p2align 2
ad_emit_dep_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT ad_dj_iid
    ldp x0, x1, [x19, #D_ISSUE_ID]
    bl SYM(out_quoted)
    AD_PUT ad_dj_dep
    ldp x0, x1, [x19, #D_TARGET]
    bl SYM(out_quoted)
    AD_PUT ad_dj_type
    ldp x0, x1, [x19, #D_TYPE]
    bl SYM(out_quoted)
    AD_PUT ad_dj_cat
    ldp x0, x1, [x19, #D_CREATED_AT]
    bl SYM(out_quoted)
    AD_PUT ad_dj_cby
    ldp x0, x1, [x19, #D_CREATED_BY]
    cbnz x0, 1f
    ADDR x0, ad_import
    mov x1, #ad_import_len
1:  bl SYM(out_quoted)
    AD_PUT ad_dj_meta
    ldp x0, x1, [x19, #D_METADATA]
    cbnz x0, 2f
    ADDR x0, ad_empty_obj
    mov x1, #ad_empty_obj_len
2:  bl SYM(out_quoted)
    AD_PUT ad_dj_thr
    ldp x0, x1, [x19, #D_THREAD]
    cbnz x0, 3f
    ADDR x0, ad_dot
    mov x1, #0
3:  bl SYM(out_quoted)
    AD_PUT_C '}'
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_emit_cmt_json(x0=const COMMENT *c, x1=uint64_t zero_id): emits canonical Comment JSON
.p2align 2
ad_emit_cmt_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    AD_PUT ad_cj_id
    cbnz x20, 1f
    ldr x0, [x19, #C_GIVEN]
    b 2f
1:  mov x0, #0
2:  bl SYM(out_i64)
    AD_PUT ad_cj_iid
    ldp x0, x1, [x19, #C_ISSUE_ID]
    bl SYM(out_quoted)
    AD_PUT ad_cj_auth
    ldp x0, x1, [x19, #C_AUTHOR]
    bl SYM(out_quoted)
    AD_PUT ad_cj_text
    ldp x0, x1, [x19, #C_TEXT]
    bl SYM(out_quoted)
    AD_PUT ad_cj_cat
    ldp x0, x1, [x19, #C_CREATED_AT]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_cmt_cmp_unnum(x0=const COMMENT *a, x1=const COMMENT *b) -> <0, 0, >0 (ignoring comment id)
.p2align 2
ad_cmt_cmp_unnum:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #C_ISSUE_ID
    add x1, x20, #C_ISSUE_ID
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    ldr x0, [x19, #C_ORDER]
    ldr w1, [x19, #(C_ORDER + 8)]
    ldr x2, [x20, #C_ORDER]
    ldr w3, [x20, #(C_ORDER + 8)]
    bl SYM(add_mg_date_cmp)
    cbnz x0, 9f
    add x0, x19, #C_AUTHOR
    add x1, x20, #C_AUTHOR
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    add x0, x19, #C_TEXT
    add x1, x20, #C_TEXT
    bl SYM(add_mg_str_cmp)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_unnumbered_cmts(x0=const M_REC *rec, x1=COMMENT **out_arr, x2=uint64_t *out_n): copies & sorts comments with id=0
.p2align 2
ad_unnumbered_cmts:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // rec
    mov x20, x1                     // out_arr
    mov x21, x2                     // out_n
    ldr w22, [x19, #I_NCOMMENTS]
    str x22, [x21]
    cbnz x22, 1f
    str xzr, [x20]
    b 9f
1:  mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [x20]
    ldr x1, [x19, #I_COMMENTS]
    mov x9, #COMMENT_SIZE
    mul x2, x22, x9
    bl ad_memcpy
    // Zero C_GIVEN on all copies
    mov x24, #0
2:  cmp x24, x22
    b.hs 3f
    mov x9, #COMMENT_SIZE
    madd x10, x24, x9, x23
    str xzr, [x10, #C_GIVEN]
    add x24, x24, #1
    b 2b
3:  // Insertion sort by ad_cmt_cmp_unnum
    cmp x22, #2
    b.lo 9f
    mov x0, #COMMENT_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // tmp COMMENT
    mov x24, #1
4:  cmp x24, x22
    b.hs 9f
    mov x19, x24
5:  cbz x19, 6f
    sub x9, x19, #1
    mov x10, #COMMENT_SIZE
    madd x0, x9, x10, x23
    madd x1, x19, x10, x23
    bl ad_cmt_cmp_unnum
    cmp x0, #0
    b.le 6f
    // Swap [x19-1] and [x19]
    sub x9, x19, #1
    mov x10, #COMMENT_SIZE
    madd x20, x9, x10, x23
    madd x21, x19, x10, x23
    mov x0, x25
    mov x1, x20
    mov x2, #COMMENT_SIZE
    bl ad_memcpy
    mov x0, x20
    mov x1, x21
    mov x2, #COMMENT_SIZE
    bl ad_memcpy
    mov x0, x21
    mov x1, x25
    mov x2, #COMMENT_SIZE
    bl ad_memcpy
    sub x19, x19, #1
    b 5b
6:  add x24, x24, #1
    b 4b
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_emit_relations_json(x0=const M_REC *rec, x1=uint64_t unnumbered, x2=STR *out)
.p2align 2
ad_emit_relations_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: COMMENT *cmts, u64 ncmts
    mov x19, x0                     // rec
    mov x20, x1                     // unnumbered
    mov x21, x2                     // out
    cbz x20, 1f
    mov x0, x19
    add x1, sp, #64
    add x2, sp, #72
    bl ad_unnumbered_cmts
    b 2f
1:  ldr x9, [x19, #I_COMMENTS]
    ldr w10, [x19, #I_NCOMMENTS]
    stp x9, x10, [sp, #64]
2:  ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    // labels
    ldr x0, [x19, #I_LABELS]
    ldr w1, [x19, #I_NLABELS]
    bl ad_out_str_arr
    AD_PUT_C ','
    // deps
    AD_PUT_C '['
    ldr x23, [x19, #I_DEPS]
    ldr w24, [x19, #I_NDEPS]
    mov x19, #0
3:  cmp x19, x24
    b.hs 4f
    cbz x19, 31f
    AD_PUT_C ','
31: mov x9, #DEP_SIZE
    madd x0, x19, x9, x23
    bl ad_emit_dep_json
    add x19, x19, #1
    b 3b
4:  AD_PUT_C ']'
    AD_PUT_C ','
    // comments
    AD_PUT_C '['
    ldp x23, x24, [sp, #64]
    mov x19, #0
5:  cmp x19, x24
    b.hs 6f
    cbz x19, 51f
    AD_PUT_C ','
51: mov x9, #COMMENT_SIZE
    madd x0, x19, x9, x23
    mov x1, x20
    bl ad_emit_cmt_json
    add x19, x19, #1
    b 5b
6:  AD_PUT_C ']'
    AD_PUT_C ']'
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_scalar_json(x0=const M_REC *rec, x1=uint64_t include_srp, x2=STR *out)
.p2align 2
ad_scalar_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // rec
    mov x20, x1                     // include_srp (0 or 1)
    mov x21, x2                     // out
    mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x19
    mov x2, #MR_SIZE
    bl ad_memcpy
    str wzr, [x22, #I_NLABELS]
    str wzr, [x22, #I_NDEPS]
    str wzr, [x22, #I_NCOMMENTS]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    mov x0, x22
    mov x1, x20
    bl SYM(add_mg_serde_issue_json)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_is_rels_alike(x0=const M_REC *a, x1=const M_REC *b) -> 1 if equal else 0
.p2align 2
ad_is_rels_alike:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: STR ja, [sp, #48..63]: STR jb
    mov x19, x1
    mov x1, #1
    add x2, sp, #32
    bl ad_emit_relations_json
    mov x0, x19
    mov x1, #1
    add x2, sp, #48
    bl ad_emit_relations_json
    ldp x0, x1, [sp, #32]
    ldp x2, x3, [sp, #48]
    bl SYM(add_mg_str_eq)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_is_alike(x0=const M_REC *a, x1=const M_REC *b) -> 1 if semantically equal (ignoring source_repo_path)
.p2align 2
ad_is_alike:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR sa, [sp, #48..63]: STR sb
    mov x19, x0
    mov x20, x1
    mov x1, #0                      // exclude source_repo_path
    add x2, sp, #32
    bl ad_scalar_json
    mov x0, x20
    mov x1, #0
    add x2, sp, #48
    bl ad_scalar_json
    ldp x0, x1, [sp, #32]
    ldp x2, x3, [sp, #48]
    bl SYM(add_mg_str_eq)
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl ad_is_rels_alike
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_scalar_diff(x0=const M_REC *before, x1=const M_REC *after, x2=AD_SDIFF *out)
.p2align 2
ad_scalar_diff:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR bef_json
    // [sp, #112..127]: STR aft_json
    // [sp, #128..151]: JSONV jv_bef (24)
    // [sp, #152..175]: JSONV jv_aft (24)
    // [sp, #176..207]: JSONV_ERR jerr (32)
    // [sp, #208..231]: M_VEC names (24) of STR
    // [sp, #232..247]: STR s1
    // [sp, #248..263]: STR s2
    mov x19, x0                     // before
    mov x20, x1                     // after
    mov x21, x2                     // out AD_SDIFF*
    mov x0, x21
    mov x1, #SD_SIZE
    bl ad_memzero
    stp xzr, xzr, [sp, #208]
    str xzr, [sp, #224]

    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x21, #SD_ID]
    mov x0, x19
    mov x1, #1
    add x2, sp, #96
    bl ad_scalar_json
    mov x0, x20
    mov x1, #1
    add x2, sp, #112
    bl ad_scalar_json
    ldp x0, x1, [sp, #96]
    add x2, x21, #SD_BEFORE_SHA
    bl SYM(add_mg_wt_sha256_hex)
    ldp x0, x1, [sp, #112]
    add x2, x21, #SD_AFTER_SHA
    bl SYM(add_mg_wt_sha256_hex)

    ldp x0, x1, [sp, #96]
    add x2, sp, #128
    add x3, sp, #176
    bl SYM(jsonv_parse)
    ldp x0, x1, [sp, #112]
    add x2, sp, #152
    add x3, sp, #176
    bl SYM(jsonv_parse)

    // Collect all keys from jv_bef and jv_aft
    ldp x22, x23, [sp, #136]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #40
    madd x25, x24, x9, x22
    add x0, sp, #208
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x25]
    stp x9, x10, [x0]
    add x24, x24, #1
    b 1b
2:  ldp x22, x23, [sp, #160]
    mov x24, #0
3:  cmp x24, x23
    b.hs 4f
    mov x9, #40
    madd x25, x24, x9, x22
    add x0, sp, #208
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x25]
    stp x9, x10, [x0]
    add x24, x24, #1
    b 3b
4:  add x0, sp, #208
    bl ad_strvec_dedup

    // Compare each sorted key and build diff items JSON array in arena via M_VEC of STR (items)
    // Simpler: store each diff entry's serialized JSON item into a local M_VEC, then emit [...]!
    // Reuse [sp, #176..199] (was jerr) as M_VEC diff_items of STR!
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    ldp x22, x23, [sp, #(208 + MV_P)]
    mov x24, #0
5:  cmp x24, x23
    b.hs 6f
    add x25, x22, x24, lsl #4       // &key STR
    // s1
    add x0, sp, #128
    ldp x1, x2, [x25]
    bl SYM(jsonv_get)
    cbnz x0, 51f
    ADDR x9, ad_null
    mov x10, #4
    stp x9, x10, [sp, #232]
    b 52f
51: mov x26, x0
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    mov x0, x26
    bl SYM(jsonv_write)
    mov x0, x27
    add x1, sp, #232
    bl SYM(out_taken)
52: // s2
    add x0, sp, #152
    ldp x1, x2, [x25]
    bl SYM(jsonv_get)
    cbnz x0, 53f
    ADDR x9, ad_null
    mov x10, #4
    stp x9, x10, [sp, #248]
    b 54f
53: mov x26, x0
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    mov x0, x26
    bl SYM(jsonv_write)
    mov x0, x27
    add x1, sp, #248
    bl SYM(out_taken)
54: ldp x0, x1, [sp, #232]
    ldp x2, x3, [sp, #248]
    bl SYM(add_mg_str_eq)
    cbnz x0, 55f
    // Differing field! Push key to out->SD_FIELDS and build [quoted(k), s1, s2]
    add x0, x21, #SD_FIELDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x25]
    stp x9, x10, [x0]
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x0, x1, [x25]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldp x0, x1, [sp, #248]
    bl SYM(out_bytes)
    AD_PUT_C ']'
    add x0, sp, #176
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x26, x0
    mov x0, x27
    mov x1, x26
    bl SYM(out_taken)
55: add x24, x24, #1
    b 5b

6:  // Emit [item0, item1, ...] and hash -> SD_DIFF_SHA
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x22, x23, [sp, #(176 + MV_P)]
    mov x24, #0
61: cmp x24, x23
    b.hs 62f
    cbz x24, 611f
    AD_PUT_C ','
611: add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x24, x24, #1
    b 61b
62: AD_PUT_C ']'
    mov x0, x27
    add x1, sp, #232
    bl SYM(out_taken)
    ldp x0, x1, [sp, #232]
    add x2, x21, #SD_DIFF_SHA
    bl SYM(add_mg_wt_sha256_hex)

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// ad_collect_rel_elems(x0=const M_REC *rec, x1=const COMMENT *unnum, x2=u64 nunnum, x3=M_VEC *out of STR):
// Collects sorted SHA-256 hex digests of every label, dep, and unnumbered comment element.
.p2align 2
ad_collect_rel_elems:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR tmp
    mov x19, x0                     // rec
    mov x20, x1                     // unnum
    mov x21, x2                     // nunnum
    mov x22, x3                     // out M_VEC*
    // 1. Labels
    ldr x23, [x19, #I_LABELS]
    ldr w24, [x19, #I_NLABELS]
    mov x25, #0
1:  cmp x25, x24
    b.hs 2f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_el_lbl
    add x9, x23, x25, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    AD_PUT_C ']'
    mov x0, x26
    add x1, sp, #80
    bl SYM(out_taken)
    mov x0, x22
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x2, x0
    ldp x0, x1, [sp, #80]
    bl SYM(add_mg_wt_sha256_hex)
    add x25, x25, #1
    b 1b
2:  // 2. Dependencies
    ldr x23, [x19, #I_DEPS]
    ldr w24, [x19, #I_NDEPS]
    mov x25, #0
21: cmp x25, x24
    b.hs 3f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_el_dep
    mov x9, #DEP_SIZE
    madd x0, x25, x9, x23
    bl ad_emit_dep_json
    AD_PUT_C ']'
    mov x0, x26
    add x1, sp, #80
    bl SYM(out_taken)
    mov x0, x22
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x2, x0
    ldp x0, x1, [sp, #80]
    bl SYM(add_mg_wt_sha256_hex)
    add x25, x25, #1
    b 21b
3:  // 3. Unnumbered comments
    mov x25, #0
31: cmp x25, x21
    b.hs 4f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    AD_PUT ad_el_cmt
    mov x9, #COMMENT_SIZE
    madd x0, x25, x9, x20
    mov x1, #1
    bl ad_emit_cmt_json
    AD_PUT_C ']'
    mov x0, x26
    add x1, sp, #80
    bl SYM(out_taken)
    mov x0, x22
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x2, x0
    ldp x0, x1, [sp, #80]
    bl SYM(add_mg_wt_sha256_hex)
    add x25, x25, #1
    b 31b
4:  ldp x0, x1, [x22, #MV_P]
    bl SYM(add_mg_strs_sort)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ad_beyond(x0=const M_VEC *a, x1=const M_VEC *b, x2=M_VEC *out): sorted multiset difference (a - b)
.p2align 2
ad_beyond:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldp x19, x20, [x0, #MV_P]       // a.p, a.n
    ldp x21, x22, [x1, #MV_P]       // b.p, b.n
    mov x23, x2                     // out
    mov x24, #0                     // i
    mov x25, #0                     // j
1:  cmp x24, x20
    b.hs 9f
    cmp x25, x22
    b.hs 3f
    add x0, x19, x24, lsl #4
    add x1, x21, x25, lsl #4
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.lt 3f
    b.gt 2f
    // equal: consume both
    add x24, x24, #1
    add x25, x25, #1
    b 1b
2:  // a[i] > b[j]: advance j
    add x25, x25, #1
    b 1b
3:  // a[i] < b[j] or b exhausted: emit a[i]
    mov x0, x23
    mov x1, #16
    bl SYM(add_mg_vec_push)
    add x9, x19, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x24, x24, #1
    b 1b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_relation_diff(x0=const M_REC *before, x1=const M_REC *after, x2=AD_RDIFF *out)
.p2align 2
ad_relation_diff:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   COMMENT *u_bef, u64 nu_bef
    // [sp, #96..111]:  COMMENT *u_aft, u64 nu_aft
    // [sp, #112..135]: M_VEC old_elems (24)
    // [sp, #136..159]: M_VEC new_elems (24)
    // [sp, #160..175]: STR tmp1
    // [sp, #176..191]: STR tmp2
    mov x19, x0                     // before
    mov x20, x1                     // after
    mov x21, x2                     // out AD_RDIFF*
    mov x0, x21
    mov x1, #RD_SIZE
    bl ad_memzero
    add x0, sp, #80
    mov x1, #128
    bl ad_memzero

    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x21, #RD_ID]

    // Counts
    ldr w9, [x19, #I_NLABELS]
    str x9, [x21, #(RD_BEF_CNT + AC_LBL)]
    ldr w9, [x19, #I_NDEPS]
    str x9, [x21, #(RD_BEF_CNT + AC_DEP)]
    ldr w9, [x19, #I_NCOMMENTS]
    str x9, [x21, #(RD_BEF_CNT + AC_CMT)]
    ldr w9, [x20, #I_NLABELS]
    str x9, [x21, #(RD_AFT_CNT + AC_LBL)]
    ldr w9, [x20, #I_NDEPS]
    str x9, [x21, #(RD_AFT_CNT + AC_DEP)]
    ldr w9, [x20, #I_NCOMMENTS]
    str x9, [x21, #(RD_AFT_CNT + AC_CMT)]

    // Compare labels JSON
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x0, [x19, #I_LABELS]
    ldr w1, [x19, #I_NLABELS]
    bl ad_out_str_arr
    mov x0, x22
    add x1, sp, #160
    bl SYM(out_taken)
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x0, [x20, #I_LABELS]
    ldr w1, [x20, #I_NLABELS]
    bl ad_out_str_arr
    mov x0, x22
    add x1, sp, #176
    bl SYM(out_taken)
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #176]
    bl SYM(add_mg_str_eq)
    cbnz x0, 1f
    add x0, x21, #RD_CLASSES
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_rc_labels
    mov x10, #ad_rc_labels_len
    stp x9, x10, [x0]

1:  // Compare deps JSON
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x23, [x19, #I_DEPS]
    ldr w24, [x19, #I_NDEPS]
    mov x25, #0
11: cmp x25, x24
    b.hs 12f
    mov x9, #DEP_SIZE
    madd x0, x25, x9, x23
    bl ad_emit_dep_json
    add x25, x25, #1
    b 11b
12: mov x0, x22
    add x1, sp, #160
    bl SYM(out_taken)
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x23, [x20, #I_DEPS]
    ldr w24, [x20, #I_NDEPS]
    mov x25, #0
13: cmp x25, x24
    b.hs 14f
    mov x9, #DEP_SIZE
    madd x0, x25, x9, x23
    bl ad_emit_dep_json
    add x25, x25, #1
    b 13b
14: mov x0, x22
    add x1, sp, #176
    bl SYM(out_taken)
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #176]
    bl SYM(add_mg_str_eq)
    cbnz x0, 2f
    add x0, x21, #RD_CLASSES
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_rc_deps
    mov x10, #ad_rc_deps_len
    stp x9, x10, [x0]

2:  // Compare unnumbered comments JSON
    mov x0, x19
    add x1, sp, #80
    add x2, sp, #88
    bl ad_unnumbered_cmts
    mov x0, x20
    add x1, sp, #96
    add x2, sp, #104
    bl ad_unnumbered_cmts

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x23, x24, [sp, #80]
    mov x25, #0
21: cmp x25, x24
    b.hs 22f
    mov x9, #COMMENT_SIZE
    madd x0, x25, x9, x23
    mov x1, #1
    bl ad_emit_cmt_json
    add x25, x25, #1
    b 21b
22: mov x0, x22
    add x1, sp, #160
    bl SYM(out_taken)
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x23, x24, [sp, #96]
    mov x25, #0
23: cmp x25, x24
    b.hs 24f
    mov x9, #COMMENT_SIZE
    madd x0, x25, x9, x23
    mov x1, #1
    bl ad_emit_cmt_json
    add x25, x25, #1
    b 23b
24: mov x0, x22
    add x1, sp, #176
    bl SYM(out_taken)
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #176]
    bl SYM(add_mg_str_eq)
    cbnz x0, 3f
    add x0, x21, #RD_CLASSES
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_rc_comments
    mov x10, #ad_rc_comments_len
    stp x9, x10, [x0]

3:  // Payloads (unnumbered relations JSON)
    mov x0, x19
    mov x1, #1
    add x2, sp, #160
    bl ad_emit_relations_json
    ldp x0, x1, [sp, #160]
    add x2, x21, #RD_BEF_SHA
    bl SYM(add_mg_wt_sha256_hex)
    mov x0, x20
    mov x1, #1
    add x2, sp, #176
    bl ad_emit_relations_json
    ldp x0, x1, [sp, #176]
    add x2, x21, #RD_AFT_SHA
    bl SYM(add_mg_wt_sha256_hex)

    // Element multiset diff: added = new - old, removed = old - new
    mov x0, x19
    ldp x1, x2, [sp, #80]
    add x3, sp, #112
    bl ad_collect_rel_elems
    mov x0, x20
    ldp x1, x2, [sp, #96]
    add x3, sp, #136
    bl ad_collect_rel_elems
    add x0, sp, #136
    add x1, sp, #112
    add x2, x21, #RD_ADDED
    bl ad_beyond
    add x0, sp, #112
    add x1, sp, #136
    add x2, x21, #RD_REMOVED
    bl ad_beyond

    // diff_sha256 = sha256([classes, bef_cnt, aft_cnt, bef_sha, aft_sha, added, removed])
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x0, x1, [x21, #(RD_CLASSES + MV_P)]
    bl ad_out_str_arr
    AD_PUT_C ','
    add x0, x21, #RD_BEF_CNT
    bl ad_out_counts_json
    AD_PUT_C ','
    add x0, x21, #RD_AFT_CNT
    bl ad_out_counts_json
    AD_PUT_C ','
    ldp x0, x1, [x21, #RD_BEF_SHA]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x21, #RD_AFT_SHA]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x21, #(RD_ADDED + MV_P)]
    bl ad_out_str_arr
    AD_PUT_C ','
    ldp x0, x1, [x21, #(RD_REMOVED + MV_P)]
    bl ad_out_str_arr
    AD_PUT_C ']'
    mov x0, x22
    add x1, sp, #160
    bl SYM(out_taken)
    ldp x0, x1, [sp, #160]
    add x2, x21, #RD_DIFF_SHA
    bl SYM(add_mg_wt_sha256_hex)

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// AD_CONF_ARG (80 bytes)
#define CA_REASON   0       // STR (16)
#define CA_KIND     16      // STR (16)
#define CA_HAS_ORD  32      // u64
#define CA_ORD      40      // u64
#define CA_ABOUT    48      // M_VEC* of raw STR (hashed here) or 0
#define CA_SUBS     56      // M_VEC* of STR subcodes or 0
#define CA_VAL      64      // STR* raw value (hashed here) or 0
#define CA_SIZE     80

// ad_find_conf_issue(x0=AD_CTX *ad, x1=const STR *id, x2=create_if_absent) -> AD_CONF_ISS* or 0
.p2align 2
ad_find_conf_issue:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #(AD_CONF_ISSUES + MV_P)]
    ldr x23, [x19, #((AD_CONF_ISSUES + MV_P) + 8)]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #CI_SIZE
    madd x0, x24, x9, x22
    mov x1, x20
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    add x24, x24, #1
    b 1b
2:  cbz x21, 9f
    add x0, x19, #AD_CONF_ISSUES
    mov x1, #CI_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #CI_ID]
    b 10f
8:  mov x9, #CI_SIZE
    madd x0, x24, x9, x22
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_record_conflict(x0=AD_CTX *ad, x1=const STR *id, x2=const AD_CONF_ARG *arg)
.p2align 2
ad_record_conflict:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR tmp_whole
    mov x19, x0                     // ad
    mov x20, x1                     // id STR*
    mov x21, x2                     // arg AD_CONF_ARG*

    // 1. Increment total occurrences and per-reason count
    ldr x9, [x19, #AD_CONF_OCC]
    add x9, x9, #1
    str x9, [x19, #AD_CONF_OCC]

    ldr x22, [x19, #(AD_CONF_COUNTS + MV_P)]
    ldr x23, [x19, #((AD_CONF_COUNTS + MV_P) + 8)]
    mov x24, #0
1:  cmp x24, x23
    b.hs 12f
    mov x9, #CK_SIZE
    madd x0, x24, x9, x22
    add x1, x21, #CA_REASON
    bl SYM(add_mg_str_cmp)
    cbz x0, 11f
    add x24, x24, #1
    b 1b
11: mov x9, #CK_SIZE
    madd x10, x24, x9, x22
    ldr x11, [x10, #CK_N]
    add x11, x11, #1
    str x11, [x10, #CK_N]
    b 2f
12: add x0, x19, #AD_CONF_COUNTS
    mov x1, #CK_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x21, #CA_REASON]
    stp x9, x10, [x0, #CK_K]
    mov x9, #1
    str x9, [x0, #CK_N]

2:  // 2. Find or create AD_CONF_ISS and push AD_DETAIL
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl ad_find_conf_issue
    add x0, x0, #CI_DETAILS
    mov x1, #DT_SIZE
    bl SYM(add_mg_vec_push)
    mov x22, x0                     // AD_DETAIL *det
    ldp x9, x10, [x21, #CA_REASON]
    stp x9, x10, [x22, #DT_REASON]
    ldp x9, x10, [x21, #CA_KIND]
    stp x9, x10, [x22, #DT_KIND]
    ldp x9, x10, [x21, #CA_HAS_ORD]
    stp x9, x10, [x22, #DT_HAS_ORD]

    // Hash, sort & dedup CA_ABOUT -> DT_RELATED
    ldr x23, [x21, #CA_ABOUT]
    cbz x23, 3f
    ldp x24, x25, [x23, #MV_P]
    mov x26, #0
21: cmp x26, x25
    b.hs 22f
    add x0, x22, #DT_RELATED
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x2, x0
    add x9, x24, x26, lsl #4
    ldp x0, x1, [x9]
    bl SYM(add_mg_wt_sha256_hex)
    add x26, x26, #1
    b 21b
22: add x0, x22, #DT_RELATED
    bl ad_strvec_dedup

3:  // Copy CA_SUBS -> DT_SUBCODES (already sorted)
    ldr x23, [x21, #CA_SUBS]
    cbz x23, 4f
    ldp x24, x25, [x23, #MV_P]
    mov x26, #0
31: cmp x26, x25
    b.hs 4f
    add x0, x22, #DT_SUBCODES
    mov x1, #16
    bl SYM(add_mg_vec_push)
    add x9, x24, x26, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x26, x26, #1
    b 31b

4:  // Hash CA_VAL -> DT_VAL_SHA
    ldr x23, [x21, #CA_VAL]
    cbz x23, 5f
    ldp x0, x1, [x23]
    add x2, x22, #DT_VAL_SHA
    bl SYM(add_mg_wt_sha256_hex)

5:  // Compute detail_sha256 = sha256([id, reason, kind, ord_or_null, related, subcodes, val_or_null])
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x0, x1, [x20]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x22, #DT_REASON]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x22, #DT_KIND]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldr x9, [x22, #DT_HAS_ORD]
    cbz x9, 51f
    ldr x0, [x22, #DT_ORD]
    bl SYM(out_u64)
    b 52f
51: AD_PUT ad_null
52: AD_PUT_C ','
    ldp x0, x1, [x22, #(DT_RELATED + MV_P)]
    bl ad_out_str_arr
    AD_PUT_C ','
    ldp x0, x1, [x22, #(DT_SUBCODES + MV_P)]
    bl ad_out_str_arr
    AD_PUT_C ','
    ldp x0, x1, [x22, #DT_VAL_SHA]
    cbz x0, 53f
    bl SYM(out_quoted)
    b 54f
53: AD_PUT ad_null
54: AD_PUT_C ']'
    mov x0, x23
    add x1, sp, #80
    bl SYM(out_taken)
    ldp x0, x1, [sp, #80]
    add x2, x22, #DT_DIGEST
    bl SYM(add_mg_wt_sha256_hex)

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ad_record_simple(x0=AD_CTX *ad, x1=const STR *id, x2=reason_p, x3=reason_n)
.p2align 2
ad_record_simple:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..111]: AD_CONF_ARG (80)
    mov x19, x0
    mov x20, x1
    stp x2, x3, [sp, #(32 + CA_REASON)]
    ADDR x9, ad_k_issue
    mov x10, #ad_k_issue_len
    stp x9, x10, [sp, #(32 + CA_KIND)]
    stp xzr, xzr, [sp, #(32 + CA_HAS_ORD)]
    stp xzr, xzr, [sp, #(32 + CA_ABOUT)]
    str xzr, [sp, #(32 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #32
    bl ad_record_conflict
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ad_strvec_cmp(x0=const M_VEC *a, x1=const M_VEC *b) -> <0, 0, >0 (lexicographic)
.p2align 2
ad_strvec_cmp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    ldp x21, x22, [x1, #MV_P]
    mov x23, #0
1:  cmp x23, x20
    b.hs 2f
    cmp x23, x22
    b.hs 3f
    add x0, x19, x23, lsl #4
    add x1, x21, x23, lsl #4
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    add x23, x23, #1
    b 1b
2:  cmp x20, x22
    b.lo 4f
    mov x0, #0
    b 9f
3:  mov x0, #1
    b 9f
4:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_detail_cmp(x0=const AD_DETAIL *a, x1=const AD_DETAIL *b) -> <0, 0, >0
.p2align 2
ad_detail_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #DT_REASON
    add x1, x20, #DT_REASON
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    add x0, x19, #DT_KIND
    add x1, x20, #DT_KIND
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    // Option<usize>: None < Some(x)
    ldr x9, [x19, #DT_HAS_ORD]
    ldr x10, [x20, #DT_HAS_ORD]
    cmp x9, x10
    b.lo 7f
    b.hi 8f
    cbz x9, 1f
    ldr x9, [x19, #DT_ORD]
    ldr x10, [x20, #DT_ORD]
    cmp x9, x10
    b.lo 7f
    b.hi 8f
1:  add x0, x19, #DT_RELATED
    add x1, x20, #DT_RELATED
    bl ad_strvec_cmp
    cbnz x0, 9f
    add x0, x19, #DT_SUBCODES
    add x1, x20, #DT_SUBCODES
    bl ad_strvec_cmp
    cbnz x0, 9f
    // Option<STR> DT_VAL_SHA: None (p==0) < Some(s)
    ldr x9, [x19, #DT_VAL_SHA]
    ldr x10, [x20, #DT_VAL_SHA]
    cbnz x9, 2f
    cbz x10, 3f
    b 7f
2:  cbz x10, 8f
    add x0, x19, #DT_VAL_SHA
    add x1, x20, #DT_VAL_SHA
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
3:  add x0, x19, #DT_DIGEST
    add x1, x20, #DT_DIGEST
    bl SYM(add_mg_str_cmp)
    b 9f
7:  mov x0, #-1
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_finalize_conflicts(x0=AD_CTX *ad): sorts counts, issues, details (dedup by digest), builds CI_REASONS, sorts sdiffs & rdiffs
.p2align 2
ad_finalize_conflicts:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0

    // 1. Sort AD_CONF_COUNTS by reason key
    ldr x20, [x19, #(AD_CONF_COUNTS + MV_P)]
    ldr x21, [x19, #((AD_CONF_COUNTS + MV_P) + 8)]
    cmp x21, #2
    b.lo 2f
    mov x22, #1
1:  cmp x22, x21
    b.hs 2f
    mov x23, x22
11: cbz x23, 15f
    sub x9, x23, #1
    mov x10, #CK_SIZE
    madd x0, x9, x10, x20
    madd x1, x23, x10, x20
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 15f
    sub x9, x23, #1
    mov x10, #CK_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    ldp x11, x12, [x24]
    ldr x13, [x24, #16]
    ldp x14, x15, [x25]
    ldr x16, [x25, #16]
    stp x14, x15, [x24]
    str x16, [x24, #16]
    stp x11, x12, [x25]
    str x13, [x25, #16]
    mov x23, x9
    b 11b
15: add x22, x22, #1
    b 1b

2:  // 2. Sort AD_CONF_ISSUES by CI_ID
    ldr x20, [x19, #(AD_CONF_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_CONF_ISSUES + MV_P) + 8)]
    mov x0, #DT_SIZE                // reusable swap buffer (128B >= CI_SIZE, SD_SIZE, RD_SIZE? Use 192B!)
    mov x0, #192
    bl SYM(arena_alloc)
    mov x27, x0                     // swap buf (192B)
    cmp x21, #2
    b.lo 3f
    mov x22, #1
21: cmp x22, x21
    b.hs 3f
    mov x23, x22
22: cbz x23, 25f
    sub x9, x23, #1
    mov x10, #CI_SIZE
    madd x0, x9, x10, x20
    madd x1, x23, x10, x20
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 25f
    sub x9, x23, #1
    mov x10, #CI_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x27
    mov x1, x24
    mov x2, #CI_SIZE
    bl ad_memcpy
    mov x0, x24
    mov x1, x25
    mov x2, #CI_SIZE
    bl ad_memcpy
    mov x0, x25
    mov x1, x27
    mov x2, #CI_SIZE
    bl ad_memcpy
    sub x23, x23, #1
    b 22b
25: add x22, x22, #1
    b 21b

3:  // 3. For each conflict issue: sort & dedup CI_DETAILS by digest, build sorted unique CI_REASONS
    mov x22, #0
31: cmp x22, x21
    b.hs 4f
    mov x9, #CI_SIZE
    madd x23, x22, x9, x20          // AD_CONF_ISS *ci
    ldp x24, x25, [x23, #(CI_DETAILS + MV_P)]
    cmp x25, #2
    b.lo 34f
    mov x26, #1
32: cmp x26, x25
    b.hs 33f
    mov x9, x26
321: cbz x9, 325f
    sub x10, x9, #1
    mov x11, #DT_SIZE
    madd x0, x10, x11, x24
    madd x1, x9, x11, x24
    str x9, [sp, #88]
    bl ad_detail_cmp
    ldr x9, [sp, #88]
    cmp x0, #0
    b.le 325f
    sub x10, x9, #1
    mov x11, #DT_SIZE
    madd x0, x10, x11, x24
    madd x1, x9, x11, x24
    // swap via x27 (save x0,x1,x9 -> use stack? Easier: save x0/x1 in caller? Just recompute!)
    mov x0, x27
    madd x1, x10, x11, x24
    mov x2, #DT_SIZE
    bl ad_memcpy
    ldr x9, [sp, #88]
    sub x10, x9, #1
    mov x11, #DT_SIZE
    madd x0, x10, x11, x24
    madd x1, x9, x11, x24
    mov x2, #DT_SIZE
    bl ad_memcpy
    ldr x9, [sp, #88]
    mov x11, #DT_SIZE
    madd x0, x9, x11, x24
    mov x1, x27
    mov x2, #DT_SIZE
    bl ad_memcpy
    ldr x9, [sp, #88]
    sub x9, x9, #1
    b 321b
325: add x26, x26, #1
    b 32b
33: // Dedup CI_DETAILS by DT_DIGEST
    mov x26, #1                     // dst
    mov x9, #1                      // src
331: cmp x9, x25
    b.hs 335f
    sub x10, x26, #1
    mov x11, #DT_SIZE
    madd x0, x10, x11, x24
    add x0, x0, #DT_DIGEST
    madd x1, x9, x11, x24
    add x1, x1, #DT_DIGEST
    str x9, [sp, #88]
    bl SYM(add_mg_str_cmp)
    ldr x9, [sp, #88]
    cbz x0, 332f
    mov x11, #DT_SIZE
    madd x0, x26, x11, x24
    madd x1, x9, x11, x24
    mov x2, #DT_SIZE
    bl ad_memcpy
    ldr x9, [sp, #88]
    add x26, x26, #1
332: add x9, x9, #1
    b 331b
335: str x26, [x23, #(CI_DETAILS + MV_N)]
    mov x25, x26
34: // Build CI_REASONS (sorted unique)
    mov x26, #0
341: cmp x26, x25
    b.hs 345f
    add x0, x23, #CI_REASONS
    mov x9, #DT_SIZE
    madd x1, x26, x9, x24
    add x1, x1, #DT_REASON
    bl ad_strvec_add_uniq
    add x26, x26, #1
    b 341b
345: add x0, x23, #CI_REASONS
    bl ad_strvec_dedup
    add x22, x22, #1
    b 31b

4:  // 4. Sort AD_CONF_SDIFFS by SD_ID
    ldr x20, [x19, #(AD_CONF_SDIFFS + MV_P)]
    ldr x21, [x19, #((AD_CONF_SDIFFS + MV_P) + 8)]
    cmp x21, #2
    b.lo 5f
    mov x22, #1
41: cmp x22, x21
    b.hs 5f
    mov x23, x22
42: cbz x23, 45f
    sub x9, x23, #1
    mov x10, #SD_SIZE
    madd x0, x9, x10, x20
    madd x1, x23, x10, x20
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 45f
    sub x9, x23, #1
    mov x10, #SD_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x27
    mov x1, x24
    mov x2, #SD_SIZE
    bl ad_memcpy
    mov x0, x24
    mov x1, x25
    mov x2, #SD_SIZE
    bl ad_memcpy
    mov x0, x25
    mov x1, x27
    mov x2, #SD_SIZE
    bl ad_memcpy
    sub x23, x23, #1
    b 42b
45: add x22, x22, #1
    b 41b

5:  // 5. Sort AD_CONF_RDIFFS by RD_ID
    ldr x20, [x19, #(AD_CONF_RDIFFS + MV_P)]
    ldr x21, [x19, #((AD_CONF_RDIFFS + MV_P) + 8)]
    cmp x21, #2
    b.lo 9f
    mov x22, #1
51: cmp x22, x21
    b.hs 9f
    mov x23, x22
52: cbz x23, 55f
    sub x9, x23, #1
    mov x10, #RD_SIZE
    madd x0, x9, x10, x20
    madd x1, x23, x10, x20
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 55f
    sub x9, x23, #1
    mov x10, #RD_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x27
    mov x1, x24
    mov x2, #RD_SIZE
    bl ad_memcpy
    mov x0, x24
    mov x1, x25
    mov x2, #RD_SIZE
    bl ad_memcpy
    mov x0, x25
    mov x1, x27
    mov x2, #RD_SIZE
    bl ad_memcpy
    sub x23, x23, #1
    b 52b
55: add x22, x22, #1
    b 51b

9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ad_collect_extrefs(x0=const M_VEC *recs, x1=M_VEC *owners of M_KV(ref,id), x2=M_VEC *shared of STR)
.p2align 2
ad_collect_extrefs:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR trimmed_ref
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1                     // owners
    mov x22, x2                     // shared
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    ldr x24, [x19, x23, lsl #3]     // M_REC *
    ldp x9, x10, [x24, #I_EXTERNAL_REF]
    cbz x9, 5f
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    ldr x10, [sp, #72]
    cbz x10, 5f
    mov x0, x21
    add x1, sp, #64
    bl ad_kv_find
    cbz x0, 2f
    mov x0, x22
    add x1, sp, #64
    bl ad_strvec_add_uniq
    b 5f
2:  mov x0, x21
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_V]
5:  add x23, x23, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_check_issue_conflicts(x0=AD_CTX *ad, x1=const M_REC *one, x2=const M_VEC *src_shared_ext, x3=const M_VEC *db_ext_pair[2], x4=const M_VEC *known_ids) -> 1 if conflicted else 0
// db_ext_pair: [0]=M_VEC db_ext_owners (24B), [24]=M_VEC db_ext_shared (24B)
.p2align 2
ad_check_issue_conflicts:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..175]:  AD_CONF_ARG arg (80)
    // [sp, #176..199]: M_VEC about (24) / seen_lbls (24)
    // [sp, #200..223]: M_VEC subs (24) / parents (24)
    // [sp, #224..247]: M_VEC seen_deps (24) of STR triples
    // [sp, #248..263]: STR tmp1 / extref
    // [sp, #264..279]: STR tmp2 / cmt_payload
    // [sp, #280..303]: JSONV jv (24)
    // [sp, #304..335]: JSONV_ERR jerr (32)
    // [sp, #336..343]: before_det_len
    // [sp, #344..351]: saved known_ids
    mov x19, x0                     // ad
    mov x20, x1                     // one M_REC*
    mov x21, x2                     // src_shared_ext
    mov x22, x3                     // db_ext_pair
    str x4, [sp, #344]

    // Record conflict count for this issue before checks
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl ad_find_conf_issue
    cbz x0, 1f
    ldr x9, [x0, #(CI_DETAILS + MV_N)]
    b 2f
1:  mov x9, #0
2:  str x9, [sp, #336]

    // 1. External ref checks
    ldp x9, x10, [x20, #I_EXTERNAL_REF]
    cbz x9, 10f
    stp x9, x10, [sp, #248]
    add x0, sp, #248
    bl SYM(text_trim)
    ldr x10, [sp, #256]
    cbz x10, 10f

    mov x0, x21
    add x1, sp, #248
    bl ad_strvec_has
    cbz x0, 3f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_dup_ext
    mov x10, #ad_r_dup_ext_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_extref
    mov x10, #ad_k_extref_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    add x9, sp, #248
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

3:  add x0, x22, #MV_SIZE           // db_ext_shared
    add x1, sp, #248
    bl ad_strvec_has
    cbz x0, 4f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_amb_ext
    mov x10, #ad_r_amb_ext_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_extref
    mov x10, #ad_k_extref_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    add x9, sp, #248
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict
    b 10f

4:  mov x0, x22                     // db_ext_owners
    add x1, sp, #248
    bl ad_kv_find
    cbz x0, 10f
    mov x23, x0                     // M_KV* (ref, owner_id)
    add x0, x23, #MKV_V
    mov x1, x20                     // &one->I_ID
    bl SYM(add_mg_str_cmp)
    cbz x0, 10f
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    add x0, sp, #176
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x0]
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_own_ext
    mov x10, #ad_r_own_ext_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_extref
    mov x10, #ad_k_extref_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    add x9, sp, #248
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

10: // 2. Duplicate labels check
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    ldr x23, [x20, #I_LABELS]
    ldr w24, [x20, #I_NLABELS]
    mov x25, #0
11: cmp x25, x24
    b.hs 20f
    add x26, x23, x25, lsl #4
    add x0, sp, #176
    mov x1, x26
    bl ad_strvec_add_uniq
    cbnz x0, 12f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_dup_lbl
    mov x10, #ad_r_dup_lbl_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_label
    mov x10, #ad_k_label_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    str x26, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict
12: add x25, x25, #1
    b 11b

20: // 3. Dependencies checks
    stp xzr, xzr, [sp, #200]        // parents M_VEC
    str xzr, [sp, #216]
    stp xzr, xzr, [sp, #224]        // seen_deps M_VEC of STR(from\0target\0kind)
    str xzr, [sp, #240]
    ldr x23, [x20, #I_DEPS]
    ldr w24, [x20, #I_NDEPS]
    mov x25, #0
21: cmp x25, x24
    b.hs 29f
    mov x9, #DEP_SIZE
    madd x26, x25, x9, x23          // DEP *d

    // 3a. dependency_source_id_mismatch
    add x0, x26, #D_ISSUE_ID
    mov x1, x20
    bl SYM(add_mg_str_cmp)
    cbz x0, 22f
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    add x0, sp, #176
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x26, #D_ISSUE_ID]
    stp x9, x10, [x0]
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_dep_src
    mov x10, #ad_r_dep_src_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_dep
    mov x10, #ad_k_dep_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

22: // Prepare about = [d->D_TARGET] in [sp, #176] for 3b..3f
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    add x0, sp, #176
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x26, #D_TARGET]
    stp x9, x10, [x0]

    // 3b. self_dependency
    add x0, x26, #D_TARGET
    mov x1, x20
    bl SYM(add_mg_str_cmp)
    cbnz x0, 23f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_self_dep
    mov x10, #ad_r_self_dep_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_dep
    mov x10, #ad_k_dep_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

23: // 3c. duplicate_dependency_target (key = [from, target, kind] JSON)
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [x26, #D_ISSUE_ID]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x26, #D_TARGET]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x26, #D_TYPE]
    bl SYM(out_quoted)
    mov x0, x27
    add x1, sp, #248
    bl SYM(out_taken)
    add x0, sp, #224
    add x1, sp, #248
    bl ad_strvec_add_uniq
    cbnz x0, 24f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_dup_dep
    mov x10, #ad_r_dup_dep_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_dep
    mov x10, #ad_k_dep_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

24: // 3d. invalid_dependency_metadata
    ldp x0, x1, [x26, #D_METADATA]
    add x2, sp, #280
    add x3, sp, #304
    bl SYM(jsonv_parse)
    cbz x0, 25f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_bad_dmeta
    mov x10, #ad_r_bad_dmeta_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_dep_meta
    mov x10, #ad_k_dep_meta_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    add x9, x26, #D_METADATA
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

25: // 3e. parent-child checks (track parents + external_parent_child_endpoint)
    ldp x0, x1, [x26, #D_TYPE]
    ADDR x2, ad_parent_child
    mov x3, #ad_parent_child_len
    bl SYM(add_mg_str_eq)
    cbz x0, 26f
    add x0, sp, #200
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x26, #D_TARGET]
    stp x9, x10, [x0]
    ldp x0, x1, [x26, #D_TARGET]
    bl ad_starts_ext
    cbz x0, 26f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_ext_pc
    mov x10, #ad_r_ext_pc_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_pc_dep
    mov x10, #ad_k_pc_dep_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

26: // 3f. orphan_dependency_target
    ldp x0, x1, [x26, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 27f
    ldr x0, [sp, #344]              // known_ids
    add x1, x26, #D_TARGET
    bl ad_strvec_has
    cbnz x0, 27f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_orp_dep
    mov x10, #ad_r_orp_dep_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_dep
    mov x10, #ad_k_dep_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

27: add x25, x25, #1
    b 21b

29: // 3g. multiple_parent_child_dependencies
    ldr x9, [sp, #(200 + MV_N)]
    cmp x9, #1
    b.ls 30f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_multi_pc
    mov x10, #ad_r_multi_pc_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_pc_set
    mov x10, #ad_k_pc_set_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    add x9, sp, #200
    str x9, [sp, #(96 + CA_ABOUT)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

30: // 4. Comments checks
    ldr x23, [x20, #I_COMMENTS]
    ldr w24, [x20, #I_NCOMMENTS]
    mov x25, #0
31: cmp x25, x24
    b.hs 40f
    mov x9, #COMMENT_SIZE
    madd x26, x25, x9, x23          // COMMENT *c
    // Build payload = note_json(c)
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    mov x0, x26
    mov x1, #0
    bl ad_emit_cmt_json
    mov x0, x27
    add x1, sp, #264
    bl SYM(out_taken)

    // 4a. comment_source_id_mismatch
    add x0, x26, #C_ISSUE_ID
    mov x1, x20
    bl SYM(add_mg_str_cmp)
    cbz x0, 32f
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    add x0, sp, #176
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x26, #C_ISSUE_ID]
    stp x9, x10, [x0]
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_cmt_src
    mov x10, #ad_r_cmt_src_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_cmt
    mov x10, #ad_k_cmt_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #176
    str x9, [sp, #(96 + CA_ABOUT)]
    add x9, sp, #264
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

32: // 4b. invalid_comment subcodes: author_empty, author_too_long (>200B), body_contains_nul, body_empty
    stp xzr, xzr, [sp, #200]
    str xzr, [sp, #216]
    ldp x9, x10, [x26, #C_AUTHOR]
    stp x9, x10, [sp, #248]
    add x0, sp, #248
    bl SYM(text_trim)
    ldr x10, [sp, #256]
    cbnz x10, 33f
    add x0, sp, #200
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_sc_auth_emp
    mov x10, #ad_sc_auth_emp_len
    stp x9, x10, [x0]
33: ldr x10, [x26, #(C_AUTHOR + 8)]
    cmp x10, #200
    b.ls 34f
    add x0, sp, #200
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_sc_auth_long
    mov x10, #ad_sc_auth_long_len
    stp x9, x10, [x0]
34: // Check body_contains_nul
    ldp x27, x28, [x26, #C_TEXT]
    mov x9, #0
341: cmp x9, x28
    b.hs 35f
    ldrb w10, [x27, x9]
    cbz w10, 342f
    add x9, x9, #1
    b 341b
342: add x0, sp, #200
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_sc_body_nul
    mov x10, #ad_sc_body_nul_len
    stp x9, x10, [x0]
35: ldp x9, x10, [x26, #C_TEXT]
    stp x9, x10, [sp, #248]
    add x0, sp, #248
    bl SYM(text_trim)
    ldr x10, [sp, #256]
    cbnz x10, 36f
    add x0, sp, #200
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_sc_body_emp
    mov x10, #ad_sc_body_emp_len
    stp x9, x10, [x0]
36: ldr x9, [sp, #(200 + MV_N)]
    cbz x9, 37f
    add x0, sp, #96
    mov x1, #CA_SIZE
    bl ad_memzero
    ADDR x9, ad_r_bad_cmt
    mov x10, #ad_r_bad_cmt_len
    stp x9, x10, [sp, #(96 + CA_REASON)]
    ADDR x9, ad_k_cmt_val
    mov x10, #ad_k_cmt_val_len
    stp x9, x10, [sp, #(96 + CA_KIND)]
    mov x9, #1
    stp x9, x25, [sp, #(96 + CA_HAS_ORD)]
    add x9, sp, #200
    str x9, [sp, #(96 + CA_SUBS)]
    add x9, sp, #264
    str x9, [sp, #(96 + CA_VAL)]
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl ad_record_conflict

37: add x25, x25, #1
    b 31b

40: // Did detail count grow for this issue?
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl ad_find_conf_issue
    cbz x0, 41f
    ldr x9, [x0, #(CI_DETAILS + MV_N)]
    ldr x10, [sp, #336]
    cmp x9, x10
    cset x0, ne
    b 42f
41: mov x0, #0
42: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// ad_is_closure(x0=const M_REC *bef, x1=const M_REC *aft, x2=const AD_SDIFF *diff) -> 1 or 0
.p2align 2
ad_is_closure:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // bef
    mov x20, x1                     // aft
    mov x21, x2                     // diff

    // bef.status == "open" || "in_progress"
    ldp x0, x1, [x19, #I_STATUS]
    ADDR x2, ad_open
    mov x3, #ad_open_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 1f
    ldp x0, x1, [x19, #I_STATUS]
    ADDR x2, ad_in_prog
    mov x3, #ad_in_prog_len
    bl SYM(add_mg_str_eq)
    cbz x0, 9f
1:  // aft.status == "closed"
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ad_closed
    mov x3, #ad_closed_len
    bl SYM(add_mg_str_eq)
    cbz x0, 9f
    // !bef.closed_at && aft.closed_at && !bef.close_reason && aft.close_reason non-empty
    ldr x9, [x19, #I_CLOSED_AT]
    cbnz x9, 9f
    ldr x9, [x20, #I_CLOSED_AT]
    cbz x9, 9f
    ldr x9, [x19, #I_CLOSE_REASON]
    cbnz x9, 9f
    ldp x9, x10, [x20, #I_CLOSE_REASON]
    cbz x9, 9f
    cbz x10, 9f
    // All diff.fields in ad_closure_fields
    ldp x22, x23, [x21, #(SD_FIELDS + MV_P)]
    mov x19, #0
2:  cmp x19, x23
    b.hs 8f
    add x9, x22, x19, lsl #4
    ldp x0, x1, [x9]
    ADDR x2, ad_closure_fields
    bl ad_in_packed
    cbz x0, 9f
    add x19, x19, #1
    b 2b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_compare_shared(x0=AD_CTX *ad, x1=const M_REC *here, x2=const M_REC *src_one, x3=const STR *stored_hash, x4=u64 is_asked)
.p2align 2
ad_compare_shared:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..207]:  AD_SDIFF diff (112)
    // [sp, #208..223]: STR hash / rel_json
    // [sp, #224..239]: STR rel_sha
    mov x19, x0                     // ad
    mov x20, x1                     // here (DB)
    mov x22, x3                     // stored_hash (STR* or 0 if p==0)
    mov x23, x4                     // is_asked (0/1)

    // Clone src_one -> there (x21), preserving here.source_repo_path if present
    mov x0, x2
    bl SYM(add_mg_clone_rec)
    mov x21, x0                     // there
    ldp x9, x10, [x20, #I_SOURCE_REPO_PATH]
    cbz x9, 1f
    stp x9, x10, [x21, #I_SOURCE_REPO_PATH]
1:  mov x0, x20
    mov x1, x21
    bl ad_is_alike
    cbz x0, 2f
    // Semantically equal!
    cbz x23, 11f
    mov x0, x19
    mov x1, x20
    ADDR x2, ad_r_not_req
    mov x3, #ad_r_not_req_len
    bl ad_record_simple
    b .Lcs_ret
11: mov x0, x20
    add x1, sp, #208
    bl SYM(add_mg_content_hash)
    // Check if stored_hash differs -> repair!
    cbz x22, 12f
    ldp x0, x1, [x22]
    cbz x0, 12f
    ldp x2, x3, [sp, #208]
    bl SYM(add_mg_str_eq)
    cbnz x0, 13f
12: add x0, x19, #AD_REPAIRS
    mov x1, #ARP_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0, #RP_ID]
    cbz x22, 121f
    ldp x9, x10, [x22]
    stp x9, x10, [x0, #RP_BEFORE]
121: ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #RP_AFTER]
13: add x0, x19, #AD_SYNC_EH
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #MKV_V]
    add x0, x19, #AD_EQUAL_IDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0]
    b .Lcs_ret

2:  // Not alike: compute scalar_diff, has_same_rels, date_cmp(here.updated, there.updated), is_closed
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl ad_scalar_diff
    mov x0, x20
    mov x1, x21
    bl ad_is_rels_alike
    mov x24, x0                     // has_same_relations
    ldr x0, [x20, #I_UPDATED_SEC]
    ldr w1, [x20, #I_UPDATED_NS]
    ldr x2, [x21, #I_UPDATED_SEC]
    ldr w3, [x21, #I_UPDATED_NS]
    bl SYM(add_mg_date_cmp)
    mov x25, x0                     // cmp(here, there): <0 => src newer, >0 => db newer, 0 => equal
    mov x26, #0                     // is_closed
    cmp x25, #0
    b.ge 21f
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    bl ad_is_closure
    mov x26, x0
21: // is_deleted_here (x27), is_deleted_there (x28)
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ad_tombstone
    mov x3, #ad_tombstone_len
    bl SYM(add_mg_str_eq)
    mov x27, x0
    ldp x0, x1, [x21, #I_STATUS]
    ADDR x2, ad_tombstone
    mov x3, #ad_tombstone_len
    bl SYM(add_mg_str_eq)
    mov x28, x0

    // Decision tree matching compare() in additive.rt lines 1762-1787
    cbz x27, 31f
    cbnz x28, 31f
    ADDR x2, ad_r_tomb_res
    mov x3, #ad_r_tomb_res_len
    b .Lcs_conflict
31: cbnz x24, 32f
    ADDR x2, ad_r_rel_drift
    mov x3, #ad_r_rel_drift_len
    b .Lcs_conflict
32: cbz x26, 33f
    cbz x23, 33f
    ADDR x2, ad_r_not_req
    mov x3, #ad_r_not_req_len
    b .Lcs_conflict
33: cbz x28, 34f
    ADDR x2, ad_r_live_tomb
    mov x3, #ad_r_live_tomb_len
    b .Lcs_conflict
34: cbnz x26, .Lcs_apply_upd
    cbnz x23, 36f
    cmp x25, #0
    b.gt 351f
    b.lt 352f
    ADDR x2, ad_r_eq_ts
    mov x3, #ad_r_eq_ts_len
    b .Lcs_conflict
351: ADDR x2, ad_r_db_newer
    mov x3, #ad_r_db_newer_len
    b .Lcs_conflict
352: ADDR x2, ad_r_src_newer
    mov x3, #ad_r_src_newer_len
    b .Lcs_conflict
36: cmp x25, #0
    b.le 37f
    ADDR x2, ad_r_dbn_res
    mov x3, #ad_r_dbn_res_len
    b .Lcs_conflict
37: // Check every changed field is in ad_resolved_fields
    ldp x27, x28, [sp, #(96 + SD_FIELDS + MV_P)]
    mov x25, #0
371: cmp x25, x28
    b.hs .Lcs_apply_upd
    add x9, x27, x25, lsl #4
    ldp x0, x1, [x9]
    ADDR x2, ad_resolved_fields
    bl ad_in_packed
    cbnz x0, 372f
    ADDR x2, ad_r_forb_scal
    mov x3, #ad_r_forb_scal_len
    b .Lcs_conflict
372: add x25, x25, #1
    b 371b

.Lcs_conflict:
    // Save reason (x2, x3) in x27, x28
    mov x27, x2
    mov x28, x3
    ldr x9, [sp, #(96 + SD_FIELDS + MV_N)]
    cbz x9, 41f
    add x0, x19, #AD_CONF_SDIFFS
    mov x1, #SD_SIZE
    bl SYM(add_mg_vec_push)
    add x1, sp, #96
    mov x2, #SD_SIZE
    bl ad_memcpy
41: cbnz x24, 42f
    add x0, x19, #AD_CONF_RDIFFS
    mov x1, #RD_SIZE
    bl SYM(add_mg_vec_push)
    mov x2, x0
    mov x0, x20
    mov x1, x21
    bl ad_relation_diff
42: mov x0, x19
    mov x1, x20
    mov x2, x27
    mov x3, x28
    bl ad_record_simple
    b .Lcs_ret

.Lcs_apply_upd:
    // Preserve DB relations on persisted `there`
    mov x0, x20
    mov x1, #0                      // numbered (DB persisted relations)
    add x2, sp, #208
    bl ad_emit_relations_json
    ldp x0, x1, [sp, #208]
    add x2, sp, #224
    bl SYM(add_mg_wt_sha256_hex)

    ldr x9, [x20, #I_LABELS]
    str x9, [x21, #I_LABELS]
    ldr w9, [x20, #I_NLABELS]
    str w9, [x21, #I_NLABELS]
    ldr x9, [x20, #I_DEPS]
    str x9, [x21, #I_DEPS]
    ldr w9, [x20, #I_NDEPS]
    str w9, [x21, #I_NDEPS]
    ldr x9, [x20, #I_COMMENTS]
    str x9, [x21, #I_COMMENTS]
    ldr w9, [x20, #I_NCOMMENTS]
    str w9, [x21, #I_NCOMMENTS]

    mov x0, x21
    add x1, sp, #208
    bl SYM(add_mg_content_hash)

    add x0, x19, #AD_SYNC_EH
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #MKV_V]

    add x0, x19, #AD_SCALAR_UPDS
    mov x1, #SD_SIZE
    bl SYM(add_mg_vec_push)
    mov x27, x0
    add x1, sp, #96
    mov x2, #SD_SIZE
    bl ad_memcpy
    ldp x9, x10, [sp, #224]
    stp x9, x10, [x27, #SD_REL_SHA]
    str x26, [x27, #SD_IS_CLOSURE]

    cbz x23, 51f
    add x0, x19, #AD_RES_USED_IDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0]
51: add x0, x19, #AD_UPDATED_IDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0]

    add x0, x19, #AD_MUTS
    mov x1, #AM_SIZE
    bl SYM(add_mg_vec_push)
    str xzr, [x0, #AM_IS_NEW]
    str x21, [x0, #AM_REC]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #AM_CHASH]

.Lcs_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ad_find_all(x0=AD_CTX *ad): classifies every source issue (Create, UpdateScalars, Equal, Conflict)
.p2align 2
ad_find_all:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_VEC known_ids (24)
    // [sp, #120..167]: M_VEC db_ext[2] (48): owners, shared
    // [sp, #168..215]: M_VEC src_ext[2] (48): owners, shared
    // [sp, #216..231]: STR tmp_hash / tmp_payload
    // [sp, #232..239]: i64 top_cmt_id
    mov x19, x0                     // ad
    add x0, sp, #96
    mov x1, #144
    bl ad_memzero

    // Initialize AD_REL_AFT = AD_DB_REL_BEF
    ldr x9, [x19, #AD_DB_REL_BEF]
    ldr x10, [x19, #(AD_DB_REL_BEF + 8)]
    ldr x11, [x19, #(AD_DB_REL_BEF + 16)]
    str x9, [x19, #AD_REL_AFT]
    str x10, [x19, #(AD_REL_AFT + 8)]
    str x11, [x19, #(AD_REL_AFT + 16)]

    // Build known_ids = union(db_ids, src_ids)
    ldr x20, [x19, #(AD_DB_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    ldr x23, [x20, x22, lsl #3]
    add x0, sp, #96
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x0]
    add x22, x22, #1
    b 1b
2:  ldp x20, x21, [x19, #(AD_SRC_ISSUES + MV_P)]
    mov x22, #0
21: cmp x22, x21
    b.hs 3f
    ldr x23, [x20, x22, lsl #3]
    add x0, sp, #96
    mov x1, x23
    bl ad_strvec_add_uniq
    add x22, x22, #1
    b 21b

3:  // Collect external_ref ownership & collisions in DB and Source
    add x0, x19, #AD_DB_ISSUES
    add x1, sp, #120
    add x2, sp, #144
    bl ad_collect_extrefs
    add x0, x19, #AD_SRC_ISSUES
    add x1, sp, #168
    add x2, sp, #192
    bl ad_collect_extrefs

    // Compute top_cmt_id = max(sqlite_sequence['comments'], max DB comment id)
    mov x24, #0
    ldr x20, [x19, #(AD_DB_SEQ + MV_P)]
    ldr x21, [x19, #((AD_DB_SEQ + MV_P) + 8)]
    mov x22, #0
31: cmp x22, x21
    b.hs 32f
    mov x9, #ASQ_SIZE
    madd x23, x22, x9, x20
    ldp x0, x1, [x23, #ASQ_NAME]
    ADDR x2, ad_comments_s
    mov x3, #ad_comments_s_len
    bl SYM(add_mg_str_eq)
    cbz x0, 315f
    ldr x9, [x23, #ASQ_SEQ]
    cmp x9, x24
    csel x24, x9, x24, gt
315: add x22, x22, #1
    b 31b
32: ldr x20, [x19, #(AD_DB_ISSUES + MV_P)]
ldr x21, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x22, #0
321: cmp x22, x21
    b.hs 4f
    ldr x23, [x20, x22, lsl #3]
    ldr x25, [x23, #I_COMMENTS]
    ldr w26, [x23, #I_NCOMMENTS]
    mov x27, #0
322: cmp x27, x26
    b.hs 325f
    mov x9, #COMMENT_SIZE
    madd x10, x27, x9, x25
    ldr x11, [x10, #C_GIVEN]
    cmp x11, x24
    csel x24, x11, x24, gt
    add x27, x27, #1
    b 322b
325: add x22, x22, #1
    b 321b

4:  str x24, [sp, #232]             // top_cmt_id
    // Loop over AD_SRC_ISSUES (sorted by id)
    ldp x20, x21, [x19, #(AD_SRC_ISSUES + MV_P)]
    mov x22, #0
41: cmp x22, x21
    b.hs 6f
    ldr x23, [x20, x22, lsl #3]     // M_REC *one

    // Check ephemeral (IB_WISP or contains "-wisp-")
    ldr w9, [x23, #I_BITS]
    tst w9, #IB_WISP
    b.ne 42f
    ldp x0, x1, [x23, #I_ID]
    bl ad_has_wisp_sub
    cbz x0, 43f
42: ldr x9, [x19, #AD_SKIP_EPH]
    add x9, x9, #1
    str x9, [x19, #AD_SKIP_EPH]
    mov x0, x19
    mov x1, x23
    ADDR x2, ad_r_eph
    mov x3, #ad_r_eph_len
    bl ad_record_simple
    b 49f

43: // Check static per-issue conflicts
    mov x0, x19
    mov x1, x23
    add x2, sp, #192                // src_shared_ext
    add x3, sp, #120                // db_ext[2]
    add x4, sp, #96                 // known_ids
    bl ad_check_issue_conflicts
    cbnz x0, 49f

    // Exists in DB?
    add x0, x19, #AD_DB_ISSUES
    mov x1, x23
    bl ad_rec_find
    cbz x0, 45f
    mov x24, x0                     // stored DB M_REC*
    add x0, x19, #AD_DB_ICH
    mov x1, x23
    bl ad_kv_find
    cbz x0, 441f
    add x25, x0, #MKV_V
    b 442f
441: mov x25, #0
442: add x0, x19, #AD_ASKED
    mov x1, x23
    bl ad_strvec_has
    mov x4, x0                      // is_asked
    mov x0, x19
    mov x1, x24
    mov x2, x23
    mov x3, x25
    bl ad_compare_shared
    b 49f

45: // Create new issue! Clone & remap comment IDs
    mov x0, x23
    bl SYM(add_mg_clone_rec)
    mov x24, x0                     // cloned M_REC *
    ldr x25, [x24, #I_COMMENTS]
    ldr w26, [x24, #I_NCOMMENTS]
    mov x27, #0
451: cmp x27, x26
    b.hs 46f
    mov x9, #COMMENT_SIZE
    madd x28, x27, x9, x25          // COMMENT *c
    ldr x9, [sp, #232]
    add x9, x9, #1
    str x9, [sp, #232]
    // logical_payload_sha256 = sha256([issue_id, author, text, created_at])
    ADDR x10, SYM(g_ctx)
    ldr x11, [x10, #CTX_OUT_LEN]
    str x11, [sp, #240]
    AD_PUT_C '['
    ldp x0, x1, [x28, #C_ISSUE_ID]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x28, #C_AUTHOR]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x28, #C_TEXT]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x28, #C_CREATED_AT]
    bl SYM(out_quoted)
    AD_PUT_C ']'
    ldr x0, [sp, #240]
    add x1, sp, #216
    bl SYM(out_taken)
    add x0, x19, #AD_REMAPS
    mov x1, #RM_SIZE
    bl SYM(add_mg_vec_push)
    mov x10, x0
    ldp x11, x12, [x24, #I_ID]
    stp x11, x12, [x10, #RM_ID]
    ldr x11, [x28, #C_GIVEN]
    ldr x12, [sp, #232]
    stp x11, x12, [x10, #RM_OLD]
    str x12, [x28, #C_GIVEN]
    str x12, [x28, #C_NUMBER]
    ldp x0, x1, [sp, #216]
    add x2, x10, #RM_SHA
    bl SYM(add_mg_wt_sha256_hex)
    add x27, x27, #1
    b 451b

46: // Add relation counts to AD_REL_AFT and AD_REL_PLAN
    ldr w9, [x24, #I_NLABELS]
    ldr x10, [x19, #(AD_REL_AFT + AC_LBL)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_AFT + AC_LBL)]
    ldr x10, [x19, #(AD_REL_PLAN + AC_LBL)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_PLAN + AC_LBL)]

    ldr w9, [x24, #I_NDEPS]
    ldr x10, [x19, #(AD_REL_AFT + AC_DEP)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_AFT + AC_DEP)]
    ldr x10, [x19, #(AD_REL_PLAN + AC_DEP)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_PLAN + AC_DEP)]

    ldr w9, [x24, #I_NCOMMENTS]
    ldr x10, [x19, #(AD_REL_AFT + AC_CMT)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_AFT + AC_CMT)]
    ldr x10, [x19, #(AD_REL_PLAN + AC_CMT)]
    add x10, x10, x9
    str x10, [x19, #(AD_REL_PLAN + AC_CMT)]

    mov x0, x24
    add x1, sp, #216
    bl SYM(add_mg_content_hash)

    add x0, x19, #AD_SYNC_EH
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0, #MKV_V]

    add x0, x19, #AD_CREATED_IDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]

    add x0, x19, #AD_MUTS
    mov x1, #AM_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #1
    str x9, [x0, #AM_IS_NEW]
    str x24, [x0, #AM_REC]
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0, #AM_CHASH]

49: add x22, x22, #1
    b 41b

6:  // Any --resolve-source-id that was neither resolved nor conflicted -> not_applicable
    ldp x20, x21, [x19, #(AD_ASKED + MV_P)]
    mov x22, #0
61: cmp x22, x21
    b.hs 7f
    add x23, x20, x22, lsl #4
    add x0, x19, #AD_RES_USED_IDS
    mov x1, x23
    bl ad_strvec_has
    cbnz x0, 62f
    mov x0, x19
    mov x1, x23
    mov x2, #0
    bl ad_find_conf_issue
    cbnz x0, 62f
    mov x0, x19
    mov x1, x23
    ADDR x2, ad_r_not_app
    mov x3, #ad_r_not_app_len
    bl ad_record_simple
62: add x22, x22, #1
    b 61b

7:  // Sort AD_REMAPS by (id, old_id, new_id, sha)
    ldr x20, [x19, #(AD_REMAPS + MV_P)]
    ldr x21, [x19, #((AD_REMAPS + MV_P) + 8)]
    cmp x21, #2
    b.lo 9f
    mov x22, #1
71: cmp x22, x21
    b.hs 9f
    mov x23, x22
72: cbz x23, 75f
    sub x9, x23, #1
    mov x10, #RM_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x24
    mov x1, x25
    bl SYM(add_mg_str_cmp)
    cbnz x0, 73f
    ldr x9, [x24, #RM_OLD]
    ldr x10, [x25, #RM_OLD]
    cmp x9, x10
    b.lt 75f
    b.gt 74f
    ldr x9, [x24, #RM_NEW]
    ldr x10, [x25, #RM_NEW]
    cmp x9, x10
    b.lt 75f
    b.gt 74f
    add x0, x24, #RM_SHA
    add x1, x25, #RM_SHA
    bl SYM(add_mg_str_cmp)
73: cmp x0, #0
    b.le 75f
74: // Swap 48B entries x24 and x25
    ldp x9, x10, [x24]
    ldp x11, x12, [x24, #16]
    ldp x13, x14, [x24, #32]
    ldp x15, x16, [x25]
    ldp x17, x0, [x25, #16]
    ldp x1, x2, [x25, #32]
    stp x15, x16, [x24]
    stp x17, x0, [x24, #16]
    stp x1, x2, [x24, #32]
    stp x9, x10, [x25]
    stp x11, x12, [x25, #16]
    stp x13, x14, [x25, #32]
    sub x23, x23, #1
    b 72b
75: add x22, x22, #1
    b 71b

9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// ad_str_bsearch(x0=const M_VEC *sorted_strs, x1=const STR *key) -> idx or -1
.p2align 2
ad_str_bsearch:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0                     // lo
    mov x23, x20                    // hi
1:  cmp x22, x23
    b.hs 9f
    add x9, x22, x23
    lsr x20, x9, #1                 // mid
    add x0, x19, x20, lsl #4
    mov x1, x21
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    cmp x0, #0
    b.lt 2f
    mov x23, x20
    b 1b
2:  add x22, x20, #1
    b 1b
8:  mov x0, x20
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_u32vec_add_uniq(x0=M_VEC *v of u32, x1=u32 val)
.p2align 2
ad_u32vec_add_uniq:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w20, w1
    ldp x9, x10, [x19, #MV_P]
    mov x11, #0
1:  cmp x11, x10
    b.hs 2f
    ldr w12, [x9, x11, lsl #2]
    cmp w12, w20
    b.eq 9f
    add x11, x11, #1
    b 1b
2:  mov x0, x19
    mov x1, #4
    bl SYM(add_mg_vec_push)
    str w20, [x0]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_is_blocking_kind(x0=p, x1=n) -> 2 if parent-child, 1 if blocks/conditional-blocks/waits-for, 0 else
.p2align 2
ad_is_blocking_kind:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, ad_parent_child
    mov x3, #ad_parent_child_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, ad_blocks
    mov x3, #ad_blocks_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, ad_cond_blocks
    mov x3, #ad_cond_blocks_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, ad_waits_for
    mov x3, #ad_waits_for_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 7f
    mov x0, #0
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_kosaraju_cycles(x0=const M_VEC *recs of M_REC *, x1=M_VEC *rings_out of M_VEC(STR))
.p2align 2
ad_kosaraju_cycles:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_VEC nodes (24) of STR
    // [sp, #120..143]: M_VEC dfs_stack (24) of u64 (idx | done<<32)
    // [sp, #144..167]: M_VEC finished (24) of u32
    // [sp, #168..175]: M_VEC *fwd_adj (N * 24)
    // [sp, #176..183]: M_VEC *rev_adj (N * 24)
    // [sp, #184..191]: uint8_t *vis
    mov x19, x0                     // recs
    mov x20, x1                     // rings_out
    add x0, sp, #96
    mov x1, #96
    bl ad_memzero

    // 1. Collect all unique node IDs (issues + non-external blocking dep targets)
    ldp x21, x22, [x19, #MV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    ldr x24, [x21, x23, lsl #3]
    add x0, sp, #96
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]
    ldr x25, [x24, #I_DEPS]
    ldr w26, [x24, #I_NDEPS]
    mov x27, #0
11: cmp x27, x26
    b.hs 15f
    mov x9, #DEP_SIZE
    madd x28, x27, x9, x25
    ldp x0, x1, [x28, #D_TYPE]
    bl ad_is_blocking_kind
    cbz x0, 12f
    ldp x0, x1, [x28, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 12f
    add x0, sp, #96
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x28, #D_TARGET]
    stp x9, x10, [x0]
12: add x27, x27, #1
    b 11b
15: add x23, x23, #1
    b 1b

2:  add x0, sp, #96
    bl ad_strvec_dedup
    ldr x25, [sp, #(96 + MV_N)]     // N
    cbz x25, .Lkc_ret

    // Allocate fwd[N], rev[N], vis[N]
    mov x9, #MV_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    str x0, [sp, #168]
    mov x9, #MV_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    str x0, [sp, #176]
    add x0, x25, #16
    bl SYM(arena_alloc)
    str x0, [sp, #184]

    // 2. Build edges
    ldp x21, x22, [x19, #MV_P]
    mov x23, #0
21: cmp x23, x22
    b.hs 3f
    ldr x24, [x21, x23, lsl #3]
    add x0, sp, #96
    mov x1, x24
    bl ad_str_bsearch
    mov x26, x0                     // u_idx
    ldr x27, [x24, #I_DEPS]
    ldr w28, [x24, #I_NDEPS]
    mov x19, #0
22: cmp x19, x28
    b.hs 25f
    mov x9, #DEP_SIZE
    madd x24, x19, x9, x27
    ldp x0, x1, [x24, #D_TYPE]
    bl ad_is_blocking_kind
    cbz x0, 24f
    mov x25, x0                     // kind (1 or 2)
    ldp x0, x1, [x24, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 24f
    add x0, sp, #96
    add x1, x24, #D_TARGET
    bl ad_str_bsearch
    cmp x0, #0
    b.lt 24f
    // If kind==2 (parent-child): from=target(x0), to=u(x26); else from=u(x26), to=target(x0)
    cmp x25, #2
    b.eq 23f
    mov x24, x26                    // from
    mov x25, x0                     // to
    b 235f
23: mov x24, x0                     // from
    mov x25, x26                    // to
235: ldr x9, [sp, #168]
    mov x10, #MV_SIZE
    madd x0, x24, x10, x9
    mov w1, w25
    bl ad_u32vec_add_uniq
    ldr x9, [sp, #176]
    mov x10, #MV_SIZE
    madd x0, x25, x10, x9
    mov w1, w24
    bl ad_u32vec_add_uniq
24: add x19, x19, #1
    b 22b
25: add x23, x23, #1
    b 21b

3:  // 3. Kosaraju Pass 1 (iterative DFS on fwd)
    ldr x25, [sp, #(96 + MV_N)]     // N
    ldr x26, [sp, #184]             // vis
    mov x23, #0
31: cmp x23, x25
    b.hs 4f
    ldrb w9, [x26, x23]
    cbnz w9, 39f
    add x0, sp, #120
    mov x1, #8
    bl SYM(add_mg_vec_push)
    str x23, [x0]                   // done=0
32: ldr x9, [sp, #(120 + MV_N)]
    cbz x9, 39f
    sub x9, x9, #1
    str x9, [sp, #(120 + MV_N)]
    ldr x10, [sp, #(120 + MV_P)]
    ldr x24, [x10, x9, lsl #3]
    lsr x11, x24, #32
    and x24, x24, #0xffffffff
    cbz x11, 33f
    add x0, sp, #144
    mov x1, #4
    bl SYM(add_mg_vec_push)
    str w24, [x0]
    b 32b
33: ldrb w9, [x26, x24]
    cbnz w9, 32b
    mov w9, #1
    strb w9, [x26, x24]
    add x0, sp, #120
    mov x1, #8
    bl SYM(add_mg_vec_push)
    orr x9, x24, #(1 << 32)
    str x9, [x0]
    ldr x9, [sp, #168]
    mov x10, #MV_SIZE
    madd x11, x24, x10, x9
    ldp x27, x28, [x11, #MV_P]
    mov x22, #0
34: cmp x22, x28
    b.hs 32b
    ldr w21, [x27, x22, lsl #2]
    ldrb w9, [x26, x21]
    cbnz w9, 345f
    add x0, sp, #120
    mov x1, #8
    bl SYM(add_mg_vec_push)
    str x21, [x0]
345: add x22, x22, #1
    b 34b
39: add x23, x23, #1
    b 31b

4:  // 4. Kosaraju Pass 2 (pop finished in reverse, DFS on rev)
    mov x0, x26
    mov x1, x25
    bl ad_memzero                   // reuse vis as taken[]
    ldr x23, [sp, #(144 + MV_N)]    // fin_i from len down to 1
41: cbz x23, 5f
    sub x23, x23, #1
    ldr x9, [sp, #(144 + MV_P)]
    ldr w24, [x9, x23, lsl #2]      // start node
    ldrb w10, [x26, x24]
    cbnz w10, 41b
    mov w10, #1
    strb w10, [x26, x24]
    // Allocate ring M_VEC of STR (24B)
    mov x0, #MV_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // ring M_VEC*
    str xzr, [sp, #(120 + MV_N)]    // reuse dfs_stack
    add x0, sp, #120
    mov x1, #8
    bl SYM(add_mg_vec_push)
    str x24, [x0]
    mov x22, x24                    // remember first node for self-loop check
42: ldr x9, [sp, #(120 + MV_N)]
    cbz x9, 44f
    sub x9, x9, #1
    str x9, [sp, #(120 + MV_N)]
    ldr x10, [sp, #(120 + MV_P)]
    ldr x24, [x10, x9, lsl #3]
    // Push nodes[x24] to ring
    mov x0, x21
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldr x9, [sp, #(96 + MV_P)]
    add x9, x9, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    // Push untaken rev neighbors
    ldr x9, [sp, #176]
    mov x10, #MV_SIZE
    madd x11, x24, x10, x9
    ldp x27, x28, [x11, #MV_P]
    mov x19, #0
43: cmp x19, x28
    b.hs 42b
    ldr w9, [x27, x19, lsl #2]
    ldrb w10, [x26, x9]
    cbnz w10, 435f
    mov w10, #1
    strb w10, [x26, x9]
    str x9, [sp, #88]
    add x0, sp, #120
    mov x1, #8
    bl SYM(add_mg_vec_push)
    ldr x9, [sp, #88]
    str x9, [x0]
435: add x19, x19, #1
    b 43b

44: // Keep ring if len > 1 OR (len == 1 && self-loop in fwd[x22])
    ldr x9, [x21, #MV_N]
    cmp x9, #1
    b.hi 45f
    b.lo 41b
    ldr x9, [sp, #168]
    mov x10, #MV_SIZE
    madd x11, x22, x10, x9
    ldp x27, x28, [x11, #MV_P]
    mov x19, #0
441: cmp x19, x28
    b.hs 41b
    ldr w9, [x27, x19, lsl #2]
    cmp w9, w22
    b.eq 45f
    add x19, x19, #1
    b 441b

45: mov x0, x21
    bl ad_strvec_dedup
    mov x0, x20
    mov x1, #MV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x21]
    ldr x11, [x21, #16]
    stp x9, x10, [x0]
    str x11, [x0, #16]
    b 41b

5:  // 5. Sort rings_out lexicographically by ad_strvec_cmp
    ldp x21, x22, [x20, #MV_P]
    cmp x22, #2
    b.lo .Lkc_ret
    mov x23, #1
51: cmp x23, x22
    b.hs .Lkc_ret
    mov x24, x23
52: cbz x24, 55f
    sub x9, x24, #1
    mov x10, #MV_SIZE
    madd x0, x9, x10, x21
    madd x1, x24, x10, x21
    bl ad_strvec_cmp
    cmp x0, #0
    b.le 55f
    sub x9, x24, #1
    mov x10, #MV_SIZE
    madd x25, x9, x10, x21
    madd x26, x24, x10, x21
    ldp x11, x12, [x25]
    ldr x13, [x25, #16]
    ldp x14, x15, [x26]
    ldr x16, [x26, #16]
    stp x14, x15, [x25]
    str x16, [x25, #16]
    stp x11, x12, [x26]
    str x13, [x26, #16]
    mov x24, x9
    b 52b
55: add x23, x23, #1
    b 51b

.Lkc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// ad_bc_find_or_add(x0=M_VEC *bc of AD_BC_ENT, x1=const STR *id) -> AD_BC_ENT*
.p2align 2
ad_bc_find_or_add:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #MV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #ABC_SIZE
    madd x0, x23, x9, x21
    mov x1, x20
    bl SYM(add_mg_str_cmp)
    cbz x0, 8f
    add x23, x23, #1
    b 1b
2:  mov x0, x19
    mov x1, #ABC_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #ABC_ID]
    b 10f
8:  mov x9, #ABC_SIZE
    madd x0, x23, x9, x21
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_expected_blocked(x0=const M_VEC *recs, x1=M_VEC *bc_out of AD_BC_ENT): exact waits_among / blocked_map
.p2align 2
ad_expected_blocked:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_VEC children (24) of AD_BC_ENT (parent_id -> child_ids)
    // [sp, #120..143]: M_VEC queue (24) of STR
    // [sp, #144..167]: M_VEC seen (24) of STR
    // [sp, #168..183]: STR marker
    mov x19, x0                     // recs
    mov x20, x1                     // bc_out
    add x0, sp, #96
    mov x1, #96
    bl ad_memzero

    // Pass 1: collect parent-child map & direct blocking markers
    ldp x21, x22, [x19, #MV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    ldr x24, [x21, x23, lsl #3]     // M_REC *
    ldr x25, [x24, #I_DEPS]
    ldr w26, [x24, #I_NDEPS]
    mov x27, #0
11: cmp x27, x26
    b.hs 19f
    mov x9, #DEP_SIZE
    madd x28, x27, x9, x25          // DEP *d
    ldp x0, x1, [x28, #D_TYPE]
    bl ad_is_blocking_kind
    cbz x0, 18f
    cmp x0, #2
    b.ne 13f
    // parent-child: !starts_ext(from) && !starts_ext(target)
    ldp x0, x1, [x28, #D_ISSUE_ID]
    bl ad_starts_ext
    cbnz x0, 18f
    ldp x0, x1, [x28, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 18f
    add x0, sp, #96
    add x1, x28, #D_TARGET
    bl ad_bc_find_or_add
    add x0, x0, #ABC_BLK
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x28, #D_ISSUE_ID]
    stp x9, x10, [x0]
    b 18f

13: // blocks / conditional-blocks / waits-for
    ldp x0, x1, [x28, #D_TARGET]
    bl ad_starts_ext
    cbnz x0, 18f
    ldr x9, [x28, #(D_ISSUE_ID + 8)]
    cbz x9, 18f
    mov x0, x19
    add x1, x28, #D_TARGET
    bl ad_rec_find
    cbz x0, 14f
    mov x24, x0                     // target M_REC * (reload outer M_REC after!)
    ldr w9, [x24, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 18f
    ldp x0, x1, [x24, #I_STATUS]
    ADDR x2, ad_closed
    mov x3, #ad_closed_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 18f
    ldp x0, x1, [x24, #I_STATUS]
    ADDR x2, ad_tombstone
    mov x3, #ad_tombstone_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 18f
    ldp x9, x10, [x24, #I_STATUS]
    cbnz x10, 15f
14: ADDR x9, ad_s_unknown
    mov x10, #ad_s_unknown_len
15: // marker = dep_id + ":" + st_label
    str x9, [sp, #184]
    str x10, [sp, #192]
    ADDR x9, SYM(g_ctx)
    ldr x11, [x9, #CTX_OUT_LEN]
    str x11, [sp, #200]
    ldp x0, x1, [x28, #D_TARGET]
    bl SYM(out_bytes)
    AD_PUT_C ':'
    ldp x0, x1, [sp, #184]
    bl SYM(out_bytes)
    ldr x0, [sp, #200]
    add x1, sp, #168
    bl SYM(out_taken)
    mov x0, x20
    add x1, x28, #D_ISSUE_ID
    bl ad_bc_find_or_add
    add x0, x0, #ABC_BLK
    add x1, sp, #168
    bl ad_strvec_add_uniq
18: add x27, x27, #1
    b 11b
19: add x23, x23, #1
    b 1b

2:  // Pass 2: propagate blocked parents to children
    ldr x9, [sp, #(96 + MV_N)]
    cbz x9, 3f
    ldp x21, x22, [x20, #MV_P]
    cbz x22, 3f
    mov x23, #0
21: cmp x23, x22
    b.hs 22f
    add x0, sp, #120
    mov x1, #16
    bl SYM(add_mg_vec_push)
    mov x9, #ABC_SIZE
    madd x10, x23, x9, x21
    ldp x11, x12, [x10, #ABC_ID]
    stp x11, x12, [x0]
    add x23, x23, #1
    b 21b
22: ldr x9, [sp, #(120 + MV_N)]
    cbz x9, 3f
    sub x9, x9, #1
    str x9, [sp, #(120 + MV_N)]
    ldr x10, [sp, #(120 + MV_P)]
    add x24, x10, x9, lsl #4        // &parent_id STR
    add x0, sp, #144
    mov x1, x24
    bl ad_strvec_add_uniq
    cbz x0, 22b
    // Find parent in children map [sp, #96]
    ldp x25, x26, [sp, #(96 + MV_P)]
    mov x27, #0
23: cmp x27, x26
    b.hs 22b
    mov x9, #ABC_SIZE
    madd x0, x27, x9, x25
    mov x1, x24
    bl SYM(add_mg_str_cmp)
    cbz x0, 24f
    add x27, x27, #1
    b 23b
24: mov x9, #ABC_SIZE
    madd x28, x27, x9, x25
    // marker = parent_id + ":parent-blocked"
    ADDR x9, SYM(g_ctx)
    ldr x11, [x9, #CTX_OUT_LEN]
    str x11, [sp, #200]
    ldp x0, x1, [x24]
    bl SYM(out_bytes)
    AD_PUT ad_par_blocked
    ldr x0, [sp, #200]
    add x1, sp, #168
    bl SYM(out_taken)
    ldp x25, x26, [x28, #(ABC_BLK + MV_P)]
    mov x27, #0
25: cmp x27, x26
    b.hs 22b
    add x28, x25, x27, lsl #4       // &child_id STR
    mov x0, x20
    mov x1, x28
    bl ad_bc_find_or_add
    add x0, x0, #ABC_BLK
    add x1, sp, #168
    bl ad_strvec_add_uniq
    cbz x0, 255f
    add x0, sp, #120
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x28]
    stp x9, x10, [x0]
255: add x27, x27, #1
    b 25b

3:  // Pass 3: epic parents with open non-template children
    ldp x21, x22, [sp, #(96 + MV_P)]
    mov x23, #0
31: cmp x23, x22
    b.hs 4f
    mov x9, #ABC_SIZE
    madd x24, x23, x9, x21          // AD_BC_ENT (parent, children)
    mov x0, x19
    mov x1, x24
    bl ad_rec_find
    cbz x0, 39f
    ldp x0, x1, [x0, #I_TYPE]
    ADDR x2, ad_epic
    mov x3, #ad_epic_len
    bl SYM(add_mg_str_eq)
    cbz x0, 39f
    ldp x25, x26, [x24, #(ABC_BLK + MV_P)]
    mov x27, #0
32: cmp x27, x26
    b.hs 39f
    add x28, x25, x27, lsl #4       // &child_id
    mov x0, x19
    mov x1, x28
    bl ad_rec_find
    cbz x0, 35f
    mov x9, x0
    ldr w10, [x9, #I_BITS]
    tst w10, #IB_TEMPLATE
    b.ne 35f
    str x9, [sp, #184]
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, ad_closed
    mov x3, #ad_closed_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 35f
    ldr x9, [sp, #184]
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, ad_tombstone
    mov x3, #ad_tombstone_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 35f
    // marker = child_id + ":child-open"
    ADDR x9, SYM(g_ctx)
    ldr x11, [x9, #CTX_OUT_LEN]
    str x11, [sp, #200]
    ldp x0, x1, [x28]
    bl SYM(out_bytes)
    AD_PUT ad_child_open
    ldr x0, [sp, #200]
    add x1, sp, #168
    bl SYM(out_taken)
    mov x0, x20
    mov x1, x24
    bl ad_bc_find_or_add
    add x0, x0, #ABC_BLK
    add x1, sp, #168
    bl ad_strvec_add_uniq
35: add x27, x27, #1
    b 32b
39: add x23, x23, #1
    b 31b

4:  // Pass 4: sort bc_out by ABC_ID and sort+dedup each ABC_BLK
    ldp x21, x22, [x20, #MV_P]
    mov x23, #0
41: cmp x23, x22
    b.hs 42f
    mov x9, #ABC_SIZE
    madd x0, x23, x9, x21
    add x0, x0, #ABC_BLK
    bl ad_strvec_dedup
    add x23, x23, #1
    b 41b
42: cmp x22, #2
    b.lo 9f
    mov x0, #ABC_SIZE
    bl SYM(arena_alloc)
    mov x27, x0
    mov x23, #1
43: cmp x23, x22
    b.hs 9f
    mov x24, x23
44: cbz x24, 45f
    sub x9, x24, #1
    mov x10, #ABC_SIZE
    madd x0, x9, x10, x21
    madd x1, x24, x10, x21
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 45f
    sub x9, x24, #1
    mov x10, #ABC_SIZE
    madd x25, x9, x10, x21
    madd x26, x24, x10, x21
    mov x0, x27
    mov x1, x25
    mov x2, #ABC_SIZE
    bl ad_memcpy
    mov x0, x25
    mov x1, x26
    mov x2, #ABC_SIZE
    bl ad_memcpy
    mov x0, x26
    mov x1, x27
    mov x2, #ABC_SIZE
    bl ad_memcpy
    sub x24, x24, #1
    b 44b
45: add x23, x23, #1
    b 43b

9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// ad_actual_blocked(x0=const M_VEC *bc_raw of AD_RAW_ROW, x1=M_VEC *bc_out of AD_BC_ENT) -> 0 ok, >0 err, NOT_MINE
.p2align 2
ad_actual_blocked:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  JSONV jv (24)
    // [sp, #120..151]: JSONV_ERR jerr (32)
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1                     // bc_out
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    add x9, x19, x22, lsl #4
    ldr x23, [x9, #ARR_VALS]
    ldr x9, [x23, #(0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lab_nm
    ldr x9, [x23, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lab_nm
    ldp x0, x1, [x23, #(1 * DV_SIZE + DV_PTR)]
    add x2, sp, #96
    add x3, sp, #120
    bl SYM(jsonv_parse)
    cbz x0, 2f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bc_json1
    ldp x0, x1, [x23, #(0 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    AD_PUT ad_e_bc_json2
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    mov x0, x24
    bl ad_err_cfg_from
    b .Lab_ret
2:  ldr x9, [sp, #96]
    cmp x9, #JV_ARRAY
    b.ne .Lab_bad_arr
    mov x0, x21
    add x1, x23, #(0 * DV_SIZE + DV_PTR)
    bl ad_bc_find_or_add
    mov x24, x0
    ldp x25, x26, [sp, #104]        // JSONV *elems, count
    cbz x26, .Lab_emp
    mov x27, #0
3:  cmp x27, x26
    b.hs 4f
    mov x9, #24
    madd x28, x27, x9, x25
    ldr x9, [x28]
    cmp x9, #JV_STR
    b.ne .Lab_bad_arr
    add x0, x24, #ABC_BLK
    add x1, x28, #8
    bl ad_strvec_add_uniq
    add x27, x27, #1
    b 3b
4:  add x0, x24, #ABC_BLK
    bl ad_strvec_dedup
    ldr x9, [x24, #(ABC_BLK + MV_N)]
    cbz x9, .Lab_emp
    add x22, x22, #1
    b 1b

.Lab_emp:
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bc_json1
    ldp x0, x1, [x23, #(0 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    AD_PUT ad_e_bc_emp2
    mov x0, x24
    bl ad_err_cfg_from
    b .Lab_ret
.Lab_bad_arr:
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_bc_json1
    ldp x0, x1, [x23, #(0 * DV_SIZE + DV_PTR)]
    bl SYM(out_bytes)
    AD_PUT ad_e_bc_json2
    AD_PUT ad_e_arr_end
    mov x0, x24
    bl ad_err_cfg_from
    b .Lab_ret

8:  // Sort bc_out by ABC_ID
    ldp x21, x22, [x21, #MV_P]
    cmp x22, #2
    b.lo 89f
    mov x0, #ABC_SIZE
    bl SYM(arena_alloc)
    mov x27, x0
    mov x23, #1
81: cmp x23, x22
    b.hs 89f
    mov x24, x23
82: cbz x24, 85f
    sub x9, x24, #1
    mov x10, #ABC_SIZE
    madd x0, x9, x10, x21
    madd x1, x24, x10, x21
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 85f
    sub x9, x24, #1
    mov x10, #ABC_SIZE
    madd x25, x9, x10, x21
    madd x26, x24, x10, x21
    mov x0, x27
    mov x1, x25
    mov x2, #ABC_SIZE
    bl ad_memcpy
    mov x0, x25
    mov x1, x26
    mov x2, #ABC_SIZE
    bl ad_memcpy
    mov x0, x26
    mov x1, x27
    mov x2, #ABC_SIZE
    bl ad_memcpy
    sub x24, x24, #1
    b 82b
85: add x23, x23, #1
    b 81b
89: mov x0, #0
    b .Lab_ret
.Lab_nm:
    mov x0, #NOT_MINE
.Lab_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ad_compute_child_counters(x0=const M_VEC *recs, x1=M_VEC *cc_out of AD_CC_ENT): exact sqlwrite::children_in
.p2align 2
ad_compute_child_counters:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR parent, [sp, #96]: saved idx
    mov x19, x0                     // recs
    mov x20, x1                     // cc_out
    ldp x21, x22, [x19, #MV_P]
    mov x23, #0
1:  cmp x23, x22
    b.hs 5f
    ldr x9, [x21, x23, lsl #3]
    ldp x10, x11, [x9, #I_ID]
    // Find last '.' in id[0..x11]
    mov x12, x11
2:  cbz x12, 4f
    sub x12, x12, #1
    ldrb w13, [x10, x12]
    cmp w13, #'.'
    b.ne 2b
    cbz x12, 4f                     // parent must be non-empty
    add x13, x12, #1
    cmp x13, x11
    b.hs 4f                         // suffix must be non-empty
    mov x24, #0                     // child num
3:  cmp x13, x11
    b.hs 35f
    ldrb w14, [x10, x13]
    sub w14, w14, #'0'
    cmp w14, #10
    b.hs 4f
    mov x15, #10
    madd x24, x24, x15, x14
    add x13, x13, #1
    b 3b
35: // Check parent exists in recs!
    stp x10, x12, [sp, #80]
    mov x0, x19
    add x1, sp, #80
    bl ad_rec_find
    cbz x0, 4f
    // Find or insert parent in cc_out
    ldp x25, x26, [x20, #MV_P]
    mov x13, #0
36: cmp x13, x26
    b.hs 38f
    add x0, x25, x13, lsl #5
    add x1, sp, #80
    str x13, [sp, #96]
    bl SYM(add_mg_str_cmp)
    ldr x13, [sp, #96]
    cbz x0, 37f
    add x13, x13, #1
    b 36b
37: add x9, x25, x13, lsl #5
    ldr x10, [x9, #ACC_LAST]
    cmp x24, x10
    csel x10, x24, x10, hi
    str x10, [x9, #ACC_LAST]
    b 4f
38: mov x0, x20
    mov x1, #ACC_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0, #ACC_PARENT]
    str x24, [x0, #ACC_LAST]
4:  add x23, x23, #1
    b 1b

5:  // Sort cc_out by ACC_PARENT
    ldp x21, x22, [x20, #MV_P]
    cmp x22, #2
    b.lo 9f
    mov x23, #1
51: cmp x23, x22
    b.hs 9f
    mov x24, x23
52: cbz x24, 55f
    sub x9, x24, #1
    add x0, x21, x9, lsl #5
    add x1, x21, x24, lsl #5
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 55f
    sub x9, x24, #1
    add x10, x21, x9, lsl #5
    add x11, x21, x24, lsl #5
    ldp x12, x13, [x10]
    ldp x14, x15, [x10, #16]
    ldp x16, x17, [x11]
    ldp x0, x1, [x11, #16]
    stp x16, x17, [x10]
    stp x0, x1, [x10, #16]
    stp x12, x13, [x11]
    stp x14, x15, [x11, #16]
    mov x24, x9
    b 52b
55: add x23, x23, #1
    b 51b

9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret


// ============================================================================
// SECTION 4: Plan Builder, Receipt JSON/Text Renderers, Apply & Entrypoint
// ============================================================================
RODATA
TEXT_LIT ad_b_slash,       "/"
TEXT_LIT ad_s_db_post_j,   "[\"database_poststate_changed\"]"
TEXT_LIT ad_s_db_post_t,   "[DatabasePoststateChanged]"
TEXT_LIT ad_s_post_empty,  "[]"

TEXT

// ad_parent_dir(x0=const STR *canon_dir, x1=STR *root_out): parent directory of canon_dir
.p2align 2
ad_parent_dir:
    ldp x9, x10, [x0]
    // Trim trailing '/' if len > 1
1:  cmp x10, #1
    b.ls 2f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    CMP_SEP w12
    b.ne 2f
    mov x10, x11
    b 1b
2:  // Scan backwards for '/'
    mov x11, x10
3:  cbz x11, 5f
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    CMP_SEP w12
    b.ne 3b
    cbnz x11, 4f
    mov x11, #1                     // root is "/"
4:  stp x9, x11, [x1]
    ret
5:  stp xzr, xzr, [x1]
    ret

// ad_bc_equal(x0=const M_VEC *a, x1=const M_VEC *b) -> 1 if equal else 0
.p2align 2
ad_bc_equal:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    ldp x21, x22, [x1, #MV_P]
    cmp x20, x22
    b.ne 9f
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    mov x9, #ABC_SIZE
    madd x0, x23, x9, x19
    madd x1, x23, x9, x21
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    mov x9, #ABC_SIZE
    madd x0, x23, x9, x19
    add x0, x0, #ABC_BLK
    madd x1, x23, x9, x21
    add x1, x1, #ABC_BLK
    bl ad_strvec_cmp
    cbnz x0, 9f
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

// ad_cc_equal(x0=const M_VEC *a, x1=const M_VEC *b) -> 1 if equal else 0
.p2align 2
ad_cc_equal:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    ldp x21, x22, [x1, #MV_P]
    cmp x20, x22
    b.ne 9f
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23, lsl #5
    add x1, x21, x23, lsl #5
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    add x9, x19, x23, lsl #5
    add x10, x21, x23, lsl #5
    ldr x11, [x9, #ACC_LAST]
    ldr x12, [x10, #ACC_LAST]
    cmp x11, x12
    b.ne 9f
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

// ad_kv_equal(x0=const M_VEC *a, x1=const M_VEC *b) -> 1 if equal else 0
.p2align 2
ad_kv_equal:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #MV_P]
    ldp x21, x22, [x1, #MV_P]
    cmp x20, x22
    b.ne 9f
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23, lsl #5
    add x1, x21, x23, lsl #5
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
    add x0, x19, x23, lsl #5
    add x0, x0, #MKV_V
    add x1, x21, x23, lsl #5
    add x1, x1, #MKV_V
    bl SYM(add_mg_str_cmp)
    cbnz x0, 9f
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

// ad_out_shown_text(x0=p, x1=n): emits JSON-quoted "text:<bytes>"
.p2align 2
ad_out_shown_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // Build "text:" + bytes in arena, then out_quoted
    mov x19, x0
    mov x20, x1
    add x0, x20, #6
    bl SYM(arena_alloc)
    str x0, [sp, #32]
    ADDR x1, ad_s_text_pfx
    mov x2, #5
    bl ad_memcpy
    ldr x0, [sp, #32]
    add x0, x0, #5
    mov x1, x19
    mov x2, x20
    bl ad_memcpy
    ldr x0, [sp, #32]
    add x1, x20, #5
    bl SYM(out_quoted)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ad_out_shown_int(x0=i64 val): emits JSON-quoted "integer:<val>"
.p2align 2
ad_out_shown_int:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT_C '"'
    AD_PUT ad_s_int_pfx
    mov x0, x19
    bl SYM(out_i64)
    AD_PUT_C '"'
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_dv_set_text(x0=DB_VAL *dv, x1=p, x2=n)
.p2align 2
ad_dv_set_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// ad_dv_set_int(x0=DB_VAL *dv, x1=i64 v)
.p2align 2
ad_dv_set_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    ret

// ad_emit_sdiff_json(x0=const AD_SDIFF *sd, x1=uint64_t is_update)
.p2align 2
ad_emit_sdiff_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    AD_PUT ad_wj_iid
    ldp x0, x1, [x19, #SD_ID]
    bl SYM(out_quoted)
    cbz x20, 1f
    AD_PUT ad_wj_res
    ldr x9, [x19, #SD_IS_CLOSURE]
    cbz x9, 11f
    ADDR x0, ad_res_mono
    mov x1, #ad_res_mono_len
    b 12f
11: ADDR x0, ad_res_expl
    mov x1, #ad_res_expl_len
12: bl SYM(out_quoted)
1:  AD_PUT ad_wj_cf
    ldp x0, x1, [x19, #(SD_FIELDS + MV_P)]
    bl ad_out_str_arr
    AD_PUT ad_wj_dsha
    ldp x0, x1, [x19, #SD_DIFF_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_wj_bsha
    ldp x0, x1, [x19, #SD_BEFORE_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_wj_asha
    ldp x0, x1, [x19, #SD_AFTER_SHA]
    bl SYM(out_quoted)
    cbz x20, 2f
    AD_PUT ad_wj_rsha
    ldp x0, x1, [x19, #SD_REL_SHA]
    bl SYM(out_quoted)
2:  AD_PUT_C '}'
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_emit_rdiff_json(x0=const AD_RDIFF *rd)
.p2align 2
ad_emit_rdiff_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT ad_wj_iid
    ldp x0, x1, [x19, #RD_ID]
    bl SYM(out_quoted)
    AD_PUT ad_wj_r_cls
    ldp x0, x1, [x19, #(RD_CLASSES + MV_P)]
    bl ad_out_str_arr
    AD_PUT ad_wj_r_bcnt
    add x0, x19, #RD_BEF_CNT
    bl ad_out_counts_json
    AD_PUT ad_wj_r_acnt
    add x0, x19, #RD_AFT_CNT
    bl ad_out_counts_json
    AD_PUT ad_wj_bsha
    ldp x0, x1, [x19, #RD_BEF_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_wj_asha
    ldp x0, x1, [x19, #RD_AFT_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_wj_r_add
    ldp x0, x1, [x19, #(RD_ADDED + MV_P)]
    bl ad_out_str_arr
    AD_PUT ad_wj_r_rem
    ldp x0, x1, [x19, #(RD_REMOVED + MV_P)]
    bl ad_out_str_arr
    AD_PUT ad_wj_dsha
    ldp x0, x1, [x19, #RD_DIFF_SHA]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_emit_detail_json(x0=const AD_DETAIL *det)
.p2align 2
ad_emit_detail_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    AD_PUT ad_wj_d_reas
    ldp x0, x1, [x19, #DT_REASON]
    bl SYM(out_quoted)
    AD_PUT ad_wj_d_kind
    ldp x0, x1, [x19, #DT_KIND]
    bl SYM(out_quoted)
    ldr x9, [x19, #DT_HAS_ORD]
    cbz x9, 1f
    AD_PUT ad_wj_d_ord
    ldr x0, [x19, #DT_ORD]
    bl SYM(out_u64)
1:  ldr x9, [x19, #(DT_RELATED + MV_N)]
    cbz x9, 2f
    AD_PUT ad_wj_d_rel
    ldp x0, x1, [x19, #(DT_RELATED + MV_P)]
    bl ad_out_str_arr
2:  ldr x9, [x19, #(DT_SUBCODES + MV_N)]
    cbz x9, 3f
    AD_PUT ad_wj_d_sub
    ldp x0, x1, [x19, #(DT_SUBCODES + MV_P)]
    bl ad_out_str_arr
3:  ldr x9, [x19, #DT_VAL_SHA]
    cbz x9, 4f
    AD_PUT ad_wj_d_val
    ldp x0, x1, [x19, #DT_VAL_SHA]
    bl SYM(out_quoted)
4:  AD_PUT ad_wj_d_sha
    ldp x0, x1, [x19, #DT_DIGEST]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_out_pc_bool_json(x0=key_p, x1=key_n, x2=val: 0=None, 1=Some(false), 2=Some(true))
.p2align 2
ad_out_pc_bool_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbz x2, 9f
    mov x19, x2
    bl SYM(out_bytes)
    sub x0, x19, #1
    bl ad_out_bool
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ad_emit_receipt_json(x0=AD_CTX *ad, x1=uint64_t with_nl): emits exact AdditiveReconcileReceipt JSON
.p2align 2
ad_emit_receipt_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // ad
    mov x20, x1                     // with_nl

    AD_PUT ad_rj_01
    ADDR x0, ad_schema_name
    mov x1, #ad_schema_name_len
    bl SYM(out_quoted)
    AD_PUT ad_rj_02
    ADDR x0, ad_algorithm
    mov x1, #ad_algorithm_len
    bl SYM(out_quoted)
    AD_PUT ad_rj_03
    ADDR x0, ad_tool_ver
    mov x1, #ad_tool_ver_len
    bl SYM(out_quoted)
    AD_PUT ad_rj_04
    ldr x0, [x19, #AD_PLAN_SHA]
    ldr x1, [x19, #(AD_PLAN_SHA + 8)]
    cbnz x0, 1f
    ADDR x0, ad_dot
    mov x1, #0
1:  bl SYM(out_quoted)
    AD_PUT ad_rj_05
    ldr x0, [x19, #AD_STATUS_STR]
    ldr x1, [x19, #(AD_STATUS_STR + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_06
    ldp x0, x1, [x19, #(AD_WS + AP_SHOWN)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_07
    ldp x0, x1, [x19, #(AD_WS + AP_PATH_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_08
    ldp x0, x1, [x19, #(AD_WS + AP_ID_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_09
    ldp x0, x1, [x19, #(AD_SRC + AP_SHOWN)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_10
    ldp x0, x1, [x19, #(AD_SRC + AP_PATH_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_11
    ldp x0, x1, [x19, #(AD_SRC + AP_ID_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_12
    ldp x0, x1, [x19, #(AD_DBP + AP_SHOWN)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_13
    ldp x0, x1, [x19, #(AD_DBP + AP_PATH_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_14
    ldp x0, x1, [x19, #(AD_DBP + AP_ID_SHA)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_15
    ADDR x0, ad_authority
    mov x1, #ad_authority_len
    bl SYM(out_quoted)
    AD_PUT ad_rj_16
    ldp x0, x1, [x19, #AD_LOCK_SHA]
    bl SYM(out_quoted)

    // 5 optional postcommit bools
    ADDR x0, ad_rj_17
    mov x1, #ad_rj_17_len
    ldr x2, [x19, #AD_PC_DB_AUTH]
    bl ad_out_pc_bool_json
    ADDR x0, ad_rj_18
    mov x1, #ad_rj_18_len
    ldr x2, [x19, #AD_PC_DB_POST]
    bl ad_out_pc_bool_json
    ADDR x0, ad_rj_19
    mov x1, #ad_rj_19_len
    ldr x2, [x19, #AD_PC_WS_AUTH]
    bl ad_out_pc_bool_json
    ADDR x0, ad_rj_20
    mov x1, #ad_rj_20_len
    ldr x2, [x19, #AD_PC_SRC]
    bl ad_out_pc_bool_json
    ADDR x0, ad_rj_21
    mov x1, #ad_rj_21_len
    ldr x2, [x19, #AD_PC_FK]
    bl ad_out_pc_bool_json

    // postcommit_failures array
    AD_PUT ad_rj_22
    AD_PUT_C '['
    ldr x21, [x19, #AD_PC_FAIL_BITS]
    mov x22, #0
    tst x21, #1
    b.eq 21f
    ADDR x0, ad_pf_fk
    mov x1, #ad_pf_fk_len
    bl SYM(out_quoted)
    mov x22, #1
21: tst x21, #2
    b.eq 22f
    cbz x22, 211f
    AD_PUT_C ','
211: ADDR x0, ad_pf_db_auth
    mov x1, #ad_pf_db_auth_len
    bl SYM(out_quoted)
    mov x22, #1
22: tst x21, #4
    b.eq 23f
    cbz x22, 221f
    AD_PUT_C ','
221: ADDR x0, ad_pf_db_post
    mov x1, #ad_pf_db_post_len
    bl SYM(out_quoted)
    mov x22, #1
23: tst x21, #8
    b.eq 24f
    cbz x22, 231f
    AD_PUT_C ','
231: ADDR x0, ad_pf_ws_auth
    mov x1, #ad_pf_ws_auth_len
    bl SYM(out_quoted)
    mov x22, #1
24: tst x21, #16
    b.eq 25f
    cbz x22, 241f
    AD_PUT_C ','
241: ADDR x0, ad_pf_src
    mov x1, #ad_pf_src_len
    bl SYM(out_quoted)
25: AD_PUT_C ']'

    AD_PUT ad_rj_23
    ldr x9, [x19, #AD_DB_PREFIX]
    cbz x9, 3f
    AD_PUT ad_rj_24
    ldr x0, [x19, #AD_DB_PREFIX]
    ldr x1, [x19, #(AD_DB_PREFIX + 8)]
    bl SYM(out_quoted)
3:  AD_PUT ad_rj_25
    ldp x0, x1, [x19, #AD_SRC_RAW_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_rj_26
    ldp x0, x1, [x19, #AD_SRC_CNT_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_rj_27
    ldp x0, x1, [x19, #AD_SRC_PROJ_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_rj_28
    ldr x0, [x19, #AD_SRC_SIZE]
    bl SYM(out_u64)
    AD_PUT ad_rj_29
    ldp x0, x1, [x19, #AD_SRC_MTIME]
    bl SYM(out_quoted)
    AD_PUT ad_rj_30
    ldp x0, x1, [x19, #AD_SRC_MTIME]
    bl SYM(out_quoted)
    AD_PUT ad_rj_31
    ldr x0, [x19, #(AD_SRC_ISSUES + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_32
    ldr x0, [x19, #AD_WIT_BEF_JSON]
    ldr x1, [x19, #(AD_WIT_BEF_JSON + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_33
    ldr x0, [x19, #AD_EXP_WIT_JSON]
    ldr x1, [x19, #(AD_EXP_WIT_JSON + 8)]
    bl SYM(out_bytes)
    ldr x9, [x19, #AD_AFT_WIT_JSON]
    cbz x9, 4f
    AD_PUT ad_rj_34
    ldr x0, [x19, #AD_AFT_WIT_JSON]
    ldr x1, [x19, #(AD_AFT_WIT_JSON + 8)]
    bl SYM(out_bytes)
4:  AD_PUT ad_rj_35
    AD_PUT ad_j_hlth_ok
    ldr x9, [x19, #AD_HAS_HLTH_AFT]
    cbz x9, 5f
    AD_PUT ad_rj_36
    AD_PUT ad_j_hlth_ok
5:  AD_PUT ad_rj_37
    ldr x0, [x19, #(AD_CREATED_IDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_38
    ldr x0, [x19, #AD_J_CREATED]
    ldr x1, [x19, #(AD_J_CREATED + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_39
    ldr x0, [x19, #AD_M_CREATED]
    ldr x1, [x19, #(AD_M_CREATED + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_40
    ldr x0, [x19, #(AD_SCALAR_UPDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_41
    ldr x0, [x19, #AD_J_UPDATED]
    ldr x1, [x19, #(AD_J_UPDATED + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_42
    ldr x0, [x19, #AD_M_UPDATED]
    ldr x1, [x19, #(AD_M_UPDATED + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_43
    ldr x0, [x19, #AD_J_REQ_RES]
    ldr x1, [x19, #(AD_J_REQ_RES + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_44
    ldr x0, [x19, #AD_M_REQ_RES]
    ldr x1, [x19, #(AD_M_REQ_RES + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_45
    ldr x0, [x19, #AD_J_USED_RES]
    ldr x1, [x19, #(AD_J_USED_RES + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_46
    ldr x0, [x19, #AD_M_USED_RES]
    ldr x1, [x19, #(AD_M_USED_RES + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_47
    ldr x0, [x19, #AD_J_SCALARS]
    ldr x1, [x19, #(AD_J_SCALARS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_48
    ldr x0, [x19, #AD_M_SCALARS]
    ldr x1, [x19, #(AD_M_SCALARS + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_49
    ldr x0, [x19, #(AD_REPAIRS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_50
    ldr x0, [x19, #AD_J_REPAIRS]
    ldr x1, [x19, #(AD_J_REPAIRS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_51
    ldr x0, [x19, #AD_M_REPAIRS]
    ldr x1, [x19, #(AD_M_REPAIRS + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_52
    ldr x0, [x19, #AD_J_REP_IDS]
    ldr x1, [x19, #(AD_J_REP_IDS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_53
    ldr x0, [x19, #AD_M_REP_IDS]
    ldr x1, [x19, #(AD_M_REP_IDS + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_54
    ldr x0, [x19, #AD_APPLIED_REP]
    bl SYM(out_u64)
    AD_PUT ad_rj_55
    ldr x0, [x19, #(AD_EQUAL_IDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_56
    ldr x0, [x19, #AD_J_EQUAL]
    ldr x1, [x19, #(AD_J_EQUAL + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_57
    ldr x0, [x19, #AD_M_EQUAL]
    ldr x1, [x19, #(AD_M_EQUAL + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_58
    ldr x0, [x19, #AD_SKIP_EPH]
    bl SYM(out_u64)
    AD_PUT ad_rj_59
    ldr x0, [x19, #(AD_SYNC_EH + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_60
    ldr x0, [x19, #(AD_UPD_EH + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_61
    ldr x0, [x19, #AD_APPLIED_EH]
    bl SYM(out_u64)
    AD_PUT ad_rj_62
    ldr x0, [x19, #AD_DIRTY_CLR]
    bl SYM(out_u64)
    AD_PUT ad_rj_63
    ldr x0, [x19, #AD_APPLIED_DIRTY]
    bl SYM(out_u64)
    AD_PUT ad_rj_64
    ldr x0, [x19, #(AD_CONF_ISSUES + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_65
    ldr x0, [x19, #AD_CONF_OCC]
    bl SYM(out_u64)
    AD_PUT ad_rj_66
    ldr x0, [x19, #(AD_DBONLY_IDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_rj_67
    ldr x0, [x19, #AD_J_DBONLY]
    ldr x1, [x19, #(AD_J_DBONLY + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_68
    ldr x0, [x19, #AD_M_DBONLY]
    ldr x1, [x19, #(AD_M_DBONLY + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_69
    ldr x0, [x19, #AD_J_CONF_REAS]
    ldr x1, [x19, #(AD_J_CONF_REAS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_70
    ldr x0, [x19, #AD_J_CONF_IDS]
    ldr x1, [x19, #(AD_J_CONF_IDS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_71
    ldr x0, [x19, #AD_M_CONF_IDS]
    ldr x1, [x19, #(AD_M_CONF_IDS + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_72
    ldr x0, [x19, #AD_J_CONF_WIT]
    ldr x1, [x19, #(AD_J_CONF_WIT + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_73
    ldr x0, [x19, #AD_M_CONF_WIT]
    ldr x1, [x19, #(AD_M_CONF_WIT + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_74
    ldr x0, [x19, #AD_J_CONF_SD]
    ldr x1, [x19, #(AD_J_CONF_SD + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_75
    ldr x0, [x19, #AD_M_CONF_SD]
    ldr x1, [x19, #(AD_M_CONF_SD + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_76
    ldr x0, [x19, #AD_J_CONF_RD]
    ldr x1, [x19, #(AD_J_CONF_RD + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_77
    ldr x0, [x19, #AD_M_CONF_RD]
    ldr x1, [x19, #(AD_M_CONF_RD + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_78
    ldr x0, [x19, #AD_J_REMAPS]
    ldr x1, [x19, #(AD_J_REMAPS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_rj_79
    ldr x0, [x19, #AD_M_REMAPS]
    ldr x1, [x19, #(AD_M_REMAPS + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_80
    ldr x0, [x19, #AD_PRE_CYCLES]
    bl SYM(out_u64)
    AD_PUT ad_rj_81
    ldr x0, [x19, #AD_PROJ_CYCLES]
    bl SYM(out_u64)
    AD_PUT ad_rj_82
    ldr x0, [x19, #AD_NEW_CYCLES]
    bl SYM(out_u64)
    AD_PUT ad_rj_83
    add x0, x19, #AD_DB_REL_BEF
    bl ad_out_counts_json
    AD_PUT ad_rj_84
    add x0, x19, #AD_REL_AFT
    bl ad_out_counts_json
    AD_PUT ad_rj_85
    add x0, x19, #AD_REL_PLAN
    bl ad_out_counts_json
    AD_PUT ad_rj_86
    add x0, x19, #AD_REL_APP
    bl ad_out_counts_json
    AD_PUT ad_rj_87
    ldr x0, [x19, #AD_D_ISS_RAW]
    ldr x1, [x19, #(AD_D_ISS_RAW + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_88
    ldr x0, [x19, #AD_D_ISS_SEM]
    ldr x1, [x19, #(AD_D_ISS_SEM + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_89
    ldr x0, [x19, #AD_D_ISS_ICH]
    ldr x1, [x19, #(AD_D_ISS_ICH + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_90
    ldr x0, [x19, #AD_D_EH]
    ldr x1, [x19, #(AD_D_EH + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_91
    ldr x0, [x19, #AD_D_DIRTY]
    ldr x1, [x19, #(AD_D_DIRTY + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_92
    ldr x0, [x19, #AD_D_META]
    ldr x1, [x19, #(AD_D_META + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_93
    ldr x0, [x19, #AD_D_BC]
    ldr x1, [x19, #(AD_D_BC + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_94
    ldr x0, [x19, #AD_D_CC]
    ldr x1, [x19, #(AD_D_CC + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_95
    ldr x0, [x19, #AD_D_SEQ]
    ldr x1, [x19, #(AD_D_SEQ + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_96
    ldr x0, [x19, #AD_DB_EVENTS]
    bl SYM(out_u64)
    AD_PUT ad_rj_97
    ldr x0, [x19, #AD_DB_EVENTS]
    bl SYM(out_u64)
    AD_PUT ad_rj_98
    ldr x0, [x19, #AD_DB_EV_SHA]
    ldr x1, [x19, #(AD_DB_EV_SHA + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_99
    ldr x0, [x19, #AD_DB_EV_SHA]
    ldr x1, [x19, #(AD_DB_EV_SHA + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_rj_100
    ldr x0, [x19, #AD_CACHE_REB]
    bl ad_out_bool
    AD_PUT ad_rj_101
    ldr x0, [x19, #AD_CACHE_PERF]
    bl ad_out_bool
    AD_PUT ad_rj_102
    ldr x0, [x19, #AD_META_UPD]
    bl ad_out_bool
    AD_PUT ad_rj_103
    ldr x0, [x19, #AD_META_CHG]
    bl ad_out_bool
    AD_PUT ad_rj_104
    cbz x20, 9f
    AD_PUT_C 10
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ad_build_plan(x0=AD_CTX *ad) -> 0 ok, >0 emitted err, NOT_MINE
.p2align 2
ad_build_plan:
    sub sp, sp, #544
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  M_VEC expected (24) of M_REC*
    // [sp, #120..143]: M_VEC rings_bef (24) of M_VEC(STR)
    // [sp, #144..167]: M_VEC rings_aft (24) of M_VEC(STR)
    // [sp, #168..191]: M_VEC exp_dirty (24) of M_KV
    // [sp, #192..215]: M_VEC hashes_after (24) of M_KV
    // [sp, #216..239]: M_VEC exp_eh_rows (24) of AD_EH_ROW
    // [sp, #240..263]: M_VEC exp_raw_iss (24) of AD_RAW_ROW
    // [sp, #264..287]: M_VEC exp_ich (24) of M_KV
    // [sp, #288..311]: M_VEC exp_bc (24) of AD_BC_ENT
    // [sp, #312..335]: M_VEC act_bc (24) of AD_BC_ENT
    // [sp, #336..359]: M_VEC exp_lbl (24) of AD_RAW_ROW
    // [sp, #360..383]: M_VEC exp_dep (24) of AD_RAW_ROW
    // [sp, #384..407]: M_VEC exp_cmt (24) of AD_RAW_ROW
    // [sp, #408..431]: M_VEC exp_seq (24) of AD_SEQ_ENT
    // [sp, #432..455]: M_VEC exp_meta (24) of M_KV
    // [sp, #456..471]: STR tmp1 / lbl_sha
    // [sp, #472..487]: STR tmp2 / dep_sha
    // [sp, #488..503]: STR tmp3 / cmt_sha
    // [sp, #504..519]: STR meta_rows_sha / cc_rows_sha / seq_rows_sha (allocated on heap in 64B block!)
    // [sp, #520..527]: STR *shas6 (6 * 16 = 96B: 0=lbl, 16=dep, 32=cmt, 48=meta_rows, 64=cc_rows, 80=seq_rows)
    // [sp, #528..535]: saved scratch / mark
    mov x19, x0                     // ad
    add x0, sp, #96
    mov x1, #440
    bl ad_memzero
    mov x0, #96
    bl SYM(arena_alloc)
    str x0, [sp, #520]              // shas6

    // 1. Run per-issue classification
    mov x0, x19
    bl ad_find_all

    // 2. Build expected issues = DB issues + applied mutations, sorted by id
    ldr x20, [x19, #(AD_DB_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    add x0, sp, #96
    mov x1, #8
    bl SYM(add_mg_vec_push)
    ldr x9, [x20, x22, lsl #3]
    str x9, [x0]
    add x22, x22, #1
    b 1b
2:  ldr x20, [x19, #(AD_MUTS + MV_P)]
ldr x21, [x19, #((AD_MUTS + MV_P) + 8)]
    mov x22, #0
21: cmp x22, x21
    b.hs 3f
    mov x9, #AM_SIZE
    madd x23, x22, x9, x20          // AD_MUT *m
    ldr x24, [x23, #AM_REC]
    mov x0, x24
    bl SYM(add_mg_canonicalize_rec)
    ldr x9, [x23, #AM_IS_NEW]
    cbnz x9, 23f
    // Replace existing slot in expected
    ldp x25, x26, [sp, #(96 + MV_P)]
    mov x27, #0
22: cmp x27, x26
    b.hs 24f
    ldr x0, [x25, x27, lsl #3]
    mov x1, x24
    bl SYM(add_mg_str_cmp)
    cbnz x0, 225f
    str x24, [x25, x27, lsl #3]
    b 24f
225: add x27, x27, #1
    b 22b
23: add x0, sp, #96
    mov x1, #8
    bl SYM(add_mg_vec_push)
    str x24, [x0]
24: add x22, x22, #1
    b 21b
3:  add x0, sp, #96
    bl ad_sort_recs

    // 3. Blocking cycles (preexisting vs projected -> new cycles conflict!)
    add x0, x19, #AD_DB_ISSUES
    add x1, sp, #120
    bl ad_kosaraju_cycles
    ldr x9, [sp, #(120 + MV_N)]
    str x9, [x19, #AD_PRE_CYCLES]
    add x0, sp, #96
    add x1, sp, #144
    bl ad_kosaraju_cycles
    ldr x9, [sp, #(144 + MV_N)]
    str x9, [x19, #AD_PROJ_CYCLES]

    ldp x20, x21, [sp, #(144 + MV_P)] // rings_aft
    mov x22, #0
31: cmp x22, x21
    b.hs 36f
    mov x9, #MV_SIZE
    madd x23, x22, x9, x20          // ring M_VEC*
    // Check if ring is in rings_bef
    ldp x24, x25, [sp, #(120 + MV_P)]
    mov x26, #0
32: cmp x26, x25
    b.hs 33f
    mov x9, #MV_SIZE
    madd x0, x26, x9, x24
    mov x1, x23
    bl ad_strvec_cmp
    cbz x0, 35f                     // preexisting
    add x26, x26, #1
    b 32b
33: // New cycle!
    ldr x9, [x19, #AD_NEW_CYCLES]
    add x9, x9, #1
    str x9, [x19, #AD_NEW_CYCLES]
    // Allocate AD_CONF_ARG (80B) in arena
    mov x0, #CA_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x9, ad_r_proj_cyc
    mov x10, #ad_r_proj_cyc_len
    stp x9, x10, [x24, #CA_REASON]
    ADDR x9, ad_k_blk_cyc
    mov x10, #ad_k_blk_cyc_len
    stp x9, x10, [x24, #CA_KIND]
    str x23, [x24, #CA_ABOUT]
    ldp x25, x26, [x23, #MV_P]
    mov x27, #0
34: cmp x27, x26
    b.hs 35f
    mov x0, x19
    add x1, x25, x27, lsl #4
    mov x2, x24
    bl ad_record_conflict
    add x27, x27, #1
    b 34b
35: add x22, x22, #1
    b 31b

36: // Finalize all conflicts (sort counts, issues, dedup details, build reasons, sort diffs)
    mov x0, x19
    bl ad_finalize_conflicts

    // 4. Expected dirty_issues (drop synchronized IDs)
    ldr x20, [x19, #(AD_DB_DIRTY + MV_P)]
    ldr x21, [x19, #((AD_DB_DIRTY + MV_P) + 8)]
    mov x22, #0
41: cmp x22, x21
    b.hs 42f
    add x23, x20, x22, lsl #5
    add x0, x19, #AD_SYNC_EH
    mov x1, x23
    bl ad_kv_find
    cbnz x0, 415f
    add x0, sp, #168
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23]
    ldp x11, x12, [x23, #16]
    stp x9, x10, [x0]
    stp x11, x12, [x0, #16]
415: add x22, x22, #1
    b 41b
42: ldr x9, [sp, #(168 + MV_N)]
    sub x10, x21, x9
    str x10, [x19, #AD_DIRTY_CLR]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(168 + MV_P)]
    bl ad_out_pairs_arr
    mov x0, x22
    add x1, x19, #AD_EXP_DIRTY
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_DIRTY]
    ldr x1, [x19, #(AD_EXP_DIRTY + 8)]
    add x2, x19, #AD_D_DIRTY
    bl SYM(add_mg_wt_sha256_hex)

    // 5. Expected export_hashes (hashes_after map + exp_eh_rows)
    ldr x20, [x19, #(AD_DB_EH + MV_P)]
    ldr x21, [x19, #((AD_DB_EH + MV_P) + 8)]
    mov x22, #0
51: cmp x22, x21
    b.hs 52f
    mov x9, #AEH_SIZE
    madd x23, x22, x9, x20
    add x0, sp, #192
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #AEH_ID]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x23, #AEH_HASH]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #216
    mov x1, #AEH_SIZE
    bl SYM(add_mg_vec_push)
    mov x1, x23
    mov x2, #AEH_SIZE
    bl ad_memcpy
    add x22, x22, #1
    b 51b
52: ldr x20, [x19, #(AD_SYNC_EH + MV_P)]
ldr x21, [x19, #((AD_SYNC_EH + MV_P) + 8)]
    mov x22, #0
53: cmp x22, x21
    b.hs 56f
    add x23, x20, x22, lsl #5       // M_KV* (id, hash)
    add x0, sp, #192
    mov x1, x23
    bl ad_kv_find
    cbz x0, 54f
    mov x24, x0
    ldp x0, x1, [x24, #MKV_V]
    ldp x2, x3, [x23, #MKV_V]
    bl SYM(add_mg_str_eq)
    cbnz x0, 55f                    // unchanged!
    // Update existing in hashes_after & exp_eh_rows
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x24, #MKV_V]
    ldp x25, x26, [sp, #(216 + MV_P)]
    mov x27, #0
531: cmp x27, x26
    b.hs 545f
    mov x9, #AEH_SIZE
    madd x0, x27, x9, x25
    mov x1, x23
    bl SYM(add_mg_str_cmp)
    cbnz x0, 532f
    mov x9, #AEH_SIZE
    madd x28, x27, x9, x25
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x28, #AEH_HASH]
    ldp x9, x10, [x19, #AD_SRC_MTIME]
    stp x9, x10, [x28, #AEH_AT]
    b 545f
532: add x27, x27, #1
    b 531b
54: // Insert new into hashes_after & exp_eh_rows
    add x0, sp, #192
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #MKV_K]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x0, #MKV_V]
    add x0, sp, #216
    mov x1, #AEH_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #MKV_K]
    stp x9, x10, [x0, #AEH_ID]
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x0, #AEH_HASH]
    ldp x9, x10, [x19, #AD_SRC_MTIME]
    stp x9, x10, [x0, #AEH_AT]
545: add x0, x19, #AD_UPD_EH
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #MKV_K]
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x0, #MKV_V]
55: add x22, x22, #1
    b 53b

56: // Sort hashes_after & exp_eh_rows by id; serialize AD_EXP_EH_MAP & AD_EXP_EH_ROWS
    ldp x0, x1, [sp, #(192 + MV_P)]
    bl ad_sort_kv
    ldp x20, x21, [sp, #(216 + MV_P)]
    cmp x21, #2
    b.lo 57f
    mov x22, #1
561: cmp x22, x21
    b.hs 57f
    mov x23, x22
562: cbz x23, 565f
    sub x9, x23, #1
    mov x10, #AEH_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x24
    mov x1, x25
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 565f
    ldp x9, x10, [x24]
    ldp x11, x12, [x24, #16]
    ldp x13, x14, [x24, #32]
    ldp x15, x16, [x25]
    ldp x17, x0, [x25, #16]
    ldp x1, x2, [x25, #32]
    stp x15, x16, [x24]
    stp x17, x0, [x24, #16]
    stp x1, x2, [x24, #32]
    stp x9, x10, [x25]
    stp x11, x12, [x25, #16]
    stp x13, x14, [x25, #32]
    sub x23, x23, #1
    b 562b
565: add x22, x22, #1
    b 561b
57: ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(192 + MV_P)]
    bl ad_out_kv_map
    mov x0, x22
    add x1, x19, #AD_EXP_EH_MAP
    bl SYM(out_taken)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x20, x21, [sp, #(216 + MV_P)]
    mov x23, #0
571: cmp x23, x21
    b.hs 575f
    cbz x23, 572f
    AD_PUT_C ','
572: AD_PUT_C '['
    mov x9, #AEH_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #AEH_ID]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldp x0, x1, [x24, #AEH_HASH]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldp x0, x1, [x24, #AEH_AT]
    bl ad_out_shown_text
    AD_PUT_C ']'
    add x23, x23, #1
    b 571b
575: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_EXP_EH_ROWS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_EH_ROWS]
    ldr x1, [x19, #(AD_EXP_EH_ROWS + 8)]
    add x2, x19, #AD_D_EH
    bl SYM(add_mg_wt_sha256_hex)

    // 6. Expected raw issue rows & content hashes (clone DB -> apply mutations & repairs)
    ldr x20, [x19, #(AD_DB_RAW_ISS + MV_P)]
    ldr x21, [x19, #((AD_DB_RAW_ISS + MV_P) + 8)]
    mov x22, #0
61: cmp x22, x21
    b.hs 615f
    add x0, sp, #240
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x22, x22, #1
    b 61b
615: ldr x20, [x19, #(AD_DB_ICH + MV_P)]
ldr x21, [x19, #((AD_DB_ICH + MV_P) + 8)]
    mov x22, #0
616: cmp x22, x21
    b.hs 62f
    add x0, sp, #264
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #5
    ldp x10, x11, [x9]
    ldp x12, x13, [x9, #16]
    stp x10, x11, [x0]
    stp x12, x13, [x0, #16]
    add x22, x22, #1
    b 616b

62: // Apply AD_MUTS to exp_raw_iss & exp_ich
    ldr x20, [x19, #(AD_MUTS + MV_P)]
    ldr x21, [x19, #((AD_MUTS + MV_P) + 8)]
    mov x22, #0
621: cmp x22, x21
    b.hs 64f
    mov x9, #AM_SIZE
    madd x23, x22, x9, x20          // AD_MUT*
    mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // shallow copy of mut.rec
    ldr x1, [x23, #AM_REC]
    mov x2, #MR_SIZE
    bl ad_memcpy
    str xzr, [x24, #MR_FLAGS]       // clear MF_FROM_FILE & MF_HAS_NOTE
    ldp x9, x10, [x23, #AM_CHASH]
    str x9, [x24, #MR_CHASH]
    str x10, [x24, #(MR_CHASH + 8)]
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x25, x0                     // DB_VAL[39]
    mov x0, x24
    ldr x1, [x19, #AD_MC]
    add x1, x1, #MC_NOW
    mov x2, x25
    bl SYM(add_mg_build_issue_vals)
    cbnz x0, .Lbp_nm
    // Upsert into exp_raw_iss
    ldp x26, x27, [sp, #(240 + MV_P)]
    mov x28, #0
622: cmp x28, x27
    b.hs 623f
    add x9, x26, x28, lsl #4
    ldr x10, [x9, #ARR_VALS]
    add x0, x10, #DV_PTR
    mov x1, x24
    bl SYM(add_mg_str_cmp)
    cbnz x0, 6225f
    add x9, x26, x28, lsl #4
    str x25, [x9, #ARR_VALS]
    b 624f
6225: add x28, x28, #1
    b 622b
623: add x0, sp, #240
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #ISSUE_COLS
    stp x25, x9, [x0]
624: // Upsert into exp_ich
    add x0, sp, #264
    mov x1, x24
    bl ad_kv_find
    cbnz x0, 625f
    add x0, sp, #264
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #MKV_K]
625: ldp x9, x10, [x23, #AM_CHASH]
    stp x9, x10, [x0, #MKV_V]
    add x22, x22, #1
    b 621b

64: // Apply AD_REPAIRS to exp_raw_iss & exp_ich
    ldr x20, [x19, #(AD_REPAIRS + MV_P)]
    ldr x21, [x19, #((AD_REPAIRS + MV_P) + 8)]
    mov x22, #0
641: cmp x22, x21
    b.hs 65f
    mov x9, #ARP_SIZE
    madd x23, x22, x9, x20          // AD_REPAIR*
    ldp x24, x25, [sp, #(240 + MV_P)]
    mov x26, #0
642: cmp x26, x25
    b.hs 644f
    add x9, x24, x26, lsl #4
    ldr x27, [x9, #ARR_VALS]
    add x0, x27, #DV_PTR
    mov x1, x23
    bl SYM(add_mg_str_cmp)
    cbnz x0, 643f
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x27
    mov x2, #(ISSUE_COLS * DV_SIZE)
    bl ad_memcpy
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x23, #RP_AFTER]
    bl ad_dv_set_text
    add x9, x24, x26, lsl #4
    str x28, [x9, #ARR_VALS]
    b 644f
643: add x26, x26, #1
    b 642b
644: add x0, sp, #264
    mov x1, x23
    bl ad_kv_find
    cbz x0, 645f
    ldp x9, x10, [x23, #RP_AFTER]
    stp x9, x10, [x0, #MKV_V]
645: add x22, x22, #1
    b 641b

65: // Sort exp_raw_iss & exp_ich; serialize semantic, raw, ich JSON & SHA-256
    ldp x0, x1, [sp, #(240 + MV_P)]
    mov x2, #1
    bl ad_sort_raw_rows
    ldp x0, x1, [sp, #(264 + MV_P)]
    bl ad_sort_kv

    add x0, sp, #96
    add x1, x19, #AD_EXP_ISS_JSON
    bl ad_emit_issues_json
    ldr x0, [x19, #AD_EXP_ISS_JSON]
    ldr x1, [x19, #(AD_EXP_ISS_JSON + 8)]
    add x2, x19, #AD_D_ISS_SEM
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(240 + MV_P)]
    bl ad_out_raw_rows_json
    mov x0, x22
    add x1, x19, #AD_EXP_RAW_JSON
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_RAW_JSON]
    ldr x1, [x19, #(AD_EXP_RAW_JSON + 8)]
    add x2, x19, #AD_D_ISS_RAW
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    ldp x20, x21, [sp, #(264 + MV_P)]
    mov x23, #0
651: cmp x23, x21
    b.hs 655f
    cbz x23, 652f
    AD_PUT_C ','
652: add x24, x20, x23, lsl #5
    ldp x0, x1, [x24, #MKV_K]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldp x0, x1, [x24, #MKV_V]
    cbz x0, 653f
    bl SYM(out_quoted)
    b 654f
653: AD_PUT ad_null
654: add x23, x23, #1
    b 651b
655: AD_PUT_C '}'
    mov x0, x22
    add x1, x19, #AD_EXP_ICH_JSON
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_ICH_JSON]
    ldr x1, [x19, #(AD_EXP_ICH_JSON + 8)]
    add x2, x19, #AD_D_ISS_ICH
    bl SYM(add_mg_wt_sha256_hex)

    // 7. Blocked cache & child counters
    add x0, sp, #96
    add x1, sp, #288
    bl ad_expected_blocked
    add x0, sp, #96
    add x1, x19, #AD_EXP_CC_VEC
    bl ad_compute_child_counters
    add x0, x19, #AD_DB_BC_RAW
    add x1, sp, #312
    bl ad_actual_blocked
    cbnz x0, .Lbp_ret

    mov x20, #0                     // is_rebuilt
    ldr x9, [x19, #(AD_MUTS + MV_N)]
    cbnz x9, 71f
    add x0, sp, #312
    add x1, sp, #288
    bl ad_bc_equal
    cbz x0, 71f
    add x0, x19, #AD_DB_CC
    add x1, x19, #AD_EXP_CC_VEC
    bl ad_cc_equal
    cbnz x0, 72f
71: mov x20, #1
72: str x20, [x19, #AD_CACHE_REB]

    // Build AD_EXP_BC_PAIRS (id, reasons_json) and AD_EXP_BC_MAP {"id":[...]}
    ldp x21, x22, [sp, #(288 + MV_P)]
    mov x23, #0
73: cmp x23, x22
    b.hs 74f
    mov x9, #ABC_SIZE
    madd x24, x23, x9, x21
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [x24, #(ABC_BLK + MV_P)]
    bl ad_out_str_arr
    add x0, x19, #AD_EXP_BC_PAIRS
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    mov x26, x0
    ldp x9, x10, [x24, #ABC_ID]
    stp x9, x10, [x26, #MKV_K]
    mov x0, x25
    add x1, x26, #MKV_V
    bl SYM(out_taken)
    add x23, x23, #1
    b 73b
74: ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    ldr x21, [x19, #(AD_EXP_BC_PAIRS + MV_P)]
    ldr x22, [x19, #((AD_EXP_BC_PAIRS + MV_P) + 8)]
    mov x23, #0
741: cmp x23, x22
    b.hs 745f
    cbz x23, 742f
    AD_PUT_C ','
742: add x24, x21, x23, lsl #5
    ldp x0, x1, [x24, #MKV_K]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldp x0, x1, [x24, #MKV_V]
    bl SYM(out_bytes)
    add x23, x23, #1
    b 741b
745: AD_PUT_C '}'
    mov x0, x25
    add x1, x19, #AD_EXP_BC_MAP
    bl SYM(out_taken)

    // AD_EXP_BC_ROWS (rebuilt with mtime vs unchanged DB raw rows)
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    cbz x20, 76f
    AD_PUT_C '['
    ldr x21, [x19, #(AD_EXP_BC_PAIRS + MV_P)]
    ldr x22, [x19, #((AD_EXP_BC_PAIRS + MV_P) + 8)]
    mov x23, #0
751: cmp x23, x22
    b.hs 755f
    cbz x23, 752f
    AD_PUT_C ','
752: AD_PUT_C '['
    add x24, x21, x23, lsl #5
    ldp x0, x1, [x24, #MKV_K]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldp x0, x1, [x24, #MKV_V]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldp x0, x1, [x19, #AD_SRC_MTIME]
    bl ad_out_shown_text
    AD_PUT_C ']'
    add x23, x23, #1
    b 751b
755: AD_PUT_C ']'
    b 77f
76: ldr x0, [x19, #(AD_DB_BC_RAW + MV_P)]
ldr x1, [x19, #((AD_DB_BC_RAW + MV_P) + 8)]
    bl ad_out_raw_rows_json
77: mov x0, x25
    add x1, x19, #AD_EXP_BC_ROWS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_BC_ROWS]
    ldr x1, [x19, #(AD_EXP_BC_ROWS + 8)]
    add x2, x19, #AD_D_BC
    bl SYM(add_mg_wt_sha256_hex)

    // 8. Expected raw labels, dependencies, comments, and sqlite_sequence
    // Clone existing DB vectors
    ldr x20, [x19, #(AD_DB_LBL_RAW + MV_P)]
    ldr x21, [x19, #((AD_DB_LBL_RAW + MV_P) + 8)]
    mov x22, #0
801: cmp x22, x21
    b.hs 802f
    add x0, sp, #336
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x22, x22, #1
    b 801b
802: ldr x20, [x19, #(AD_DB_DEP_RAW + MV_P)]
ldr x21, [x19, #((AD_DB_DEP_RAW + MV_P) + 8)]
    mov x22, #0
803: cmp x22, x21
    b.hs 804f
    add x0, sp, #360
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x22, x22, #1
    b 803b
804: ldr x20, [x19, #(AD_DB_CMT_RAW + MV_P)]
ldr x21, [x19, #((AD_DB_CMT_RAW + MV_P) + 8)]
    mov x22, #0
805: cmp x22, x21
    b.hs 806f
    add x0, sp, #384
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x22, x22, #1
    b 805b
806: ldr x20, [x19, #(AD_DB_SEQ + MV_P)]
ldr x21, [x19, #((AD_DB_SEQ + MV_P) + 8)]
    mov x22, #0
807: cmp x22, x21
    b.hs 81f
    add x0, sp, #408
    mov x1, #ASQ_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #ASQ_SIZE
    madd x10, x22, x9, x20
    ldp x11, x12, [x10]
    ldr x13, [x10, #16]
    stp x11, x12, [x0]
    str x13, [x0, #16]
    add x22, x22, #1
    b 807b

81: // Append newly created issues' labels, deps, comments & update sqlite_sequence['comments']
    ldr x20, [x19, #(AD_MUTS + MV_P)]
    ldr x21, [x19, #((AD_MUTS + MV_P) + 8)]
    mov x22, #0
811: cmp x22, x21
    b.hs 84f
    mov x9, #AM_SIZE
    madd x23, x22, x9, x20
    ldr x9, [x23, #AM_IS_NEW]
    cbz x9, 839f
    ldr x24, [x23, #AM_REC]
    // Labels
    ldr x25, [x24, #I_LABELS]
    ldr w26, [x24, #I_NLABELS]
    mov x27, #0
812: cmp x27, x26
    b.hs 82f
    mov x0, #(2 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    ldp x1, x2, [x24, #I_ID]
    bl ad_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    add x9, x25, x27, lsl #4
    ldp x1, x2, [x9]
    bl ad_dv_set_text
    add x0, sp, #336
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #2
    stp x28, x9, [x0]
    add x27, x27, #1
    b 812b

82: // Dependencies
    ldr x25, [x24, #I_DEPS]
    ldr w26, [x24, #I_NDEPS]
    mov x27, #0
821: cmp x27, x26
    b.hs 83f
    mov x0, #(7 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    mov x9, #DEP_SIZE
    madd x23, x27, x9, x25          // DEP*
    mov x0, x28
    ldp x1, x2, [x24, #I_ID]
    bl ad_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x23, #D_TARGET]
    bl ad_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x23, #D_TYPE]
    bl ad_dv_set_text
    // col 3: rfc_plus(created_at)
    ldr x9, [x23, #D_CREATED_SEC]
    ldr w10, [x23, #D_CREATED_NS]
    str x9, [sp, #456]
    str w10, [sp, #464]
    str wzr, [sp, #468]
    add x0, sp, #456
    add x1, sp, #472
    bl SYM(add_mg_fmt_rfc_plus)
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [sp, #472]
    bl ad_dv_set_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x23, #D_CREATED_BY]
    bl ad_dv_set_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x23, #D_METADATA]
    bl ad_dv_set_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [x23, #D_THREAD]
    bl ad_dv_set_text
    add x0, sp, #360
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #7
    stp x28, x9, [x0]
    add x27, x27, #1
    b 821b

83: // Comments + raise exp_seq['comments']
    ldr x25, [x24, #I_COMMENTS]
    ldr w26, [x24, #I_NCOMMENTS]
    mov x27, #0
831: cmp x27, x26
    b.hs 839f
    mov x0, #(5 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    mov x9, #COMMENT_SIZE
    madd x23, x27, x9, x25          // COMMENT*
    mov x0, x28
    ldr x1, [x23, #C_GIVEN]
    bl ad_dv_set_int
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x24, #I_ID]
    bl ad_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x23, #C_AUTHOR]
    bl ad_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [x23, #C_TEXT]
    bl ad_dv_set_text
    ldr x9, [x23, #C_ORDER]
    ldr w10, [x23, #(C_ORDER + 8)]
    str x9, [sp, #456]
    str w10, [sp, #464]
    str wzr, [sp, #468]
    add x0, sp, #456
    add x1, sp, #472
    bl SYM(add_mg_fmt_rfc_plus)
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [sp, #472]
    bl ad_dv_set_text
    add x0, sp, #384
    mov x1, #ARR_SIZE
    bl SYM(add_mg_vec_push)
    mov x9, #5
    stp x28, x9, [x0]
    // Raise exp_seq['comments']
    ldr x28, [x23, #C_GIVEN]
    ldp x9, x10, [sp, #(408 + MV_P)]
    str x9, [sp, #488]
    str x10, [sp, #496]
    mov x23, #0
832: ldr x10, [sp, #496]
    cmp x23, x10
    b.hs 834f
    ldr x9, [sp, #488]
    mov x11, #ASQ_SIZE
    madd x0, x23, x11, x9
    ADDR x2, ad_comments_s
    mov x3, #ad_comments_s_len
    ldp x0, x1, [x0, #ASQ_NAME]
    bl SYM(add_mg_str_eq)
    cbnz x0, 833f
    add x23, x23, #1
    b 832b
833: ldr x9, [sp, #488]
    mov x11, #ASQ_SIZE
    madd x9, x23, x11, x9
    ldr x10, [x9, #ASQ_SEQ]
    cmp x28, x10
    csel x10, x28, x10, gt
    str x10, [x9, #ASQ_SEQ]
    b 835f
834: add x0, sp, #408
    mov x1, #ASQ_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_comments_s
    mov x10, #ad_comments_s_len
    stp x9, x10, [x0, #ASQ_NAME]
    str x28, [x0, #ASQ_SEQ]
835: add x27, x27, #1
    b 831b

839: add x22, x22, #1
    b 811b

84: // Sort exp_lbl, exp_dep, exp_cmt, exp_seq; hash lbl/dep/cmt -> shas6[0..2]
    ldp x0, x1, [sp, #(336 + MV_P)]
    mov x2, #2
    bl ad_sort_raw_rows
    ldp x0, x1, [sp, #(360 + MV_P)]
    mov x2, #7
    bl ad_sort_raw_rows
    ldp x0, x1, [sp, #(384 + MV_P)]
    mov x2, #5
    bl ad_sort_raw_rows
    // Sort exp_seq by ASQ_NAME
    ldp x20, x21, [sp, #(408 + MV_P)]
    cmp x21, #2
    b.lo 845f
    mov x22, #1
841: cmp x22, x21
    b.hs 845f
    mov x23, x22
842: cbz x23, 844f
    sub x9, x23, #1
    mov x10, #ASQ_SIZE
    madd x24, x9, x10, x20
    madd x25, x23, x10, x20
    mov x0, x24
    mov x1, x25
    bl SYM(add_mg_str_cmp)
    cmp x0, #0
    b.le 844f
    ldp x9, x10, [x24]
    ldr x11, [x24, #16]
    ldp x12, x13, [x25]
    ldr x14, [x25, #16]
    stp x12, x13, [x24]
    str x14, [x24, #16]
    stp x9, x10, [x25]
    str x11, [x25, #16]
    sub x23, x23, #1
    b 842b
844: add x22, x22, #1
    b 841b

845: ldr x28, [sp, #520]            // shas6
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(336 + MV_P)]
    bl ad_out_raw_rows_json
    mov x0, x22
    add x1, sp, #456
    bl SYM(out_taken)
    ldp x0, x1, [sp, #456]
    add x2, x28, #0
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(360 + MV_P)]
    bl ad_out_raw_rows_json
    mov x0, x22
    add x1, sp, #456
    bl SYM(out_taken)
    ldp x0, x1, [sp, #456]
    add x2, x28, #16
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(384 + MV_P)]
    bl ad_out_raw_rows_json
    mov x0, x22
    add x1, sp, #456
    bl SYM(out_taken)
    ldp x0, x1, [sp, #456]
    add x2, x28, #32
    bl SYM(add_mg_wt_sha256_hex)

    // 9. DB-only issues & metadata marks
    ldr x20, [x19, #(AD_DB_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_DB_ISSUES + MV_P) + 8)]
    mov x22, #0
91: cmp x22, x21
    b.hs 92f
    ldr x23, [x20, x22, lsl #3]
    add x0, x19, #AD_SRC_ISSUES
    mov x1, x23
    bl ad_rec_find
    cbnz x0, 915f
    add x0, x19, #AD_DBONLY_IDS
    mov x1, #16
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x0]
915: add x22, x22, #1
    b 91b

92: // Build AD_MARKS_VEC (7 or 8 pairs)
    // Mark 1: jsonl_content_hash
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_chash
    mov x10, #ad_mk_chash_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #AD_SRC_CNT_SHA]
    stp x9, x10, [x0, #MKV_V]
    // Mark 2: jsonl_mtime
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_mtime
    mov x10, #ad_mk_mtime_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [x19, #AD_SRC_MTIME]
    stp x9, x10, [x0, #MKV_V]
    // Mark 3: jsonl_size
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x0, [x19, #AD_SRC_SIZE]
    bl SYM(out_u64)
    mov x0, x22
    add x1, sp, #456                // size_str (kept for expected_target_after too!)
    bl SYM(out_taken)
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_size
    mov x10, #ad_mk_size_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #456]
    stp x9, x10, [x0, #MKV_V]
    // Mark 4: needs_flush
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_nflush
    mov x10, #ad_mk_nflush_len
    stp x9, x10, [x0, #MKV_K]
    ldr x9, [x19, #(AD_DBONLY_IDS + MV_N)]
    cbz x9, 921f
    ADDR x9, ad_true
    mov x10, #4
    b 922f
921: ADDR x9, ad_false
    mov x10, #5
922: stp x9, x10, [x0, #MKV_V]
    stp x9, x10, [sp, #472]         // needs_flush_str
    // Mark 5: jsonl_row_hashes
    add x0, x19, #AD_SRC_ROWS
    add x1, sp, #488
    bl SYM(add_mg_rec_build_row_hashes)
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_rhashes
    mov x10, #ad_mk_rhashes_len
    stp x9, x10, [x0, #MKV_K]
    ldp x9, x10, [sp, #488]
    stp x9, x10, [x0, #MKV_V]
    // Mark 6: jsonl_row_receipt_version = "1"
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_rver
    mov x10, #ad_mk_rver_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, ad_one
    mov x10, #1
    stp x9, x10, [x0, #MKV_V]
    // Mark 7: jsonl_unimported_source = "false"
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_unimp
    mov x10, #ad_mk_unimp_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, ad_false
    mov x10, #5
    stp x9, x10, [x0, #MKV_V]
    // Mark 8 (conditional): blocked_cache_state = ""
    ldr x9, [x19, #AD_CACHE_REB]
    cbz x9, 93f
    add x0, x19, #AD_MARKS_VEC
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ADDR x9, ad_mk_bcstate
    mov x10, #ad_mk_bcstate_len
    stp x9, x10, [x0, #MKV_K]
    ADDR x9, ad_dot
    stp x9, xzr, [x0, #MKV_V]

93: // Clone AD_DB_META -> exp_meta, upsert AD_MARKS_VEC, sort, compare -> AD_META_UPD
    ldr x20, [x19, #(AD_DB_META + MV_P)]
    ldr x21, [x19, #((AD_DB_META + MV_P) + 8)]
    mov x22, #0
931: cmp x22, x21
    b.hs 932f
    add x0, sp, #432
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    add x9, x20, x22, lsl #5
    ldp x10, x11, [x9]
    ldp x12, x13, [x9, #16]
    stp x10, x11, [x0]
    stp x12, x13, [x0, #16]
    add x22, x22, #1
    b 931b
932: ldr x20, [x19, #(AD_MARKS_VEC + MV_P)]
ldr x21, [x19, #((AD_MARKS_VEC + MV_P) + 8)]
    mov x22, #0
933: cmp x22, x21
    b.hs 935f
    add x23, x20, x22, lsl #5
    add x0, sp, #432
    mov x1, x23
    bl ad_kv_find
    cbnz x0, 934f
    add x0, sp, #432
    mov x1, #MKV_SIZE
    bl SYM(add_mg_vec_push)
    ldp x9, x10, [x23, #MKV_K]
    stp x9, x10, [x0, #MKV_K]
934: ldp x9, x10, [x23, #MKV_V]
    stp x9, x10, [x0, #MKV_V]
    add x22, x22, #1
    b 933b
935: ldp x0, x1, [sp, #(432 + MV_P)]
    bl ad_sort_kv
    add x0, sp, #432
    add x1, x19, #AD_DB_META
    bl ad_kv_equal
    eor x0, x0, #1
    str x0, [x19, #AD_META_UPD]

    // Serialize AD_EXP_META_MAP & exp_meta_rows -> shas6[3]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(432 + MV_P)]
    bl ad_out_kv_map
    mov x0, x22
    add x1, x19, #AD_EXP_META_MAP
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_META_MAP]
    ldr x1, [x19, #(AD_EXP_META_MAP + 8)]
    add x2, x19, #AD_D_META
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x20, x21, [sp, #(432 + MV_P)]
    mov x23, #0
941: cmp x23, x21
    b.hs 945f
    cbz x23, 942f
    AD_PUT_C ','
942: AD_PUT_C '['
    add x24, x20, x23, lsl #5
    ldp x0, x1, [x24, #MKV_K]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldp x0, x1, [x24, #MKV_V]
    bl ad_out_shown_text
    AD_PUT_C ']'
    add x23, x23, #1
    b 941b
945: AD_PUT_C ']'
    mov x0, x22
    add x1, sp, #504
    bl SYM(out_taken)
    ldr x28, [sp, #520]
    ldp x0, x1, [sp, #504]
    add x2, x28, #48
    bl SYM(add_mg_wt_sha256_hex)

    // Serialize AD_EXP_CC_MAP & exp_cc_rows -> shas6[4]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    ldr x20, [x19, #(AD_EXP_CC_VEC + MV_P)]
    ldr x21, [x19, #((AD_EXP_CC_VEC + MV_P) + 8)]
    mov x23, #0
951: cmp x23, x21
    b.hs 955f
    cbz x23, 952f
    AD_PUT_C ','
952: add x24, x20, x23, lsl #5
    ldp x0, x1, [x24, #ACC_PARENT]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldr x0, [x24, #ACC_LAST]
    bl SYM(out_u64)
    add x23, x23, #1
    b 951b
955: AD_PUT_C '}'
    mov x0, x22
    add x1, x19, #AD_EXP_CC_MAP
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_CC_MAP]
    ldr x1, [x19, #(AD_EXP_CC_MAP + 8)]
    add x2, x19, #AD_D_CC
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_EXP_CC_VEC + MV_P)]
    ldr x21, [x19, #((AD_EXP_CC_VEC + MV_P) + 8)]
    mov x23, #0
956: cmp x23, x21
    b.hs 959f
    cbz x23, 957f
    AD_PUT_C ','
957: AD_PUT_C '['
    add x24, x20, x23, lsl #5
    ldp x0, x1, [x24, #ACC_PARENT]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldr x0, [x24, #ACC_LAST]
    bl ad_out_shown_int
    AD_PUT_C ']'
    add x23, x23, #1
    b 956b
959: AD_PUT_C ']'
    mov x0, x22
    add x1, sp, #504
    bl SYM(out_taken)
    ldr x28, [sp, #520]
    ldp x0, x1, [sp, #504]
    add x2, x28, #64
    bl SYM(add_mg_wt_sha256_hex)

    // Serialize AD_EXP_SEQ_MAP & exp_seq_rows -> shas6[5]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    ldp x20, x21, [sp, #(408 + MV_P)]
    mov x23, #0
961: cmp x23, x21
    b.hs 965f
    cbz x23, 962f
    AD_PUT_C ','
962: mov x9, #ASQ_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #ASQ_NAME]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldr x0, [x24, #ASQ_SEQ]
    bl SYM(out_i64)
    add x23, x23, #1
    b 961b
965: AD_PUT_C '}'
    mov x0, x22
    add x1, x19, #AD_EXP_SEQ_MAP
    bl SYM(out_taken)
    ldr x0, [x19, #AD_EXP_SEQ_MAP]
    ldr x1, [x19, #(AD_EXP_SEQ_MAP + 8)]
    add x2, x19, #AD_D_SEQ
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldp x20, x21, [sp, #(408 + MV_P)]
    mov x23, #0
966: cmp x23, x21
    b.hs 969f
    cbz x23, 967f
    AD_PUT_C ','
967: AD_PUT_C '['
    mov x9, #ASQ_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #ASQ_NAME]
    bl ad_out_shown_text
    AD_PUT_C ','
    ldr x0, [x24, #ASQ_SEQ]
    bl ad_out_shown_int
    AD_PUT_C ']'
    add x23, x23, #1
    b 966b
969: AD_PUT_C ']'
    mov x0, x22
    add x1, sp, #504
    bl SYM(out_taken)
    ldr x28, [sp, #520]
    ldp x0, x1, [sp, #504]
    add x2, x28, #80
    bl SYM(add_mg_wt_sha256_hex)

    // 10. Build AD_EXP_WIT_JSON (exact expected_target_after AdditiveDatabaseWitness JSON)
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x28, [sp, #520]
    AD_PUT ad_dw_1
    ldr x0, [sp, #(96 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_2
    ldr x0, [x19, #AD_D_ISS_RAW]
    ldr x1, [x19, #(AD_D_ISS_RAW + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_3
    ldr x0, [x19, #AD_D_ISS_SEM]
    ldr x1, [x19, #(AD_D_ISS_SEM + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_4
    ldr x0, [sp, #(264 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_5
    ldr x0, [x19, #AD_D_ISS_ICH]
    ldr x1, [x19, #(AD_D_ISS_ICH + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_6
    add x0, x19, #AD_REL_AFT
    bl ad_out_counts_json
    AD_PUT ad_dw_7
    ldp x0, x1, [x28, #0]
    bl SYM(out_quoted)
    AD_PUT ad_dw_8
    ldp x0, x1, [x28, #16]
    bl SYM(out_quoted)
    AD_PUT ad_dw_9
    ldp x0, x1, [x28, #32]
    bl SYM(out_quoted)
    AD_PUT ad_dw_10
    ldr x0, [sp, #(216 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_11
    ldr x0, [x19, #AD_D_EH]
    ldr x1, [x19, #(AD_D_EH + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_12
    ldr x0, [x19, #AD_DB_EVENTS]
    bl SYM(out_u64)
    AD_PUT ad_dw_13
    ldr x0, [x19, #AD_DB_EV_SHA]
    ldr x1, [x19, #(AD_DB_EV_SHA + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_14
    ldr x0, [sp, #(168 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_15
    ldr x0, [x19, #AD_D_DIRTY]
    ldr x1, [x19, #(AD_D_DIRTY + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_16
    ldr x0, [sp, #(432 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_17
    ldp x0, x1, [x28, #48]
    bl SYM(out_quoted)
    AD_PUT ad_dw_18
    ldr x0, [x19, #(AD_DB_STBL_META + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_STBL_META + RW_SHA)]
    ldr x1, [x19, #((AD_DB_STBL_META + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_19
    ldr x9, [x19, #AD_CACHE_REB]
    cbz x9, 1001f
    ldr x0, [x19, #(AD_EXP_BC_PAIRS + MV_N)]
    b 1002f
1001: ldr x0, [x19, #(AD_DB_BC_RAW + MV_N)]
1002: bl SYM(out_u64)
    AD_PUT ad_dw_20
    ldr x0, [x19, #AD_D_BC]
    ldr x1, [x19, #(AD_D_BC + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_21
    ldr x0, [x19, #(AD_EXP_CC_VEC + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_22
    ldp x0, x1, [x28, #64]
    bl SYM(out_quoted)
    AD_PUT ad_dw_23
    ldr x0, [x19, #(AD_DB_CFG_WIT + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_CFG_WIT + RW_SHA)]
    ldr x1, [x19, #((AD_DB_CFG_WIT + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_24
    ldr x0, [x19, #(AD_DB_CM_WIT + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_CM_WIT + RW_SHA)]
    ldr x1, [x19, #((AD_DB_CM_WIT + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_25
    ldr x0, [x19, #(AD_DB_GR_WIT + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_GR_WIT + RW_SHA)]
    ldr x1, [x19, #((AD_DB_GR_WIT + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_26
    ldr x0, [x19, #(AD_DB_GH_WIT + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_GH_WIT + RW_SHA)]
    ldr x1, [x19, #((AD_DB_GH_WIT + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_27
    ldr x0, [x19, #(AD_DB_SCH_CAT + RW_CNT)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldr x0, [x19, #(AD_DB_SCH_CAT + RW_SHA)]
    ldr x1, [x19, #((AD_DB_SCH_CAT + RW_SHA) + 8)]
    bl SYM(out_quoted)
    AD_PUT ad_dw_28
    ldr x0, [sp, #(408 + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_dw_psha
    ldp x0, x1, [x28, #80]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    AD_PUT ad_dw_29
    ldp x0, x1, [x19, #AD_SRC_CNT_SHA]
    bl SYM(out_quoted)
    AD_PUT ad_dw_30
    ldp x0, x1, [x19, #AD_SRC_MTIME]
    bl SYM(out_quoted)
    AD_PUT ad_dw_31
    ldp x0, x1, [sp, #456]
    bl SYM(out_quoted)
    AD_PUT ad_dw_32
    ldp x0, x1, [sp, #472]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    mov x0, x22
    add x1, x19, #AD_EXP_WIT_JSON
    bl SYM(out_taken)

    // 11. Status, AD_IS_MARKS_ONLY, AD_IS_IDLE
    ldr x9, [x19, #(AD_MUTS + MV_N)]
    ldr x10, [x19, #(AD_REPAIRS + MV_N)]
    orr x11, x9, x10
    cmp x11, #0
    cset x12, eq                    // is_marks_only
    str x12, [x19, #AD_IS_MARKS_ONLY]
    ldr x9, [x19, #AD_META_UPD]
    ldr x10, [x19, #AD_CACHE_REB]
    orr x9, x9, x10
    ldr x10, [x19, #AD_DIRTY_CLR]
    orr x9, x9, x10
    ldr x10, [x19, #(AD_UPD_EH + MV_N)]
    orr x9, x9, x10
    orr x9, x9, x11
    cmp x9, #0
    cset x13, eq                    // is_idle
    str x13, [x19, #AD_IS_IDLE]

    ldr x9, [x19, #(AD_CONF_ISSUES + MV_N)]
    cbz x9, 111f
    ADDR x9, ad_st_conf
    mov x10, #ad_st_conf_len
    b 114f
111: cbnz x13, 112f
    cbnz x12, 113f
    ADDR x9, ad_st_ready
    mov x10, #ad_st_ready_len
    b 114f
112: ADDR x9, ad_st_nochg
    mov x10, #ad_st_nochg_len
    b 114f
113: ADDR x9, ad_st_meta
    mov x10, #ad_st_meta_len
114: str x9, [x19, #AD_STATUS_STR]
str x10, [x19, #(AD_STATUS_STR + 8)]

    // 12. Serialize all manifest JSONs & compute their SHA-256 digests
.macro AD_STR_MANIFEST vec_off, j_off, m_off
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x0, [x19, #(\vec_off + MV_P)]
    ldr x1, [x19, #(\vec_off + MV_P + 8)]
    bl ad_out_str_arr
    mov x0, x22
    add x1, x19, #\j_off
    bl SYM(out_taken)
    ldr x0, [x19, #\j_off]
    ldr x1, [x19, #(\j_off + 8)]
    add x2, x19, #\m_off
    bl SYM(add_mg_wt_sha256_hex)
.endm
    AD_STR_MANIFEST AD_CREATED_IDS,  AD_J_CREATED,  AD_M_CREATED
    AD_STR_MANIFEST AD_UPDATED_IDS,  AD_J_UPDATED,  AD_M_UPDATED
    AD_STR_MANIFEST AD_ASKED,        AD_J_REQ_RES,  AD_M_REQ_RES
    AD_STR_MANIFEST AD_RES_USED_IDS, AD_J_USED_RES, AD_M_USED_RES
    AD_STR_MANIFEST AD_EQUAL_IDS,    AD_J_EQUAL,    AD_M_EQUAL
    AD_STR_MANIFEST AD_DBONLY_IDS,   AD_J_DBONLY,   AD_M_DBONLY

    // scalar_updates
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_SCALAR_UPDS + MV_P)]
    ldr x21, [x19, #((AD_SCALAR_UPDS + MV_P) + 8)]
    mov x23, #0
121: cmp x23, x21
    b.hs 1215f
    cbz x23, 1211f
    AD_PUT_C ','
1211: mov x9, #SD_SIZE
    madd x0, x23, x9, x20
    mov x1, #1
    bl ad_emit_sdiff_json
    add x23, x23, #1
    b 121b
1215: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_SCALARS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_SCALARS]
    ldr x1, [x19, #(AD_J_SCALARS + 8)]
    add x2, x19, #AD_M_SCALARS
    bl SYM(add_mg_wt_sha256_hex)

    // content_hash_repairs & content_hash_repair_issue_ids
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_REPAIRS + MV_P)]
    ldr x21, [x19, #((AD_REPAIRS + MV_P) + 8)]
    mov x23, #0
122: cmp x23, x21
    b.hs 1225f
    cbz x23, 1221f
    AD_PUT_C ','
1221: mov x9, #ARP_SIZE
    madd x24, x23, x9, x20
    AD_PUT ad_wj_iid
    ldp x0, x1, [x24, #RP_ID]
    bl SYM(out_quoted)
    ldr x9, [x24, #RP_BEFORE]
    cbz x9, 1222f
    AD_PUT ad_wj_bef
    ldp x0, x1, [x24, #RP_BEFORE]
    bl SYM(out_quoted)
1222: AD_PUT ad_wj_aft
    ldp x0, x1, [x24, #RP_AFTER]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    add x23, x23, #1
    b 122b
1225: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_REPAIRS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_REPAIRS]
    ldr x1, [x19, #(AD_J_REPAIRS + 8)]
    add x2, x19, #AD_M_REPAIRS
    bl SYM(add_mg_wt_sha256_hex)

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_REPAIRS + MV_P)]
    ldr x21, [x19, #((AD_REPAIRS + MV_P) + 8)]
    mov x23, #0
123: cmp x23, x21
    b.hs 1235f
    cbz x23, 1231f
    AD_PUT_C ','
1231: mov x9, #ARP_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #RP_ID]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 123b
1235: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_REP_IDS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_REP_IDS]
    ldr x1, [x19, #(AD_J_REP_IDS + 8)]
    add x2, x19, #AD_M_REP_IDS
    bl SYM(add_mg_wt_sha256_hex)

    // conflict_reasons
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '{'
    ldr x20, [x19, #(AD_CONF_COUNTS + MV_P)]
    ldr x21, [x19, #((AD_CONF_COUNTS + MV_P) + 8)]
    mov x23, #0
124: cmp x23, x21
    b.hs 1245f
    cbz x23, 1241f
    AD_PUT_C ','
1241: mov x9, #CK_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #CK_K]
    bl SYM(out_quoted)
    AD_PUT_C ':'
    ldr x0, [x24, #CK_N]
    bl SYM(out_u64)
    add x23, x23, #1
    b 124b
1245: AD_PUT_C '}'
    mov x0, x22
    add x1, x19, #AD_J_CONF_REAS
    bl SYM(out_taken)

    // conflict_issue_ids
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_CONF_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_CONF_ISSUES + MV_P) + 8)]
    mov x23, #0
125: cmp x23, x21
    b.hs 1255f
    cbz x23, 1251f
    AD_PUT_C ','
1251: mov x9, #CI_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #CI_ID]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 125b
1255: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_CONF_IDS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_CONF_IDS]
    ldr x1, [x19, #(AD_J_CONF_IDS + 8)]
    add x2, x19, #AD_M_CONF_IDS
    bl SYM(add_mg_wt_sha256_hex)

    // conflict_witnesses
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_CONF_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_CONF_ISSUES + MV_P) + 8)]
    mov x23, #0
126: cmp x23, x21
    b.hs 1265f
    cbz x23, 1261f
    AD_PUT_C ','
1261: mov x9, #CI_SIZE
    madd x24, x23, x9, x20
    AD_PUT ad_wj_iid
    ldp x0, x1, [x24, #CI_ID]
    bl SYM(out_quoted)
    AD_PUT ad_wj_reas
    ldp x0, x1, [x24, #(CI_REASONS + MV_P)]
    bl ad_out_str_arr
    AD_PUT ad_wj_dets
    AD_PUT_C '['
    ldp x25, x26, [x24, #(CI_DETAILS + MV_P)]
    mov x27, #0
1262: cmp x27, x26
    b.hs 1264f
    cbz x27, 1263f
    AD_PUT_C ','
1263: mov x9, #DT_SIZE
    madd x0, x27, x9, x25
    bl ad_emit_detail_json
    add x27, x27, #1
    b 1262b
1264: AD_PUT_C ']'
    AD_PUT_C '}'
    add x23, x23, #1
    b 126b
1265: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_CONF_WIT
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_CONF_WIT]
    ldr x1, [x19, #(AD_J_CONF_WIT + 8)]
    add x2, x19, #AD_M_CONF_WIT
    bl SYM(add_mg_wt_sha256_hex)

    // conflict_scalar_diffs
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_CONF_SDIFFS + MV_P)]
    ldr x21, [x19, #((AD_CONF_SDIFFS + MV_P) + 8)]
    mov x23, #0
127: cmp x23, x21
    b.hs 1275f
    cbz x23, 1271f
    AD_PUT_C ','
1271: mov x9, #SD_SIZE
    madd x0, x23, x9, x20
    mov x1, #0
    bl ad_emit_sdiff_json
    add x23, x23, #1
    b 127b
1275: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_CONF_SD
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_CONF_SD]
    ldr x1, [x19, #(AD_J_CONF_SD + 8)]
    add x2, x19, #AD_M_CONF_SD
    bl SYM(add_mg_wt_sha256_hex)

    // conflict_relation_diffs
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_CONF_RDIFFS + MV_P)]
    ldr x21, [x19, #((AD_CONF_RDIFFS + MV_P) + 8)]
    mov x23, #0
128: cmp x23, x21
    b.hs 1285f
    cbz x23, 1281f
    AD_PUT_C ','
1281: mov x9, #RD_SIZE
    madd x0, x23, x9, x20
    bl ad_emit_rdiff_json
    add x23, x23, #1
    b 128b
1285: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_CONF_RD
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_CONF_RD]
    ldr x1, [x19, #(AD_J_CONF_RD + 8)]
    add x2, x19, #AD_M_CONF_RD
    bl SYM(add_mg_wt_sha256_hex)

    // comment_id_remaps
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_REMAPS + MV_P)]
    ldr x21, [x19, #((AD_REMAPS + MV_P) + 8)]
    mov x23, #0
129: cmp x23, x21
    b.hs 1295f
    cbz x23, 1291f
    AD_PUT_C ','
1291: mov x9, #RM_SIZE
    madd x24, x23, x9, x20
    AD_PUT ad_wj_iid
    ldp x0, x1, [x24, #RM_ID]
    bl SYM(out_quoted)
    AD_PUT ad_wj_oid
    ldr x0, [x24, #RM_OLD]
    bl SYM(out_i64)
    AD_PUT ad_wj_nid
    ldr x0, [x24, #RM_NEW]
    bl SYM(out_i64)
    AD_PUT ad_wj_lpsha
    ldp x0, x1, [x24, #RM_SHA]
    bl SYM(out_quoted)
    AD_PUT_C '}'
    add x23, x23, #1
    b 129b
1295: AD_PUT_C ']'
    mov x0, x22
    add x1, x19, #AD_J_REMAPS
    bl SYM(out_taken)
    ldr x0, [x19, #AD_J_REMAPS]
    ldr x1, [x19, #(AD_J_REMAPS + 8)]
    add x2, x19, #AD_M_REMAPS
    bl SYM(add_mg_wt_sha256_hex)

    // 13. Compute exact 15-element plan_sha256!
    // [rcpt0, muts_json, repairs_pairs, sync_pairs, exp_issues, exp_raw, exp_ich,
    //  exp_eh_map, exp_eh_rows, exp_dirty, exp_meta_map, exp_bc_map, exp_bc_rows, exp_cc_map, exp_seq_map]
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT_C '['
    // 0: rcpt0 (with plan_sha256 == "")
    mov x0, x19
    mov x1, #0
    bl ad_emit_receipt_json
    AD_PUT_C ','
    // 1: muts_json
    AD_PUT_C '['
    ldr x20, [x19, #(AD_MUTS + MV_P)]
    ldr x21, [x19, #((AD_MUTS + MV_P) + 8)]
    mov x23, #0
131: cmp x23, x21
    b.hs 1315f
    cbz x23, 1311f
    AD_PUT_C ','
1311: mov x9, #AM_SIZE
    madd x24, x23, x9, x20
    ldr x9, [x24, #AM_IS_NEW]
    cbz x9, 1312f
    AD_PUT ad_wj_create
    b 1313f
1312: AD_PUT ad_wj_upds
1313: ldr x0, [x24, #AM_REC]
    mov x1, #1
    bl SYM(add_mg_serde_issue_json)
    AD_PUT_C '}'
    add x23, x23, #1
    b 131b
1315: AD_PUT_C ']'
    AD_PUT_C ','
    // 2: repairs_pairs [[id, after], ...]
    AD_PUT_C '['
    ldr x20, [x19, #(AD_REPAIRS + MV_P)]
    ldr x21, [x19, #((AD_REPAIRS + MV_P) + 8)]
    mov x23, #0
132: cmp x23, x21
    b.hs 1325f
    cbz x23, 1321f
    AD_PUT_C ','
1321: AD_PUT_C '['
    mov x9, #ARP_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #RP_ID]
    bl SYM(out_quoted)
    AD_PUT_C ','
    ldp x0, x1, [x24, #RP_AFTER]
    bl SYM(out_quoted)
    AD_PUT_C ']'
    add x23, x23, #1
    b 132b
1325: AD_PUT_C ']'
    AD_PUT_C ','
    // 3: sync_pairs
    ldr x0, [x19, #(AD_SYNC_EH + MV_P)]
    ldr x1, [x19, #((AD_SYNC_EH + MV_P) + 8)]
    bl ad_out_pairs_arr
    AD_PUT_C ','
    // 4..14: exact expected payloads
    ldr x0, [x19, #AD_EXP_ISS_JSON]
    ldr x1, [x19, #(AD_EXP_ISS_JSON + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_RAW_JSON]
    ldr x1, [x19, #(AD_EXP_RAW_JSON + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_ICH_JSON]
    ldr x1, [x19, #(AD_EXP_ICH_JSON + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_EH_MAP]
    ldr x1, [x19, #(AD_EXP_EH_MAP + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_EH_ROWS]
    ldr x1, [x19, #(AD_EXP_EH_ROWS + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_DIRTY]
    ldr x1, [x19, #(AD_EXP_DIRTY + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_META_MAP]
    ldr x1, [x19, #(AD_EXP_META_MAP + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_BC_MAP]
    ldr x1, [x19, #(AD_EXP_BC_MAP + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_BC_ROWS]
    ldr x1, [x19, #(AD_EXP_BC_ROWS + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_CC_MAP]
    ldr x1, [x19, #(AD_EXP_CC_MAP + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ','
    ldr x0, [x19, #AD_EXP_SEQ_MAP]
    ldr x1, [x19, #(AD_EXP_SEQ_MAP + 8)]
    bl SYM(out_bytes)
    AD_PUT_C ']'
    mov x0, x22
    add x1, sp, #504
    bl SYM(out_taken)
    ldp x0, x1, [sp, #504]
    add x2, x19, #AD_PLAN_SHA
    bl SYM(add_mg_wt_sha256_hex)

    mov x0, #0
    b .Lbp_ret
.Lbp_nm:
    mov x0, #NOT_MINE
.Lbp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #544
    ret

// ad_out_str_joined(x0=const STR *arr, x1=n, x2=sep_p, x3=sep_n, x4=sanitize_flag)
.p2align 2
ad_out_str_joined:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // sep_p
    mov x22, x3                     // sep_n
    mov x23, x4                     // sanitize
    mov x24, #0
1:  cmp x24, x20
    b.hs 9f
    cbz x24, 11f
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
11: add x9, x19, x24, lsl #4
    ldp x0, x1, [x9]
    cbz x23, 12f
    bl ad_out_clean_inline
    b 13f
12: bl SYM(out_bytes)
13: add x24, x24, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ad_out_opt_bool_text(x0=val: 0=None, 1=Some(false), 2=Some(true))
.p2align 2
ad_out_opt_bool_text:
    cbz x0, 1f
    cmp x0, #1
    b.eq 2f
    ADDR x0, ad_ht_some_t
    mov x1, #ad_ht_some_t_len
    b SYM(out_bytes)
1:  ADDR x0, ad_ht_none
    mov x1, #ad_ht_none_len
    b SYM(out_bytes)
2:  ADDR x0, ad_ht_some_f
    mov x1, #ad_ht_some_f_len
    b SYM(out_bytes)

// ad_emit_receipt_text(x0=AD_CTX *ad): emits exact human-readable AdditiveReconcileReceipt
.p2align 2
ad_emit_receipt_text:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR tmp_sha1
    // [sp, #112..127]: STR tmp_sha2
    // [sp, #128..135]: u64 total_details
    mov x19, x0                     // ad

    // Line 1: additive reconciliation: ...
    AD_PUT ad_ht_1a
    ldr x0, [x19, #AD_STATUS_STR]
    ldr x1, [x19, #(AD_STATUS_STR + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_1b
    ldr x0, [x19, #AD_PLAN_SHA]
    ldr x1, [x19, #(AD_PLAN_SHA + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_1c
    ldr x0, [x19, #(AD_SRC_ISSUES + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1d
    ldr x0, [x19, #(AD_DB_ISSUES + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1e
    ldr x0, [x19, #(AD_CREATED_IDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1f
    ldr x0, [x19, #(AD_SCALAR_UPDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1g
    ldr x0, [x19, #(AD_EQUAL_IDS + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1h
    ldr x0, [x19, #(AD_SYNC_EH + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1i
    ldr x0, [x19, #(AD_CONF_ISSUES + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_1j
    ldr x0, [x19, #AD_CONF_OCC]
    bl SYM(out_u64)

    // Line 2: sync bookkeeping: ...
    AD_PUT ad_ht_1k
    ldr x0, [x19, #AD_APPLIED_EH]
    bl SYM(out_u64)
    AD_PUT_C '/'
    ldr x0, [x19, #(AD_UPD_EH + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_2b
    ldr x0, [x19, #AD_APPLIED_DIRTY]
    bl SYM(out_u64)
    AD_PUT_C '/'
    ldr x0, [x19, #AD_DIRTY_CLR]
    bl SYM(out_u64)
    AD_PUT ad_ht_2c
    ldr x0, [x19, #AD_META_UPD]
    bl ad_out_bool
    AD_PUT ad_ht_2d
    ldr x0, [x19, #AD_META_CHG]
    bl ad_out_bool

    // Line 3: audit events: ...
    AD_PUT ad_ht_3a
    ldr x0, [x19, #AD_DB_EVENTS]
    bl SYM(out_u64)
    AD_PUT_C '/'
    ldr x0, [x19, #AD_DB_EVENTS]
    bl SYM(out_u64)
    AD_PUT ad_ht_3b
    ldr x0, [x19, #(AD_DBONLY_IDS + MV_N)]
    bl SYM(out_u64)

    // Line 4: blocking cycles: ...
    AD_PUT ad_ht_3c
    ldr x0, [x19, #AD_PRE_CYCLES]
    bl SYM(out_u64)
    AD_PUT ad_ht_4b
    ldr x0, [x19, #AD_PROJ_CYCLES]
    bl SYM(out_u64)
    AD_PUT ad_ht_4c
    ldr x0, [x19, #AD_NEW_CYCLES]
    bl SYM(out_u64)

    // Line 5: authority witnesses: ...
    AD_PUT ad_ht_5a
    ldp x0, x1, [x19, #(AD_WS + AP_PATH_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5b
    ldp x0, x1, [x19, #(AD_WS + AP_ID_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5c
    ldp x0, x1, [x19, #(AD_SRC + AP_PATH_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5d
    ldp x0, x1, [x19, #(AD_SRC + AP_ID_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5e
    ldp x0, x1, [x19, #(AD_DBP + AP_PATH_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5f
    ldp x0, x1, [x19, #(AD_DBP + AP_ID_SHA)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_5g
    ldp x0, x1, [x19, #AD_LOCK_SHA]
    bl SYM(out_bytes)

    // Line 6: source witnesses: ...
    AD_PUT ad_ht_5h
    ldp x0, x1, [x19, #AD_SRC_RAW_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_6b
    ldp x0, x1, [x19, #AD_SRC_CNT_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_6c
    ldp x0, x1, [x19, #AD_SRC_PROJ_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_6d
    ldr x0, [x19, #AD_SRC_SIZE]
    bl SYM(out_u64)
    AD_PUT ad_ht_6e
    ldp x0, x1, [x19, #AD_SRC_MTIME]
    bl SYM(out_bytes)

    // Line 7: relation proof: ...
    AD_PUT ad_ht_7a
    add x0, x19, #AD_DB_REL_BEF
    bl ad_out_counts_text
    AD_PUT ad_ht_7b
    add x0, x19, #AD_REL_AFT
    bl ad_out_counts_text
    AD_PUT ad_ht_7c
    add x0, x19, #AD_REL_PLAN
    bl ad_out_counts_text
    AD_PUT ad_ht_7d
    add x0, x19, #AD_REL_APP
    bl ad_out_counts_text

    // Line 8: expected poststate digests: ...
    AD_PUT ad_ht_8a
    ldr x0, [x19, #AD_D_ISS_RAW]
    ldr x1, [x19, #(AD_D_ISS_RAW + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8b
    ldr x0, [x19, #AD_D_ISS_SEM]
    ldr x1, [x19, #(AD_D_ISS_SEM + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8c
    ldr x0, [x19, #AD_D_ISS_ICH]
    ldr x1, [x19, #(AD_D_ISS_ICH + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8d
    ldr x0, [x19, #AD_D_EH]
    ldr x1, [x19, #(AD_D_EH + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8e
    ldr x0, [x19, #AD_D_DIRTY]
    ldr x1, [x19, #(AD_D_DIRTY + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8f
    ldr x0, [x19, #AD_D_META]
    ldr x1, [x19, #(AD_D_META + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8g
    ldr x0, [x19, #AD_D_BC]
    ldr x1, [x19, #(AD_D_BC + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8h
    ldr x0, [x19, #AD_D_CC]
    ldr x1, [x19, #(AD_D_CC + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_8i
    ldr x0, [x19, #AD_D_SEQ]
    ldr x1, [x19, #(AD_D_SEQ + 8)]
    bl SYM(out_bytes)

    // Line 9: manifest digests: ...
    AD_PUT ad_ht_9a
    ldr x0, [x19, #AD_M_CREATED]
    ldr x1, [x19, #(AD_M_CREATED + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9b
    ldr x0, [x19, #AD_M_UPDATED]
    ldr x1, [x19, #(AD_M_UPDATED + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9c
    ldr x0, [x19, #AD_M_EQUAL]
    ldr x1, [x19, #(AD_M_EQUAL + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9d
    ldr x0, [x19, #AD_M_DBONLY]
    ldr x1, [x19, #(AD_M_DBONLY + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9e
    ldr x0, [x19, #AD_M_SCALARS]
    ldr x1, [x19, #(AD_M_SCALARS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9f
    ldr x0, [x19, #AD_M_REPAIRS]
    ldr x1, [x19, #(AD_M_REPAIRS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9g
    ldr x0, [x19, #AD_M_REMAPS]
    ldr x1, [x19, #(AD_M_REMAPS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9h
    ldr x0, [x19, #AD_M_CONF_IDS]
    ldr x1, [x19, #(AD_M_CONF_IDS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9i
    ldr x0, [x19, #AD_M_CONF_WIT]
    ldr x1, [x19, #(AD_M_CONF_WIT + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9j
    ldr x0, [x19, #AD_M_CONF_SD]
    ldr x1, [x19, #(AD_M_CONF_SD + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_9k
    ldr x0, [x19, #AD_M_CONF_RD]
    ldr x1, [x19, #(AD_M_CONF_RD + 8)]
    bl SYM(out_bytes)

    // Line 10 & 11: health & postcommit checks
    ldr x9, [x19, #AD_HAS_HLTH_AFT]
    cbnz x9, 1f
    AD_PUT ad_ht_10_nc
    b 2f
1:  AD_PUT ad_ht_10_ok
2:  ldr x0, [x19, #AD_PC_DB_AUTH]
    bl ad_out_opt_bool_text
    AD_PUT ad_ht_11b
    ldr x0, [x19, #AD_PC_DB_POST]
    bl ad_out_opt_bool_text
    AD_PUT ad_ht_11c
    ldr x0, [x19, #AD_PC_WS_AUTH]
    bl ad_out_opt_bool_text
    AD_PUT ad_ht_11d
    ldr x0, [x19, #AD_PC_SRC]
    bl ad_out_opt_bool_text
    AD_PUT ad_ht_11e
    ldr x0, [x19, #AD_PC_FK]
    bl ad_out_opt_bool_text
    AD_PUT ad_ht_11f
    ldr x20, [x19, #AD_PC_FAIL_BITS]
    mov x21, #0
    tst x20, #1
    b.eq 21f
    AD_PUT ad_pf_t_fk
    mov x21, #1
21: tst x20, #2
    b.eq 22f
    cbz x21, 211f
    AD_PUT ad_csp
211: AD_PUT ad_pf_t_dba
    mov x21, #1
22: tst x20, #4
    b.eq 23f
    cbz x21, 221f
    AD_PUT ad_csp
221: AD_PUT ad_pf_t_dbp
    mov x21, #1
23: tst x20, #8
    b.eq 24f
    cbz x21, 231f
    AD_PUT ad_csp
231: AD_PUT ad_pf_t_wsa
    mov x21, #1
24: tst x20, #16
    b.eq 25f
    cbz x21, 241f
    AD_PUT ad_csp
241: AD_PUT ad_pf_t_src
25: AD_PUT_C ']'
    AD_PUT_C 10

    // Scalar update witnesses (up to 32)
    ldr x20, [x19, #(AD_SCALAR_UPDS + MV_P)]
    ldr x21, [x19, #((AD_SCALAR_UPDS + MV_P) + 8)]
    mov x22, #0
31: cmp x22, x21
    b.hs 32f
    cmp x22, #AD_WIT_LIMIT
    b.hs 32f
    mov x9, #SD_SIZE
    madd x23, x22, x9, x20
    AD_PUT ad_ht_sw1
    ldp x0, x1, [x23, #SD_ID]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw2
    ldr x9, [x23, #SD_IS_CLOSURE]
    cbz x9, 311f
    AD_PUT ad_res_mono
    b 312f
311: AD_PUT ad_res_expl
312: AD_PUT ad_ht_sw3
    ldp x0, x1, [x23, #(SD_FIELDS + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1                      // ","
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT ad_ht_sw4
    ldp x0, x1, [x23, #SD_DIFF_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw5
    ldp x0, x1, [x23, #SD_BEFORE_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw6
    ldp x0, x1, [x23, #SD_AFTER_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw7
    ldp x0, x1, [x23, #SD_REL_SHA]
    bl SYM(out_bytes)
    AD_PUT_C 10
    add x22, x22, #1
    b 31b
32: cmp x21, #AD_WIT_LIMIT
    b.ls 4f
    AD_PUT ad_ht_tr_sw
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_tr_mid1
    ldr x0, [x19, #AD_M_SCALARS]
    ldr x1, [x19, #(AD_M_SCALARS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_tr_end

4:  // Content-hash repair witnesses (up to 32)
    ldr x20, [x19, #(AD_REPAIRS + MV_P)]
    ldr x21, [x19, #((AD_REPAIRS + MV_P) + 8)]
    mov x22, #0
41: cmp x22, x21
    b.hs 42f
    cmp x22, #AD_WIT_LIMIT
    b.hs 42f
    mov x9, #ARP_SIZE
    madd x23, x22, x9, x20
    AD_PUT ad_ht_chr1
    ldp x0, x1, [x23, #RP_ID]
    bl SYM(out_bytes)
    AD_PUT ad_ht_chr2
    ldp x24, x25, [x23, #RP_BEFORE]
    cbnz x24, 411f
    mov x0, #0
    bl SYM(out_u64)
    AD_PUT ad_ht_chr3
    AD_PUT ad_none
    b 412f
411: mov x0, x25
    bl SYM(out_u64)
    AD_PUT ad_ht_chr3
    mov x0, x24
    mov x1, x25
    add x2, sp, #96
    bl SYM(add_mg_wt_sha256_hex)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
412: AD_PUT ad_ht_chr4
    ldp x24, x25, [x23, #RP_AFTER]
    mov x0, x25
    bl SYM(out_u64)
    AD_PUT ad_ht_chr5
    mov x0, x24
    mov x1, x25
    add x2, sp, #112
    bl SYM(add_mg_wt_sha256_hex)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    AD_PUT_C 10
    add x22, x22, #1
    b 41b
42: cmp x21, #AD_WIT_LIMIT
    b.ls 5f
    AD_PUT ad_ht_tr_rep
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_tr_mid1
    ldr x0, [x19, #AD_M_REPAIRS]
    ldr x1, [x19, #(AD_M_REPAIRS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_tr_end

5:  // Comment remap witnesses (up to 32)
    ldr x20, [x19, #(AD_REMAPS + MV_P)]
    ldr x21, [x19, #((AD_REMAPS + MV_P) + 8)]
    mov x22, #0
51: cmp x22, x21
    b.hs 52f
    cmp x22, #AD_WIT_LIMIT
    b.hs 52f
    mov x9, #RM_SIZE
    madd x23, x22, x9, x20
    AD_PUT ad_ht_rm1
    ldp x0, x1, [x23, #RM_ID]
    bl SYM(out_bytes)
    AD_PUT ad_ht_rm2
    ldr x0, [x23, #RM_OLD]
    bl SYM(out_i64)
    AD_PUT ad_ht_rm3
    ldr x0, [x23, #RM_NEW]
    bl SYM(out_i64)
    AD_PUT ad_ht_rm4
    ldp x0, x1, [x23, #RM_SHA]
    bl SYM(out_bytes)
    AD_PUT_C 10
    add x22, x22, #1
    b 51b
52: cmp x21, #AD_WIT_LIMIT
    b.ls 6f
    AD_PUT ad_ht_tr_rm
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_tr_mid1
    ldr x0, [x19, #AD_M_REMAPS]
    ldr x1, [x19, #(AD_M_REMAPS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_tr_end

6:  // Conflict sections (only when AD_CONF_ISSUES.n > 0)
    ldr x20, [x19, #(AD_CONF_ISSUES + MV_P)]
    ldr x21, [x19, #((AD_CONF_ISSUES + MV_P) + 8)]
    cbz x21, .Lert_ret

    // 6a. conflict issue IDs line
    AD_PUT ad_ht_ci1
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_ci2
    mov x9, #AD_WIT_LIMIT
    cmp x21, x9
    csel x22, x9, x21, hi           // shown
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT ad_ht_ci3
    ldr x0, [x19, #AD_M_CONF_IDS]
    ldr x1, [x19, #(AD_M_CONF_IDS + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_ci4
    cmp x21, #AD_WIT_LIMIT
    cset x0, hi
    bl ad_out_bool
    AD_PUT ad_e_col_sp
    mov x23, #0
61: cmp x23, x22
    b.hs 615f
    cbz x23, 611f
    AD_PUT ad_csp
611: mov x9, #CI_SIZE
    madd x24, x23, x9, x20
    ldp x0, x1, [x24, #CI_ID]
    bl ad_out_clean_inline
    add x23, x23, #1
    b 61b
615: AD_PUT_C 10

    // 6b. conflict reasons line
    AD_PUT ad_ht_cr1
    ldr x23, [x19, #(AD_CONF_COUNTS + MV_P)]
    ldr x24, [x19, #((AD_CONF_COUNTS + MV_P) + 8)]
    mov x25, #0
62: cmp x25, x24
    b.hs 625f
    cbz x25, 621f
    AD_PUT ad_csp
621: mov x9, #CK_SIZE
    madd x26, x25, x9, x23
    ldp x0, x1, [x26, #CK_K]
    bl SYM(out_bytes)
    AD_PUT_C '='
    ldr x0, [x26, #CK_N]
    bl SYM(out_u64)
    add x25, x25, #1
    b 62b
625: AD_PUT_C 10

    // 6c. conflict witness lines (up to 32)
    mov x23, #0
63: cmp x23, x22
    b.hs 64f
    mov x9, #CI_SIZE
    madd x24, x23, x9, x20
    AD_PUT ad_ht_cw1
    ldp x0, x1, [x24, #CI_ID]
    bl ad_out_clean_inline
    AD_PUT ad_ht_cw2
    ldp x0, x1, [x24, #(CI_REASONS + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT_C 10
    add x23, x23, #1
    b 63b

64: // 6d. conflict detail lines (up to 32 total across all issues, while counting total_details)
    mov x27, #0                     // total_details
    mov x23, #0                     // issue idx
641: cmp x23, x21
    b.hs 65f
    mov x9, #CI_SIZE
    madd x24, x23, x9, x20          // AD_CONF_ISS *ci
    ldp x25, x26, [x24, #(CI_DETAILS + MV_P)]
    mov x28, #0                     // detail idx
642: cmp x28, x26
    b.hs 649f
    add x27, x27, #1
    cmp x27, #AD_WIT_LIMIT
    b.hi 648f
    mov x9, #DT_SIZE
    madd x9, x28, x9, x25           // AD_DETAIL *det
    str x9, [sp, #128]
    AD_PUT ad_ht_cd1
    ldp x0, x1, [x24, #CI_ID]
    bl ad_out_clean_inline
    AD_PUT ad_ht_cd2
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #DT_REASON]
    bl SYM(out_bytes)
    AD_PUT ad_ht_cd3
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #DT_KIND]
    bl SYM(out_bytes)
    AD_PUT ad_ht_cd4
    ldr x9, [sp, #128]
    ldr x10, [x9, #DT_HAS_ORD]
    cbnz x10, 643f
    AD_PUT ad_ht_none
    b 644f
643: AD_PUT ad_ht_some_o
    ldr x9, [sp, #128]
    ldr x0, [x9, #DT_ORD]
    bl SYM(out_u64)
    AD_PUT_C ')'
644: AD_PUT ad_ht_cd5
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #(DT_SUBCODES + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT ad_ht_cd6
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #(DT_RELATED + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT ad_ht_cd7
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #DT_VAL_SHA]
    cbnz x0, 645f
    AD_PUT ad_none
    b 646f
645: bl SYM(out_bytes)
646: AD_PUT ad_ht_cd8
    ldr x9, [sp, #128]
    ldp x0, x1, [x9, #DT_DIGEST]
    bl SYM(out_bytes)
    AD_PUT_C 10
648: add x28, x28, #1
    b 642b
649: add x23, x23, #1
    b 641b

65: str x27, [sp, #128]             // save total_details
    // 6e. conflict scalar witnesses (up to 32)
    ldr x23, [x19, #(AD_CONF_SDIFFS + MV_P)]
    ldr x24, [x19, #((AD_CONF_SDIFFS + MV_P) + 8)]
    mov x25, #0
651: cmp x25, x24
    b.hs 66f
    cmp x25, #AD_WIT_LIMIT
    b.hs 66f
    mov x9, #SD_SIZE
    madd x26, x25, x9, x23
    AD_PUT ad_ht_csd1
    ldp x0, x1, [x26, #SD_ID]
    bl ad_out_clean_inline
    AD_PUT ad_ht_sw3
    ldp x0, x1, [x26, #(SD_FIELDS + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT ad_ht_sw4
    ldp x0, x1, [x26, #SD_DIFF_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw5
    ldp x0, x1, [x26, #SD_BEFORE_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw6
    ldp x0, x1, [x26, #SD_AFTER_SHA]
    bl SYM(out_bytes)
    AD_PUT_C 10
    add x25, x25, #1
    b 651b

66: // 6f. conflict relation witnesses (up to 32)
    ldr x23, [x19, #(AD_CONF_RDIFFS + MV_P)]
    ldr x24, [x19, #((AD_CONF_RDIFFS + MV_P) + 8)]
    mov x25, #0
661: cmp x25, x24
    b.hs 67f
    cmp x25, #AD_WIT_LIMIT
    b.hs 67f
    mov x9, #RD_SIZE
    madd x26, x25, x9, x23
    AD_PUT ad_ht_crd1
    ldp x0, x1, [x26, #RD_ID]
    bl ad_out_clean_inline
    AD_PUT ad_ht_crd2
    ldp x0, x1, [x26, #(RD_CLASSES + MV_P)]
    ADDR x2, ad_csp
    mov x3, #1
    mov x4, #0
    bl ad_out_str_joined
    AD_PUT ad_ht_crd3
    add x0, x26, #RD_BEF_CNT
    bl ad_out_counts_text
    AD_PUT ad_ht_crd4
    add x0, x26, #RD_AFT_CNT
    bl ad_out_counts_text
    AD_PUT ad_ht_crd5
    ldr x0, [x26, #(RD_ADDED + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_crd6
    ldr x0, [x26, #(RD_REMOVED + MV_N)]
    bl SYM(out_u64)
    AD_PUT ad_ht_sw4
    ldp x0, x1, [x26, #RD_DIFF_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw5
    ldp x0, x1, [x26, #RD_BEF_SHA]
    bl SYM(out_bytes)
    AD_PUT ad_ht_sw6
    ldp x0, x1, [x26, #RD_AFT_SHA]
    bl SYM(out_bytes)
    AD_PUT_C 10
    add x25, x25, #1
    b 661b

67: // 6g. conflict truncation summary line (if any > 32)
    ldr x27, [sp, #128]             // total_details
    ldr x24, [x19, #(AD_CONF_SDIFFS + MV_N)]
    ldr x25, [x19, #(AD_CONF_RDIFFS + MV_N)]
    cmp x21, #AD_WIT_LIMIT
    b.hi 671f
    cmp x27, #AD_WIT_LIMIT
    b.hi 671f
    cmp x24, #AD_WIT_LIMIT
    b.hi 671f
    cmp x25, #AD_WIT_LIMIT
    b.ls 68f
671: AD_PUT ad_ht_cwo1
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT_C '/'
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_cwo2
    mov x0, x22
    bl SYM(out_u64)
    AD_PUT_C '/'
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_ht_cwo3
    mov x9, #AD_WIT_LIMIT
    cmp x27, x9
    csel x0, x9, x27, hi
    bl SYM(out_u64)
    AD_PUT_C '/'
    mov x0, x27
    bl SYM(out_u64)
    AD_PUT ad_ht_cwo4
    mov x9, #AD_WIT_LIMIT
    cmp x24, x9
    csel x0, x9, x24, hi
    bl SYM(out_u64)
    AD_PUT_C '/'
    mov x0, x24
    bl SYM(out_u64)
    AD_PUT ad_ht_cwo5
    mov x9, #AD_WIT_LIMIT
    cmp x25, x9
    csel x0, x9, x25, hi
    bl SYM(out_u64)
    AD_PUT_C '/'
    mov x0, x25
    bl SYM(out_u64)
    AD_PUT ad_ht_cwo6
    ldr x0, [x19, #AD_M_CONF_WIT]
    ldr x1, [x19, #(AD_M_CONF_WIT + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_cwo7
    ldr x0, [x19, #AD_M_CONF_SD]
    ldr x1, [x19, #(AD_M_CONF_SD + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_cwo8
    ldr x0, [x19, #AD_M_CONF_RD]
    ldr x1, [x19, #(AD_M_CONF_RD + 8)]
    bl SYM(out_bytes)
    AD_PUT ad_ht_cwo9

68: // 6h. review hint if any scalar drift conflict reason present
    ldr x23, [x19, #(AD_CONF_COUNTS + MV_P)]
    ldr x24, [x19, #((AD_CONF_COUNTS + MV_P) + 8)]
    mov x25, #0
681: cmp x25, x24
    b.hs .Lert_ret
    mov x9, #CK_SIZE
    madd x26, x25, x9, x23
    ldp x0, x1, [x26, #CK_K]
    ADDR x2, ad_r_eq_ts
    mov x3, #ad_r_eq_ts_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 682f
    ldp x0, x1, [x26, #CK_K]
    ADDR x2, ad_r_db_newer
    mov x3, #ad_r_db_newer_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 682f
    ldp x0, x1, [x26, #CK_K]
    ADDR x2, ad_r_src_newer
    mov x3, #ad_r_src_newer_len
    bl SYM(add_mg_str_eq)
    cbnz x0, 682f
    add x25, x25, #1
    b 681b
682: AD_PUT ad_ht_hint

.Lert_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ad_do_apply(x0=AD_CTX *ad, x1=DB *db, x2=const STR *canon_dir, x3=const STR *abs_db, x4=const STR *abs_jsonl) -> 0 ok or NOT_MINE
.p2align 2
ad_do_apply:
    sub sp, sp, #(480 + PG_SIZE + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..239]:  ADD_APPLY_PLAN ap (144)
    // [sp, #240..303]: CHANGE ch (64)
    // [sp, #304..319]: DATE tmp_date
    // [sp, #320..335]: STR tmp_str / root_dir
    // [sp, #336..415]: AD_PLACE chk_place (80)
    // [sp, #416..431]: STR chk_lock_sha
    // [sp, #432..455]: saved canon_dir, abs_db, abs_jsonl
    // [sp, #456..471]: STR src_after_raw
    // [sp, #480..480+PG_SIZE-1]: PAGER
    // [sp, #480+PG_SIZE..]:      DB db2
    mov x19, x0                     // ad
    mov x20, x1                     // db
    str x2, [sp, #432]
    str x3, [sp, #440]
    str x4, [sp, #448]
    add x0, sp, #96
    mov x1, #224
    bl ad_memzero

    // 1. Build ADD_APPLY_PLAN
    // 1a. IMPORT_ROW array from AD_MUTS
    ldr x21, [x19, #(AD_MUTS + MV_P)]
    ldr x22, [x19, #((AD_MUTS + MV_P) + 8)]
    cbz x22, 2f
    mov x9, #IW_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // IMPORT_ROW *rows
    str x23, [sp, #(96 + AAP_ROWS)]
    str x22, [sp, #(96 + AAP_NROWS)]
    mov x24, #0
1:  cmp x24, x22
    b.hs 2f
    mov x9, #AM_SIZE
    madd x25, x24, x9, x21          // AD_MUT*
    mov x9, #IW_SIZE
    madd x26, x24, x9, x23          // IMPORT_ROW*
    ldr x9, [x25, #AM_IS_NEW]
    cbnz x9, 101f
    mov w10, #IW_IN_PLACE
    b 102f
101: mov w10, #IW_NEW
102: str w10, [x26, #IW_KIND]
    // Clone rec, clear MR_FLAGS, set MR_CHASH, build DB_VAL[39]
    mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x27, x0
    ldr x1, [x25, #AM_REC]
    mov x2, #MR_SIZE
    bl ad_memcpy
    str xzr, [x27, #MR_FLAGS]
    ldp x9, x10, [x25, #AM_CHASH]
    str x9, [x27, #MR_CHASH]
    str x10, [x27, #(MR_CHASH + 8)]
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x26, #IW_ID]
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    str x28, [x26, #IW_VALS]
    mov x0, x27
    ldr x1, [x19, #AD_MC]
    add x1, x1, #MC_NOW
    mov x2, x28
    bl SYM(add_mg_build_issue_vals)
    cbnz x0, .Lda_nm
    // Only populate labels/deps/comments for IW_NEW
    ldr x9, [x25, #AM_IS_NEW]
    cbz x9, 19f
    ldr x9, [x27, #I_LABELS]
    ldr w10, [x27, #I_NLABELS]
    stp x9, x10, [x26, #IW_LABELS]
    // Build IWL array from deps
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 15f
    mov x9, #IWL_SIZE
    mul x0, x28, x9
    bl SYM(arena_alloc)
    stp x0, x28, [x26, #IW_LINKS]
    str x0, [sp, #472]              // iwl_arr
    mov x25, #0
11: cmp x25, x28
    b.hs 15f
    ldr x9, [x27, #I_DEPS]
    mov x10, #DEP_SIZE
    madd x9, x25, x10, x9           // DEP*
    ldr x10, [sp, #472]
    mov x11, #IWL_SIZE
    madd x10, x25, x11, x10         // IWL*
    ldp x11, x12, [x27, #I_ID]
    stp x11, x12, [x10, #0]
    ldp x11, x12, [x9, #D_TARGET]
    stp x11, x12, [x10, #16]
    ldp x11, x12, [x9, #D_TYPE]
    stp x11, x12, [x10, #32]
    ldp x11, x12, [x9, #D_CREATED_BY]
    stp x11, x12, [x10, #64]
    ldp x11, x12, [x9, #D_METADATA]
    stp x11, x12, [x10, #80]
    ldp x11, x12, [x9, #D_THREAD]
    stp x11, x12, [x10, #96]
    ldr x11, [x9, #D_CREATED_SEC]
    ldr w12, [x9, #D_CREATED_NS]
    str x11, [sp, #304]
    str w12, [sp, #312]
    str wzr, [sp, #316]
    add x0, sp, #304
    add x1, x10, #48
    bl SYM(add_mg_fmt_rfc_plus)
    add x25, x25, #1
    b 11b
15: // Build IWC array from comments
    ldr w28, [x27, #I_NCOMMENTS]
    cbz w28, 19f
    mov x9, #IWC_SIZE
    mul x0, x28, x9
    bl SYM(arena_alloc)
    stp x0, x28, [x26, #IW_CMTS]
    str x0, [sp, #472]              // iwc_arr
    mov x25, #0
16: cmp x25, x28
    b.hs 19f
    ldr x9, [x27, #I_COMMENTS]
    mov x10, #COMMENT_SIZE
    madd x9, x25, x10, x9           // COMMENT*
    ldr x10, [sp, #472]
    mov x11, #IWC_SIZE
    madd x10, x25, x11, x10         // IWC*
    ldr x11, [x9, #C_GIVEN]
    str x11, [x10, #IWC_NUMBER]
    ldp x11, x12, [x27, #I_ID]
    stp x11, x12, [x10, #(IWC_TEXTS + 0)]
    ldp x11, x12, [x9, #C_AUTHOR]
    stp x11, x12, [x10, #(IWC_TEXTS + 16)]
    ldp x11, x12, [x9, #C_TEXT]
    stp x11, x12, [x10, #(IWC_TEXTS + 32)]
    ldr x11, [x9, #C_ORDER]
    ldr w12, [x9, #(C_ORDER + 8)]
    str x11, [sp, #304]
    str w12, [sp, #312]
    str wzr, [sp, #316]
    add x0, sp, #304
    add x1, x10, #(IWC_TEXTS + 48)
    bl SYM(add_mg_fmt_rfc_plus)
    add x25, x25, #1
    b 16b
19: add x24, x24, #1
    b 1b

2:  // 1b. Repairs M_KV array
    ldr x21, [x19, #(AD_REPAIRS + MV_P)]
    ldr x22, [x19, #((AD_REPAIRS + MV_P) + 8)]
    cbz x22, 3f
    lsl x0, x22, #5
    bl SYM(arena_alloc)
    str x0, [sp, #(96 + AAP_REPAIRS)]
    str x22, [sp, #(96 + AAP_NREPAIRS)]
    mov x23, #0
21: cmp x23, x22
    b.hs 3f
    mov x9, #ARP_SIZE
    madd x10, x23, x9, x21
    add x11, x0, x23, lsl #5
    ldp x12, x13, [x10, #RP_ID]
    stp x12, x13, [x11, #MKV_K]
    ldp x12, x13, [x10, #RP_AFTER]
    stp x12, x13, [x11, #MKV_V]
    add x23, x23, #1
    b 21b

3:  // 1c. Sync IDs STR array from AD_SYNC_EH
    ldr x21, [x19, #(AD_SYNC_EH + MV_P)]
    ldr x22, [x19, #((AD_SYNC_EH + MV_P) + 8)]
    cbz x22, 4f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [sp, #(96 + AAP_SYNC_IDS)]
    str x22, [sp, #(96 + AAP_NSYNC_IDS)]
    mov x23, #0
31: cmp x23, x22
    b.hs 4f
    add x10, x21, x23, lsl #5
    add x11, x0, x23, lsl #4
    ldp x12, x13, [x10, #MKV_K]
    stp x12, x13, [x11]
    add x23, x23, #1
    b 31b

4:  // 1d. Remaining ADD_APPLY_PLAN fields
    ldr x9, [x19, #(AD_UPD_EH + MV_P)]
    ldr x10, [x19, #((AD_UPD_EH + MV_P) + 8)]
    stp x9, x10, [sp, #(96 + AAP_EH)]
    ldr x9, [x19, #AD_CACHE_REB]
    str x9, [sp, #(96 + AAP_REBUILD)]
    ldr x9, [x19, #(AD_EXP_BC_PAIRS + MV_P)]
    ldr x10, [x19, #((AD_EXP_BC_PAIRS + MV_P) + 8)]
    stp x9, x10, [sp, #(96 + AAP_BLOCKED)]
    ldr x9, [x19, #(AD_EXP_CC_VEC + MV_P)]
    ldr x10, [x19, #((AD_EXP_CC_VEC + MV_P) + 8)]
    stp x9, x10, [sp, #(96 + AAP_COUNTERS)]
    ldr x9, [x19, #(AD_MARKS_VEC + MV_P)]
    ldr x10, [x19, #((AD_MARKS_VEC + MV_P) + 8)]
    stp x9, x10, [sp, #(96 + AAP_MARKS)]
    ldp x9, x10, [x19, #AD_SRC_MTIME]
    stp x9, x10, [sp, #(96 + AAP_MTIME)]

    // 2. Open pager, run change_additive_apply, commit atomically!
    mov x0, x20
    add x1, sp, #480
    bl SYM(pager_open)
    cbnz x0, .Lda_nm

    add x9, sp, #480
    str x9, [sp, #(240 + CH_PAGER)]
    str x20, [sp, #(240 + CH_DB)]
    ldr x21, [x19, #AD_MC]
    add x9, x21, #MC_SETUP
    str x9, [sp, #(240 + CH_SETUP)]
    ldp x9, x10, [x21, #MC_ACTOR]
    stp x9, x10, [sp, #(240 + CH_ACTOR)]
    ldp x9, x10, [x21, #MC_NOW]
    stp x9, x10, [sp, #(240 + CH_NOW)]
    str xzr, [sp, #(240 + CH_WISH)]

    add x0, sp, #240
    add x1, sp, #96
    bl SYM(change_additive_apply)
    cbnz x0, .Lda_nm

    add x0, sp, #480
    add x1, x21, #MC_SETUP
    add x2, x21, #MC_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .Lda_nm

    // 3. Postcommit verification on freshly reopened DB!
    add x22, sp, #(480 + PG_SIZE)   // DB *db2
    ldr x0, [x21, #(MC_SETUP + SU_DB)]
    mov x1, x22
    mov x2, #0
    bl SYM(db_open_image)
    cbnz x0, .Lda_nm

    // 3a. Health check after commit
    mov x0, x19
    mov x1, x22
    mov x2, #0
    bl ad_check_db_health
    cbz x0, 51f
    mov x9, #1                      // Some(false)
    str x9, [x19, #AD_PC_FK]
    ldr x10, [x19, #AD_PC_FAIL_BITS]
    orr x10, x10, #1
    str x10, [x19, #AD_PC_FAIL_BITS]
    b 52f
51: mov x9, #2                      // Some(true)
    str x9, [x19, #AD_PC_FK]
    mov x9, #1
    str x9, [x19, #AD_HAS_HLTH_AFT]

52: // 3b. Capture target_after witness & compare with expected_target_after
    mov x0, x21
    mov x1, x22
    add x2, x19, #AD_AFT_WIT_JSON
    bl SYM(add_mg_capture_db_witness)
    cbnz x0, .Lda_nm
    ldr x0, [x19, #AD_AFT_WIT_JSON]
    ldr x1, [x19, #(AD_AFT_WIT_JSON + 8)]
    ldr x2, [x19, #AD_EXP_WIT_JSON]
    ldr x3, [x19, #(AD_EXP_WIT_JSON + 8)]
    bl SYM(add_mg_str_eq)
    cbnz x0, 53f
    mov x9, #1
    str x9, [x19, #AD_PC_DB_POST]
    ldr x10, [x19, #AD_PC_FAIL_BITS]
    orr x10, x10, #4
    str x10, [x19, #AD_PC_FAIL_BITS]
    b 54f
53: mov x9, #2
    str x9, [x19, #AD_PC_DB_POST]

54: // 3c. Verify workspace, database, and source authority preserved
    ldr x0, [sp, #432]              // canon_dir STR*
    add x1, sp, #320                // root STR
    bl ad_parent_dir
    // Workspace identity
    ldr x0, [x21, #(MC_SETUP + SU_DIR)]
    add x1, sp, #320
    ADDR x2, ad_role_ws
    mov x3, #ad_role_ws_len
    add x4, sp, #336
    bl ad_place_of
    cbnz x0, 541f
    ldp x0, x1, [sp, #(336 + AP_ID_SHA)]
    ldp x2, x3, [x19, #(AD_WS + AP_ID_SHA)]
    bl SYM(add_mg_str_eq)
    cbnz x0, 542f
541: mov x9, #1
    str x9, [x19, #AD_PC_WS_AUTH]
    ldr x10, [x19, #AD_PC_FAIL_BITS]
    orr x10, x10, #8
    str x10, [x19, #AD_PC_FAIL_BITS]
    b 55f
542: mov x9, #2
    str x9, [x19, #AD_PC_WS_AUTH]

55: // Database authority (path + lock_sha; note pager_commit replaces DB file so path_sha + lock_sha match!)
    ldr x0, [x21, #(MC_SETUP + SU_DB)]
    add x1, sp, #320
    ADDR x2, ad_role_db
    mov x3, #ad_role_db_len
    add x4, sp, #336
    bl ad_place_of
    cbnz x0, 551f
    ldp x0, x1, [sp, #(336 + AP_PATH_SHA)]
    ldp x2, x3, [x19, #(AD_DBP + AP_PATH_SHA)]
    bl SYM(add_mg_str_eq)
    cbz x0, 551f
    add x0, sp, #(336 + AP_CANON)
    add x1, sp, #416
    bl ad_lock_authority_sha
    ldp x0, x1, [sp, #416]
    ldp x2, x3, [x19, #AD_LOCK_SHA]
    bl SYM(add_mg_str_eq)
    cbnz x0, 552f
551: mov x9, #1
    str x9, [x19, #AD_PC_DB_AUTH]
    ldr x10, [x19, #AD_PC_FAIL_BITS]
    orr x10, x10, #2
    str x10, [x19, #AD_PC_FAIL_BITS]
    b 56f
552: mov x9, #2
    str x9, [x19, #AD_PC_DB_AUTH]

56: // Source identity & content preserved
    ldr x0, [x21, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #320
    ADDR x2, ad_role_src
    mov x3, #ad_role_src_len
    add x4, sp, #336
    bl ad_place_of
    cbnz x0, 561f
    ldp x0, x1, [sp, #(336 + AP_ID_SHA)]
    ldp x2, x3, [x19, #(AD_SRC + AP_ID_SHA)]
    bl SYM(add_mg_str_eq)
    cbz x0, 561f
    ldr x0, [x21, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #456
    bl SYM(file_map)
    tbnz x0, #63, 561f
    ldp x0, x1, [sp, #456]
    add x2, sp, #416
    bl SYM(add_mg_wt_sha256_hex)
    ldp x0, x1, [sp, #416]
    ldp x2, x3, [x19, #AD_SRC_RAW_SHA]
    bl SYM(add_mg_str_eq)
    cbnz x0, 562f
561: mov x9, #1
    str x9, [x19, #AD_PC_SRC]
    ldr x10, [x19, #AD_PC_FAIL_BITS]
    orr x10, x10, #16
    str x10, [x19, #AD_PC_FAIL_BITS]
    b 57f
562: mov x9, #2
    str x9, [x19, #AD_PC_SRC]

57: // 4. Set applied receipt counters & status
    ldr x9, [x19, #(AD_REPAIRS + MV_N)]
    str x9, [x19, #AD_APPLIED_REP]
    ldr x9, [x19, #(AD_UPD_EH + MV_N)]
    str x9, [x19, #AD_APPLIED_EH]
    ldr x9, [x19, #AD_DIRTY_CLR]
    str x9, [x19, #AD_APPLIED_DIRTY]
    ldr x9, [x19, #AD_REL_PLAN]
    ldr x10, [x19, #(AD_REL_PLAN + 8)]
    ldr x11, [x19, #(AD_REL_PLAN + 16)]
    str x9, [x19, #AD_REL_APP]
    str x10, [x19, #(AD_REL_APP + 8)]
    str x11, [x19, #(AD_REL_APP + 16)]
    ldr x9, [x19, #AD_CACHE_REB]
    str x9, [x19, #AD_CACHE_PERF]
    ldr x9, [x19, #AD_META_UPD]
    str x9, [x19, #AD_META_CHG]

    ldr x9, [x19, #AD_PC_FAIL_BITS]
    cbz x9, 571f
    ADDR x9, ad_st_pcfail
    mov x10, #ad_st_pcfail_len
    b 573f
571: ldr x9, [x19, #AD_IS_MARKS_ONLY]
    cbz x9, 572f
    ADDR x9, ad_st_app_meta
    mov x10, #ad_st_app_meta_len
    b 573f
572: ADDR x9, ad_st_applied
    mov x10, #ad_st_applied_len
573: str x9, [x19, #AD_STATUS_STR]
str x10, [x19, #(AD_STATUS_STR + 8)]

    mov x0, #0
    b .Lda_ret
.Lda_nm:
    mov x0, #NOT_MINE
.Lda_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(480 + PG_SIZE + DB_SIZE)
    ret

// ad_release_all(x0=AD_CTX *ad, x1=u64 *held_locks_ptr): closes AD_SRC_FD if open & drops MC_HOLD if held
.p2align 2
ad_release_all:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #AD_SRC_FD]
    cmp x0, #0
    b.lt 1f
    mov x9, #-1
    str x9, [x19, #AD_SRC_FD]
    bl SYM(sys_close)
1:  ldr x9, [x20]
    cbz x9, 2f
    str xzr, [x20]
    ldr x0, [x19, #AD_MC]
    bl SYM(add_mg_release_locks)
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t additive_run(M_CTX *mc, DB *db, const STR *canon_dir, const STR *abs_db, const STR *abs_jsonl) -> exit status or NOT_MINE
FN(additive_run)
    sub sp, sp, #(304 + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR root_dir
    // [sp, #112..191]: AD_PLACE chk (80)
    // [sp, #192..199]: const char **res_vals
    // [sp, #200..223]: saved canon_dir, abs_db, abs_jsonl
    // [sp, #224..231]: DB *active_db
    // [sp, #232..239]: u64 held_locks (0/1)
    // [sp, #304..]:    DB db_live (256)
    mov x20, x0                     // mc
    str x1, [sp, #224]              // active_db
    str x2, [sp, #200]              // canon_dir
    str x3, [sp, #208]              // abs_db
    str x4, [sp, #216]              // abs_jsonl
    str xzr, [sp, #232]

    // Allocate & initialize AD_CTX
    mov x0, #AD_CTX_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // ad
    str x20, [x19, #AD_MC]
    ldr x9, [sp, #224]
    str x9, [x19, #AD_DB]
    mov x9, #-1
    str x9, [x19, #AD_SRC_FD]

    ldr x9, [x20, #MC_OPTS]
    lsr x10, x9, #SO_B_APPLY
    and x10, x10, #1
    str x10, [x19, #AD_IS_APPLY]
    ldr x11, [x20, #MC_IS_JSON]
    ADDR x12, SYM(g_ctx)
    ldr x13, [x12, #CTX_FLAGS]
    and x13, x13, #F_JSON
    orr x11, x11, x13
    cmp x11, #0
    cset x11, ne
    str x11, [x19, #AD_IS_JSON]

    // Read --expect-plan-sha256 (OPT_EXPECT_PLAN_SHA256)
    ldr x0, [x20, #MC_LINE]
    mov w1, #OPT_EXPECT_PLAN_SHA256
    bl SYM(line_value)
    cbz x0, 1f
    mov x21, x0
    bl ad_c_len
    stp x21, x0, [x19, #AD_EXPECT_SHA]

1:  // Read --resolve-source-id list (OPT_RESOLVE_SOURCE_ID) -> sorted deduped AD_ASKED
    ldr x0, [x20, #MC_LINE]
    mov w1, #OPT_RESOLVE_SOURCE_ID
    add x2, sp, #192
    bl SYM(line_values)
    mov x21, x0                     // count
    ldr x22, [sp, #192]             // const char **
    mov x23, #0
11: cmp x23, x21
    b.hs 12f
    ldr x24, [x22, x23, lsl #3]
    mov x0, x24
    bl ad_c_len
    mov x25, x0
    add x0, x19, #AD_ASKED
    mov x1, #16
    bl SYM(add_mg_vec_push)
    stp x24, x25, [x0]
    add x23, x23, #1
    b 11b
12: add x0, x19, #AD_ASKED
    bl ad_strvec_dedup

    // Compute root_dir = parent(canon_dir)
    ldr x0, [sp, #200]
    add x1, sp, #96
    bl ad_parent_dir

    // Branch: --apply acquires locks BEFORE reading DB & source; --dry-run stays read-only!
    ldr x9, [x19, #AD_IS_APPLY]
    cbz x9, .Lar_plan

    // === --apply lock acquisition sequence ===
    // 1. HOLD_TWO (.write.lock + .br-db-write-*.lock)
    add x0, x20, #MC_HOLD
    mov x1, #H_SIZE
    bl ad_memzero
    ldr x9, [x20, #MC_TIMEOUT_MS]
    str x9, [x20, #(MC_HOLD + H_TIMEOUT_MS)]
    add x0, x20, #MC_SETUP
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, x20, #MC_HOLD
    bl SYM(hold_take)
    cbnz x0, .Lar_ret               // hold_take emitted exact lock error or NOT_MINE
    mov x9, #1
    str x9, [sp, #232]              // held_locks = 1

    // 2. Re-open DB fresh under DB authority lock & verify not unmerged
    ldr x0, [x20, #(MC_SETUP + SU_DB)]
    add x1, sp, #304
    mov x2, #0
    bl SYM(db_open_image)
    cbnz x0, .Lar_nm_drop
    add x0, sp, #304
    bl SYM(db_unmerged)
    cbnz x0, .Lar_nm_drop
    add x9, sp, #304
    str x9, [sp, #224]
    str x9, [x19, #AD_DB]

    // 3. Acquire .sync.lock directly (sync_lock skips CMD_SYNC!)
    add x0, x20, #MC_SETUP
    add x1, x20, #MC_HOLD
    bl ad_take_sync_lock
    cbz x0, 21f
    cmp x0, #1
    b.ne 20f
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x0, ad_e_sync_lk
    mov x1, #ad_e_sync_lk_len
    bl SYM(error_sync_conflict)
    b .Lar_ret
20: mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    AD_PUT ad_s_sync_auth1
    ldr x9, [sp, #200]
    ldp x0, x1, [x9]
    ADDR x2, ad_role_ws
    mov x3, #ad_role_ws_len
    bl SYM(add_mg_ra_emit_desc)
    AD_PUT ad_s_path_supp
    mov x0, x21
    bl ad_err_cfg_from
    b .Lar_ret

21: // 4. Acquire JSONL-family lock (HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x0, x20, #MC_SETUP
    mov x1, #(HOLD_JSONL | HOLD_ADD | HOLD_USE_TIMEOUT)
    add x2, x20, #MC_HOLD
    bl SYM(hold_take)
    cbz x0, 22f
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    AD_PUT ad_s_jsonl_auth1
    ldr x9, [sp, #216]
    ldp x0, x1, [x9]
    ADDR x2, ad_role_src
    mov x3, #ad_role_src_len
    bl SYM(add_mg_ra_emit_desc)
    AD_PUT ad_s_path_supp
    mov x0, x21
    bl ad_err_cfg_from
    b .Lar_ret

22: // 5. Open source file & take non-blocking exclusive flock on it
    ldr x0, [x20, #(MC_SETUP + SU_JSONL)]
    NUMBER x1, (O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lar_nm_drop
    str x0, [x19, #AD_SRC_FD]
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cbz x0, .Lar_plan
    cmn x0, #E_WOULDBLOCK
    b.ne .Lar_nm_drop
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_src_busy1
    ldr x9, [sp, #216]
    ldp x0, x1, [x9]
    ADDR x2, ad_role_src
    mov x3, #ad_role_src_len
    bl SYM(add_mg_ra_emit_desc)
    AD_PUT ad_e_src_busy2
    mov x0, x21
    bl ad_err_sc_from
    b .Lar_ret

.Lar_plan:
    // Compute workspace, source, database provenance places & write_lock_authority_sha256
    ldr x0, [x20, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    ADDR x2, ad_role_ws
    mov x3, #ad_role_ws_len
    add x4, x19, #AD_WS
    bl ad_place_of
    cbnz x0, .Lar_nm_drop

    ldr x0, [x20, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #96
    ADDR x2, ad_role_src
    mov x3, #ad_role_src_len
    add x4, x19, #AD_SRC
    bl ad_place_of
    cbnz x0, .Lar_nm_drop

    ldr x0, [x20, #(MC_SETUP + SU_DB)]
    add x1, sp, #96
    ADDR x2, ad_role_db
    mov x3, #ad_role_db_len
    add x4, x19, #AD_DBP
    bl ad_place_of
    cbnz x0, .Lar_nm_drop

    add x0, x19, #(AD_DBP + AP_CANON)
    add x1, x19, #AD_LOCK_SHA
    bl ad_lock_authority_sha

    // Preflight DB health gate (trees + rows + 14-table FK + positive comments + non-neg seq)
    mov x0, x19
    ldr x1, [sp, #224]
    mov x2, #0
    bl ad_check_db_health
    cbnz x0, .Lar_err_drop

    // Strict source load & validation
    mov x0, x19
    ldr x1, [x20, #(MC_SETUP + SU_JSONL)]
    ldr x2, [x19, #AD_SRC_FD]
    bl ad_load_source
    cbnz x0, .Lar_err_drop

    // Load DB state & target_before witness
    mov x0, x19
    ldr x1, [sp, #224]
    bl ad_load_db_state
    cbnz x0, .Lar_nm_drop

    // Referential completeness check (dependencies.depends_on_id)
    mov x0, x19
    ldr x1, [sp, #224]
    mov x2, #1
    bl ad_check_db_health
    cbnz x0, .Lar_err_drop

    // Build complete plan, witnesses, digests, and plan_sha256!
    mov x0, x19
    bl ad_build_plan
    cbnz x0, .Lar_err_drop

    // Branch: --dry-run vs --apply
    ldr x9, [x19, #AD_IS_APPLY]
    cbnz x9, .Lar_apply

    // === --dry-run: verify provenance unchanged while planning, emit receipt, exit 0 or 6 ===
    ldr x0, [x20, #(MC_SETUP + SU_DIR)]
    add x1, sp, #96
    ADDR x2, ad_role_ws
    mov x3, #ad_role_ws_len
    add x4, sp, #112
    bl ad_place_of
    cbnz x0, 31f
    ldp x0, x1, [sp, #(112 + AP_ID_SHA)]
    ldp x2, x3, [x19, #(AD_WS + AP_ID_SHA)]
    bl SYM(add_mg_str_eq)
    cbz x0, 31f

    ldr x0, [x20, #(MC_SETUP + SU_DB)]
    add x1, sp, #96
    ADDR x2, ad_role_db
    mov x3, #ad_role_db_len
    add x4, sp, #112
    bl ad_place_of
    cbnz x0, 31f
    ldp x0, x1, [sp, #(112 + AP_ID_SHA)]
    ldp x2, x3, [x19, #(AD_DBP + AP_ID_SHA)]
    bl SYM(add_mg_str_eq)
    cbz x0, 31f

    ldr x0, [x20, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #96
    ADDR x2, ad_role_src
    mov x3, #ad_role_src_len
    add x4, sp, #112
    bl ad_place_of
    cbnz x0, 31f
    ldp x0, x1, [sp, #(112 + AP_ID_SHA)]
    ldp x2, x3, [x19, #(AD_SRC + AP_ID_SHA)]
    bl SYM(add_mg_str_eq)
    cbnz x0, 32f
31: ADDR x0, ad_e_ws_drift
    mov x1, #ad_e_ws_drift_len
    bl SYM(error_sync_conflict)
    b .Lar_ret

32: ldr x9, [x19, #AD_IS_JSON]
    cbz x9, 33f
    mov x0, x19
    mov x1, #1
    bl ad_emit_receipt_json
    b 34f
33: mov x0, x19
    bl ad_emit_receipt_text
34: ldr x9, [x19, #(AD_CONF_ISSUES + MV_N)]
    cmp x9, #0
    mov x10, #6
    csel x0, x10, xzr, ne
    b .Lar_ret

.Lar_apply:
    // Verify --expect-plan-sha256 matches exact computed plan_sha256
    ldp x0, x1, [x19, #AD_EXPECT_SHA]
    cbz x0, 41f
    ldr x2, [x19, #AD_PLAN_SHA]
    ldr x3, [x19, #(AD_PLAN_SHA + 8)]
    bl SYM(add_mg_str_eq)
    cbnz x0, 42f
41: mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x0, ad_e_stale_sha
    mov x1, #ad_e_stale_sha_len
    bl SYM(error_sync_conflict)
    b .Lar_ret

42: // Refuse to apply if any conflicts
    ldr x21, [x19, #(AD_CONF_ISSUES + MV_N)]
    cbz x21, 43f
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    AD_PUT ad_e_conf1
    mov x0, x21
    bl SYM(out_u64)
    AD_PUT ad_e_conf2
    ldr x0, [x19, #AD_CONF_OCC]
    bl SYM(out_u64)
    AD_PUT ad_e_conf3
    mov x0, x22
    bl ad_err_sc_from
    b .Lar_ret

43: // Execute transactional apply (unless idle)
    ldr x9, [x19, #AD_IS_IDLE]
    cbz x9, 44f
    // Idle apply: no DB write needed; target_after = target_before, all postcommit checks true
    ldr x9, [x19, #AD_WIT_BEF_JSON]
    ldr x10, [x19, #(AD_WIT_BEF_JSON + 8)]
    str x9, [x19, #AD_AFT_WIT_JSON]
    str x10, [x19, #(AD_AFT_WIT_JSON + 8)]
    mov x9, #1
    str x9, [x19, #AD_HAS_HLTH_AFT]
    mov x9, #2
    str x9, [x19, #AD_PC_DB_AUTH]
    str x9, [x19, #AD_PC_DB_POST]
    str x9, [x19, #AD_PC_WS_AUTH]
    str x9, [x19, #AD_PC_SRC]
    str x9, [x19, #AD_PC_FK]
    b 45f

44: mov x0, x19
    ldr x1, [sp, #224]
    ldr x2, [sp, #200]
    ldr x3, [sp, #208]
    ldr x4, [sp, #216]
    bl ad_do_apply
    cbnz x0, .Lar_nm_drop

45: mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    ldr x9, [x19, #AD_IS_JSON]
    cbz x9, 46f
    mov x0, x19
    mov x1, #1
    bl ad_emit_receipt_json
    b 47f
46: mov x0, x19
    bl ad_emit_receipt_text
47: ldr x9, [x19, #AD_PC_FAIL_BITS]
    cmp x9, #0
    mov x10, #6
    csel x0, x10, xzr, ne
    b .Lar_ret

.Lar_err_drop:
    mov x21, x0
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    mov x0, x21
    b .Lar_ret

.Lar_nm_drop:
    mov x0, x19
    add x1, sp, #232
    bl ad_release_all
    mov x0, #NOT_MINE
    b .Lar_ret

.Lar_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(304 + DB_SIZE)
    ret
END(additive_run)

// ad_take_sync_lock(x0=SETUP*, x1=HOLD*) -> 0 acquired, 1 held by another process, -errno open/flock error
.p2align 2
ad_take_sync_lock:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    mov x20, x0
    ldr x9, [x19, #H_FD_SYNC]
    tbz x9, #63, 8f                 // already held
    ldr x21, [x20, #(SU_DIR + 8)]
    ldr x20, [x20, #SU_DIR]
    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x20
    mov x2, x21
    bl ad_memcpy
    add x0, x22, x21
    ADDR x1, ad_s_sync_lk_path
    mov x2, #12
    bl ad_memcpy
1:  mov x0, x22
    NUMBER x1, (O_RDWR | O_CREAT | O_CLOEXEC)
    mov x2, #0666
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 1b
    tbnz x0, #63, 9f
    mov x20, x0
2:  mov x0, x20
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    cmn x0, #E_INTR
    b.eq 2b
    cbnz x0, 7f
    str x20, [x19, #H_FD_SYNC]
    ldr x9, [x19, #H_HELD]
    orr x9, x9, #HOLD_SYNC
    str x9, [x19, #H_HELD]
8:  mov x0, #0
    b 9f
7:  mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    cmn x21, #E_WOULDBLOCK
    mov x9, #1
    csel x0, x9, x21, eq
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

NOTE_STACK
