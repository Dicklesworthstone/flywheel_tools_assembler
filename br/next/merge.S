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

// JSONV kinds (matching api.h)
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
#define MR_SIZE          784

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

RODATA
mg_suf_base:          .asciz "/beads.base.jsonl"
mg_suf_jlock_pfx:     .asciz "/.br-jsonl-write-"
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
mg_s_del_ev_cmt:      .ascii "Deleted issue: merge deletion"
mg_b36_alpha:         .ascii "0123456789abcdefghijklmnopqrstuvwxyz"

// Resolution labels
TEXT_LIT mg_res_manual,      "manual"
TEXT_LIT mg_res_fdb,         "force-db"
TEXT_LIT mg_res_fj,          "force-jsonl"
TEXT_LIT mg_res_fnewer,      "force-newer"

// Merge note strings
TEXT_LIT mg_note_ambig_pfx,  "Local export base cannot establish external revision ancestry - "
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
    cbz x1, 2f
1:  strb wzr, [x0], #1
    sub x1, x1, #1
    cbnz x1, 1b
2:  ret

// mg_memcpy(x0=dst, x1=src, x2=n) -> x0=dst+n
.p2align 2
mg_memcpy:
    cbz x2, 2f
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

// mg_content_hash(x0=const ISSUE *iss, x1=STR *hex_out): exact br::util::content_hash -> 64-byte hex STR in arena
.p2align 2
mg_content_hash:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]: M_BUF (24)
    // [sp, #72..87]: STR prio_digits
    // [sp, #88..119]: raw sha256 (32)
    mov x19, x0                     // iss
    mov x20, x1                     // hex_out
    add x21, sp, #48
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]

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
    bl SYM(strs_sort)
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

