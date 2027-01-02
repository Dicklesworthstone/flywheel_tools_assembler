// cmd_update.S (arm64): `br update` (SPEC.md S4.7, S14, S31, S46, S81, S89; Update.antt; fta-yhv).
// Uses write.S (write_one, write_actor, write_layer_actor, write_is_blank, write_date_str),
// ids.S (id_resolve, id_emit_error, id_is_wisp), errors.S, tables.S, export.S, file.S, commit.S,
// dates.S, jsonv.S, line.S, setup.S, store.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "inplace.h"
#include "db.h"
#include "page.h"
#include "hold.h"

#define U_MOST_TEXT 10485760

// CHANGE struct offsets (matching api.h & write.S)
#define CH_PAGER 0
#define CH_DB    8
#define CH_SETUP 16
#define CH_ACTOR 24
#define CH_NOW   40
#define CH_WISH  56      // WISH *
#define WH_IN      0     // STR *, u64
#define WH_OUT     16    // STR *, u64
#define WH_SET     32    // STR *, u64
#define WH_SETS    48    // u64
#define WH_TITLE   56    // u64
#define WH_WRITTEN 64    // u64
#define WH_COMMENT 72    // STR
#define WH_STATUS  88    // u64
#define WH_SIZE    96
#define CH_SIZE  64

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0      // SET * (re-read under locks)
#define WC_CHANGE       8      // CHANGE (64 bytes)
#define WC_IS_NO_DB     72     // u64
#define WC_HAS_WISP     80     // u64
#define WC_CHANGED      88     // const ISSUE **
#define WC_NCHANGED     96     // u64
#define WC_TOUCHED      104    // STR (16 bytes)
#define WC_NO_FLUSH     120    // u64

// ID_RES struct offsets (matching ids.S)
#define IDR_ID       0
#define IDR_INDEX    16
#define IDR_MATCHES  24
#define IDR_NMATCHES 32
#define IDR_FLAGS    40
#define IDR_SIZE     48

// JSONV kinds & JSONV_ERR offsets (matching jsonv.S & api.h)
#define JV_STR       5
#define JV_ARRAY     6
#define JERR_MSG_P   0
#define JERR_MSG_N   8
#define JERR_LINE    16
#define JERR_COL     24
#define JERR_SIZE    32

// DATE_ERR_* codes (matching dates.S & api.h)
#define DATE_OK          0
#define DATE_ERR_FORMAT  1
#define DATE_ERR_UNIT    2
#define DATE_ERR_RANGE   3
#define DATE_ERR_DST     4
#define DATE_ERR_YEAR    5
#define DATE_ERR_NO_ZONE 6

// Presence bit flags in UC_HAS (u64; bits 0..31 fit in 32-bit, bits 32..38 use 1ULL or UB_*)
#define UH_TITLE            (1 << 0)
#define UH_DESC             (1 << 1)
#define UH_DESIGN           (1 << 2)
#define UH_AC               (1 << 3)
#define UH_PREREQ           (1 << 4)
#define UH_NOTES            (1 << 5)
#define UH_STATUS           (1 << 6)
#define UH_PRIORITY         (1 << 7)
#define UH_TYPE             (1 << 8)
#define UH_ASSIGNEE         (1 << 9)
#define UH_OWNER            (1 << 10)
#define UH_CLAIM            (1 << 11)
#define UH_FORCE            (1 << 12)
#define UH_DUE              (1 << 13)
#define UH_DEFER            (1 << 14)
#define UH_ESTIMATE         (1 << 15)
#define UH_PARENT           (1 << 16)
#define UH_EXT_REF          (1 << 17)
#define UH_SOURCE_REPO      (1 << 18)
#define UH_SOURCE_REPO_PATH (1 << 19)
#define UH_AGENT_CTX        (1 << 20)
#define UH_AGENT_CTX_FILE   (1 << 21)
#define UH_SESSION          (1 << 22)
#define UH_IF_UNCHANGED     (1 << 23)
#define UH_TRANS_CMT        (1 << 24)
#define UH_SET_LABELS       (1 << 25)
#define UH_NO_DB            (1 << 26)
#define UH_NO_FLUSH         (1 << 27)
#define UH_IS_JSON          (1 << 28)
#define UH_IS_QUIET         (1 << 29)
#define UH_HAS_LABELS       (1 << 30)
#define UH_IS_START         (1 << 31)

// Bit positions for tbnz/tbz (0..38)
#define UB_TITLE            0
#define UB_DESC             1
#define UB_DESIGN           2
#define UB_AC               3
#define UB_PREREQ           4
#define UB_NOTES            5
#define UB_STATUS           6
#define UB_PRIORITY         7
#define UB_TYPE             8
#define UB_ASSIGNEE         9
#define UB_OWNER            10
#define UB_CLAIM            11
#define UB_FORCE            12
#define UB_DUE              13
#define UB_DEFER            14
#define UB_ESTIMATE         15
#define UB_PARENT           16
#define UB_EXT_REF          17
#define UB_SOURCE_REPO      18
#define UB_SOURCE_REPO_PATH 19
#define UB_AGENT_CTX        20
#define UB_AGENT_CTX_FILE   21
#define UB_SESSION          22
#define UB_IF_UNCHANGED     23
#define UB_TRANS_CMT        24
#define UB_SET_LABELS       25
#define UB_NO_DB            26
#define UB_NO_FLUSH         27
#define UB_IS_JSON          28
#define UB_IS_QUIET         29
#define UB_HAS_LABELS       30
#define UB_IS_START         31
#define UB_APPEND_NOTES     32
#define UB_HAS_TICKS        33
#define UB_DUE_CLEAR        34
#define UB_DEFER_CLEAR      35
#define UB_PARENT_CLEAR     36
#define UB_AGENT_CTX_CLEAR  37
#define UB_OOR_DT           38

// Mask of direct field texts (title, desc, design, ac, prereq, notes, type, assignee, owner, due, defer, est, ext_ref, repo, repo_path, agent_ctx)
// Bits 0..5, 8..10, 13..15, 17..20 -> 0x001EE73F
#define U_FIELD_TEXTS_LO    0xE73F
#define U_FIELD_TEXTS_HI    0x001E

// U_CTX struct (all fields < 504 bytes so ldp/stp immediate offsets always fit)
#define UC_HAS              0       // u64 bitmask (UH_*)
#define UC_PRIO_VAL         8       // u64 (0..4)
#define UC_EST_VAL          16      // i64
#define UC_ACTOR            24      // STR (16)
#define UC_STATUS_NORM      40      // STR (16)
#define UC_TYPE_NORM        56      // STR (16)
#define UC_RAW_IDS          72      // STR *
#define UC_NRAW_IDS         80      // u64
#define UC_TARGETS          88      // U_TGT *
#define UC_NTARGETS         96      // u64
#define UC_LABELS_IN        104     // STR *
#define UC_NLABELS_IN       112     // u64
#define UC_LABELS_OUT       120     // STR *
#define UC_NLABELS_OUT      128     // u64
#define UC_LABELS_SET       136     // STR * (trimmed non-empty)
#define UC_NLABELS_SET      144     // u64
#define UC_NOW              152     // DATE (16)
#define UC_NOW_STR          168     // STR (16)
#define UC_NCHANGED         184     // u64
#define UC_IS_BULK_LBL      192     // u64
#define UC_IS_ASKED         200     // u64
#define UC_PRE_ERR_KIND     208     // u64 (0=none, 1=validation, 2=validation_hint)
#define UC_PRE_ERR_FIELD    216     // const char *
#define UC_PRE_ERR_MSG      224     // STR (16)
#define UC_PRE_ERR_HINT     240     // STR (16)
#define UC_SET              256     // SET * (active under-lock or pre-lock set)
#define UC_WAITS            264     // WAIT * (if SU_ASKS_WAITS)
#define UC_NWAITS           272     // u64
#define UC_HAS_WAITS        280     // u64 (1 if UC_WAITS valid)
#define UC_OLD_JSONL        288     // STR (16)
#define UC_NEW_JSONL        304     // STR (16)
#define UC_VALS             320     // U_VALS *
#define UC_ONE_ISSUE        328     // ISSUE * (for write_one path)
#define UC_HALF             344     // u64: the error comes behind what `br` has stored by then, and the plan is that part
#define UC_EXT              336     // U_EXT * (Stage 3 extended option state)
#define UC_ELSEWHERE        352     // u64: its ids lead to another tracker. What `br` looks at before that comes first
#define UC_SIZE             368

// U_EXT struct (448 bytes, all offsets < 504)
#define UE_APPEND_LIST      0       // STR *
#define UE_NAPPEND          8       // u64
#define UE_APPEND_BLK       16      // STR (16)
#define UE_CHECK_LIST       32      // STR *
#define UE_NCHECK           40      // u64
#define UE_UNCHECK_LIST     48      // STR *
#define UE_NUNCHECK         56      // u64
#define UE_ADD_AC_LIST      64      // STR *
#define UE_NADD_AC          72      // u64
#define UE_DUE_RAW          80      // STR (16)
#define UE_DUE_DT           96      // DATE (16)
#define UE_DUE_STR          112     // STR (16)
#define UE_DEFER_RAW        128     // STR (16)
#define UE_DEFER_DT         144     // DATE (16)
#define UE_DEFER_STR        160     // STR (16)
#define UE_EST_RAW          176     // STR (16)
#define UE_PARENT_RAW       192     // STR (16)
#define UE_PARENT_ID        208     // STR (16)
#define UE_PARENT_IDX       224     // u64
#define UE_EXT_REF          232     // STR (16)
#define UE_AGENT_RAW        248     // STR (16)
#define UE_AGENT_CANON      264     // STR (16)
#define UE_AGENT_ERR        280     // STR (16)
#define UE_AGENT_HAS_ERR    296     // u64
#define UE_IF_UNC_RAW       304     // STR (16)
#define UE_IF_UNC_DT        320     // DATE (16)
#define UE_IF_UNC_STR       336     // STR (16)
#define UE_TCMT_RAW         352     // STR (16)
#define UE_TCMT_TRIM        368     // STR (16)
#define UE_OOR_DT           384     // STR (16)
#define UE_WHOLE_NOW_STR    400     // STR (16)
#define UE_MAX_CMT_ID       416     // u64
#define UE_NEXT_CMT_ID      424     // u64
#define UE_POLICY           448     // POLICY *
#define UE_DB               456     // DB * (in u_exec_txn DB mode)
#define UE_CAP_WARNS        464     // POLICY_CAP_WARN *
#define UE_NCAP_WARNS       472     // u64
#define UE_SIZE             480

// Policy struct offsets (matching policy.S & api.h)
#define PMC_ID              0
#define PMC_FROM            16
#define PMC_TO              32
#define PMC_TYPE            48
#define PMC_ACCEPT          64
#define PMC_PREREQ          80
#define PMC_DESC            96
#define PMC_DESIGN          112
#define PMC_NOTES           128
#define PMC_LABELS          144
#define PMC_NLABELS         152
#define PMC_PRIORITY        160
#define PMC_COMMENT         168
#define PMC_HAS_CMT         184
#define PMC_SIZE            192

#define PCI_HAS_ACTING      56
#define PCI_SIZE            88

#define PCM_ID              0
#define PCM_FROM            16
#define PCM_TO              32
#define PCM_TYPE            48
#define PCM_CUR_ASGN        64
#define PCM_PRO_ASGN        80
#define PCM_SIZE            96

#define PCC_SET             0
#define PCC_MOVES           8
#define PCC_NMOVES          16
#define PCC_OCC             24
#define PCC_NOCC            32
#define PCC_EXEMPTS         40
#define PCC_NEXEMPTS        48
#define PCC_ACTOR           56
#define PCC_HARNESS         72
#define PCC_SESSION         88
#define PCC_NOW_SEC         104
#define PCC_SIZE            112

#define PCW_WARN_TEXT       192
#define PCW_WARN_JSON       208
#define PCW_SIZE            224

#define PMF_CHECK_GRAPH         1
#define PMF_HAS_DB_GATE_HISTORY 2
#define PMF_CHECK_SAME_COMMENT  4

// U_VALS struct (allocated in arena, 576 bytes; LINE at 368, SETUP at 400)
#define UV_TITLE            0       // STR
#define UV_DESC             16      // STR
#define UV_DESIGN           32      // STR
#define UV_AC               48      // STR
#define UV_PREREQ           64      // STR
#define UV_NOTES            80      // STR
#define UV_STATUS           96      // STR (raw)
#define UV_PRIO             112     // STR (raw)
#define UV_TYPE             128     // STR (raw)
#define UV_ASSIGNEE         144     // STR
#define UV_OWNER            160     // STR
#define UV_SOURCE_REPO      176     // STR
#define UV_SOURCE_REPO_PATH 192     // STR
#define UV_DESC_FILE        208     // STR (raw path)
#define UV_LABELS_SET_RAW   224     // STR (comma-joined raw --set-labels)
#define UV_LINE             368     // LINE (32)
#define UV_SETUP            400     // SETUP (128)
#define UV_SIZE             544

// Per-target struct U_TGT (272 bytes, all offsets < 504)
#define UT_ID               0       // STR (16)
#define UT_SET_IDX          16      // u64
#define UT_IS_WRITTEN       24      // u64
#define UT_IS_RELABEL       32      // u64
#define UT_HAS_SET          40      // u64
#define UT_LBL_AFTER        48      // STR * (sorted unique labels after)
#define UT_NLBL_AFTER       56      // u64
#define UT_LBL_NEW          64      // STR * (human +NEW)
#define UT_NLBL_NEW         72      // u64
#define UT_LBL_GONE         80      // STR * (human -GONE)
#define UT_NLBL_GONE        88      // u64
#define UT_BEFORE           96      // ISSUE *
#define UT_AFTER            104     // ISSUE *
#define UT_DUP_OF           112     // i64 (-1 if first occurrence, else index of earlier target with same ID)
#define UT_NOTES_APPLIED    120     // u64 (1 if --append-notes appended)
#define UT_OLD_NOTES        128     // STR (16)
#define UT_NEW_NOTES        144     // STR (16)
#define UT_ACC_CHANGED      160     // u64 (1 if checklist edited text)
#define UT_OLD_AC           168     // STR (16)
#define UT_NEW_AC           184     // STR (16)
#define UT_CHK_NUMS         200     // u64 * (unique sorted 1-based checked)
#define UT_NCHK_NUMS        208     // u64
#define UT_UNCHK_NUMS       216     // u64 * (unique sorted 1-based unchecked)
#define UT_NUNCHK_NUMS      224     // u64
#define UT_OLD_NTASKS       232     // u64 (task count before edits)
#define UT_PAR_CHANGED      240     // u64 (1 if --parent changed parent-child link)
#define UT_IS_ATOMIC        248     // u64 (1 if entered atomic_ids)
#define UT_NEW_CMT_ID       256     // u64 (transition comment id)
#define UT_SIZE             272

// Parsed markdown checklist task U_TASK (24 bytes)
#define UTK_TEXT            0       // STR (16)
#define UTK_DONE            16      // u64 (0 or 1)
#define UTK_SIZE            24

// Checklist selector U_ASEL (24 bytes)
#define UAS_KIND            0       // u64 (0 = 1-based index, 1 = text)
#define UAS_VAL             8       // u64 index or ptr
#define UAS_LEN             16      // u64 len (for text)
#define UAS_SIZE            24

// File stat constants
#define U_S_IFMT            0170000
#define U_S_IFDIR           0040000
#define U_S_IFREG           0100000

RODATA
u_env_rust_log:     .asciz "RUST_LOG="
u_env_tmpdir:       .asciz "TMPDIR="
u_env_user:         .asciz "USER="
u_env_agent_name:   .asciz "BR_AGENT_NAME="
u_env_harness:      .asciz "BR_HARNESS="
u_env_model:        .asciz "BR_MODEL="
u_env_session:      .asciz "BR_SESSION="
u_suf_policy:       .ascii SEP_S "policy.yaml\0"
u_sqlite_magic:     .ascii "SQLite format 3\0"
u_sync_pend1:       .ascii "sync_merge_pending_v1"
u_sync_pend2:       .ascii "sync_merge_pending_v2"
u_lit_nflush:       .ascii "needs_flush"
u_lit_true:         .ascii "true"
u_lit_closed:       .ascii "closed"
u_lit_tombstone:    .ascii "tombstone"
u_lit_deferred:     .ascii "deferred"
u_lit_inprogress:   .ascii "inprogress"
u_lit_in_progress:  .ascii "in_progress"
u_lit_child_open:   .ascii "child-open"
u_lit_par_blocked:  .ascii "parent-blocked"
u_lit_dot:          .ascii "."
u_lit_unknown:      .ascii "unknown"
u_pfx_db_dash:      .ascii "beads.db-"
u_pfx_openers:      .ascii ".br-db-openers-"
u_suf_wal:          .asciz "-wal"
u_suf_shm:          .asciz "-shm"
u_suf_journal:      .asciz "-journal"
u_suf_cert:         .asciz "-wal-cert"
u_suf_chead:        .asciz "-wal-cert-head"
u_suf_ns_gate:      .asciz "-fsqlite-ns-gate"
u_suf_ns_use:       .asciz "-fsqlite-ns-use"
u_suf_mig:          .asciz ".fsqlite-migration-state"
u_cert_magic:       .ascii "FSQLCERT\004\000"

// Error field names (C strings)
u_f_status:         .asciz "status"
u_f_ids:            .asciz "ids"
u_f_issue:          .asciz "issue"
u_f_issue_ids:      .asciz "issue_ids"
u_f_session:        .asciz "session"
u_f_desc_file:      .asciz "description_file"
u_f_update:         .asciz "update"
u_f_label:          .asciz "label"
u_f_labels:         .asciz "labels"
u_f_claim:          .asciz "claim"
u_f_title:          .asciz "title"
u_f_description:    .asciz "description"
u_f_design:         .asciz "design"
u_f_ac:             .asciz "acceptance_criteria"
u_f_prereq:         .asciz "prerequisites"
u_f_notes:          .asciz "notes"
u_f_issue_type:     .asciz "issue_type"
u_f_assignee:       .asciz "assignee"
u_f_owner:          .asciz "owner"
u_f_updated_at:     .asciz "updated_at"
u_f_date:           .asciz "date"
u_f_if_unchanged:   .asciz "if-unchanged"
u_f_append_notes:   .asciz "append-notes"
u_f_check_ac:       .asciz "check-acceptance"
u_f_uncheck_ac:     .asciz "uncheck-acceptance"
u_f_acceptance:     .asciz "acceptance"
u_f_ext_ref:        .asciz "external_ref"
u_f_est_mins:       .asciz "estimated_minutes"
u_f_agent_ctx:      .asciz "agent_context"
u_f_depends_on_id:  .asciz "depends_on_id"
u_f_content:        .asciz "content"
u_f_author:         .asciz "author"
u_lit_parent_child: .ascii "parent-child"
u_ec_val_failed:    .asciz "VALIDATION_FAILED"
u_k_field:          .asciz "field"
u_k_message:        .asciz "message"
u_k_errors:         .asciz "errors"

// Exact error messages matching br 0.7.6 (shell/src/lib.rt & changing.rt)
TEXT_LIT u_e_closed,        "refusing to close via `br update --status closed`: terminal-state transitions must go through `br close` so close-policy (close-reason / AC / attribution) is enforced. Use `br close <id> --reason \"...\"` instead, or `br close <id> --bypass-policy --bypass-reason \"...\"` to opt out explicitly. See https://github.com/Dicklesworthstone/beads_rust/issues/301."
TEXT_LIT u_e_tombstone_st,  "refusing to tombstone via `br update --status tombstone`: use `br delete <id>` instead so dependency rewiring and tombstone metadata are applied correctly."
TEXT_LIT u_e_session,       "--session can only be used when closing with --status closed"
TEXT_LIT u_e_no_ids,        "no issue IDs provided and no last-touched issue"
TEXT_LIT u_e_noid_json1,    "refusing id-less `br update` in --json/robot mode: automation must name its target; pass the issue id explicitly (the last-touched issue is "
TEXT_LIT u_e_noid_json2,    ")"
TEXT_LIT u_e_noid_act1,     "refusing id-less `br update`: the last-touched issue "
TEXT_LIT u_e_noid_act2,     " was touched by actor '"
TEXT_LIT u_e_noid_act3,     "', not by you ('"
TEXT_LIT u_e_noid_act4,     "'); pass the issue id explicitly"
TEXT_LIT u_e_df_stdin_utf8, "failed to read description from stdin: stream did not contain valid UTF-8"
TEXT_LIT u_e_df_stdin_io,   "failed to read description from stdin: "
TEXT_LIT u_e_df_file1,      "failed to read description file '"
TEXT_LIT u_e_df_file2,      "': "
TEXT_LIT u_e_df_file_utf8,  "': stream did not contain valid UTF-8"
TEXT_LIT u_e_tomb_upd,      "cannot update tombstone issue: "
TEXT_LIT u_e_dup_batch,     "duplicate issue ID in atomic update batch: "
TEXT_LIT u_e_lbl_empty,     "cannot be empty"
TEXT_LIT u_e_lbl_50,        "exceeds 50 characters"
TEXT_LIT u_e_lbl_chars,     "invalid characters (only alphanumeric, hyphen, underscore, colon allowed)"
TEXT_LIT u_e_lbl_64,        "exceeds 64 labels"
TEXT_LIT u_e_claim_tomb,    "cannot claim tombstone issue "
TEXT_LIT u_e_claim_closed1, "cannot claim closed issue "
TEXT_LIT u_e_claim_closed2, ": `--claim` starts work on an open issue and never reopens one, so its close_reason and closed_at are left intact. Reopen it first with `br reopen "
TEXT_LIT u_e_claim_closed3, "`, then claim it"
TEXT_LIT u_e_claim_def1,    "cannot claim deferred issue "
TEXT_LIT u_e_claim_def2,    ": `--claim` does not cancel deferral. Run `br undefer "
TEXT_LIT u_e_claim_def3,    "` first, then claim it"
TEXT_LIT u_e_claim_blk,     "cannot claim blocked issue: "
TEXT_LIT u_s_colon,         ":"
TEXT_LIT u_e_claim_asgn1,   "issue "
TEXT_LIT u_e_claim_asgn2,   " already assigned to "
TEXT_LIT u_e_shrink1,       ": refusing to overwrite non-empty '"
TEXT_LIT u_e_shrink_e1,     "' ("
TEXT_LIT u_e_shrink_e2,     " chars) with an empty value without --force"
TEXT_LIT u_e_shrink_d2,     " chars) with different content ("
TEXT_LIT u_e_shrink_d3,     " chars, "
TEXT_LIT u_e_shrink_d4,     "% of the current length) without --force"
TEXT_LIT u_e_shrink_hint,   "These fields accumulate context: a write that clears the field or keeps less than half its length needs --force; run `br show <id>` first to read what is there, or use --append-notes / --add-acceptance to extend instead of replace."
TEXT_LIT u_e_v_empty,       "cannot be empty"
TEXT_LIT u_e_v_500,         "exceeds 500 characters"
TEXT_LIT u_e_v_nul,         "cannot contain NUL bytes"
TEXT_LIT u_e_v_st50,        "custom status exceeds 50 characters"
TEXT_LIT u_e_v_tp50,        "custom issue type exceeds 50 characters"
TEXT_LIT u_e_v_200,         "exceeds 200 characters"
TEXT_LIT u_e_v_upd_before,  "cannot be before created_at"
TEXT_LIT u_e_ve_open,       "Validation errors: ["
TEXT_LIT u_e_ve_sep,        ", "
TEXT_LIT u_e_ve_item1,      "ValidationError { field: "
TEXT_LIT u_e_ve_item2,      ", message: "
TEXT_LIT u_e_ve_item3,      " }"
TEXT_LIT u_e_ve_close,      "]"
TEXT_LIT u_e_comma_sp,      ", "

// Stage 3 error messages (exact br 0.7.6 texts)
TEXT_LIT u_e_ifu_raw1,      "--if-unchanged applies to one issue, but "
TEXT_LIT u_e_ifu_raw2,      " were given"
TEXT_LIT u_e_ifu_res1,      "--if-unchanged applies to one issue, but the given input resolved to "
TEXT_LIT u_e_ifu_res2,      ": "
TEXT_LIT u_e_ifu_hint,      "Run one `br update --if-unchanged` per issue, each with that issue's own updated_at."
TEXT_LIT u_e_ifu_empty,     "--if-unchanged needs the updated_at you read; it was empty"
TEXT_LIT u_e_ifu_ehint,     "Take it from `br show <id> --json` (the `updated_at` field)."
TEXT_LIT u_e_ifu_bad1,      "--if-unchanged value "
TEXT_LIT u_e_ifu_bad2,      " is not an RFC 3339 timestamp: "
TEXT_LIT u_e_ifu_bhint,     "Pass the `updated_at` from `br show <id> --json` verbatim, e.g. 2026-09-17T02:22:26.950413390Z."
TEXT_LIT u_e_ch_prem,       "premature end of input"
TEXT_LIT u_e_ch_inv,        "input contains invalid characters"
TEXT_LIT u_e_ch_oor,        "input is out of range"
TEXT_LIT u_e_ch_trail,      "trailing input"
TEXT_LIT u_e_app_empty,     "text to append must not be empty"
TEXT_LIT u_e_ext_multi1,    "cannot set external_ref '"
TEXT_LIT u_e_ext_multi2,    "' on multiple issues in a single update"
TEXT_LIT u_e_ext_dup1,      "External reference '"
TEXT_LIT u_e_ext_dup2,      "' already exists on issue "
TEXT_LIT u_e_ext_ws,        "cannot contain whitespace"
TEXT_LIT u_e_est_neg,       "cannot be negative"
TEXT_LIT u_e_est_max,       "exceeds maximum (525960 minutes / ~1 year)"
TEXT_LIT u_e_par_cyc1,      "Setting parent of "
TEXT_LIT u_e_par_cyc2,      " to "
TEXT_LIT u_e_par_cyc3,      " would create a cycle"
TEXT_LIT u_e_par_tomb,      "cannot depend on tombstone issue: "
TEXT_LIT u_e_tc_nost,       ": transition comments and workflow-policy bypasses require a real status transition"
TEXT_LIT u_e_tc_same,       ": transition comments and workflow-policy bypasses cannot be attached to a same-status update"
TEXT_LIT u_e_db_full,       "database is full"
TEXT_LIT u_e_unparse_dt,    "unparseable datetime: "
TEXT_LIT u_e_ac_sel_empty,  "acceptance item selector must not be empty"
TEXT_LIT u_e_ac_sel_zero,   "acceptance item numbers are 1-based; 0 is not an item"
TEXT_LIT u_e_ac_sel_oor1,   "acceptance item number '"
TEXT_LIT u_e_ac_sel_oor2,   "' is out of range"
TEXT_LIT u_e_ac_no_items,   ": acceptance_criteria has no checklist items to tick; append items first (--add-acceptance / add_acceptance) or set the whole field (--acceptance-criteria)"
TEXT_LIT u_e_ac_no_idx1,    "acceptance item "
TEXT_LIT u_e_ac_no_idx2,    " does not exist ("
TEXT_LIT u_e_ac_no_idx3s,   " item present)"
TEXT_LIT u_e_ac_no_idx3p,   " items present)"
TEXT_LIT u_e_ac_nomat1,     "no acceptance item matches \""
TEXT_LIT u_e_ac_nomat2,     "\"; items are:\n"
TEXT_LIT u_e_ac_amb1,       "\""
TEXT_LIT u_e_ac_amb2,       "\" matches "
TEXT_LIT u_e_ac_amb3,       " acceptance items; use the item number instead:\n"
TEXT_LIT u_e_ac_both1,      ": acceptance item "
TEXT_LIT u_e_ac_both2,      " is requested both checked and unchecked"
TEXT_LIT u_e_ac_fence,      ": acceptance_criteria ends inside an unclosed code fence, so an appended item would not be a checklist item; close the fence first"
TEXT_LIT u_e_ac_add_empty,  ": acceptance criterion text must not be empty"
TEXT_LIT u_e_ac_add_nl,     ": acceptance criterion text must be a single line; pass --add-acceptance once per item"
TEXT_LIT u_e_actx_in1,      "agent-context: inline argument is not valid JSON: "
TEXT_LIT u_e_actx_in2,      " (hint: use `--agent-context @path/to/instructions.yaml` for a file, or pass an empty string to clear)"
TEXT_LIT u_e_actx_f1,       "agent-context: cannot read "
TEXT_LIT u_e_actx_f2,       ": "
TEXT_LIT u_e_actx_fj1,      "agent-context: JSON parse failed for "
TEXT_LIT u_e_actx_fy1,      "agent-context: YAML parse failed for "
TEXT_LIT u_e_actx_fy2,      "agent-context: YAML to JSON conversion failed for "
TEXT_LIT u_e_actx_atline,   " at line "
TEXT_LIT u_e_actx_col,      " column "
TEXT_LIT u_e_actx_utf8,     "stream did not contain valid UTF-8"

// Stage 3 JSON & human output literals
TEXT_LIT u_j_ac_open,       ",\"acceptance_criteria\":{\"items\":["
TEXT_LIT u_j_ac_idx,        "{\"index\":"
TEXT_LIT u_j_ac_text,       ",\"text\":"
TEXT_LIT u_j_ac_chkt,       ",\"checked\":true}"
TEXT_LIT u_j_ac_chkf,       ",\"checked\":false}"
TEXT_LIT u_j_ac_ccnt,       "],\"checked_count\":"
TEXT_LIT u_j_ac_tot,        ",\"total\":"
TEXT_LIT u_j_ac_rem,        ",\"remaining\":"
TEXT_LIT u_j_ac_chkd,       ",\"checked\":["
TEXT_LIT u_j_ac_unchkd,     "],\"unchecked\":["
TEXT_LIT u_j_ac_added,      "],\"added\":["
TEXT_LIT u_j_ac_end,        "]}"
TEXT_LIT u_j_nt_open,       ",\"notes\":{\"appended\":"
TEXT_LIT u_j_nt_appt,       ",\"applied\":true,\"chars_before\":"
TEXT_LIT u_j_nt_appf,       ",\"applied\":false,\"chars_before\":"
TEXT_LIT u_j_nt_after,      ",\"chars_after\":"
TEXT_LIT u_j_wrap_open,     "{\"updated\":"
TEXT_LIT u_j_wrap_mid,      ",\"warnings\":["
TEXT_LIT u_j_wrap_end,      "]}\n"
u_s_table:                  .ascii "table"
u_s_ghist:                  .ascii "gate_result_history"
u_s_cap_ex:                 .ascii "capacity_exemptions"
u_s_task:                   .ascii "task"
TEXT_LIT u_j_nt_text,       ",\"text\":"
TEXT_LIT u_t_ac_hdr1,       " acceptance criteria ("
TEXT_LIT u_t_ac_hdr_s,      " item)\n"
TEXT_LIT u_t_ac_hdr_p,      " items)\n"
TEXT_LIT u_t_ac_bx,         "  [x] "
TEXT_LIT u_t_ac_bs,         "  [ ] "
TEXT_LIT u_t_ac_sp1,        " "
TEXT_LIT u_t_ac_dot,        " \xc2\xb7 "
TEXT_LIT u_t_ac_gchk,       "checked "
TEXT_LIT u_t_ac_gunchk,     "unchecked "
TEXT_LIT u_t_ac_gadd,       "added "
TEXT_LIT u_t_ac_lp,         " ("
TEXT_LIT u_t_ac_rp,         ")"
TEXT_LIT u_t_ac_of,         " of "
TEXT_LIT u_t_ac_comp,       " complete"
TEXT_LIT u_t_ac_rem,        " remaining\n"
TEXT_LIT u_t_nt_app1,       "  notes: appended "
TEXT_LIT u_t_nt_app2,       " chars (now "
TEXT_LIT u_t_nt_alr,        "  notes: already ends with the requested text; nothing appended ("
TEXT_LIT u_t_nt_ln1,        " line, "
TEXT_LIT u_t_nt_lnp,        " lines, "
TEXT_LIT u_t_nt_ch,         " chars)\n"
TEXT_LIT u_t_box_sp,        " [ ] "
TEXT_LIT u_t_crlf,          "\r\n"

// Overwrite advisory warning literals
TEXT_LIT u_w_pfx,           "Warning: "
TEXT_LIT u_w_mid1,          ": replacing '"
TEXT_LIT u_w_mid2,          "' ("
TEXT_LIT u_w_mid3,          " chars) with different content ("
TEXT_LIT u_w_mid4,          " chars) that keeps "
TEXT_LIT u_w_mid5,          " of "
TEXT_LIT u_w_mid6,          " words; run `br show "
TEXT_LIT u_w_mid7,          "` if that was not intended\n"

// Output formatting literals
TEXT_LIT u_j_lbr,           "["
TEXT_LIT u_j_rbr_nl,        "]\n"
TEXT_LIT u_j_comma,         ","
TEXT_LIT u_j_id,            "{\"id\":"
TEXT_LIT u_j_title,         ",\"title\":"
TEXT_LIT u_j_status,        ",\"status\":"
TEXT_LIT u_j_prio,          ",\"priority\":"
TEXT_LIT u_j_asgn,          ",\"assignee\":"
TEXT_LIT u_j_owner,         ",\"owner\":"
TEXT_LIT u_j_upd,           ",\"updated_at\":"
TEXT_LIT u_j_null,          "null"
TEXT_LIT u_j_rcu,           "}"
TEXT_LIT u_t_noup,          "No updates specified for "
TEXT_LIT u_t_updated,       "Updated "
TEXT_LIT u_t_colsp,         ": "
TEXT_LIT u_t_nl,            "\n"
TEXT_LIT u_t_arrow,         " \xe2\x86\x92 "
TEXT_LIT u_t_none,          "(none)"
TEXT_LIT u_t_sp2,           "  "
TEXT_LIT u_t_p,             "P"
TEXT_LIT u_t_labels,        "  labels:"
TEXT_LIT u_t_sp_plus,       " +"
TEXT_LIT u_t_sp_minus,      " -"
TEXT_LIT u_t_k_status,      "status"
TEXT_LIT u_t_k_prio,        "priority"
TEXT_LIT u_t_k_type,        "type"
TEXT_LIT u_t_k_asgn,        "assignee"
TEXT_LIT u_t_k_owner,       "owner"

TEXT

// ============================================================================
// SECTION 1: Pure byte / string / UTF-8 / numeric helpers
// ============================================================================

// u_c_len(x0 = const char *s) -> x0 = length. Leaf.
.p2align 2
u_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// u_str_eq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> x0 = 1 if equal, else 0.
.p2align 2
u_str_eq:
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

// u_starts_bytes(x0 = p, x1 = n, x2 = pfx, x3 = pfx_n) -> x0 = 1 if p starts with pfx. Leaf.
.p2align 2
u_starts_bytes:
    cmp x1, x3
    b.lo 9f
    mov x4, #0
1:  cmp x4, x3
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

// u_has_nul(x0 = p, x1 = n) -> x0 = 1 if any 0 byte in p[0..n). Leaf.
.p2align 2
u_has_nul:
    mov x2, #0
1:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cbz w3, 8f
    add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// u_utf8_chars(x0 = p, x1 = n) -> x0 = Unicode scalar count (non-continuation bytes). Leaf.
.p2align 2
u_utf8_chars:
    mov x2, #0                      // count
    mov x3, #0                      // i
1:  cmp x3, x1
    b.hs 8f
    ldrb w4, [x0, x3]
    and w4, w4, #0xc0
    cmp w4, #0x80
    cinc x2, x2, ne
    add x3, x3, #1
    b 1b
8:  mov x0, x2
    ret

// u_ascii_lower(x0 = p, x1 = n, x2 = STR *out): arena-allocates ASCII-lowercased copy (NUL-terminated).
.p2align 2
u_ascii_lower:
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
    b.hs 3f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 2f
    add w10, w10, #32
2:  strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
3:  strb wzr, [x0, x20]
    stp x0, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_ascii_upper(x0 = p, x1 = n, x2 = STR *out): arena-allocates ASCII-uppercased copy (NUL-terminated).
.p2align 2
u_ascii_upper:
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
    b.hs 3f
    ldrb w10, [x19, x9]
    sub w11, w10, #'a'
    cmp w11, #25
    b.hi 2f
    sub w10, w10, #32
2:  strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
3:  strb wzr, [x0, x20]
    stp x0, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims Unicode White_Space at both ends.
.p2align 2
u_trim_utf8:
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

// u_u64_str(x0 = val, x1 = STR *out): formats unsigned decimal into arena.
.p2align 2
u_u64_str:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = digit buf (32 bytes)
    mov x19, x0
    mov x20, x1
    add x9, sp, #79
    mov x21, #0
    cbnz x19, 1f
    mov w11, #'0'
    strb w11, [x9]
    mov x21, #1
    b 2f
1:  mov x11, #10
10: cbz x19, 2f
    udiv x12, x19, x11
    msub x13, x12, x11, x19
    add w13, w13, #'0'
    strb w13, [x9], #-1
    add x21, x21, #1
    mov x19, x12
    b 10b
2:  add x19, sp, #80
    sub x19, x19, x21
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x9, #0
3:  cmp x9, x21
    b.hs 4f
    ldrb w11, [x19, x9]
    strb w11, [x0, x9]
    add x9, x9, #1
    b 3b
4:  strb wzr, [x0, x21]
    stp x0, x21, [x20]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// u_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates parts into arena (NUL-terminated).
.p2align 2
u_cat:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // parts
    mov x20, x1                     // nparts
    mov x21, x2                     // out
    mov x22, #0                     // total
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    add x10, x19, x9, lsl #4
    ldr x11, [x10, #8]
    add x22, x22, x11
    add x9, x9, #1
    b 1b
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x21]
    mov x9, x0                      // dst
    mov x10, #0                     // i
3:  cmp x10, x20
    b.hs 6f
    add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    mov x14, #0
4:  cmp x14, x13
    b.hs 5f
    ldrb w15, [x12, x14]
    strb w15, [x9], #1
    add x14, x14, #1
    b 4b
5:  add x10, x10, #1
    b 3b
6:  strb wzr, [x9]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_join_suffix(x0 = base_p, x1 = base_n, x2 = suf_cstr) -> x0 = NUL-terminated path in arena.
.p2align 2
u_join_suffix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl u_c_len
    add x0, x0, x20
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x11, x0, x20
    mov x12, x21
3:  ldrb w10, [x12], #1
    strb w10, [x11], #1
    cbnz w10, 3b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_copy_issue(x0 = ISSUE *dst, x1 = const ISSUE *src): copies 640 bytes. Leaf.
.p2align 2
u_copy_issue:
    mov x2, #0
1:  add x3, x1, x2
    ldp q0, q1, [x3]
    add x4, x0, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// u_set_field_str(x0 = ISSUE *iss, x1 = field_offset, x2 = p, x3 = n):
// Stores STR {p, n} at iss+field_offset and clears the I_RAW bit (field_offset / 16). Leaf.
.p2align 2
u_set_field_str:
    add x9, x0, x1
    stp x2, x3, [x9]
    lsr x10, x1, #4
    mov x11, #1
    lsl x11, x11, x10
    ldr x12, [x0, #I_RAW]
    bic x12, x12, x11
    str x12, [x0, #I_RAW]
    ret

// u_has_field_texts(x0 = u64 has_mask) -> x0 = 1 if any direct field text was supplied. Leaf.
.p2align 2
u_has_field_texts:
    movz x1, #U_FIELD_TEXTS_LO
    movk x1, #U_FIELD_TEXTS_HI, lsl #16
    tst x0, x1
    cset x0, ne
    ret

// u_parse_i32_exact(x0 = p, x1 = n, x2 = int64_t *out) -> x0 = 0 on valid i32, else 1. Leaf.
.p2align 2
u_parse_i32_exact:
    cbz x1, 9f
    mov x3, #0                      // neg = 0
    mov x4, #0                      // pos = 0
    ldrb w5, [x0]
    cmp w5, #'-'
    b.ne 1f
    mov x3, #1
    mov x4, #1
    b 2f
1:  cmp w5, #'+'
    b.ne 2f
    mov x4, #1
2:  cmp x4, x1
    b.hs 9f                         // no digits
    mov x6, #0                      // acc
    movz x7, #0x0000
    movk x7, #0x8000, lsl #16       // 2147483648
3:  cmp x4, x1
    b.hs 4f
    ldrb w5, [x0, x4]
    sub w5, w5, #'0'
    cmp w5, #9
    b.hi 9f
    mov x9, #10
    mul x6, x6, x9
    uxtw x5, w5
    add x6, x6, x5
    cmp x6, x7
    b.hi 9f
    add x4, x4, #1
    b 3b
4:  cbz x3, 5f
    neg x6, x6
    str x6, [x2]
    mov x0, #0
    ret
5:  cmp x6, x7
    b.hs 9f                         // +2147483648 overflows i32
    str x6, [x2]
    mov x0, #0
    ret
9:  mov x0, #1
    ret

// u_parse_priority(x0 = p, x1 = n, x2 = uint64_t *out_prio, x3 = STR *bad_val_out) -> 0=ok, 1=invalid, NOT_MINE=non-ASCII.
// Mirrors shell/src/changing.rt::parse_priority_err.
.p2align 2
u_parse_priority:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR trimmed
    // [sp, #64..79] = STR upper
    // [sp, #80..87] = int64_t parsed
    mov x19, x2                     // out_prio
    mov x20, x3                     // bad_val_out
    add x2, sp, #48
    bl u_trim_utf8
    add x0, sp, #48
    add x1, sp, #64
    bl SYM(text_upper)
    ldp x21, x22, [sp, #64]
    cbz x22, 1f
    ldrb w9, [x21]
    cmp w9, #'P'
    b.ne 1f
    add x21, x21, #1
    sub x22, x22, #1
1:  mov x0, x21
    mov x1, x22
    add x2, sp, #80
    bl u_parse_i32_exact
    cbnz x0, 5f
    ldr x9, [sp, #80]
    cmp x9, #0
    b.lt 4f
    cmp x9, #4
    b.gt 4f
    str x9, [x19]
    mov x0, #0
    b .upp_ret
4:  // Valid i32 outside 0..4: format decimal string for error_invalid_priority
    ldr x9, [sp, #80]
    tbnz x9, #63, 45f
    mov x0, x9
    mov x1, x20
    bl u_u64_str
    mov x0, #1
    b .upp_ret
45: // Negative i32: format "-" + abs(val)
    neg x0, x9
    add x1, sp, #48
    bl u_u64_str
    ldp x21, x22, [sp, #48]
    add x0, x22, #2
    bl SYM(arena_alloc)
    mov w9, #'-'
    strb w9, [x0]
    mov x10, #0
46: cmp x10, x22
    b.hs 47f
    ldrb w11, [x21, x10]
    add x12, x10, #1
    strb w11, [x0, x12]
    add x10, x10, #1
    b 46b
47: add x10, x22, #1
    strb wzr, [x0, x10]
    stp x0, x10, [x20]
    mov x0, #1
    b .upp_ret
5:  stp x21, x22, [x20]
    mov x0, #1
    b .upp_ret
.upp_not_mine:
    mov x0, #NOT_MINE
.upp_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// u_check_label(x0 = p, x1 = n) -> x0 = 0 ok, 1 empty, 2 >50, 3 bad chars. Leaf.
.p2align 2
u_check_label:
    cbz x1, 1f
    cmp x1, #50
    b.hi 2f
    mov x2, #0
10: cmp x2, x1
    b.hs 8f
    ldrb w3, [x0, x2]
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 11f
    sub w4, w3, #'A'
    cmp w4, #25
    b.ls 11f
    sub w4, w3, #'a'
    cmp w4, #25
    b.ls 11f
    cmp w3, #'-'
    b.eq 11f
    cmp w3, #'_'
    b.eq 11f
    cmp w3, #':'
    b.eq 11f
    mov x0, #3
    ret
11: add x2, x2, #1
    b 10b
8:  mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret

// u_emit_label_err(x0 = err_code 1..3) -> x0 = br exit status
.p2align 2
u_emit_label_err:
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    ADDR x0, u_f_label
    ADDR x1, u_e_lbl_chars
    mov x2, #u_e_lbl_chars_len
    b SYM(error_validation)
1:  ADDR x0, u_f_label
    ADDR x1, u_e_lbl_empty
    mov x2, #u_e_lbl_empty_len
    b SYM(error_validation)
2:  ADDR x0, u_f_label
    ADDR x1, u_e_lbl_50
    mov x2, #u_e_lbl_50_len
    b SYM(error_validation)

// u_is_among(x0 = p, x1 = n, x2 = const STR *arr, x3 = cnt) -> x0 = 1 if present, else 0.
.p2align 2
u_is_among:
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
1:  cmp x23, x22
    b.hs 9f
    add x9, x21, x23, lsl #4
    ldp x2, x3, [x9]
    mov x0, x19
    mov x1, x20
    bl u_str_eq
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

// u_str_insert_sorted(x0 = STR *arr, x1 = uint64_t *cnt, x2 = p, x3 = n):
// Inserts {p, n} into sorted unique STR array (must have capacity).
.p2align 2
u_str_insert_sorted:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR item
    mov x19, x0                     // arr
    mov x20, x1                     // cnt ptr
    stp x2, x3, [sp, #64]
    ldr x21, [x20]                  // n
    mov x22, #0                     // i
1:  cmp x22, x21
    b.hs 3f
    add x0, sp, #64
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cbz x0, 9f                      // duplicate -> nothing to do
    tbnz x0, #63, 3f                // item < arr[i] -> insert at i
    add x22, x22, #1
    b 1b
3:  // Shift arr[i..n) right by 1
    mov x23, x21
4:  cmp x23, x22
    b.ls 5f
    sub x24, x23, #1
    add x9, x19, x24, lsl #4
    add x10, x19, x23, lsl #4
    ldp x11, x12, [x9]
    stp x11, x12, [x10]
    mov x23, x24
    b 4b
5:  add x10, x19, x22, lsl #4
    ldp x11, x12, [sp, #64]
    stp x11, x12, [x10]
    add x21, x21, #1
    str x21, [x20]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 2: Label computation (S14.16: add -> remove -> set)
// ============================================================================

// u_split_set_labels(x0 = const char **raw_vals, x1 = nraw, x2 = STR **out_arr, x3 = uint64_t *out_cnt):
// Joins all --set-labels/--labels args with ',', splits on ',', trims each piece, drops empty ones.
.p2align 2
u_split_set_labels:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR trimmed piece
    // [sp, #80..87] = out_arr ptr
    // [sp, #88..95] = out_cnt ptr
    mov x19, x0                     // raw_vals
    mov x20, x1                     // nraw
    str x2, [sp, #80]
    str x3, [sp, #88]
    str xzr, [x2]
    str xzr, [x3]
    cbz x20, .uss_done

    // Pass 1: upper bound on number of pieces = nraw + total commas
    mov x21, x20
    mov x22, #0
1:  cmp x22, x20
    b.hs 2f
    ldr x9, [x19, x22, lsl #3]
10: ldrb w10, [x9], #1
    cbz w10, 11f
    cmp w10, #','
    cinc x21, x21, eq
    b 10b
11: add x22, x22, #1
    b 1b

2:  lsl x0, x21, #4
    bl SYM(arena_alloc)
    ldr x9, [sp, #80]
    str x0, [x9]
    mov x21, x0                     // dst STR *
    mov x22, #0                     // count = 0
    mov x23, #0                     // arg idx
3:  cmp x23, x20
    b.hs 8f
    ldr x24, [x19, x23, lsl #3]     // cur ptr in C string
4:  mov x9, x24
40: ldrb w10, [x9]
    cbz w10, 41f
    cmp w10, #','
    b.eq 41f
    add x9, x9, #1
    b 40b
41: // Piece is [x24 .. x9)
    sub x1, x9, x24
    mov x0, x24
    mov x24, x9                     // save delimiter ptr across call!
    add x2, sp, #64
    bl u_trim_utf8
    ldp x9, x10, [sp, #64]
    cbz x10, 42f
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11]
    add x22, x22, #1
42: ldrb w10, [x24]
    cbz w10, 45f
    add x24, x24, #1                // skip ','
    b 4b
45: add x23, x23, #1
    b 3b
8:  ldr x9, [sp, #88]
    str x22, [x9]
.uss_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// u_compute_labels(x0 = U_CTX *ctx, x1 = const ISSUE *iss, x2 = U_TGT *tgt) -> x0 = 0 ok, 1 exceeds 64 labels.
// Computes UT_LBL_AFTER / UT_NLBL_AFTER, UT_IS_RELABEL, UT_LBL_NEW / UT_NLBL_NEW, UT_LBL_GONE / UT_NLBL_GONE.
.p2align 2
u_compute_labels:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = with_in arr (STR *)
    // [sp, #104] = with_in cnt
    // [sp, #112] = between arr (STR *)
    // [sp, #120] = between cnt
    // [sp, #128] = after arr (STR *)
    // [sp, #136] = after cnt
    mov x19, x0                     // ctx
    mov x20, x1                     // iss
    mov x21, x2                     // tgt

    ldr x22, [x19, #UC_HAS]
    tbz x22, #UB_HAS_LABELS, .ucl_unchanged

    // Allocate with_in array (old + labels_in)
    ldr w23, [x20, #I_NLABELS]      // old_n
    ldr x24, [x19, #UC_NLABELS_IN]
    add x0, x23, x24
    add x0, x0, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    str xzr, [sp, #104]

    // Insert old labels (sorted unique)
    ldr x25, [x20, #I_LABELS]
    mov x26, #0
1:  cmp x26, x23
    b.hs 2f
    add x9, x25, x26, lsl #4
    ldp x2, x3, [x9]
    ldr x0, [sp, #96]
    add x1, sp, #104
    bl u_str_insert_sorted
    add x26, x26, #1
    b 1b

2:  // Insert labels_in
    ldr x25, [x19, #UC_LABELS_IN]
    mov x26, #0
20: cmp x26, x24
    b.hs 3f
    add x9, x25, x26, lsl #4
    ldp x2, x3, [x9]
    ldr x0, [sp, #96]
    add x1, sp, #104
    bl u_str_insert_sorted
    add x26, x26, #1
    b 20b

3:  // Check 64-label cap after add
    ldr x9, [sp, #104]
    cmp x9, #64
    b.ls 29f
    cmp x9, x23
    b.hi .ucl_crowded               // `br` counts where it adds: an issue that has more already may be asked for one of its own
29:
    // Build between = without_labels(labels_out, with_in)
    add x0, x9, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    str xzr, [sp, #120]
    mov x26, #0
    ldr x27, [sp, #104]
30: cmp x26, x27
    b.hs 4f
    ldr x9, [sp, #96]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x19, #UC_LABELS_OUT]
    bl u_is_among
    cbnz x0, 31f
    ldr x9, [sp, #96]
    add x9, x9, x26, lsl #4
    ldp x10, x11, [x9]
    ldr x12, [sp, #112]
    ldr x13, [sp, #120]
    add x14, x12, x13, lsl #4
    stp x10, x11, [x14]
    add x13, x13, #1
    str x13, [sp, #120]
31: add x26, x26, #1
    b 30b

4:  // Build after: if UH_SET_LABELS -> sorted unique UC_LABELS_SET; else between
    tbz x22, #UB_SET_LABELS, 45f
    ldr x24, [x19, #UC_NLABELS_SET]
    add x0, x24, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [sp, #128]
    str xzr, [sp, #136]
    ldr x25, [x19, #UC_LABELS_SET]
    mov x26, #0
40: cmp x26, x24
    b.hs 42f
    add x9, x25, x26, lsl #4
    ldp x2, x3, [x9]
    ldr x0, [sp, #128]
    add x1, sp, #136
    bl u_str_insert_sorted
    add x26, x26, #1
    b 40b
42: ldr x9, [sp, #136]
    cmp x9, #64
    b.hi .ucl_crowded
    b 5f
45: ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #128]

5:  // Save after into tgt
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x21, #UT_LBL_AFTER]

    // Determine is_relabelled (S14.16):
    // any labels_in not in old || any labels_out in with_in || between != after
    mov x28, #0
    ldr x24, [x19, #UC_NLABELS_IN]
    ldr x25, [x19, #UC_LABELS_IN]
    mov x26, #0
50: cmp x26, x24
    b.hs 52f
    add x9, x25, x26, lsl #4
    ldp x0, x1, [x9]
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl u_is_among
    cbnz x0, 51f
    mov x28, #1
    b 60f
51: add x26, x26, #1
    b 50b

52: ldr x24, [x19, #UC_NLABELS_OUT]
    ldr x25, [x19, #UC_LABELS_OUT]
    mov x26, #0
53: cmp x26, x24
    b.hs 55f
    add x9, x25, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #96]           // with_in
    bl u_is_among
    cbz x0, 54f
    mov x28, #1
    b 60f
54: add x26, x26, #1
    b 53b

55: // Compare sorted unique arrays between vs after
    ldr x9, [sp, #120]
    ldr x10, [sp, #136]
    cmp x9, x10
    b.ne 58f
    mov x26, #0
56: cmp x26, x9
    b.hs 60f
    ldr x11, [sp, #112]
    ldr x12, [sp, #128]
    add x11, x11, x26, lsl #4
    add x12, x12, x26, lsl #4
    ldp x0, x1, [x11]
    ldp x2, x3, [x12]
    bl u_str_eq
    cbz x0, 58f
    ldr x9, [sp, #120]
    add x26, x26, #1
    b 56b
58: mov x28, #1

60: str x28, [x21, #UT_IS_RELABEL]

    // Build human display lists labels_new & labels_gone (S14.16 order!)
    // labels_new: from (labels_in \ labels_out), then labels_set: not in out, not in old, in after
    ldr x24, [x19, #UC_NLABELS_IN]
    ldr x25, [x19, #UC_NLABELS_SET]
    add x0, x24, x25
    add x0, x0, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x27, x0                     // new_arr
    mov x28, #0                     // new_cnt

    // Pass A: labels_in (skip if in labels_out)
    mov x26, #0
61: cmp x26, x24
    b.hs 63f
    ldr x9, [x19, #UC_LABELS_IN]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x19, #UC_LABELS_OUT]
    bl u_is_among
    cbnz x0, 62f
    ldr x9, [x19, #UC_LABELS_IN]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    mov x2, x27
    mov x3, x28
    bl u_is_among
    cbnz x0, 62f
    ldr x9, [x19, #UC_LABELS_IN]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl u_is_among
    cbnz x0, 62f
    ldr x9, [x19, #UC_LABELS_IN]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #128]          // after
    bl u_is_among
    cbz x0, 62f
    ldr x9, [x19, #UC_LABELS_IN]
    add x9, x9, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x27, x28, lsl #4
    stp x10, x11, [x12]
    add x28, x28, #1
62: add x26, x26, #1
    b 61b

63: // Pass B: labels_set
    mov x26, #0
64: cmp x26, x25
    b.hs 66f
    ldr x9, [x19, #UC_LABELS_SET]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    mov x2, x27
    mov x3, x28
    bl u_is_among
    cbnz x0, 65f
    ldr x9, [x19, #UC_LABELS_SET]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl u_is_among
    cbnz x0, 65f
    ldr x9, [x19, #UC_LABELS_SET]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #128]
    bl u_is_among
    cbz x0, 65f
    ldr x9, [x19, #UC_LABELS_SET]
    add x9, x9, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x27, x28, lsl #4
    stp x10, x11, [x12]
    add x28, x28, #1
65: add x26, x26, #1
    b 64b

66: stp x27, x28, [x21, #UT_LBL_NEW]

    // labels_gone: from labels_out, then old: not in out, not in after, in old
    ldr x24, [x19, #UC_NLABELS_OUT]
    ldr w25, [x20, #I_NLABELS]
    add x0, x24, x25
    add x0, x0, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x27, x0                     // gone_arr
    mov x28, #0                     // gone_cnt

    mov x26, #0
70: cmp x26, x24
    b.hs 72f
    ldr x9, [x19, #UC_LABELS_OUT]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    mov x2, x27
    mov x3, x28
    bl u_is_among
    cbnz x0, 71f
    ldr x9, [x19, #UC_LABELS_OUT]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #128]          // after
    bl u_is_among
    cbnz x0, 71f
    ldr x9, [x19, #UC_LABELS_OUT]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl u_is_among
    cbz x0, 71f
    ldr x9, [x19, #UC_LABELS_OUT]
    add x9, x9, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x27, x28, lsl #4
    stp x10, x11, [x12]
    add x28, x28, #1
71: add x26, x26, #1
    b 70b

72: mov x26, #0
73: cmp x26, x25
    b.hs 75f
    ldr x9, [x20, #I_LABELS]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    mov x2, x27
    mov x3, x28
    bl u_is_among
    cbnz x0, 74f
    ldr x9, [x20, #I_LABELS]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #128]          // after
    bl u_is_among
    cbnz x0, 74f
    ldr x9, [x20, #I_LABELS]
    add x9, x9, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x27, x28, lsl #4
    stp x10, x11, [x12]
    add x28, x28, #1
74: add x26, x26, #1
    b 73b

75: stp x27, x28, [x21, #UT_LBL_GONE]
    mov x0, #0
    b .ucl_ret

.ucl_unchanged:
    ldr x9, [x20, #I_LABELS]
    ldr w10, [x20, #I_NLABELS]
    stp x9, x10, [x21, #UT_LBL_AFTER]
    str xzr, [x21, #UT_IS_RELABEL]
    stp xzr, xzr, [x21, #UT_LBL_NEW]
    stp xzr, xzr, [x21, #UT_LBL_GONE]
    mov x0, #0
    b .ucl_ret

.ucl_crowded:
    mov x0, #1
.ucl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 2B: --append-notes helpers (S14.8)
// ============================================================================

// u_join_lines(x0 = const STR *list, x1 = cnt, x2 = STR *out): joins list with '\n' into arena.
.p2align 2
u_join_lines:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // list
    mov x20, x1                     // cnt
    mov x21, x2                     // out
    stp xzr, xzr, [x21]
    cbz x20, 9f
    // Compute total length = sum(len) + (cnt - 1)
    sub x22, x20, #1
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    add x10, x19, x9, lsl #4
    ldr x11, [x10, #8]
    add x22, x22, x11
    add x9, x9, #1
    b 1b
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x21]
    mov x9, x0                      // dst
    mov x10, #0                     // i
3:  cmp x10, x20
    b.hs 6f
    cbz x10, 4f
    mov w11, #10
    strb w11, [x9], #1
4:  add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    mov x14, #0
5:  cmp x14, x13
    b.hs 55f
    ldrb w15, [x12, x14]
    strb w15, [x9], #1
    add x14, x14, #1
    b 5b
55: add x10, x10, #1
    b 3b
6:  strb wzr, [x9]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_notes_ends_with(x0 = blk.p, x1 = blk.n, x2 = notes.p, x3 = notes.n) -> x0 = 1 if notes ends with blk at a line boundary.
.p2align 2
u_notes_ends_with:
    cmp x3, x1
    b.lo 9f
    sub x4, x3, x1                  // start offset in notes
    cbz x4, 1f
    sub x5, x4, #1
    ldrb w6, [x2, x5]
    cmp w6, #10
    b.ne 9f
1:  add x2, x2, x4
    mov x3, x1
    b u_str_eq
9:  mov x0, #0
    ret

// u_notes_with_block(x0 = old.p, x1 = old.n, x2 = blk.p, x3 = blk.n, x4 = STR *out):
// Appends ('\n' unless old is empty or ends with '\n') + blk.
.p2align 2
u_notes_with_block:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // old.p
    mov x20, x1                     // old.n
    mov x21, x2                     // blk.p
    mov x22, x3                     // blk.n
    mov x23, x4                     // out
    mov x24, #0                     // need_nl
    cbz x20, 1f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #10
    cset x24, ne
1:  add x0, x20, x24
    add x0, x0, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x9, x20, x24
    add x9, x9, x22
    stp x0, x9, [x23]
    mov x9, x0                      // dst
    mov x10, #0
2:  cmp x10, x20
    b.hs 3f
    ldrb w11, [x19, x10]
    strb w11, [x9], #1
    add x10, x10, #1
    b 2b
3:  cbz x24, 4f
    mov w11, #10
    strb w11, [x9], #1
4:  mov x10, #0
5:  cmp x10, x22
    b.hs 6f
    ldrb w11, [x21, x10]
    strb w11, [x9], #1
    add x10, x10, #1
    b 5b
6:  strb wzr, [x9]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// u_lines_in(x0 = p, x1 = n) -> x0 = line count (update.rt::lines_in). Leaf.
.p2align 2
u_lines_in:
    mov x2, #0                      // count
    mov x3, #0                      // is_open
    mov x4, #0                      // i
1:  cmp x4, x1
    b.hs 3f
    ldrb w5, [x0, x4]
    cmp w5, #10
    b.ne 2f
    mov x3, #0
    add x2, x2, #1
    b 25f
2:  mov x3, #1
25: add x4, x4, #1
    b 1b
3:  add x0, x2, x3
    ret

// ============================================================================
// SECTION 2C: Acceptance checklist (S4.7 & S14.15: tasks.rt + checklist.rt)
// ============================================================================

// u_is_opening_fence(x0 = p, x1 = n) -> x0 = (width << 8) | mark if opening fence, else 0. Leaf.
.p2align 2
u_is_opening_fence:
    cmp x1, #3
    b.lo 9f
    ldrb w2, [x0]
    cmp w2, #'`'
    b.eq 1f
    cmp w2, #'~'
    b.ne 9f
1:  mov x3, #0
2:  cmp x3, x1
    b.hs 3f
    ldrb w4, [x0, x3]
    cmp w4, w2
    b.ne 3f
    add x3, x3, #1
    b 2b
3:  cmp x3, #3
    b.lo 9f
    cmp w2, #'`'
    b.ne 8f
    // Backtick info string cannot contain another '`'
    mov x4, x3
4:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    cmp w5, #'`'
    b.eq 9f
    add x4, x4, #1
    b 4b
8:  lsl x0, x3, #8
    uxtb x2, w2
    orr x0, x0, x2
    ret
9:  mov x0, #0
    ret

// u_is_closing_fence(x0 = p, x1 = n, x2 = fence [(width<<8)|mark]) -> x0 = 1 if closes fence, else 0. Leaf.
.p2align 2
u_is_closing_fence:
    and w3, w2, #0xff               // mark
    lsr x4, x2, #8                  // open_width
    mov x5, #0
1:  cmp x5, x1
    b.hs 2f
    ldrb w6, [x0, x5]
    cmp w6, w3
    b.ne 2f
    add x5, x5, #1
    b 1b
2:  cmp x5, x4
    b.lo 9f
3:  cmp x5, x1
    b.hs 8f
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 4f
    cmp w6, #'\t'
    b.ne 9f
4:  add x5, x5, #1
    b 3b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// u_line_shown(x0 = line.p, x1 = line.n, x2 = STR *out): strips trailing '\r's and leading Unicode white.
.p2align 2
u_line_shown:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
1:  cmp x20, x19
    b.ls 2f
    ldrb w9, [x20, #-1]
    cmp w9, #13
    b.ne 2f
    sub x20, x20, #1
    b 1b
2:  mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    sub x9, x20, x0
    stp x0, x9, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_task_of(x0 = shown.p, x1 = shown.n, x2 = U_TASK *out) -> x0 = 1 if valid task line, else 0.
.p2align 2
u_task_of:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    cmp x1, #4
    b.lo 9f
    ldrb w9, [x19]
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'*'
    b.eq 1f
    cmp w9, #'+'
    b.ne 9f
1:  add x0, x19, #1
    mov x1, x20
    bl SYM(skip_white)
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'['
    b.ne 9f
    add x22, x0, #1                 // inside '['
    cmp x22, x20
    b.hs 9f
    ldrb w9, [x22]
    cmp w9, #'x'
    b.eq 2f
    cmp w9, #'X'
    b.ne 3f
2:  // Checked task: next byte must be ']'
    add x9, x22, #1
    cmp x9, x20
    b.hs 9f
    ldrb w10, [x9]
    cmp w10, #']'
    b.ne 9f
    add x0, x9, #1
    sub x1, x20, x0
    mov x2, x21                     // UTK_TEXT
    bl u_trim_utf8
    mov x9, #1
    str x9, [x21, #UTK_DONE]
    mov x0, #1
    b 10f
3:  // Unchecked task: 1 Unicode White_Space char followed by ']'
    mov x0, x22
    mov x1, x20
    bl SYM(white)
    cbz x0, 9f
    add x9, x22, x0
    cmp x9, x20
    b.hs 9f
    ldrb w10, [x9]
    cmp w10, #']'
    b.ne 9f
    add x0, x9, #1
    sub x1, x20, x0
    mov x2, x21
    bl u_trim_utf8
    str xzr, [x21, #UTK_DONE]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_parse_tasks(x0 = p, x1 = n, x2 = U_TASK **out_arr, x3 = uint64_t *out_cnt, x4 = uint64_t *ending_out):
// ending_out (optional): bits 0..7 = last task bullet (default '-'), bit 8 = 1 if open code fence at end.
.p2align 2
u_parse_tasks:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR shown
    // [sp, #112..135] = U_TASK tmp (24)
    // [sp, #136..143] = ending_out ptr
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out_arr ptr
    mov x22, x3                     // out_cnt ptr
    str x4, [sp, #136]
    str xzr, [x21]
    str xzr, [x22]
    cbz x4, 0f
    mov x9, #'-'
    str x9, [x4]
0:  cbz x20, .upt_done

    // Upper bound on tasks = number of lines (count '\n' + 1)
    mov x9, #1
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x19, x10]
    cmp w11, #10
    cinc x9, x9, eq
    add x10, x10, #1
    b 1b
2:  mov x10, #UTK_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x23, x0                     // dst tasks
    mov x24, #0                     // count
    mov x25, x19                    // cur
    add x26, x19, x20               // end
    mov x27, #0                     // fence
    mov x28, #'-'                   // bullet

3:  cmp x25, x26
    b.hs 8f
    mov x0, x25
    sub x1, x26, x25
    bl SYM(k_line)
    mov x19, x0                     // line_len
    mov x0, x25
    mov x1, x19
    add x2, sp, #96
    bl u_line_shown
    // Advance cur past line (+ '\n' if present)
    add x25, x25, x19
    cmp x25, x26
    b.hs 4f
    add x25, x25, #1
4:  cbz x27, 5f
    ldp x0, x1, [sp, #96]
    mov x2, x27
    bl u_is_closing_fence
    cbz x0, 3b
    mov x27, #0
    b 3b
5:  ldp x0, x1, [sp, #96]
    bl u_is_opening_fence
    cbz x0, 6f
    mov x27, x0
    b 3b
6:  ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl u_task_of
    cbz x0, 3b
    // Record bullet (first byte of shown) and append task
    ldr x9, [sp, #96]
    ldrb w28, [x9]
    mov x9, #UTK_SIZE
    madd x10, x24, x9, x23
    ldp x11, x12, [sp, #112]
    stp x11, x12, [x10]
    ldr x11, [sp, #128]
    str x11, [x10, #16]
    add x24, x24, #1
    b 3b

8:  str x24, [x22]
    ldr x9, [sp, #136]
    cbz x9, .upt_done
    cmp x27, #0
    cset x10, ne
    lsl x10, x10, #8
    orr x10, x10, x28
    str x10, [x9]

.upt_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_parse_u64_digits(x0 = p, x1 = n, x2 = uint64_t *out) -> 0 ok, 1 overflow/empty/non-digit. Leaf.
.p2align 2
u_parse_u64_digits:
    cbz x1, 9f
    mov x3, #0                      // acc
    mov x4, #0                      // i
    movz x5, #0x9999
    movk x5, #0x9999, lsl #16
    movk x5, #0x9999, lsl #32
    movk x5, #0x1999, lsl #48       // UINT64_MAX / 10
    mov x6, #10
1:  cmp x4, x1
    b.hs 8f
    ldrb w7, [x0, x4]
    sub w7, w7, #'0'
    cmp w7, #9
    b.hi 9f
    cmp x3, x5
    b.hi 9f
    mul x9, x3, x6
    uxtw x7, w7
    adds x3, x9, x7
    b.cs 9f
    add x4, x4, #1
    b 1b
8:  str x3, [x2]
    mov x0, #0
    ret
9:  mov x0, #1
    ret

// u_contains_bytes(x0 = needle.p, x1 = needle.n, x2 = hay.p, x3 = hay.n) -> 1 if needle in hay. Leaf.
.p2align 2
u_contains_bytes:
    cbz x1, 8f
    cmp x1, x3
    b.hi 9f
    sub x4, x3, x1
    mov x5, #0
1:  cmp x5, x4
    b.hi 9f
    mov x6, #0
2:  cmp x6, x1
    b.hs 8f
    ldrb w7, [x0, x6]
    add x9, x5, x6
    ldrb w10, [x2, x9]
    cmp w7, w10
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// u_u64_insert_sorted(x0 = uint64_t *arr, x1 = uint64_t *cnt, x2 = val): inserts unique u64 in ascending order. Leaf.
.p2align 2
u_u64_insert_sorted:
    ldr x3, [x1]
    mov x4, #0
1:  cmp x4, x3
    b.hs 3f
    ldr x5, [x0, x4, lsl #3]
    cmp x2, x5
    b.eq 9f
    b.lo 3f
    add x4, x4, #1
    b 1b
3:  mov x5, x3
4:  cmp x5, x4
    b.ls 5f
    sub x6, x5, #1
    ldr x7, [x0, x6, lsl #3]
    str x7, [x0, x5, lsl #3]
    mov x5, x6
    b 4b
5:  str x2, [x0, x4, lsl #3]
    add x3, x3, #1
    str x3, [x1]
9:  ret

// u_u64_has(x0 = const uint64_t *arr, x1 = cnt, x2 = val) -> 1 if present. Leaf.
.p2align 2
u_u64_has:
    mov x3, #0
1:  cmp x3, x1
    b.hs 9f
    ldr x4, [x0, x3, lsl #3]
    cmp x4, x2
    b.eq 8f
    add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// u_parse_acc_sels(x0 = const STR *raws, x1 = nraws, x2 = U_ASEL **out_arr, x3 = uint64_t *out_cnt, x4 = STR *err_out)
// Parses all --check-acceptance or --uncheck-acceptance raw args into U_ASEL[]. Returns 0 ok, 1 error (*err_out set).
.p2align 2
u_parse_acc_sels:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR trimmed_raw
    // [sp, #112..127] = STR piece_trim
    // [sp, #128..135] = uint64_t parsed_num / cap
    // [sp, #136..143] = err_out ptr
    mov x19, x0                     // raws
    mov x20, x1                     // nraws
    mov x21, x2                     // out_arr ptr
    mov x22, x3                     // out_cnt ptr
    str x4, [sp, #136]
    str xzr, [x21]
    str xzr, [x22]
    cbz x20, .upas_ok

    // Upper bound on selectors = nraws + total commas across raws
    mov x23, x20
    mov x24, #0
1:  cmp x24, x20
    b.hs 2f
    add x9, x19, x24, lsl #4
    ldp x10, x11, [x9]
    mov x12, #0
10: cmp x12, x11
    b.hs 11f
    ldrb w13, [x10, x12]
    cmp w13, #','
    cinc x23, x23, eq
    add x12, x12, #1
    b 10b
11: add x24, x24, #1
    b 1b

2:  mov x9, #UAS_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x23, x0                     // dst sels
    mov x24, #0                     // sel_cnt
    mov x25, #0                     // ri

3:  cmp x25, x20
    b.hs 8f
    add x9, x19, x25, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl u_trim_utf8
    ldp x26, x27, [sp, #96]         // tr.p, tr.n
    cbnz x27, 4f
    // Empty selector
    ADDR x9, u_e_ac_sel_empty
    mov x10, #u_e_ac_sel_empty_len
    ldr x11, [sp, #136]
    stp x9, x10, [x11]
    mov x0, #1
    b .upas_ret

4:  // Check if all comma-separated trimmed pieces are non-empty ASCII digits
    mov x28, #1                     // all_numeric = 1
    mov x0, x26                     // scan_cur (save in stack? Use callee-saved? Loop locally -> use x28 for flag, pass scan via inner loop without bl? u_trim_utf8 is a bl!)
    // Use stack [sp, #128] for scan_pos
    str xzr, [sp, #128]
40: ldr x9, [sp, #128]
    mov x10, x9
41: cmp x10, x27
    b.hs 42f
    ldrb w11, [x26, x10]
    cmp w11, #','
    b.eq 42f
    add x10, x10, #1
    b 41b
42: // piece is [x26 + x9 .. x26 + x10)
    add x0, x26, x9
    sub x1, x10, x9
    // save next_pos = x10 + 1 in [sp, #128]
    add x11, x10, #1
    str x11, [sp, #128]
    add x2, sp, #112
    bl u_trim_utf8
    ldp x9, x10, [sp, #112]
    cbz x10, 44f
    mov x11, #0
43: cmp x11, x10
    b.hs 45f
    ldrb w12, [x9, x11]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 44f
    add x11, x11, #1
    b 43b
44: mov x28, #0
    b 46f
45: ldr x9, [sp, #128]
    cmp x9, x27
    b.ls 40b

46: cbnz x28, 50f
    // Text selector
    mov x9, #UAS_SIZE
    madd x10, x24, x9, x23
    mov x11, #1                     // kind = Text
    str x11, [x10, #UAS_KIND]
    stp x26, x27, [x10, #UAS_VAL]
    add x24, x24, #1
    b 70f

50: // All-numeric comma list: parse each piece as u64 (0 -> error, overflow -> error)
    str xzr, [sp, #128]
51: ldr x9, [sp, #128]
    mov x10, x9
52: cmp x10, x27
    b.hs 53f
    ldrb w11, [x26, x10]
    cmp w11, #','
    b.eq 53f
    add x10, x10, #1
    b 52b
53: add x0, x26, x9
    sub x1, x10, x9
    add x11, x10, #1
    str x11, [sp, #128]
    add x2, sp, #112
    bl u_trim_utf8
    ldp x0, x1, [sp, #112]
    // Parse into scratch at [sp, #96] (reuse! Wait: we still need x26/x27, not [sp,#96]!)
    // Allocate/use [sp, #96] for parsed u64
    add x2, sp, #96
    bl u_parse_u64_digits
    cbnz x0, 58f
    ldr x9, [sp, #96]
    cbz x9, 57f
    mov x10, #UAS_SIZE
    madd x11, x24, x10, x23
    str xzr, [x11, #UAS_KIND]       // kind = Index
    str x9, [x11, #UAS_VAL]
    str xzr, [x11, #UAS_LEN]
    add x24, x24, #1
    ldr x9, [sp, #128]
    cmp x9, x27
    b.ls 51b
    b 70f

57: // 0 is not an item
    ADDR x9, u_e_ac_sel_zero
    mov x10, #u_e_ac_sel_zero_len
    ldr x11, [sp, #136]
    stp x9, x10, [x11]
    mov x0, #1
    b .upas_ret

58: // Out of range number
    mov x0, #(3 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_ac_sel_oor1
    mov x10, #u_e_ac_sel_oor1_len
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0, #16]
    ADDR x9, u_e_ac_sel_oor2
    mov x10, #u_e_ac_sel_oor2_len
    stp x9, x10, [x0, #32]
    mov x1, #3
    ldr x2, [sp, #136]
    bl u_cat
    mov x0, #1
    b .upas_ret

70: add x25, x25, #1
    b 3b

8:  str x24, [x22]
.upas_ok:
    mov x0, #0
.upas_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_describe_acc_items(x0 = const U_TASK *tasks, x1 = ntasks, x2 = const uint64_t *only_idxs_or_0, x3 = nonly, x4 = STR *out):
// Formats "  [x/ ] <idx>  <text>" lines joined by '\n'. If only_idxs == 0, lists all 1..ntasks.
.p2align 2
u_describe_acc_items:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = STR idx_str
    // [sp, #96..103] = STR *out
    mov x19, x0                     // tasks
    mov x20, x1                     // ntasks
    mov x21, x2                     // only_idxs or 0
    mov x22, x3                     // nonly (or ntasks if only_idxs == 0)
    str x4, [sp, #96]
    cbnz x21, 0f
    mov x22, x20
0:  // Parts: 5 per item
    mov x9, #5
    mul x0, x22, x9
    add x0, x0, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // parts
    mov x24, #0                     // nparts
    mov x25, #0                     // i
1:  cmp x25, x22
    b.hs 5f
    cbz x25, 2f
    ADDR x9, u_t_nl
    mov x10, #1
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
2:  cbz x21, 21f
    ldr x26, [x21, x25, lsl #3]     // 1-based idx
    b 22f
21: add x26, x25, #1
22: sub x9, x26, #1
    mov x10, #UTK_SIZE
    madd x11, x9, x10, x19
    ldr x12, [x11, #UTK_DONE]
    ADDR x9, u_t_ac_bx
    ADDR x10, u_t_ac_bs
    cmp x12, #0
    csel x9, x9, x10, ne
    mov x10, #6
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    mov x0, x26
    add x1, sp, #80
    bl u_u64_str
    ldp x9, x10, [sp, #80]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    ADDR x9, u_t_sp2
    mov x10, #2
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    sub x9, x26, #1
    mov x10, #UTK_SIZE
    madd x11, x9, x10, x19
    ldp x9, x10, [x11, #UTK_TEXT]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x25, x25, #1
    b 1b
5:  mov x0, x23
    mov x1, x24
    ldr x2, [sp, #96]
    bl u_cat
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_resolve_acc_sel(x0 = const U_ASEL *sel, x1 = const U_TASK *tasks, x2 = ntasks, x3 = uint64_t *idx_out, x4 = STR *err_out)
// Returns 0 ok (*idx_out = 1-based), 1 validation error (*err_out set), NOT_MINE (non-ASCII text match).
.p2align 2
u_resolve_acc_sel:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR needle_low / num1
    // [sp, #112..127] = STR task_low / num2
    // [sp, #128..143] = STR desc
    mov x19, x0                     // sel
    mov x20, x1                     // tasks
    mov x21, x2                     // ntasks
    mov x22, x3                     // idx_out
    mov x23, x4                     // err_out

    ldr x9, [x19, #UAS_KIND]
    cbnz x9, .uras_text

    // Index selector
    ldr x24, [x19, #UAS_VAL]
    cbz x24, 1f
    cmp x24, x21
    b.hi 1f
    str x24, [x22]
    mov x0, #0
    b .uras_ret
1:  mov x0, x24
    add x1, sp, #96
    bl u_u64_str
    mov x0, x21
    add x1, sp, #112
    bl u_u64_str
    mov x0, #(5 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_ac_no_idx1
    mov x10, #u_e_ac_no_idx1_len
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0, #16]
    ADDR x9, u_e_ac_no_idx2
    mov x10, #u_e_ac_no_idx2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0, #48]
    ADDR x9, u_e_ac_no_idx3s
    mov x10, #u_e_ac_no_idx3s_len
    ADDR x11, u_e_ac_no_idx3p
    mov x12, #u_e_ac_no_idx3p_len
    cmp x21, #1
    csel x9, x9, x11, eq
    csel x10, x10, x12, eq
    stp x9, x10, [x0, #64]
    mov x1, #5
    mov x2, x23
    bl u_cat
    mov x0, #1
    b .uras_ret

.uras_text:
    // Exact Rust Unicode 17.0 str::to_lowercase() via policy_uni_lower (S45.1)
    ldp x0, x1, [x19, #UAS_VAL]
    add x2, sp, #96
    bl SYM(policy_uni_lower)

    // Allocate matches array u64[ntasks]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // exact/sub matches u64*

    // Pass 1: exact match
    mov x25, #0                     // i
    mov x26, #0                     // exact_cnt
12: cmp x25, x21
    b.hs 14f
    mov x9, #UTK_SIZE
    madd x10, x25, x9, x20
    ldp x0, x1, [x10, #UTK_TEXT]
    add x2, sp, #112
    bl SYM(policy_uni_lower)
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #96]
    bl u_str_eq
    cbz x0, 13f
    add x9, x25, #1
    str x9, [x24, x26, lsl #3]
    add x26, x26, #1
13: add x25, x25, #1
    b 12b
14: cmp x26, #1
    b.ne 20f
    ldr x9, [x24]
    str x9, [x22]
    mov x0, #0
    b .uras_ret

20: // Pass 2: substring match
    mov x25, #0
    mov x26, #0                     // sub_cnt
21: cmp x25, x21
    b.hs 23f
    mov x9, #UTK_SIZE
    madd x10, x25, x9, x20
    ldp x0, x1, [x10, #UTK_TEXT]
    add x2, sp, #112
    bl SYM(policy_uni_lower)
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #112]
    bl u_contains_bytes
    cbz x0, 22f
    add x9, x25, #1
    str x9, [x24, x26, lsl #3]
    add x26, x26, #1
22: add x25, x25, #1
    b 21b
23: cmp x26, #1
    b.ne 25f
    ldr x9, [x24]
    str x9, [x22]
    mov x0, #0
    b .uras_ret

25: cbnz x26, 30f
    // 0 matches
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #0
    add x4, sp, #128
    bl u_describe_acc_items
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_ac_nomat1
    mov x10, #u_e_ac_nomat1_len
    stp x9, x10, [x0]
    ldp x9, x10, [x19, #UAS_VAL]
    stp x9, x10, [x0, #16]
    ADDR x9, u_e_ac_nomat2
    mov x10, #u_e_ac_nomat2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #48]
    mov x1, #4
    mov x2, x23
    bl u_cat
    mov x0, #1
    b .uras_ret

30: // >= 2 matches (ambiguous)
    mov x0, x20
    mov x1, x21
    mov x2, x24
    mov x3, x26
    add x4, sp, #128
    bl u_describe_acc_items
    mov x0, x26
    add x1, sp, #112
    bl u_u64_str
    mov x0, #(6 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_ac_amb1
    mov x10, #u_e_ac_amb1_len
    stp x9, x10, [x0]
    ldp x9, x10, [x19, #UAS_VAL]
    stp x9, x10, [x0, #16]
    ADDR x9, u_e_ac_amb2
    mov x10, #u_e_ac_amb2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0, #48]
    ADDR x9, u_e_ac_amb3
    mov x10, #u_e_ac_amb3_len
    stp x9, x10, [x0, #64]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #80]
    mov x1, #6
    mov x2, x23
    bl u_cat
    mov x0, #1
    b .uras_ret

.uras_not_mine:
    mov x0, #NOT_MINE
.uras_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_edit_checklist(x0 = U_CTX *ctx, x1 = U_TGT *tgt, x2 = const STR *old_ac, x3 = uint64_t bullet):
// Computes UT_NEW_AC & UT_ACC_CHANGED from UT_CHK_NUMS, UT_UNCHK_NUMS, and UE_ADD_AC_LIST.
.p2align 2
u_edit_checklist:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR shown
    // [sp, #112..135] = U_TASK tmp (24)
    // [sp, #136..151] = STR marked
    // [sp, #152..159] = bullet (u64)
    // [sp, #160..167] = old_ac STR *
    // [sp, #168..175] = cur_at (1-based task idx)
    mov x19, x0                     // ctx
    mov x20, x1                     // tgt
    str x2, [sp, #160]
    str x3, [sp, #152]
    ldp x21, x22, [x2]              // old.p, old.n

    // Pass 1: mark checked/unchecked into arena buffer (at most old.n + 16 bytes, since [x]/[ ] is 1 byte <= old mark)
    add x0, x22, #16
    bl SYM(arena_alloc)
    mov x23, x0                     // dst_base
    mov x24, x0                     // dst_cur
    mov x25, x21                    // src_cur
    add x26, x21, x22               // src_end
    mov x27, #0                     // fence
    mov x9, #1
    str x9, [sp, #168]              // at = 1

1:  cmp x25, x26
    b.hs 15f
    mov x0, x25
    sub x1, x26, x25
    bl SYM(k_line)
    mov x28, x0                     // line_len
    mov x0, x25
    mov x1, x28
    add x2, sp, #96
    bl u_line_shown

    // Check fence / task
    cbz x27, 2f
    ldp x0, x1, [sp, #96]
    mov x2, x27
    bl u_is_closing_fence
    cbz x0, 8f                      // copy verbatim
    mov x27, #0
    b 8f
2:  ldp x0, x1, [sp, #96]
    bl u_is_opening_fence
    cbz x0, 3f
    mov x27, x0
    b 8f
3:  ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl u_task_of
    cbz x0, 8f

    // It's a task at index [sp, #168]! Check if we need to flip its mark
    ldr x9, [sp, #168]
    add x10, x9, #1
    str x10, [sp, #168]
    ldr x11, [sp, #(112 + UTK_DONE)]
    cbnz x11, 4f
    // Currently unchecked: check if in UT_CHK_NUMS
    ldp x0, x1, [x20, #UT_CHK_NUMS]
    mov x2, x9
    bl u_u64_has
    cbz x0, 8f
    mov w12, #'x'
    b 5f
4:  // Currently checked: check if in UT_UNCHK_NUMS
    ldp x0, x1, [x20, #UT_UNCHK_NUMS]
    mov x2, x9
    bl u_u64_has
    cbz x0, 8f
    mov w12, #' '

5:  // Copy line up to '[', write '[' + w12, skip to ']', copy rest!
    mov x9, #0
50: cmp x9, x28
    b.hs 9f
    ldrb w10, [x25, x9]
    strb w10, [x24], #1
    add x9, x9, #1
    cmp w10, #'['
    b.ne 50b
    strb w12, [x24], #1
51: cmp x9, x28
    b.hs 9f
    ldrb w10, [x25, x9]
    cmp w10, #']'
    b.eq 52f
    add x9, x9, #1
    b 51b
52: cmp x9, x28
    b.hs 9f
    ldrb w10, [x25, x9]
    strb w10, [x24], #1
    add x9, x9, #1
    b 52b

8:  // Copy line verbatim
    mov x9, #0
80: cmp x9, x28
    b.hs 9f
    ldrb w10, [x25, x9]
    strb w10, [x24], #1
    add x9, x9, #1
    b 80b

9:  add x25, x25, x28
    cmp x25, x26
    b.hs 15f
    mov w10, #10
    strb w10, [x24], #1
    add x25, x25, #1
    b 1b

15: sub x9, x24, x23
    stp x23, x9, [sp, #136]         // marked STR

    // Pass 2: --add-acceptance (with_more)
    ldr x25, [x19, #UC_EXT]
    ldp x26, x27, [x25, #UE_ADD_AC_LIST]
    cbnz x27, 20f
    // No additions -> new_ac = marked
    ldp x9, x10, [sp, #136]
    stp x9, x10, [x20, #UT_NEW_AC]
    b 50f

20: // Determine line ending: "\r\n" if marked contains "\r\n", else "\n"
    ADDR x0, u_t_crlf
    mov x1, #2
    ldp x2, x3, [sp, #136]
    bl u_contains_bytes
    mov x28, x0                     // use_crlf (0 or 1)

    // Allocate parts array: 2 + nadd * 4
    lsl x0, x27, #2
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // parts
    mov x24, #0                     // nparts

    // Check if marked is blank
    ldp x0, x1, [sp, #136]
    bl SYM(write_is_blank)
    cbz x0, 25f

    // Blank text: replace completely, no trailing ends
    mov x25, #0                     // ai
21: cmp x25, x27
    b.hs 45f
    cbz x25, 22f
    ADDR x9, u_t_crlf
    mov x10, #2
    ADDR x11, u_t_nl
    mov x12, #1
    cmp x28, #0
    csel x9, x9, x11, ne
    csel x10, x10, x12, ne
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
22: add x9, sp, #152                // pointer to bullet byte!
    mov x10, #1
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    ADDR x9, u_t_box_sp
    mov x10, #5
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x9, x26, x25, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl u_trim_utf8
    ldp x9, x10, [sp, #96]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x25, x25, #1
    b 21b

25: // Non-blank: split marked into front (before trailing \r/\n) and tail
    ldp x9, x10, [sp, #136]
    mov x11, x10                    // front_len
26: cbz x11, 27f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    cmp w13, #10
    b.eq 265f
    cmp w13, #13
    b.ne 27f
265:
    mov x11, x12
    b 26b
27: // parts[0] = front; save tail_p, tail_n in [sp, #112]
    stp x9, x11, [x23]
    mov x24, #1
    add x12, x9, x11
    sub x13, x10, x11
    stp x12, x13, [sp, #112]

    mov x25, #0
28: cmp x25, x27
    b.hs 29f
    ADDR x9, u_t_crlf
    mov x10, #2
    ADDR x11, u_t_nl
    mov x12, #1
    cmp x28, #0
    csel x9, x9, x11, ne
    csel x10, x10, x12, ne
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x9, sp, #152
    mov x10, #1
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    ADDR x9, u_t_box_sp
    mov x10, #5
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x9, x26, x25, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl u_trim_utf8
    ldp x9, x10, [sp, #96]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    add x25, x25, #1
    b 28b
29: ldp x9, x10, [sp, #112]         // trailing ends
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1

45: mov x0, x23
    mov x1, x24
    add x2, x20, #UT_NEW_AC
    bl u_cat

50: // acc_changed = (UT_NEW_AC != old_ac)
    ldp x0, x1, [x20, #UT_NEW_AC]
    ldr x9, [sp, #160]
    ldp x2, x3, [x9]
    bl u_str_eq
    eor x0, x0, #1
    str x0, [x20, #UT_ACC_CHANGED]

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ============================================================================
// SECTION 2D: --parent cycle check & link updates (S31.4, cycles.rt)
// ============================================================================

// u_is_parent_reached(x0 = const SET *set, x1 = from_idx, x2 = goal_idx) -> 0 no, 1 cycle, NOT_MINE (>500 issues).
// Arcs: blocking dep (at -> dep.target); parent-child dep (dep.target -> at).
.p2align 2
u_is_parent_reached:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = cur_marks (u8 *)
    // [sp, #104] = next_marks (u8 *)
    mov x19, x0                     // set
    mov x20, x1                     // from_idx
    mov x21, x2                     // goal_idx
    ldr x22, [x19, #S_COUNT]
    cbz x22, .uipr_no

    // Build flat arc list (from_u32, to_u32) = 8 bytes/arc
    ldr x23, [x19, #S_ISSUES]
    mov x24, #0                     // total_deps upper bound
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    mov x10, #ISSUE_SIZE
    madd x11, x9, x10, x23
    ldr w12, [x11, #I_NDEPS]
    add x24, x24, x12
    add x9, x9, #1
    b 1b
2:  cbz x24, .uipr_no
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // arcs (u32 from, u32 to)
    mov x26, #0                     // narcs
    mov x27, #0                     // at = 0..count-1
3:  cmp x27, x22
    b.hs 10f
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x23          // iss
    ldr w24, [x28, #I_NDEPS]
    mov x0, #0                      // di -> store in [sp, #96] across bl!
    str xzr, [sp, #96]
4:  ldr x9, [sp, #96]
    cmp x9, x24
    b.hs 9f
    ldr x10, [x28, #I_DEPS]
    add x10, x10, x9, lsl #7
    ldp x0, x1, [x10, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 8f
    str x0, [sp, #104]              // kind: 1=blocking, 2=parent-child
    ldr x9, [sp, #96]
    ldr x10, [x28, #I_DEPS]
    add x10, x10, x9, lsl #7
    ldp x1, x2, [x10, #D_TARGET]
    mov x0, x19
    bl SYM(set_find)
    tbnz x0, #63, 8f                // target not in set
    ldr x9, [sp, #104]
    cmp x9, #2
    b.eq 5f
    // Blocking: at -> target
    add x10, x25, x26, lsl #3
    str w27, [x10]
    str w0, [x10, #4]
    add x26, x26, #1
    b 8f
5:  // Parent-child: target -> at
    add x10, x25, x26, lsl #3
    str w0, [x10]
    str w27, [x10, #4]
    add x26, x26, #1
8:  ldr x9, [sp, #96]
    add x9, x9, #1
    str x9, [sp, #96]
    b 4b
9:  add x27, x27, #1
    b 3b

10: // Level-synchronous BFS for up to count hops
    cbz x26, .uipr_no
    mov x0, x22
    bl SYM(arena_alloc)
    str x0, [sp, #96]               // cur
    mov x0, x22
    bl SYM(arena_alloc)
    str x0, [sp, #104]              // next
    ldr x9, [sp, #96]
    mov w10, #1
    strb w10, [x9, x20]             // cur[from_idx] = 1
    // Exact br DEPENDENCY_TRAVERSAL_MAX_DEPTH = 500 hops cap
    mov x27, #500
    cmp x22, x27
    csel x27, x22, x27, lo          // remaining hops = min(S_COUNT, 500)
11: cbz x27, 20f
    ldr x9, [sp, #96]
    ldr x10, [sp, #104]
    // Copy cur -> next
    mov x11, #0
12: cmp x11, x22
    b.hs 13f
    ldrb w12, [x9, x11]
    strb w12, [x10, x11]
    add x11, x11, #1
    b 12b
13: // Relax arcs
    mov x28, #0                     // changed = 0
    mov x11, #0                     // ai
14: cmp x11, x26
    b.hs 16f
    add x12, x25, x11, lsl #3
    ldr w13, [x12]                  // from
    ldrb w14, [x9, x13]
    cbz w14, 15f
    ldr w13, [x12, #4]              // to
    ldrb w14, [x10, x13]
    cbnz w14, 15f
    mov w14, #1
    strb w14, [x10, x13]
    mov x28, #1
15: add x11, x11, #1
    b 14b
16: // Swap cur and next
    str x10, [sp, #96]
    str x9, [sp, #104]
    cbz x28, 20f
    sub x27, x27, #1
    b 11b

20: ldr x9, [sp, #96]
    ldrb w0, [x9, x21]
    b .uipr_ret

.uipr_no:
    mov x0, #0
    b .uipr_ret
.uipr_not_mine:
    mov x0, #NOT_MINE
.uipr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_parent_changed(x0 = const ISSUE *iss, x1 = is_clear, x2 = pid.p, x3 = pid.n) -> 1 if parent-child links will change.
.p2align 2
u_parent_changed:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // iss
    mov x20, x1                     // is_clear
    mov x21, x2                     // pid.p
    mov x22, x3                     // pid.n
    ldr x23, [x19, #I_DEPS]
    ldr w24, [x19, #I_NDEPS]
    mov x25, #0                     // parent_cnt
    mov x26, #0                     // has_target
    mov x0, #0                      // di
    // Wait: use stack? No, push x27/x28 or avoid extra regs? Let's keep di in x19? Wait: x19 only needed for I_DEPS/I_NDEPS!
    mov x19, #0                     // di
1:  cmp x19, x24
    b.hs 5f
    add x9, x23, x19, lsl #7
    ldp x0, x1, [x9, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2
    b.ne 4f
    add x25, x25, #1
    cbnz x20, 4f
    add x9, x23, x19, lsl #7
    ldp x0, x1, [x9, #D_TARGET]
    mov x2, x21
    mov x3, x22
    bl u_str_eq
    cbz x0, 4f
    mov x26, #1
4:  add x19, x19, #1
    b 1b
5:  cbz x20, 6f
    cmp x25, #0
    cset x0, ne
    b 9f
6:  // Changed iff !(parent_cnt == 1 && has_target == 1)
    cmp x25, #1
    b.ne 7f
    cmp x26, #1
    cset x0, ne
    b 9f
7:  mov x0, #1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// u_rewrite_parent_deps(x0 = U_CTX *ctx, x1 = ISSUE *iss):
// Strips all existing parent-child deps; if !UB_PARENT_CLEAR, appends new parent-child dep to UE_PARENT_ID.
.p2align 2
u_rewrite_parent_deps:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // ctx
    mov x20, x1                     // iss
    ldr x21, [x20, #I_DEPS]
    ldr w22, [x20, #I_NDEPS]
    add x0, x22, #1
    lsl x0, x0, #7
    bl SYM(arena_alloc)
    mov x23, x0                     // new_deps
    mov x24, #0                     // nnew
    mov x25, #0                     // di
1:  cmp x25, x22
    b.hs 4f
    add x9, x21, x25, lsl #7
    ldp x0, x1, [x9, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2
    b.eq 3f
    add x10, x21, x25, lsl #7
    add x11, x23, x24, lsl #7
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
    add x24, x24, #1
3:  add x25, x25, #1
    b 1b
4:  ldr x9, [x19, #UC_HAS]
    tbnz x9, #UB_PARENT_CLEAR, 8f
    // Append new parent-child DEP
    ldr x26, [x19, #UC_EXT]
    add x11, x23, x24, lsl #7
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x11, #D_ISSUE_ID]
    ldp x9, x10, [x26, #UE_PARENT_ID]
    stp x9, x10, [x11, #D_TARGET]
    ADDR x9, u_lit_parent_child
    mov x10, #12
    stp x9, x10, [x11, #D_TYPE]
    ldp x9, x10, [x19, #UC_NOW_STR]
    stp x9, x10, [x11, #D_CREATED_AT]
    ldp x9, x10, [x19, #UC_ACTOR]
    stp x9, x10, [x11, #D_CREATED_BY]
    stp xzr, xzr, [x11, #D_METADATA]
    stp xzr, xzr, [x11, #D_THREAD]
    ldr x9, [x19, #UC_NOW]
    ldr w10, [x19, #(UC_NOW + 8)]
    str x9, [x11, #D_CREATED_SEC]
    str w10, [x11, #D_CREATED_NS]
    add x24, x24, #1
8:  str x23, [x20, #I_DEPS]
    str w24, [x20, #I_NDEPS]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// SECTION 2E: --agent-context parser (S31.6, via jsonv.S)
// ============================================================================

// u_is_yaml_ext(x0 = p, x1 = n) -> 1 if ends with .yaml or .yml (ASCII ci). Leaf.
.p2align 2
u_is_yaml_ext:
    cmp x1, #4
    b.lo 9f
    sub x2, x1, #4
    ldrb w3, [x0, x2]
    cmp w3, #'.'
    b.ne 1f
    add x4, x0, x2
    ldrb w3, [x4, #1]
    orr w3, w3, #0x20
    cmp w3, #'y'
    b.ne 1f
    ldrb w3, [x4, #2]
    orr w3, w3, #0x20
    cmp w3, #'m'
    b.ne 1f
    ldrb w3, [x4, #3]
    orr w3, w3, #0x20
    cmp w3, #'l'
    b.eq 8f
1:  cmp x1, #5
    b.lo 9f
    sub x2, x1, #5
    add x4, x0, x2
    ldrb w3, [x4]
    cmp w3, #'.'
    b.ne 9f
    ldrb w3, [x4, #1]
    orr w3, w3, #0x20
    cmp w3, #'y'
    b.ne 9f
    ldrb w3, [x4, #2]
    orr w3, w3, #0x20
    cmp w3, #'a'
    b.ne 9f
    ldrb w3, [x4, #3]
    orr w3, w3, #0x20
    cmp w3, #'m'
    b.ne 9f
    ldrb w3, [x4, #4]
    orr w3, w3, #0x20
    cmp w3, #'l'
    b.ne 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// u_parse_agent_context(x0 = U_CTX *ctx) -> 0 ok (sets UE_AGENT_CANON or UE_AGENT_HAS_ERR=1), NOT_MINE (YAML file or >10MiB).
.p2align 2
u_parse_agent_context:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR trimmed
    // [sp, #96..127]  = JSONV_ERR (32)
    // [sp, #128..143] = STR line_s / os_err
    // [sp, #144..159] = STR col_s
    // [sp, #160..207] = STR parts / scratch
    // [sp, #208..215] = read_so_far
    // [sp, #224..]    = STAT_STRUCT
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_EXT]
    ldp x0, x1, [x20, #UE_AGENT_RAW]
    add x2, sp, #80
    bl u_trim_utf8
    ldp x21, x22, [sp, #80]         // trimmed.p, trimmed.n
    cbnz x22, 1f
    // Blank -> clear agent_context
    stp xzr, xzr, [x20, #UE_AGENT_CANON]
    ldr x9, [x19, #UC_HAS]
    mov x10, #1
    lsl x10, x10, #UB_AGENT_CTX_CLEAR
    orr x9, x9, x10
    str x9, [x19, #UC_HAS]
    mov x0, #0
    b .upac_ret

1:  ldrb w9, [x21]
    cmp w9, #'@'
    b.eq .upac_file

    // Inline JSON: validate & canonicalize via jsonv.S
    mov x0, x21
    mov x1, x22
    add x2, x20, #UE_AGENT_CANON
    add x3, sp, #96                 // JSONV_ERR * (JERR_MSG already includes "at line L column C")
    bl SYM(jsonv_canonical)
    cbz x0, .upac_ok
    // Build exact CONFIG_ERROR message
    mov x0, #(3 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_actx_in1
    mov x10, #u_e_actx_in1_len
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #(96 + JERR_MSG_P)]
    stp x9, x10, [x0, #16]
    ADDR x9, u_e_actx_in2
    mov x10, #u_e_actx_in2_len
    stp x9, x10, [x0, #32]
    mov x1, #3
    add x2, x20, #UE_AGENT_ERR
    bl u_cat
    mov x9, #1
    str x9, [x20, #UE_AGENT_HAS_ERR]
    mov x0, #0
    b .upac_ret

.upac_file:
    // @path: mark UH_AGENT_CTX_FILE, read file from CWD
    ldr x9, [x19, #UC_HAS]
    orr x9, x9, #UH_AGENT_CTX_FILE
    str x9, [x19, #UC_HAS]
    add x21, x21, #1                // path.p
    sub x22, x22, #1                // path.n
    // NUL-terminate path in arena
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // path C str
    mov x9, #0
2:  cmp x9, x22
    b.hs 3f
    ldrb w10, [x21, x9]
    strb w10, [x23, x9]
    add x9, x9, #1
    b 2b
3:  strb wzr, [x23, x22]

    mov x0, x23
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .upac_file_io
    mov x24, x0                     // fd
    add x1, sp, #224
    bl SYM(sys_fstat)
    tbnz x0, #63, .upac_close_io
    add x9, sp, #224
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #U_S_IFMT
    cmp w10, #U_S_IFREG
    b.ne .upac_close_not_mine
    ldr x25, [x9, #STAT_SIZE_OFF]
    movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x25, x9
    b.hi .upac_close_not_mine
    cbz x25, 6f
    add x0, x25, #16
    bl SYM(arena_alloc)
    mov x26, x0                     // file buf
    str xzr, [sp, #208]
4:  ldr x9, [sp, #208]
    sub x2, x25, x9
    cbz x2, 5f
    mov x0, x24
    add x1, x26, x9
    bl SYM(sys_read)
    tbnz x0, #63, .upac_close_io
    cbz x0, 5f
    ldr x9, [sp, #208]
    add x9, x9, x0
    str x9, [sp, #208]
    b 4b
5:  mov x0, x24
    bl SYM(sys_close)
    ldr x25, [sp, #208]
    b 7f
6:  mov x0, x24
    bl SYM(sys_close)
    mov x26, #0
    mov x25, #0

7:  // Validate UTF-8
    cbz x25, 8f
    mov x0, x26
    mov x1, x25
    bl SYM(k_utf8)
    cbnz x0, 8f
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_actx_f1
    mov x10, #u_e_actx_f1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, u_e_actx_f2
    mov x10, #u_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ADDR x9, u_e_actx_utf8
    mov x10, #u_e_actx_utf8_len
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #UE_AGENT_ERR
    bl u_cat
    mov x9, #1
    str x9, [x20, #UE_AGENT_HAS_ERR]
    mov x0, #0
    b .upac_ret

8:  // Check YAML extension -> YAML-to-JSON via yaml_json.S
    mov x0, x21
    mov x1, x22
    bl u_is_yaml_ext
    cbz x0, 9f
    mov x0, x26
    mov x1, x25
    add x2, sp, #128                // the JSON, or what is wrong
    bl SYM(yaml_json)
    tbnz x0, #63, .upac_not_mine
    cbnz x0, 81f
    ldp x9, x10, [sp, #128]
    add x11, x20, #UE_AGENT_CANON
    stp x9, x10, [x11]
    b .upac_ok
81: mov x25, x0
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_actx_fy1
    mov x10, #u_e_actx_fy1_len
    cmp x25, #1
    b.eq 82f
    ADDR x9, u_e_actx_fy2
    mov x10, #u_e_actx_fy2_len
82: stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, u_e_actx_f2
    mov x10, #u_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #UE_AGENT_ERR
    bl u_cat
    mov x9, #1
    str x9, [x20, #UE_AGENT_HAS_ERR]
    mov x0, #0
    b .upac_ret

9:  // JSON file: canonicalize via jsonv.S
    mov x0, x26
    mov x1, x25
    add x2, x20, #UE_AGENT_CANON
    add x3, sp, #96
    bl SYM(jsonv_canonical)
    cbz x0, .upac_ok

    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_actx_fj1
    mov x10, #u_e_actx_fj1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, u_e_actx_f2
    mov x10, #u_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #(96 + JERR_MSG_P)]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #UE_AGENT_ERR
    bl u_cat
    mov x9, #1
    str x9, [x20, #UE_AGENT_HAS_ERR]
    mov x0, #0
    b .upac_ret

.upac_close_io:
    mov x25, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x25
.upac_file_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .upac_not_mine
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, u_e_actx_f1
    mov x10, #u_e_actx_f1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, u_e_actx_f2
    mov x10, #u_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #UE_AGENT_ERR
    bl u_cat
    mov x9, #1
    str x9, [x20, #UE_AGENT_HAS_ERR]
    mov x0, #0
    b .upac_ret

.upac_close_not_mine:
    mov x0, x24
    bl SYM(sys_close)
.upac_not_mine:
    mov x0, #NOT_MINE
    b .upac_ret
.upac_ok:
    mov x0, #0
.upac_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// ============================================================================
// SECTION 2F: Whitespace check & comment helpers
// ============================================================================

// u_has_white(x0 = p, x1 = n) -> x0 = 1 if any Unicode White_Space in p[0..n).
.p2align 2
u_has_white:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, x0, x1
1:  cmp x19, x20
    b.hs 9f
    mov x0, x19
    mov x1, x20
    bl SYM(white)
    cbnz x0, 8f
    add x19, x19, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_max_comment_id(x0 = const SET *set) -> x0 = highest C_NUMBER across all issues in set (0 if none). Leaf.
.p2align 2
u_max_comment_id:
    ldp x1, x2, [x0, #S_ISSUES]
    mov x0, #0
1:  cbz x2, 4f
    ldr x3, [x1, #I_COMMENTS]
    ldr w4, [x1, #I_NCOMMENTS]
2:  cbz w4, 3f
    ldr x5, [x3, #C_NUMBER]
    cmp x5, x0
    csel x0, x5, x0, hi
    add x3, x3, #COMMENT_SIZE
    sub w4, w4, #1
    b 2b
3:  add x1, x1, #ISSUE_SIZE
    sub x2, x2, #1
    b 1b
4:  ret

// u_append_comment(x0 = ISSUE *iss, x1 = const COMMENT *cmt): arena-appends *cmt to iss->comments.
.p2align 2
u_append_comment:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // iss
    mov x20, x1                     // cmt
    ldr w21, [x19, #I_NCOMMENTS]
    add w22, w21, #1
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #0
    mov x11, #COMMENT_SIZE
    mul x12, x21, x11
1:  cmp x10, x12
    b.hs 2f
    add x13, x9, x10
    ldp q0, q1, [x13]
    add x14, x0, x10
    stp q0, q1, [x14]
    add x10, x10, #32
    b 1b
2:  add x14, x0, x12
    ldp q0, q1, [x20]
    ldp q2, q3, [x20, #32]
    ldp q4, q5, [x20, #64]
    stp q0, q1, [x14]
    stp q2, q3, [x14, #32]
    stp q4, q5, [x14, #64]
    str x0, [x19, #I_COMMENTS]
    str w22, [x19, #I_NCOMMENTS]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 3: File readers (--description-file, last-touched) & DB/env checks
// ============================================================================

// u_read_desc_file(x0 = const char *path, x1 = STR *out, x2 = STR *err_msg_out) -> 0 ok, 1 validation error, NOT_MINE >10MiB.
.p2align 2
u_read_desc_file:
    stp x29, x30, [sp, #-(144 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..127] = STR parts[4] for error formatting
    // [sp, #128..143] = STR os_err
    // [sp, #144..] = STAT_STRUCT
    mov x19, x0                     // path
    mov x20, x1                     // out
    mov x21, x2                     // err_msg_out
    stp xzr, xzr, [x20]
    stp xzr, xzr, [x21]

    // Check "-" (stdin)
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne .urdf_disk
    ldrb w9, [x19, #1]
    cbnz w9, .urdf_disk

    movz x0, #0x0010
    movk x0, #0x00a0, lsl #16       // 10MiB + 16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    movz x24, #0x0001
    movk x24, #0x00a0, lsl #16      // MOST_TEXT + 1
1:  sub x2, x24, x23
    cbz x2, .urdf_not_mine
    mov x0, #0
    add x1, x22, x23
    bl SYM(sys_read)
    tbnz x0, #63, .urdf_stdin_io
    cbz x0, 2f
    add x23, x23, x0
    b 1b
2:  movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x23, x9
    b.hi .urdf_not_mine
    cbz x23, .urdf_ok
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbnz x0, .urdf_ok
    ADDR x9, u_e_df_stdin_utf8
    mov x10, #u_e_df_stdin_utf8_len
    stp x9, x10, [x21]
    mov x0, #1
    b .urdf_ret

.urdf_stdin_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .urdf_not_mine
    ADDR x9, u_e_df_stdin_io
    mov x10, #u_e_df_stdin_io_len
    stp x9, x10, [sp, #64]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #80]
    add x0, sp, #64
    mov x1, #2
    mov x2, x21
    bl u_cat
    mov x0, #1
    b .urdf_ret

.urdf_disk:
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .urdf_file_io
    mov x24, x0                     // fd
    add x1, sp, #144
    bl SYM(sys_fstat)
    tbnz x0, #63, .urdf_close_io
    add x9, sp, #144
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #U_S_IFMT
    cmp w10, #U_S_IFDIR
    b.ne 25f
    mov x0, #-21                    // -EISDIR
    b .urdf_close_io
25: cmp w10, #U_S_IFREG
    b.ne .urdf_close_not_mine
    ldr x23, [x9, #STAT_SIZE_OFF]
    movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x23, x9
    b.hi .urdf_close_not_mine
    cbz x23, 5f
    add x0, x23, #16
    bl SYM(arena_alloc)
    mov x22, x0
    str xzr, [sp, #128]
3:  ldr x9, [sp, #128]
    sub x2, x23, x9
    cbz x2, 4f
    mov x0, x24
    add x1, x22, x9
    bl SYM(sys_read)
    tbnz x0, #63, .urdf_close_io
    cbz x0, 4f
    ldr x9, [sp, #128]
    add x9, x9, x0
    str x9, [sp, #128]
    b 3b
4:  mov x0, x24
    bl SYM(sys_close)
    ldr x23, [sp, #128]
    cbz x23, .urdf_ok
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbnz x0, .urdf_ok
    // Invalid UTF-8 in file
    mov x0, x19
    bl u_c_len
    mov x1, x0
    mov x0, x19
    mov x2, x21
    bl SYM(text_lossy)
    ldp x19, x24, [x21]
    ADDR x9, u_e_df_file1
    mov x10, #u_e_df_file1_len
    stp x9, x10, [sp, #64]
    stp x19, x24, [sp, #80]
    ADDR x9, u_e_df_file_utf8
    mov x10, #u_e_df_file_utf8_len
    stp x9, x10, [sp, #96]
    add x0, sp, #64
    mov x1, #3
    mov x2, x21
    bl u_cat
    mov x0, #1
    b .urdf_ret

5:  mov x0, x24
    bl SYM(sys_close)
    mov x22, #0
    mov x23, #0
.urdf_ok:
    stp x22, x23, [x20]
    mov x0, #0
    b .urdf_ret

.urdf_close_io:
    mov x22, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x22
.urdf_file_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .urdf_not_mine
    mov x0, x19
    bl u_c_len
    mov x1, x0
    mov x0, x19
    mov x2, x21
    bl SYM(text_lossy)
    ldp x19, x24, [x21]
    ADDR x9, u_e_df_file1
    mov x10, #u_e_df_file1_len
    stp x9, x10, [sp, #64]
    stp x19, x24, [sp, #80]
    ADDR x9, u_e_df_file2
    mov x10, #u_e_df_file2_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #112]
    add x0, sp, #64
    mov x1, #4
    mov x2, x21
    bl u_cat
    mov x0, #1
    b .urdf_ret

.urdf_close_not_mine:
    mov x0, x24
    bl SYM(sys_close)
.urdf_not_mine:
    mov x0, #NOT_MINE
.urdf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(144 + STAT_STRUCT)
    ret

// u_rfc_2d(x0 = p, x1 = at) -> the number that two digits at p + at make, or -1 if one of them is none. Leaf.
.p2align 2
u_rfc_2d:
    add x0, x0, x1
    ldrb w9, [x0]
    ldrb w10, [x0, #1]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 9f
    mov w11, #10
    madd w0, w9, w11, w10
    ret
9:  mov x0, #-1
    ret

// u_chrono_rfc3339_err(x0 = p, x1 = n, x2 = STR *out) -> 0 and what chrono 0.4.45 says of a text that its parse_rfc3339 doesn't take, or NOT_MINE where it takes it
//   x19 p  x20 n  x21 out  x22 where  x23 month, then the hours of the zone  x24 year, then 1: the time of day is out of range
.p2align 2
u_chrono_rfc3339_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x20, #19                    // so many come first, all at once
    b.lo .ucr_prem
    mov x1, #0
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    mov x24, #100
    mul x24, x24, x0
    mov x0, x19
    mov x1, #2
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    add x24, x24, x0
    ldrb w9, [x19, #4]
    cmp w9, #'-'
    b.ne .ucr_inv
    mov x0, x19
    mov x1, #5
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    mov x23, x0
    ldrb w9, [x19, #7]
    cmp w9, #'-'
    b.ne .ucr_inv
    mov x0, x19
    mov x1, #8
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    cbz x0, .ucr_oor                // the day, and how many there are
    cbz x23, .ucr_oor
    cmp x23, #12
    b.hi .ucr_oor
    mov x9, #31
    cmp x23, #2
    b.ne 1f
    mov x9, #28
    tst x24, #3
    b.ne 2f
    mov x10, #100
    udiv x11, x24, x10
    msub x10, x11, x10, x24
    cbnz x10, 11f
    tst x11, #3
    b.ne 2f
11: mov x9, #29
    b 2f
1:  cmp x23, #4
    b.eq 12f
    cmp x23, #6
    b.eq 12f
    cmp x23, #9
    b.eq 12f
    cmp x23, #11
    b.ne 2f
12: mov x9, #30
2:  cmp x0, x9
    b.hi .ucr_oor
    ldrb w9, [x19, #10]
    cmp w9, #'T'
    b.eq 3f
    cmp w9, #'t'
    b.eq 3f
    cmp w9, #' '
    b.ne .ucr_inv
3:  mov x24, #0                     // from here on 1: the time is out of range, which it says behind the fraction
    mov x0, x19
    mov x1, #11
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    cmp x0, #23
    cset x24, hi
    ldrb w9, [x19, #13]
    cmp w9, #':'
    b.ne .ucr_inv
    mov x0, x19
    mov x1, #14
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    cmp x0, #59
    b.ls 31f
    mov x24, #1
31: ldrb w9, [x19, #16]
    cmp w9, #':'
    b.ne .ucr_inv
    mov x0, x19
    mov x1, #17
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    cmp x0, #60
    b.ls 32f
    mov x24, #1
32: mov x22, #19
    cmp x22, x20
    b.hs 5f
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.ne 5f
    mov x22, #20
    cmp x22, x20
    b.hs .ucr_prem
    ldrb w9, [x19, x22]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi .ucr_inv
4:  add x22, x22, #1
    cmp x22, x20
    b.hs 5f
    ldrb w9, [x19, x22]
    sub w9, w9, #'0'
    cmp w9, #9
    b.ls 4b
5:  cbnz x24, .ucr_oor
    cmp x22, x20                    // the zone
    b.hs .ucr_prem
    mov x23, #0
    ldrb w9, [x19, x22]
    add x22, x22, #1
    cmp w9, #'Z'
    b.eq 6f
    cmp w9, #'z'
    b.eq 6f
    cmp w9, #'+'
    b.eq 52f
    cmp w9, #'-'
    b.eq 52f
    cmp w9, #0xe2                   // U+2212
    b.ne .ucr_inv
    add x9, x22, #2
    cmp x9, x20
    b.hi .ucr_inv
    add x9, x19, x22
    ldrb w10, [x9]
    cmp w10, #0x88
    b.ne .ucr_inv
    ldrb w10, [x9, #1]
    cmp w10, #0x92
    b.ne .ucr_inv
    add x22, x22, #2
52: sub x9, x20, x22
    cmp x9, #2
    b.lo .ucr_prem
    mov x0, x19
    mov x1, x22
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    mov x23, x0
    add x22, x22, #2
    cmp x22, x20
    b.hs .ucr_prem
    ldrb w9, [x19, x22]
    cmp w9, #':'
    b.ne .ucr_inv
    add x22, x22, #1
    sub x9, x20, x22
    cmp x9, #2
    b.lo .ucr_prem
    mov x0, x19
    mov x1, x22
    bl u_rfc_2d
    tbnz x0, #63, .ucr_inv
    cmp x0, #59
    b.hi .ucr_oor
    add x22, x22, #2
6:  cmp x22, x20
    b.lo .ucr_trail
    cmp x23, #23
    b.hi .ucr_oor
    mov x0, #NOT_MINE
    b .ucr_ret
.ucr_oor:
    ADDR x9, u_e_ch_oor
    mov x10, #u_e_ch_oor_len
    b .ucr_done
.ucr_prem:
    ADDR x9, u_e_ch_prem
    mov x10, #u_e_ch_prem_len
    b .ucr_done
.ucr_inv:
    ADDR x9, u_e_ch_inv
    mov x10, #u_e_ch_inv_len
    b .ucr_done
.ucr_trail:
    ADDR x9, u_e_ch_trail
    mov x10, #u_e_ch_trail_len
.ucr_done:
    stp x9, x10, [x21]
    mov x0, #0
.ucr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_has_policy_file(x0 = SETUP *su) -> x0 = 1 if <SU_DIR>/policy.yaml exists (or stat error != ENOENT), else 0.
.p2align 2
u_has_policy_file:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    ldp x0, x1, [x0, #SU_DIR]
    cbz x0, 8f
    ADDR x2, u_suf_policy
    bl u_join_suffix
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #32
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// u_is_terminal(x0 = p, x1 = n: a --status) -> 1 closed, 2 tombstone, 0
.p2align 2
u_is_terminal:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x2, sp, #16
    bl SYM(policy_norm_status)
    ldp x0, x1, [sp, #16]
    ADDR x2, u_lit_closed
    mov x3, #6
    bl u_str_eq
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    ADDR x2, u_lit_tombstone
    mov x3, #9
    bl u_str_eq
    lsl x0, x0, #1
9:  ldp x29, x30, [sp], #32
    ret

// u_pre_check(x0 = U_CTX *) -> 0 or NOT_MINE: what is wrong with the line itself, before any issue is looked at (UC_PRE_ERR_*; it is said under the
// locks, so that their files are br's). Without ids the one touched last comes into UC_RAW_IDS
//   x19 ctx  x20 values  x21 LINE  x22 UC_HAS  x23 SETUP  [sp, #96] id, [sp, #112] actor, [sp, #128] STR[3]
.p2align 2
u_pre_check:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, 90f
    ldr x20, [x19, #UC_VALS]
    add x21, x20, #UV_LINE
    ldr x22, [x19, #UC_HAS]
    add x23, x20, #UV_SETUP

    // 0a. --status closed / tombstone (check raw normalized status even alongside --claim!)
    tbz x22, #UB_STATUS, 40f
    ldp x0, x1, [x20, #UV_STATUS]
    bl u_is_terminal
    cbz x0, 40f
    cmp x0, #1
    b.ne 36f
    mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_status
    str x9, [x19, #UC_PRE_ERR_FIELD]
    ADDR x9, u_e_closed
    mov x10, #u_e_closed_len
    stp x9, x10, [x19, #UC_PRE_ERR_MSG]
    b 90f
36: mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_status
    str x9, [x19, #UC_PRE_ERR_FIELD]
    ADDR x9, u_e_tombstone_st
    mov x10, #u_e_tombstone_st_len
    stp x9, x10, [x19, #UC_PRE_ERR_MSG]
    b 90f

40: // 0b. --description-file (read from CWD or stdin "-")
    ldr x0, [x20, #UV_DESC_FILE]
    cbz x0, 42f
    tbnz x22, #UB_DESC, 42f         // it has been read
    add x1, x20, #UV_DESC
    add x2, x19, #UC_PRE_ERR_MSG
    bl u_read_desc_file
    cmn x0, #1
    b.eq 95f
    cbz x0, 41f
    mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_desc_file
    str x9, [x19, #UC_PRE_ERR_FIELD]
    b 90f
41: orr x22, x22, #UH_DESC
    str x22, [x19, #UC_HAS]

42: // 0b2. --if-unchanged with >1 raw positional IDs (Step 0 error under HOLD_TWO!)
    ldr w24, [x21, #L_NWORDS]
    tbz x22, #UB_IF_UNCHANGED, 420f
    cmp w24, #1
    b.ls 420f
    mov x0, x24
    add x1, sp, #96
    bl u_u64_str
    ADDR x9, u_e_ifu_raw1
    mov x10, #u_e_ifu_raw1_len
    stp x9, x10, [sp, #128]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #144]
    ADDR x9, u_e_ifu_raw2
    mov x10, #u_e_ifu_raw2_len
    stp x9, x10, [sp, #160]
    add x0, sp, #128
    mov x1, #3
    add x2, x19, #UC_PRE_ERR_MSG
    bl u_cat
    mov x9, #2
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_if_unchanged
    str x9, [x19, #UC_PRE_ERR_FIELD]
    ADDR x9, u_e_ifu_hint
    mov x10, #u_e_ifu_hint_len
    stp x9, x10, [x19, #UC_PRE_ERR_HINT]
    b 90f

420: // 0c. Positional IDs (or last-touched if L_NWORDS == 0)
    cbnz w24, 90f
    // Id-less mode: read .beads/last-touched (S14.1)
    mov x0, x23
    add x1, sp, #96                 // lt_id
    add x2, sp, #112                // lt_actor
    bl SYM(touched_read)
    ldp x25, x26, [sp, #96]
    cbnz x26, 421f
    mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_ids
    str x9, [x19, #UC_PRE_ERR_FIELD]
    ADDR x9, u_e_no_ids
    mov x10, #u_e_no_ids_len
    stp x9, x10, [x19, #UC_PRE_ERR_MSG]
    b 90f
421:
    // Refused under --json / toon
    tbz x22, #UB_IS_JSON, 422f
    ADDR x9, u_e_noid_json1
    mov x10, #u_e_noid_json1_len
    stp x9, x10, [sp, #128]
    stp x25, x26, [sp, #144]
    ADDR x9, u_e_noid_json2
    mov x10, #u_e_noid_json2_len
    stp x9, x10, [sp, #160]
    add x0, sp, #128
    mov x1, #3
    add x2, x19, #UC_PRE_ERR_MSG
    bl u_cat
    mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_ids
    str x9, [x19, #UC_PRE_ERR_FIELD]
    b 90f
422:
    // Check recorded actor vs process actor
    ldp x0, x1, [sp, #112]          // lt_actor
    cbz x1, 423f
    ldp x2, x3, [x19, #UC_ACTOR]
    bl u_str_eq
    cbnz x0, 423f
    mov x0, #(7 * 16)
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x9, u_e_noid_act1
    mov x10, #u_e_noid_act1_len
    stp x9, x10, [x27]
    stp x25, x26, [x27, #16]
    ADDR x9, u_e_noid_act2
    mov x10, #u_e_noid_act2_len
    stp x9, x10, [x27, #32]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x27, #48]
    ADDR x9, u_e_noid_act3
    mov x10, #u_e_noid_act3_len
    stp x9, x10, [x27, #64]
    ldp x9, x10, [x19, #UC_ACTOR]
    stp x9, x10, [x27, #80]
    ADDR x9, u_e_noid_act4
    mov x10, #u_e_noid_act4_len
    stp x9, x10, [x27, #96]
    mov x0, x27
    mov x1, #7
    add x2, x19, #UC_PRE_ERR_MSG
    bl u_cat
    mov x9, #1
    str x9, [x19, #UC_PRE_ERR_KIND]
    ADDR x9, u_f_ids
    str x9, [x19, #UC_PRE_ERR_FIELD]
    b 90f
423:
    mov x0, #16
    bl SYM(arena_alloc)
    stp x25, x26, [x0]
    mov x9, #1
    stp x0, x9, [x19, #UC_RAW_IDS]
    b 90f

90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// u_own(x0 = SETUP *, x1 = U_CTX *) -> 0, a status with br's error said, or NOT_MINE (setup_words)
.p2align 2
u_own:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x1, [x19, #UC_VALS]
    add x1, x1, #UV_LINE
    add x2, x19, #UC_ACTOR
    bl SYM(write_actor)
    cbnz x0, 8f
    mov x0, x19
    bl u_pre_check
    cbnz x0, 8f
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbz x9, 9f
    ldr x0, [x19, #UC_PRE_ERR_FIELD]
    ldp x1, x2, [x19, #UC_PRE_ERR_MSG]
    cmp x9, #2
    b.eq 5f
    bl SYM(error_validation)
    b 9f
5:  add x3, x19, #UC_PRE_ERR_HINT
    bl SYM(error_validation_hint)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// u_open_setup(x0 = U_CTX *ctx) -> 0 or NOT_MINE.
// Calls setup_open first to preserve all CTX_FAULT diagnostics; if policy_setup_compat refused a valid policy.yaml,
// falls back to setup_open_base and verifies routes.jsonl has no external targets (or id-less with routes).
.p2align 2
u_open_setup:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]      = ROUTES *rt
    // [sp, #72..87]  = STR word
    // [sp, #88..103] = STR target_dir
    // [sp, #104]     = u64 is_local
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_VALS]
    ADDR x0, u_own
    mov x1, x19
    bl SYM(setup_words)
    add x0, x20, #UV_SETUP
    bl SYM(setup_open)
    cbz x0, 80f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 0f
    // With --no-db `br` looks at --status before anything else: a broken policy.yaml doesn't matter then
    ldr x9, [x19, #UC_HAS]
    tbz x9, #UB_STATUS, 95f
    bl SYM(setup_no_db)
    cbz x0, 95f
    ldp x0, x1, [x20, #UV_STATUS]
    bl u_is_terminal
    cbz x0, 95f
    add x0, x20, #UV_SETUP
    mov x1, #0
    bl SYM(policy_load_quiet)
    cmp x0, #1
    b.ne 95f
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
0:  add x0, x20, #UV_SETUP
    bl SYM(setup_open_base)
    cbnz x0, 95f
    str xzr, [sp, #64]
    add x0, x20, #UV_SETUP
    add x1, sp, #64
    bl SYM(routes_load)
    cbnz x0, 95f
    ldr x21, [sp, #64]              // rt
    cbz x21, 80f
    ldr w22, [x20, #(UV_LINE + L_NWORDS)]
    cbnz w22, 0f
    add x0, x20, #UV_SETUP
    bl SYM(routes_touched)
    cbz x0, 80f
    b 2f
0:
    ldr x23, [x20, #(UV_LINE + L_WORDS)]
    mov x24, #0
1:  cmp x24, x22
    b.hs 80f
    ldr x0, [x23, x24, lsl #3]
    str x0, [sp, #72]
    bl u_c_len
    str x0, [sp, #80]
    mov x0, x21
    add x1, sp, #72
    add x2, sp, #88
    add x3, sp, #104
    bl SYM(routes_resolve_one)
    cbnz x0, 95f
    ldr x9, [sp, #104]
    cbz x9, 2f
    add x24, x24, #1
    b 1b
2:  mov x9, #1
    str x9, [x19, #UC_ELSEWHERE]
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// u_master_tbl_cb(x0 = const DB_ROW *row, x1 = { STR name; uint32_t root; } *st) -> 1 when table found.
.p2align 2
u_master_tbl_cb:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 0b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, u_s_table
    mov x3, #5
    bl u_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x19, #0]
    bl u_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19, #16]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// u_table_nonempty(x0 = const DB *db, x1 = tbl_p, x2 = tbl_n) -> 0 (absent/empty), 1 (non-empty), NOT_MINE (err).
.p2align 2
u_table_nonempty:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR name
    // [sp, #48..51] = u32 root
    mov x19, x0
    cbz x19, 80f
    stp x1, x2, [sp, #32]
    str wzr, [sp, #48]
    mov w1, #1
    ADDR x2, u_master_tbl_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr w1, [sp, #48]
    cbz w1, 80f
    mov x0, x19
    ADDR x2, u_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_check_policy_early(x0 = U_CTX *ctx) -> 0 ok, >0 emitted validation error, or NOT_MINE.
// Runs right after Step 3 (before Steps 4-11), matching update.rs: policy_validate_status + policy_check_transition.
.p2align 2
u_check_policy_early:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR from_st
    // [sp, #80..95] = STR prosp_type
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x20, x9
    b.eq 80f
    ldr x9, [x19, #UC_EXT]
    ldr x21, [x9, #UE_POLICY]
    cbz x21, 80f

    // 1. Validate target status against workflow.strict + statuses
    mov x0, x21
    ldp x1, x2, [x19, #UC_STATUS_NORM]
    bl SYM(policy_validate_status)
    cbnz x0, 99f

    // 2. Check transition graph + class_transitions for each target whose status changes
    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    mov x24, #0
1:  cmp x24, x22
    b.hs 80f
    mov x9, #UT_SIZE
    madd x10, x24, x9, x23
    ldr x11, [x10, #UT_SET_IDX]
    ldr x12, [x19, #UC_SET]
    ldr x12, [x12, #S_ISSUES]
    mov x13, #ISSUE_SIZE
    madd x14, x11, x13, x12         // iss
    str x14, [sp, #96]
    mov x0, x14
    mov x1, #I_STATUS
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x19, #UC_STATUS_NORM]
    bl u_str_eq
    cbnz x0, 5f                     // same status -> skip graph check

    // Prospective type: UC_TYPE_NORM if UB_TYPE, else iss->I_TYPE (default "task")
    tbz x20, #UB_TYPE, 2f
    ldp x9, x10, [x19, #UC_TYPE_NORM]
    stp x9, x10, [sp, #80]
    b 3f
2:  ldr x0, [sp, #96]
    mov x1, #I_TYPE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 95f
    ldr x10, [sp, #88]
    cbnz x10, 3f
    ADDR x9, u_s_task
    mov x10, #4
    stp x9, x10, [sp, #80]
3:  mov x0, x21
    add x1, sp, #64                 // from
    add x2, x19, #UC_STATUS_NORM    // to
    add x3, sp, #80                 // type
    bl SYM(policy_check_transition)
    cbnz x0, 99f
5:  add x24, x24, #1
    b 1b

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_check_policy_late(x0 = U_CTX *ctx) -> 0 ok, >0 emitted policy/capacity error, or NOT_MINE.
// Runs right after Step 12b (same-status transition-comment check), before Step 12c comment/IssueValidator:
// checks policy_check_move (required_fields + gates) on prospective post-update issue state, then policy_check_capacity
// (storing soft-limit warnings into ext->UE_CAP_WARNS / UE_NCAP_WARNS).
.p2align 2
u_check_policy_late:
    sub sp, sp, #592
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = POLICY_MOVE_CTX (192B)
    // [sp, #288..375] = POLICY_CAP_INFO (88B)
    // [sp, #376..487] = POLICY_CAP_CTX (112B)
    // [sp, #488..495] = pm_flags / nmoves (u64)
    // [sp, #496..559] = STR attr4[4] (64B)
    // [sp, #560..591] = { occ, nocc, ex, nex } (32B)
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x20, x9
    b.eq 80f
    ldr x21, [x19, #UC_EXT]
    ldr x22, [x21, #UE_POLICY]
    cbz x22, 80f

    // Detect DB gate_result_history rows if workflow.gates non-empty; always check same-status --transition-comment per target!
    mov x23, #PMF_CHECK_SAME_COMMENT
    mov x0, x22
    bl SYM(policy_has_gates)
    cbz x0, 1f
    ldr x0, [x21, #UE_DB]
    cbz x0, 1f
    ADDR x1, u_s_ghist
    mov x2, #19
    bl u_table_nonempty
    tbnz x0, #63, 95f
    cbz x0, 1f
    orr x23, x23, #PMF_HAS_DB_GATE_HISTORY
1:  str x23, [sp, #488]
    ldr x0, [x21, #UE_DB]
    bl SYM(policy_results_in)

    // ---- Pass 1: policy_check_move on every atomic moving target ----
    ldr x24, [x19, #UC_NTARGETS]
    ldr x25, [x19, #UC_TARGETS]
    mov x26, #0                     // ti
10: cmp x26, x24
    b.hs 40f
    mov x9, #UT_SIZE
    madd x27, x26, x9, x25          // tgt
    ldr x9, [x27, #UT_IS_ATOMIC]
    cbz x9, 39f
    ldr x10, [x27, #UT_SET_IDX]
    ldr x11, [x19, #UC_SET]
    ldr x11, [x11, #S_ISSUES]
    mov x12, #ISSUE_SIZE
    madd x28, x10, x12, x11         // iss

    // Zero POLICY_MOVE_CTX at [sp, #96..287]
    add x9, sp, #96
    mov x10, #0
11: add x11, x9, x10
    stp xzr, xzr, [x11]
    add x10, x10, #16
    cmp x10, #PMC_SIZE
    b.lo 11b

    ldp x9, x10, [x27, #UT_ID]
    stp x9, x10, [sp, #(96 + PMC_ID)]
    mov x0, x28
    mov x1, #I_STATUS
    add x2, sp, #(96 + PMC_FROM)
    bl SYM(issue_text)
    cbnz x0, 95f

    ldp x9, x10, [x19, #UC_STATUS_NORM]
    stp x9, x10, [sp, #(96 + PMC_TO)]

    // Prospective type
    tbz x20, #UB_TYPE, 12f
    ldp x9, x10, [x19, #UC_TYPE_NORM]
    stp x9, x10, [sp, #(96 + PMC_TYPE)]
    b 13f
12: mov x0, x28
    mov x1, #I_TYPE
    add x2, sp, #(96 + PMC_TYPE)
    bl SYM(issue_text)
    cbnz x0, 95f

13: // Prospective acceptance_criteria: UT_ACC_CHANGED -> UT_NEW_AC; else UB_AC -> UV_AC; else iss->I_ACCEPTANCE
    ldr x9, [x27, #UT_ACC_CHANGED]
    cbz x9, 14f
    ldp x9, x10, [x27, #UT_NEW_AC]
    stp x9, x10, [sp, #(96 + PMC_ACCEPT)]
    b 16f
14: tbz x20, #UB_AC, 15f
    ldr x9, [x19, #UC_VALS]
    ldp x9, x10, [x9, #UV_AC]
    stp x9, x10, [sp, #(96 + PMC_ACCEPT)]
    b 16f
15: mov x0, x28
    mov x1, #I_ACCEPTANCE
    add x2, sp, #(96 + PMC_ACCEPT)
    bl SYM(issue_text)
    cbnz x0, 95f

16: // Prospective prerequisites
    tbz x20, #UB_PREREQ, 17f
    ldr x9, [x19, #UC_VALS]
    ldp x9, x10, [x9, #UV_PREREQ]
    stp x9, x10, [sp, #(96 + PMC_PREREQ)]
    b 18f
17: mov x0, x28
    mov x1, #I_PREREQUISITES
    add x2, sp, #(96 + PMC_PREREQ)
    bl SYM(issue_text)
    cbnz x0, 95f

18: // Prospective description
    tbz x20, #UB_DESC, 19f
    ldr x9, [x19, #UC_VALS]
    ldp x9, x10, [x9, #UV_DESC]
    stp x9, x10, [sp, #(96 + PMC_DESC)]
    b 20f
19: mov x0, x28
    mov x1, #I_DESCRIPTION
    add x2, sp, #(96 + PMC_DESC)
    bl SYM(issue_text)
    cbnz x0, 95f

20: // Prospective design
    tbz x20, #UB_DESIGN, 21f
    ldr x9, [x19, #UC_VALS]
    ldp x9, x10, [x9, #UV_DESIGN]
    stp x9, x10, [sp, #(96 + PMC_DESIGN)]
    b 22f
21: mov x0, x28
    mov x1, #I_DESIGN
    add x2, sp, #(96 + PMC_DESIGN)
    bl SYM(issue_text)
    cbnz x0, 95f

22: // Prospective notes: UT_NOTES_APPLIED -> UT_NEW_NOTES; else UB_NOTES -> UV_NOTES; else iss->I_NOTES
    ldr x9, [x27, #UT_NOTES_APPLIED]
    cbz x9, 23f
    ldp x9, x10, [x27, #UT_NEW_NOTES]
    stp x9, x10, [sp, #(96 + PMC_NOTES)]
    b 25f
23: tbz x20, #UB_NOTES, 24f
    ldr x9, [x19, #UC_VALS]
    ldp x9, x10, [x9, #UV_NOTES]
    stp x9, x10, [sp, #(96 + PMC_NOTES)]
    b 25f
24: mov x0, x28
    mov x1, #I_NOTES
    add x2, sp, #(96 + PMC_NOTES)
    bl SYM(issue_text)
    cbnz x0, 95f

25: // Prospective labels: compute via u_compute_labels if UH_HAS_LABELS, else iss->I_LABELS
    tst x20, #UH_HAS_LABELS
    b.eq 26f
    mov x0, x19
    mov x1, x28
    mov x2, x27
    bl u_compute_labels
    cbnz x0, 26f                    // if >64 labels, fall through to normal IssueValidator / label cap error
    ldp x9, x10, [x27, #UT_LBL_AFTER]
    stp x9, x10, [sp, #(96 + PMC_LABELS)]
    b 27f
26: ldr x9, [x28, #I_LABELS]
    ldr w10, [x28, #I_NLABELS]
    stp x9, x10, [sp, #(96 + PMC_LABELS)]

27: // Prospective priority
    tbz x20, #UB_PRIORITY, 28f
    ldr x9, [x19, #UC_PRIO_VAL]
    b 29f
28: ldr w9, [x28, #I_PRIORITY]
29: str x9, [sp, #(96 + PMC_PRIORITY)]

    // Optional --transition-comment
    tbz x20, #UB_TRANS_CMT, 30f
    ldp x9, x10, [x21, #UE_TCMT_RAW]
    stp x9, x10, [sp, #(96 + PMC_COMMENT)]
    mov x9, #1
    str x9, [sp, #(96 + PMC_HAS_CMT)]

30: mov x0, x22
    add x1, sp, #96
    ldr x2, [sp, #488]
    mov x3, #0
    mov x4, #0
    bl SYM(policy_check_move)
    cbnz x0, 99f

39: add x26, x26, #1
    b 10b

40: // ---- Pass 2: workflow.capacity check (after policy_check_move, matching sqlite.rs:7716) ----
    mov x0, x22
    bl SYM(policy_has_capacity)
    cbz x0, 80f

41: // Build POLICY_CAP_MOVE[] for moving atomic targets
    mov x9, #PCM_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // moves
    mov x26, #0                     // nmoves -> store in [sp, #488] temporarily? No, use x26=ti and [sp, #488]=nmoves!
    str xzr, [sp, #488]
42: cmp x26, x24
    b.hs 50f
    mov x9, #UT_SIZE
    madd x27, x26, x9, x25
    ldr x9, [x27, #UT_IS_ATOMIC]
    cbz x9, 49f
    ldr x10, [x27, #UT_SET_IDX]
    ldr x11, [x19, #UC_SET]
    ldr x11, [x11, #S_ISSUES]
    mov x12, #ISSUE_SIZE
    madd x28, x10, x12, x11         // iss

    mov x0, x28
    mov x1, #I_STATUS
    add x2, sp, #96                 // scratch STR
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [x19, #UC_STATUS_NORM]
    bl u_str_eq
    cbnz x0, 49f                    // same status -> skip

    ldr x10, [sp, #488]             // nmoves
    mov x9, #PCM_SIZE
    madd x9, x10, x9, x23           // &moves[nmoves]
    stp xzr, xzr, [x9, #0]
    stp xzr, xzr, [x9, #16]
    stp xzr, xzr, [x9, #32]
    stp xzr, xzr, [x9, #48]
    stp xzr, xzr, [x9, #64]
    stp xzr, xzr, [x9, #80]
    ldp x11, x12, [x27, #UT_ID]
    stp x11, x12, [x9, #PCM_ID]
    ldp x11, x12, [sp, #96]
    stp x11, x12, [x9, #PCM_FROM]
    ldp x11, x12, [x19, #UC_STATUS_NORM]
    stp x11, x12, [x9, #PCM_TO]

    // Prospective type
    tbz x20, #UB_TYPE, 43f
    ldp x11, x12, [x19, #UC_TYPE_NORM]
    stp x11, x12, [x9, #PCM_TYPE]
    b 44f
43: mov x0, x28
    mov x1, #I_TYPE
    add x2, x9, #PCM_TYPE
    bl SYM(issue_text)
    cbnz x0, 95f
    ldr x10, [sp, #488]
    mov x9, #PCM_SIZE
    madd x9, x10, x9, x23
    ldr x11, [x9, #(PCM_TYPE + 8)]
    cbnz x11, 44f
    ADDR x11, u_s_task
    mov x12, #4
    stp x11, x12, [x9, #PCM_TYPE]

44: // current_assignee (trimmed; empty -> {0,0})
    mov x0, x28
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl u_trim_utf8
    ldr x10, [sp, #488]
    mov x9, #PCM_SIZE
    madd x9, x10, x9, x23
    ldp x11, x12, [sp, #112]
    cbz x12, 45f
    stp x11, x12, [x9, #PCM_CUR_ASGN]

45: // prospective_assignee: UB_ASSIGNEE -> trimmed UV_ASSIGNEE; else UB_CLAIM -> trimmed UC_ACTOR; else current_assignee
    tbz x20, #UB_ASSIGNEE, 46f
    ldr x11, [x19, #UC_VALS]
    ldp x0, x1, [x11, #UV_ASSIGNEE]
    add x2, sp, #112
    bl u_trim_utf8
    b 47f
46: tbz x20, #UB_CLAIM, 48f
    ldp x0, x1, [x19, #UC_ACTOR]
    add x2, sp, #112
    bl u_trim_utf8
47: ldr x10, [sp, #488]
    mov x9, #PCM_SIZE
    madd x9, x10, x9, x23
    ldp x11, x12, [sp, #112]
    cbz x12, 485f
    stp x11, x12, [x9, #PCM_PRO_ASGN]
    b 485f
48: ldp x11, x12, [x9, #PCM_CUR_ASGN]
    stp x11, x12, [x9, #PCM_PRO_ASGN]
485:
    ldr x10, [sp, #488]
    add x10, x10, #1
    str x10, [sp, #488]
49: add x26, x26, #1
    b 42b

50: ldr x26, [sp, #488]             // nmoves
    cbz x26, 80f
    // Resolve acting attribution (harness + session) and read DB capacity tables
    ldr x0, [x19, #UC_VALS]
    add x0, x0, #UV_LINE
    mov x1, #3
    add x2, sp, #496
    bl SYM(change_resolve_attr)
    ldr x0, [x21, #UE_DB]
    add x1, sp, #560
    add x2, sp, #568
    add x3, sp, #576
    add x4, sp, #584
    bl SYM(change_read_cap_state)
    cbnz x0, 95f
    add x12, sp, #496
    ldp x0, x1, [x12, #80]          // ex, nex
    mov x2, x23                     // moves
    mov x3, x26                     // nmoves
    bl SYM(change_has_leaving_exemption)
    cbnz x0, 95f

    add x9, sp, #376
    stp xzr, xzr, [x9, #0]
    stp xzr, xzr, [x9, #16]
    stp xzr, xzr, [x9, #32]
    stp xzr, xzr, [x9, #48]
    stp xzr, xzr, [x9, #64]
    stp xzr, xzr, [x9, #80]
    stp xzr, xzr, [x9, #96]
    ldr x10, [x19, #UC_SET]
    str x10, [x9, #PCC_SET]
    str x23, [x9, #PCC_MOVES]
    str x26, [x9, #PCC_NMOVES]
    add x12, sp, #496
    ldp x10, x11, [x12, #64]        // occ, nocc
    stp x10, x11, [x9, #PCC_OCC]
    ldp x10, x11, [x12, #80]        // ex, nex
    stp x10, x11, [x9, #PCC_EXEMPTS]
    ldp x10, x11, [x19, #UC_ACTOR]
    stp x10, x11, [x9, #PCC_ACTOR]
    ldp x10, x11, [x12, #16]        // attr4[1] = harness
    stp x10, x11, [x9, #PCC_HARNESS]
    ldp x10, x11, [x12, #48]        // attr4[3] = session
    stp x10, x11, [x9, #PCC_SESSION]
    ldr x10, [x19, #UC_NOW]
    str x10, [x9, #PCC_NOW_SEC]

    stp xzr, xzr, [x21, #UE_CAP_WARNS]
    mov x0, x22
    add x1, sp, #376
    add x2, x21, #UE_CAP_WARNS
    add x3, x21, #UE_NCAP_WARNS
    bl SYM(policy_check_capacity)
    cbnz x0, 99f
    ldp x1, x2, [x21, #UE_CAP_WARNS]
    cbz x2, 80f
    add x0, sp, #376
    bl SYM(policy_sort_capacity)
    bl SYM(rich_mode)               // asked again for the answer, when it's too late to refuse
    tbnz x0, #63, 95f
    cbz x0, 80f
    bl SYM(rich_width)
    tbnz x0, #63, 95f

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #592
    ret

// u_has_nonblank_attr(x0 = LINE *line) -> x0 = 1 if any CLI or env attribution var is non-blank.
.p2align 2
u_has_nonblank_attr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // line
    // CLI --agent-name, --harness, --model
    mov x0, x19
    mov w1, #OPT_AGENT_NAME
    bl SYM(line_value)
    cbz x0, 1f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
1:  mov x0, x19
    mov w1, #OPT_HARNESS
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
2:  mov x0, x19
    mov w1, #OPT_MODEL
    bl SYM(line_value)
    cbz x0, 3f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
3:  ADDR x0, u_env_agent_name
    bl SYM(env_find)
    cbz x0, 4f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
4:  ADDR x0, u_env_harness
    bl SYM(env_find)
    cbz x0, 5f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
5:  ADDR x0, u_env_model
    bl SYM(env_find)
    cbz x0, 6f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
6:  ADDR x0, u_env_session
    bl SYM(env_find)
    cbz x0, 9f
    mov x20, x0
    bl u_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// SECTION 4: Multi-error ValidationErrors emitter & overwrite advisories
// ============================================================================

// u_emit_val_errors(x0 = const char *const *fields, x1 = const STR *msgs, x2 = count) -> br exit status.
// Single error -> error_validation; >1 errors -> exact br ValidationErrors format.
.p2align 2
u_emit_val_errors:
    cmp x2, #1
    b.ne 10f
    ldr x0, [x0]
    ldp x1, x2, [x1]
    b SYM(error_validation)
10: stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = STR tmp1
    // [sp, #96..111] = STR tmp2
    // [sp, #112..127] = STR ctx_str
    // [sp, #128..143] = STR msg_str
    mov x19, x0                     // fields
    mov x20, x1                     // msgs
    mov x21, x2                     // count

    // Allocate message parts: 1 + count*6 + 1 = count*6 + 2 STRs
    mov x9, #6
    madd x0, x21, x9, xzr
    add x0, x0, #2
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // mparts
    mov x23, #0                     // nmparts

    // Allocate row json parts: 1 + count*2 + 1 STRs (for context {"errors":[...]})
    add x0, x21, x21
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // rparts
    mov x25, #0                     // nrparts

    ADDR x9, u_e_ve_open
    mov x10, #u_e_ve_open_len
    stp x9, x10, [x22]
    mov x23, #1

    ADDR x9, u_j_lbr
    mov x10, #1
    stp x9, x10, [x24]
    mov x25, #1

    mov x26, #0                     // i
1:  cmp x26, x21
    b.hs 5f
    cbz x26, 2f
    ADDR x9, u_e_ve_sep
    mov x10, #u_e_ve_sep_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, u_j_comma
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
2:  ADDR x9, u_e_ve_item1
    mov x10, #u_e_ve_item1_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ldr x0, [x19, x26, lsl #3]
    bl u_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, u_e_ve_item2
    mov x10, #u_e_ve_item2_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, u_e_ve_item3
    mov x10, #u_e_ve_item3_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    // Build JSON object {"field":...,"message":...}
    ldr x0, [x19, x26, lsl #3]
    bl u_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80                 // jvals[0]
    bl SYM(err_jtext)
    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96                 // jvals[1]
    bl SYM(err_jtext)
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, u_k_field
    ADDR x10, u_k_message
    stp x9, x10, [x0]
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #112]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    add x26, x26, #1
    b 1b

5:  ADDR x9, u_e_ve_close
    mov x10, #u_e_ve_close_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, u_e_ve_close
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    // Build list JSON into [sp, #80]
    mov x0, x24
    mov x1, x25
    add x2, sp, #80
    bl u_cat
    // Build outer context {"errors": list} into [sp, #112]
    mov x0, #8
    bl SYM(arena_alloc)
    ADDR x9, u_k_errors
    str x9, [x0]
    add x1, sp, #80
    mov x2, #1
    add x3, sp, #112
    bl SYM(err_ctx_object)

    ADDR x0, u_ec_val_failed
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, sp, #112
    bl SYM(error_put)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_split_words(x0 = p, x1 = n, x2 = STR **out_arr, x3 = uint64_t *out_cnt):
// Splits UTF-8 text on Unicode White_Space into an arena array of STR slices.
.p2align 2
u_split_words:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p
    add x20, x0, x1                 // end
    mov x21, x2                     // out_arr ptr
    mov x22, x3                     // out_cnt ptr
    str xzr, [x21]
    str xzr, [x22]
    cbz x1, 9f
    // Pass 1: count words
    mov x23, x19                    // cur
    mov x24, #0                     // cnt
1:  mov x0, x23
    mov x1, x20
    bl SYM(skip_white)
    mov x23, x0
    cmp x23, x20
    b.hs 2f
    add x24, x24, #1
10: cmp x23, x20
    b.hs 2f
    mov x0, x23
    mov x1, x20
    bl SYM(white)
    cbnz x0, 1b
    add x23, x23, #1
    b 10b
2:  cbz x24, 9f
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    str x0, [x21]
    str x24, [x22]
    mov x25, x0                     // dst
    mov x26, #0                     // idx
    mov x23, x19                    // cur
3:  mov x0, x23
    mov x1, x20
    bl SYM(skip_white)
    mov x23, x0
    cmp x23, x20
    b.hs 9f
    mov x24, x23                    // word start
30: cmp x23, x20
    b.hs 31f
    mov x0, x23
    mov x1, x20
    bl SYM(white)
    cbnz x0, 31f
    add x23, x23, #1
    b 30b
31: sub x9, x23, x24
    add x10, x25, x26, lsl #4
    stp x24, x9, [x10]
    add x26, x26, #1
    b 3b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// u_kept_words(x0 = cur_p, x1 = cur_n, x2 = inc_p, x3 = inc_n, x4 = uint64_t *total_out) -> x0 = kept count.
// Multiset intersection of Unicode-whitespace-split words (retained_word_count).
.p2align 2
u_kept_words:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87] = cur_words, [sp, #88..95] = cur_cnt
    // [sp, #96..103] = inc_words, [sp, #104..111] = inc_cnt
    mov x19, x2                     // inc_p
    mov x20, x3                     // inc_n
    mov x21, x4                     // total_out
    add x2, sp, #80
    add x3, sp, #88
    bl u_split_words
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    add x3, sp, #104
    bl u_split_words
    ldr x22, [sp, #88]              // cur_cnt
    str x22, [x21]
    ldr x23, [sp, #104]             // inc_cnt
    mov x24, #0                     // kept
    cbz x22, 9f
    cbz x23, 9f
    // Allocate used[inc_cnt] byte array
    mov x0, x23
    bl SYM(arena_alloc)
    mov x25, x0                     // used[]
    mov x26, #0                     // ci
1:  cmp x26, x22
    b.hs 9f
    mov x19, #0                     // ii
2:  cmp x19, x23
    b.hs 4f
    ldrb w9, [x25, x19]
    cbnz w9, 3f
    ldr x9, [sp, #80]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    ldr x10, [sp, #96]
    add x10, x10, x19, lsl #4
    ldp x2, x3, [x10]
    bl u_str_eq
    cbz x0, 3f
    mov w9, #1
    strb w9, [x25, x19]
    add x24, x24, #1
    b 4f
3:  add x19, x19, #1
    b 2b
4:  add x26, x26, #1
    b 1b
9:  mov x0, x24
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_emit_advisories(x0 = U_CTX *ctx): emits overwrite rewrite warnings to stderr via out_as_note (plain text only).
.p2align 2
u_emit_advisories:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR cur_text
    // [sp, #112..119] = total_words
    // [sp, #120..127] = saved out_len
    // [sp, #128..135] = cur_chars
    // [sp, #136..143] = inc_chars
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]
    tbnz x20, #UB_FORCE, .uea_ret
    tbnz x20, #UB_IS_JSON, .uea_ret
    tbnz x20, #UB_IS_QUIET, .uea_ret

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_OUT_LEN]
    str x9, [sp, #120]

    ldr x21, [x19, #UC_VALS]
    ldr x22, [x19, #UC_NTARGETS]
    mov x23, #0                     // ti
.uea_tgt:
    cmp x23, x22
    b.hs .uea_done
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x24, x23, x10, x9          // tgt
    ldr x25, [x24, #UT_BEFORE]      // before ISSUE *
    // Check 6 guarded fields in br's exact order: description, design, acceptance_criteria, prerequisites, notes, agent_context
    mov x26, #0                     // fi = 0..5
.uea_fld:
    cmp x26, #6
    b.hs .uea_next_tgt
    cmp x26, #5
    b.eq .uea_actx
    // Bit index in UC_HAS is fi + 1 (UB_DESC=1..UB_NOTES=5)
    add x9, x26, #1
    lsr x10, x20, x9
    tbz x10, #0, .uea_next_fld
    // Load incoming STR from U_VALS at (fi + 1) * 16 (UV_DESC=16..UV_NOTES=80)
    lsl x9, x9, #4
    add x9, x21, x9
    ldp x27, x28, [x9]              // inc.p, inc.n
    // Read old field from before ISSUE at I_DESCRIPTION + fi*16 (32..96)
    mov x0, x25
    add x1, x26, #2
    lsl x1, x1, #4
    b .uea_read_old
.uea_actx:
    tbz x20, #UB_AGENT_CTX, .uea_next_fld
    ldr x9, [x19, #UC_EXT]
    ldp x27, x28, [x9, #UE_AGENT_CANON]
    mov x0, x25
    mov x1, #I_AGENT_CONTEXT
.uea_read_old:
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .uea_next_fld
    ldp x0, x1, [sp, #96]
    cbz x1, .uea_next_fld
    mov x2, x27
    mov x3, x28
    bl u_str_eq
    cbnz x0, .uea_next_fld
    ldp x0, x1, [sp, #96]
    bl u_utf8_chars
    str x0, [sp, #128]              // cur_chars
    mov x0, x27
    mov x1, x28
    bl u_utf8_chars
    str x0, [sp, #136]              // inc_chars
    // Skip if inc_chars * 100 < cur_chars * 50 (would have been crushed)
    mov x9, #100
    mul x10, x0, x9
    ldr x11, [sp, #128]
    mov x9, #50
    mul x11, x11, x9
    cmp x10, x11
    b.lo .uea_next_fld
    // Check kept_words: warn if total * 50 > kept * 100
    ldp x0, x1, [sp, #96]
    mov x2, x27
    mov x3, x28
    add x4, sp, #112
    bl u_kept_words
    mov x27, x0                     // kept
    ldr x28, [sp, #112]             // total
    mov x9, #50
    mul x10, x28, x9
    mov x9, #100
    mul x11, x27, x9
    cmp x10, x11
    b.ls .uea_next_fld
    // Emit warning into out buffer (moved to CTX_NOTE at end)
    ADDR x0, u_w_pfx
    mov x1, #u_w_pfx_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #UT_ID]
    bl SYM(out_bytes)
    ADDR x0, u_w_mid1
    mov x1, #u_w_mid1_len
    bl SYM(out_bytes)
    // Field name by fi
    cmp x26, #0
    b.eq 50f
    cmp x26, #1
    b.eq 51f
    cmp x26, #2
    b.eq 52f
    cmp x26, #3
    b.eq 53f
    cmp x26, #4
    b.eq 535f
    ADDR x0, u_f_agent_ctx
    b 54f
50: ADDR x0, u_f_description
    b 54f
51: ADDR x0, u_f_design
    b 54f
52: ADDR x0, u_f_ac
    b 54f
53: ADDR x0, u_f_prereq
    b 54f
535:
    ADDR x0, u_f_notes
54: mov x28, x0
    bl u_c_len
    mov x1, x0
    mov x0, x28
    bl SYM(out_bytes)
    ADDR x0, u_w_mid2
    mov x1, #u_w_mid2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #128]
    bl SYM(out_u64)
    ADDR x0, u_w_mid3
    mov x1, #u_w_mid3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #136]
    bl SYM(out_u64)
    ADDR x0, u_w_mid4
    mov x1, #u_w_mid4_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    ADDR x0, u_w_mid5
    mov x1, #u_w_mid5_len
    bl SYM(out_bytes)
    ldr x0, [sp, #112]
    bl SYM(out_u64)
    ADDR x0, u_w_mid6
    mov x1, #u_w_mid6_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #UT_ID]
    bl SYM(out_bytes)
    ADDR x0, u_w_mid7
    mov x1, #u_w_mid7_len
    bl SYM(out_bytes)
.uea_next_fld:
    add x26, x26, #1
    b .uea_fld
.uea_next_tgt:
    add x23, x23, #1
    b .uea_tgt

.uea_done:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    ldr x0, [sp, #120]
    cmp x10, x0
    b.eq .uea_ret
    bl SYM(out_as_note)
.uea_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 5: Start blockers check (S14.6: live graph + cached blocked_issues_cache)
// ============================================================================

// u_is_family_status(x0 = p, x1 = n) -> x0 = 1 if "child-open" or "parent-blocked".
.p2align 2
u_is_family_status:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, u_lit_child_open
    mov x3, #10
    bl u_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, u_lit_par_blocked
    mov x3, #14
    bl u_str_eq
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// u_collect_blockers_cached(x0 = U_CTX *ctx, x1 = id_p, x2 = id_n, x3 = STR **out_arr, x4 = uint64_t *out_cnt) -> 0 ok, NOT_MINE on malformed JSON.
.p2align 2
u_collect_blockers_cached:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = JSONV root (24)
    // [sp, #120..143] = unused / saved out_arr, out_cnt
    mov x19, x0                     // ctx
    mov x20, x1                     // id_p
    mov x21, x2                     // id_n
    mov x22, x3                     // out_arr ptr
    mov x23, x4                     // out_cnt ptr
    str xzr, [x22]
    str xzr, [x23]

    ldr x24, [x19, #UC_WAITS]
    ldr x25, [x19, #UC_NWAITS]
    mov x26, #0
1:  cmp x26, x25
    b.hs .ucbc_ok
    // WAIT is { STR id; STR reasons; } = 32 bytes
    add x9, x24, x26, lsl #5
    ldp x0, x1, [x9]
    mov x2, x20
    mov x3, x21
    bl u_str_eq
    cbnz x0, 2f
    add x26, x26, #1
    b 1b

2:  add x9, x24, x26, lsl #5
    ldp x0, x1, [x9, #16]           // reasons JSON string
    add x2, sp, #96                 // JSONV *out
    mov x3, #0                      // err = NULL
    bl SYM(jsonv_parse)
    cbnz x0, .ucbc_not_mine
    ldr x9, [sp, #96]               // kind
    cmp x9, #JV_ARRAY
    b.ne .ucbc_not_mine
    ldr x27, [sp, #104]             // JSONV *elems
    ldr x28, [sp, #112]             // nelems
    cbz x28, .ucbc_ok
    lsl x0, x28, #4
    bl SYM(arena_alloc)
    str x0, [x22]
    mov x24, x0                     // dst arr
    mov x26, #0                     // ei
3:  cmp x26, x28
    b.hs .ucbc_ok
    mov x9, #24
    madd x10, x26, x9, x27
    ldr x11, [x10]
    cmp x11, #JV_STR
    b.ne .ucbc_not_mine
    ldp x19, x20, [x10, #8]         // reason.p, reason.n
    // Find last ':' (reason is "<blocker_id>:<status>")
    mov x21, x20
4:  cbz x21, 5f
    sub x21, x21, #1
    ldrb w9, [x19, x21]
    cmp w9, #':'
    b.ne 4b
    // status is [x21+1 .. x20), blocker_id is [0 .. x21)
    add x0, x19, x21
    add x0, x0, #1
    sub x1, x20, x21
    sub x1, x1, #1
    bl u_is_family_status
    cbnz x0, 5f
    ldr x9, [x23]                   // in the order in which they stand there
    add x10, x24, x9, lsl #4
    stp x19, x20, [x10]
    add x9, x9, #1
    str x9, [x23]
5:  add x26, x26, #1
    b 3b

.ucbc_ok:
    mov x0, #0
    b .ucbc_ret
.ucbc_not_mine:
    mov x0, #NOT_MINE
.ucbc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_collect_blockers(x0 = U_CTX *ctx, x1 = const ISSUE *iss, x2 = STR **out_arr, x3 = uint64_t *out_cnt) -> 0 ok, NOT_MINE.
.p2align 2
u_collect_blockers:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR status, [sp, #96] STR[3], [sp, #144] STR: id and status
    mov x19, x0                     // ctx
    mov x20, x1                     // iss
    mov x21, x2                     // out_arr ptr
    mov x22, x3                     // out_cnt ptr
    str xzr, [x21]
    str xzr, [x22]

    // Use blocked_issues_cache when UC_HAS_WAITS == 1
    ldr x9, [x19, #UC_HAS_WAITS]
    cbz x9, 10f
    mov x0, x19
    ldp x1, x2, [x20, #I_ID]
    mov x3, x21
    mov x4, x22
    bl u_collect_blockers_cached
    cbz x0, .ucb_ok
    b .ucb_ret

10: // Live graph blockers (S14.6): deps with link_kind == 1 pointing to non-terminal, non-template, non-family-word issue
    ldr w23, [x20, #I_NDEPS]
    cbz w23, .ucb_ok
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x24, x0                     // dst arr
    ldr x25, [x20, #I_DEPS]
    mov x26, #0                     // di
1:  cmp x26, x23
    b.hs .ucb_ok
    add x9, x25, x26, lsl #7
    ldp x0, x1, [x9, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1                      // 1 = blocking (blocks, conditional-blocks, waits-for)
    b.ne 5f
    add x9, x25, x26, lsl #7
    ldp x0, x1, [x9, #D_TARGET]
    bl SYM(id_is_external)
    cbnz x0, .ucb_not_mine
    add x9, x25, x26, lsl #7
    ldp x1, x2, [x9, #D_TARGET]
    ldr x0, [x19, #UC_SET]
    bl SYM(set_find)
    tbnz x0, #63, 5f                // missing target does not block
    ldr x9, [x19, #UC_SET]
    ldr x10, [x9, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x10, x0, x11, x10          // blocker ISSUE *
    ldr w12, [x10, #I_BITS]
    mov w9, #(IB_TERMINAL | IB_TEMPLATE)
    tst w12, w9
    b.ne 5f
    // Read blocker status & exclude child-open / parent-blocked
    mov x0, x10
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .ucb_not_mine
    ldp x0, x1, [sp, #80]
    bl u_is_family_status
    cbnz x0, 5f
    // Recompute blocker ptr from dep target (or set_find result -> safe to reload dep target)
    add x9, x25, x26, lsl #7
    ldp x1, x2, [x9, #D_TARGET]
    ldr x0, [x19, #UC_SET]
    bl SYM(set_find)
    ldr x9, [x19, #UC_SET]
    ldr x10, [x9, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x10, x0, x11, x10
    ldp x11, x12, [x10, #I_ID]      // br sorts them with the status behind: "zz-1.10:open" comes before "zz-1.1:open"
    stp x11, x12, [sp, #96]
    ADDR x11, u_s_colon
    mov x12, #1
    stp x11, x12, [sp, #112]
    ldp x11, x12, [sp, #80]
    stp x11, x12, [sp, #128]
    add x0, sp, #96
    mov x1, #3
    add x2, sp, #144
    bl u_cat
    ldp x2, x3, [sp, #144]
    mov x0, x24
    mov x1, x22
    bl u_str_insert_sorted
5:  add x26, x26, #1
    b 1b

.ucb_ok:
    ldr x9, [x21]                   // only the ids: what stands before the first colon
    ldr x10, [x22]
11: cbz x10, 14f
    ldp x11, x12, [x9]
    mov x13, #0
12: cmp x13, x12
    b.hs 13f
    ldrb w14, [x11, x13]
    add x13, x13, #1
    cmp w14, #':'
    b.ne 12b
    sub x13, x13, #1
13: str x13, [x9, #8]
    add x9, x9, #16
    sub x10, x10, #1
    b 11b
14: mov x0, #0
    b .ucb_ret
.ucb_not_mine:
    mov x0, #NOT_MINE
.ucb_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ============================================================================
// SECTION 6: Full Validation & Planning (br update.rs Steps 0..12)
// ============================================================================

// u_validate_and_plan(x0 = U_CTX *ctx, x1 = uint64_t emit_errors) -> 0 ok, NOT_MINE, or br exit status (1..255 if emit_errors=1).
// When emit_errors == 0 (pre-lock probe), returns 1 on any br validation error without emitting anything.
.p2align 2
u_validate_and_plan:
    sub sp, sp, #544
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack slots (all <= 504 for ldp/stp):
    //   [sp, #96..143]  = ID_RES (48)
    //   [sp, #144..159] = STR tmp1
    //   [sp, #160..175] = STR tmp2
    //   [sp, #176..191] = STR tmp3
    //   [sp, #192..287] = STR parts[6] (96)
    //   [sp, #288..295] = U_TASK *tasks
    //   [sp, #296..303] = u64 ntasks
    //   [sp, #304..311] = u64 ending
    //   [sp, #312..319] = U_ASEL *chk_sels
    //   [sp, #320..327] = u64 nchk_sels
    //   [sp, #328..335] = U_ASEL *unchk_sels
    //   [sp, #336..343] = u64 nunchk_sels
    //   [sp, #344..351] = u64 comments_added / raw_chk_ptr
    //   [sp, #352..359] = u64 resolved_idx_tmp
    //   [sp, #360..367] = u64 has_atomic
    //   [sp, #368..375] = U_EXT *ext
    //   [sp, #376..383] = u64 ti_save
    //   [sp, #384..391] = emit_errors (u64)
    //   [sp, #392..399] = blks_arr (STR *)
    //   [sp, #400..407] = blks_cnt (u64)
    //   [sp, #408..415] = viol_arr (STR *)
    //   [sp, #416..423] = viol_cnt (u64)
    //   [sp, #424..431] = cur_chars (u64)
    //   [sp, #432..439] = inc_chars (u64)
    //   [sp, #440..447] = n_val_errs (u64)
    //   [sp, #448..455] = vfields_ptr (const char **)
    //   [sp, #456..463] = vmsgs_ptr (STR *)
    //   [sp, #464..471] = base_nonempty (u64)
    //   [sp, #472..487] = STR tmp4
    //   [sp, #488..503] = STR tmp5
    mov x19, x0                     // ctx
    str x1, [sp, #384]              // emit_errors
    ldr x20, [x19, #UC_HAS]
    str xzr, [x19, #UC_HALF]
    // Clear transient UB_OOR_DT so re-running under locks is idempotent
    mov x9, #1
    lsl x9, x9, #UB_OOR_DT
    bic x20, x20, x9
    str x20, [x19, #UC_HAS]
    ldr x21, [x19, #UC_VALS]
    ldr x9, [x19, #UC_EXT]
    str x9, [sp, #368]              // U_EXT *ext

    // ---- Step 0: deferred pre-lock errors (status=closed/tombstone, desc-file, --if-unchanged raw>1, no-id) ----
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbz x9, .uv_step1
    ldr x10, [sp, #384]
    cbz x10, .uv_probe_err
    ldr x0, [x19, #UC_PRE_ERR_FIELD]
    ldp x1, x2, [x19, #UC_PRE_ERR_MSG]
    cmp x9, #2
    b.eq 5f
    bl SYM(error_validation)
    b .uv_ret
5:  add x3, x19, #UC_PRE_ERR_HINT
    bl SYM(error_validation_hint)
    b .uv_ret

    // ---- Step 1: load policy (when emit_errors=1), then resolve_target_ids via ids.S ----
.uv_step1:
    ldr x9, [sp, #384]
    cbz x9, .uv_step1_ids
    add x0, x21, #UV_SETUP
    ldr x1, [sp, #368]
    add x1, x1, #UE_POLICY
    bl SYM(policy_load)
    cbnz x0, .uv_ret
.uv_step1_ids:
    ldr x22, [x19, #UC_NRAW_IDS]
    cbz x22, .uv_not_mine
    mov x9, #UT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    stp x0, x22, [x19, #UC_TARGETS]
    mov x23, x0                     // targets[]
    mov x24, #0                     // ti
10: cmp x24, x22
    b.hs .uv_step2
    ldr x9, [x19, #UC_RAW_IDS]
    add x9, x9, x24, lsl #4
    ldp x2, x3, [x9]                // raw.p, raw.n
    ldr x0, [x19, #UC_SET]
    add x1, x21, #(UV_SETUP + SU_PREFIX)
    add x4, sp, #96                 // ID_RES *
    bl SYM(id_resolve)
    cbz x0, 12f
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .uv_ret
12: // Store resolved ID & SET index into targets[ti]
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldp x10, x11, [sp, #(96 + IDR_ID)]
    stp x10, x11, [x25, #UT_ID]
    ldr x12, [sp, #(96 + IDR_INDEX)]
    str x12, [x25, #UT_SET_IDX]
    mov x13, #-1
    str x13, [x25, #UT_DUP_OF]
    // Check if duplicate of an earlier resolved target
    mov x26, #0
13: cmp x26, x24
    b.hs 14f
    mov x9, #UT_SIZE
    madd x10, x26, x9, x23
    ldr x11, [x10, #UT_SET_IDX]
    cmp x11, x12
    b.ne 135f
    str x26, [x25, #UT_DUP_OF]
    b 14f
135:
    add x26, x26, #1
    b 13b
14: add x24, x24, #1
    b 10b

    // ---- Step 2: --if-unchanged resolved > 1 ----
.uv_step2:
    tbz x20, #UB_IF_UNCHANGED, .uv_step3
    ldr x22, [x19, #UC_NTARGETS]
    cmp x22, #1
    b.ls .uv_step3
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    mov x0, x22
    add x1, sp, #144                // count str
    bl u_u64_str
    lsl x0, x22, #1
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // parts
    ADDR x9, u_e_ifu_res1
    mov x10, #u_e_ifu_res1_len
    stp x9, x10, [x23]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x23, #16]
    ADDR x9, u_e_ifu_res2
    mov x10, #u_e_ifu_res2_len
    stp x9, x10, [x23, #32]
    mov x24, #3                     // nparts
    mov x25, #0                     // ti
15: cmp x25, x22
    b.hs 16f
    cbz x25, 151f
    ADDR x9, u_e_comma_sp
    mov x10, #2
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
151:
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x9, x25, x10, x9
    ldp x10, x11, [x9, #UT_ID]
    add x12, x23, x24, lsl #4
    stp x10, x11, [x12]
    add x24, x24, #1
    add x25, x25, #1
    b 15b
16: mov x0, x23
    mov x1, x24
    add x2, sp, #160
    bl u_cat
    ADDR x9, u_e_ifu_hint
    mov x10, #u_e_ifu_hint_len
    stp x9, x10, [sp, #176]
    ADDR x0, u_f_if_unchanged
    ldp x1, x2, [sp, #160]
    add x3, sp, #176
    bl SYM(error_validation_hint)
    b .uv_ret

    // ---- Step 3: priority, due_at, defer_until, session, agent_context, if_unchanged ----
.uv_step3:
    // 3a. priority
    tbz x20, #UB_PRIORITY, .uv_s3b
    ldp x0, x1, [x21, #UV_PRIO]
    add x2, x19, #UC_PRIO_VAL
    add x3, sp, #144                // bad_val STR
    bl u_parse_priority
    cbz x0, .uv_s3b
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x0, x1, [sp, #144]
    bl SYM(error_invalid_priority)
    b .uv_ret

.uv_s3b:
    // 3b. --due (if set and non-empty)
    tbz x20, #UB_DUE, .uv_s3c
    tbnz x20, #UB_DUE_CLEAR, .uv_s3c
    ldr x22, [sp, #368]             // ext
    ldp x0, x1, [x22, #UE_DUE_RAW]
    add x2, x19, #UC_NOW
    mov x3, #0                      // tz = auto-load
    add x4, x22, #UE_DUE_DT
    bl SYM(date_parse_flexible)
    cbnz x0, 17f
    add x0, x22, #UE_DUE_DT
    add x1, x22, #UE_DUE_STR
    bl SYM(write_date_str)
    b .uv_s3c
17: cmp x0, #DATE_ERR_YEAR
    b.ne 175f
    add x0, x22, #UE_DUE_DT
    add x1, x22, #UE_OOR_DT
    bl SYM(date_format_chrono)
    ldp x9, x10, [x22, #UE_OOR_DT]
    stp x9, x10, [x22, #UE_DUE_STR]
    mov x9, #1
    lsl x9, x9, #UB_OOR_DT
    orr x20, x20, x9
    str x20, [x19, #UC_HAS]
    b .uv_s3c
175:
    cmp x0, #DATE_ERR_NO_ZONE
    b.eq .uv_not_mine
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x1, u_f_date
    add x2, x22, #UE_DUE_DT
    bl SYM(date_emit_error)
    b .uv_ret

.uv_s3c:
    // 3c. --defer (if set and non-empty)
    tbz x20, #UB_DEFER, .uv_s3d
    tbnz x20, #UB_DEFER_CLEAR, .uv_s3d
    ldr x22, [sp, #368]             // ext
    ldp x0, x1, [x22, #UE_DEFER_RAW]
    add x2, x19, #UC_NOW
    mov x3, #0
    add x4, x22, #UE_DEFER_DT
    bl SYM(date_parse_flexible)
    cbnz x0, 18f
    add x0, x22, #UE_DEFER_DT
    add x1, x22, #UE_DEFER_STR
    bl SYM(write_date_str)
    b .uv_s3d
18: cmp x0, #DATE_ERR_YEAR
    b.ne 185f
    add x0, x22, #UE_DEFER_DT
    add x1, x22, #UE_DEFER_STR
    bl SYM(date_format_chrono)
    tbnz x20, #UB_OOR_DT, .uv_s3d   // keep first OOR dt (due wins over defer)
    ldp x9, x10, [x22, #UE_DEFER_STR]
    stp x9, x10, [x22, #UE_OOR_DT]
    mov x9, #1
    lsl x9, x9, #UB_OOR_DT
    orr x20, x20, x9
    str x20, [x19, #UC_HAS]
    b .uv_s3d
185:
    cmp x0, #DATE_ERR_NO_ZONE
    b.eq .uv_not_mine
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x1, u_f_date
    add x2, x22, #UE_DEFER_DT
    bl SYM(date_emit_error)
    b .uv_ret

.uv_s3d:
    // 3d. --session
    tbz x20, #UB_SESSION, .uv_s3e
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x0, u_f_session
    ADDR x1, u_e_session
    mov x2, #u_e_session_len
    bl SYM(error_validation)
    b .uv_ret

.uv_s3e:
    // 3e. --agent-context parse/read error
    tbz x20, #UB_AGENT_CTX, .uv_s3f
    ldr x22, [sp, #368]
    ldr x9, [x22, #UE_AGENT_HAS_ERR]
    cbz x9, .uv_s3f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x0, x1, [x22, #UE_AGENT_ERR]
    bl SYM(error_config)
    b .uv_ret

.uv_s3f:
    // 3f. --if-unchanged timestamp parse
    tbz x20, #UB_IF_UNCHANGED, .uv_step4
    ldr x22, [sp, #368]
    ldp x0, x1, [x22, #UE_IF_UNC_RAW]
    add x2, sp, #144
    bl u_trim_utf8
    ldp x0, x1, [sp, #144]
    cbnz x1, 19f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_ifu_ehint
    mov x10, #u_e_ifu_ehint_len
    stp x9, x10, [sp, #160]
    ADDR x0, u_f_if_unchanged
    ADDR x1, u_e_ifu_empty
    mov x2, #u_e_ifu_empty_len
    add x3, sp, #160
    bl SYM(error_validation_hint)
    b .uv_ret
19: add x2, x22, #UE_IF_UNC_DT
    bl SYM(date_parse_rfc3339)
    cbz x0, 195f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    // Build: "--if-unchanged value " + debug_quote(trimmed) + " is not an RFC 3339 timestamp: " + chrono_rfc3339_err(trimmed)
    ldp x0, x1, [sp, #144]
    add x2, sp, #160                // quoted STR
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #144]
    add x2, sp, #176                // why STR
    bl u_chrono_rfc3339_err
    cbnz x0, .uv_ret
    ADDR x9, u_e_ifu_bad1
    mov x10, #u_e_ifu_bad1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_ifu_bad2
    mov x10, #u_e_ifu_bad2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [sp, #176]
    stp x9, x10, [sp, #240]
    add x0, sp, #192
    mov x1, #4
    add x2, sp, #144                // full msg STR
    bl u_cat
    ADDR x9, u_e_ifu_bhint
    mov x10, #u_e_ifu_bhint_len
    stp x9, x10, [sp, #160]
    ADDR x0, u_f_if_unchanged
    ldp x1, x2, [sp, #144]
    add x3, sp, #160
    bl SYM(error_validation_hint)
    b .uv_ret
195:
    add x0, x22, #UE_IF_UNC_DT
    add x1, x22, #UE_IF_UNC_STR
    bl SYM(write_date_str)

    // ---- Step 4: policy_validate_status + policy_check_transition, then validate_mutable_target_issues ----
.uv_step4:
    ldr x9, [sp, #384]
    cbz x9, .uv_step4_mut
    mov x0, x19
    bl u_check_policy_early
    cbnz x0, .uv_ret
.uv_step4_mut:
    mov x0, x20
    bl u_has_field_texts
    mov x24, x0                     // has_field_texts
    mov x25, x24                    // base_nonempty
    movz x9, #((UH_CLAIM | UH_STATUS | UH_PRIORITY) & 0xffff)
    movk x9, #(((UH_TRANS_CMT | UH_IF_UNCHANGED) >> 16) & 0xffff), lsl #16
    tst x20, x9
    cset x9, ne
    orr x25, x25, x9
    str x25, [sp, #464]             // base_nonempty
    mov x26, x25
    movz x9, #(((UH_HAS_LABELS | UH_PARENT) >> 16) & 0xffff), lsl #16
    tst x20, x9
    cset x9, ne
    orr x26, x26, x9
    // Also include UB_APPEND_NOTES (32) and UB_HAS_TICKS (33)
    lsr x9, x20, #32
    tst x9, #3
    cset x9, ne
    orr x26, x26, x9
    str x26, [x19, #UC_IS_ASKED]

    cbz x26, .uv_step5
    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    mov x24, #0
24: cmp x24, x22
    b.hs .uv_step5
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    ADDR x2, u_lit_tombstone
    mov x3, #9
    bl u_str_eq
    cbz x0, 25f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    bl SYM(unread_write)            // it has read all of that issue by then
    cbnz x0, .uv_not_mine
    ADDR x9, u_e_tomb_upd
    mov x10, #u_e_tomb_upd_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_issue
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
25: add x24, x24, #1
    b 24b

    // ---- Step 5: validate_text_field_overwrite_guard (< 50% char guard without --force) ----
.uv_step5:
    tbnz x20, #UB_FORCE, .uv_step6
    // Quick check if any guarded field (bits 1..5 or bit 20 [UH_AGENT_CTX]) is set
    movz x9, #0x003e
    movk x9, #0x0010, lsl #16
    tst x20, x9
    b.eq .uv_step6

    ldr x22, [x19, #UC_NTARGETS]
    mov x9, #6
    mul x0, x22, x9
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [sp, #408]              // viol_arr
    str xzr, [sp, #416]             // viol_cnt

    mov x24, #0                     // ti
30: cmp x24, x22
    b.hs 38f
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x25, x24, x10, x9          // tgt
    mov x26, #0                     // fi = 0..5 (desc, design, ac, prereq, notes, agent_context)
31: cmp x26, #6
    b.hs 37f
    cmp x26, #5
    b.eq 311f
    add x9, x26, #1
    lsr x10, x20, x9
    tbz x10, #0, 36f
    lsl x9, x9, #4
    add x9, x21, x9
    ldp x27, x28, [x9]              // inc.p, inc.n
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    add x1, x26, #2
    lsl x1, x1, #4
    b 312f
311:
    tbz x20, #UB_AGENT_CTX, 36f
    ldr x9, [sp, #368]
    ldp x27, x28, [x9, #UE_AGENT_CANON]
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_AGENT_CONTEXT
312:
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    cbz x1, 36f
    mov x2, x27
    mov x3, x28
    bl u_str_eq
    cbnz x0, 36f
    ldp x0, x1, [sp, #144]
    bl u_utf8_chars
    str x0, [sp, #424]              // cur_chars
    cbz x0, 36f
    mov x0, x27
    mov x1, x28
    bl u_utf8_chars
    str x0, [sp, #432]              // inc_chars
    mov x9, #100
    mul x10, x0, x9
    ldr x11, [sp, #424]
    mov x9, #50
    mul x11, x11, x9
    cmp x10, x11
    b.hs 36f
    // Violation! If probe mode, fail immediately
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    // Format violation line
    ldr x0, [sp, #424]
    add x1, sp, #144                // cur_chars str
    bl u_u64_str
    // Choose field name
    cmp x26, #0
    b.eq 320f
    cmp x26, #1
    b.eq 321f
    cmp x26, #2
    b.eq 322f
    cmp x26, #3
    b.eq 323f
    cmp x26, #4
    b.eq 3235f
    ADDR x27, u_f_agent_ctx
    b 324f
320: ADDR x27, u_f_description
    b 324f
321: ADDR x27, u_f_design
    b 324f
322: ADDR x27, u_f_ac
    b 324f
323: ADDR x27, u_f_prereq
    b 324f
3235: ADDR x27, u_f_notes
324: mov x0, x27
    bl u_c_len
    mov x28, x0
    // Build parts into arena (up to 10 parts)
    mov x0, #(10 * 16)
    bl SYM(arena_alloc)
    mov x23, x0
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [x23]
    ADDR x9, u_e_shrink1
    mov x10, #u_e_shrink1_len
    stp x9, x10, [x23, #16]
    stp x27, x28, [x23, #32]
    ADDR x9, u_e_shrink_e1
    mov x10, #u_e_shrink_e1_len
    stp x9, x10, [x23, #48]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x23, #64]
    ldr x0, [sp, #432]              // inc_chars
    cbnz x0, 33f
    ADDR x9, u_e_shrink_e2
    mov x10, #u_e_shrink_e2_len
    stp x9, x10, [x23, #80]
    mov x0, x23
    mov x1, #6
    add x2, sp, #160
    bl u_cat
    b 35f
33: add x1, sp, #160                // inc_chars str
    bl u_u64_str
    ldr x9, [sp, #432]
    mov x10, #100
    mul x9, x9, x10
    ldr x11, [sp, #424]
    udiv x0, x9, x11                // pct = inc_chars * 100 / cur_chars
    add x1, sp, #176                // pct str
    bl u_u64_str
    ADDR x9, u_e_shrink_d2
    mov x10, #u_e_shrink_d2_len
    stp x9, x10, [x23, #80]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x23, #96]
    ADDR x9, u_e_shrink_d3
    mov x10, #u_e_shrink_d3_len
    stp x9, x10, [x23, #112]
    ldp x9, x10, [sp, #176]
    stp x9, x10, [x23, #128]
    ADDR x9, u_e_shrink_d4
    mov x10, #u_e_shrink_d4_len
    stp x9, x10, [x23, #144]
    mov x0, x23
    mov x1, #10
    add x2, sp, #160
    bl u_cat
35: // Append violation to viol_arr
    ldr x9, [sp, #408]
    ldr x10, [sp, #416]
    add x11, x9, x10, lsl #4
    ldp x12, x13, [sp, #160]
    stp x12, x13, [x11]
    add x10, x10, #1
    str x10, [sp, #416]
36: add x26, x26, #1
    b 31b
37: add x24, x24, #1
    b 30b

38: ldr x22, [sp, #416]
    cbz x22, .uv_step6
    // Join violations with '\n'
    lsl x0, x22, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0                     // nparts
    mov x25, #0                     // vi
39: cmp x25, x22
    b.hs 395f
    cbz x25, 391f
    ADDR x9, u_t_nl
    mov x10, #1
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
391:
    ldr x9, [sp, #408]
    add x9, x9, x25, lsl #4
    ldp x10, x11, [x9]
    add x12, x23, x24, lsl #4
    stp x10, x11, [x12]
    add x24, x24, #1
    add x25, x25, #1
    b 39b
395:
    mov x0, x23
    mov x1, x24
    add x2, sp, #144
    bl u_cat
    ADDR x9, u_e_shrink_hint
    mov x10, #u_e_shrink_hint_len
    stp x9, x10, [sp, #160]
    ADDR x0, u_f_update
    ldp x1, x2, [sp, #144]
    add x3, sp, #160
    bl SYM(error_validation_hint)
    b .uv_ret

    // ---- Step 6: plan_acceptance_edits (--check-acceptance, --uncheck-acceptance, --add-acceptance) ----
.uv_step6:
    tbz x20, #UB_HAS_TICKS, .uv_step7
    ldr x22, [x19, #UC_NTARGETS]
    mov x24, #0                     // ti
.uv_s6_tgt:
    cmp x24, x22
    b.hs .uv_step7
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x25, x24, x10, x9          // tgt
    ldr x26, [sp, #368]             // ext
    // Parse --check-acceptance selectors
    ldp x0, x1, [x26, #UE_CHECK_LIST]
    add x2, sp, #312                // chk_sels
    add x3, sp, #320                // nchk_sels
    add x4, sp, #144                // err_msg
    bl u_parse_acc_sels
    cbz x0, 601f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_t_colsp
    mov x10, #2
    stp x9, x10, [sp, #208]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_check_ac
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret

601: // Parse --uncheck-acceptance selectors
    ldp x0, x1, [x26, #UE_UNCHECK_LIST]
    add x2, sp, #328                // unchk_sels
    add x3, sp, #336                // nunchk_sels
    add x4, sp, #144                // err_msg
    bl u_parse_acc_sels
    cbz x0, 602f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_t_colsp
    mov x10, #2
    stp x9, x10, [sp, #208]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_uncheck_ac
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret

602: // Read old acceptance_criteria and parse tasks
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_ACCEPTANCE
    add x2, x25, #UT_OLD_AC
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [x25, #UT_OLD_AC]
    add x2, sp, #288                // tasks
    add x3, sp, #296                // ntasks
    add x4, sp, #304                // ending
    bl u_parse_tasks
    ldr x9, [sp, #296]
    str x9, [x25, #UT_OLD_NTASKS]

    // If ntasks == 0 && (nchk_sels > 0 || nunchk_sels > 0) -> error
    cbnz x9, 603f
    ldr x10, [sp, #320]
    ldr x11, [sp, #336]
    orr x10, x10, x11
    cbz x10, 603f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_e_ac_no_items
    mov x10, #u_e_ac_no_items_len
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_check_ac
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret

603: // Allocate UT_CHK_NUMS (sorted unique) and raw_chk (CLI order for conflict check)
    stp xzr, xzr, [x25, #UT_CHK_NUMS]
    stp xzr, xzr, [x25, #UT_UNCHK_NUMS]
    str xzr, [sp, #344]
    ldr x27, [sp, #320]             // nchk_sels
    cbz x27, 606f
    lsl x0, x27, #3
    bl SYM(arena_alloc)
    str x0, [x25, #UT_CHK_NUMS]
    lsl x0, x27, #3
    bl SYM(arena_alloc)
    str x0, [sp, #344]              // raw_chk_ptr
    mov x28, #0                     // si
604: cmp x28, x27
    b.hs 606f
    ldr x9, [sp, #312]
    mov x10, #UAS_SIZE
    madd x0, x28, x10, x9
    ldr x1, [sp, #288]
    ldr x2, [sp, #296]
    add x3, sp, #352                // resolved_idx_tmp
    add x4, sp, #144                // err_msg
    bl u_resolve_acc_sel
    cbz x0, 605f
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_t_colsp
    mov x10, #2
    stp x9, x10, [sp, #208]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_check_ac
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
605:
    ldr x2, [sp, #352]
    ldr x9, [sp, #344]
    str x2, [x9, x28, lsl #3]
    ldr x0, [x25, #UT_CHK_NUMS]
    add x1, x25, #UT_NCHK_NUMS
    bl u_u64_insert_sorted
    add x28, x28, #1
    b 604b

606: // Resolve --uncheck-acceptance selectors
    ldr x27, [sp, #336]             // nunchk_sels
    cbz x27, 609f
    lsl x0, x27, #3
    bl SYM(arena_alloc)
    str x0, [x25, #UT_UNCHK_NUMS]
    mov x28, #0                     // si
607: cmp x28, x27
    b.hs 609f
    ldr x9, [sp, #328]
    mov x10, #UAS_SIZE
    madd x0, x28, x10, x9
    ldr x1, [sp, #288]
    ldr x2, [sp, #296]
    add x3, sp, #352
    add x4, sp, #144
    bl u_resolve_acc_sel
    cbz x0, 608f
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_t_colsp
    mov x10, #2
    stp x9, x10, [sp, #208]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_uncheck_ac
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
608:
    ldr x2, [sp, #352]
    ldr x0, [x25, #UT_UNCHK_NUMS]
    add x1, x25, #UT_NUNCHK_NUMS
    bl u_u64_insert_sorted
    add x28, x28, #1
    b 607b

609: // Conflict check (in CLI order of raw_chk)
    ldr x27, [sp, #320]             // nchk_sels
    mov x28, #0
610: cmp x28, x27
    b.hs 612f
    ldr x9, [sp, #344]
    ldr x2, [x9, x28, lsl #3]       // c
    ldp x0, x1, [x25, #UT_UNCHK_NUMS]
    bl u_u64_has
    cbz x0, 611f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldr x9, [sp, #344]
    ldr x0, [x9, x28, lsl #3]
    add x1, sp, #144
    bl u_u64_str
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_e_ac_both1
    mov x10, #u_e_ac_both1_len
    stp x9, x10, [sp, #208]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #224]
    ADDR x9, u_e_ac_both2
    mov x10, #u_e_ac_both2_len
    stp x9, x10, [sp, #240]
    add x0, sp, #192
    mov x1, #4
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_acceptance
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
611:
    add x28, x28, #1
    b 610b

612: // Validate --add-acceptance (unclosed fence, blank, multiline)
    ldr x27, [x26, #UE_NADD_AC]
    cbz x27, 616f
    ldr x9, [sp, #304]              // ending
    tbz x9, #8, 613f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_e_ac_fence
    mov x10, #u_e_ac_fence_len
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_acceptance
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
613:
    mov x28, #0                     // ai
614: cmp x28, x27
    b.hs 616f
    ldr x9, [x26, #UE_ADD_AC_LIST]
    add x9, x9, x28, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #144
    bl u_trim_utf8
    ldp x9, x10, [sp, #144]
    cbnz x10, 6145f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_e_ac_add_empty
    mov x10, #u_e_ac_add_empty_len
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_acceptance
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
6145:
    mov x11, #0
615: cmp x11, x10
    b.hs 6155f
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 6152f
    cmp w12, #13
    b.eq 6152f
    add x11, x11, #1
    b 615b
6152:
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, u_e_ac_add_nl
    mov x10, #u_e_ac_add_nl_len
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #160
    bl u_cat
    ADDR x0, u_f_acceptance
    ldp x1, x2, [sp, #160]
    bl SYM(error_validation)
    b .uv_ret
6155:
    add x28, x28, #1
    b 614b

616: // Compute edited checklist -> UT_NEW_AC, UT_ACC_CHANGED
    mov x0, x19
    mov x1, x25
    add x2, x25, #UT_OLD_AC
    ldr x3, [sp, #304]
    and x3, x3, #0xff
    bl u_edit_checklist
    add x24, x24, #1
    b .uv_s6_tgt

    // ---- Step 7: plan_notes_appends (--append-notes) ----
.uv_step7:
    tbz x20, #UB_APPEND_NOTES, .uv_step8
    ldr x26, [sp, #368]             // ext
    ldp x22, x23, [x26, #UE_APPEND_LIST]
    mov x24, #0
620: cmp x24, x23
    b.hs 621f
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl SYM(write_is_blank)
    cbz x0, 6205f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x0, u_f_append_notes
    ADDR x1, u_e_app_empty
    mov x2, #u_e_app_empty_len
    bl SYM(error_validation)
    b .uv_ret
6205:
    add x24, x24, #1
    b 620b

621: // Plan notes append per target
    ldr x22, [x19, #UC_NTARGETS]
    mov x24, #0
622: cmp x24, x22
    b.hs .uv_step8
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x25, x24, x10, x9
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_NOTES
    add x2, x25, #UT_OLD_NOTES
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [x26, #UE_APPEND_BLK]
    ldp x2, x3, [x25, #UT_OLD_NOTES]
    bl u_notes_ends_with
    cbz x0, 623f
    str xzr, [x25, #UT_NOTES_APPLIED]
    ldp x9, x10, [x25, #UT_OLD_NOTES]
    stp x9, x10, [x25, #UT_NEW_NOTES]
    b 624f
623:
    mov x9, #1
    str x9, [x25, #UT_NOTES_APPLIED]
    ldp x0, x1, [x25, #UT_OLD_NOTES]
    ldp x2, x3, [x26, #UE_APPEND_BLK]
    add x4, x25, #UT_NEW_NOTES
    bl u_notes_with_block
624:
    add x24, x24, #1
    b 622b

    // ---- Step 8: validate labels (--add-label, --remove-label, --set-labels) ----
.uv_step8:
    tbz x20, #UB_HAS_LABELS, .uv_step9
    ldp x22, x23, [x19, #UC_LABELS_IN]
    mov x24, #0
40: cmp x24, x23
    b.hs 42f
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl u_check_label
    cbz x0, 41f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    bl u_emit_label_err
    b .uv_ret
41: add x24, x24, #1
    b 40b

42: ldp x22, x23, [x19, #UC_LABELS_OUT]
    mov x24, #0
43: cmp x24, x23
    b.hs 45f
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl u_check_label
    cbz x0, 44f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    bl u_emit_label_err
    b .uv_ret
44: add x24, x24, #1
    b 43b

45: ldp x22, x23, [x19, #UC_LABELS_SET]
    mov x24, #0
46: cmp x24, x23
    b.hs .uv_step9
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    bl u_check_label
    cbz x0, 47f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    bl u_emit_label_err
    b .uv_ret
47: add x24, x24, #1
    b 46b

    // ---- Step 9: resolve_parent_update + validate_parent_updates (self-dep & cycle) ----
.uv_step9:
    tbz x20, #UB_PARENT, .uv_step10
    tbnz x20, #UB_PARENT_CLEAR, .uv_step10
    ldr x26, [sp, #368]             // ext
    ldr x0, [x19, #UC_SET]
    add x1, x21, #(UV_SETUP + SU_PREFIX)
    ldp x2, x3, [x26, #UE_PARENT_RAW]
    add x4, sp, #96                 // ID_RES *
    bl SYM(id_resolve)
    cbz x0, 48f
    cmn x0, #1
    b.eq .uv_not_mine
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .uv_ret
48: ldp x10, x11, [sp, #(96 + IDR_ID)]
    stp x10, x11, [x26, #UE_PARENT_ID]
    ldr x12, [sp, #(96 + IDR_INDEX)]
    str x12, [x26, #UE_PARENT_IDX]

    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    mov x24, #0
49: cmp x24, x22
    b.hs .uv_step10
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x10, [x25, #UT_SET_IDX]
    ldr x11, [x26, #UE_PARENT_IDX]
    cmp x10, x11
    b.ne 492f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldp x0, x1, [x25, #UT_ID]
    bl SYM(error_self_dependency)
    b .uv_ret
492:
    ldr x0, [x19, #UC_SET]
    mov x1, x10                     // from = tgt.set_idx
    mov x2, x11                     // goal = parent.set_idx
    bl u_is_parent_reached
    cmn x0, #1
    b.eq .uv_not_mine
    cbz x0, 495f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_par_cyc1
    mov x10, #u_e_par_cyc1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_par_cyc2
    mov x10, #u_e_par_cyc2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x26, #UE_PARENT_ID]
    stp x9, x10, [sp, #240]
    ADDR x9, u_e_par_cyc3
    mov x10, #u_e_par_cyc3_len
    stp x9, x10, [sp, #256]
    add x0, sp, #192
    mov x1, #5
    add x2, sp, #144
    bl u_cat
    ldp x0, x1, [sp, #144]
    bl SYM(error_dependency_cycle)
    b .uv_ret
495:
    add x24, x24, #1
    b 49b

    // ---- Step 10: validate_transition_to_in_progress (--claim eligibility + blockers) ----
.uv_step10:
    tbz x20, #UB_IS_START, .uv_step11
    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    tbz x20, #UB_CLAIM, 55f
    mov x24, #0
50: cmp x24, x22
    b.hs 55f
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x26, x12, x10, x9          // iss
    mov x0, x26
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    // 10a. tombstone?
    ldp x0, x1, [sp, #144]
    ADDR x2, u_lit_tombstone
    mov x3, #9
    bl u_str_eq
    cbz x0, 51f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_tomb
    mov x10, #u_e_claim_tomb_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_claim
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
51: // 10b. closed?
    ldp x0, x1, [sp, #144]
    ADDR x2, u_lit_closed
    mov x3, #6
    bl u_str_eq
    cbz x0, 52f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_closed1
    mov x10, #u_e_claim_closed1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_claim_closed2
    mov x10, #u_e_claim_closed2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #240]
    ADDR x9, u_e_claim_closed3
    mov x10, #u_e_claim_closed3_len
    stp x9, x10, [sp, #256]
    add x0, sp, #192
    mov x1, #5
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_claim
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
52: // 10c. deferred status OR defer_until > now?
    ldp x0, x1, [sp, #144]
    ADDR x2, u_lit_deferred
    mov x3, #8
    bl u_str_eq
    cbnz x0, 53f
    ldp x0, x1, [x26, #I_DEFER_UNTIL]
    cbz x1, 54f
    mov x0, x26
    mov x1, #I_DEFER_UNTIL
    add x2, sp, #160
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #160]
    cbz x1, 54f
    add x2, sp, #176                // DATE defer_dt
    bl SYM(date_read)
    cbnz x0, 54f
    ldr x9, [x19, #UC_NOW]          // now.sec
    ldr x10, [sp, #176]             // defer.sec
    cmp x9, x10
    b.lt 53f
    b.gt 54f
    ldr w9, [x19, #(UC_NOW + 8)]
    ldr w10, [sp, #(176 + 8)]
    cmp w9, w10
    b.hs 54f
53: ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_def1
    mov x10, #u_e_claim_def1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_claim_def2
    mov x10, #u_e_claim_def2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #240]
    ADDR x9, u_e_claim_def3
    mov x10, #u_e_claim_def3_len
    stp x9, x10, [sp, #256]
    add x0, sp, #192
    mov x1, #5
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_claim
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
54: add x24, x24, #1
    b 50b

55: // 10d. Blockers check (unless --force)
    tbnz x20, #UB_FORCE, .uv_step11
    mov x24, #0
56: cmp x24, x22
    b.hs .uv_step11
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x1, x12, x10, x9
    mov x0, x19
    add x2, sp, #392                // blks_arr
    add x3, sp, #400                // blks_cnt
    bl u_collect_blockers
    cbnz x0, .uv_not_mine
    ldr x26, [sp, #400]
    cbz x26, 59f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    lsl x0, x26, #1
    add x0, x0, #2
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x9, u_e_claim_blk
    mov x10, #u_e_claim_blk_len
    stp x9, x10, [x27]
    mov x28, #1
    mov x25, #0
57: cmp x25, x26
    b.hs 58f
    cbz x25, 571f
    ADDR x9, u_e_comma_sp
    mov x10, #2
    add x11, x27, x28, lsl #4
    stp x9, x10, [x11]
    add x28, x28, #1
571:
    ldr x9, [sp, #392]
    add x9, x9, x25, lsl #4
    ldp x10, x11, [x9]
    add x12, x27, x28, lsl #4
    stp x10, x11, [x12]
    add x28, x28, #1
    add x25, x25, #1
    b 57b
58: mov x0, x27
    mov x1, x28
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_claim
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
59: add x24, x24, #1
    b 56b

    // ---- Step 11: claim assignee guard + external_ref multi/duplicate guard ----
.uv_step11:
    tbz x20, #UB_CLAIM, .uv_s11b
    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    mov x24, #0
60: cmp x24, x22
    b.hs .uv_s11b
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_ASSIGNEE
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    add x2, sp, #160
    bl u_trim_utf8
    ldp x0, x1, [sp, #160]
    cbz x1, 61f
    ldp x2, x3, [x19, #UC_ACTOR]
    bl u_str_eq
    cbnz x0, 61f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_asgn1
    mov x10, #u_e_claim_asgn1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_claim_asgn2
    mov x10, #u_e_claim_asgn2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #240]
    add x0, sp, #192
    mov x1, #4
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_claim
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
61: add x24, x24, #1
    b 60b

.uv_s11b:
    // 11b. external_ref multi-issue & duplicate guard
    tbz x20, #UB_EXT_REF, .uv_step12
    ldr x26, [sp, #368]             // ext
    ldp x27, x28, [x26, #UE_EXT_REF]
    cbz x28, .uv_step12
    // Check if >1 distinct resolved ID in targets[]
    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    ldr x12, [x23, #UT_SET_IDX]     // first target's set_idx
    mov x24, #1
611: cmp x24, x22
    b.hs 612f
    mov x9, #UT_SIZE
    madd x10, x24, x9, x23
    ldr x11, [x10, #UT_SET_IDX]
    cmp x11, x12
    b.eq 6115f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_ext_multi1
    mov x10, #u_e_ext_multi1_len
    stp x9, x10, [sp, #192]
    stp x27, x28, [sp, #208]
    ADDR x9, u_e_ext_multi2
    mov x10, #u_e_ext_multi2_len
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_ext_ref
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
6115:
    add x24, x24, #1
    b 611b

612: // Scan all issues in set for duplicate external_ref on another issue
    ldr x9, [x19, #UC_SET]
    ldr x22, [x9, #S_COUNT]
    ldr x23, [x19, #UC_TARGETS]
    ldr x25, [x23, #UT_SET_IDX]     // first target's set_idx
    mov x24, #0                     // oi
613: cmp x24, x22
    b.hs .uv_step12
    cmp x24, x25
    b.eq 614f
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x24, x10, x9
    mov x1, #I_EXTERNAL_REF
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    mov x2, x27
    mov x3, x28
    bl u_str_eq
    cbz x0, 614f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x11, x24, x10, x9
    ADDR x9, u_e_ext_dup1
    mov x10, #u_e_ext_dup1_len
    stp x9, x10, [sp, #192]
    stp x27, x28, [sp, #208]
    ADDR x9, u_e_ext_dup2
    mov x10, #u_e_ext_dup2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x11, #I_ID]
    stp x9, x10, [sp, #240]
    add x0, sp, #192
    mov x1, #4
    add x2, sp, #144
    bl u_cat
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    b .uv_ret
614:
    add x24, x24, #1
    b 613b

    // ---- Step 12: bulk-label-only vs atomic batch, duplicate check, transition comment, if-unchanged, IssueValidator, labels, parent tombstone, OOR datetime ----
.uv_step12:
    // is_bulk_label_only = (add_only || rem_only) && !base_nonempty && !has_set_labels && !has_parent && !has_ticks && !append_notes
    mov x26, #0
    ldr x9, [sp, #464]              // base_nonempty
    cbnz x9, 65f
    tbnz x20, #UB_SET_LABELS, 65f
    tbnz x20, #UB_PARENT, 65f
    tbnz x20, #UB_HAS_TICKS, 65f
    tbnz x20, #UB_APPEND_NOTES, 65f
    ldr x9, [x19, #UC_NLABELS_IN]
    ldr x10, [x19, #UC_NLABELS_OUT]
    cbnz x9, 64f
    cbnz x10, 645f
    b 65f
64: cbnz x10, 65f
645:
    mov x26, #1
65: str x26, [x19, #UC_IS_BULK_LBL]

    ldr x22, [x19, #UC_NTARGETS]
    ldr x23, [x19, #UC_TARGETS]
    str xzr, [x19, #UC_NCHANGED]

    cbz x26, 70f
    // Bulk label add/remove path: compute labels per target (allows duplicate IDs)
    mov x24, #0
66: cmp x24, x22
    b.hs .uv_ok
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x1, x12, x10, x9
    mov x0, x19
    mov x2, x25
    bl u_compute_labels
    cbz x0, 67f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    tbnz x20, #UB_NO_DB, 665f
    mov x0, x19
    bl u_half_labels
665:
    ADDR x0, u_f_labels
    ADDR x1, u_e_lbl_64
    mov x2, #u_e_lbl_64_len
    bl SYM(error_validation)
    b .uv_ret
67: str xzr, [x25, #UT_HAS_SET]
    ldr x9, [x25, #UT_IS_RELABEL]
    ldr x10, [x25, #UT_DUP_OF]
    tbz x10, #63, 68f
    str x9, [x25, #UT_IS_WRITTEN]
    ldr x10, [x19, #UC_NCHANGED]
    add x10, x10, x9
    str x10, [x19, #UC_NCHANGED]
    b 69f
68: str xzr, [x25, #UT_IS_WRITTEN]
69: add x24, x24, #1
    b 66b

70: // Compute UT_PAR_CHANGED & UT_IS_ATOMIC for every target
    str xzr, [sp, #360]             // has_atomic = 0
    mov x24, #0
701: cmp x24, x22
    b.hs 705f
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23          // tgt
    str xzr, [x25, #UT_PAR_CHANGED]
    tbz x20, #UB_PARENT, 702f
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9           // iss
    lsr x1, x20, #UB_PARENT_CLEAR
    and x1, x1, #1
    ldr x9, [sp, #368]
    ldp x2, x3, [x9, #UE_PARENT_ID]
    bl u_parent_changed
    str x0, [x25, #UT_PAR_CHANGED]
702:
    // UT_IS_ATOMIC = base_nonempty || has_labels || UT_ACC_CHANGED || UT_NOTES_APPLIED
    ldr x9, [sp, #464]
    tst x20, #UH_HAS_LABELS
    cset x10, ne
    orr x9, x9, x10
    ldr x10, [x25, #UT_ACC_CHANGED]
    orr x9, x9, x10
    ldr x10, [x25, #UT_NOTES_APPLIED]
    orr x9, x9, x10
    str x9, [x25, #UT_IS_ATOMIC]
    ldr x10, [sp, #360]
    orr x10, x10, x9
    str x10, [sp, #360]
    add x24, x24, #1
    b 701b

705:
    ldr x9, [sp, #360]              // has_atomic
    cbnz x9, 710f
    // Non-atomic batch (no-op, --parent alone, or idempotent checklist/append-notes)
    mov x24, #0
706: cmp x24, x22
    b.hs .uv_s12d
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    str xzr, [x25, #UT_HAS_SET]
    str xzr, [x25, #UT_IS_RELABEL]
    ldr x10, [x25, #UT_DUP_OF]
    tbz x10, #63, 707f
    ldr x9, [x25, #UT_PAR_CHANGED]
    str x9, [x25, #UT_IS_WRITTEN]
    ldr x10, [x19, #UC_NCHANGED]
    add x10, x10, x9
    str x10, [x19, #UC_NCHANGED]
    b 708f
707:
    str xzr, [x25, #UT_IS_WRITTEN]
708:
    add x24, x24, #1
    b 706b

710: // 12a. Duplicate resolved ID check (only among targets with UT_IS_ATOMIC == 1)
    mov x24, #0
71: cmp x24, x22
    b.hs 716f
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x9, [x25, #UT_IS_ATOMIC]
    cbz x9, 715f
    ldr x10, [x25, #UT_DUP_OF]
    tbnz x10, #63, 715f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_dup_batch
    mov x10, #u_e_dup_batch_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_issue_ids
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
715:
    add x24, x24, #1
    b 71b

716: // 12b. Transition comment requires a real status transition
    tbz x20, #UB_TRANS_CMT, 72f
    mov x24, #0
717: cmp x24, x22
    b.hs 72f
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23
    ldr x9, [x25, #UT_IS_ATOMIC]
    cbz x9, 719f
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x20, x9
    b.ne 718f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_asgn1        // "issue "
    mov x10, #u_e_claim_asgn1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_tc_nost
    mov x10, #u_e_tc_nost_len
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_status
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
718: // When policy.yaml is active, u_check_policy_late checks same-status --transition-comment interleaved per target (PMF_CHECK_SAME_COMMENT)
    ldr x9, [sp, #368]
    ldr x9, [x9, #UE_POLICY]
    cbnz x9, 719f
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    ldp x2, x3, [x19, #UC_STATUS_NORM]
    bl u_str_eq
    cbz x0, 719f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x9, u_e_claim_asgn1        // "issue "
    mov x10, #u_e_claim_asgn1_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x25, #UT_ID]
    stp x9, x10, [sp, #208]
    ADDR x9, u_e_tc_same
    mov x10, #u_e_tc_same_len
    stp x9, x10, [sp, #224]
    add x0, sp, #192
    mov x1, #3
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_status
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret
719:
    add x24, x24, #1
    b 717b

72: // 12b2. Policy required_fields + gates + capacity checks (after same-status --transition-comment, before comment/IssueValidator)
    ldr x9, [sp, #384]
    cbz x9, 720f
    mov x0, x19
    bl u_check_policy_late
    cbnz x0, .uv_ret

720: // Allocate IssueValidator arrays once (max 24 entries)
    mov x0, #(24 * 8)
    bl SYM(arena_alloc)
    str x0, [sp, #448]              // vfields_ptr
    mov x0, #(24 * 16)
    bl SYM(arena_alloc)
    str x0, [sp, #456]              // vmsgs_ptr

    // Precompute UE_MAX_CMT_ID & comments_added = 0
    ldr x0, [x19, #UC_SET]
    bl u_max_comment_id
    ldr x9, [sp, #368]
    str x0, [x9, #UE_MAX_CMT_ID]
    str xzr, [sp, #344]             // comments_added = 0

    // 12c. Per-target precondition, transition comment, IssueValidator, label cap
    mov x24, #0
73: cmp x24, x22
    b.hs .uv_s12d
    mov x9, #UT_SIZE
    madd x25, x24, x9, x23          // tgt
    ldr x12, [x25, #UT_SET_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x26, x12, x10, x9          // iss

    ldr x9, [x25, #UT_IS_ATOMIC]
    cbnz x9, 730f
    // Non-atomic target in mixed batch
    str xzr, [x25, #UT_HAS_SET]
    str xzr, [x25, #UT_IS_RELABEL]
    ldr x10, [x25, #UT_DUP_OF]
    tbz x10, #63, 728f
    ldr x9, [x25, #UT_PAR_CHANGED]
    str x9, [x25, #UT_IS_WRITTEN]
    ldr x10, [x19, #UC_NCHANGED]
    add x10, x10, x9
    str x10, [x19, #UC_NCHANGED]
    b 729f
728:
    str xzr, [x25, #UT_IS_WRITTEN]
729:
    add x24, x24, #1
    b 73b

730: // 12c-i. Optimistic concurrency precondition (--if-unchanged)
    tbz x20, #UB_IF_UNCHANGED, 732f
    ldr x27, [sp, #368]             // ext
    ldr x9, [x27, #UE_IF_UNC_DT]
    ldr x10, [x26, #I_UPDATED_SEC]
    cmp x9, x10
    b.ne 731f
    ldr w9, [x27, #(UE_IF_UNC_DT + 8)]
    ldr w10, [x26, #I_UPDATED_NS]
    cmp w9, w10
    b.eq 732f
731:
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    // Format iss updated_at into [sp, #472]
    ldr x9, [x26, #I_UPDATED_SEC]
    ldr w10, [x26, #I_UPDATED_NS]
    str x9, [sp, #144]
    str w10, [sp, #(144 + 8)]
    str wzr, [sp, #(144 + 12)]
    add x0, sp, #144
    add x1, sp, #472
    bl SYM(write_date_str)
    add x0, x25, #UT_ID
    add x1, x27, #UE_IF_UNC_STR
    add x2, sp, #472
    bl SYM(error_update_precondition)
    b .uv_ret

732: // 12c-ii. Transition comment validation + SQLITE_FULL check
    tbz x20, #UB_TRANS_CMT, 735f
    ldr x27, [sp, #368]             // ext
    str xzr, [sp, #440]             // n_val_errs = 0
    ldp x0, x1, [x27, #UE_TCMT_TRIM]
    bl SYM(write_is_blank)
    cbz x0, 7321f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_content
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_empty
    mov x12, #u_e_v_empty_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
7321:
    ldp x0, x1, [x27, #UE_TCMT_TRIM]
    bl u_has_nul
    cbz x0, 7322f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_content
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
7322:
    ldp x0, x1, [x19, #UC_ACTOR]
    bl SYM(write_is_blank)
    cbz x0, 7323f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_author
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_empty
    mov x12, #u_e_v_empty_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
7323:
    ldr x9, [x19, #(UC_ACTOR + 8)]
    cmp x9, #200
    b.ls 7324f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_author
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_200
    mov x12, #u_e_v_200_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
7324:
    ldr x2, [sp, #440]
    cbz x2, 7325f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldr x0, [sp, #448]
    ldr x1, [sp, #456]
    bl u_emit_val_errors
    b .uv_ret
7325:
    ldr x9, [sp, #344]
    add x9, x9, #1
    str x9, [sp, #344]
    mov x10, #0x7fffffffffffffff
    ldr x11, [x27, #UE_MAX_CMT_ID]
    sub x10, x10, x11
    cmp x9, x10
    b.ls 735f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x0, u_e_db_full
    mov x1, #u_e_db_full_len
    bl SYM(error_database)
    b .uv_ret

735: // 12c-iii. Compute has_set_clauses = has_field_texts || claim || status || (prio && prio != cur_prio) || acc_changed || notes_applied
    mov x0, x20
    bl u_has_field_texts
    mov x27, x0
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x20, x9
    cset x9, ne
    orr x27, x27, x9
    tbz x20, #UB_PRIORITY, 74f
    ldr w9, [x26, #I_PRIORITY]
    ldr x10, [x19, #UC_PRIO_VAL]
    cmp x9, x10
    cset x11, ne
    orr x27, x27, x11
74: ldr x9, [x25, #UT_ACC_CHANGED]
    orr x27, x27, x9
    ldr x9, [x25, #UT_NOTES_APPLIED]
    orr x27, x27, x9
    str x27, [x25, #UT_HAS_SET]

    cbz x27, 88f
    // Run IssueValidator::validate in br's exact field order!
    str xzr, [sp, #440]             // n_val_errs = 0

    // 1. title (new or existing)
    tbz x20, #UB_TITLE, 740f
    ldp x0, x1, [x21, #UV_TITLE]
    stp x0, x1, [sp, #144]
    b 741f
740:
    mov x0, x26
    mov x1, #I_TITLE
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
741:
    ldp x0, x1, [sp, #144]
    bl SYM(write_is_blank)
    cbz x0, 742f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_title
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_empty
    mov x12, #u_e_v_empty_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
742:
    ldp x0, x1, [sp, #144]
    bl u_utf8_chars
    cmp x0, #500
    b.ls 743f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_title
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_500
    mov x12, #u_e_v_500_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
743:
    ldp x0, x1, [sp, #144]
    bl u_has_nul
    cbz x0, 75f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_title
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

75: // 2. NUL check on supplied description, design, acceptance_criteria, prerequisites, notes
    mov x28, #0                     // fi = 0..4
750:
    cmp x28, #5
    b.hs 758f
    add x9, x28, #1
    lsr x10, x20, x9
    tbz x10, #0, 759f
    lsl x9, x9, #4
    add x9, x21, x9
    ldp x0, x1, [x9]
    bl u_has_nul
    cbz x0, 759f
    cmp x28, #0
    b.eq 751f
    cmp x28, #1
    b.eq 752f
    cmp x28, #2
    b.eq 753f
    cmp x28, #3
    b.eq 754f
    ADDR x11, u_f_notes
    b 755f
751: ADDR x11, u_f_description
    b 755f
752: ADDR x11, u_f_design
    b 755f
753: ADDR x11, u_f_ac
    b 755f
754: ADDR x11, u_f_prereq
755: ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
759:
    add x28, x28, #1
    b 750b

758: // 2b. NUL check on --append-notes
    tbz x20, #UB_APPEND_NOTES, 76f
    ldr x9, [sp, #368]
    ldp x0, x1, [x9, #UE_APPEND_BLK]
    bl u_has_nul
    cbz x0, 76f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_notes
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

76: // 3. status (if target_status set: NUL, >50 chars)
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x20, x9
    b.eq 77f
    ldp x0, x1, [x19, #UC_STATUS_NORM]
    bl u_has_nul
    cbz x0, 761f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_status
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
761:
    ldp x0, x1, [x19, #UC_STATUS_NORM]
    bl u_utf8_chars
    cmp x0, #50
    b.ls 77f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_status
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_st50
    mov x12, #u_e_v_st50_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

77: // 4. issue_type (if --type: NUL, >50 chars)
    tbz x20, #UB_TYPE, 78f
    ldp x0, x1, [x19, #UC_TYPE_NORM]
    bl u_has_nul
    cbz x0, 771f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_issue_type
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
771:
    ldp x0, x1, [x19, #UC_TYPE_NORM]
    bl u_utf8_chars
    cmp x0, #50
    b.ls 78f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_issue_type
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_tp50
    mov x12, #u_e_v_tp50_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

78: // 5. effective assignee (claim -> actor; else --assignee if non-empty): NUL, >200 chars
    tbnz x20, #UB_CLAIM, 780f
    tbz x20, #UB_ASSIGNEE, 79f
    ldp x0, x1, [x21, #UV_ASSIGNEE]
    cbz x1, 79f
    stp x0, x1, [sp, #144]
    b 781f
780:
    ldp x0, x1, [x19, #UC_ACTOR]
    stp x0, x1, [sp, #144]
781:
    ldp x0, x1, [sp, #144]
    bl u_has_nul
    cbz x0, 782f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_assignee
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
782:
    ldp x0, x1, [sp, #144]
    bl u_utf8_chars
    cmp x0, #200
    b.ls 79f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_assignee
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_200
    mov x12, #u_e_v_200_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

79: // 6. effective owner (--owner if non-empty): NUL, >200 chars
    tbz x20, #UB_OWNER, 795f
    ldp x0, x1, [x21, #UV_OWNER]
    cbz x1, 795f
    stp x0, x1, [sp, #144]
    bl u_has_nul
    cbz x0, 791f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_owner
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
791:
    ldp x0, x1, [sp, #144]
    bl u_utf8_chars
    cmp x0, #200
    b.ls 795f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_owner
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_200
    mov x12, #u_e_v_200_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

795: // 7. effective external_ref (non-empty): NUL, >200 bytes, whitespace
    tbz x20, #UB_EXT_REF, 80f
    ldr x9, [sp, #368]
    ldp x0, x1, [x9, #UE_EXT_REF]
    cbz x1, 80f
    stp x0, x1, [sp, #144]
    bl u_has_nul
    cbz x0, 796f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_ext_ref
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_nul
    mov x12, #u_e_v_nul_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
796:
    ldr x9, [sp, #152]              // byte length!
    cmp x9, #200
    b.ls 797f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_ext_ref
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_200
    mov x12, #u_e_v_200_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
797:
    ldp x0, x1, [sp, #144]
    bl u_has_white
    cbz x0, 80f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_ext_ref
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_ext_ws
    mov x12, #u_e_ext_ws_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

80: // 8. updated_at < created_at? (now < iss->created)
    ldr x9, [x19, #UC_NOW]          // now.sec
    ldr x10, [x26, #I_CREATED_SEC]
    cmp x9, x10
    b.lt 81f
    b.gt 815f
    ldr w9, [x19, #(UC_NOW + 8)]
    ldr w10, [x26, #I_CREATED_NS]
    cmp w9, w10
    b.hs 815f
81: ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_updated_at
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_v_upd_before
    mov x12, #u_e_v_upd_before_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

815: // 9. estimated_minutes (< 0 or > 525960)
    tbz x20, #UB_ESTIMATE, 82f
    ldr x9, [x19, #UC_EST_VAL]
    cmp x9, #0
    b.ge 816f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_est_mins
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_est_neg
    mov x12, #u_e_est_neg_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]
    b 82f
816:
    movz x10, #0x0688
    movk x10, #0x0008, lsl #16      // 525960 = 0x80688
    cmp x9, x10
    b.le 82f
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    ADDR x11, u_f_est_mins
    str x11, [x10, x9, lsl #3]
    ldr x10, [sp, #456]
    add x10, x10, x9, lsl #4
    ADDR x11, u_e_est_max
    mov x12, #u_e_est_max_len
    stp x11, x12, [x10]
    add x9, x9, #1
    str x9, [sp, #440]

82: // If any IssueValidator errors accumulated, emit them!
    ldr x2, [sp, #440]
    cbz x2, 88f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ldr x0, [sp, #448]
    ldr x1, [sp, #456]
    bl u_emit_val_errors
    b .uv_ret

88: // Labels computation & 64-label cap for this target
    mov x0, x19
    mov x1, x26
    mov x2, x25
    bl u_compute_labels
    cbz x0, 89f
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    ADDR x0, u_f_labels
    ADDR x1, u_e_lbl_64
    mov x2, #u_e_lbl_64_len
    bl SYM(error_validation)
    b .uv_ret

89: // is_written = has_set_clauses || is_relabelled || parent_changed
    ldr x9, [x25, #UT_HAS_SET]
    ldr x10, [x25, #UT_IS_RELABEL]
    orr x9, x9, x10
    ldr x10, [x25, #UT_PAR_CHANGED]
    orr x9, x9, x10
    str x9, [x25, #UT_IS_WRITTEN]
    ldr x10, [x19, #UC_NCHANGED]
    add x10, x10, x9
    str x10, [x19, #UC_NCHANGED]
    add x24, x24, #1
    b 73b

.uv_s12d:
    tbnz x20, #UB_OOR_DT, .uv_s12e  // met by the first re-read, before the parents
    // 12d. apply_parent_update: cannot depend on tombstone issue. `br` looks only where the parent is another one than before
    tbz x20, #UB_PARENT, .uv_s12e
    tbnz x20, #UB_PARENT_CLEAR, .uv_s12e
    ldr x9, [x19, #UC_TARGETS]
    ldr x10, [x19, #UC_NTARGETS]
900: cbz x10, .uv_s12e
    ldr x11, [x9, #UT_PAR_CHANGED]
    cbnz x11, 9005f
    add x9, x9, #UT_SIZE
    sub x10, x10, #1
    b 900b
9005:
    ldr x26, [sp, #368]
    ldr x12, [x26, #UE_PARENT_IDX]
    ldr x9, [x19, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    mov x1, #I_STATUS
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, .uv_not_mine
    ldp x0, x1, [sp, #144]
    ADDR x2, u_lit_tombstone
    mov x3, #9
    bl u_str_eq
    cbz x0, .uv_s12e
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    tbnz x20, #UB_NO_DB, 902f
    mov x0, x19                     // with a database, title and labels and the rest are stored by now
    bl u_half_no_parent
902:
    ADDR x9, u_e_par_tomb
    mov x10, #u_e_par_tomb_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x26, #UE_PARENT_ID]
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #144
    bl u_cat
    ADDR x0, u_f_depends_on_id
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b .uv_ret

.uv_s12e:
    // 12e. Re-read after update: out-of-0000..9999 relative datetime
    tbz x20, #UB_OOR_DT, .uv_ok
    ldr x9, [sp, #384]
    cbz x9, .uv_probe_err
    tbnz x20, #UB_NO_DB, 903f
    tbnz x20, #UB_HAS_LABELS, 903f  // `br` reads the issue again before its first label, and then nothing at all is stored
    mov x0, x19
    bl u_half_no_parent
903:
    ldr x26, [sp, #368]
    ADDR x9, u_e_unparse_dt
    mov x10, #u_e_unparse_dt_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x26, #UE_OOR_DT]
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    mov x1, #2
    add x2, sp, #144
    bl u_cat
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    b .uv_ret

.uv_ok:
    mov x0, #0
    b .uv_ret
.uv_probe_err:
    mov x0, #1
    b .uv_ret
.uv_not_mine:
    mov x0, #NOT_MINE
.uv_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #544
    ret

// u_half_labels(x0 = U_CTX *ctx): some label of --add-label finds an issue with 64. `br` stores label by label, each for all issues at once:
// makes the plan again with the labels before that one, and says so in UC_HALF when they change anything.
.p2align 2
u_half_labels:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldr x20, [x19, #UC_NLABELS_IN]
    mov x21, #0                     // so many labels go
1:  cmp x21, x20
    b.hs 4f                         // the last round is the one that doesn't go, so this isn't reached
    add x9, x21, #1
    str x9, [x19, #UC_NLABELS_IN]
    mov x22, #0
2:  ldr x9, [x19, #UC_NTARGETS]
    cmp x22, x9
    b.hs 3f
    mov x0, x19
    mov x1, x22
    bl u_half_one
    cbnz x0, 4f
    add x22, x22, #1
    b 2b
3:  add x21, x21, #1
    b 1b
4:  str x21, [x19, #UC_NLABELS_IN]
    str xzr, [x19, #UC_NCHANGED]
    cbz x21, 7f
    mov x22, #0
    mov x23, #0                     // so many issues change
5:  ldr x9, [x19, #UC_NTARGETS]
    cmp x22, x9
    b.hs 6f
    mov x0, x19
    mov x1, x22
    bl u_half_one
    ldr x9, [x19, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x24, x22, x10, x9
    str xzr, [x24, #UT_HAS_SET]
    str xzr, [x24, #UT_IS_WRITTEN]
    ldr x10, [x24, #UT_DUP_OF]
    tbz x10, #63, 55f
    ldr x9, [x24, #UT_IS_RELABEL]
    str x9, [x24, #UT_IS_WRITTEN]
    add x23, x23, x9
55: add x22, x22, #1
    b 5b
6:  str x23, [x19, #UC_NCHANGED]
    cmp x23, #0
    cset x9, ne
    str x9, [x19, #UC_HALF]
7:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// u_half_no_parent(x0 = U_CTX *ctx): the plan without the parents, which `br` hadn't come to. UC_HALF says whether anything is left of it.
.p2align 2
u_half_no_parent:
    ldr x9, [x0, #UC_HAS]
    mov x10, #1
    bic x9, x9, x10, lsl #UB_PARENT
    str x9, [x0, #UC_HAS]
    mov x12, #0
    ldr x9, [x0, #UC_TARGETS]
    ldr x10, [x0, #UC_NTARGETS]
1:  cbz x10, 2f
    str xzr, [x9, #UT_PAR_CHANGED]
    ldr x11, [x9, #UT_HAS_SET]
    ldr x13, [x9, #UT_IS_RELABEL]
    orr x11, x11, x13
    ldr x13, [x9, #UT_DUP_OF]
    cmp x13, #0
    csel x11, x11, xzr, lt
    str x11, [x9, #UT_IS_WRITTEN]
    add x12, x12, x11
    add x9, x9, #UT_SIZE
    sub x10, x10, #1
    b 1b
2:  str x12, [x0, #UC_NCHANGED]
    cmp x12, #0
    cset x9, ne
    str x9, [x0, #UC_HALF]
    ret

// u_half_one(x0 = U_CTX *ctx, x1 = number of the target) -> u_compute_labels for it.
.p2align 2
u_half_one:
    ldr x9, [x0, #UC_TARGETS]
    mov x10, #UT_SIZE
    madd x2, x1, x10, x9
    ldr x11, [x2, #UT_SET_IDX]
    ldr x9, [x0, #UC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x1, x11, x10, x9
    b u_compute_labels

// ============================================================================
// SECTION 7: Apply mutations to ISSUE structs
// ============================================================================

// u_apply_target(x0 = U_CTX *ctx, x1 = U_TGT *tgt, x2 = ISSUE *iss):
// Snapshots *iss into tgt->UT_BEFORE, mutates *iss in place if UT_IS_WRITTEN, and stores tgt->UT_AFTER.
.p2align 2
u_apply_target:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // ctx
    mov x20, x1                     // tgt
    mov x21, x2                     // iss
    ldr x22, [x19, #UC_HAS]
    ldr x23, [x19, #UC_VALS]
    ldr x24, [x19, #UC_EXT]

    // Snapshot before (640B)
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #UT_BEFORE]
    mov x1, x21
    bl u_copy_issue

    // If not written, after = before copy (no mutation)
    ldr x9, [x20, #UT_IS_WRITTEN]
    cbz x9, .uat_done

    // Apply direct text fields
    tbz x22, #UB_TITLE, 1f
    mov x0, x21
    mov x1, #I_TITLE
    ldp x2, x3, [x23, #UV_TITLE]
    bl u_set_field_str
1:  tbz x22, #UB_DESC, 2f
    mov x0, x21
    mov x1, #I_DESCRIPTION
    ldp x2, x3, [x23, #UV_DESC]
    bl u_set_field_str
2:  tbz x22, #UB_DESIGN, 3f
    mov x0, x21
    mov x1, #I_DESIGN
    ldp x2, x3, [x23, #UV_DESIGN]
    bl u_set_field_str
3:  tbz x22, #UB_AC, 4f
    mov x0, x21
    mov x1, #I_ACCEPTANCE
    ldp x2, x3, [x23, #UV_AC]
    bl u_set_field_str
4:  tbz x22, #UB_PREREQ, 5f
    mov x0, x21
    mov x1, #I_PREREQUISITES
    ldp x2, x3, [x23, #UV_PREREQ]
    bl u_set_field_str
5:  tbz x22, #UB_NOTES, 55f
    mov x0, x21
    mov x1, #I_NOTES
    ldp x2, x3, [x23, #UV_NOTES]
    bl u_set_field_str
55: // --append-notes (takes effect when UT_NOTES_APPLIED == 1)
    ldr x9, [x20, #UT_NOTES_APPLIED]
    cbz x9, 56f
    mov x0, x21
    mov x1, #I_NOTES
    ldp x2, x3, [x20, #UT_NEW_NOTES]
    bl u_set_field_str
56: // Checklist edits (--check/uncheck/add-acceptance)
    ldr x9, [x20, #UT_ACC_CHANGED]
    cbz x9, 6f
    mov x0, x21
    mov x1, #I_ACCEPTANCE
    ldp x2, x3, [x20, #UT_NEW_AC]
    bl u_set_field_str
6:  tbz x22, #UB_TYPE, 7f
    mov x0, x21
    mov x1, #I_TYPE
    ldp x2, x3, [x19, #UC_TYPE_NORM]
    bl u_set_field_str
7:  tbz x22, #UB_OWNER, 8f
    mov x0, x21
    mov x1, #I_OWNER
    ldp x2, x3, [x23, #UV_OWNER]
    bl u_set_field_str
8:  tbz x22, #UB_SOURCE_REPO, 9f
    ldp x2, x3, [x23, #UV_SOURCE_REPO]
    cbnz x3, 81f
    ADDR x2, u_lit_dot              // S14: empty --source-repo becomes "."
    mov x3, #1
81: mov x0, x21
    mov x1, #I_SOURCE_REPO
    bl u_set_field_str
9:  tbz x22, #UB_SOURCE_REPO_PATH, 91f
    mov x0, x21
    mov x1, #I_SOURCE_REPO_PATH
    ldp x2, x3, [x23, #UV_SOURCE_REPO_PATH]
    bl u_set_field_str

91: // --due
    tbz x22, #UB_DUE, 92f
    tbnz x22, #UB_DUE_CLEAR, 911f
    ldp x2, x3, [x24, #UE_DUE_STR]
    b 912f
911:
    mov x2, #0
    mov x3, #0
912:
    mov x0, x21
    mov x1, #I_DUE_AT
    bl u_set_field_str

92: // --defer
    tbz x22, #UB_DEFER, 93f
    tbnz x22, #UB_DEFER_CLEAR, 921f
    ldp x2, x3, [x24, #UE_DEFER_STR]
    ldr x9, [x24, #UE_DEFER_DT]
    str x9, [x21, #I_DEFER_SEC]
    b 922f
921:
    mov x2, #0
    mov x3, #0
    mov x9, #1
    lsl x9, x9, #63                 // INT64_MIN
    str x9, [x21, #I_DEFER_SEC]
922:
    mov x0, x21
    mov x1, #I_DEFER_UNTIL
    bl u_set_field_str

93: // --estimate
    tbz x22, #UB_ESTIMATE, 94f
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_MINUTES
    str w9, [x21, #I_BITS]
    ldr x9, [x19, #UC_EST_VAL]
    str x9, [x21, #I_MINUTES]

94: // --external-ref
    tbz x22, #UB_EXT_REF, 95f
    ldp x2, x3, [x24, #UE_EXT_REF]
    cbnz x3, 941f
    mov x2, #0
941:
    mov x0, x21
    mov x1, #I_EXTERNAL_REF
    bl u_set_field_str

95: // --agent-context
    tbz x22, #UB_AGENT_CTX, 10f
    ldp x2, x3, [x24, #UE_AGENT_CANON]
    cbnz x3, 951f
    mov x2, #0
951:
    mov x0, x21
    mov x1, #I_AGENT_CONTEXT
    bl u_set_field_str

10: // Priority
    tbz x22, #UB_PRIORITY, 11f
    ldr x9, [x19, #UC_PRIO_VAL]
    str w9, [x21, #I_PRIORITY]

11: // Assignee (--claim overrides --assignee)
    tbnz x22, #UB_CLAIM, 110f
    tbz x22, #UB_ASSIGNEE, 12f
    mov x0, x21
    mov x1, #I_ASSIGNEE
    ldp x2, x3, [x23, #UV_ASSIGNEE]
    cbnz x3, 105f
    mov x2, #0                      // none, and not an empty one
105:
    bl u_set_field_str
    b 12f
110:
    mov x0, x21
    mov x1, #I_ASSIGNEE
    ldp x2, x3, [x19, #UC_ACTOR]
    bl u_set_field_str

12: // Status (--claim or --status) + clear closed/deleted metadata (S14.11)
    mov x9, #(UH_CLAIM | UH_STATUS)
    tst x22, x9
    b.eq 15f
    mov x0, x21
    mov x1, #I_STATUS
    ldp x2, x3, [x19, #UC_STATUS_NORM]
    bl u_set_field_str
    ldr w9, [x21, #I_BITS]
    tst w9, #IB_TERMINAL
    b.eq 121f
    str xzr, [x21, #I_BYPASS]       // reopened: what is known of its close goes
121:
    bic w9, w9, #IB_TERMINAL
    str w9, [x21, #I_BITS]
    mov x0, x21
    mov x1, #I_CLOSED_AT
    mov x2, #0
    mov x3, #0
    bl u_set_field_str
    mov x0, x21
    mov x1, #I_CLOSE_REASON
    mov x2, #0
    mov x3, #0
    bl u_set_field_str
    mov x0, x21
    mov x1, #I_CLOSED_BY_SESSION
    mov x2, #0
    mov x3, #0
    bl u_set_field_str
    // Clear deleted_at/deleted_by/delete_reason only if deleted_at was present
    ldr x9, [x21, #(I_DELETED_AT + 8)]
    cbz x9, 15f
    mov x0, x21
    mov x1, #I_DELETED_AT
    mov x2, #0
    mov x3, #0
    bl u_set_field_str
    mov x0, x21
    mov x1, #I_DELETED_BY
    mov x2, #0
    mov x3, #0
    bl u_set_field_str
    mov x0, x21
    mov x1, #I_DELETE_REASON
    mov x2, #0
    mov x3, #0
    bl u_set_field_str

15: // Labels (if relabelled)
    ldr x9, [x20, #UT_IS_RELABEL]
    cbz x9, 155f
    ldp x9, x10, [x20, #UT_LBL_AFTER]
    str x9, [x21, #I_LABELS]
    str w10, [x21, #I_NLABELS]

155: // Parent-child dependency (if UT_PAR_CHANGED)
    ldr x9, [x20, #UT_PAR_CHANGED]
    cbz x9, 16f
    mov x0, x19
    mov x1, x21
    bl u_rewrite_parent_deps

16: // updated_at = now
    mov x0, x21
    mov x1, #I_UPDATED_AT
    ldp x2, x3, [x19, #UC_NOW_STR]
    bl u_set_field_str
    ldr x9, [x19, #UC_NOW]
    ldr w10, [x19, #(UC_NOW + 8)]
    str x9, [x21, #I_UPDATED_SEC]
    str w10, [x21, #I_UPDATED_NS]

.uat_done:
    // Save after copy (640B) for Step 5 output (never aliases later memory)
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #UT_AFTER]
    mov x1, x21
    bl u_copy_issue

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 8: write_one callback & multi/no-op/error transaction runner
// ============================================================================

// u_wish(x0 = U_CTX *) -> x0 = WISH *: what was asked for, as the tables tell it (api.h).
.p2align 2
u_wish:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    ldp x9, x10, [x19, #UC_LABELS_IN]
    stp x9, x10, [x0, #WH_IN]
    ldp x9, x10, [x19, #UC_LABELS_OUT]
    stp x9, x10, [x0, #WH_OUT]
    ldp x9, x10, [x19, #UC_LABELS_SET]
    stp x9, x10, [x0, #WH_SET]
    ldr x11, [x19, #UC_HAS]
    ubfx x9, x11, #UB_SET_LABELS, #1
    str x9, [x0, #WH_SETS]
    ubfx x9, x11, #UB_TITLE, #1
    str x9, [x0, #WH_TITLE]
    ubfx x9, x11, #UB_STATUS, #1
    ubfx x10, x11, #UB_DUE, #1
    orr x9, x9, x10, lsl #1         // WHB_DUE
    ubfx x10, x11, #UB_DEFER, #1
    orr x9, x9, x10, lsl #2         // WHB_DEFER
    ubfx x10, x11, #UB_OWNER, #1
    orr x9, x9, x10, lsl #5         // WHB_OWNER
    ubfx x10, x11, #UB_AGENT_CTX, #1
    orr x9, x9, x10, lsl #6         // WHB_CONTEXT
    ubfx x10, x11, #UB_AGENT_CTX_FILE, #1
    orr x9, x9, x10, lsl #6
    ubfx x10, x11, #UB_AGENT_CTX_CLEAR, #1
    orr x9, x9, x10, lsl #6
    ubfx x10, x11, #UB_STATUS, #1
    orr x9, x9, x10, lsl #7         // WHB_SAID
    ubfx x10, x11, #UB_CLAIM, #1
    orr x9, x9, x10, lsl #7
    str x9, [x0, #WH_STATUS]
    tbz x11, #UB_TRANS_CMT, 1f
    ldr x9, [x19, #UC_EXT]
    ldp x9, x10, [x9, #UE_TCMT_TRIM]
    stp x9, x10, [x0, #WH_COMMENT]
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// u_waits_anew(x0 = U_CTX *, x1 = CHANGE *): a status or a parent that the line names lets `br` make the table of blocked issues anew. 0 or NOT_MINE
.p2align 2
u_waits_anew:
    ldr x9, [x0, #UC_HAS]
    mov x0, x1
    tbnz x9, #UB_STATUS, 1f
    tbnz x9, #UB_PARENT, 1f
    mov x0, #0
    ret
1:  b SYM(change_waits_anew)

// u_change(x0 = CHANGE *, x1 = before, x2 = after, x3 = 1 if a column of the issue was set): labels and parents alone only touch it
.p2align 2
u_change:
    cbz x3, 1f
    b SYM(change_issue)
1:  b SYM(change_touch)

// u_wish_labels(x0 = CHANGE *, x1 = const ISSUE *after, x2 = 1 if a column of the issue was set): change_labels, if there is something to do.
.p2align 2
u_wish_labels:
    ldr x9, [x0, #CH_WISH]
    ldr x10, [x9, #WH_WRITTEN]
    orr x10, x10, x2
    str x10, [x9, #WH_WRITTEN]
    ldr x10, [x9, #(WH_IN + 8)]
    ldr x11, [x9, #(WH_OUT + 8)]
    orr x10, x10, x11
    ldr x11, [x9, #WH_SETS]
    orr x10, x10, x11
    cbz x10, 1f
    b SYM(change_labels)
1:  mov x0, #0
    ret

// u_wish_rest(x0 = U_CTX *, x1 = CHANGE *): what br does behind the change of all issues. Labels alone go label by label, and not issue by
// issue (can_use_bulk_label_only_route), and the parents come last. 0 or NOT_MINE.
.p2align 2
u_wish_rest:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #UC_IS_BULK_LBL]
    cbz x9, 6f
    ldr x21, [x20, #CH_WISH]
    ldp x23, x24, [x21, #WH_IN]
    mov x28, #WH_IN
    cbnz x24, 1f
    ldp x23, x24, [x21, #WH_OUT]
    mov x28, #WH_OUT
1:  cbz x24, 9f                     // the labels
    add x9, x21, x28
    mov x10, #1
    stp x23, x10, [x9]              // the wish is this one alone. A label that was there before finds nothing to do
    ldr x25, [x19, #UC_TARGETS]
    ldr x26, [x19, #UC_NTARGETS]
2:  cbz x26, 4f
    ldr x9, [x25, #UT_IS_WRITTEN]
    cbz x9, 3f
    mov x0, x20
    ldr x1, [x25, #UT_AFTER]
    bl SYM(change_labels)
    cbnz x0, 10f
3:  add x25, x25, #UT_SIZE
    sub x26, x26, #1
    b 2b
4:  add x23, x23, #16
    sub x24, x24, #1
    b 1b
6:  ldr x9, [x19, #UC_HAS]
    tbz x9, #UB_PARENT, 9f
    ldr x25, [x19, #UC_TARGETS]
    ldr x26, [x19, #UC_NTARGETS]
7:  cbz x26, 9f
    ldr x9, [x25, #UT_IS_WRITTEN]
    cbz x9, 8f
    mov x0, x20
    ldr x1, [x25, #UT_AFTER]
    bl SYM(change_parent)
    cbnz x0, 10f
8:  add x25, x25, #UT_SIZE
    sub x26, x26, #1
    b 7b
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_write_one_cb(x0 = ISSUE *iss, x1 = CHANGE *ch, x2 = void *more [U_CTX *]):
// Called by write.S::write_one under locks for single-ID mutating writes.
.p2align 2
u_write_one_cb:
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = DATE whole_now (16)
    // [sp, #80..175]  = COMMENT cmt (96)
    // [sp, #176..183] = uint64_t new_cmt_id
    // [sp, #192..255] = STR attr4[4] (64B)
    mov x19, x0                     // iss (freshly reloaded under locks!)
    mov x20, x1                     // ch
    mov x21, x2                     // ctx

    // Sync UC_NOW & UC_NOW_STR & UE_WHOLE_NOW_STR & UC_ACTOR from ch
    ldr x9, [x20, #CH_NOW]
    ldr x10, [x20, #(CH_NOW + 8)]
    str x9, [x21, #UC_NOW]
    str x10, [x21, #(UC_NOW + 8)]
    add x0, x20, #CH_NOW
    add x1, x21, #UC_NOW_STR
    bl SYM(write_date_str)
    ldr x9, [x21, #UC_NOW]
    str x9, [sp, #64]
    str xzr, [sp, #72]
    ldr x22, [x21, #UC_EXT]
    add x0, sp, #64
    add x1, x22, #UE_WHOLE_NOW_STR
    bl SYM(write_date_str)
    ldp x9, x10, [x20, #CH_ACTOR]
    stp x9, x10, [x21, #UC_ACTOR]

    // Reload full SET under locks for TOCTOU re-validation (blockers, labels, etc.)
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x0, [x20, #CH_SETUP]
    mov x1, x22
    bl SYM(issue_all)
    cbnz x0, .uwoc_not_mine
    str x22, [x21, #UC_SET]

    // Check store_waits in DB mode
    str xzr, [x21, #UC_HAS_WAITS]
    ldr x9, [x20, #CH_PAGER]
    cbz x9, 1f
    ldr x0, [x20, #CH_SETUP]
    add x1, x21, #UC_WAITS
    add x2, x21, #UC_NWAITS
    bl SYM(store_waits)
    cbnz x0, 1f
    mov x9, #1
    str x9, [x21, #UC_HAS_WAITS]

1:  // Re-validate under locks (with emit_errors = 1)
    mov x0, x21
    mov x1, #1
    bl u_validate_and_plan
    ldr x9, [x21, #UC_HALF]
    cbnz x9, .uwoc_not_mine
    cbnz x0, .uwoc_ret

    // Must still be mutating (if concurrent writer made it a no-op, return NOT_MINE cleanly)
    ldr x9, [x21, #UC_NCHANGED]
    cmp x9, #1
    b.ne .uwoc_not_mine

    // Apply mutation to *iss
    mov x0, x21
    ldr x1, [x21, #UC_TARGETS]      // targets[0]
    mov x2, x19                     // iss
    bl u_apply_target

    // If DB mode (ch->pager != 0), write SQLite tables & indexes via tables.S
    ldr x9, [x20, #CH_PAGER]
    cbz x9, 5f
    ldr x9, [x21, #UC_IS_BULK_LBL]
    cbnz x9, 31f
    ldr x0, [x21, #UC_VALS]
    add x0, x0, #UV_LINE
    mov x1, #3
    add x2, sp, #192
    bl SYM(change_resolve_attr)
    add x0, sp, #192
    bl SYM(change_set_attribution)
    b 32f
31: mov x0, #0
    bl SYM(change_set_attribution)
32: ldr x23, [x21, #UC_TARGETS]
    mov x0, x21
    bl u_wish
    str x0, [x20, #CH_WISH]
    mov x0, x20                     // CHANGE *
    ldr x1, [x23, #UT_BEFORE]       // const ISSUE *before
    mov x2, x19                     // const ISSUE *after
    ldr x3, [x23, #UT_HAS_SET]
    bl u_change
    cbnz x0, .uwoc_ret
    mov x0, x20
    mov x1, x19
    ldr x2, [x23, #UT_HAS_SET]
    bl u_wish_labels
    cbnz x0, .uwoc_ret
    // Parent updates are unattributed in br (events.rt::push_updated)
    mov x0, #0
    bl SYM(change_set_attribution)
    ldr x9, [x21, #UC_HAS]
    tbz x9, #UB_PARENT, 4f
    mov x0, x20
    mov x1, x19
    bl SYM(change_parent)
    cbnz x0, .uwoc_ret
4:  mov x0, x21
    mov x1, x20
    bl u_waits_anew
    cbnz x0, .uwoc_ret

    // Transition comment in DB mode
    ldr x9, [x21, #UC_HAS]
    tbz x9, #UB_TRANS_CMT, .uwoc_ok
    ldr x24, [x21, #UC_EXT]
    str xzr, [sp, #(80 + C_NUMBER)]
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [sp, #(80 + C_ISSUE_ID)]
    ldp x9, x10, [x21, #UC_ACTOR]
    stp x9, x10, [sp, #(80 + C_AUTHOR)]
    ldp x9, x10, [x24, #UE_TCMT_TRIM]
    stp x9, x10, [sp, #(80 + C_TEXT)]
    ldp x9, x10, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x10, [sp, #(80 + C_CREATED_AT)]
    ldr x9, [x21, #UC_NOW]
    str x9, [sp, #(80 + C_ORDER)]
    str xzr, [sp, #(80 + C_ORDER + 8)]
    mov x0, x20
    mov x1, x19
    add x2, sp, #80
    add x3, sp, #176
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .uwoc_full
    cbnz x0, .uwoc_ret
    ldr x9, [sp, #176]
    str x9, [sp, #(80 + C_NUMBER)]
    mov x0, x19
    add x1, sp, #80
    bl u_append_comment
    b .uwoc_ok

5:  // --no-db mode: append transition comment directly to *iss
    ldr x9, [x21, #UC_HAS]
    tbz x9, #UB_TRANS_CMT, .uwoc_ok
    ldr x24, [x21, #UC_EXT]
    ldr x9, [x24, #UE_MAX_CMT_ID]
    add x9, x9, #1
    str x9, [sp, #(80 + C_NUMBER)]
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [sp, #(80 + C_ISSUE_ID)]
    ldp x9, x10, [x21, #UC_ACTOR]
    stp x9, x10, [sp, #(80 + C_AUTHOR)]
    ldp x9, x10, [x24, #UE_TCMT_TRIM]
    stp x9, x10, [sp, #(80 + C_TEXT)]
    ldp x9, x10, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x10, [sp, #(80 + C_CREATED_AT)]
    ldr x9, [x21, #UC_NOW]
    str x9, [sp, #(80 + C_ORDER)]
    str xzr, [sp, #(80 + C_ORDER + 8)]
    mov x0, x19
    add x1, sp, #80
    bl u_append_comment

.uwoc_ok:
    mov x0, #0
    b .uwoc_ret
.uwoc_full:
    ADDR x0, u_e_db_full
    mov x1, #u_e_db_full_len
    bl SYM(error_database)
    b .uwoc_ret
.uwoc_not_mine:
    mov x0, #NOT_MINE
.uwoc_ret:
    mov x19, x0
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, x19
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #288
    ret

// u_write_run_cb(x0 = WRITE_CTX *wc, x1 = void *more [U_CTX *]):
// Called by write.S::write_run under locks for multi-ID, no-op, policy, --no-auto-flush, and validation-error updates.
.p2align 2
u_write_run_cb:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = DATE whole_now (16)
    // [sp, #112..207] = COMMENT cmt (96)
    // [sp, #208..215] = uint64_t new_cmt_id (8)
    // [sp, #224..287] = STR attr4[4] (64)
    mov x20, x0                     // wc
    mov x19, x1                     // ctx
    ldr x21, [x19, #UC_HAS]
    ldr x22, [x20, #(WC_CHANGE + CH_SETUP)]
    ldr x23, [x20, #WC_SET]

    // Sync UC_NOW, UC_NOW_STR, UE_WHOLE_NOW_STR, UC_ACTOR, UC_SET, UE_DB
    ldr x9, [x20, #(WC_CHANGE + CH_NOW)]
    ldr x10, [x20, #(WC_CHANGE + CH_NOW + 8)]
    str x9, [x19, #UC_NOW]
    str x10, [x19, #(UC_NOW + 8)]
    add x0, x20, #(WC_CHANGE + CH_NOW)
    add x1, x19, #UC_NOW_STR
    bl SYM(write_date_str)
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #96]
    str xzr, [sp, #104]
    ldr x24, [x19, #UC_EXT]
    add x0, sp, #96
    add x1, x24, #UE_WHOLE_NOW_STR
    bl SYM(write_date_str)
    ldp x9, x10, [x20, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x19, #UC_ACTOR]
    str x23, [x19, #UC_SET]
    ldr x9, [x20, #(WC_CHANGE + CH_DB)]
    str x9, [x24, #UE_DB]

    // Load blocked_issues_cache in DB mode
    str xzr, [x19, #UC_HAS_WAITS]
    ldr x9, [x20, #WC_IS_NO_DB]
    cbnz x9, 1f
    mov x0, x22
    add x1, x19, #UC_WAITS
    add x2, x19, #UC_NWAITS
    bl SYM(store_waits)
    cbnz x0, 1f
    mov x9, #1
    str x9, [x19, #UC_HAS_WAITS]

1:  // Full validation & planning under locks (emit_errors = 1)
    mov x0, x19
    mov x1, #1
    bl u_validate_and_plan
    str x0, [sp, #216]              // the answer
    cbz x0, 15f
    tbnz x0, #63, .uwrc_ret
    ldr x9, [x19, #UC_HALF]
    cbz x9, .uwrc_ret
    ldr x21, [x19, #UC_HAS]         // what `br` hasn't come to is no longer in it
    bl SYM(write_half)
15:

    // Apply mutations in memory for every target
    ldr x25, [x19, #UC_NTARGETS]
    ldr x26, [x19, #UC_TARGETS]
    mov x27, #0
2:  cmp x27, x25
    b.hs 4f
    mov x9, #UT_SIZE
    madd x28, x27, x9, x26          // tgt
    ldr x12, [x28, #UT_SET_IDX]
    ldr x9, [x23, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x24, x12, x10, x9          // iss in SET
    ldr x9, [x20, #WC_IS_NO_DB]
    cbnz x9, 3f
    ldr x9, [x28, #UT_IS_WRITTEN]
    cbz x9, 3f
    mov x0, x22                     // su
    ldp x1, x2, [x28, #UT_ID]
    mov x3, x24                     // ISSUE *out (with comments)
    bl SYM(issue_one)
    cbnz x0, .uwrc_not_mine
3:  mov x0, x19
    mov x1, x28
    mov x2, x24
    bl u_apply_target
    add x27, x27, #1
    b 2b

4:  // Always record last target for last-touched (both no-op and mutating)
    sub x9, x25, #1
    mov x10, #UT_SIZE
    madd x28, x9, x10, x26
    ldp x9, x10, [x28, #UT_ID]
    stp x9, x10, [x20, #WC_TOUCHED]

    ldr x9, [x19, #UC_NCHANGED]
    cbnz x9, 5f
    str xzr, [x20, #WC_CHANGED]
    str xzr, [x20, #WC_NCHANGED]
    ldr x9, [x20, #WC_IS_NO_DB]
    cbnz x9, .uwrc_ok
    mov x0, x19
    add x1, x20, #WC_CHANGE
    bl u_waits_anew
    cbnz x0, .uwrc_ret
    b .uwrc_ok

5:  ldr x9, [x20, #WC_IS_NO_DB]
    cbz x9, 10f

    // ---- --no-db mutating path ----
    tbz x21, #UB_TRANS_CMT, 7f
    ldr x24, [x19, #UC_EXT]
    ldr x9, [x24, #UE_MAX_CMT_ID]
    add x9, x9, #1
    str x9, [x24, #UE_NEXT_CMT_ID]
    mov x27, #0
6:  cmp x27, x25
    b.hs 7f
    mov x9, #UT_SIZE
    madd x28, x27, x9, x26
    ldr x9, [x28, #UT_IS_WRITTEN]
    cbz x9, 65f
    ldr x9, [x24, #UE_NEXT_CMT_ID]
    str x9, [sp, #(112 + C_NUMBER)]
    add x9, x9, #1
    str x9, [x24, #UE_NEXT_CMT_ID]
    ldp x9, x10, [x28, #UT_ID]
    stp x9, x10, [sp, #(112 + C_ISSUE_ID)]
    ldp x9, x10, [x19, #UC_ACTOR]
    stp x9, x10, [sp, #(112 + C_AUTHOR)]
    ldp x9, x10, [x24, #UE_TCMT_TRIM]
    stp x9, x10, [sp, #(112 + C_TEXT)]
    ldp x9, x10, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x10, [sp, #(112 + C_CREATED_AT)]
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #(112 + C_ORDER)]
    str xzr, [sp, #(112 + C_ORDER + 8)]
    ldr x12, [x28, #UT_SET_IDX]
    ldr x9, [x23, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    add x1, sp, #112
    bl u_append_comment
65: add x27, x27, #1
    b 6b

7:  lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // changed_ptrs
    mov x28, #0                     // nchg
    mov x24, #0                     // ti
8:  cmp x24, x25
    b.hs 9f
    mov x9, #UT_SIZE
    madd x10, x24, x9, x26
    ldr x11, [x10, #UT_IS_WRITTEN]
    cbz x11, 85f
    ldr x12, [x10, #UT_SET_IDX]
    ldr x9, [x23, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x12, x12, x11, x9          // mutated iss (with comments)
    str x12, [x27, x28, lsl #3]
    add x28, x28, #1
85: add x24, x24, #1
    b 8b
9:  str x27, [x20, #WC_CHANGED]
    str x28, [x20, #WC_NCHANGED]
    b .uwrc_ok

10: // ---- DB mutating path ----
    mov x0, x19
    bl u_wish
    str x0, [x20, #(WC_CHANGE + CH_WISH)]
    ldr x9, [x19, #UC_IS_BULK_LBL]
    cbnz x9, 11f
    ldr x0, [x19, #UC_VALS]
    add x0, x0, #UV_LINE
    mov x1, #3
    add x2, sp, #224
    bl SYM(change_resolve_attr)
    add x0, sp, #224
    bl SYM(change_set_attribution)
    b 12f
11: mov x0, #0
    bl SYM(change_set_attribution)
12: lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // changed_ptrs
    mov x28, #0                     // nchg
    mov x23, #0                     // ti
13: cmp x23, x25
    b.hs 16f
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x11, [x10, #UT_IS_WRITTEN]
    cbz x11, 15f
    ldr x2, [x10, #UT_AFTER]
    str x2, [x27, x28, lsl #3]
    add x28, x28, #1
    add x0, x20, #WC_CHANGE
    ldr x1, [x10, #UT_BEFORE]
    ldr x3, [x10, #UT_HAS_SET]
    bl u_change
    cbnz x0, .uwrc_clear_ret
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    add x0, x20, #WC_CHANGE
    ldr x1, [x10, #UT_AFTER]
    ldr x2, [x10, #UT_HAS_SET]
    ldr x3, [x19, #UC_IS_BULK_LBL]
    cbnz x3, 14f
    bl u_wish_labels
    cbnz x0, .uwrc_clear_ret
14: tbz x21, #UB_TRANS_CMT, 15f
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x24, [x19, #UC_EXT]
    str xzr, [sp, #(112 + C_NUMBER)]
    ldp x9, x11, [x10, #UT_ID]
    stp x9, x11, [sp, #(112 + C_ISSUE_ID)]
    ldp x9, x11, [x19, #UC_ACTOR]
    stp x9, x11, [sp, #(112 + C_AUTHOR)]
    ldp x9, x11, [x24, #UE_TCMT_TRIM]
    stp x9, x11, [sp, #(112 + C_TEXT)]
    ldp x9, x11, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x11, [sp, #(112 + C_CREATED_AT)]
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #(112 + C_ORDER)]
    str xzr, [sp, #(112 + C_ORDER + 8)]
    add x0, x20, #WC_CHANGE
    ldr x1, [x10, #UT_AFTER]
    add x2, sp, #112
    add x3, sp, #208
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .uwrc_full
    cbnz x0, .uwrc_clear_ret
    ldr x9, [sp, #208]
    str x9, [sp, #(112 + C_NUMBER)]
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x0, [x10, #UT_AFTER]
    add x1, sp, #112
    bl u_append_comment
15: add x23, x23, #1
    b 13b

16: mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, x19
    add x1, x20, #WC_CHANGE
    bl u_wish_rest
    cbnz x0, .uwrc_ret
    mov x0, x19
    add x1, x20, #WC_CHANGE
    bl u_waits_anew
    cbnz x0, .uwrc_ret
    str x27, [x20, #WC_CHANGED]
    str x28, [x20, #WC_NCHANGED]

.uwrc_ok:
    ldr x0, [sp, #216]
    b .uwrc_ret
.uwrc_full:
    ADDR x0, u_e_db_full
    mov x1, #u_e_db_full_len
    bl SYM(error_database)
    b .uwrc_clear_ret
.uwrc_not_mine:
    mov x0, #NOT_MINE
    b .uwrc_ret
.uwrc_clear_ret:
    mov x19, x0
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, x19
.uwrc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// ---- Helpers for u_exec_txn (multi-ID, no-op, --no-auto-flush, under-lock errors) ----

// u_count_nonblank(x0 = p, x1 = n) -> x0 = count of lines with non-whitespace byte.
.p2align 2
u_count_nonblank:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, #0
1:  cmp x19, x20
    b.hs 9f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x22, x19, x0
    mov x9, x19
2:  cmp x9, x22
    b.hs 4f
    ldrb w10, [x9], #1
    cmp w10, #' '
    b.eq 2b
    cmp w10, #'\t'
    b.eq 2b
    cmp w10, #'\r'
    b.eq 2b
    add x21, x21, #1
4:  mov x19, x22
    cmp x19, x20
    b.hs 9f
    add x19, x19, #1
    b 1b
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_has_row_cb(x0 = row, x1 = ctx) -> 1
.p2align 2
u_has_row_cb:
    mov x0, #1
    ret

// u_meta_nflush_cb(x0 = row, x1 = uint64_t *flag) -> 0 or 1 if needs_flush == "true"
.p2align 2
u_meta_nflush_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #11
    b.ne 8f
    ADDR x1, u_lit_nflush
    mov x2, #11
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #4
    b.ne 8f
    ADDR x1, u_lit_true
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 8f
    mov x9, #1
    str x9, [x20]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// u_filter_deps(x0 = const SET *set, x1 = ISSUE *iss): S12.8.1 drop dangling deps in --no-db export.
.p2align 2
u_filter_deps:
    ldr w9, [x1, #I_NDEPS]
    cbz w9, 99f
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    ldr x21, [x20, #I_DEPS]
    ldr w22, [x20, #I_NDEPS]
    mov x23, #0
    mov x24, #0
    mov x25, #0
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #7
    ldp x1, x2, [x9, #D_TARGET]
    mov x0, x19
    bl SYM(set_find)
    tbz x0, #63, 3f
    add x9, x21, x23, lsl #7
    ldp x0, x1, [x9, #D_TARGET]
    bl SYM(id_is_external)
    cbnz x0, 3f
    cbnz x25, 5f
    lsl x0, x22, #7
    bl SYM(arena_alloc)
    mov x25, x0
    mov x9, #0
2:  cmp x9, x24
    b.hs 5f
    add x10, x21, x9, lsl #7
    add x11, x25, x9, lsl #7
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
    add x9, x9, #1
    b 2b
3:  cbz x25, 4f
    add x10, x21, x23, lsl #7
    add x11, x25, x24, lsl #7
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
4:  add x24, x24, #1
5:  add x23, x23, #1
    b 1b
8:  cbz x25, 9f
    str x25, [x20, #I_DEPS]
    str w24, [x20, #I_NDEPS]
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
99: ret

// u_emit_io_err(x0 = int64_t rc) -> br exit status (never NOT_MINE in step 4).
.p2align 2
u_emit_io_err:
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

// u_exec_txn(x0 = U_CTX *ctx) -> 0 ok, NOT_MINE, or br error status.
// General write transaction supporting multi-ID, no-op, --no-auto-flush, and under-lock errors
// with exact br lock sets (HOLD_NO_DB for --no-db; HOLD_TWO|HOLD_OPENERS_EX + HOLD_ADD|HOLD_JSONL on flush for DB).
.p2align 2
u_exec_txn:
    sub sp, sp, #544
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack slots:
    //   [sp, #96..223]  = HOLD (H_SIZE = 128)
    //   [sp, #224..287] = CHANGE (CH_SIZE = 64)
    //   [sp, #288..319] = uint8_t hash[32]
    //   [sp, #320..335] = STR empty / DATE whole_now (16)
    //   [sp, #336..343] = scratch u64 (nflush flag / new_cmt_id)
    //   [sp, #352..447] = COMMENT cmt (96)
    //   [sp, #480..543] = STR attr4[4] (64)
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]
    ldr x21, [x19, #UC_VALS]
    add x22, x21, #UV_SETUP         // SETUP *su

    tbnz x20, #UB_NO_DB, 1f
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbz x9, 11f
    bl SYM(setup_words_early)       // before anybody asks for a database
    cbnz x0, 1f
11: mov x0, x22
    bl SYM(write_makes_db)
    cbnz x0, .uet_ret
1:
    // Step 2: acquire HOLD_TWO first (HOLD_TWO for --no-db, HOLD_TWO|HOLD_OPENERS_EX for DB).
    // Step 0 errors (closed, tombstone, desc-file, no-id) fail BEFORE taking HOLD_JSONL!
    mov x0, x22
    mov x9, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    mov x10, #HOLD_TWO
    tst x20, #UH_NO_DB
    csel x1, x10, x9, ne
    add x2, sp, #96                 // HOLD *
    bl SYM(hold_take)
    cbnz x0, .uet_ret               // 0, NOT_MINE, or lock timeout error

    // Invalidate pre-lock caches
    str xzr, [x22, #SU_CACHE]
    str xzr, [x22, #SU_OPENED]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    ldp x10, x11, [x9, #CTX_NOW_SEC]    // hold_take has read the clock again
    str x10, [x19, #UC_NOW]
    str w11, [x19, #(UC_NOW + 8)]

    // Step 0 pre-lock error emitted under HOLD_TWO (before HOLD_JSONL!)
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbz x9, 5f
    bl SYM(setup_words_early)
    cbnz x0, 3f
    mov x0, x22                     // the policy came with the database, and says what it has to say
    mov x1, #0
    bl SYM(policy_load)
    cbnz x0, .uet_drop_rc
3:  ldr x9, [x19, #UC_PRE_ERR_KIND]
    ldr x0, [x19, #UC_PRE_ERR_FIELD]
    ldp x1, x2, [x19, #UC_PRE_ERR_MSG]
    cmp x9, #2
    b.eq 4f
    bl SYM(error_validation)
    b .uet_drop_rc
4:  add x3, x19, #UC_PRE_ERR_HINT
    bl SYM(error_validation_hint)
    b .uet_drop_rc

5:  // Initialize CHANGE struct at [sp, #224]
    stp xzr, xzr, [sp, #224]        // pager=0, db=0
    str x22, [sp, #(224 + CH_SETUP)]
    ldp x9, x10, [x19, #UC_ACTOR]
    stp x9, x10, [sp, #(224 + CH_ACTOR)]
    ldr x9, [x19, #UC_NOW]
    ldr x10, [x19, #(UC_NOW + 8)]
    str x9, [sp, #(224 + CH_NOW)]
    str x10, [sp, #(224 + CH_NOW + 8)]
    mov x0, x19
    bl u_wish
    str x0, [sp, #(224 + CH_WISH)]
    add x0, x19, #UC_NOW
    add x1, x19, #UC_NOW_STR
    bl SYM(write_date_str)
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #320]
    str xzr, [sp, #328]
    ldr x23, [x19, #UC_EXT]
    add x0, sp, #320
    add x1, x23, #UE_WHOLE_NOW_STR
    bl SYM(write_date_str)

    tbz x20, #UB_NO_DB, .uet_open_db

    // ---- --no-db: now take HOLD_JSONL and re-read under locks ----
    mov x0, x22
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    add x2, sp, #96
    bl SYM(hold_take)
    cbnz x0, .uet_drop_rc
    ldr x0, [x22, #SU_JSONL]
    add x1, x19, #UC_OLD_JSONL
    bl SYM(file_map)
    tbnz x0, #63, .uet_drop_not_mine
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // SET *
    add x0, x19, #UC_OLD_JSONL
    mov x1, x23
    bl SYM(jsonl_read)
    cbz x0, 9f
    mov x0, x22
    add x1, x19, #UC_OLD_JSONL
    mov x2, #1
    bl SYM(nodb_refused)
    b .uet_drop_not_mine
9:
    // Check for wisps in --no-db (S12.11 -> NOT_MINE for now)
    ldp x0, x1, [x19, #UC_OLD_JSONL]
    bl u_count_nonblank
    ldr x9, [x23, #S_COUNT]
    cmp x0, x9
    b.ne .uet_drop_not_mine
    str x23, [x22, #SU_CACHE]
    str x23, [x19, #UC_SET]
    str xzr, [x19, #UC_HAS_WAITS]
    b .uet_validate

.uet_open_db:
    // ---- DB re-read under locks ----
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // DB *db
    ldr x0, [x22, #SU_DB]
    mov x1, x24
    bl SYM(db_open)
    cbnz x0, .uet_drop_not_mine
    mov x0, x24
    mov x1, x22
    bl SYM(store_ready)
    cbnz x0, .uet_drop_not_mine
    mov x0, x22
    mov x1, x24
    add x2, sp, #96
    bl SYM(write_ready_settled)
    cbnz x0, .uet_drop_not_mine
    str x24, [x22, #SU_OPENED]
    mov x0, x22
    bl SYM(config_refused)
    cbnz x0, .uet_drop_rc
    tbnz x20, #UB_NO_FLUSH, 105f    // what follows is about the export alone
    // No close_metadata, and needs_flush != "true": both aren't here yet
    ldr w1, [x24, #DB_ROOT_CLOSE_META]
    cbz w1, 10f
    mov x0, x24
    ADDR x2, u_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, .uet_drop_not_mine
10: str xzr, [sp, #336]
    mov x0, x24
    ldr w1, [x24, #DB_ROOT_METADATA]
    ADDR x2, u_meta_nflush_cb
    add x3, sp, #336
    bl SYM(tree_walk)
    tbnz x0, #63, .uet_drop_not_mine
    ldr x9, [sp, #336]
    cbnz x9, .uet_drop_not_mine
105:
    str x24, [x22, #SU_OPENED]
    str x24, [sp, #(224 + CH_DB)]
    ldr x9, [x19, #UC_EXT]
    str x24, [x9, #UE_DB]

    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x23, x0
    mov x0, x22
    mov x1, x23
    bl SYM(issue_all)
    cbnz x0, .uet_drop_not_mine
    str x23, [x19, #UC_SET]

    str xzr, [x19, #UC_HAS_WAITS]
    mov x0, x22
    add x1, x19, #UC_WAITS
    add x2, x19, #UC_NWAITS
    bl SYM(store_waits)
    cbnz x0, .uet_validate
    mov x9, #1
    str x9, [x19, #UC_HAS_WAITS]

.uet_validate:
    // Run Steps 0..12 with emit_errors = 1!
    mov x0, x19
    mov x1, #1
    bl u_validate_and_plan
    ldr x9, [x19, #UC_HALF]
    cbnz x9, .uet_drop_not_mine
    cbnz x0, .uet_drop_rc

    // Apply mutations in memory for every target
    ldr x25, [x19, #UC_NTARGETS]
    ldr x26, [x19, #UC_TARGETS]
    mov x27, #0
20: cmp x27, x25
    b.hs 25f
    mov x9, #UT_SIZE
    madd x28, x27, x9, x26          // tgt
    ldr x12, [x28, #UT_SET_IDX]
    ldr x9, [x23, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x24, x12, x10, x9          // iss in SET
    // In DB mode, issue_all omits comments; reload full ISSUE (with comments) via issue_one before mutating!
    tbnz x20, #UB_NO_DB, 21f
    ldr x9, [x28, #UT_IS_WRITTEN]
    cbz x9, 21f
    mov x0, x22                     // SETUP *su
    ldp x1, x2, [x28, #UT_ID]
    mov x3, x24                     // ISSUE *out
    bl SYM(issue_one)
    cbnz x0, .uet_drop_not_mine
21: mov x0, x19
    mov x1, x28
    mov x2, x24
    bl u_apply_target
    add x27, x27, #1
    b 20b

25: // Check if anything actually changed!
    ldr x9, [x19, #UC_NCHANGED]
    cbnz x9, 30f
    tbnz x20, #UB_NO_DB, 27f
    tbnz x20, #UB_NO_FLUSH, 27f
    ldr x0, [x22, #SU_OPENED]       // others that waited for an export: br makes it now
    ldr w1, [x0, #DB_ROOT_DIRTY]
    ADDR x2, u_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, .uet_drop_not_mine
    cbnz x0, .uet_commit_db
    // Also trigger auto-flush when issues.jsonl is absent/dead-link and DB has issues (pending_export_state)
    ldr w9, [x22, #SU_HAS_JSONL]
    cbnz w9, 27f
    ldr x0, [x22, #SU_OPENED]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, u_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, .uet_drop_not_mine
    cbnz x0, .uet_commit_db
27:
    // ---- No-op path: nothing written to DB/JSONL/history; only last-touched updated ----
    sub x9, x25, #1
    mov x10, #UT_SIZE
    madd x28, x9, x10, x26          // last target
    mov x0, x22
    ldp x1, x2, [x28, #UT_ID]
    bl SYM(last_touched)
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, sp, #96
    bl SYM(hold_drop)
    mov x0, #0
    b .uet_ret

30: // ---- Mutating path ----
    tbz x20, #UB_NO_DB, .uet_commit_db

    // --no-db: append transition comments to mutated issues in set->issues if UB_TRANS_CMT
    tbz x20, #UB_TRANS_CMT, 305f
    ldr x24, [x19, #UC_EXT]
    ldr x9, [x24, #UE_MAX_CMT_ID]
    add x9, x9, #1
    str x9, [x24, #UE_NEXT_CMT_ID]
    ldr x25, [x19, #UC_NTARGETS]
    ldr x26, [x19, #UC_TARGETS]
    mov x27, #0
301: cmp x27, x25
    b.hs 305f
    mov x9, #UT_SIZE
    madd x28, x27, x9, x26
    ldr x9, [x28, #UT_IS_WRITTEN]
    cbz x9, 302f
    ldr x9, [x24, #UE_NEXT_CMT_ID]
    str x9, [sp, #(352 + C_NUMBER)]
    add x9, x9, #1
    str x9, [x24, #UE_NEXT_CMT_ID]
    ldp x9, x10, [x28, #UT_ID]
    stp x9, x10, [sp, #(352 + C_ISSUE_ID)]
    ldp x9, x10, [x19, #UC_ACTOR]
    stp x9, x10, [sp, #(352 + C_AUTHOR)]
    ldp x9, x10, [x24, #UE_TCMT_TRIM]
    stp x9, x10, [sp, #(352 + C_TEXT)]
    ldp x9, x10, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x10, [sp, #(352 + C_CREATED_AT)]
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #(352 + C_ORDER)]
    str xzr, [sp, #(352 + C_ORDER + 8)]
    ldr x12, [x28, #UT_SET_IDX]
    ldr x9, [x23, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x12, x10, x9
    add x1, sp, #352
    bl u_append_comment
302: add x27, x27, #1
    b 301b

305: // --no-db export: filter dangling deps and export all issues sorted by id
    ldr x25, [x23, #S_COUNT]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // const ISSUE **ptrs
    ldr x27, [x23, #S_ISSUES]
    mov x28, #0
31: cmp x28, x25
    b.hs 32f
    mov x9, #ISSUE_SIZE
    madd x1, x28, x9, x27
    str x1, [x26, x28, lsl #3]
    mov x0, x23
    bl u_filter_deps
    add x28, x28, #1
    b 31b
32: stp xzr, xzr, [sp, #320]
    add x0, sp, #320                // {0, 0} -> export all sorted by id
    mov x1, x26
    mov x2, x25
    add x3, x19, #UC_NEW_JSONL
    bl SYM(export_file)
    cbnz x0, .uet_drop_rc

    // Step 4 (--no-db): history_keep -> file_put -> last_touched -> hold_drop
    mov x0, x22
    add x1, x19, #UC_OLD_JSONL
    add x2, sp, #(224 + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .uet_history_err

    ldr x0, [x22, #SU_JSONL]
    ldp x1, x2, [x19, #UC_NEW_JSONL]
    bl SYM(file_put)
    cbnz x0, .uet_commit_err
    b .uet_finish_touch

.uet_commit_db:
    bl SYM(unread_write)
    cbnz x0, .uet_drop_not_mine
    // Auto-flush prep (unless --no-auto-flush):
    //   [sp, #464] = af_mode: 0 = normal (existing JSONL), 1 = absent JSONL (full export anew), 2 = dead link / bad JSONL lock (AUTO_FLUSH_FAILED)
    //   [sp, #448..463] = af_err STR when af_mode == 2
    str xzr, [sp, #464]
    tbnz x20, #UB_NO_FLUSH, 40f
    mov x0, x22
    add x1, sp, #448
    bl SYM(file_check_jsonl_lock_err)
    cbz x0, 39f
    mov x9, #2                      // af_mode = 2 (AUTO_FLUSH_FAILED: commit DB, no HOLD_JSONL, emit warning)
    str x9, [sp, #464]
    b 40f
39: ldr w9, [x22, #SU_HAS_JSONL]
    cbnz w9, 395f
    mov x9, #1                      // af_mode = 1 (absent JSONL: take HOLD_JSONL, full export creates file anew)
    str x9, [sp, #464]
    mov x0, x22
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    add x2, sp, #96
    bl SYM(hold_take)
    cbnz x0, .uet_drop_rc
    stp xzr, xzr, [x19, #UC_OLD_JSONL]
    b 40f
395:
    mov x0, x22
    mov x1, #(HOLD_ADD | HOLD_JSONL)
    add x2, sp, #96
    bl SYM(hold_take)
    cbnz x0, .uet_drop_rc
    ldr x0, [x22, #SU_JSONL]
    add x1, x19, #UC_OLD_JSONL
    bl SYM(file_map)
    tbnz x0, #63, .uet_drop_not_mine

40: // Open pager and apply change_issue for each written target
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // PAGER *
    ldr x0, [sp, #(224 + CH_DB)]
    mov x1, x24
    bl SYM(pager_open)
    cbnz x0, .uet_drop_not_mine
    str x24, [sp, #(224 + CH_PAGER)]

    // Arm Tier-1 attribution unless bulk label-only route (events.rt::push_updated)
    ldr x9, [x19, #UC_IS_BULK_LBL]
    cbnz x9, 405f
    add x0, x21, #UV_LINE
    mov x1, #3
    add x2, sp, #480
    bl SYM(change_resolve_attr)
    add x0, sp, #480
    bl SYM(change_set_attribution)
    b 406f
405:
    mov x0, #0
    bl SYM(change_set_attribution)
406:
    ldr x25, [x19, #UC_NTARGETS]
    ldr x26, [x19, #UC_TARGETS]
    // Collect array of changed ISSUE * for export_file
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // changed_ptrs
    mov x28, #0                     // nchg_ptrs
    mov x23, #0                     // ti
41: cmp x23, x25
    b.hs 45f
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x11, [x10, #UT_IS_WRITTEN]
    cbz x11, 42f
    ldr x2, [x10, #UT_AFTER]
    str x2, [x27, x28, lsl #3]
    add x28, x28, #1
    add x0, sp, #224                // CHANGE *
    ldr x1, [x10, #UT_BEFORE]
    ldr x3, [x10, #UT_HAS_SET]
    bl u_change
    cbnz x0, .uet_drop_rc
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    add x0, sp, #224
    ldr x1, [x10, #UT_AFTER]
    ldr x2, [x10, #UT_HAS_SET]
    ldr x3, [x19, #UC_IS_BULK_LBL]  // labels alone: label by label, below
    cbnz x3, 415f
    bl u_wish_labels
    cbnz x0, .uet_drop_rc
415:
    // Transition comment in DB mode
    tbz x20, #UB_TRANS_CMT, 42f
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x24, [x19, #UC_EXT]
    str xzr, [sp, #(352 + C_NUMBER)]
    ldp x9, x11, [x10, #UT_ID]
    stp x9, x11, [sp, #(352 + C_ISSUE_ID)]
    ldp x9, x11, [x19, #UC_ACTOR]
    stp x9, x11, [sp, #(352 + C_AUTHOR)]
    ldp x9, x11, [x24, #UE_TCMT_TRIM]
    stp x9, x11, [sp, #(352 + C_TEXT)]
    ldp x9, x11, [x24, #UE_WHOLE_NOW_STR]
    stp x9, x11, [sp, #(352 + C_CREATED_AT)]
    ldr x9, [x19, #UC_NOW]
    str x9, [sp, #(352 + C_ORDER)]
    str xzr, [sp, #(352 + C_ORDER + 8)]
    add x0, sp, #224
    ldr x1, [x10, #UT_AFTER]
    add x2, sp, #352
    add x3, sp, #336
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .uet_full
    cbnz x0, .uet_drop_rc
    ldr x9, [sp, #336]
    str x9, [sp, #(352 + C_NUMBER)]
    mov x9, #UT_SIZE
    madd x10, x23, x9, x26
    ldr x0, [x10, #UT_AFTER]
    add x1, sp, #352
    bl u_append_comment
42: add x23, x23, #1
    b 41b

45: // Bulk label-only and parent updates are unattributed in br
    mov x0, #0
    bl SYM(change_set_attribution)
    ldr x9, [x19, #UC_NCHANGED]
    cbz x9, 455f
    mov x0, x19
    add x1, sp, #224
    bl u_wish_rest
    cbnz x0, .uet_drop_rc
455:
    str xzr, [sp, #344]             // skip_file_write = 0
    tbz x20, #UB_NO_FLUSH, 456f
    add x0, sp, #224                // no export: only the cache of what is blocked
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .uet_drop_rc
    b 48f
456:
    ldr x9, [sp, #464]              // af_mode
    cbz x9, 46f
    cmp x9, #2
    b.eq 458f
    // af_mode == 1: absent issues.jsonl -> full export from live pager view, skip history_keep, write file anew
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x28, x0                     // DB *view
    ldr x0, [sp, #(224 + CH_DB)]
    ldr x1, [sp, #(224 + CH_PAGER)]
    mov x2, x28
    bl SYM(export_pager_view)
    str xzr, [sp, #336]
    add x0, sp, #336
    bl SYM(setup_retention_days)
    ldr x1, [sp, #336]
    cmp x0, #0
    csel x1, x1, xzr, ne            // days (0 if unset)
    add x0, sp, #224                // CHANGE *
    add x2, sp, #320                // ISSUES all
    bl SYM(change_all)
    cbnz x0, .uet_drop_rc
    mov x0, x28                     // view
    add x1, sp, #320                // all
    add x2, x19, #UC_NEW_JSONL
    bl SYM(export_all)
    cbnz x0, .uet_drop_rc
    ldp x0, x1, [x19, #UC_NEW_JSONL]
    add x2, sp, #288
    bl SYM(jsonl_content_hash)
    add x0, sp, #224
    add x1, sp, #288
    add x2, x19, #UC_NEW_JSONL
    add x3, sp, #320
    bl SYM(change_done_all)
    cbnz x0, .uet_drop_rc
    ldr x0, [sp, #(224 + CH_PAGER)]
    mov x1, x22
    add x2, sp, #96
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbnz x0, .uet_commit_err
    mov x0, x22
    add x1, sp, #96
    bl SYM(sync_lock)
    cbnz x0, .uet_drop_not_mine
    add x0, sp, #224
    add x1, sp, #96
    add x2, x19, #UC_NEW_JSONL
    add x3, sp, #288
    bl SYM(commit_export)
    cbnz x0, .uet_commit_err
    b .uet_finish_touch

458: // af_mode == 2: dangling JSONL symlink / bad JSONL lock -> commit DB (if nchanged > 0), sync_lock, emit AUTO_FLUSH_FAILED
    ldr x9, [x19, #UC_NCHANGED]
    cbz x9, 459f
    add x0, sp, #224
    mov x1, #0
    bl SYM(change_done)
    cbnz x0, .uet_drop_rc
    ldr x0, [sp, #(224 + CH_PAGER)]
    mov x1, x22
    add x2, sp, #96
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbnz x0, .uet_commit_err
459: mov x0, x22
    add x1, sp, #96
    bl SYM(sync_lock)
    cbnz x0, .uet_drop_not_mine
    ldr x9, [x19, #UC_NCHANGED]
    cbz x9, 4595f
    ldr x0, [sp, #(224 + CH_PAGER)]
    mov x1, x22
    add x2, sp, #96
    bl SYM(pager_commit)
    cbnz x0, .uet_commit_err
4595: mov x0, x22
    add x1, sp, #448
    bl SYM(write_af_note)
    b .uet_finish_touch

46: // Flush path: export_file + jsonl_content_hash + change_done
    mov x0, x22
    mov x1, x27
    mov x2, x28
    add x3, sp, #320
    bl SYM(write_dirty)
    cbnz x0, .uet_drop_rc
    add x0, sp, #320
    add x1, sp, #448
    bl SYM(unread_export)
    cbnz x0, .uet_drop_not_mine
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    ldr x0, [sp, #(224 + CH_DB)]
    ldr x1, [sp, #(224 + CH_PAGER)]
    mov x2, x28
    bl SYM(export_pager_view)
    add x0, x19, #UC_OLD_JSONL
    ldp x1, x2, [sp, #320]
    mov x3, x28
    add x4, x19, #UC_NEW_JSONL
    bl SYM(export_file_db)
    cbnz x0, .uet_drop_rc
    ldp x0, x1, [x19, #UC_NEW_JSONL]
    add x2, sp, #288
    bl SYM(jsonl_content_hash)
    ldp x0, x1, [x19, #UC_NEW_JSONL]
    ldp x2, x3, [x19, #UC_OLD_JSONL]
    bl u_str_eq
    str x0, [sp, #344]              // not 0: no line changes
    lsl x0, x0, #2
    bl SYM(change_set_unimported)
    add x0, sp, #224
    add x1, sp, #288
    bl SYM(change_done)
    cbnz x0, .uet_drop_rc
    ldr x0, [sp, #(224 + CH_PAGER)]
    mov x1, x22
    add x2, sp, #96
    bl SYM(commit_ahead)            // SQLite's own lock, before the first change
    cbnz x0, .uet_commit_err
    mov x0, x22
    add x1, sp, #96
    bl SYM(sync_lock)
    cbnz x0, .uet_drop_not_mine
    ldr x0, [sp, #344]
    cbnz x0, 48f

    // Step 4 (DB flush): history_keep -> pager_commit -> file_put -> last_touched
    mov x0, x22
    add x1, x19, #UC_OLD_JSONL
    add x2, sp, #(224 + CH_NOW)
    bl SYM(history_keep)
    cbnz x0, .uet_commit_err

    add x0, sp, #224
    add x1, sp, #96
    add x2, x19, #UC_NEW_JSONL
    add x3, sp, #288
    bl SYM(commit_export)
    cbnz x0, .uet_commit_err
    b .uet_finish_touch

48: ldr x0, [sp, #(224 + CH_PAGER)]
    mov x1, x22
    add x2, sp, #96
    bl SYM(pager_commit)
    cbnz x0, .uet_commit_err

.uet_finish_touch:
    ldr x25, [x19, #UC_NTARGETS]
    ldr x26, [x19, #UC_TARGETS]
    sub x9, x25, #1
    mov x10, #UT_SIZE
    madd x28, x9, x10, x26
    mov x0, x22
    ldp x1, x2, [x28, #UT_ID]
    bl SYM(last_touched)

    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, sp, #96
    bl SYM(hold_drop)
    mov x0, #0
    b .uet_ret

.uet_history_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, sp, #96
    bl SYM(hold_drop)
    mov x0, x22
    mov x1, x25
    bl SYM(history_failed)
    b .uet_ret
.uet_commit_err:
    mov x25, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, sp, #96
    bl SYM(hold_drop)
    mov x0, x25
    bl u_emit_io_err
    b .uet_ret

.uet_full:
    ADDR x0, u_e_db_full
    mov x1, #u_e_db_full_len
    bl SYM(error_database)
    b .uet_drop_rc
.uet_drop_not_mine:
    mov x25, #NOT_MINE
    b .uet_drop_common
.uet_drop_rc:
    mov x25, x0
    tbnz x25, #63, .uet_drop_common
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
.uet_drop_common:
    mov x0, #0
    bl SYM(change_set_attribution)
    add x0, sp, #96
    bl SYM(hold_drop)
    mov x0, x25
.uet_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #544
    ret

// ============================================================================
// SECTION 9: Output Rendering (S14.12 JSON + S14.13 Plain Text; TOON via toon.S)
// ============================================================================

// u_out_u64_csv(x0 = const uint64_t *arr, x1 = cnt): outputs comma-separated u64s.
.p2align 2
u_out_u64_csv:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    cbz x21, 2f
    ADDR x0, u_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  ldr x0, [x19, x21, lsl #3]
    bl SYM(out_u64)
    add x21, x21, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_out_range_csv(x0 = start, x1 = cnt): outputs comma-separated start, start+1, ..., start+cnt-1.
.p2align 2
u_out_range_csv:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    cbz x21, 2f
    ADDR x0, u_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  add x0, x19, x21
    bl SYM(out_u64)
    add x21, x21, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_out_ac_json(x0 = U_CTX *ctx, x1 = U_TGT *tgt): appends ,"acceptance_criteria":{...} to JSON row.
.p2align 2
u_out_ac_json:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87] = U_TASK *now_tasks
    // [sp, #88..95] = uint64_t now_cnt
    mov x19, x0                     // ctx
    mov x20, x1                     // tgt
    ldp x0, x1, [x20, #UT_NEW_AC]
    add x2, sp, #80
    add x3, sp, #88
    mov x4, #0
    bl u_parse_tasks
    ldr x21, [sp, #80]              // now_tasks
    ldr x22, [sp, #88]              // now_cnt

    ADDR x0, u_j_ac_open
    mov x1, #u_j_ac_open_len
    bl SYM(out_bytes)

    mov x23, #0                     // i
    mov x24, #0                     // checked_count
1:  cmp x23, x22
    b.hs 5f
    cbz x23, 2f
    ADDR x0, u_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  ADDR x0, u_j_ac_idx
    mov x1, #u_j_ac_idx_len
    bl SYM(out_bytes)
    add x0, x23, #1
    bl SYM(out_u64)
    ADDR x0, u_j_ac_text
    mov x1, #u_j_ac_text_len
    bl SYM(out_bytes)
    mov x9, #UTK_SIZE
    madd x25, x23, x9, x21
    ldp x0, x1, [x25, #UTK_TEXT]
    bl SYM(out_quoted)
    ldr x9, [x25, #UTK_DONE]
    cbz x9, 3f
    add x24, x24, #1
    ADDR x0, u_j_ac_chkt
    mov x1, #u_j_ac_chkt_len
    bl SYM(out_bytes)
    b 4f
3:  ADDR x0, u_j_ac_chkf
    mov x1, #u_j_ac_chkf_len
    bl SYM(out_bytes)
4:  add x23, x23, #1
    b 1b

5:  ADDR x0, u_j_ac_ccnt
    mov x1, #u_j_ac_ccnt_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, u_j_ac_tot
    mov x1, #u_j_ac_tot_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, u_j_ac_rem
    mov x1, #u_j_ac_rem_len
    bl SYM(out_bytes)
    sub x0, x22, x24
    bl SYM(out_u64)
    ADDR x0, u_j_ac_chkd
    mov x1, #u_j_ac_chkd_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_CHK_NUMS]
    bl u_out_u64_csv
    ADDR x0, u_j_ac_unchkd
    mov x1, #u_j_ac_unchkd_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_UNCHK_NUMS]
    bl u_out_u64_csv
    ADDR x0, u_j_ac_added
    mov x1, #u_j_ac_added_len
    bl SYM(out_bytes)
    ldr x0, [x20, #UT_OLD_NTASKS]
    add x0, x0, #1
    ldr x9, [x19, #UC_EXT]
    ldr x1, [x9, #UE_NADD_AC]
    bl u_out_range_csv
    ADDR x0, u_j_ac_end
    mov x1, #u_j_ac_end_len
    bl SYM(out_bytes)

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// u_out_notes_json(x0 = U_CTX *ctx, x1 = U_TGT *tgt): appends ,"notes":{...} to JSON row.
.p2align 2
u_out_notes_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #UC_EXT]

    ADDR x0, u_j_nt_open
    mov x1, #u_j_nt_open_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #UE_APPEND_BLK]
    bl SYM(out_quoted)
    ldr x9, [x20, #UT_NOTES_APPLIED]
    cbz x9, 1f
    ADDR x0, u_j_nt_appt
    mov x1, #u_j_nt_appt_len
    bl SYM(out_bytes)
    b 2f
1:  ADDR x0, u_j_nt_appf
    mov x1, #u_j_nt_appf_len
    bl SYM(out_bytes)
2:  ldp x0, x1, [x20, #UT_OLD_NOTES]
    bl u_utf8_chars
    bl SYM(out_u64)
    ADDR x0, u_j_nt_after
    mov x1, #u_j_nt_after_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_NEW_NOTES]
    bl u_utf8_chars
    bl SYM(out_u64)
    ADDR x0, u_j_nt_text
    mov x1, #u_j_nt_text_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_NEW_NOTES]
    bl SYM(out_quoted)
    ADDR x0, u_j_rcu
    mov x1, #1
    bl SYM(out_bytes)

    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_out_ac_human(x0 = U_CTX *ctx, x1 = U_TGT *tgt): prints S14.13/S14.15 human checklist block.
.p2align 2
u_out_ac_human:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103]  = U_TASK *now_tasks
    // [sp, #104..111] = uint64_t now_cnt
    // [sp, #112..127] = STR num_str
    // [sp, #128..135] = width (u64)
    mov x19, x0                     // ctx
    mov x20, x1                     // tgt
    ldp x0, x1, [x20, #UT_NEW_AC]
    add x2, sp, #96
    add x3, sp, #104
    mov x4, #0
    bl u_parse_tasks
    ldr x21, [sp, #96]              // now_tasks
    ldr x22, [sp, #104]             // now_cnt

    // Header: "<id> acceptance criteria (<count> item[s])\n"
    ldp x0, x1, [x20, #UT_ID]
    bl SYM(out_bytes)
    ADDR x0, u_t_ac_hdr1
    mov x1, #u_t_ac_hdr1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, u_t_ac_hdr_s
    mov x1, #u_t_ac_hdr_s_len
    ADDR x2, u_t_ac_hdr_p
    mov x3, #u_t_ac_hdr_p_len
    cmp x22, #1
    csel x0, x0, x2, eq
    csel x1, x1, x3, eq
    bl SYM(out_bytes)

    // Compute width = digits_of(now_cnt).len
    mov x0, x22
    add x1, sp, #112
    bl u_u64_str
    ldr x9, [sp, #120]
    str x9, [sp, #128]              // width

    mov x23, #0                     // i
    mov x24, #0                     // done_cnt
1:  cmp x23, x22
    b.hs 5f
    mov x9, #UTK_SIZE
    madd x25, x23, x9, x21
    ldr x9, [x25, #UTK_DONE]
    cbz x9, 2f
    add x24, x24, #1
    ADDR x0, u_t_ac_bx
    mov x1, #u_t_ac_bx_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, u_t_ac_bs
    mov x1, #u_t_ac_bs_len
    bl SYM(out_bytes)
3:  // Left-aligned padded index (digits first, then width - len spaces)
    add x0, x23, #1
    add x1, sp, #112
    bl u_u64_str
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    ldr x26, [sp, #120]             // digits.n
    ldr x27, [sp, #128]             // width
31: cmp x26, x27
    b.hs 32f
    ADDR x0, u_t_ac_sp1
    mov x1, #1
    bl SYM(out_bytes)
    add x26, x26, #1
    b 31b
32: ADDR x0, u_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #UTK_TEXT]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x23, x23, #1
    b 1b

5:  // Groups line: checked / unchecked / added + complete/remaining
    ldr x25, [x20, #UT_NCHK_NUMS]
    cbz x25, 6f
    ADDR x0, u_t_ac_gchk
    mov x1, #u_t_ac_gchk_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, u_t_ac_lp
    mov x1, #u_t_ac_lp_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_CHK_NUMS]
    bl u_out_u64_csv
    ADDR x0, u_t_ac_rp
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, u_t_ac_dot
    mov x1, #u_t_ac_dot_len
    bl SYM(out_bytes)

6:  ldr x25, [x20, #UT_NUNCHK_NUMS]
    cbz x25, 7f
    ADDR x0, u_t_ac_gunchk
    mov x1, #u_t_ac_gunchk_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, u_t_ac_lp
    mov x1, #u_t_ac_lp_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_UNCHK_NUMS]
    bl u_out_u64_csv
    ADDR x0, u_t_ac_rp
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, u_t_ac_dot
    mov x1, #u_t_ac_dot_len
    bl SYM(out_bytes)

7:  ldr x9, [x19, #UC_EXT]
    ldr x25, [x9, #UE_NADD_AC]
    cbz x25, 8f
    ADDR x0, u_t_ac_gadd
    mov x1, #u_t_ac_gadd_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, u_t_ac_lp
    mov x1, #u_t_ac_lp_len
    bl SYM(out_bytes)
    ldr x0, [x20, #UT_OLD_NTASKS]
    add x0, x0, #1
    mov x1, x25
    bl u_out_range_csv
    ADDR x0, u_t_ac_rp
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, u_t_ac_dot
    mov x1, #u_t_ac_dot_len
    bl SYM(out_bytes)

8:  mov x0, x24
    bl SYM(out_u64)
    ADDR x0, u_t_ac_of
    mov x1, #u_t_ac_of_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, u_t_ac_comp
    mov x1, #u_t_ac_comp_len
    bl SYM(out_bytes)
    ADDR x0, u_t_ac_dot
    mov x1, #u_t_ac_dot_len
    bl SYM(out_bytes)
    sub x0, x22, x24
    bl SYM(out_u64)
    ADDR x0, u_t_ac_rem
    mov x1, #u_t_ac_rem_len
    bl SYM(out_bytes)

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// u_out_notes_human(x0 = U_CTX *ctx, x1 = U_TGT *tgt): prints S14.13 human append-notes line.
.p2align 2
u_out_notes_human:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #UT_NOTES_APPLIED]
    cbz x9, 1f
    ADDR x0, u_t_nt_app1
    mov x1, #u_t_nt_app1_len
    bl SYM(out_bytes)
    ldr x9, [x19, #UC_EXT]
    ldp x0, x1, [x9, #UE_APPEND_BLK]
    bl u_utf8_chars
    bl SYM(out_u64)
    ADDR x0, u_t_nt_app2
    mov x1, #u_t_nt_app2_len
    bl SYM(out_bytes)
    b 2f
1:  ADDR x0, u_t_nt_alr
    mov x1, #u_t_nt_alr_len
    bl SYM(out_bytes)
2:  ldp x0, x1, [x20, #UT_NEW_NOTES]
    bl u_lines_in
    mov x21, x0
    bl SYM(out_u64)
    ADDR x0, u_t_nt_ln1
    mov x1, #u_t_nt_ln1_len
    ADDR x2, u_t_nt_lnp
    mov x3, #u_t_nt_lnp_len
    cmp x21, #1
    csel x0, x0, x2, eq
    csel x1, x1, x3, eq
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #UT_NEW_NOTES]
    bl u_utf8_chars
    bl SYM(out_u64)
    ADDR x0, u_t_nt_ch
    mov x1, #u_t_nt_ch_len
    bl SYM(out_bytes)

    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// u_out_person(x0 = p, x1 = n): outputs "(none)" if empty, else out_clean(p, n, 0).
.p2align 2
u_out_person:
    cbnz x1, 1f
    ADDR x0, u_t_none
    mov x1, #u_t_none_len
    b SYM(out_bytes)
1:  mov x2, #0
    b SYM(out_clean)

// u_out_turned_str(x0 = label_p, x1 = label_n, x2 = old STR*, x3 = new STR*, x4 = is_person):
// Emits "  <label>: <old> → <new>\n" if old != new.
.p2align 2
u_out_turned_str:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // label.p
    mov x20, x1                     // label.n
    mov x21, x2                     // old STR*
    mov x22, x3                     // new STR*
    mov x23, x4                     // is_person
    ldp x0, x1, [x21]
    ldp x2, x3, [x22]
    bl u_str_eq
    cbnz x0, 9f
    ADDR x0, u_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ADDR x0, u_t_colsp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x21]
    cbnz x23, 1f
    mov x2, #0
    bl SYM(out_clean)
    b 2f
1:  bl u_out_person
2:  ADDR x0, u_t_arrow
    mov x1, #u_t_arrow_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22]
    cbnz x23, 3f
    mov x2, #0
    bl SYM(out_clean)
    b 4f
3:  bl u_out_person
4:  ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// u_emit_output(x0 = U_CTX *ctx) -> 0 ok, NOT_MINE on unescape failure.
.p2align 2
u_emit_output:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR s1 (old)
    // [sp, #112..127] = STR s2 (new)
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]

    // Emit overwrite advisories to stderr (plain text, !force, !quiet)
    mov x0, x19
    bl u_emit_advisories

    ldr x21, [x19, #UC_NTARGETS]
    ldr x22, [x19, #UC_TARGETS]

    tbz x20, #UB_IS_JSON, .ueo_human

    // ---- JSON array (S14.12; wrapped in {"updated":[...],"warnings":[...]} if capacity soft warnings fired) ----
    ldr x9, [x19, #UC_EXT]
    ldr x9, [x9, #UE_NCAP_WARNS]
    cbz x9, 0f
    ADDR x0, u_j_wrap_open
    mov x1, #u_j_wrap_open_len
    bl SYM(out_bytes)
0:  ADDR x0, u_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x23, #0
1:  cmp x23, x21
    b.hs 9f
    cbz x23, 2f
    ADDR x0, u_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  mov x9, #UT_SIZE
    madd x24, x23, x9, x22
    ldr x25, [x24, #UT_AFTER]

    ADDR x0, u_j_id
    mov x1, #u_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #I_ID]
    bl SYM(out_quoted)

    ADDR x0, u_j_title
    mov x1, #u_j_title_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)

    ADDR x0, u_j_status
    mov x1, #u_j_status_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)

    ADDR x0, u_j_prio
    mov x1, #u_j_prio_len
    bl SYM(out_bytes)
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)

    ADDR x0, u_j_asgn
    mov x1, #u_j_asgn_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #96]
    cbnz x1, 3f
    ADDR x0, u_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 4f
3:  bl SYM(out_quoted)

4:  ADDR x0, u_j_owner
    mov x1, #u_j_owner_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_OWNER
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #96]
    cbnz x1, 5f
    ADDR x0, u_j_null
    mov x1, #4
    bl SYM(out_bytes)
    b 6f
5:  bl SYM(out_quoted)

6:  ADDR x0, u_j_upd
    mov x1, #u_j_upd_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_UPDATED_AT
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)

    tbz x20, #UB_HAS_TICKS, 65f
    mov x0, x19
    mov x1, x24
    bl u_out_ac_json
65: tbz x20, #UB_APPEND_NOTES, 7f
    mov x0, x19
    mov x1, x24
    bl u_out_notes_json

7:  ADDR x0, u_j_rcu
    mov x1, #1
    bl SYM(out_bytes)
    add x23, x23, #1
    b 1b

9:  ldr x24, [x19, #UC_EXT]
    ldr x25, [x24, #UE_NCAP_WARNS]
    cbnz x25, 91f
    ADDR x0, u_j_rbr_nl
    mov x1, #u_j_rbr_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b .ueo_ret
91: ADDR x0, u_j_rbr_nl             // just ']' (len 1)
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, u_j_wrap_mid
    mov x1, #u_j_wrap_mid_len
    bl SYM(out_bytes)
    ldr x26, [x24, #UE_CAP_WARNS]
    mov x27, #0
92: cmp x27, x25
    b.hs 93f
    cbz x27, 921f
    ADDR x0, u_j_comma
    mov x1, #1
    bl SYM(out_bytes)
921:
    mov x9, #PCW_SIZE
    madd x10, x27, x9, x26
    ldp x0, x1, [x10, #PCW_WARN_JSON]
    bl SYM(out_bytes)
    add x27, x27, #1
    b 92b
93: ADDR x0, u_j_wrap_end
    mov x1, #u_j_wrap_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .ueo_ret

    // ---- Plain text (S14.13) ----
.ueo_human:
    tbnz x20, #UB_IS_QUIET, .ueo_ok
19: ldr x26, [x19, #UC_IS_ASKED]
    mov x23, #0
20: cmp x23, x21
    b.hs .ueo_inh
    mov x9, #UT_SIZE
    madd x24, x23, x9, x22
    ldr x25, [x24, #UT_BEFORE]
    ldr x27, [x24, #UT_AFTER]

    cbnz x26, 21f
    ADDR x0, u_t_noup
    mov x1, #u_t_noup_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #UT_ID]
    bl SYM(out_bytes)
    ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b 29f

21: ADDR x0, u_t_updated
    mov x1, #u_t_updated_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #UT_ID]
    bl SYM(out_bytes)
    ADDR x0, u_t_colsp
    mov x1, #2
    bl SYM(out_bytes)
    mov x0, x27
    mov x1, #I_TITLE
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ldp x0, x1, [sp, #112]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    // status
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    mov x0, x27
    mov x1, #I_STATUS
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ADDR x0, u_t_k_status
    mov x1, #u_t_k_status_len
    add x2, sp, #96
    add x3, sp, #112
    mov x4, #0
    bl u_out_turned_str

    // priority
    ldr w9, [x25, #I_PRIORITY]
    ldr w10, [x27, #I_PRIORITY]
    cmp w9, w10
    b.eq 22f
    ADDR x0, u_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ADDR x0, u_t_k_prio
    mov x1, #u_t_k_prio_len
    bl SYM(out_bytes)
    ADDR x0, u_t_colsp
    mov x1, #2
    bl SYM(out_bytes)
    ADDR x0, u_t_p
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    ADDR x0, u_t_arrow
    mov x1, #u_t_arrow_len
    bl SYM(out_bytes)
    ADDR x0, u_t_p
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x27, #I_PRIORITY]
    bl SYM(out_u64)
    ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)

22: // type
    mov x0, x25
    mov x1, #I_TYPE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    mov x0, x27
    mov x1, #I_TYPE
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ADDR x0, u_t_k_type
    mov x1, #u_t_k_type_len
    add x2, sp, #96
    add x3, sp, #112
    mov x4, #0
    bl u_out_turned_str

    // assignee
    mov x0, x25
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    mov x0, x27
    mov x1, #I_ASSIGNEE
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ADDR x0, u_t_k_asgn
    mov x1, #u_t_k_asgn_len
    add x2, sp, #96
    add x3, sp, #112
    mov x4, #1
    bl u_out_turned_str

    // owner
    mov x0, x25
    mov x1, #I_OWNER
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    mov x0, x27
    mov x1, #I_OWNER
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .ueo_not_mine
    ADDR x0, u_t_k_owner
    mov x1, #u_t_k_owner_len
    add x2, sp, #96
    add x3, sp, #112
    mov x4, #1
    bl u_out_turned_str

    // labels (+NEW -GONE)
    ldr x28, [x24, #UT_NLBL_NEW]
    ldr x9, [x24, #UT_NLBL_GONE]
    orr x9, x28, x9
    cbz x9, 285f
    ADDR x0, u_t_labels
    mov x1, #u_t_labels_len
    bl SYM(out_bytes)
    mov x25, #0
25: cmp x25, x28
    b.hs 26f
    ADDR x0, u_t_sp_plus
    mov x1, #2
    bl SYM(out_bytes)
    ldr x9, [x24, #UT_LBL_NEW]
    add x9, x9, x25, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x25, x25, #1
    b 25b
26: ldr x28, [x24, #UT_NLBL_GONE]
    mov x25, #0
27: cmp x25, x28
    b.hs 28f
    ADDR x0, u_t_sp_minus
    mov x1, #2
    bl SYM(out_bytes)
    ldr x9, [x24, #UT_LBL_GONE]
    add x9, x9, x25, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x25, x25, #1
    b 27b
28: ADDR x0, u_t_nl
    mov x1, #1
    bl SYM(out_bytes)

285: // acceptance criteria checklist summary
    tbz x20, #UB_HAS_TICKS, 286f
    mov x0, x19
    mov x1, x24
    bl u_out_ac_human

286: // --append-notes summary
    tbz x20, #UB_APPEND_NOTES, 29f
    mov x0, x19
    mov x1, x24
    bl u_out_notes_human

29: add x23, x23, #1
    b 20b

.ueo_inh:
    // the soft limits of workflow.capacity that were reached
    ldr x24, [x19, #UC_EXT]
    ldr x9, [x24, #UE_NCAP_WARNS]
    cbz x9, 295f
    bl SYM(rich_mode)
    tbnz x0, #63, .ueo_not_mine
    mov x2, x0
    ldp x0, x1, [x24, #UE_CAP_WARNS]
    bl SYM(capacity_say)
295:
    // beads_rust#297: emit inherited context for any target transitioning into in_progress
    cbz x26, .ueo_ok                // only Summary items
    tbnz x20, #UB_IS_QUIET, .ueo_ok
    bl SYM(setup_inherited_enabled)
    cbz x0, .ueo_ok
    mov x23, #0
30: cmp x23, x21
    b.hs .ueo_ok
    mov x9, #UT_SIZE
    madd x24, x23, x9, x22
    ldr x25, [x24, #UT_BEFORE]
    ldr x27, [x24, #UT_AFTER]
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 31f
    mov x0, x27
    mov x1, #I_STATUS
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, 31f
    // Check new status == "in_progress"
    ldp x0, x1, [sp, #112]
    ADDR x2, u_lit_in_progress
    mov x3, #11
    bl u_str_eq
    cbz x0, 31f
    // Check old status != new status (actual transition into in_progress)
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #112]
    bl u_str_eq
    cbnz x0, 31f
    ldr x0, [x19, #UC_VALS]
    add x0, x0, #UV_SETUP
    add x1, x24, #UT_ID
    bl SYM(show_emit_inherited_text)
    cbnz x0, .ueo_not_mine
31: add x23, x23, #1
    b 30b

.ueo_ok:
    mov x0, #0
    b .ueo_ret
.ueo_not_mine:
    mov x0, #NOT_MINE
.ueo_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 10: Main entry point FN(cmd_update)
// ============================================================================

// int64_t cmd_update(void): `br update [IDS...] [OPTIONS...]`
FN(cmd_update)
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR tmp1
    // [sp, #112..127] = STR tmp2
    // [sp, #128..191] = STR parts[4]
    // [sp, #192..199] = const char **list_vals

    // Guard: RUST_LOG non-empty -> NOT_MINE
    ADDR x0, u_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cu_not_mine

1:  // Allocate U_CTX, U_VALS, U_EXT
    mov x0, #UC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // U_CTX *ctx
    mov x0, #UV_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // U_VALS *vals
    str x20, [x19, #UC_VALS]
    mov x0, #UE_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #UC_EXT]

    // Parse command line for CMD_UPDATE
    mov x0, #CMD_UPDATE
    add x1, x20, #UV_LINE
    bl SYM(line_command)
    cbnz x0, .cu_not_mine

    // Reject an unported global: --jsonl
    add x21, x20, #UV_LINE          // LINE *line
    mov x0, x21
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cu_not_mine

    // Extract CTX_FLAGS -> UC_HAS
    mov x22, #0                     // has mask
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tbz x10, #0, 2f                 // F_JSON
    orr x22, x22, #UH_IS_JSON
2:  tbz x10, #1, 3f                 // F_NO_DB
    orr x22, x22, #UH_NO_DB
3:  tbz x10, #2, 4f                 // F_QUIET
    orr x22, x22, #UH_IS_QUIET

4:  // Validate clock (0 <= sec <= 253402300799, ns < 1e9)
    ADDR x9, SYM(g_ctx)
    ldp x23, x24, [x9, #CTX_NOW_SEC]
    tbnz x23, #63, .cu_not_mine
    movz x9, #0x417f
    movk x9, #0xfff4, lsl #16
    movk x9, #0x003a, lsl #32
    cmp x23, x9
    b.hi .cu_not_mine
    movz x9, #0xca00
    movk x9, #0x3b9a, lsl #16
    cmp x24, x9
    b.hs .cu_not_mine
    str x23, [x19, #UC_NOW]
    str w24, [x19, #(UC_NOW + 8)]
    str wzr, [x19, #(UC_NOW + 12)]

    // ---- Extract Stage 1 options from LINE ----
    mov x0, x21
    mov w1, #OPT_TITLE
    bl SYM(line_value)
    cbz x0, 10f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_TITLE]
    orr x22, x22, #UH_TITLE

10: mov x0, x21
    mov w1, #OPT_DESCRIPTION
    bl SYM(line_value)
    cbz x0, 11f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_DESC]
    orr x22, x22, #UH_DESC

11: mov x0, x21
    mov w1, #OPT_DESCRIPTION_FILE
    bl SYM(line_value)
    cbz x0, 12f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_DESC_FILE]

12: mov x0, x21
    mov w1, #OPT_DESIGN
    bl SYM(line_value)
    cbz x0, 13f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_DESIGN]
    orr x22, x22, #UH_DESIGN

13: mov x0, x21
    mov w1, #OPT_ACCEPTANCE_CRITERIA
    bl SYM(line_value)
    cbz x0, 14f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_AC]
    orr x22, x22, #UH_AC

14: mov x0, x21
    mov w1, #OPT_PREREQUISITES
    bl SYM(line_value)
    cbz x0, 15f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_PREREQ]
    orr x22, x22, #UH_PREREQ

15: mov x0, x21
    mov w1, #OPT_NOTES
    bl SYM(line_value)
    cbz x0, 16f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_NOTES]
    orr x22, x22, #UH_NOTES

16: mov x0, x21
    mov w1, #OPT_STATUS
    bl SYM(line_value)
    cbz x0, 17f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_STATUS]
    orr x22, x22, #UH_STATUS
    mov x24, x0
    mov x0, x23
    mov x1, x24
    add x2, x19, #UC_STATUS_NORM
    bl SYM(policy_norm_status)
    // Set UH_IS_START only for "in_progress" (11B), NOT "inprogress" (10B)
    cmp x24, #11
    b.ne 17f
    ldp x0, x1, [x19, #UC_STATUS_NORM]
    ADDR x2, u_lit_in_progress
    mov x3, #11
    bl u_str_eq
    cbz x0, 17f
    orr x22, x22, #UH_IS_START

17: mov x0, x21
    mov w1, #OPT_PRIORITY
    bl SYM(line_value)
    cbz x0, 18f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_PRIO]
    orr x22, x22, #UH_PRIORITY

18: mov x0, x21
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    cbz x0, 19f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_TYPE]
    orr x22, x22, #UH_TYPE
    mov x1, x0
    mov x0, x23
    add x2, x19, #UC_TYPE_NORM
    bl SYM(policy_uni_lower)

19: mov x0, x21
    mov w1, #OPT_ASSIGNEE
    bl SYM(line_value)
    cbz x0, 20f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_ASSIGNEE]
    orr x22, x22, #UH_ASSIGNEE

20: mov x0, x21
    mov w1, #OPT_OWNER
    bl SYM(line_value)
    cbz x0, 21f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_OWNER]
    orr x22, x22, #UH_OWNER

21: mov x0, x21
    mov w1, #OPT_CLAIM
    bl SYM(line_flag)
    cbz x0, 22f
    orr x22, x22, #UH_CLAIM
    orr x22, x22, #UH_IS_START
    ADDR x9, u_lit_in_progress
    mov x10, #11
    stp x9, x10, [x19, #UC_STATUS_NORM]

22: mov x0, x21
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cbz x0, 23f
    orr x22, x22, #UH_FORCE

23: mov x0, x21
    mov w1, #OPT_SESSION
    bl SYM(line_value)
    cbz x0, 24f
    orr x22, x22, #UH_SESSION

24: mov x0, x21
    mov w1, #OPT_SOURCE_REPO
    bl SYM(line_value)
    cbz x0, 25f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_SOURCE_REPO]
    orr x22, x22, #UH_SOURCE_REPO

25: mov x0, x21
    mov w1, #OPT_SOURCE_REPO_PATH
    bl SYM(line_value)
    cbz x0, 26f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x20, #UV_SOURCE_REPO_PATH]
    orr x22, x22, #UH_SOURCE_REPO_PATH

26: // Labels: --add-label, --remove-label, --set-labels/--labels
    mov x0, x21
    mov w1, #OPT_ADD_LABEL
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 27f
    mov x23, x0                     // count
    orr x22, x22, #UH_HAS_LABELS
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x19, #UC_LABELS_IN]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
260:
    cmp x26, x23
    b.hs 27f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 260b

27: mov x0, x21
    mov w1, #OPT_REMOVE_LABEL
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 28f
    mov x23, x0
    orr x22, x22, #UH_HAS_LABELS
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x19, #UC_LABELS_OUT]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
270:
    cmp x26, x23
    b.hs 28f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 270b

28: mov x0, x21
    mov w1, #OPT_SET_LABELS
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 281f
    orr x22, x22, #UH_HAS_LABELS
    orr x22, x22, #UH_SET_LABELS
    mov x1, x0
    ldr x0, [sp, #192]
    add x2, x19, #UC_LABELS_SET
    add x3, x19, #UC_NLABELS_SET
    bl u_split_set_labels

281: // ---- Extract Stage 3 options into U_EXT ----
    ldr x28, [x19, #UC_EXT]

    // --append-notes
    mov x0, x21
    mov w1, #OPT_APPEND_NOTES
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 282f
    mov x23, x0
    mov x9, #1
    lsl x9, x9, #UB_APPEND_NOTES
    orr x22, x22, x9
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x28, #UE_APPEND_LIST]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
2810:
    cmp x26, x23
    b.hs 2811f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 2810b
2811:
    mov x0, x24
    mov x1, x23
    add x2, x28, #UE_APPEND_BLK
    bl u_join_lines

282: // --check-acceptance
    mov x0, x21
    mov w1, #OPT_CHECK_ACCEPTANCE
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 283f
    mov x23, x0
    mov x9, #1
    lsl x9, x9, #UB_HAS_TICKS
    orr x22, x22, x9
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x28, #UE_CHECK_LIST]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
2820:
    cmp x26, x23
    b.hs 283f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 2820b

283: // --uncheck-acceptance
    mov x0, x21
    mov w1, #OPT_UNCHECK_ACCEPTANCE
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 284f
    mov x23, x0
    mov x9, #1
    lsl x9, x9, #UB_HAS_TICKS
    orr x22, x22, x9
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x28, #UE_UNCHECK_LIST]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
2830:
    cmp x26, x23
    b.hs 284f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 2830b

284: // --add-acceptance
    mov x0, x21
    mov w1, #OPT_ADD_ACCEPTANCE
    add x2, sp, #192
    bl SYM(line_values)
    cbz x0, 285f
    mov x23, x0
    mov x9, #1
    lsl x9, x9, #UB_HAS_TICKS
    orr x22, x22, x9
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x28, #UE_ADD_AC_LIST]
    mov x24, x0
    ldr x25, [sp, #192]
    mov x26, #0
2840:
    cmp x26, x23
    b.hs 285f
    ldr x27, [x25, x26, lsl #3]
    mov x0, x27
    bl u_c_len
    add x9, x24, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 2840b

285: // --due
    mov x0, x21
    mov w1, #OPT_DUE
    bl SYM(line_value)
    cbz x0, 286f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_DUE_RAW]
    orr x22, x22, #UH_DUE
    cbnz x0, 286f
    mov x9, #1
    lsl x9, x9, #UB_DUE_CLEAR
    orr x22, x22, x9

286: // --defer
    mov x0, x21
    mov w1, #OPT_DEFER
    bl SYM(line_value)
    cbz x0, 287f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_DEFER_RAW]
    orr x22, x22, #UH_DEFER
    cbnz x0, 287f
    mov x9, #1
    lsl x9, x9, #UB_DEFER_CLEAR
    orr x22, x22, x9

287: // --estimate (clap i32 exact parse -> non-i32 returns NOT_MINE cleanly)
    mov x0, x21
    mov w1, #OPT_ESTIMATE
    bl SYM(line_value)
    cbz x0, 288f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_EST_RAW]
    mov x1, x0
    mov x0, x23
    add x2, x19, #UC_EST_VAL
    bl u_parse_i32_exact
    cbnz x0, .cu_not_mine
    orr x22, x22, #UH_ESTIMATE

288: // --parent
    mov x0, x21
    mov w1, #OPT_PARENT
    bl SYM(line_value)
    cbz x0, 289f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_PARENT_RAW]
    orr x22, x22, #UH_PARENT
    cbnz x0, 289f
    mov x9, #1
    lsl x9, x9, #UB_PARENT_CLEAR
    orr x22, x22, x9

289: // --external-ref
    mov x0, x21
    mov w1, #OPT_EXTERNAL_REF
    bl SYM(line_value)
    cbz x0, 2891f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_EXT_REF]
    orr x22, x22, #UH_EXT_REF

2891: // --agent-context
    mov x0, x21
    mov w1, #OPT_AGENT_CONTEXT
    bl SYM(line_value)
    cbz x0, 2892f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_AGENT_RAW]
    orr x22, x22, #UH_AGENT_CTX

2892: // --if-unchanged
    mov x0, x21
    mov w1, #OPT_IF_UNCHANGED
    bl SYM(line_value)
    cbz x0, 2893f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_IF_UNC_RAW]
    orr x22, x22, #UH_IF_UNCHANGED

2893: // --transition-comment
    mov x0, x21
    mov w1, #OPT_TRANSITION_COMMENT
    bl SYM(line_value)
    cbz x0, 29f
    mov x23, x0
    bl u_c_len
    stp x23, x0, [x28, #UE_TCMT_RAW]
    mov x1, x0
    mov x0, x23
    add x2, x28, #UE_TCMT_TRIM
    bl u_trim_utf8
    orr x22, x22, #UH_TRANS_CMT

29: str x22, [x19, #UC_HAS]

    // ---- Open tracker setup (supports policy.yaml via u_open_setup while preserving CTX_FAULT) ----
    add x23, x20, #UV_SETUP         // SETUP *su
    mov x0, x19
    bl u_open_setup
    cbnz x0, .cu_not_mine

    // Sync config/env no_db & no_auto_flush
    bl SYM(setup_no_db)
    cbz x0, 30f
    orr x22, x22, #UH_NO_DB
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]
30: bl SYM(setup_no_auto_flush)
    cbz x0, 31f
    orr x22, x22, #UH_NO_FLUSH
31: mov x0, x21
    mov w1, #OPT_NO_AUTO_FLUSH
    bl SYM(line_flag)
    cbz x0, 32f
    orr x22, x22, #UH_NO_FLUSH
32: str x22, [x19, #UC_HAS]

    // Guard: unusable prefix (policy.yaml enforced in u_exec_txn; inherited context emitted in u_emit_output)
    bl SYM(setup_prefix_unusable)
    cbnz x0, .cu_not_mine

33: // Storage mode preconditions (no disk touched before this)
    // If SU_HAS_DB != 0 under --no-db, let write_one check it or return NOT_MINE for multi/error
    // (we'll check in pre-lock below). Without a file there is no issue, and write_run says so

    // Resolve actor via write.S::write_actor
    mov x0, x23
    mov x1, x21
    add x2, x19, #UC_ACTOR
    bl SYM(write_actor)
    cbnz x0, .cu_not_mine

    // ---- Step 0 pre-lock error collection (emitted under locks so lock files match br!) ----
    mov x0, x19
    bl u_pre_check
    cbnz x0, .cu_not_mine
    ldr x22, [x19, #UC_HAS]
    ldr w24, [x21, #L_NWORDS]
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, 45f
    cbz w24, 45f

44: // Copy L_WORDS -> UC_RAW_IDS (STR[])
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    stp x0, x24, [x19, #UC_RAW_IDS]
    mov x25, x0
    ldr x26, [x21, #L_WORDS]
    mov x27, #0
440:
    cmp x27, x24
    b.hs 45f
    ldr x28, [x26, x27, lsl #3]
    mov x0, x28
    bl u_c_len
    add x9, x25, x27, lsl #4
    stp x28, x0, [x9]
    add x27, x27, #1
    b 440b

45: ldr x9, [x19, #UC_ELSEWHERE]
    cbz x9, 450f
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, .cu_via_txn
    b .cu_not_mine                  // elsewhere.S
450:
    // Pre-lock check: when inherited_context is active and a target may transition into in_progress,
    // verify before touching locks/disk that inherited blocks can be collected for every target.
    mov x0, x19
    bl u_precheck_inherited
    cbnz x0, .cu_not_mine

    // ---- Step 1 pre-lock probe: choose write_one (single-ID mutating) vs u_exec_txn ----
    // If pre-lock error already pending -> go straight to u_exec_txn
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, .cu_via_txn

    // Parse/read --agent-context (only when no Step 0 error; YAML file returns NOT_MINE cleanly)
    tbz x22, #UB_AGENT_CTX, 451f
    mov x0, x19
    bl u_parse_agent_context
    cbnz x0, .cu_not_mine
    ldr x22, [x19, #UC_HAS]

451: // If policy.yaml exists, --no-auto-flush, or >1 ID -> go directly to u_exec_txn (policy runs once under locks!)
    mov x0, x23
    bl u_has_policy_file
    cbnz x0, .cu_via_txn
    tbnz x22, #UB_NO_FLUSH, .cu_via_txn
    ldr x9, [x19, #UC_NRAW_IDS]
    cmp x9, #1
    b.ne .cu_via_txn
    // Pre-lock read to probe whether this is a valid single-ID mutating write
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    tbz x22, #UB_NO_DB, 455f
    // In --no-db, if TMPDIR is set let store.S validate it; if unset, map & jsonl_read directly
    ADDR x0, u_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 455f
    ldr x0, [x23, #SU_JSONL]
    add x1, sp, #96
    bl SYM(file_map)
    tbnz x0, #63, .cu_not_mine
    add x0, sp, #96
    mov x1, x24
    bl SYM(jsonl_read)
    cbz x0, 458f
    mov x0, x23
    add x1, sp, #96
    mov x2, #0
    bl SYM(nodb_refused)
    b .cu_not_mine
455:
    mov x0, x23
    mov x1, x24
    bl SYM(issue_all)
    cbnz x0, .cu_not_mine           // unreadable / malformed JSONL or DB -> NOT_MINE (leaves nothing on disk)
458:
    str x24, [x19, #UC_SET]
    str xzr, [x19, #UC_HAS_WAITS]
    tbnz x22, #UB_NO_DB, 46f
    mov x0, x23
    add x1, x19, #UC_WAITS
    add x2, x19, #UC_NWAITS
    bl SYM(store_waits)
    cbnz x0, 46f
    mov x9, #1
    str x9, [x19, #UC_HAS_WAITS]
46: mov x0, x19
    mov x1, #0                      // probe mode: emit_errors = 0
    bl u_validate_and_plan
    cmn x0, #1
    b.eq .cu_not_mine
    cbnz x0, .cu_via_txn            // validation error -> run under locks in u_exec_txn
    ldr x9, [x19, #UC_NCHANGED]
    cmp x9, #1
    b.ne .cu_via_txn                // no-op (nchanged == 0) -> run in u_exec_txn

    // Single-ID valid mutating write: route through write.S::write_one first (handles auto-import,
    // needs_flush full export, close_metadata, AUTO_FLUSH_FAILED). If DB mode hits FlushOutcome::NoChange
    // (same timestamp as updated_at and write_one returns NOT_MINE without keeping a fault or pending import),
    // fall back to u_exec_txn which skips history_keep/file_put when exported JSONL == old JSONL.
    ldr x26, [x19, #UC_TARGETS]
    ldr x12, [x26, #UT_SET_IDX]
    ldr x9, [x24, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x27, x12, x10, x9          // target ISSUE *

47: // Route through write.S::write_one!
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // ISSUE *one_issue
    str x25, [x19, #UC_ONE_ISSUE]
    mov x0, x25
    mov x1, x27
    bl u_copy_issue

    mov x0, x23                     // SETUP *
    mov x1, x25                     // ISSUE *
    ADDR x2, u_write_one_cb         // callback
    mov x3, x19                     // U_CTX *more
    bl SYM(write_one)
    cbz x0, .cu_emit
    cmn x0, #1                      // NOT_MINE?
    b.ne .cu_ret                    // emitted br error status
    tbnz x22, #UB_NO_DB, .cu_ret
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .cu_ret
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, .cu_ret
    ldr x9, [x27, #I_UPDATED_SEC]
    ldr x10, [x19, #UC_NOW]
    cmp x9, x10
    b.ne .cu_ret
    ldr w9, [x27, #I_UPDATED_NS]
    ldr w10, [x19, #(UC_NOW + 8)]
    cmp w9, w10
    b.eq .cu_via_nochange
    b .cu_ret

.cu_via_txn:
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, .cu_via_step0
    str xzr, [x19, #UC_NCHANGED]
    mov x0, x23                     // SETUP *
    ubfx x1, x22, #UB_NO_FLUSH, #1  // WRF_NO_EXPORT if UB_NO_FLUSH
    ADDR x2, u_write_run_cb
    mov x3, x19                     // U_CTX *
    bl SYM(write_run)
    cbz x0, .cu_emit
    cmn x0, #1
    b.ne .cu_ret
    // DB FlushOutcome::NoChange fallback when every written target already had updated_at == now
    tbnz x22, #UB_NO_DB, .cu_ret
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .cu_ret
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, .cu_ret
    ldr x9, [x19, #UC_NCHANGED]
    cbz x9, .cu_ret
    ldr x24, [x19, #UC_NTARGETS]
    ldr x25, [x19, #UC_TARGETS]
    mov x26, #0
481: cmp x26, x24
    b.hs .cu_via_nochange
    mov x9, #UT_SIZE
    madd x27, x26, x9, x25
    ldr x9, [x27, #UT_IS_WRITTEN]
    cbz x9, 482f
    ldr x28, [x27, #UT_BEFORE]
    cbz x28, .cu_ret
    ldr x9, [x28, #I_UPDATED_SEC]
    ldr x10, [x19, #UC_NOW]
    cmp x9, x10
    b.ne .cu_ret
    ldr w9, [x28, #I_UPDATED_NS]
    ldr w10, [x19, #(UC_NOW + 8)]
    cmp w9, w10
    b.ne .cu_ret
482: add x26, x26, #1
    b 481b

.cu_via_step0:
.cu_via_nochange:
    mov x0, x19
    bl u_exec_txn
    cbnz x0, .cu_ret

.cu_emit:
    mov x0, x19
    bl u_emit_output
    b .cu_ret

.cu_not_mine:
    mov x0, #NOT_MINE
.cu_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret
END(cmd_update)

// u_precheck_inherited(x0 = U_CTX *ctx) -> 0 if safe to proceed, NOT_MINE if inherited context collection could refuse.
// Runs before any lock or write. Only active when !JSON && !QUIET && UB_IS_START && setup_inherited_enabled().
.p2align 2
u_precheck_inherited:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR file_map buf
    // [sp, #96..143]  = ID_RES (48B)
    mov x19, x0                     // ctx
    ldr x20, [x19, #UC_HAS]
    tbnz x20, #UB_IS_JSON, 80f
    tbnz x20, #UB_IS_QUIET, 80f
    ldr x9, [x19, #UC_PRE_ERR_KIND]
    cbnz x9, 80f
    // Active if UB_IS_START or UB_CLAIM or normalized UV_STATUS == "in_progress"
    tbnz x20, #UB_IS_START, 10f
    tbnz x20, #UB_CLAIM, 10f
    tbz x20, #UB_STATUS, 80f
    ldr x21, [x19, #UC_VALS]
    ldp x0, x1, [x21, #UV_STATUS]
    add x2, sp, #80
    bl SYM(policy_norm_status)
    ldp x0, x1, [sp, #80]
    ADDR x2, u_lit_in_progress
    mov x3, #11
    bl u_str_eq
    cbz x0, 80f
10: bl SYM(setup_inherited_enabled)
    cbz x0, 80f
    // If --parent is also changing the parent chain simultaneously, refuse before writing
    tbnz x20, #UB_PARENT, 90f
    ldr x21, [x19, #UC_VALS]
    add x22, x21, #UV_SETUP         // SETUP *su
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // SET *set
    tbz x20, #UB_NO_DB, 1f
    ldr x0, [x22, #SU_JSONL]
    add x1, sp, #80
    bl SYM(file_map)
    tbnz x0, #63, 80f
    add x0, sp, #80
    mov x1, x23
    bl SYM(jsonl_read)
    cbnz x0, 90f                    // unread, so nobody knows whether the text can be collected behind the write
    b 2f
1:  mov x0, x22
    mov x1, x23
    bl SYM(issue_all)
    cbnz x0, 90f
2:  ldr x24, [x19, #UC_NRAW_IDS]
    ldr x25, [x19, #UC_RAW_IDS]
    mov x26, #0
3:  cmp x26, x24
    b.hs 80f
    add x9, x25, x26, lsl #4
    ldp x2, x3, [x9]                // raw_id.p, raw_id.n
    mov x0, x23                     // set
    add x1, x22, #SU_PREFIX         // prefix STR*
    add x4, sp, #96                 // ID_RES *
    bl SYM(id_resolve)
    tbnz x0, #63, 90f               // NOT_MINE
    cbnz x0, 4f                     // not found / ambiguous -> update will error without writing
    mov x0, x22
    add x1, sp, #(96 + IDR_ID)
    bl SYM(show_can_collect_inherited)
    cbnz x0, 90f
4:  add x26, x26, #1
    b 3b
80: mov x0, #0
    b 99f
90: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

NOTE_STACK