// mg_find_rec(x0=const M_VEC *v of M_REC *, x1=const STR *id) -> x0 = M_REC * or 0
.p2align 2
mg_find_rec:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    ldr x0, [x19, x22, lsl #3]
    mov x1, x21
    bl mg_str_eq_s                  // I_ID is at offset 0 of M_REC!
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  ldr x0, [x19, x22, lsl #3]
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_sort_recs(x0=M_VEC *v of M_REC *): sorts in place by I_ID byte order
.p2align 2
mg_sort_recs:
    stp x29, x30, [sp, #-48]!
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
2:  cbz x22, 4f
    sub x9, x22, #1
    ldr x0, [x19, x9, lsl #3]
    ldr x1, [x19, x22, lsl #3]
    bl mg_str_cmp
    cmp x0, #0
    b.le 4f
    sub x9, x22, #1
    ldr x10, [x19, x9, lsl #3]
    ldr x11, [x19, x22, lsl #3]
    str x11, [x19, x9, lsl #3]
    str x10, [x19, x22, lsl #3]
    mov x22, x9
    b 2b
4:  add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// mg_strvec_has(x0=const M_VEC *v of STR, x1=const STR *key) -> 1 or 0
.p2align 2
mg_strvec_has:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    add x0, x19, x22, lsl #4
    mov x1, x21
    bl mg_str_eq_s
    cbnz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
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
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #MV_P]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    add x0, x19, x22, lsl #5
    mov x1, x21
    bl mg_str_eq_s
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  add x0, x19, x22, lsl #5
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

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
    bl SYM(sha256)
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

// mg_parse_merge_side(x0=const STR *text, x1=M_VEC *out_recs) -> 0 ok, -1 error (conflict markers / invalid utf8 / invalid JSON/Issue)
// Populates out_recs with M_REC* (last wins on duplicate ID, matching HashMap::insert in execute_merge).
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
    // Replace existing entry with same ID or push new
    ldp x9, x10, [x21, #MV_P]
    mov x11, #0
4:  cmp x11, x10
    b.hs 5f
    stp x9, x10, [sp, #64]
    str x11, [sp, #80]
    ldr x0, [x9, x11, lsl #3]
    mov x1, x24
    bl mg_str_eq_s
    ldp x9, x10, [sp, #64]
    ldr x11, [sp, #80]
    cbnz x0, 45f
    add x11, x11, #1
    b 4b
45: str x24, [x9, x11, lsl #3]
    b 1b
5:  mov x0, x21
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
    // [sp, #32..47]: DATE tmp
    mov x19, x1
    mov x20, x2
    ldr x9, [x0, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [x0, #DV_PTR]
    cbz x1, 8f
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
    mov x0, #0
    b 10f
3:  mov x0, #MR_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // M_REC *
    ldr x9, [x19, #DR_ROWID]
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
    cbz x1, 301f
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
    ldr x9, [sp, #(80 + 13 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(80 + 13 * DV_SIZE)
    add x1, x21, #I_CREATED_AT
    add x2, sp, #56
    bl mg_hyd_dv_date
    cbnz x0, 9f
    ldr x9, [sp, #56]
    ldr w10, [sp, #64]
    str x9, [x21, #I_CREATED_SEC]
    str w10, [x21, #I_CREATED_NS]
    add x0, sp, #(80 + 14 * DV_SIZE)
    add x1, x21, #I_CREATED_BY
    bl mg_hyd_dv_str
    // col 15: updated_at (required)
    ldr x9, [sp, #(80 + 15 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(80 + 15 * DV_SIZE)
    add x1, x21, #I_UPDATED_AT
    add x2, sp, #56
    bl mg_hyd_dv_date
    cbnz x0, 9f
    ldr x9, [sp, #56]
    ldr w10, [sp, #64]
    str x9, [x21, #I_UPDATED_SEC]
    str w10, [x21, #I_UPDATED_NS]
    // col 16..27
    add x0, sp, #(80 + 16 * DV_SIZE)
    add x1, x21, #I_CLOSED_AT
    mov x2, #0
    bl mg_hyd_dv_date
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
    bl mg_hyd_dv_date
    cbnz x0, 9f
    add x0, sp, #(80 + 20 * DV_SIZE)
    add x1, x21, #I_DEFER_UNTIL
    mov x2, #0
    bl mg_hyd_dv_date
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
    bl mg_hyd_dv_date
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
    bl mg_hyd_dv_date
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
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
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
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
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

// mg_hydrate_db(x0=M_CTX *mc, x1=DB *db, x2=M_VEC *left_out, x3=M_VEC *eph_out) -> 0 or NOT_MINE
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
    str x22, [x23, #HC_EPH]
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
    ldp x24, x25, [x21, #MV_P]
    mov x26, #0
2:  cmp x26, x25
    b.hs 7f
    ldr x19, [x24, x26, lsl #3]     // rec = left_out[x26]

    // 3a. Labels matching rec->I_ID
    stp xzr, xzr, [sp, #208]
    str xzr, [sp, #224]
    ldp x27, x28, [x23, #(HC_LBLS + MV_P)]
    mov x22, #0
21: cmp x22, x28
    b.hs 22f
    add x0, x27, x22, lsl #5        // MKV_K (issue_id)
    mov x1, x19                     // rec->I_ID
    bl mg_str_eq_s
    cbz x0, 215f
    add x0, sp, #208
    mov x1, #16
    bl mg_vec_push
    add x9, x27, x22, lsl #5
    ldp x10, x11, [x9, #MKV_V]
    stp x10, x11, [x0]
215: add x22, x22, #1
    b 21b
22: ldp x9, x10, [sp, #208]
    cbz x10, 23f
    mov x0, x9
    mov x1, x10
    bl SYM(strs_sort)
    ldp x9, x10, [sp, #208]
    str x9, [x19, #I_LABELS]
    str w10, [x19, #I_NLABELS]

23: // 3b. Dependencies matching rec->I_ID
    stp xzr, xzr, [sp, #208]
    str xzr, [sp, #224]
    ldp x27, x28, [x23, #(HC_DEPS + MV_P)]
    mov x22, #0
24: cmp x22, x28
    b.hs 25f
    mov x9, #DEP_SIZE
    madd x0, x22, x9, x27           // D_ISSUE_ID is at offset 0
    mov x1, x19
    bl mg_str_eq_s
    cbz x0, 245f
    add x0, sp, #208
    mov x1, #DEP_SIZE
    bl mg_vec_push
    mov x9, #DEP_SIZE
    madd x1, x22, x9, x27
    mov x2, #DEP_SIZE
    bl mg_memcpy
245: add x22, x22, #1
    b 24b
25: ldp x9, x10, [sp, #208]
    str x9, [x19, #I_DEPS]
    str w10, [x19, #I_NDEPS]

    // 3c. Comments matching rec->I_ID
    stp xzr, xzr, [sp, #208]
    str xzr, [sp, #224]
    ldp x27, x28, [x23, #(HC_CMTS + MV_P)]
    mov x22, #0
26: cmp x22, x28
    b.hs 27f
    mov x9, #COMMENT_SIZE
    madd x9, x22, x9, x27
    add x0, x9, #C_ISSUE_ID
    mov x1, x19
    bl mg_str_eq_s
    cbz x0, 265f
    add x0, sp, #208
    mov x1, #COMMENT_SIZE
    bl mg_vec_push
    mov x9, #COMMENT_SIZE
    madd x1, x22, x9, x27
    mov x2, #COMMENT_SIZE
    bl mg_memcpy
265: add x22, x22, #1
    b 26b
27: ldp x9, x10, [sp, #208]
    str x9, [x19, #I_COMMENTS]
    str w10, [x19, #I_NCOMMENTS]

    add x26, x26, #1
    b 2b

7:  mov x0, x21
    bl mg_sort_recs
    mov x0, #0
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
    bl SYM(strs_sort)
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
    bl SYM(strs_sort)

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
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR msg
    mov x19, x0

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
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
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
    // Deps: issue_id == rec.id, depends_on_id != rec.id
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
33: add x26, x26, #1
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
    cbz x2, 1f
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
    // 1. autoindex (issue_id, depends_on_id)
    ldr x0, [x19, #MC_PAGER]
    ldr x9, [x19, #MC_DB]
    ldr w1, [x9, #DB_ROOT_IDX_DEPS_AUTO]
    add x2, sp, #(48 + 0 * DV_SIZE)
    add x3, sp, #(48 + 1 * DV_SIZE)
    mov x4, x22
    mov x5, #1
    bl mg_idx2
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
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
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
    bl mg_content_hash

42: ldr x9, [x23, #MR_FLAGS]
    tst x9, #MF_CHANGED
    b.eq 47f

    // Build IMPORT_ROW for rec!
    add x0, sp, #304
    mov x1, #IW_SIZE
    bl mg_vec_push
    mov x24, x0                     // IMPORT_ROW *iw
    // IW_KIND: IW_IN_PLACE if ID existed in MC_ORIG_LEFT, else IW_NEW
    add x0, x19, #MC_ORIG_LEFT
    mov x1, x23
    bl mg_find_rec
    cmp x0, #0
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
    bl SYM(strs_sort)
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
    // Dedup on (issue_id, depends_on_id, type) — wait: SQLite PK is (issue_id, depends_on_id)!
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
    ldr x11, [sp, #808]
    cbnz x0, 44f                    // duplicate (issue_id, depends_on_id) -> skip!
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

48: // 4d. Compute child counters across all final_rows + eph_ids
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

    // 4o. Commit files: history_keep -> file_put(issues.jsonl) -> file_put(beads.base.jsonl) -> stat metadata -> pager_commit!
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 71f
    add x0, x19, #MC_SETUP
    add x1, x19, #MC_JSONL_RAW
    add x2, x19, #MC_NOW
    bl SYM(history_keep)
    tbnz x0, #63, .Lmac_io
71: ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmac_io
    ldr x0, [x19, #MC_BASE_PATH]
    ldr x1, [x19, #MC_FINAL_JSONL]
    ldr x2, [x19, #(MC_FINAL_JSONL + 8)]
    bl SYM(file_put)
    tbnz x0, #63, .Lmac_io

    // Stat final issues.jsonl and upsert jsonl_mtime, jsonl_size, jsonl_fast_witness
    ldr x0, [x19, #(MC_SETUP + SU_JSONL)]
    add x1, sp, #736
    add x2, sp, #752
    add x3, sp, #768
    add x4, sp, #784
    bl mg_stat_jsonl_meta
    cbnz x0, 72f
    ADDR x9, mg_mk_mtime
    mov x10, #mg_mk_mtime_len
    str x9, [sp, #800]
    str x10, [sp, #(800 + 8)]
    add x0, sp, #208
    add x1, sp, #800
    add x2, sp, #752
    bl SYM(change_metadata)
    ADDR x9, mg_mk_size
    mov x10, #mg_mk_size_len
    str x9, [sp, #800]
    str x10, [sp, #(800 + 8)]
    add x0, sp, #208
    add x1, sp, #800
    add x2, sp, #768
    bl SYM(change_metadata)
    ADDR x9, mg_mk_fast
    mov x10, #mg_mk_fast_len
    str x9, [sp, #800]
    str x10, [sp, #(800 + 8)]
    add x0, sp, #208
    add x1, sp, #800
    add x2, sp, #784
    bl SYM(change_metadata)

72: ldr x0, [x19, #MC_PAGER]
    add x1, x19, #MC_SETUP
    add x2, x19, #MC_HOLD
    bl SYM(pager_commit)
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
    cbnz x0, .Lmm_nm
    bl SYM(setup_db_place)
    cbnz x0, .Lmm_nm
    bl SYM(setup_no_db)
    cbz x0, 21f
    mov x9, #1
    str x9, [x19, #MC_NO_DB]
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
    cbz x10, .Lmm_nm
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #(MC_SETUP + SU_DB)]
    mov x1, x20
    bl SYM(db_open)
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
    mov x1, #(HOLD_ALL_WRITE | HOLD_SYNC)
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
    mov x1, #(HOLD_ALL_WRITE | HOLD_SYNC)
    mov x10, #(HOLD_NO_DB | HOLD_SYNC)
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
    bl SYM(newdb_empty)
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
    cbnz x0, .Lmm_nm
    b 45f

4:  // --no-db: hydrate MC_LEFT from issues.jsonl (normalized as SQLite import, skipping wisps)
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 45f
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_LEFT
    bl mg_parse_merge_side
    cbz x0, 41f
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmm_ret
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
    add x0, x19, #MC_BASE_RAW
    add x1, x19, #MC_BASE
    bl mg_parse_merge_side
    cbz x0, 55f
    // Build absolute path to beads.base.jsonl for error_jsonl conflict markers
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
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmm_ret

55: // 11. Parse issues.jsonl (if exists) -> MC_RIGHT
    ldr x9, [x19, #MC_HAS_JSONL]
    cbz x9, 6f
    add x0, x19, #MC_JSONL_RAW
    add x1, x19, #MC_RIGHT
    bl mg_parse_merge_side
    cbz x0, 6f
    add x0, x19, #MC_SETUP
    add x1, sp, #64
    bl SYM(jsonl_full_path)
    cbnz x0, .Lmm_nm
    add x0, x19, #MC_JSONL_RAW
    add x1, sp, #64
    mov x2, #0
    bl SYM(error_jsonl)
    b .Lmm_ret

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
    ADDR x0, mg_err_miss_base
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
    // reconcile, reconcile-additive, witness, migrate: next steps
    mov x0, #NOT_MINE
    b .Lcst_ret

.Lcst_merge:
    mov x0, x19
    bl mg_run_merge

.Lcst_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_sync_three)

NOTE_STACK
