// cmd_create.S (arm64): `br create` and `br q` (SPEC.md S17, S29.6, S29.7, S31, S47, S71, S89; Create.antt, Quickly.antt; fta-fyk.5.1).
// Uses write.S (write_run, write_actor, write_date_str, write_is_blank),
// ids.S (id_make_hash, id_make_child, id_resolve, id_resolve_target, id_emit_error, id_prefix_make, id_first_prefix, id_is_wisp, id_is_external),
// dates.S (date_parse_flexible, date_emit_error), jsonv.S (jsonv_canonical),
// tables.S (change_issue), export.S (export_file), file.S (file_canon_dir),
// errors.S, line.S, setup.S, db.S, record.S (link_kind, out_clean, white, skip_white).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "hold.h"
#include "panel.h"
#include "capacity.h"

#define C_MOST_TEXT 10485760

// WRITE_CTX / CHANGE struct offsets (matching write.S & api.h)
#define WC_SET          0
#define WC_CHANGE       8
#define WC_CH_PAGER     8
#define WC_CH_DB        16
#define WC_CH_SETUP     24
#define WC_CH_ACTOR     32
#define WC_CH_NOW       48
#define WC_CH_WISH      64
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88
#define WC_NCHANGED     96
#define WC_TOUCHED      104
#define WC_NO_FLUSH     120

// ID_SPEC struct offsets (matching ids.S, 112 bytes)
#define IDS_PREFIX      0
#define IDS_SLUG        16
#define IDS_TITLE       32
#define IDS_DESC        48
#define IDS_ACTOR       64
#define IDS_NOW         80
#define IDS_MIN_LEN     96
#define IDS_MAX_LEN     100
#define IDS_FLAGS       104
#define IDS_SIZE        112
#define IDS_FLAG_RAW_PREFIX 1
#define LEN_TOO_MUCH    65536   // `br` can't write so many digits

// ID_RES struct offsets (matching ids.S, 48 bytes)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48
#define IDR_FLAG_EXTERNAL 1

// JSONV_ERR offsets (matching api.h, 32 bytes)
#define JERR_MSG_P      0
#define JERR_MSG_N      8
#define JERR_LINE       16
#define JERR_COL        24
#define JERR_SIZE       32

// DATE_ERR_* codes (matching api.h)
#define DATE_OK          0
#define DATE_ERR_FORMAT  1
#define DATE_ERR_UNIT    2
#define DATE_ERR_RANGE   3
#define DATE_ERR_DST     4
#define DATE_ERR_YEAR    5
#define DATE_ERR_NO_ZONE 6

// Policy struct offsets (matching policy.S & api.h)
#define PCI_HAS_ACTING  56
#define PCI_SIZE        88

// File stat masks
#define C_S_IFMT        0170000
#define C_S_IFREG       0100000
#define C_S_IFLNK       0120000

// Bit positions in CC_FLAGS (u64)
#define CB_IS_Q             0
#define CB_IS_JSON          1
#define CB_IS_QUIET         2
#define CB_IS_SILENT        3
#define CB_IS_DRY           4
#define CB_IS_EPHEMERAL     5
#define CB_IS_NO_DB         6
#define CB_HAS_TITLE        7
#define CB_HAS_TYPE         8
#define CB_HAS_PRIO         9
#define CB_HAS_DESC         10
#define CB_HAS_DESC_FILE    11
#define CB_HAS_ASSIGNEE     12
#define CB_HAS_OWNER        13
#define CB_HAS_PARENT       14
#define CB_HAS_EST          15
#define CB_EST_NEG          16
#define CB_HAS_DUE          17
#define CB_HAS_DEFER        18
#define CB_HAS_EXT_REF      19
#define CB_HAS_STATUS       20
#define CB_HAS_AC           21
#define CB_HAS_PREREQ       22
#define CB_HAS_ACTX         23
#define CB_HAS_SLUG         24
#define CB_HAS_IMPORT_FILE  25
#define CB_ACTX_IS_FILE     26
#define CB_HAS_CFG_PRIO     27
#define CB_HAS_CFG_TYPE     28
#define CB_HAS_DB_PREFIX    29
#define CB_IS_RICH          30

// C_DEP: parsed/resolved dependency (48 bytes)
#define CD_KIND         0       // STR (16)
#define CD_TARGET       16      // STR (16)
#define CD_IDX          32      // int64_t (-1 if external or unresolved)
#define CD_IS_EXT       40      // u64 (1 if external:)
#define CD_SIZE         48

// C_VALS: text values (allocated in arena, 512 bytes; all offsets < 504)
#define CV_TITLE        0       // STR (16)
#define CV_TYPE_RAW     16      // STR (16)
#define CV_TYPE_NORM    32      // STR (16)
#define CV_PRIO_RAW     48      // STR (16)
#define CV_DESC         64      // STR (16)
#define CV_DESC_FILE    80      // STR (16, C str path)
#define CV_ASSIGNEE     96      // STR (16)
#define CV_OWNER        112     // STR (16)
#define CV_PARENT_RAW   128     // STR (16)
#define CV_PARENT_ID    144     // STR (16)
#define CV_DUE_RAW      160     // STR (16)
#define CV_DUE_STR      176     // STR (16)
#define CV_DEFER_RAW    192     // STR (16)
#define CV_DEFER_STR    208     // STR (16)
#define CV_EXT_REF      224     // STR (16)
#define CV_STATUS_RAW   240     // STR (16)
#define CV_STATUS_NORM  256     // STR (16)
#define CV_AC           272     // STR (16)
#define CV_PREREQ       288     // STR (16)
#define CV_ACTX_RAW     304     // STR (16)
#define CV_ACTX_CANON   320     // STR (16)
#define CV_ACTX_ERR     336     // STR (16)
#define CV_SLUG         352     // STR (16)
#define CV_IMPORT_FILE  368     // STR (16)
#define CV_REPO_NAME    384     // STR (16)
#define CV_REPO_PATH    400     // STR (16)
#define CV_CFG_PRIO     416     // STR (16)
#define CV_CFG_TYPE     432     // STR (16)
#define CV_DB_PREFIX    448     // STR (16)
#define CV_OUT_ID       464     // STR (16)
#define CV_NOW_STR      480     // STR (16)
#define CV_DEF_TYPE     496     // STR (16, default issue_type from config or "task")
#define CV_SIZE         512

// C_CTX: main create/q context (allocated in arena, 464 bytes; all offsets < 504)
#define CC_FLAGS        0       // u64
#define CC_VALS         8       // C_VALS *
#define CC_PRIO         16      // u64 (0..4)
#define CC_EST          24      // i64
#define CC_MIN_LEN      32      // u32
#define CC_MAX_LEN      36      // u32
#define CC_PARENT_IDX   40      // i64 (-1 if none)
#define CC_ACTX_HAS_ERR 48      // u64
#define CC_RAW_LABELS   56      // STR * (comma-split raw CLI labels)
#define CC_NRAW_LABELS  64      // u64
#define CC_VALID_LABELS 72      // STR * (trimmed unique labels in CLI order)
#define CC_NVALID_LBL   80      // u64
#define CC_RAW_DEPS     88      // STR * (comma-split raw CLI deps)
#define CC_NRAW_DEPS    96      // u64
#define CC_RES_DEPS     104     // C_DEP * (resolved parent + deps in CLI order, deduped)
#define CC_NRES_DEPS    112     // u64
#define CC_ISSUE        120     // ISSUE * (created single issue)
#define CC_ISSUE_PTR    128     // const ISSUE *[1] (for WC_CHANGED)
#define CC_NOW          136     // DATE (16)
#define CC_ACTOR        152     // STR (16)
#define CC_DUE_DATE     168     // DATE (16)
#define CC_DEFER_DATE   184     // DATE (16)
#define CC_WARN_P       200     // uint8_t * (accumulated stderr warnings)
#define CC_WARN_N       208     // u64
#define CC_WARN_CAP     216     // u64
#define CC_LINE         224     // LINE (32)
#define CC_SETUP        256     // SETUP (128)
#define CC_CFG_ERR      384     // u64 (1 if DB config had invalid value -> NOT_MINE)
#define CC_DEF_PRIO     392     // u64 (default priority from config or 2)
#define CC_IMPORT_MADE  400     // MD_MADE *
#define CC_IMPORT_NMADE 408     // u64
#define CC_IMPORT_FAIL  416     // u64 (1 if Phase 2 dropped any edge -> exit 5)
#define CC_IMPORT_EMPTY 424     // u64 (1 if markdown file had 0 issues)
#define CC_POLICY       432     // POLICY * (loaded inside write_run callback)
#define CC_PROB_P12     448     // u64 (max_collision_prob scaled by 10^12, default 250_000_000_000)
#define CC_HASH_SEEN    456     // u64 (bit 0=min_hash_length, 1=max_hash_length, 2=max_collision_prob, 3=CC_PROB_P12 is less than what was said;
                                //      4..8: a row of the table `config` has min, max, prob, default_priority, default_type)
#define CC_WARNS        464     // the soft limits of workflow.capacity that were reached
#define CC_NWARNS       472     // u64
#define CC_SIZE         480

// MD_ITEM: parsed markdown issue (224 bytes)
#define MI_TITLE        0       // STR (16)
#define MI_STANDIN      16      // STR (16)
#define MI_PARENT       32      // STR (16)
#define MI_PRIO         48      // STR (16)
#define MI_TYPE         64      // STR (16)
#define MI_DESC         80      // STR (16)
#define MI_DESIGN       96      // STR (16)
#define MI_AC           112     // STR (16)
#define MI_ASSIGNEE     128     // STR (16)
#define MI_ACTX         144     // STR (16)
#define MI_LABELS       160     // STR *
#define MI_NLABELS      168     // u64
#define MI_DEPS         176     // STR *
#define MI_NDEPS        184     // u64
#define MI_STANDIN_KEY  192     // STR (16, ASCII-lowercased stand-in)
#define MI_TITLE_KEY    208     // STR (16, ASCII-lowercased title)
#define MI_SIZE         224

// MD_MADE: created markdown issue from Phase 1 (144 bytes)
#define MM_ID           0       // STR (16)
#define MM_TITLE        16      // STR (16)
#define MM_STANDIN_KEY  32      // STR (16)
#define MM_TITLE_KEY    48      // STR (16)
#define MM_DEF_PARENT   64      // STR (16, deferred parent ref)
#define MM_INL_PARENT   80      // STR (16, inline parent ID)
#define MM_ITEM         96      // MD_ITEM *
#define MM_ISSUE        104     // ISSUE *
#define MM_LABELS       112     // STR * (valid deduped labels in CLI order)
#define MM_NLABELS      120     // u64
#define MM_PRIO         128     // u64
#define MM_TYPE_NORM    136     // STR * -> wait: store STR at 136..151!
#define MM_SIZE         160

// Validation error entry (24 bytes: const char *field, STR msg)
#define VE_FIELD        0
#define VE_MSG          8
#define VE_SIZE         24
#define VE_MOST         32

RODATA
c_env_rust_log:     .asciz "RUST_LOG="
c_env_agent_name:   .asciz "BR_AGENT_NAME="
c_env_harness:      .asciz "BR_HARNESS="
c_env_model:        .asciz "BR_MODEL="
c_env_session:      .asciz "BR_SESSION="
c_dot_cstr:         .asciz "."

// Config keys
c_ck_def_prio:      .asciz "default_priority"
c_ck_def_type:      .asciz "default_type"
c_ck_min_hash:      .asciz "min_hash_length"
c_ck_max_hash:      .asciz "max_hash_length"
c_ck_max_prob:      .asciz "max_collision_prob"
c_ck_issue_pfx:     .asciz "issue_prefix"
c_ck_prefix:        .asciz "prefix"

.p2align 3
c_c_p12:            .quad 1000000000000
c_s_nan:            .ascii "nan"
c_s_infinity:       .ascii "infinity"
    .p2align 3
c_c_def_prob:       .quad 250000000000
c_c_scale:          .quad 1000000000000000000
c_c_r_lim:          .quad 62500000000000000
c_c_45e18_lo:       .quad 8106511852580896768
c_c_45e18_hi:       .quad 2
c_c_1e6:            .quad 1000000
c_c_1e9:            .quad 1000000000
c_pow10_12:
    .quad 100000000000, 10000000000, 1000000000, 100000000
    .quad 10000000, 1000000, 100000, 10000
    .quad 1000, 100, 10, 1
c_pow36:
    .quad 1, 36, 1296, 46656
    .quad 1679616, 60466176, 2176782336, 78364164096
    .quad 2821109907456, 101559956668416, 3656158440062976, 131621703842267136
    .quad 4738381338321616896

// Standard statuses & types & dep kinds
c_s_open:           .ascii "open"
c_s_in_progress:    .ascii "in_progress"
c_s_inprogress:     .ascii "inprogress"
c_s_blocked:        .ascii "blocked"
c_s_deferred:       .ascii "deferred"
c_s_draft:          .ascii "draft"
c_s_closed:         .ascii "closed"
c_s_tombstone:      .ascii "tombstone"
c_s_pinned:         .ascii "pinned"

c_s_task:           .ascii "task"
c_s_bug:            .ascii "bug"
c_s_feature:        .ascii "feature"
c_s_epic:           .ascii "epic"
c_s_chore:          .ascii "chore"
c_s_docs:           .ascii "docs"
c_s_question:       .ascii "question"

c_s_blocks:         .ascii "blocks"
c_s_blocked_by:     .ascii "blocked-by"
c_s_parent_child:   .ascii "parent-child"
c_s_cond_blocks:    .ascii "conditional-blocks"
c_s_waits_for:      .ascii "waits-for"
c_s_related:        .ascii "related"
c_s_discovered:     .ascii "discovered-from"
c_s_replies_to:     .ascii "replies-to"
c_s_relates_to:     .ascii "relates-to"
c_s_duplicates:     .ascii "duplicates"
c_s_supersedes:     .ascii "supersedes"
c_s_caused_by:      .ascii "caused-by"
c_s_empty_obj:      .ascii "{}"
c_s_br:             .ascii "br"
c_s_dot:            .ascii "."
c_s_slash:          .asciz "/"
c_s_dotbeads:       .ascii ".beads"
c_s_undbeads:       .ascii "_beads"
c_s_true:           .ascii "true"
c_s_null:           .ascii "null"
c_s_yaml:           .ascii ".yaml"
c_s_yml:            .ascii ".yml"
c_s_table:          .ascii "table"
c_s_cap_exempts:    .ascii "capacity_exemptions"

// Field names (C strings for errors.S)
c_f_id:             .asciz "id"
c_f_title:          .asciz "title"
c_f_description:    .asciz "description"
c_f_desc_file:      .asciz "description_file"
c_f_design:         .asciz "design"
c_f_ac:             .asciz "acceptance_criteria"
c_f_prereq:         .asciz "prerequisites"
c_f_notes:          .asciz "notes"
c_f_status:         .asciz "status"
c_f_issue_type:     .asciz "issue_type"
c_f_assignee:       .asciz "assignee"
c_f_owner:          .asciz "owner"
c_f_created_by:     .asciz "created_by"
c_f_ext_ref:        .asciz "external_ref"
c_f_est_mins:       .asciz "estimated_minutes"
c_f_label:          .asciz "label"
c_f_labels:         .asciz "labels"
c_f_date:           .asciz "date"
c_f_depends_on_id:  .asciz "depends_on_id"
c_f_deps:           .asciz "deps"
c_ec_val_failed:    .asciz "VALIDATION_FAILED"
c_k_field:          .asciz "field"
c_k_message:        .asciz "message"
c_k_errors:         .asciz "errors"

// Exact br 0.7.6 error & warning messages
TEXT_LIT c_e_empty,         "cannot be empty"
TEXT_LIT c_e_id_105,        "exceeds 105 characters"
TEXT_LIT c_e_id_form,       "invalid format (expected prefix-hash)"
TEXT_LIT c_e_500,           "exceeds 500 characters"
TEXT_LIT c_e_nul,           "cannot contain NUL bytes"
TEXT_LIT c_e_st50,          "custom status exceeds 50 characters"
TEXT_LIT c_e_tp50,          "custom issue type exceeds 50 characters"
TEXT_LIT c_e_200,           "exceeds 200 characters"
TEXT_LIT c_e_ext_ws,        "cannot contain whitespace"
TEXT_LIT c_e_est_neg,       "cannot be negative"
TEXT_LIT c_e_est_max,       "exceeds maximum (525960 minutes / ~1 year)"
TEXT_LIT c_e_lbl_50,        "exceeds 50 characters"
TEXT_LIT c_e_lbl_chars,     "invalid characters (only alphanumeric, hyphen, underscore, colon allowed)"
TEXT_LIT c_e_lbl_64,        "exceeds 64 labels"
TEXT_LIT c_e_ext_dup1,      "External reference '"
TEXT_LIT c_e_ext_dup2,      "' already exists on issue "
TEXT_LIT c_e_tomb_dep,      "cannot depend on tombstone issue: "
TEXT_LIT c_e_dep_multi1,    "dependency title '"
TEXT_LIT c_e_dep_multi2,    "' matches multiple issues: "
TEXT_LIT c_e_cyc1,          "Adding dependency "
TEXT_LIT c_e_cyc2,          " -> "
TEXT_LIT c_e_cyc3,          " would create a cycle"
TEXT_LIT c_e_df_stdin_utf8, "failed to read description from stdin: stream did not contain valid UTF-8"
TEXT_LIT c_e_df_stdin_io,   "failed to read description from stdin: "
TEXT_LIT c_e_df_file1,      "failed to read description file '"
TEXT_LIT c_e_df_file2,      "': "
TEXT_LIT c_e_df_file_utf8,  "': stream did not contain valid UTF-8"
TEXT_LIT c_e_actx_in1,      "agent-context: inline argument is not valid JSON: "
TEXT_LIT c_e_actx_in2,      " (hint: use `--agent-context @path/to/instructions.yaml` for a file, or pass an empty string to clear)"
TEXT_LIT c_e_actx_f1,       "agent-context: cannot read "
TEXT_LIT c_e_actx_f2,       ": "
TEXT_LIT c_e_actx_fj1,      "agent-context: JSON parse failed for "
TEXT_LIT c_e_actx_fy1,      "agent-context: YAML parse failed for "
TEXT_LIT c_e_actx_fy2,      "agent-context: YAML to JSON conversion failed for "
TEXT_LIT c_e_actx_utf8,     "stream did not contain valid UTF-8"
TEXT_LIT c_e_ve_one,        "Validation failed: "
TEXT_LIT c_e_ve_open,       "Validation errors: ["
TEXT_LIT c_e_ve_sep,        ", "
TEXT_LIT c_e_ve_item1,      "ValidationError { field: "
TEXT_LIT c_e_ve_item2,      ", message: "
TEXT_LIT c_e_ve_item3,      " }"
TEXT_LIT c_e_ve_close,      "]"
TEXT_LIT c_w_lbl1,          "Warning: invalid label '"
TEXT_LIT c_w_lbl2,          "': "

// Output JSON & text literals
TEXT_LIT c_j_id,            "{\"id\":"
TEXT_LIT c_j_title,         ",\"title\":"
TEXT_LIT c_j_desc,          ",\"description\":"
TEXT_LIT c_j_design,        ",\"design\":"
TEXT_LIT c_j_ac,            ",\"acceptance_criteria\":"
TEXT_LIT c_j_prereq,        ",\"prerequisites\":"
TEXT_LIT c_j_notes,         ",\"notes\":"
TEXT_LIT c_j_status,        ",\"status\":"
TEXT_LIT c_j_prio,          ",\"priority\":"
TEXT_LIT c_j_type,          ",\"issue_type\":"
TEXT_LIT c_j_asgn,          ",\"assignee\":"
TEXT_LIT c_j_owner,         ",\"owner\":"
TEXT_LIT c_j_mins,          ",\"estimated_minutes\":"
TEXT_LIT c_j_cat,           ",\"created_at\":"
TEXT_LIT c_j_cby,           ",\"created_by\":"
TEXT_LIT c_j_uat,           ",\"updated_at\":"
TEXT_LIT c_j_clsat,         ",\"closed_at\":"
TEXT_LIT c_j_due,           ",\"due_at\":"
TEXT_LIT c_j_defer,         ",\"defer_until\":"
TEXT_LIT c_j_extref,        ",\"external_ref\":"
TEXT_LIT c_j_repo,          ",\"source_repo\":"
TEXT_LIT c_j_repopath,      ",\"source_repo_path\":"
TEXT_LIT c_j_actx,          ",\"agent_context\":"
TEXT_LIT c_j_delat,         ",\"deleted_at\":"
TEXT_LIT c_j_delby,         ",\"deleted_by\":"
TEXT_LIT c_j_comp,          ",\"compaction_level\":0"
TEXT_LIT c_j_osize,         ",\"original_size\":0"
TEXT_LIT c_j_eph,           ",\"ephemeral\":true"
TEXT_LIT c_j_labels,        ",\"labels\":["
TEXT_LIT c_j_deps,          ",\"dependencies\":["
TEXT_LIT c_j_dep_iid,       "{\"issue_id\":"
TEXT_LIT c_j_dep_tgt,       ",\"depends_on_id\":"
TEXT_LIT c_j_dep_type,      ",\"type\":"
TEXT_LIT c_j_dep_cat,       ",\"created_at\":"
TEXT_LIT c_j_dep_cby,       ",\"created_by\":"
TEXT_LIT c_j_dep_meta,      ",\"metadata\":\"{}\",\"thread_id\":\"\"}"
TEXT_LIT c_j_rbrack,        "]"
TEXT_LIT c_j_lbrack,        "["
TEXT_LIT c_j_rbrace,        "}"
TEXT_LIT c_j_rbrace_nl,     "}\n"
TEXT_LIT c_j_created,       "{\"created\":"
TEXT_LIT c_j_comma,         ","
TEXT_LIT c_j_quote,         "\""
TEXT_LIT c_t_created,       "\xe2\x9c\x93 Created "
TEXT_LIT c_t_colsp,         ": "
TEXT_LIT c_t_nl,            "\n"
TEXT_LIT c_t_commasp,       ", "
TEXT_LIT c_t_dry_hdr,       "Dry run: would create issue "
TEXT_LIT c_t_dry_title,     "Title: "
TEXT_LIT c_t_dry_type,      "Type: "
TEXT_LIT c_t_dry_prio,      "Priority: P"
TEXT_LIT c_t_dry_lbls,      "Labels: "
TEXT_LIT c_t_dry_par,       "Parent: "
TEXT_LIT c_t_dry_deps,      "Dependencies: "

// Markdown bulk import (-f / --file) literals
c_f_file:           .asciz "file"
c_md_ext1:          .ascii "md"
c_md_ext2:          .ascii "markdown"
c_md_sec_id:        .ascii "id"
c_md_sec_parent:    .ascii "parent"
c_md_sec_prio:      .ascii "priority"
c_md_sec_type:      .ascii "type"
c_md_sec_desc:      .ascii "description"
c_md_sec_design:    .ascii "design"
c_md_sec_ac1:       .ascii "acceptance criteria"
c_md_sec_ac2:       .ascii "acceptance"
c_md_sec_asgn:      .ascii "assignee"
c_md_sec_lbls:      .ascii "labels"
c_md_sec_deps1:     .ascii "dependencies"
c_md_sec_deps2:     .ascii "deps"
c_md_sec_actx1:     .ascii "agent context"
c_md_sec_actx2:     .ascii "agent-context"
c_md_sec_actx3:     .ascii "agent_context"

TEXT_LIT c_e_md_title_comb, "cannot be combined with title arguments"
TEXT_LIT c_e_md_extref,     "--external-ref is not supported with --file"
TEXT_LIT c_e_md_ext,        "must have .md or .markdown extension"
TEXT_LIT c_e_md_dotdot,     "path must not contain '..'"
TEXT_LIT c_e_md_notfound,   "file not found: "
TEXT_LIT c_e_md_inspect,    "cannot inspect file: "
TEXT_LIT c_e_md_symlink,    "symlinked markdown imports are not allowed"
TEXT_LIT c_e_md_reg,        "must be a regular file"
TEXT_LIT c_e_md_size,       "markdown import exceeds maximum size of 10485760 bytes"
TEXT_LIT c_e_md_read,       "cannot read file: "
TEXT_LIT c_e_md_no_hdr,     "no issues found; expected '## Title' headers"
TEXT_LIT c_e_md_none,       "failed to create any issues from "
TEXT_LIT c_e_md_fail_empty, "\xe2\x9c\x97 Failed to create issue: title cannot be empty\n"
TEXT_LIT c_e_md_fail_cr,    "\xe2\x9c\x97 Failed to create "
TEXT_LIT c_e_md_fail_par,   "\xe2\x9c\x97 Failed to resolve parent for "
TEXT_LIT c_e_md_nf,         "Issue not found: "
TEXT_LIT c_e_md_utf8,       "markdown must be valid UTF-8: "
TEXT_LIT c_e_md_amb1,       "Ambiguous ID '"
TEXT_LIT c_e_md_amb2,       "': matches "
TEXT_LIT c_e_md_invid,      "Invalid issue ID format: "
TEXT_LIT c_e_md_invpr,      "Priority must be 0-4, got: "
TEXT_LIT c_e_md_multi_t1,   "Validation failed: deps: dependency title '"
TEXT_LIT c_e_md_multi_t2,   "' matches multiple issues: "
TEXT_LIT c_w_md_lbl1,       "warning: skipping invalid label '"
TEXT_LIT c_w_md_for,        "' for issue "
TEXT_LIT c_w_md_unres_p,    "warning: unresolved parent '"
TEXT_LIT c_w_md_self_p,     "warning: skipping self-parent for issue "
TEXT_LIT c_w_md_amb_p,      "warning: ambiguous parent '"
TEXT_LIT c_w_md_amb_d,      "warning: ambiguous dependency '"
TEXT_LIT c_w_md_amb_m,      " matches multiple imported issues: "
TEXT_LIT c_w_md_unres_d,    "warning: unresolved dependency '"
TEXT_LIT c_w_md_self_d,     "warning: skipping self-dependency for issue "
TEXT_LIT c_w_md_inv_d,      "warning: skipping invalid dependency '"
TEXT_LIT c_t_md_dry1,       "Dry run: would create "
TEXT_LIT c_t_md_cr1,        "\xe2\x9c\x93 Created "
TEXT_LIT c_t_md_from,       " issues from "
TEXT_LIT c_t_md_colon_nl,   ":\n"
TEXT_LIT c_t_md_indent,     "  "
TEXT_LIT c_t_created_body,  "Created "
TEXT_LIT c_qr_chk,          "\xe2\x9c\x93 "
TEXT_LIT c_qr_qopen,        "  \""
TEXT_LIT c_qr_qclose,       "\""
TEXT_LIT c_qr_title,        "Quick Create"
TEXT_LIT c_j_empty_arr,     "[]\n"
TEXT_LIT c_j_rbrack_nl,     "]\n"

TEXT

// ============================================================================
// SECTION 1: Pure byte / string / UTF-8 / numeric / validation helpers
// ============================================================================

// c_c_len(x0 = const char *s) -> x0 = length. Leaf.
.p2align 2
c_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// c_memcpy(x0 = dst, x1 = src, x2 = n). Leaf.
.p2align 2
c_memcpy:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// c_str_eq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if equal, else 0.
.p2align 2
c_str_eq:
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

// c_str_eq_ci_lit(x0 = p, x1 = n, x2 = lower_lit, x3 = lit_n) -> 1 if ASCII case-insensitive equal. Leaf.
.p2align 2
c_str_eq_ci_lit:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w6, w5, #'A'
    cmp w6, #25
    b.hi 2f
    add w5, w5, #32
2:  ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// c_has_nul(x0 = p, x1 = n) -> 1 if any NUL byte in p[0..n). Leaf.
.p2align 2
c_has_nul:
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

// c_char_count(x0 = p, x1 = n) -> x0 = Unicode scalar count in valid UTF-8. Leaf.
.p2align 2
c_char_count:
    mov x2, #0
    mov x3, #0
1:  cmp x3, x1
    b.hs 2f
    ldrb w4, [x0, x3]
    and w4, w4, #0xC0
    cmp w4, #0x80
    cinc x2, x2, ne
    add x3, x3, #1
    b 1b
2:  mov x0, x2
    ret

// c_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading/trailing Unicode White_Space.
.p2align 2
c_trim_utf8:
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

// c_has_white(x0 = p, x1 = n) -> 1 if any Unicode White_Space in p[0..n).
.p2align 2
c_has_white:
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

// c_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates STRs into NUL-terminated arena buffer.
.p2align 2
c_cat:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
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
    mov x11, x0
    mov x9, #0
3:  cmp x9, x20
    b.hs 5f
    add x10, x19, x9, lsl #4
    ldp x12, x13, [x10]
    mov x14, #0
4:  cmp x14, x13
    b.hs 45f
    ldrb w15, [x12, x14]
    strb w15, [x11], #1
    add x14, x14, #1
    b 4b
45: add x9, x9, #1
    b 3b
5:  strb wzr, [x11]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_u64_str(x0 = val, x1 = STR *out): formats decimal into arena.
.p2align 2
c_u64_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0
    cbnz x19, 1f
    mov w10, #'0'
    strb w10, [x9]
    strb wzr, [x9, #1]
    mov x10, #1
    stp x9, x10, [x20]
    b 9f
1:  mov x10, #10
    mov x11, x9
2:  cbz x19, 3f
    udiv x12, x19, x10
    msub x13, x12, x10, x19
    add w13, w13, #'0'
    strb w13, [x11], #1
    mov x19, x12
    b 2b
3:  sub x12, x11, x9
    strb wzr, [x11]
    sub x11, x11, #1
    mov x13, x9
4:  cmp x13, x11
    b.hs 5f
    ldrb w14, [x13]
    ldrb w15, [x11]
    strb w15, [x13], #1
    strb w14, [x11], #-1
    b 4b
5:  stp x9, x12, [x20]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_lower(x0 = p, x1 = n, x2 = STR *out): Rust's to_lowercase of it.
.p2align 2
c_lower:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    mov x1, x2
    bl SYM(text_lower)
    ldp x29, x30, [sp], #32
    ret

// c_ascii_lower(x0 = p, x1 = n, x2 = STR *out): ASCII lowercase copy in arena.
.p2align 2
c_ascii_lower:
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

// c_ascii_upper(x0 = p, x1 = n, x2 = STR *out): ASCII uppercase copy in arena.
.p2align 2
c_ascii_upper:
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

// c_parse_i32_exact(x0 = p, x1 = n, x2 = int64_t *out) -> 0 ok, 1 err. Leaf.
.p2align 2
c_parse_i32_exact:
    cbz x1, 9f
    mov x3, #0                      // neg
    mov x4, #0                      // idx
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
    b.hs 9f
    mov x6, #0                      // acc
    movz x7, #0x0000
    movk x7, #0x8000, lsl #16       // 0x80000000 = 2147483648
    mov x10, #10
3:  cmp x4, x1
    b.hs 4f
    ldrb w5, [x0, x4]
    sub w5, w5, #'0'
    cmp w5, #9
    b.hi 9f
    mul x6, x6, x10
    uxtw x9, w5
    add x6, x6, x9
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
    b.hs 9f
    str x6, [x2]
    mov x0, #0
    ret
9:  mov x0, #1
    ret

// c_parse_priority(x0 = p, x1 = n, x2 = uint64_t *out_prio, x3 = STR *bad_val) -> 0 ok, 1 invalid, NOT_MINE non-ASCII.
.p2align 2
c_parse_priority:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR trimmed
    // [sp, #64..79] = STR upper
    // [sp, #80..87] = int64_t val
    mov x19, x2
    mov x20, x3
    add x2, sp, #48
    bl c_trim_utf8
    ldp x21, x22, [sp, #48]
    mov x0, x21
    mov x1, x22
    bl SYM(k_ascii)
    cmp x0, x22
    b.ne .cpp_nm
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl c_ascii_upper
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
    bl c_parse_i32_exact
    cbnz x0, 5f
    ldr x9, [sp, #80]
    cmp x9, #0
    b.lt 4f
    cmp x9, #4
    b.gt 4f
    str x9, [x19]
    mov x0, #0
    b .cpp_ret
4:  ldr x9, [sp, #80]
    tbnz x9, #63, 45f
    mov x0, x9
    mov x1, x20
    bl c_u64_str
    mov x0, #1
    b .cpp_ret
45: neg x0, x9
    add x1, sp, #48
    bl c_u64_str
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
    b .cpp_ret
5:  stp x21, x22, [x20]
    mov x0, #1
    b .cpp_ret
.cpp_nm:
    mov x0, #NOT_MINE
.cpp_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// c_check_label(x0 = p, x1 = n) -> 0 ok, 1 empty, 2 >50 bytes, 3 invalid chars. Leaf.
.p2align 2
c_check_label:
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

// c_split_commas(x0 = const char **vals, x1 = count, x2 = STR **out_arr, x3 = uint64_t *out_n):
// Splits each C string on ',' into raw STR pieces in CLI order (preserving empty pieces? matches push_parts).
// Wait: push_parts in lib.rt skips nothing? Let's match clap value_delimiter=',' -> splits on ',', keeps non-empty trimmed?
// Actually clap value_delimiter=',' splits on ',' and keeps empty pieces unless filtered later; we split on ',' cleanly and keep all pieces (create filters blank labels; dep ignores empty).
.p2align 2
c_split_commas:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // vals
    mov x20, x1                     // count
    mov x21, x2                     // out_arr
    mov x22, x3                     // out_n
    str xzr, [x21]
    str xzr, [x22]
    cbz x20, 9f
    // Pass 1: count total pieces = count + total ',' bytes
    mov x23, x20                    // total
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldr x10, [x19, x9, lsl #3]
11: ldrb w11, [x10], #1
    cbz w11, 12f
    cmp w11, #','
    cinc x23, x23, eq
    b 11b
12: add x9, x9, #1
    b 1b
2:  lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // dst STR*
    str x24, [x21]
    mov x23, #0                     // written count
    mov x9, #0                      // i
3:  cmp x9, x20
    b.hs 8f
    ldr x10, [x19, x9, lsl #3]      // start
    mov x11, x10                    // cur
4:  ldrb w12, [x11]
    cbz w12, 5f
    cmp w12, #','
    b.eq 5f
    add x11, x11, #1
    b 4b
5:  sub x13, x11, x10
    add x14, x24, x23, lsl #4
    stp x10, x13, [x14]
    add x23, x23, #1
    cbz w12, 6f
    add x11, x11, #1
    mov x10, x11
    b 4b
6:  add x9, x9, #1
    b 3b
8:  str x23, [x22]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_is_std_status(x0 = lower_p, x1 = lower_n) -> 1 if standard status, else 0.
.p2align 2
c_is_std_status:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, c_s_open
    mov x3, #4
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_in_progress
    mov x3, #11
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_inprogress
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_blocked
    mov x3, #7
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_deferred
    mov x3, #8
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_draft
    mov x3, #5
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_closed
    mov x3, #6
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_pinned
    mov x3, #6
    bl c_str_eq
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_is_std_type(x0 = lower_p, x1 = lower_n) -> 1 if standard type, else 0.
.p2align 2
c_is_std_type:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, c_s_task
    mov x3, #4
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_bug
    mov x3, #3
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_feature
    mov x3, #7
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_epic
    mov x3, #4
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_chore
    mov x3, #5
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_docs
    mov x3, #4
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_question
    mov x3, #8
    bl c_str_eq
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_is_dep_kind(x0 = lower_p, x1 = lower_n) -> 1 if valid create --deps kind (exact hyphenated DependencyType::from_str or blocked-by), else 0.
.p2align 2
c_is_dep_kind:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, c_s_blocks
    mov x3, #6
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_cond_blocks
    mov x3, #18
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_waits_for
    mov x3, #9
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_blocked_by
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_related
    mov x3, #7
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_discovered
    mov x3, #15
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_replies_to
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_relates_to
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_duplicates
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_supersedes
    mov x3, #10
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_s_caused_by
    mov x3, #9
    bl c_str_eq
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_norm_status(x0 = p, x1 = n, x2 = STR *out) -> 0 ok.
// Exact Unicode lowercase + "inprogress" -> "in_progress" via policy_norm_status.
.p2align 2
c_norm_status:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(policy_norm_status)
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// c_parse_hash_len(x0 = p, x1 = n, x2 = default_val) -> x0 = a whole number as Rust's usize takes it, LEN_TOO_MUCH if it is more, or default_val
.p2align 2
c_parse_hash_len:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR trimmed
    mov x19, x2                     // default_val
    add x2, sp, #32
    bl c_trim_utf8
    ldp x9, x10, [sp, #32]
    cbz x10, 9f
    ldrb w14, [x9]
    cmp w14, #'+'
    b.ne 1f
    add x9, x9, #1
    sub x10, x10, #1
    cbz x10, 9f
1:  mov x11, #0                     // acc
    mov x13, #10
2:  cbz x10, 3f
    sub x10, x10, #1
    ldrb w14, [x9], #1
    sub w14, w14, #'0'
    cmp w14, #9
    b.hi 9f
    umulh x12, x11, x13
    cbnz x12, 9f                    // beyond 64 bits it is no number
    mul x11, x11, x13
    uxtw x14, w14
    add x12, x11, x14
    cmp x12, x11
    b.lo 9f
    mov x11, x12
    b 2b
3:  mov x0, x11
    mov x9, #LEN_TOO_MUCH
    cmp x0, x9
    csel x0, x0, x9, ls
    b 10f
9:  mov x0, x19
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_parse_prob_p12(x0 = p, x1 = n, x2 = uint64_t *out) -> x0 = 1 if valid, 3 if it is a little more than *out, 0 if invalid.
// Matches setup_more.rt::parse_prob_p12 (decimal + optional scientific exponent).
.p2align 2
c_parse_prob_p12:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR trimmed
    mov x19, x2                     // out
    add x2, sp, #64
    bl c_trim_utf8
    ldp x20, x21, [sp, #64]         // p, n
    cbz x21, .cp12_bad
    mov x9, #0                      // i = 0
    mov x22, #0                     // neg = 0
    ldrb w10, [x20]
    cmp w10, #'-'
    b.ne 1f
    mov x22, #1
    mov x9, #1
    b 2f
1:  cmp w10, #'+'
    b.ne 2f
    mov x9, #1
2:  cmp x9, x21
    b.hs .cp12_bad
    mov x23, x9                     // mant_start
    mov x11, #0                     // int_len
3:  cmp x9, x21
    b.hs 4f
    ldrb w10, [x20, x9]
    sub w12, w10, #'0'
    cmp w12, #9
    b.hi 4f
    add x11, x11, #1
    add x9, x9, #1
    b 3b
4:  mov x12, #0                     // frac_len
    cmp x9, x21
    b.hs 6f
    ldrb w10, [x20, x9]
    cmp w10, #'.'
    b.ne 6f
    add x9, x9, #1
5:  cmp x9, x21
    b.hs 6f
    ldrb w10, [x20, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.hi 6f
    add x12, x12, #1
    add x9, x9, #1
    b 5b
6:  add x13, x11, x12
    cbz x13, 30f                    // no digits in mantissa
    mov x14, x9                     // mant_end
    mov x15, #0                     // signed_exp = 0
    cmp x9, x21
    b.hs 12f
    ldrb w10, [x20, x9]
    cmp w10, #'e'
    b.eq 7f
    cmp w10, #'E'
    b.ne .cp12_bad
7:  add x9, x9, #1
    cmp x9, x21
    b.hs .cp12_bad
    mov x13, #0                     // exp_neg
    ldrb w10, [x20, x9]
    cmp w10, #'-'
    b.ne 8f
    mov x13, #1
    add x9, x9, #1
    b 9f
8:  cmp w10, #'+'
    b.ne 9f
    add x9, x9, #1
9:  cmp x9, x21
    b.hs .cp12_bad
    mov x15, #0                     // exp_abs
    mov x0, #0                      // exp_digits
    mov x1, #10
10: cmp x9, x21
    b.hs 11f
    ldrb w10, [x20, x9]
    sub w2, w10, #'0'
    cmp w2, #9
    b.hi .cp12_bad
    add x0, x0, #1
    cmp x15, #1000
    b.hs 105f
    uxtw x2, w2
    madd x15, x15, x1, x2
105:
    add x9, x9, #1
    b 10b
11: cbz x0, .cp12_bad
    cbz x13, 12f
    neg x15, x15
12: cmp x9, x21
    b.ne .cp12_bad
    // Valid float/int! If negative -> 0.
    cbz x22, 13f
    str xzr, [x19]
    mov x0, #1
    b .cp12_ret
13: // Walk mantissa [x23..x14), pos starts at int_len + signed_exp - 1
    add x0, x11, x15
    sub x0, x0, #1                  // pos (signed)
    mov x1, #0                      // whole_one
    mov x2, #0                      // frac_acc
    mov x7, #0                      // more behind the twelfth place
    ADDR x3, c_pow10_12
    ADDR x4, c_c_p12
    ldr x4, [x4]                    // P12
    mov x9, x23                     // j
14: cmp x9, x14
    b.hs 20f
    ldrb w10, [x20, x9]
    add x9, x9, #1
    cmp w10, #'.'
    b.eq 14b
    sub w10, w10, #'0'
    uxtw x10, w10                   // digit d
    cmp x0, #0
    b.gt 15f
    b.eq 16f
    // pos < 0: check pos >= -12
    cmn x0, #12
    b.lt 17f
    // idx = -(pos + 1) in 0..11
    add x5, x0, #1
    neg x5, x5
    ldr x6, [x3, x5, lsl #3]
    madd x2, x10, x6, x2
    b 18f
15: // pos > 0: any nonzero digit -> > 1.0
    cbnz x10, .cp12_over
    b 18f
16: // pos == 0: d >= 2 -> > 1.0; d == 1 -> whole_one = 1
    cmp x10, #2
    b.hs .cp12_over
    cbz x10, 18f
    mov x1, #1
    b 18f
17: // pos < -12: if whole_one && d != 0 -> > 1.0
    cbz x10, 18f
    cbnz x1, .cp12_over
    mov x7, #2
18: sub x0, x0, #1
    b 14b
20: cbz x1, 21f
    cbnz x2, .cp12_over
    str x4, [x19]                   // exact 1.0 = P12
    mov x0, #1
    b .cp12_ret
21: str x2, [x19]
    add x0, x7, #1
    b .cp12_ret
.cp12_over:
    add x4, x4, #1
    str x4, [x19]                   // P12 + 1 (> 1.0)
    mov x0, #1
    b .cp12_ret
30: // `inf`, `infinity` and `nan`, in any case, are numbers, too
    sub x1, x21, x23
    add x0, x20, x23
    ADDR x2, c_s_nan
    mov x3, #3
    cmp x1, #3
    b.eq 31f
    cmp x1, #8
    b.ne .cp12_bad
    ADDR x2, c_s_infinity
    mov x3, #8
    bl c_str_eq_ci_lit
    cbz x0, .cp12_bad
    b 32f
31: bl c_str_eq_ci_lit
    cbnz x0, 33f                    // no chance is below it
    mov x1, #3
    add x0, x20, x23
    ADDR x2, c_s_infinity
    mov x3, #3
    bl c_str_eq_ci_lit
    cbz x0, .cp12_bad
32: ADDR x4, c_c_p12
    ldr x4, [x4]
    cbz x22, .cp12_over
33: str xzr, [x19]
    mov x0, #1
    b .cp12_ret
.cp12_bad:
    mov x0, #0
.cp12_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_u128_div_u64(x0 = hi, x1 = lo, x2 = d [d > 0]) -> x0 = q_lo, x1 = q_hi. Leaf.
.p2align 2
c_u128_div_u64:
    udiv x3, x0, x2                 // q_hi = hi / d
    msub x4, x3, x2, x0             // rem = hi % d (< d)
    mov x5, #0                      // q_lo = 0
    mov x6, #64
1:  lsr x7, x4, #63                 // carry = rem >> 63
    lsr x8, x1, #63                 // top bit of lo
    lsl x4, x4, #1
    orr x4, x4, x8
    lsl x1, x1, #1
    lsl x5, x5, #1
    cbnz x7, 2f
    cmp x4, x2
    b.lo 3f
2:  sub x4, x4, x2
    orr x5, x5, #1
3:  subs x6, x6, #1
    b.ne 1b
    mov x0, x5
    mov x1, x3
    ret

// c_prob_at_len(x0 = count, x1 = len) -> x0 = scaled prob in 0..SCALE (10^18).
// Exact integer port of setup_more.rt::prob_at_len.
.p2align 2
c_prob_at_len:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    cbz x0, .cpal_zero
    cmp x1, #12
    b.hi .cpal_zero
    ADDR x25, c_c_scale
    ldr x25, [x25]                  // SCALE = 10^18
    ADDR x9, c_c_1e9
    ldr x9, [x9]
    cmp x0, x9
    b.hs .cpal_one
    mul x19, x0, x0                 // c2 = count^2 (< 10^18)
    ADDR x9, c_pow36
    ldr x20, [x9, x1, lsl #3]       // p = 36^len
    cmp x1, #10
    b.hi 1f
    mov x9, #90
    mul x9, x20, x9                 // 90 * p (fits in u64 for len <= 10)
    cmp x9, x19
    b.ls .cpal_one
1:  // x = ((c2 * SCALE) / (2 * p))
    mul x1, x19, x25                // lo = c2 * SCALE
    umulh x0, x19, x25              // hi = umulh(c2, SCALE)
    lsl x2, x20, #1                 // d = 2 * p (<= 2 * 36^12 < 2^64)
    bl c_u128_div_u64               // x0 = x_lo, x1 = x_hi
    // If x >= 45e18 -> exp_neg = 0 -> prob = SCALE
    ADDR x9, c_c_45e18_hi
    ldr x9, [x9]
    cmp x1, x9
    b.hi .cpal_one
    b.lo 2f
    ADDR x9, c_c_45e18_lo
    ldr x9, [x9]
    cmp x0, x9
    b.hs .cpal_one
2:  // Halve (x_hi, x_lo) up to 12 times while >= 62500000000000000
    mov x19, #0                     // h = 0
    mov x9, #12                     // left = 12
    ADDR x10, c_c_r_lim
    ldr x10, [x10]
3:  cbz x9, 4f
    cbnz x1, 35f
    cmp x0, x10
    b.lo 4f
35: lsr x0, x0, #1
    lsl x11, x1, #63
    orr x0, x0, x11
    lsr x1, x1, #1
    add x19, x19, #1
    sub x9, x9, #1
    b 3b
4:  // taylor_exp_neg(r = x0): 12 steps, k = 1..12
    mov x20, x0                     // r
    mov x21, x25                    // term = SCALE
    mov x22, x25                    // sum = SCALE
    mov x23, #1                     // k = 1
    mov x24, #1                     // sub = 1
5:  cmp x23, #12
    b.hi 6f
    mul x1, x21, x20                // lo = term * r
    umulh x0, x21, x20              // hi
    mul x2, x25, x23                // SCALE * k
    bl c_u128_div_u64               // x0 = next
    cbz x24, 52f
    cmp x22, x0
    b.ls 51f
    sub x22, x22, x0
    b 53f
51: mov x22, #0
    b 53f
52: add x22, x22, x0
53: mov x21, x0                     // term = next
    add x23, x23, #1
    eor x24, x24, #1
    b 5b
6:  // square_n(h = x19, cur = x22)
    cbz x19, 7f
    mul x1, x22, x22
    umulh x0, x22, x22
    mov x2, x25
    bl c_u128_div_u64
    mov x22, x0
    sub x19, x19, #1
    b 6b
7:  cmp x25, x22
    b.ls .cpal_zero
    sub x0, x25, x22
    b .cpal_ret
.cpal_zero:
    mov x0, #0
    b .cpal_ret
.cpal_one:
    mov x0, x25
.cpal_ret:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_len_for(x0 = count, x1 = min_len, x2 = max_len, x3 = prob_p12) -> x0 = optimal len.
// Exact integer port of setup_more.rt::optimal_hash_len.
.p2align 2
c_len_for:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // count
    mov x20, x1                     // len = min_len
    mov x21, x2                     // max_len
    cmp x21, x20
    b.lo 8f                         // max_len < min_len -> max_len
    cbz x3, 8f                      // prob_p12 == 0 -> max_len
    ADDR x9, c_c_p12
    ldr x9, [x9]
    cmp x3, x9
    b.hi 7f                         // prob_p12 > P12 -> min_len
    ADDR x9, c_c_1e6
    ldr x9, [x9]
    mul x22, x3, x9                 // threshold = prob_p12 * 10^6
1:  cmp x20, x21
    b.hi 8f
    mov x0, x19
    mov x1, x20
    bl c_prob_at_len
    cmp x0, x22
    b.lo 7f
    add x20, x20, #1
    b 1b
7:  mov x0, x20
    b 9f
8:  mov x0, x21
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_optimal_hash_len(x0 = count, x1 = const C_CTX *cc) -> x0 = how many digits a new id gets, or -1 if that isn't sure
//   x19 cc  x20 count  x21 the answer
.p2align 2
c_optimal_hash_len:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    mov x20, x0
    ldr w1, [x19, #CC_MIN_LEN]
    ldr w2, [x19, #CC_MAX_LEN]
    ldr x3, [x19, #CC_PROB_P12]
    bl c_len_for
    mov x21, x0
    ldr x9, [x19, #CC_HASH_SEEN]
    tbz x9, #3, 1f
    mov x0, x20
    ldr w1, [x19, #CC_MIN_LEN]
    ldr w2, [x19, #CC_MAX_LEN]
    ldr x3, [x19, #CC_PROB_P12]
    add x3, x3, #1
    bl c_len_for
    cmp x0, x21
    b.ne 2f
1:  mov x9, #LEN_TOO_MUCH
    cmp x21, x9
    b.lo 3f
2:  mov x21, #-1
3:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_non_wisp_count(x0 = const SET *set_or_0) -> x0 = count of non-wisp issues. Leaf.
.p2align 2
c_non_wisp_count:
    cbz x0, 9f
    ldp x1, x2, [x0, #S_ISSUES]     // issues, count
    mov x0, #0
    mov x3, #ISSUE_SIZE
1:  cbz x2, 8f
    ldr w4, [x1, #I_BITS]
    tbnz w4, #2, 2f                 // skip IB_WISP
    add x0, x0, #1
2:  add x1, x1, x3
    sub x2, x2, #1
    b 1b
8:  ret
9:  mov x0, #0
    ret

// c_folder_of_beads(x0 = const STR *beads_dir, x1 = STR *repo_name, x2 = STR *repo_path) -> 0 ok, NOT_MINE err.
// Exact port of br 0.7.6 create.rs::canonical_source_repo + sync/path.rs::canonical_source_repo_path:
// takes parent(beads_dir) (after BEADS_DIR & .beads/redirect), canonicalizes via file_canon_dir, extracts basename.
.p2align 2
c_folder_of_beads:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // repo_name
    mov x20, x2                     // repo_path
    stp xzr, xzr, [x19]
    stp xzr, xzr, [x20]
    ldp x21, x22, [x0]              // beads_dir.p, beads_dir.n
    cbz x21, 9f
    cbz x22, 9f

    // Strip trailing '/' while len > 1
1:  cmp x22, #1
    b.ls 2f
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.ne 2f
    mov x22, x9
    b 1b

2:  // Find last '/' in beads_dir[0..x22)
    mov x23, x22
    mov x24, #-1
3:  cbz x23, 4f
    sub x23, x23, #1
    ldrb w10, [x21, x23]
    CMP_SEP w10
    b.ne 3b
    mov x24, x23                    // slash_pos

4:  tbnz x24, #63, 45f              // no '/' in beads_dir
    cbnz x24, 42f
    ADDR x0, c_s_slash              // slash at 0 -> parent is "/"
    b 5f
42: // Copy beads_dir[0..slash_pos) + NUL into arena
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x21
    mov x2, x24
    bl c_memcpy
    strb wzr, [x23, x24]
    mov x0, x23
    b 5f

45: // No '/': parent is "." iff beads_dir == ".beads" or "_beads", else fallback "." & NULL repo_path
    mov x0, x21
    mov x1, x22
    ADDR x2, c_s_dotbeads
    mov x3, #6
    bl c_str_eq
    cbnz x0, 46f
    mov x0, x21
    mov x1, x22
    ADDR x2, c_s_undbeads
    mov x3, #6
    bl c_str_eq
    cbz x0, 47f
46: ADDR x0, c_dot_cstr
    b 5f
47: ADDR x9, c_s_dot
    mov x10, #1
    stp x9, x10, [x19]
    mov x0, #0
    b 10f

5:  // Canonicalize parent directory via file_canon_dir(x0 = parent_cstr, x1 = repo_path)
    mov x1, x20
    bl SYM(file_canon_dir)
    cbnz x0, 9f
    ldp x21, x22, [x20]
    cbz x21, 9f
    cbz x22, 9f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, 9f
    // Strip trailing '/' from canonical path while len > 1 to extract basename
    mov x9, x22
6:  cmp x9, #1
    b.ls 7f
    sub x10, x9, #1
    ldrb w11, [x21, x10]
    CMP_SEP w11
    b.ne 7f
    mov x9, x10
    b 6b
7:  cmp x9, #1
    b.ne 72f
    ldrb w10, [x21]
    CMP_SEP w10
    b.ne 72f
    // Root "/" has no basename -> fallback "."
    ADDR x11, c_s_dot
    mov x12, #1
    stp x11, x12, [x19]
    mov x0, #0
    b 10f
72: mov x10, x9
73: cbz x10, 74f
    sub x10, x10, #1
    ldrb w11, [x21, x10]
    CMP_SEP w11
    b.ne 73b
    add x10, x10, #1
74: add x11, x21, x10
    sub x12, x9, x10
    cbz x12, 75f
    stp x11, x12, [x19]
    mov x0, #0
    b 10f
75: ADDR x11, c_s_dot
    mov x12, #1
    stp x11, x12, [x19]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_append_warn(x0 = C_CTX *cc, x1 = const uint8_t *p, x2 = uint64_t n): appends warning bytes to CC_WARN.
.p2align 2
c_append_warn:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 9f
    ldr x9, [x19, #CC_WARN_N]
    ldr x10, [x19, #CC_WARN_CAP]
    add x11, x9, x21
    cmp x11, x10
    b.ls 2f
    lsl x22, x10, #1
    cmp x22, #4096
    mov x12, #4096
    csel x22, x12, x22, lo
    cmp x22, x11
    csel x22, x11, x22, lo
    mov x0, x22
    bl SYM(arena_alloc)
    ldr x1, [x19, #CC_WARN_P]
    ldr x2, [x19, #CC_WARN_N]
    mov x11, x0
    bl c_memcpy
    str x11, [x19, #CC_WARN_P]
    str x22, [x19, #CC_WARN_CAP]
2:  ldr x0, [x19, #CC_WARN_P]
    ldr x9, [x19, #CC_WARN_N]
    add x0, x0, x9
    mov x1, x20
    mov x2, x21
    bl c_memcpy
    ldr x9, [x19, #CC_WARN_N]
    add x9, x9, x21
    str x9, [x19, #CC_WARN_N]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_flush_warnings(x0 = C_CTX *cc): what CC_WARN has goes to standard error, behind what stands there already
.p2align 2
c_flush_warnings:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x9, [x0, #CC_WARN_N]
    cbz x9, 1f
    str xzr, [x0, #CC_WARN_N]
    ldr x0, [x0, #CC_WARN_P]
    mov x1, x9
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_as_note)
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_emit_val_errors(x0 = const VE *errs, x1 = uint64_t count) -> br exit status (4).
// Mirrors cmd_update.S: single -> error_validation; multiple -> ValidationErrors with JSON errors array.
.p2align 2
c_emit_val_errors:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]  = STR jvals[2]
    // [sp, #112..127] = STR item_obj / ctx_obj
    // [sp, #128..143] = STR arr_str
    mov x19, x0                     // errs
    mov x20, x1                     // count
    cmp x20, #1
    b.ne 10f
    ldr x0, [x19, #VE_FIELD]
    ldp x1, x2, [x19, #VE_MSG]
    bl SYM(error_validation)
    b 99f

10: // JSON array parts (2*count + 2)
    lsl x0, x20, #1
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // json_parts
    ADDR x9, c_j_lbrack
    mov x10, #1
    stp x9, x10, [x22]
    mov x24, #1                     // json_n

    mov x25, #0                     // i
11: cmp x25, x20
    b.hs 15f
    cbz x25, 12f
    ADDR x9, c_j_comma
    mov x10, #1
    add x11, x22, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
12: mov x9, #VE_SIZE
    madd x26, x25, x9, x19          // &errs[i]

    // JSON object {"field":...,"message":...}
    ldr x0, [x26, #VE_FIELD]
    bl c_c_len
    mov x1, x0
    ldr x0, [x26, #VE_FIELD]
    add x2, sp, #80
    bl SYM(err_jtext)
    ldp x0, x1, [x26, #VE_MSG]
    add x2, sp, #96
    bl SYM(err_jtext)
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, c_k_field
    ADDR x10, c_k_message
    stp x9, x10, [x0]
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #112]
    add x11, x22, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1

    add x25, x25, #1
    b 11b

15:
    ADDR x9, c_j_rbrack
    mov x10, #1
    add x11, x22, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1

    mov x0, x22
    mov x1, x24
    add x2, sp, #128                // arr_str
    bl c_cat
    mov x0, #8
    bl SYM(arena_alloc)
    ADDR x9, c_k_errors
    str x9, [x0]
    add x1, sp, #128
    mov x2, #1
    add x3, sp, #112                // ctx_obj
    bl SYM(err_ctx_object)

    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl c_faults_text
    ADDR x0, c_ec_val_failed
    add x1, sp, #80
    mov x2, #1
    mov x3, #0
    add x4, sp, #112
    bl SYM(error_put)

99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- a new issue is looked through as a whole, as `br` does before it stores one (S116.4)

// c_bad(x2 = field (C text), x3, x4 = what is wrong; x20 the faults, x21 how many): one more
c_bad:
    mov x9, #VE_SIZE
    madd x10, x21, x9, x20
    str x2, [x10, #VE_FIELD]
    stp x3, x4, [x10, #VE_MSG]
    add x21, x21, #1
    ret

// c_nul_bad(x0 = const STR *text, x2 = field; x20, x21)
.p2align 2
c_nul_bad:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    ldp x0, x1, [x0]
    cbz x1, 1f
    bl c_has_nul
    cbz x0, 1f
    ldr x2, [sp, #16]
    ADDR x3, c_e_nul
    mov x4, #c_e_nul_len
    bl c_bad
1:  ldp x29, x30, [sp], #32
    ret

// c_name_bad(x0 = const STR *name, x2 = field; x20, x21): a name has 200 characters at most
.p2align 2
c_name_bad:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x2, [sp, #16]
    bl c_nul_bad
    ldr x9, [sp, #16]
    ldp x0, x1, [x9]
    cbz x1, 1f
    bl c_char_count
    cmp x0, #200
    b.ls 1f
    ldr x2, [sp, #24]
    ADDR x3, c_e_200
    mov x4, #c_e_200_len
    bl c_bad
1:  ldp x29, x30, [sp], #32
    ret

// c_whole(x0 = const ISSUE *iss, x1 = VE errs[VE_MOST], x2 = how many labels to look at) -> how many faults, in br's order
//   x19 iss  x20 errs  x21 how many  x22 labels
.p2align 2
c_whole:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
    mov x22, x2
    ldr x9, [x19, #(I_ID + 8)]
    cmp x9, #105
    b.ls 1f
    ADDR x2, c_f_id
    ADDR x3, c_e_id_105
    mov x4, #c_e_id_105_len
    bl c_bad
1:  ldp x0, x1, [x19, #I_ID]
    bl SYM(id_is_right)
    cbnz x0, 2f
    ADDR x2, c_f_id
    ADDR x3, c_e_id_form
    mov x4, #c_e_id_form_len
    bl c_bad
2:  ldp x0, x1, [x19, #I_TITLE]
    bl SYM(write_is_blank)
    cbz x0, 3f
    ADDR x2, c_f_title
    ADDR x3, c_e_empty
    mov x4, #c_e_empty_len
    bl c_bad
3:  ldp x0, x1, [x19, #I_TITLE]
    bl c_char_count
    cmp x0, #500
    b.ls 4f
    ADDR x2, c_f_title
    ADDR x3, c_e_500
    mov x4, #c_e_500_len
    bl c_bad
4:  add x0, x19, #I_TITLE
    ADDR x2, c_f_title
    bl c_nul_bad
    add x0, x19, #I_DESCRIPTION
    ADDR x2, c_f_description
    bl c_nul_bad
    add x0, x19, #I_DESIGN
    ADDR x2, c_f_design
    bl c_nul_bad
    add x0, x19, #I_ACCEPTANCE
    ADDR x2, c_f_ac
    bl c_nul_bad
    add x0, x19, #I_PREREQUISITES
    ADDR x2, c_f_prereq
    bl c_nul_bad
    add x0, x19, #I_STATUS
    ADDR x2, c_f_status
    bl c_nul_bad
    ldp x0, x1, [x19, #I_STATUS]
    bl c_is_std_status
    cbnz x0, 5f
    ldp x0, x1, [x19, #I_STATUS]
    bl c_char_count
    cmp x0, #50
    b.ls 5f
    ADDR x2, c_f_status
    ADDR x3, c_e_st50
    mov x4, #c_e_st50_len
    bl c_bad
5:  add x0, x19, #I_TYPE
    ADDR x2, c_f_issue_type
    bl c_nul_bad
    ldp x0, x1, [x19, #I_TYPE]
    bl c_is_std_type
    cbnz x0, 6f
    ldp x0, x1, [x19, #I_TYPE]
    bl c_char_count
    cmp x0, #50
    b.ls 6f
    ADDR x2, c_f_issue_type
    ADDR x3, c_e_tp50
    mov x4, #c_e_tp50_len
    bl c_bad
6:  add x0, x19, #I_ASSIGNEE
    ADDR x2, c_f_assignee
    bl c_name_bad
    add x0, x19, #I_OWNER
    ADDR x2, c_f_owner
    bl c_name_bad
    add x0, x19, #I_CREATED_BY
    ADDR x2, c_f_created_by
    bl c_name_bad
    add x0, x19, #I_EXTERNAL_REF
    ADDR x2, c_f_ext_ref
    bl c_nul_bad
    ldr x9, [x19, #(I_EXTERNAL_REF + 8)]
    cbz x9, 8f
    cmp x9, #200
    b.ls 7f
    ADDR x2, c_f_ext_ref
    ADDR x3, c_e_200
    mov x4, #c_e_200_len
    bl c_bad
7:  ldp x0, x1, [x19, #I_EXTERNAL_REF]
    bl c_has_white
    cbz x0, 8f
    ADDR x2, c_f_ext_ref
    ADDR x3, c_e_ext_ws
    mov x4, #c_e_ext_ws_len
    bl c_bad
8:  cmp x22, #64
    b.ls 9f
    ADDR x2, c_f_labels
    ADDR x3, c_e_lbl_64
    mov x4, #c_e_lbl_64_len
    bl c_bad
9:  ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 12f
    ldr x9, [x19, #I_MINUTES]
    tbz x9, #63, 11f
    ADDR x2, c_f_est_mins
    ADDR x3, c_e_est_neg
    mov x4, #c_e_est_neg_len
    bl c_bad
    b 12f
11: movz x10, #0x0688
    movk x10, #0x0008, lsl #16      // 525960
    cmp x9, x10
    b.ls 12f
    ADDR x2, c_f_est_mins
    ADDR x3, c_e_est_max
    mov x4, #c_e_est_max_len
    bl c_bad
12: mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_faults_text(x0 = const VE *errs, x1 = how many [> 0], x2 = STR *out): `Validation failed: FIELD: WHY`, or all of them
//   x19 errs  x20 how many  x21 parts  x22 how many parts  x23 i  x24 out
.p2align 2
c_faults_text:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR
    mov x19, x0
    mov x20, x1
    mov x24, x2
    mov x9, #6
    mul x0, x20, x9
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x21, x0
    mov x23, #0
    cmp x20, #1
    b.ne 1f
    ADDR x9, c_e_ve_one
    mov x10, #c_e_ve_one_len
    stp x9, x10, [x21]
    ldr x0, [x19, #VE_FIELD]
    bl c_c_len
    ldr x9, [x19, #VE_FIELD]
    stp x9, x0, [x21, #16]
    ADDR x9, c_t_colsp
    mov x10, #2
    stp x9, x10, [x21, #32]
    ldp x9, x10, [x19, #VE_MSG]
    stp x9, x10, [x21, #48]
    mov x22, #4
    b 9f
1:  ADDR x9, c_e_ve_open
    mov x10, #c_e_ve_open_len
    stp x9, x10, [x21]
    mov x22, #1
2:  cmp x23, x20
    b.hs 5f
    cbz x23, 3f
    ADDR x9, c_e_ve_sep
    mov x10, #c_e_ve_sep_len
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11]
    add x22, x22, #1
3:  ADDR x9, c_e_ve_item1
    mov x10, #c_e_ve_item1_len
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11]
    mov x9, #VE_SIZE
    madd x10, x23, x9, x19
    ldr x0, [x10, #VE_FIELD]
    bl c_c_len
    mov x1, x0
    mov x9, #VE_SIZE
    madd x10, x23, x9, x19
    ldr x0, [x10, #VE_FIELD]
    add x2, sp, #64
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #64]
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11, #16]
    ADDR x9, c_e_ve_item2
    mov x10, #c_e_ve_item2_len
    stp x9, x10, [x11, #32]
    mov x9, #VE_SIZE
    madd x10, x23, x9, x19
    ldp x0, x1, [x10, #VE_MSG]
    add x2, sp, #64
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #64]
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11, #48]
    ADDR x9, c_e_ve_item3
    mov x10, #c_e_ve_item3_len
    stp x9, x10, [x11, #64]
    add x22, x22, #5
    add x23, x23, #1
    b 2b
5:  ADDR x9, c_e_ve_close
    mov x10, #c_e_ve_close_len
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11]
    add x22, x22, #1
9:  mov x0, x21
    mov x1, x22
    mov x2, x24
    bl c_cat
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_page_bad(x0 = C_CTX *cc, x1 = const STR *title, x2 = const VE *errs, x3 = how many): `✗ Failed to create TITLE: WHY`
.p2align 2
c_page_bad:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR
    mov x19, x0
    mov x20, x1
    mov x0, x2
    mov x1, x3
    add x2, sp, #32
    bl c_faults_text
    mov x0, x19
    ADDR x1, c_e_md_fail_cr
    mov x2, #c_e_md_fail_cr_len
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [x20]
    bl c_append_warn_clean
    mov x0, x19
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl c_append_warn
    mov x0, x19
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_q_warns(x0 = C_CTX *cc): `br q` leaves labels out that it can't take, and says so
//   x19 cc  x20 how many are left  x21 the next
.p2align 2
c_q_warns:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR
    mov x19, x0
    ldr x21, [x19, #CC_RAW_LABELS]
    ldr x20, [x19, #CC_NRAW_LABELS]
1:  cbz x20, 9f
    sub x20, x20, #1
    ldp x0, x1, [x21], #16
    add x2, sp, #48
    bl c_trim_utf8
    ldp x0, x1, [sp, #48]
    cbz x1, 1b
    bl c_check_label
    cbz x0, 1b
    mov x22, x0
    mov x0, x19
    ADDR x1, c_w_lbl1
    mov x2, #c_w_lbl1_len
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl c_append_warn_clean
    mov x0, x19
    ADDR x1, c_w_lbl2
    mov x2, #c_w_lbl2_len
    bl c_append_warn
    ADDR x1, c_e_lbl_50
    mov x2, #c_e_lbl_50_len
    cmp x22, #2
    b.eq 2f
    ADDR x1, c_e_lbl_chars
    mov x2, #c_e_lbl_chars_len
2:  mov x0, x19
    bl c_append_warn
    mov x0, x19
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 1b
9:  mov x0, x19
    bl c_flush_warnings
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 2: File readers (--description-file, --agent-context) & Creation Config
// ============================================================================

// c_check_attr_envs(void) -> 1 if any Tier-1 attribution env is set & non-blank, else 0.
.p2align 2
c_check_attr_envs:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x0, c_env_agent_name
    bl SYM(env_find)
    cbz x0, 1f
    mov x19, x0
    bl c_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    cbz x0, 8f
1:  ADDR x0, c_env_harness
    bl SYM(env_find)
    cbz x0, 2f
    mov x19, x0
    bl c_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    cbz x0, 8f
2:  ADDR x0, c_env_model
    bl SYM(env_find)
    cbz x0, 3f
    mov x19, x0
    bl c_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    cbz x0, 8f
3:  ADDR x0, c_env_session
    bl SYM(env_find)
    cbz x0, 4f
    mov x19, x0
    bl c_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    cbz x0, 8f
4:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_read_desc_file(x0 = const char *path, x1 = STR *out, x2 = STR *err_msg) -> 0 ok, 1 validation err, NOT_MINE >10MiB/special.
.p2align 2
c_read_desc_file:
    stp x29, x30, [sp, #-(144 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..127] = STR parts[4]
    // [sp, #128..143] = STR os_err / read_so_far
    // [sp, #144..] = STAT_STRUCT
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x20]
    stp xzr, xzr, [x21]

    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne .crdf_disk
    ldrb w9, [x19, #1]
    cbnz w9, .crdf_disk

    movz x0, #0x0010
    movk x0, #0x00a0, lsl #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    movz x24, #0x0001
    movk x24, #0x00a0, lsl #16
1:  sub x2, x24, x23
    cbz x2, .crdf_nm
    mov x0, #0
    add x1, x22, x23
    bl SYM(sys_read)
    tbnz x0, #63, .crdf_stdin_io
    cbz x0, 2f
    add x23, x23, x0
    b 1b
2:  movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x23, x9
    b.hi .crdf_nm
    cbz x23, .crdf_ok
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbnz x0, .crdf_ok
    ADDR x9, c_e_df_stdin_utf8
    mov x10, #c_e_df_stdin_utf8_len
    stp x9, x10, [x21]
    mov x0, #1
    b .crdf_ret

.crdf_stdin_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .crdf_nm
    ADDR x9, c_e_df_stdin_io
    mov x10, #c_e_df_stdin_io_len
    stp x9, x10, [sp, #64]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #80]
    add x0, sp, #64
    mov x1, #2
    mov x2, x21
    bl c_cat
    mov x0, #1
    b .crdf_ret

.crdf_disk:
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .crdf_file_io
    mov x24, x0
    add x1, sp, #144
    bl SYM(sys_fstat)
    tbnz x0, #63, .crdf_close_io
    add x9, sp, #144
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #C_S_IFMT
    cmp w10, #C_S_IFREG
    b.ne .crdf_close_nm
    ldr x23, [x9, #STAT_SIZE_OFF]
    movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x23, x9
    b.hi .crdf_close_nm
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
    tbnz x0, #63, .crdf_close_io
    cbz x0, 4f
    ldr x9, [sp, #128]
    add x9, x9, x0
    str x9, [sp, #128]
    b 3b
4:  mov x0, x24
    bl SYM(sys_close)
    ldr x23, [sp, #128]
    cbz x23, .crdf_ok
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbnz x0, .crdf_ok
    mov x0, x19
    bl c_c_len
    mov x1, x0
    mov x0, x19
    mov x2, x21
    bl SYM(text_lossy)
    ldp x19, x24, [x21]
    ADDR x9, c_e_df_file1
    mov x10, #c_e_df_file1_len
    stp x9, x10, [sp, #64]
    stp x19, x24, [sp, #80]
    ADDR x9, c_e_df_file_utf8
    mov x10, #c_e_df_file_utf8_len
    stp x9, x10, [sp, #96]
    add x0, sp, #64
    mov x1, #3
    mov x2, x21
    bl c_cat
    mov x0, #1
    b .crdf_ret

5:  mov x0, x24
    bl SYM(sys_close)
    ADDR x22, c_dot_cstr            // non-null empty string so dry-run knows -d/--description-file was given
    mov x23, #0
.crdf_ok:
    cbnz x22, 6f
    ADDR x22, c_dot_cstr
6:  stp x22, x23, [x20]
    mov x0, #0
    b .crdf_ret

.crdf_close_io:
    mov x22, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x22
.crdf_file_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .crdf_nm
    mov x0, x19
    bl c_c_len
    mov x1, x0
    mov x0, x19
    mov x2, x21
    bl SYM(text_lossy)
    ldp x19, x24, [x21]
    ADDR x9, c_e_df_file1
    mov x10, #c_e_df_file1_len
    stp x9, x10, [sp, #64]
    stp x19, x24, [sp, #80]
    ADDR x9, c_e_df_file2
    mov x10, #c_e_df_file2_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #112]
    add x0, sp, #64
    mov x1, #4
    mov x2, x21
    bl c_cat
    mov x0, #1
    b .crdf_ret

.crdf_close_nm:
    mov x0, x24
    bl SYM(sys_close)
.crdf_nm:
    mov x0, #NOT_MINE
.crdf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(144 + STAT_STRUCT)
    ret

// c_is_yaml_ext(x0 = p, x1 = n) -> 1 if ends with .yaml or .yml (ASCII ci). Leaf.
.p2align 2
c_is_yaml_ext:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #5
    b.lo 1f
    add x0, x19, x20
    sub x0, x0, #5
    mov x1, #5
    ADDR x2, c_s_yaml
    mov x3, #5
    bl c_str_eq_ci_lit
    cbnz x0, 8f
1:  cmp x20, #4
    b.lo 9f
    add x0, x19, x20
    sub x0, x0, #4
    mov x1, #4
    ADDR x2, c_s_yml
    mov x3, #4
    bl c_str_eq_ci_lit
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_parse_agent_ctx(x0 = C_CTX *cc) -> 0 ok (may set CC_ACTX_HAS_ERR + CV_ACTX_ERR), NOT_MINE if YAML/special.
.p2align 2
c_parse_agent_ctx:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR trimmed
    // [sp, #96..127]  = JSONV_ERR (32)
    // [sp, #128..143] = STR os_err
    // [sp, #208..215] = read_so_far
    // [sp, #224..]    = STAT_STRUCT
    mov x19, x0
    ldr x20, [x19, #CC_VALS]
    ldp x0, x1, [x20, #CV_ACTX_RAW]
    add x2, sp, #80
    bl c_trim_utf8
    ldp x21, x22, [sp, #80]
    cbnz x22, 1f
    // Blank -> leave unset
    stp xzr, xzr, [x20, #CV_ACTX_CANON]
    mov x0, #0
    b .cpac_ret

1:  ldrb w9, [x21]
    cmp w9, #'@'
    b.eq .cpac_file

    // Inline JSON
    mov x0, x21
    mov x1, x22
    add x2, x20, #CV_ACTX_CANON
    add x3, sp, #96
    bl SYM(jsonv_canonical)
    cbz x0, .cpac_ok
    mov x0, #(3 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_actx_in1
    mov x10, #c_e_actx_in1_len
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #(96 + JERR_MSG_P)]
    stp x9, x10, [x0, #16]
    ADDR x9, c_e_actx_in2
    mov x10, #c_e_actx_in2_len
    stp x9, x10, [x0, #32]
    mov x1, #3
    add x2, x20, #CV_ACTX_ERR
    bl c_cat
    mov x9, #1
    str x9, [x19, #CC_ACTX_HAS_ERR]
    mov x0, #0
    b .cpac_ret

.cpac_file:
    ldr x9, [x19, #CC_FLAGS]
    orr x9, x9, #(1 << CB_ACTX_IS_FILE)
    str x9, [x19, #CC_FLAGS]
    add x21, x21, #1
    sub x22, x22, #1
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x21
    mov x2, x22
    bl c_memcpy
    strb wzr, [x23, x22]

    mov x0, x23
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .cpac_file_io
    mov x24, x0
    add x1, sp, #224
    bl SYM(sys_fstat)
    tbnz x0, #63, .cpac_close_io
    add x9, sp, #224
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #C_S_IFMT
    cmp w10, #C_S_IFREG
    b.ne .cpac_close_nm
    ldr x25, [x9, #STAT_SIZE_OFF]
    movz x9, #0x0000
    movk x9, #0x00a0, lsl #16
    cmp x25, x9
    b.hi .cpac_close_nm
    cbz x25, 6f
    add x0, x25, #16
    bl SYM(arena_alloc)
    mov x26, x0
    str xzr, [sp, #208]
4:  ldr x9, [sp, #208]
    sub x2, x25, x9
    cbz x2, 5f
    mov x0, x24
    add x1, x26, x9
    bl SYM(sys_read)
    tbnz x0, #63, .cpac_close_io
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

7:  cbz x25, 8f
    mov x0, x26
    mov x1, x25
    bl SYM(k_utf8)
    cbnz x0, 8f
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_actx_f1
    mov x10, #c_e_actx_f1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, c_e_actx_f2
    mov x10, #c_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ADDR x9, c_e_actx_utf8
    mov x10, #c_e_actx_utf8_len
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #CV_ACTX_ERR
    bl c_cat
    mov x9, #1
    str x9, [x19, #CC_ACTX_HAS_ERR]
    mov x0, #0
    b .cpac_ret

8:  mov x0, x21
    mov x1, x22
    bl c_is_yaml_ext
    cbz x0, 9f
    mov x0, x26
    mov x1, x25
    add x2, sp, #128                // the JSON, or what is wrong
    bl SYM(yaml_json)
    tbnz x0, #63, .cpac_nm
    cbnz x0, 81f
    ldp x9, x10, [sp, #128]
    add x11, x20, #CV_ACTX_CANON
    stp x9, x10, [x11]
    b .cpac_ok
81: mov x25, x0
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_actx_fy1
    mov x10, #c_e_actx_fy1_len
    cmp x25, #1
    b.eq 82f
    ADDR x9, c_e_actx_fy2
    mov x10, #c_e_actx_fy2_len
82: stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, c_e_actx_f2
    mov x10, #c_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #CV_ACTX_ERR
    bl c_cat
    mov x9, #1
    str x9, [x19, #CC_ACTX_HAS_ERR]
    mov x0, #0
    b .cpac_ret

9:  mov x0, x26
    mov x1, x25
    add x2, x20, #CV_ACTX_CANON
    add x3, sp, #96
    bl SYM(jsonv_canonical)
    cbz x0, .cpac_ok
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_actx_fj1
    mov x10, #c_e_actx_fj1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, c_e_actx_f2
    mov x10, #c_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #(96 + JERR_MSG_P)]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #CV_ACTX_ERR
    bl c_cat
    mov x9, #1
    str x9, [x19, #CC_ACTX_HAS_ERR]
    mov x0, #0
    b .cpac_ret

.cpac_close_io:
    mov x25, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x25
.cpac_file_io:
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .cpac_nm
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_actx_f1
    mov x10, #c_e_actx_f1_len
    stp x9, x10, [x0]
    stp x21, x22, [x0, #16]
    ADDR x9, c_e_actx_f2
    mov x10, #c_e_actx_f2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, x20, #CV_ACTX_ERR
    bl c_cat
    mov x9, #1
    str x9, [x19, #CC_ACTX_HAS_ERR]
    mov x0, #0
    b .cpac_ret

.cpac_close_nm:
    mov x0, x24
    bl SYM(sys_close)
.cpac_nm:
    mov x0, #NOT_MINE
    b .cpac_ret
.cpac_ok:
    mov x0, #0
.cpac_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// c_key_is(x0 = p, x1 = n, x2 = key, x3 = its length) -> 1 if br takes them for the same key: case and `-` or `_` don't matter
.p2align 2
c_key_is:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    add x4, x4, #1
    cmp w5, w6
    b.eq 1b
    cmp w6, #'_'
    b.ne 2f
    cmp w5, #'-'
    b.eq 1b
    b 9f
2:  sub w7, w5, #'A'
    cmp w7, #25
    b.hi 9f
    add w5, w5, #32
    cmp w5, w6
    b.eq 1b
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// c_take_prob(x0 = p, x1 = n, x2 = C_CTX *cc): max_collision_prob; what isn't a number leaves 0.25
.p2align 2
c_take_prob:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x2, x19, #CC_PROB_P12
    bl c_parse_prob_p12
    cbz x0, 1f
    cmp x0, #3
    b.ne 2f
    ldr x9, [x19, #CC_HASH_SEEN]
    orr x9, x9, #8
    str x9, [x19, #CC_HASH_SEEN]
    b 2f
1:  ADDR x9, c_c_def_prob
    ldr x9, [x9]
    str x9, [x19, #CC_PROB_P12]
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_row_is_new(x9 = the bit, x19 = cc) -> 1 if no other row of `config` had that key; two of them: br takes one by chance
c_row_is_new:
    ldr x10, [x19, #CC_HASH_SEEN]
    and x0, x10, x9
    cbnz x0, 1f
    orr x10, x10, x9
    str x10, [x19, #CC_HASH_SEEN]
    mov x0, #1
    ret
1:  mov x9, #1
    str x9, [x19, #CC_CFG_ERR]
    mov x0, #0
    ret

// DB config walk callback for creation_config.
// c_db_cfg_cb(x0 = const DB_ROW *row, x1 = C_CTX *cc) -> 0.
.p2align 2
c_db_cfg_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111] = DB_VAL[2] (48B)
    mov x19, x1                     // cc
    add x1, sp, #64
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(64 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(64 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + DV_PTR)]          // key
    ldp x22, x23, [sp, #(64 + DV_SIZE + DV_PTR)]// val
    ldr x24, [x19, #CC_VALS]

    // Copy val into arena so it cannot point into temp DB page if reused
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x1, x22
    mov x2, x23
    mov x22, x0
    bl c_memcpy
    strb wzr, [x22, x23]

    // the key without white space around it
    mov x0, x20
    mov x1, x21
    add x2, sp, #64
    bl c_trim_utf8
    ldp x20, x21, [sp, #64]

    // issue_prefix / issue-prefix / prefix
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_issue_pfx
    mov x3, #12
    bl c_key_is
    cbnz x0, 1f
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_prefix
    mov x3, #6
    bl c_key_is
    cbz x0, 2f
    // prefix only wins if issue_prefix wasn't already recorded from DB
    ldr x9, [x19, #CC_FLAGS]
    tbnz x9, #CB_HAS_DB_PREFIX, 8f
1:  stp x22, x23, [x24, #CV_DB_PREFIX]
    ldr x9, [x19, #CC_FLAGS]
    orr x9, x9, #(1 << CB_HAS_DB_PREFIX)
    str x9, [x19, #CC_FLAGS]
    b 8f

2:  // default_priority
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_def_prio
    mov x3, #16
    bl c_key_is
    cbz x0, 3f
    mov x9, #0x80
    bl c_row_is_new
    cbz x0, 8f
    ldr x9, [x19, #CC_FLAGS]
    tbnz x9, #CB_HAS_CFG_PRIO, 8f
    stp x22, x23, [x24, #CV_CFG_PRIO]
    orr x9, x9, #(1 << CB_HAS_CFG_PRIO)
    str x9, [x19, #CC_FLAGS]
    b 8f

3:  // default_type
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_def_type
    mov x3, #12
    bl c_key_is
    cbz x0, 4f
    mov x9, #0x100
    bl c_row_is_new
    cbz x0, 8f
    ldr x9, [x19, #CC_FLAGS]
    tbnz x9, #CB_HAS_CFG_TYPE, 8f
    stp x22, x23, [x24, #CV_CFG_TYPE]
    orr x9, x9, #(1 << CB_HAS_CFG_TYPE)
    str x9, [x19, #CC_FLAGS]
    b 8f

4:  // min_hash_length
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_min_hash
    mov x3, #15
    bl c_key_is
    cbz x0, 5f
    mov x9, #0x10
    bl c_row_is_new
    cbz x0, 8f
    ldr x9, [x19, #CC_HASH_SEEN]
    tbnz x9, #0, 8f
    mov x0, x22
    mov x1, x23
    mov x2, #3
    bl c_parse_hash_len
    str w0, [x19, #CC_MIN_LEN]
    b 8f

5:  // max_hash_length
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_max_hash
    mov x3, #15
    bl c_key_is
    cbz x0, 6f
    mov x9, #0x20
    bl c_row_is_new
    cbz x0, 8f
    ldr x9, [x19, #CC_HASH_SEEN]
    tbnz x9, #1, 8f
    mov x0, x22
    mov x1, x23
    mov x2, #8
    bl c_parse_hash_len
    str w0, [x19, #CC_MAX_LEN]
    b 8f

6:  // max_collision_prob
    mov x0, x20
    mov x1, x21
    ADDR x2, c_ck_max_prob
    mov x3, #18
    bl c_key_is
    cbz x0, 8f
    mov x9, #0x40
    bl c_row_is_new
    cbz x0, 8f
    ldr x9, [x19, #CC_HASH_SEEN]
    tbnz x9, #2, 8f
    mov x0, x22
    mov x1, x23
    mov x2, x19
    bl c_take_prob

8:  mov x0, #0
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// c_load_creation_config(x0 = C_CTX *cc, x1 = const DB *db_or_0) -> 0 ok, >0 br error emitted, NOT_MINE.
.p2align 2
c_load_creation_config:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR tmp
    // [sp, #64..79] = STR bad_val
    // [sp, #80..87] = uint64_t parsed_prio
    mov x19, x0                     // cc
    mov x20, x1                     // db
    ldr x21, [x19, #CC_VALS]

    mov w9, #3
    str w9, [x19, #CC_MIN_LEN]
    mov w9, #8
    str w9, [x19, #CC_MAX_LEN]
    ADDR x9, c_c_def_prob
    ldr x9, [x9]
    str x9, [x19, #CC_PROB_P12]
    str xzr, [x19, #CC_HASH_SEEN]
    str xzr, [x19, #CC_CFG_ERR]
    mov x9, #2
    str x9, [x19, #CC_DEF_PRIO]
    ADDR x9, c_s_task
    mov x10, #4
    stp x9, x10, [x21, #CV_DEF_TYPE]

    // Check 4-layer config via setup_config_get first (higher precedence than DB config table)
    ADDR x0, c_ck_def_prio
    add x1, sp, #48
    bl SYM(setup_config_get)
    cbz x0, 1f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x21, #CV_CFG_PRIO]
    ldr x9, [x19, #CC_FLAGS]
    orr x9, x9, #(1 << CB_HAS_CFG_PRIO)
    str x9, [x19, #CC_FLAGS]

1:  ADDR x0, c_ck_def_type
    add x1, sp, #48
    bl SYM(setup_config_get)
    cbz x0, 2f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x21, #CV_CFG_TYPE]
    ldr x9, [x19, #CC_FLAGS]
    orr x9, x9, #(1 << CB_HAS_CFG_TYPE)
    str x9, [x19, #CC_FLAGS]

2:  // Hash length & collision probability settings from 4-layer config (precedence over DB config table)
    ADDR x0, c_ck_min_hash
    add x1, sp, #48
    bl SYM(setup_config_get)
    cbz x0, 21f
    ldr x9, [x19, #CC_HASH_SEEN]
    orr x9, x9, #1
    str x9, [x19, #CC_HASH_SEEN]
    ldp x0, x1, [sp, #48]
    mov x2, #3
    bl c_parse_hash_len
    str w0, [x19, #CC_MIN_LEN]
21: ADDR x0, c_ck_max_hash
    add x1, sp, #48
    bl SYM(setup_config_get)
    cbz x0, 22f
    ldr x9, [x19, #CC_HASH_SEEN]
    orr x9, x9, #2
    str x9, [x19, #CC_HASH_SEEN]
    ldp x0, x1, [sp, #48]
    mov x2, #8
    bl c_parse_hash_len
    str w0, [x19, #CC_MAX_LEN]
22: ADDR x0, c_ck_max_prob
    add x1, sp, #48
    bl SYM(setup_config_get)
    cbz x0, 23f
    ldr x9, [x19, #CC_HASH_SEEN]
    orr x9, x9, #4
    str x9, [x19, #CC_HASH_SEEN]
    ldp x0, x1, [sp, #48]
    mov x2, x19
    bl c_take_prob
23:

    // Walk DB config table if DB is open
    cbz x20, 3f
    ldr w1, [x20, #DB_ROOT_CONFIG]
    cbz w1, 3f
    mov x0, x20
    ADDR x2, c_db_cfg_cb
    mov x3, x19
    bl SYM(tree_walk)
    tbnz x0, #63, .clcc_nm
    ldr x9, [x19, #CC_CFG_ERR]
    cbnz x9, .clcc_nm

3:  // Validate default_priority if configured
    ldr x9, [x19, #CC_FLAGS]
    tbz x9, #CB_HAS_CFG_PRIO, 4f
    ldp x0, x1, [x21, #CV_CFG_PRIO]
    add x2, sp, #80
    add x3, sp, #64
    bl c_parse_priority
    cmn x0, #1
    b.eq .clcc_nm
    cbz x0, 35f
    ldp x0, x1, [sp, #64]
    bl SYM(error_invalid_priority)
    b .clcc_ret
35: // Record resolved default_priority for -f and (if CLI omitted -p) for single create/q
    ldr x9, [sp, #80]
    str x9, [x19, #CC_DEF_PRIO]
    ldr x9, [x19, #CC_FLAGS]
    tbnz x9, #CB_HAS_PRIO, 4f
    ldp x10, x11, [x21, #CV_CFG_PRIO]
    stp x10, x11, [x21, #CV_PRIO_RAW]
    orr x9, x9, #(1 << CB_HAS_PRIO)
    str x9, [x19, #CC_FLAGS]

4:  // default_type is taken as it stands, white space and nothing at all included
    ldr x9, [x19, #CC_FLAGS]
    tbz x9, #CB_HAS_CFG_TYPE, 8f
    ldp x0, x1, [x21, #CV_CFG_TYPE]
    bl SYM(k_utf8)
    cbz x0, .clcc_nm
    ldp x0, x1, [x21, #CV_CFG_TYPE]
    add x2, sp, #64
    bl SYM(policy_uni_lower)
    ldp x10, x11, [sp, #64]
    stp x10, x11, [x21, #CV_DEF_TYPE]
    ldr x9, [x19, #CC_FLAGS]
    tbnz x9, #CB_HAS_TYPE, 8f
    ldp x10, x11, [x21, #CV_CFG_TYPE]
    stp x10, x11, [x21, #CV_TYPE_RAW]
    orr x9, x9, #(1 << CB_HAS_TYPE)
    str x9, [x19, #CC_FLAGS]

8:  mov x0, #0
    b .clcc_ret
.clcc_nm:
    mov x0, #NOT_MINE
.clcc_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// SECTION 3: Dependency parsing, target resolution, and 500-hop cycle check
// ============================================================================

// c_parse_dep_spec(x0 = raw_p, x1 = raw_n, x2 = STR *kind_out, x3 = STR *target_out) -> 0.
.p2align 2
c_parse_dep_spec:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR trimmed / lhs
    // [sp, #80..95] = STR lhs_lower
    mov x19, x0                     // raw_p
    mov x20, x1                     // raw_n
    mov x21, x2                     // kind_out
    mov x22, x3                     // target_out

    add x2, sp, #64
    bl c_trim_utf8
    ldp x23, x24, [sp, #64]         // t.p, t.n

    // Exact "external:" prefix -> ("blocks", t)
    mov x0, x23
    mov x1, x24
    bl SYM(id_is_external)
    cbnz x0, .cpds_default

    // Find first ':' in raw_p[0..raw_n)
    mov x9, #0
1:  cmp x9, x20
    b.hs .cpds_default
    ldrb w10, [x19, x9]
    cmp w10, #':'
    b.eq 2f
    add x9, x9, #1
    b 1b

2:  // Trim before ':', without case
    mov x23, x9                     // colon_pos
    mov x0, x19
    mov x1, x23
    add x2, sp, #64
    bl c_trim_utf8
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl c_lower
    ldp x0, x1, [sp, #80]
    bl c_is_dep_kind
    cbz x0, .cpds_default_retrim

    // Valid kind! Map "blocked-by" -> "blocks"
    ldp x0, x1, [sp, #80]
    ADDR x2, c_s_blocked_by
    mov x3, #10
    bl c_str_eq
    cbz x0, 3f
    ldp x0, x1, [sp, #64]           // this one only without the case of ASCII letters
    bl SYM(k_ascii)
    ldr x9, [sp, #72]
    cmp x0, x9
    b.ne .cpds_default_retrim
    ADDR x9, c_s_blocks
    mov x10, #6
    stp x9, x10, [x21]
    b 4f
3:  ldp x9, x10, [sp, #80]
    stp x9, x10, [x21]
4:  // target = trim(raw[colon_pos+1..])
    add x0, x19, x23
    add x0, x0, #1
    sub x1, x20, x23
    sub x1, x1, #1
    mov x2, x22
    bl c_trim_utf8
    mov x0, #0
    b .cpds_ret

.cpds_default_retrim:
    mov x0, x19
    mov x1, x20
    add x2, sp, #64
    bl c_trim_utf8
    ldp x23, x24, [sp, #64]
.cpds_default:
    ADDR x9, c_s_blocks
    mov x10, #6
    stp x9, x10, [x21]
    stp x23, x24, [x22]
    mov x0, #0
.cpds_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// c_title_hits(x0 = const SET *, x1 = p, x2 = n, x3 = STR *trimmed) -> x0 = how many issues have exactly this title, white space around
// it taken off, x1 = u64 *: their places by created_at and id. NOT_MINE when a title can't be read. Deleted ones count, too, as in `br`.
.p2align 2
c_title_hits:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = STR title of an issue
    // [sp, #96..111] = its place and created_at while the hits are put in order
    mov x19, x0
    mov x20, x3                     // trimmed
    mov x0, x1
    mov x1, x2
    mov x2, x20
    bl c_trim_utf8
    ldp x21, x22, [x19, #S_ISSUES]  // issues, count
    mov x23, #0                     // hits
    mov x24, #0                     // how many
    mov x25, #0                     // room
    mov x26, #0                     // i
1:  cmp x26, x22
    b.hs 5f
    mov x9, #ISSUE_SIZE
    madd x0, x26, x9, x21
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [x20]
    bl c_str_eq
    cbz x0, 4f
    cmp x24, x25
    b.lo 3f
    lsl x25, x25, #1
    cmp x25, #8
    mov x9, #8
    csel x25, x9, x25, lo
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x9, #0
2:  cmp x9, x24
    b.hs 25f
    ldr x10, [x23, x9, lsl #3]
    str x10, [x0, x9, lsl #3]
    add x9, x9, #1
    b 2b
25: mov x23, x0
3:  str x26, [x23, x24, lsl #3]
    add x24, x24, #1
4:  add x26, x26, #1
    b 1b

5:  // By created_at, then id
    mov x25, #1
6:  cmp x25, x24
    b.hs 7f
    mov x26, x25
61: cbz x26, 65f
    sub x9, x26, #1
    ldr x10, [x23, x9, lsl #3]
    ldr x11, [x23, x26, lsl #3]
    mov x12, #ISSUE_SIZE
    madd x0, x10, x12, x21
    madd x1, x11, x12, x21
    ISSUE_ORDER x10, x0, I_CREATED_SEC, I_CREATED_ORDER, x12
    ISSUE_ORDER x11, x1, I_CREATED_SEC, I_CREATED_ORDER, x12
    cmp x10, x11
    b.lt 65f
    b.gt 63f
    ldr w10, [x0, #I_CREATED_NS]
    ldr w11, [x1, #I_CREATED_NS]
    cmp w10, w11
    b.lo 65f
    b.hi 63f
    add x0, x0, #I_ID
    add x1, x1, #I_ID
    bl SYM(k_compare)
    cmp x0, #0
    b.le 65f
63: sub x9, x26, #1
    ldr x10, [x23, x9, lsl #3]
    ldr x11, [x23, x26, lsl #3]
    str x11, [x23, x9, lsl #3]
    str x10, [x23, x26, lsl #3]
    sub x26, x26, #1
    b 61b
65: add x25, x25, #1
    b 6b
7:  mov x0, x24
    mov x1, x23
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// c_resolve_title(x0 = const SET *, x1 = p, x2 = n, x3 = ID_RES *, x4 = the status of id_resolve_target, not 0) -> 0 when exactly one issue
// has this title (res filled), 4 when several have (IDR_ID the title, IDR_MATCHES their ids), else x4, NOT_MINE when unsure.
// `br` asks for a title after each error of an id, also after an ambiguous one.
.p2align 2
c_resolve_title:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR trimmed
    mov x19, x0
    mov x20, x3                     // res
    mov x21, x4
    add x3, sp, #64
    bl c_title_hits
    tbnz x0, #63, 9f
    cbz x0, 8f
    mov x22, x0
    mov x23, x1
    cmp x22, #1
    b.ne 2f
    ldr x9, [x23]
    ldr x10, [x19, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x10, x9, x11, x10
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x20, #IDR_ID]
    str x9, [x20, #IDR_INDEX]
    str xzr, [x20, #IDR_FLAGS]
    mov x0, #0
    b 9f
2:  lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [x20, #IDR_MATCHES]
    str x22, [x20, #IDR_NMATCHES]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x20, #IDR_ID]
    mov x9, #0
3:  cmp x9, x22
    b.hs 4f
    ldr x10, [x23, x9, lsl #3]
    ldr x11, [x19, #S_ISSUES]
    mov x12, #ISSUE_SIZE
    madd x10, x10, x12, x11
    ldp x11, x12, [x10, #I_ID]
    add x10, x0, x9, lsl #4
    stp x11, x12, [x10]
    add x9, x9, #1
    b 3b
4:  mov x0, #4
    b 9f
8:  mov x0, x21
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_resolve_dep_target(x0 = const SET *set, x1 = const STR *pfx, x2 = target_raw_p, x3 = target_raw_n, x4 = ID_RES *res)
// An id, or else the exact title of one issue (S89.3). Several with the title:
// VALIDATION_FAILED("deps", "dependency title '<T>' matches multiple issues: <ids sorted by created_at, id>").
// Returns 0 on success (res filled), >0 br error status emitted, or NOT_MINE.
.p2align 2
c_resolve_dep_target:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR msg
    mov x19, x0                     // set
    mov x21, x2                     // raw_p
    mov x22, x3                     // raw_n
    mov x23, x4                     // res
    bl SYM(id_resolve_target)
    cmn x0, #1
    b.eq 9f
    cbz x0, 9f
    mov x4, x0
    mov x0, x19
    mov x1, x21
    mov x2, x22
    mov x3, x23
    bl c_resolve_title
    cmn x0, #1
    b.eq 9f
    cbz x0, 9f
    cmp x0, #4
    b.eq 1f
    mov x1, x23
    bl SYM(id_emit_error)
    b 9f
1:  // "dependency title '<T>' matches multiple issues: <id0>, <id1>, ..."
    ldr x9, [x23, #IDR_NMATCHES]
    lsl x9, x9, #1
    add x9, x9, #3
    lsl x0, x9, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // parts
    ADDR x9, c_e_dep_multi1
    mov x10, #c_e_dep_multi1_len
    stp x9, x10, [x21]
    ldp x9, x10, [x23, #IDR_ID]
    stp x9, x10, [x21, #16]
    ADDR x9, c_e_dep_multi2
    mov x10, #c_e_dep_multi2_len
    stp x9, x10, [x21, #32]
    mov x1, #3                      // nparts
    mov x9, #0
    ldr x12, [x23, #IDR_MATCHES]
2:  ldr x10, [x23, #IDR_NMATCHES]
    cmp x9, x10
    b.hs 4f
    cbz x9, 3f
    ADDR x10, c_t_commasp
    mov x11, #2
    add x13, x21, x1, lsl #4
    stp x10, x11, [x13]
    add x1, x1, #1
3:  add x13, x12, x9, lsl #4
    ldp x10, x11, [x13]
    add x13, x21, x1, lsl #4
    stp x10, x11, [x13]
    add x1, x1, #1
    add x9, x9, #1
    b 2b
4:  mov x0, x21
    add x2, sp, #64
    bl c_cat
    ADDR x0, c_f_deps
    ldp x1, x2, [sp, #64]
    bl SYM(error_validation)
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_is_reached(x0 = const SET *set, x1 = start_idx, x2 = goal_idx, x3 = max_hops) -> 1 if reachable within max_hops, else 0.
// Graph arcs (S4.10.1 / Cycles.antt):
//   - blocking dep (u -> v): arc u -> v
//   - parent-child dep (u -> v, u is child of v): arc v -> u (parent waits for child)
// Implemented via level-synchronous BFS up to max_hops (499 for single create, 500 for import).
.p2align 2
c_is_reached:
    cmp x1, x2
    b.ne 1f
    mov x0, #1
    ret
1:  stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = goal_idx
    // [sp, #104] = max_hops
    // [sp, #112] = kind (1 or 2)
    mov x19, x0                     // set
    mov x20, x1                     // start_idx
    str x2, [sp, #96]
    str x3, [sp, #104]

    ldr x21, [x19, #S_COUNT]
    cbz x21, .circ_no
    cmp x20, x21
    b.hs .circ_no
    cmp x2, x21
    b.hs .circ_no

    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x22, x0                     // vis
    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x23, x0                     // next_vis

    mov w9, #1
    strb w9, [x22, x20]

    ldr x24, [sp, #104]
    cmp x21, x24
    csel x24, x21, x24, lo
    mov x25, #0                     // hop

.circ_hop:
    cmp x25, x24
    b.hs .circ_no
    mov x0, x23
    mov x1, x22
    mov x2, x21
    bl c_memcpy

    mov x26, #0                     // changed
    mov x27, #0                     // u = 0..N-1
.circ_u:
    cmp x27, x21
    b.hs .circ_hop_end
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x28, x27, x10, x9          // &issues[u]
    mov x20, #0                     // di = 0..ndeps-1
.circ_d:
    ldr w9, [x28, #I_NDEPS]
    cmp x20, x9
    b.hs .circ_u_next
    ldr x10, [x28, #I_DEPS]
    add x11, x10, x20, lsl #7       // &deps[di]
    ldp x0, x1, [x11, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, .circ_d_next
    str x0, [sp, #112]              // kind: 1=blocking (u->v), 2=parent-child (v->u)
    cmp x0, #1
    b.ne .circ_chk_pc
    // Blocking arc u -> v: only useful if vis[u] == 1
    ldrb w9, [x22, x27]
    cbz w9, .circ_d_next
    b .circ_find_v
.circ_chk_pc:
    // Parent-child arc v -> u: only useful if next_vis[u] == 0
    ldrb w9, [x23, x27]
    cbnz w9, .circ_d_next
.circ_find_v:
    ldr x10, [x28, #I_DEPS]
    add x11, x10, x20, lsl #7
    mov x0, x19
    ldp x1, x2, [x11, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .circ_d_next      // x0 = v
    ldr x9, [sp, #112]
    cmp x9, #1
    b.ne .circ_apply_pc
    // Blocking: mark v
    ldrb w10, [x23, x0]
    cbnz w10, .circ_d_next
    mov w10, #1
    strb w10, [x23, x0]
    mov x26, #1
    ldr x11, [sp, #96]
    cmp x0, x11
    b.eq .circ_yes
    b .circ_d_next
.circ_apply_pc:
    // Parent-child: if vis[v] == 1, mark u
    ldrb w10, [x22, x0]
    cbz w10, .circ_d_next
    mov w10, #1
    strb w10, [x23, x27]
    mov x26, #1
    ldr x11, [sp, #96]
    cmp x27, x11
    b.eq .circ_yes
.circ_d_next:
    add x20, x20, #1
    b .circ_d
.circ_u_next:
    add x27, x27, #1
    b .circ_u
.circ_hop_end:
    cbz x26, .circ_no
    mov x9, x22
    mov x22, x23
    mov x23, x9
    add x25, x25, #1
    b .circ_hop
.circ_no:
    mov x0, #0
    b .circ_ret
.circ_yes:
    mov x0, #1
.circ_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ============================================================================
// SECTION 4: JSON & Text output formatters (real create, dry-run, q)
// ============================================================================

// c_out_date_q(x0 = const DATE *d): emits '"' + out_date(d) + '"'.
.p2align 2
c_out_date_q:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x0, c_j_quote
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_date)
    ADDR x0, c_j_quote
    mov x1, #1
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_emit_str_opt(x0 = key_p, x1 = key_n, x2 = val_p, x3 = val_n, x4 = emit_if_empty_ptr_nonnull)
// Emits key + quoted(val) if val_n > 0 or (emit_if_empty_ptr_nonnull && val_p != 0).
.p2align 2
c_emit_str_opt:
    cbz x2, 9f
    cbnz x3, 1f
    cbz x4, 9f
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    mov x20, x3
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
9:  ret

// c_sort_strs(x0 = STR *arr, x1 = count): insertion sort STRs by k_compare (lexicographic bytes).
.p2align 2
c_sort_strs:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, #1
1:  cmp x21, x20
    b.hs 8f
    mov x22, x21
2:  cbz x22, 3f
    sub x23, x22, #1
    add x0, x19, x23, lsl #4
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.le 3f
    add x9, x19, x23, lsl #4
    add x10, x19, x22, lsl #4
    ldp x11, x12, [x9]
    ldp x13, x14, [x10]
    stp x13, x14, [x9]
    stp x11, x12, [x10]
    sub x22, x22, #1
    b 2b
3:  add x21, x21, #1
    b 1b
8:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
9:  ret

// c_cmp_cdep(x0 = const C_DEP *a, x1 = const C_DEP *b) -> <0, 0, >0 by (target, type).
.p2align 2
c_cmp_cdep:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #CD_TARGET
    add x1, x20, #CD_TARGET
    bl SYM(k_compare)
    cbnz x0, 9f
    add x0, x19, #CD_KIND
    add x1, x20, #CD_KIND
    bl SYM(k_compare)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_sort_cdeps(x0 = C_DEP *arr, x1 = count): insertion sort C_DEP by (target, kind).
.p2align 2
c_sort_cdeps:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, #1
1:  cmp x21, x20
    b.hs 8f
    mov x22, x21
2:  cbz x22, 3f
    sub x23, x22, #1
    mov x9, #CD_SIZE
    madd x0, x23, x9, x19
    madd x1, x22, x9, x19
    bl c_cmp_cdep
    cmp x0, #0
    b.le 3f
    mov x9, #CD_SIZE
    madd x10, x23, x9, x19
    madd x11, x22, x9, x19
    // Swap 48 bytes (3 pairs)
    ldp x12, x13, [x10]
    ldp x14, x15, [x11]
    stp x14, x15, [x10]
    stp x12, x13, [x11]
    ldp x12, x13, [x10, #16]
    ldp x14, x15, [x11, #16]
    stp x14, x15, [x10, #16]
    stp x12, x13, [x11, #16]
    ldp x12, x13, [x10, #32]
    ldp x14, x15, [x11, #32]
    stp x14, x15, [x10, #32]
    stp x12, x13, [x11, #32]
    sub x22, x22, #1
    b 2b
3:  add x21, x21, #1
    b 1b
8:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
9:  ret

// c_emit_single_json(x0 = C_CTX *cc, x1 = is_dry):
// Emits exact `br create --json` (is_dry==0: shown_line_of) or `br create --dry-run --json` (is_dry==1: dry_json_issue) + '\n'.
.p2align 2
c_emit_single_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cc
    mov x20, x1                     // is_dry
    ldr x21, [x19, #CC_VALS]        // vals
    ldr x22, [x19, #CC_FLAGS]       // flags

    // id, title
    ADDR x0, c_j_id
    mov x1, #c_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_OUT_ID]
    bl SYM(out_quoted)

    ADDR x0, c_j_title
    mov x1, #c_j_title_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_TITLE]
    bl SYM(out_quoted)

    // description, design (none on single create), acceptance_criteria, prerequisites
    // For dry-run: emit empty string if explicitly given (x4 = is_dry); for real create: emit only if non-empty (x4 = 0).
    ADDR x0, c_j_desc
    mov x1, #c_j_desc_len
    ldp x2, x3, [x21, #CV_DESC]
    mov x4, x20
    bl c_emit_str_opt

    ADDR x0, c_j_ac
    mov x1, #c_j_ac_len
    ldp x2, x3, [x21, #CV_AC]
    mov x4, x20
    bl c_emit_str_opt

    ADDR x0, c_j_prereq
    mov x1, #c_j_prereq_len
    ldp x2, x3, [x21, #CV_PREREQ]
    mov x4, x20
    bl c_emit_str_opt

    // status, priority, issue_type
    ADDR x0, c_j_status
    mov x1, #c_j_status_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    bl SYM(out_quoted)

    ADDR x0, c_j_prio
    mov x1, #c_j_prio_len
    bl SYM(out_bytes)
    ldr x0, [x19, #CC_PRIO]
    bl SYM(out_u64)

    ADDR x0, c_j_type
    mov x1, #c_j_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_TYPE_NORM]
    bl SYM(out_quoted)

    // assignee, owner
    ADDR x0, c_j_asgn
    mov x1, #c_j_asgn_len
    ldp x2, x3, [x21, #CV_ASSIGNEE]
    mov x4, x20
    bl c_emit_str_opt

    ADDR x0, c_j_owner
    mov x1, #c_j_owner_len
    ldp x2, x3, [x21, #CV_OWNER]
    mov x4, x20
    bl c_emit_str_opt

    // estimated_minutes
    tbz x22, #CB_HAS_EST, 1f
    ADDR x0, c_j_mins
    mov x1, #c_j_mins_len
    bl SYM(out_bytes)
    ldr x0, [x19, #CC_EST]
    bl SYM(out_i64)

1:  // created_at, created_by, updated_at
    ADDR x0, c_j_cat
    mov x1, #c_j_cat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

    ADDR x0, c_j_cby
    mov x1, #c_j_cby_len
    ldp x2, x3, [x19, #CC_ACTOR]
    mov x4, x20
    bl c_emit_str_opt

    ADDR x0, c_j_uat
    mov x1, #c_j_uat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

    // closed_at (only if status == "closed")
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_closed
    mov x3, #6
    bl c_str_eq
    cbz x0, 2f
    ADDR x0, c_j_clsat
    mov x1, #c_j_clsat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

2:  // due_at, defer_until
    ldp x2, x3, [x21, #CV_DUE_STR]
    cbz x3, 21f
    ADDR x0, c_j_due
    mov x1, #c_j_due_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_DUE_STR]
    bl SYM(out_quoted)
21: ldp x2, x3, [x21, #CV_DEFER_STR]
    cbz x3, 22f
    ADDR x0, c_j_defer
    mov x1, #c_j_defer_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_DEFER_STR]
    bl SYM(out_quoted)

22: // external_ref (for dry-run AND real create: text_if_there emits "" if explicitly given!)
    ADDR x0, c_j_extref
    mov x1, #c_j_extref_len
    ldp x2, x3, [x21, #CV_EXT_REF]
    mov x4, #1
    bl c_emit_str_opt

    // source_repo, source_repo_path, agent_context
    ADDR x0, c_j_repo
    mov x1, #c_j_repo_len
    ldp x2, x3, [x21, #CV_REPO_NAME]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_repopath
    mov x1, #c_j_repopath_len
    ldp x2, x3, [x21, #CV_REPO_PATH]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_actx
    mov x1, #c_j_actx_len
    ldp x2, x3, [x21, #CV_ACTX_CANON]
    mov x4, #0
    bl c_emit_str_opt

    // deleted_at, deleted_by (only if status == "tombstone")
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 3f
    ADDR x0, c_j_delat
    mov x1, #c_j_delat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q
    ADDR x0, c_j_delby
    mov x1, #c_j_delby_len
    ldp x2, x3, [x19, #CC_ACTOR]
    mov x4, #0
    bl c_emit_str_opt

3:  // compaction_level, (original_size if !is_dry), (ephemeral if CB_IS_EPHEMERAL)
    ADDR x0, c_j_comp
    mov x1, #c_j_comp_len
    bl SYM(out_bytes)
    cbnz x20, 31f
    ADDR x0, c_j_osize
    mov x1, #c_j_osize_len
    bl SYM(out_bytes)
31: tbz x22, #CB_IS_EPHEMERAL, 4f
    ADDR x0, c_j_eph
    mov x1, #c_j_eph_len
    bl SYM(out_bytes)

4:  // labels: sorted for real create; CLI deduped order for dry-run!
    ldr x23, [x19, #CC_NVALID_LBL]
    cbz x23, 5f
    ldr x24, [x19, #CC_VALID_LABELS]
    cbnz x20, 41f                   // dry-run keeps CLI order
    // Copy & sort for real create
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x24
    lsl x2, x23, #4
    bl c_memcpy
    mov x0, x25
    mov x1, x23
    bl c_sort_strs
    mov x24, x25
41: ADDR x0, c_j_labels
    mov x1, #c_j_labels_len
    bl SYM(out_bytes)
    mov x25, #0
42: cmp x25, x23
    b.hs 43f
    cbz x25, 425f
    ADDR x0, c_j_comma
    mov x1, #1
    bl SYM(out_bytes)
425:
    add x9, x24, x25, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x25, x25, #1
    b 42b
43: ADDR x0, c_j_rbrack
    mov x1, #1
    bl SYM(out_bytes)

5:  // dependencies: sorted by (target, type) with metadata+thread_id for real create;
    // CLI order without metadata/thread_id for dry-run!
    ldr x23, [x19, #CC_NRES_DEPS]
    cbz x23, 6f
    ldr x24, [x19, #CC_RES_DEPS]
    cbnz x20, 51f
    mov x9, #CD_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x24
    mov x9, #CD_SIZE
    mul x2, x23, x9
    bl c_memcpy
    mov x0, x25
    mov x1, x23
    bl c_sort_cdeps
    mov x24, x25
51: ADDR x0, c_j_deps
    mov x1, #c_j_deps_len
    bl SYM(out_bytes)
    mov x25, #0
52: cmp x25, x23
    b.hs 54f
    cbz x25, 525f
    ADDR x0, c_j_comma
    mov x1, #1
    bl SYM(out_bytes)
525:
    mov x9, #CD_SIZE
    madd x26, x25, x9, x24          // &deps[i]
    ADDR x0, c_j_dep_iid
    mov x1, #c_j_dep_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #CV_OUT_ID]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_tgt
    mov x1, #c_j_dep_tgt_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #CD_TARGET]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_type
    mov x1, #c_j_dep_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #CD_KIND]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_cat
    mov x1, #c_j_dep_cat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q
    ADDR x0, c_j_dep_cby
    mov x1, #c_j_dep_cby_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_ACTOR]
    bl SYM(out_quoted)
    cbnz x20, 53f
    ADDR x0, c_j_dep_meta
    mov x1, #c_j_dep_meta_len
    bl SYM(out_bytes)
    b 535f
53: ADDR x0, c_j_rbrace
    mov x1, #1
    bl SYM(out_bytes)
535:
    add x25, x25, #1
    b 52b
54: ADDR x0, c_j_rbrack
    mov x1, #1
    bl SYM(out_bytes)

6:  ADDR x0, c_j_rbrace_nl
    mov x1, #c_j_rbrace_nl_len
    bl SYM(out_bytes)

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_emit_dry_human(x0 = C_CTX *cc): exact dry_human_single format.
.p2align 2
c_emit_dry_human:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldr x20, [x19, #CC_VALS]

    ldr x9, [x19, #CC_FLAGS]
    tbz x9, #CB_IS_RICH, 100f
    bl SYM(out_info)
100:
    ADDR x0, c_t_dry_hdr
    mov x1, #c_t_dry_hdr_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_OUT_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    ADDR x0, c_t_dry_title
    mov x1, #c_t_dry_title_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    ADDR x0, c_t_dry_type
    mov x1, #c_t_dry_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_TYPE_NORM]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    ADDR x0, c_t_dry_prio
    mov x1, #c_t_dry_prio_len
    bl SYM(out_bytes)
    ldr x0, [x19, #CC_PRIO]
    bl SYM(out_u64)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    // Labels: raw comma-split labels (as Create.antt dry_human_single)
    ldr x21, [x19, #CC_NRAW_LABELS]
    cbz x21, 2f
    ldr x22, [x19, #CC_RAW_LABELS]
    ADDR x0, c_t_dry_lbls
    mov x1, #c_t_dry_lbls_len
    bl SYM(out_bytes)
    mov x23, #0
1:  cmp x23, x21
    b.hs 15f
    cbz x23, 12f
    ADDR x0, c_t_commasp
    mov x1, #2
    bl SYM(out_bytes)
12: add x9, x22, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    add x23, x23, #1
    b 1b
15: ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

2:  // Parent: raw parent arg
    ldr x9, [x19, #CC_FLAGS]
    tbz x9, #CB_HAS_PARENT, 3f
    ADDR x0, c_t_dry_par
    mov x1, #c_t_dry_par_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_PARENT_RAW]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

3:  // Dependencies: raw comma-split deps
    ldr x21, [x19, #CC_NRAW_DEPS]
    cbz x21, 9f
    ldr x22, [x19, #CC_RAW_DEPS]
    ADDR x0, c_t_dry_deps
    mov x1, #c_t_dry_deps_len
    bl SYM(out_bytes)
    mov x23, #0
4:  cmp x23, x21
    b.hs 45f
    cbz x23, 42f
    ADDR x0, c_t_commasp
    mov x1, #2
    bl SYM(out_bytes)
42: add x9, x22, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    add x23, x23, #1
    b 4b
45: ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)

9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 5: Single-issue create & q write_run callback
// ============================================================================

// c_own_file(x0 = SETUP *, x1 = CC_CTX *): what is wrong with the file of `create --file` (setup_words)
.p2align 2
c_own_file:
    mov x0, #0
    b c_import_cb

// c_own_title(x0 = SETUP *, x1 = CC_CTX *): `q` without a title (setup_words)
.p2align 2
c_own_title:
    ldr x9, [x1, #CC_FLAGS]
    mov x0, #0
    tbnz x9, #CB_HAS_TITLE, 1f
    ADDR x0, c_f_title
    ADDR x1, c_e_empty
    mov x2, #c_e_empty_len
    b SYM(error_validation)
1:  ret

// c_q_cb(x0 = WRITE_CTX *, x1 = CC_CTX *): c_single_cb, and with WRF_ARGS the title alone
.p2align 2
c_q_cb:
    cbz x0, c_own_title
    b c_single_cb

// c_open_setup(x0 = SETUP *su) -> 0 or NOT_MINE.
// Calls setup_open first so all standard setup/config/policy faults remain emitted via CTX_FAULT;
// falls back to setup_open_base only when policy_setup_compat refused a valid non-empty policy.yaml.
.p2align 2
c_open_setup:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_open)
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    mov x0, x19
    bl SYM(setup_open_base)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_master_exempt_cb(x0 = const DB_ROW *row, x1 = uint32_t *root_out) -> 1 when table 'capacity_exemptions' found.
.p2align 2
c_master_exempt_cb:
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
    ADDR x2, c_s_table
    mov x3, #5
    bl c_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, c_s_cap_exempts
    mov x3, #19
    bl c_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// c_check_single_capacity(x0 = WRITE_CTX *wc, x1 = C_CTX *cc, x2 = const POLICY *pol) -> 0 ok, >0 emitted err, or NOT_MINE.
.p2align 2
c_check_single_capacity:
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..135]  = POLICY_CAP_INFO (88B)
    // [sp, #144..239] = POLICY_CAP_MOVE (96B)
    // [sp, #240..351] = POLICY_CAP_CTX (112B)
    // [sp, #352..367] = { warns, nwarns }
    // [sp, #368..431] = STR attr4[4] (64B)
    // [sp, #432..463] = { occ, nocc, ex, nex } (32B)
    mov x19, x0                     // wc
    mov x20, x1                     // cc
    mov x21, x2                     // pol
    ldr x22, [x20, #CC_VALS]        // vals

    // Resolve acting attribution (create: flags=3; q: flags=0) and read DB capacity tables
    add x0, x20, #CC_LINE
    ldr x9, [x20, #CC_FLAGS]
    mov x1, #3
    tbz x9, #CB_IS_Q, 10f
    mov x1, #0
10: add x2, sp, #368
    bl SYM(change_resolve_attr)
    mov x0, #0
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 11f
    ldr x0, [x19, #WC_CH_DB]
11: add x1, sp, #432
    add x2, sp, #440
    add x3, sp, #448
    add x4, sp, #456
    bl SYM(change_read_cap_state)
    cbnz x0, 95f

1:  // Zero & fill POLICY_CAP_MOVE (96B) and POLICY_CAP_CTX (112B)
    add x9, sp, #144
    mov x10, #0
2:  add x11, x9, x10
    stp xzr, xzr, [x11]
    add x10, x10, #16
    cmp x10, #208
    b.lo 2b

    ldp x9, x10, [x22, #CV_OUT_ID]
    stp x9, x10, [sp, #(144 + PCM_ID)]
    ldp x9, x10, [x22, #CV_STATUS_NORM]
    stp x9, x10, [sp, #(144 + PCM_TO)]
    ldp x9, x10, [x22, #CV_TYPE_NORM]
    stp x9, x10, [sp, #(144 + PCM_TYPE)]
    ldp x9, x10, [x22, #CV_ASSIGNEE]
    stp x9, x10, [sp, #(144 + PCM_PRO_ASGN)]

    ldr x9, [x19, #WC_SET]
    str x9, [sp, #(240 + PCC_SET)]
    add x9, sp, #144
    str x9, [sp, #(240 + PCC_MOVES)]
    mov x9, #1
    str x9, [sp, #(240 + PCC_NMOVES)]
    ldp x9, x10, [sp, #432]         // occ, nocc
    stp x9, x10, [sp, #(240 + PCC_OCC)]
    ldp x9, x10, [sp, #448]         // ex, nex
    stp x9, x10, [sp, #(240 + PCC_EXEMPTS)]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [sp, #(240 + PCC_ACTOR)]
    ldp x9, x10, [sp, #384]         // attr4[1] = harness
    stp x9, x10, [sp, #(240 + PCC_HARNESS)]
    ldp x9, x10, [sp, #416]         // attr4[3] = session
    stp x9, x10, [sp, #(240 + PCC_SESSION)]
    ldr x9, [x20, #CC_NOW]
    str x9, [sp, #(240 + PCC_NOW_SEC)]

    stp xzr, xzr, [sp, #352]
    mov x0, x21
    add x1, sp, #240
    add x2, sp, #352
    add x3, sp, #360
    bl SYM(policy_check_capacity)
    cbnz x0, 99f
    ldr x9, [x20, #CC_FLAGS]
    tbnz x9, #CB_IS_Q, 80f          // br never asks for them there
    ldp x10, x11, [sp, #352]
    stp x10, x11, [x20, #CC_WARNS]
    cbz x11, 80f
    tst x9, #((1 << CB_IS_JSON) | (1 << CB_IS_QUIET))
    b.ne 80f
    bl SYM(rich_mode)               // asked again for the answer, when it's too late to refuse
    tbnz x0, #63, 95f
    cbz x0, 80f
    bl SYM(rich_width)
    tbnz x0, #63, 95f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret

// c_say_limits(x0 = const C_CTX *cc): the soft limits that were reached, behind the lines of the answer
.p2align 2
c_say_limits:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #CC_NWARNS]
    cbz x9, 1f
    ldr x9, [x19, #CC_FLAGS]
    tst x9, #((1 << CB_IS_JSON) | (1 << CB_IS_QUIET))
    b.ne 1f
    bl SYM(rich_mode)
    mov x2, x0
    ldp x0, x1, [x19, #CC_WARNS]
    bl SYM(capacity_say)
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_single_cb(x0 = WRITE_CTX *wc, x1 = void *more [C_CTX *cc]):
// Validates config, inputs, parent, labels, deps, external_ref, cycles; generates ID;
// populates ISSUE + calls change_issue (unless dry-run).
// Returns 0 on success, >0 br error status already emitted, or NOT_MINE.
.p2align 2
c_single_cb:
    sub sp, sp, #528
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #464..527] = STR attr4[4] (64B)
    // [sp, #96..111]  = STR tmp1
    // [sp, #112..127] = STR tmp2
    // [sp, #128..143] = STR pfx (effective prefix)
    // [sp, #144..191] = ID_RES (48B)
    // [sp, #192..303] = ID_SPEC (112B)
    // [sp, #304..319] = STR val_parts scratch / pfx_for_resolve
    // [sp, #320..447] = space for misc (saved_set, ve_arr, ve_cnt, etc.)
    //   [sp, #320] = SET *set
    //   [sp, #328] = VE *errs (up to 16 * 24 = 384B in arena)
    //   [sp, #336] = ve_cnt
    //   [sp, #344] = is_q
    //   [sp, #352] = is_dry
    //   [sp, #360] = STR bad_val
    //   [sp, #376] = uint64_t parsed_prio
    //   [sp, #384] = parent_idx (int64_t, -1 if none)
    mov x19, x0                     // wc
    mov x20, x1                     // cc
    ldr x21, [x20, #CC_VALS]        // vals
    ldr x22, [x20, #CC_FLAGS]       // flags

    ldr x9, [x19, #WC_SET]
    str x9, [sp, #320]
    ubfx x9, x22, #CB_IS_Q, #1
    str x9, [sp, #344]
    ubfx x9, x22, #CB_IS_DRY, #1
    str x9, [sp, #352]
    mov x9, #-1
    str x9, [sp, #384]
    str x9, [x20, #CC_PARENT_IDX]

    // Copy clock and actor into CC
    ldp x9, x10, [x19, #WC_CH_NOW]
    stp x9, x10, [x20, #CC_NOW]
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x20, #CC_ACTOR]

    // Format CC_NOW -> CV_NOW_STR
    add x0, x20, #CC_NOW
    add x1, x21, #CV_NOW_STR
    bl SYM(write_date_str)

    // 0. Load & validate policy.yaml (emits GH #515 unknown-key warning once)
    str xzr, [x20, #CC_POLICY]
    add x0, x20, #CC_SETUP
    add x1, x20, #CC_POLICY
    bl SYM(policy_load)
    cbnz x0, .csc_ret

    // 0. `br q` validates non-empty title right after startup lock/storage open, before config/estimate!
    tbz x22, #CB_IS_Q, 0f
    tbnz x22, #CB_HAS_TITLE, 0f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ADDR x0, c_f_title
    ADDR x1, c_e_empty
    mov x2, #c_e_empty_len
    bl SYM(error_validation)
    b .csc_ret

0:  // 1. Load creation config (4-layer + DB config table)
    mov x0, x20
    ldr x1, [x19, #WC_CH_DB]
    bl c_load_creation_config
    cbnz x0, .csc_ret
    ldr x22, [x20, #CC_FLAGS]       // refresh flags (defaults may have been set)

    // 3. Read --description-file if provided (single create)
    tbz x22, #CB_HAS_DESC_FILE, 2f
    ldr x0, [x21, #CV_DESC_FILE]
    add x1, x21, #CV_DESC
    add x2, sp, #96
    bl c_read_desc_file
    cmn x0, #1
    b.eq .csc_nm
    cbz x0, 2f
    ADDR x0, c_f_desc_file
    ldp x1, x2, [sp, #96]
    bl SYM(error_validation)
    b .csc_ret

2:  // 4. Parse --agent-context if provided (single create)
    tbz x22, #CB_HAS_ACTX, 3f
    mov x0, x20
    bl c_parse_agent_ctx
    cmn x0, #1
    b.eq .csc_nm
    ldr x9, [x20, #CC_ACTX_HAS_ERR]
    cbz x9, 3f
    ldp x0, x1, [x21, #CV_ACTX_ERR]
    bl SYM(error_config)
    b .csc_ret

3:  // 5. Title non-empty check (before priority/dates/parent in br!)
    tbz x22, #CB_HAS_TITLE, 31f
    ldr x9, [x21, #(CV_TITLE + 8)]
    cbnz x9, 4f
31: ADDR x0, c_f_title
    ADDR x1, c_e_empty
    mov x2, #c_e_empty_len
    bl SYM(error_validation)
    b .csc_ret

4:  // 6. Priority parsing (default 2)
    mov x9, #2
    str x9, [x20, #CC_PRIO]
    tbz x22, #CB_HAS_PRIO, 5f
    ldp x0, x1, [x21, #CV_PRIO_RAW]
    add x2, sp, #376
    add x3, sp, #360
    bl c_parse_priority
    cmn x0, #1
    b.eq .csc_nm
    cbz x0, 45f
    ldp x0, x1, [sp, #360]
    bl SYM(error_invalid_priority)
    b .csc_ret
45: ldr x9, [sp, #376]
    str x9, [x20, #CC_PRIO]

5:  // 7. Flexible dates: --due, then --defer (blank = unset)
    tbz x22, #CB_HAS_DUE, 52f
    ldp x0, x1, [x21, #CV_DUE_RAW]
    bl SYM(write_is_blank)
    cbnz x0, 52f
    ldp x0, x1, [x21, #CV_DUE_RAW]
    add x2, x20, #CC_NOW
    mov x3, #0                      // auto-load local TZ
    add x4, x20, #CC_DUE_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 51f
    ADDR x1, c_f_date
    add x2, x20, #CC_DUE_DATE
    bl SYM(date_emit_error)
    b .csc_ret
51: add x0, x20, #CC_DUE_DATE
    add x1, x21, #CV_DUE_STR
    bl SYM(write_date_str)

52: tbz x22, #CB_HAS_DEFER, 6f
    ldp x0, x1, [x21, #CV_DEFER_RAW]
    bl SYM(write_is_blank)
    cbnz x0, 6f
    ldp x0, x1, [x21, #CV_DEFER_RAW]
    add x2, x20, #CC_NOW
    mov x3, #0
    add x4, x20, #CC_DEFER_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 53f
    ADDR x1, c_f_date
    add x2, x20, #CC_DEFER_DATE
    bl SYM(date_emit_error)
    b .csc_ret
53: add x0, x20, #CC_DEFER_DATE
    add x1, x21, #CV_DEFER_STR
    bl SYM(write_date_str)

6:  // 8. Normalize status (default "open") and issue_type (default "task")
    tbz x22, #CB_HAS_STATUS, 61f
    ldp x0, x1, [x21, #CV_STATUS_RAW]
    add x2, x21, #CV_STATUS_NORM
    bl c_norm_status
    cbnz x0, .csc_nm
    b 62f
61: ADDR x9, c_s_open
    mov x10, #4
    stp x9, x10, [x21, #CV_STATUS_NORM]

62: tbz x22, #CB_HAS_TYPE, 63f
    ldp x0, x1, [x21, #CV_TYPE_RAW]
    add x2, x21, #CV_TYPE_NORM
    bl SYM(policy_uni_lower)
    b 64f
63: ADDR x9, c_s_task
    mov x10, #4
    stp x9, x10, [x21, #CV_TYPE_NORM]

64: // 9. Resolve prefix for ID resolution & hash ID generation
    // Precedence: 4-layer setup (SU_PREFIX normalized via id_prefix_make) > DB config (CV_DB_PREFIX) > the file's first issue, or br.
    bl SYM(setup_has_configured_prefix)
    cbz x0, 65f
    ldp x0, x1, [x20, #(CC_SETUP + SU_PREFIX)]
    add x2, sp, #128
    bl SYM(id_prefix_make)
    ldr x9, [sp, #136]
    cbnz x9, 67f
    b .csc_nm
65: tbz x22, #CB_HAS_DB_PREFIX, 66f
    ldp x0, x1, [x21, #CV_DB_PREFIX]
    add x2, sp, #128
    bl SYM(id_prefix_make)
    ldr x9, [sp, #136]
    cbnz x9, 67f
    b .csc_nm
66: ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 661f
    add x0, x20, #CC_SETUP
    add x1, sp, #128
    bl SYM(id_prefix_of_file)
    cbnz x0, .csc_nm
    b 67f
661: // --no-db: exact br prefix resolution (raw JSONL first non-"tombstone" id, else folder name)
    stp xzr, xzr, [sp, #144]        // empty settings STR
    mov x2, #0                      // jsonl STR* (0 if absent)
    ldr w9, [x20, #(CC_SETUP + SU_HAS_JSONL)]
    cbz w9, 662f
    ldr x0, [x20, #(CC_SETUP + SU_JSONL)]
    add x1, sp, #160
    bl SYM(file_map)
    tbnz x0, #63, .csc_nm
    add x2, sp, #160
662:
    add x0, sp, #144
    ldr x1, [x20, #(CC_SETUP + SU_DIR)]
    add x3, sp, #128
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .csc_nm
67: // Prefix for ID resolution defaults to "br" if empty
    ldp x9, x10, [sp, #128]
    cbnz x10, 68f
    ADDR x9, c_s_br
    mov x10, #2
68: stp x9, x10, [sp, #304]         // pfx_for_resolve

    // 10. Resolve --parent if given
    tbz x22, #CB_HAS_PARENT, 7f
    ldr x0, [sp, #320]              // set
    add x1, sp, #304                // pfx_for_resolve
    ldp x2, x3, [x21, #CV_PARENT_RAW]
    add x4, sp, #144                // ID_RES
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .csc_nm
    cbz x0, 69f
    add x1, sp, #144
    bl SYM(id_emit_error)
    b .csc_ret
69: ldp x9, x10, [sp, #(144 + IDR_ID)]
    stp x9, x10, [x21, #CV_PARENT_ID]
    ldr x9, [sp, #(144 + IDR_INDEX)]
    str x9, [sp, #384]
    str x9, [x20, #CC_PARENT_IDX]

7:  // 11. Generate new issue ID (child ID if --parent, else hash ID)
    tbz x22, #CB_HAS_PARENT, 72f
    ldr x0, [sp, #320]              // set
    ldr x1, [x19, #WC_CH_DB]        // db (consults child_counters!)
    ldp x2, x3, [x21, #CV_PARENT_ID]
    add x4, x21, #CV_OUT_ID
    bl SYM(id_make_child)
    cbnz x0, .csc_nm
    b 73f

72: // Populate ID_SPEC at [sp, #192]
    add x26, sp, #192
    mov x9, #0
721:
    str xzr, [x26, x9]
    add x9, x9, #8
    cmp x9, #IDS_SIZE
    b.lo 721b

    ldp x9, x10, [sp, #128]         // resolved prefix
    cbz x10, .csc_nm                // no prefix anywhere
    stp x9, x10, [x26, #IDS_PREFIX]
    mov x9, #IDS_FLAG_RAW_PREFIX
    str x9, [x26, #IDS_FLAGS]
    ldp x9, x10, [x21, #CV_SLUG]
    stp x9, x10, [x26, #IDS_SLUG]
    ldp x9, x10, [x21, #CV_TITLE]
    stp x9, x10, [x26, #IDS_TITLE]
    // Seed desc & actor: for `q`, BOTH are empty! (Quickly.antt S29.6)
    ldr x9, [sp, #344]
    cbnz x9, 722f
    ldp x9, x10, [x21, #CV_DESC]
    stp x9, x10, [x26, #IDS_DESC]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x26, #IDS_ACTOR]
722:
    ldp x9, x10, [x20, #CC_NOW]
    stp x9, x10, [x26, #IDS_NOW]
    // Compute optimal hash length from non-wisp issue count and configured min/max/prob
    ldr x0, [sp, #320]
    bl c_non_wisp_count
    mov x1, x20
    bl c_optimal_hash_len
    cmn x0, #1
    b.eq .csc_nm
    str w0, [x26, #IDS_MIN_LEN]
    ldr w9, [x20, #CC_MAX_LEN]
    str w9, [x26, #IDS_MAX_LEN]

    ldr x0, [sp, #320]
    mov x1, x26
    add x2, x21, #CV_OUT_ID
    bl SYM(id_make_hash)
    cbnz x0, .csc_nm

73: ldr x9, [sp, #344]
    str xzr, [sp, #392]             // whole: 1 once the issue was looked through
    str xzr, [x20, #CC_NVALID_LBL]
    cbnz x9, 8f                     // `q` says first which labels it leaves out
70: // 12. br's IssueValidator, on what the issue is going to be
    mov x9, #1
    str x9, [sp, #392]
    mov x0, #(VE_MOST * VE_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0
    ldp x9, x10, [x21, #CV_OUT_ID]
    stp x9, x10, [x24, #I_ID]
    ldp x9, x10, [x21, #CV_TITLE]
    stp x9, x10, [x24, #I_TITLE]
    ldp x9, x10, [x21, #CV_DESC]
    stp x9, x10, [x24, #I_DESCRIPTION]
    ldp x9, x10, [x21, #CV_AC]
    stp x9, x10, [x24, #I_ACCEPTANCE]
    ldp x9, x10, [x21, #CV_PREREQ]
    stp x9, x10, [x24, #I_PREREQUISITES]
    ldp x9, x10, [x21, #CV_STATUS_NORM]
    stp x9, x10, [x24, #I_STATUS]
    ldp x9, x10, [x21, #CV_TYPE_NORM]
    stp x9, x10, [x24, #I_TYPE]
    ldp x9, x10, [x21, #CV_ASSIGNEE]
    stp x9, x10, [x24, #I_ASSIGNEE]
    ldp x9, x10, [x21, #CV_OWNER]
    stp x9, x10, [x24, #I_OWNER]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x24, #I_CREATED_BY]
    ldp x9, x10, [x21, #CV_EXT_REF]
    stp x9, x10, [x24, #I_EXTERNAL_REF]
    tbz x22, #CB_HAS_EST, 71f
    ldr x9, [x20, #CC_EST]
    str x9, [x24, #I_MINUTES]
    mov w9, #IB_MINUTES
    str w9, [x24, #I_BITS]
71: mov x0, x24
    mov x1, x23
    ldr x2, [x20, #CC_NVALID_LBL]
    bl c_whole
    cbz x0, 79f
    mov x1, x0
    mov x0, x23
    bl c_emit_val_errors
    b .csc_ret
79: ldr x9, [sp, #344]
    cbnz x9, 850f

8:  // 13. Validate & deduplicate labels (preserving CLI order!)
    // For `br create`: invalid label -> VALIDATION_FAILED("label", ...)
    // For `br q`: invalid label -> skipped with a warning, before anything else is said
    ldr x9, [sp, #344]
    cbz x9, 801f
    mov x0, x20
    bl c_q_warns
801:
    ldr x23, [x20, #CC_NRAW_LABELS]
    cbz x23, 85f
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // valid_labels
    str x24, [x20, #CC_VALID_LABELS]
    mov x25, #0                     // nvalid
    mov x26, #0                     // i = 0..nraw-1
81: cmp x26, x23
    b.hs 84f
    ldr x9, [x20, #CC_RAW_LABELS]
    add x10, x9, x26, lsl #4
    ldp x0, x1, [x10]
    add x2, sp, #96
    bl c_trim_utf8
    ldp x27, x28, [sp, #96]
    cbz x28, 835f                   // blank piece ignored
    mov x0, x27
    mov x1, x28
    bl c_check_label
    cbz x0, 82f
    // Invalid label (2 = >50, 3 = bad chars)
    ldr x9, [sp, #344]              // is_q?
    cbnz x9, 815f
    // create: fail immediately
    ADDR x1, c_e_lbl_50
    mov x2, #c_e_lbl_50_len
    cmp x0, #2
    b.eq 812f
    ADDR x1, c_e_lbl_chars
    mov x2, #c_e_lbl_chars_len
812:
    ADDR x0, c_f_label
    bl SYM(error_validation)
    b .csc_ret
815: // q has warned of it
    b 835f

82: // Deduplicate against valid_labels[0..nvalid)
    mov x9, #0
821:
    cmp x9, x25
    b.hs 83f
    add x10, x24, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, x27
    mov x3, x28
    // Save x9 before c_str_eq
    str x9, [sp, #328]
    bl c_str_eq
    ldr x9, [sp, #328]
    cbnz x0, 835f                   // duplicate
    add x9, x9, #1
    b 821b
83: add x10, x24, x25, lsl #4
    stp x27, x28, [x10]
    add x25, x25, #1
835:
    add x26, x26, #1
    b 81b
84: str x25, [x20, #CC_NVALID_LBL]
85: ldr x9, [sp, #392]
    cbz x9, 70b
850: // 14. Build resolved dependencies list: parent-child first (if --parent), then --deps in CLI order (deduped)
    ldr x23, [x20, #CC_NRAW_DEPS]
    add x0, x23, #1
    mov x9, #CD_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    mov x24, x0                     // res_deps
    str x24, [x20, #CC_RES_DEPS]
    mov x25, #0                     // nres_deps

    // 13a. Add --parent as parent-child first
    tbz x22, #CB_HAS_PARENT, 86f
    ADDR x9, c_s_parent_child
    mov x10, #12
    stp x9, x10, [x24, #CD_KIND]
    ldp x9, x10, [x21, #CV_PARENT_ID]
    stp x9, x10, [x24, #CD_TARGET]
    ldr x9, [sp, #384]
    str x9, [x24, #CD_IDX]
    str xzr, [x24, #CD_IS_EXT]
    mov x25, #1

86: // 13b. Resolve each --deps entry
    mov x26, #0                     // i = 0..nraw_deps-1
861:
    cmp x26, x23
    b.hs 89f
    ldr x9, [x20, #CC_RAW_DEPS]
    add x10, x9, x26, lsl #4
    ldp x0, x1, [x10]
    add x2, sp, #96                 // kind
    add x3, sp, #112                // target_raw
    bl c_parse_dep_spec
    cbnz x0, .csc_nm
    // Resolve target_raw (ID or exact title fallback)
    ldr x0, [sp, #320]              // set
    add x1, sp, #304                // pfx_for_resolve
    ldp x2, x3, [sp, #112]
    add x4, sp, #144                // ID_RES
    bl c_resolve_dep_target
    cbnz x0, .csc_ret

    // Check external: with parent-child -> refused (Create.antt: external target cannot be parent-child)
    ldr x9, [sp, #(144 + IDR_FLAGS)]
    tbz x9, #0, 865f
    ldp x0, x1, [sp, #96]
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbnz x0, .csc_nm

865: // Deduplicate (target, kind) against res_deps[0..nres_deps) (skipped on --dry-run: br populate_relations keeps duplicates!)
    ldr x9, [sp, #352]
    cbnz x9, 87f
    mov x27, #0
866:
    cmp x27, x25
    b.hs 87f
    mov x9, #CD_SIZE
    madd x28, x27, x9, x24
    ldp x0, x1, [x28, #CD_TARGET]
    ldp x2, x3, [sp, #(144 + IDR_ID)]
    bl c_str_eq
    cbz x0, 867f
    ldp x0, x1, [x28, #CD_KIND]
    ldp x2, x3, [sp, #96]
    bl c_str_eq
    cbnz x0, 88f                    // duplicate -> skip!
867:
    add x27, x27, #1
    b 866b

87: mov x9, #CD_SIZE
    madd x28, x25, x9, x24
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x28, #CD_KIND]
    ldp x9, x10, [sp, #(144 + IDR_ID)]
    stp x9, x10, [x28, #CD_TARGET]
    ldr x9, [sp, #(144 + IDR_INDEX)]
    str x9, [x28, #CD_IDX]
    ldr x9, [sp, #(144 + IDR_FLAGS)]
    and x9, x9, #1
    str x9, [x28, #CD_IS_EXT]
    add x25, x25, #1
88: add x26, x26, #1
    b 861b
89: str x25, [x20, #CC_NRES_DEPS]

    // 14. Check external_ref uniqueness against existing issues in set (skipped on --dry-run, matching br 0.7.6!)
    ldr x9, [sp, #352]
    cbnz x9, 90f
    tbz x22, #CB_HAS_EXT_REF, 90f
    ldr x9, [x21, #(CV_EXT_REF + 8)]
    cbz x9, 90f
    ldr x10, [sp, #320]             // set
    ldp x26, x27, [x10, #S_ISSUES]  // issues, count
    mov x28, #0
891:
    cmp x28, x27
    b.hs 90f
    mov x9, #ISSUE_SIZE
    madd x0, x28, x9, x26
    mov x1, #I_EXTERNAL_REF
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .csc_nm
    ldp x0, x1, [sp, #96]
    cbz x1, 892f
    ldp x2, x3, [x21, #CV_EXT_REF]
    bl c_str_eq
    cbz x0, 892f
    // Duplicate external_ref -> CONFIG_ERROR!
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_ext_dup1
    mov x10, #c_e_ext_dup1_len
    stp x9, x10, [x0]
    ldp x9, x10, [x21, #CV_EXT_REF]
    stp x9, x10, [x0, #16]
    ADDR x9, c_e_ext_dup2
    mov x10, #c_e_ext_dup2_len
    stp x9, x10, [x0, #32]
    mov x9, #ISSUE_SIZE
    madd x11, x28, x9, x26
    ldp x9, x10, [x11, #I_ID]
    stp x9, x10, [x0, #48]
    mov x1, #4
    add x2, sp, #96
    bl c_cat
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .csc_ret
892:
    add x28, x28, #1
    b 891b

90: // 15. br looks at the issue once more when it stores it, with its labels now
    ldr x9, [sp, #352]              // is_dry
    cbnz x9, 92f
    ldr x9, [x20, #CC_NVALID_LBL]
    cmp x9, #64
    b.ls 92f
    ADDR x0, c_f_labels
    ADDR x1, c_e_lbl_64
    mov x2, #c_e_lbl_64_len
    bl SYM(error_validation)
    b .csc_ret

92: // 16. Tombstone & incremental 500-hop cycle check across res_deps (skipped on --dry-run, matching br 0.7.6!)
    ldr x9, [sp, #352]              // is_dry
    cbnz x9, 94f
    // First check parent-child (index 0 if CB_HAS_PARENT) for tombstone
    ldr x25, [x20, #CC_NRES_DEPS]
    ldr x24, [x20, #CC_RES_DEPS]
    mov x26, #0                     // i = 0..nres_deps-1
921:
    cmp x26, x25
    b.hs 94f
    mov x9, #CD_SIZE
    madd x27, x26, x9, x24          // &res_deps[i]
    ldr x9, [x27, #CD_IS_EXT]
    cbnz x9, 935f                   // external: never tombstone or cycle
    ldr x28, [x27, #CD_IDX]         // target index in set
    ldr x10, [sp, #320]             // set
    ldr x11, [x10, #S_ISSUES]
    mov x12, #ISSUE_SIZE
    madd x0, x28, x12, x11          // &issues[target_idx]
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .csc_nm
    ldp x0, x1, [sp, #96]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 925f
    // Target is tombstone! Emit VALIDATION_FAILED("depends_on_id", "cannot depend on tombstone issue: <id>")
    mov x0, #(2 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_tomb_dep
    mov x10, #c_e_tomb_dep_len
    stp x9, x10, [x0]
    ldp x9, x10, [x27, #CD_TARGET]
    stp x9, x10, [x0, #16]
    mov x1, #2
    add x2, sp, #96
    bl c_cat
    ADDR x0, c_f_depends_on_id
    ldp x1, x2, [sp, #96]
    bl SYM(error_validation)
    b .csc_ret

925: // Cycle check for res_deps[i] against res_deps[0..i-1]
    ldp x0, x1, [x27, #CD_KIND]
    bl SYM(link_kind)
    cbz x0, 935f
    cmp x0, #1
    b.eq 926f
    // res_deps[i] is parent-child (to = x28): cycle iff any earlier blocking dep j < i can reach x28 in <= 499 hops
    mov x23, #0
9251:
    cmp x23, x26
    b.hs 935f
    mov x9, #CD_SIZE
    madd x10, x23, x9, x24
    ldr x11, [x10, #CD_IS_EXT]
    cbnz x11, 9252f
    ldp x0, x1, [x10, #CD_KIND]
    bl SYM(link_kind)
    cmp x0, #1
    b.ne 9252f
    mov x9, #CD_SIZE
    madd x10, x23, x9, x24
    ldr x0, [sp, #320]
    ldr x1, [x10, #CD_IDX]          // blocking target
    mov x2, x28                     // new parent
    mov x3, #499
    bl c_is_reached
    cbnz x0, 93f
9252:
    add x23, x23, #1
    b 9251b

926: // res_deps[i] is blocking (to = x28): cycle iff x28 can reach any earlier parent-child target j < i in <= 499 hops
    mov x23, #0
9261:
    cmp x23, x26
    b.hs 935f
    mov x9, #CD_SIZE
    madd x10, x23, x9, x24
    ldr x11, [x10, #CD_IS_EXT]
    cbnz x11, 9262f
    ldp x0, x1, [x10, #CD_KIND]
    bl SYM(link_kind)
    cmp x0, #2
    b.ne 9262f
    mov x9, #CD_SIZE
    madd x10, x23, x9, x24
    ldr x0, [sp, #320]
    mov x1, x28                     // new blocking target
    ldr x2, [x10, #CD_IDX]          // earlier parent
    mov x3, #499
    bl c_is_reached
    cbnz x0, 93f
9262:
    add x23, x23, #1
    b 9261b

93: // Cycle detected! Emit CYCLE_DETECTED: "Adding dependency <new_id> -> <target> would create a cycle"
    mov x0, #(5 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_cyc1
    mov x10, #c_e_cyc1_len
    stp x9, x10, [x0]
    ldp x9, x10, [x21, #CV_OUT_ID]
    stp x9, x10, [x0, #16]
    ADDR x9, c_e_cyc2
    mov x10, #c_e_cyc2_len
    stp x9, x10, [x0, #32]
    ldp x9, x10, [x27, #CD_TARGET]
    stp x9, x10, [x0, #48]
    ADDR x9, c_e_cyc3
    mov x10, #c_e_cyc3_len
    stp x9, x10, [x0, #64]
    mov x1, #5
    add x2, sp, #96
    bl c_cat
    ldp x0, x1, [sp, #96]
    bl SYM(error_dependency_cycle)
    b .csc_ret

935:
    add x26, x26, #1
    b 921b

94: // 17. If dry-run, we are done! Leave WC_NCHANGED = 0, WC_TOUCHED = {0, 0}.
    ldr x9, [sp, #352]
    cbz x9, 95f
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .csc_ret

95: // 18. Workflow policy checks (status strictness, initial/entry routes, capacity) before DB/JSONL mutation
    ldr x26, [x20, #CC_POLICY]
    cbz x26, 955f
    mov x0, x26
    ldp x1, x2, [x21, #CV_STATUS_NORM]
    bl SYM(policy_validate_status)
    cbnz x0, .csc_ret
    // has_related = 1 iff any resolved non-external dependency/parent exists in CC_RES_DEPS
    mov x4, #0
    ldr x27, [x20, #CC_RES_DEPS]
    ldr x28, [x20, #CC_NRES_DEPS]
    mov x9, #0
951:
    cmp x9, x28
    b.hs 953f
    mov x10, #CD_SIZE
    madd x11, x9, x10, x27
    ldr x12, [x11, #CD_IS_EXT]
    cbnz x12, 952f
    mov x4, #1
    b 953f
952:
    add x9, x9, #1
    b 951b
953:
    mov x0, x26
    add x1, x21, #CV_STATUS_NORM
    ldr x2, [x20, #CC_VALID_LABELS]
    ldr x3, [x20, #CC_NVALID_LBL]
    bl SYM(policy_check_initial)
    cbnz x0, .csc_ret
    mov x0, x26
    bl SYM(policy_has_capacity)
    cbz x0, 955f
    mov x0, x19
    mov x1, x20
    mov x2, x26
    bl c_check_single_capacity
    cbnz x0, .csc_ret

955: // 19. Build new ISSUE struct in arena (ISSUE_SIZE = 640 bytes, zeroed)
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // ISSUE *iss
    str x26, [x20, #CC_ISSUE]

    ldp x9, x10, [x21, #CV_OUT_ID]
    stp x9, x10, [x26, #I_ID]
    ldp x9, x10, [x21, #CV_TITLE]
    stp x9, x10, [x26, #I_TITLE]
    ldp x9, x10, [x21, #CV_DESC]
    stp x9, x10, [x26, #I_DESCRIPTION]
    ldp x9, x10, [x21, #CV_AC]
    stp x9, x10, [x26, #I_ACCEPTANCE]
    ldp x9, x10, [x21, #CV_PREREQ]
    stp x9, x10, [x26, #I_PREREQUISITES]
    ldp x9, x10, [x21, #CV_STATUS_NORM]
    stp x9, x10, [x26, #I_STATUS]
    ldp x9, x10, [x21, #CV_TYPE_NORM]
    stp x9, x10, [x26, #I_TYPE]
    ldp x9, x10, [x21, #CV_ASSIGNEE]
    stp x9, x10, [x26, #I_ASSIGNEE]
    ldp x9, x10, [x21, #CV_OWNER]
    stp x9, x10, [x26, #I_OWNER]
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x26, #I_CREATED_AT]
    stp x9, x10, [x26, #I_UPDATED_AT]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x26, #I_CREATED_BY]
    ldp x9, x10, [x21, #CV_DUE_STR]
    stp x9, x10, [x26, #I_DUE_AT]
    ldp x9, x10, [x21, #CV_DEFER_STR]
    stp x9, x10, [x26, #I_DEFER_UNTIL]
    ldp x9, x10, [x21, #CV_EXT_REF]
    stp x9, x10, [x26, #I_EXTERNAL_REF]
    ldp x9, x10, [x21, #CV_REPO_NAME]
    stp x9, x10, [x26, #I_SOURCE_REPO]
    ldp x9, x10, [x21, #CV_REPO_PATH]
    stp x9, x10, [x26, #I_SOURCE_REPO_PATH]
    ldp x9, x10, [x21, #CV_ACTX_CANON]
    stp x9, x10, [x26, #I_AGENT_CONTEXT]

    // closed_at if status == "closed"; deleted_at + deleted_by if status == "tombstone"
    mov w27, #0                     // bits
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_closed
    mov x3, #6
    bl c_str_eq
    cbz x0, 96f
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x26, #I_CLOSED_AT]
    orr w27, w27, #IB_TERMINAL
    b 965f
96: ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 965f
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x26, #I_DELETED_AT]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x26, #I_DELETED_BY]
    orr w27, w27, #IB_TERMINAL

965: // Priority, bits, minutes, numeric dates
    ldr w9, [x20, #CC_PRIO]
    str w9, [x26, #I_PRIORITY]
    tbz x22, #CB_IS_EPHEMERAL, 9655f
    orr w27, w27, #IB_WISP
9655:
    tbz x22, #CB_HAS_EST, 966f
    orr w27, w27, #IB_MINUTES
    ldr x9, [x20, #CC_EST]
    str x9, [x26, #I_MINUTES]
966:
    str w27, [x26, #I_BITS]
    ldr x9, [x20, #CC_NOW]
    ldr w10, [x20, #(CC_NOW + 8)]
    str x9, [x26, #I_CREATED_SEC]
    str x9, [x26, #I_UPDATED_SEC]
    str w10, [x26, #I_CREATED_NS]
    str w10, [x26, #I_UPDATED_NS]
    mov x9, #1
    lsl x9, x9, #63                 // INT64_MIN (no defer)
    ldr x10, [x21, #(CV_DEFER_STR + 8)]
    cbz x10, 967f
    ldr x9, [x20, #CC_DEFER_DATE]
967:
    str x9, [x26, #I_DEFER_SEC]

    // Labels (CLI order — tables.S inserts rows & events in CLI order; export.S sorts for JSONL!)
    ldr x9, [x20, #CC_VALID_LABELS]
    ldr x10, [x20, #CC_NVALID_LBL]
    str x9, [x26, #I_LABELS]
    str w10, [x26, #I_NLABELS]

    // Dependencies (build DEP[nres_deps] in CLI order: parent-child first, then --deps)
    ldr x25, [x20, #CC_NRES_DEPS]
    cbz x25, 98f
    lsl x0, x25, #7                 // DEP_SIZE = 128
    bl SYM(arena_alloc)
    str x0, [x26, #I_DEPS]
    str w25, [x26, #I_NDEPS]
    mov x27, x0                     // DEP *dst
    ldr x24, [x20, #CC_RES_DEPS]
    mov x28, #0
97: cmp x28, x25
    b.hs 98f
    mov x9, #CD_SIZE
    madd x10, x28, x9, x24          // &res_deps[i]
    add x11, x27, x28, lsl #7       // &dst[i]
    ldp x12, x13, [x21, #CV_OUT_ID]
    stp x12, x13, [x11, #D_ISSUE_ID]
    ldp x12, x13, [x10, #CD_TARGET]
    stp x12, x13, [x11, #D_TARGET]
    ldp x12, x13, [x10, #CD_KIND]
    stp x12, x13, [x11, #D_TYPE]
    ldp x12, x13, [x21, #CV_NOW_STR]
    stp x12, x13, [x11, #D_CREATED_AT]
    ldp x12, x13, [x20, #CC_ACTOR]
    stp x12, x13, [x11, #D_CREATED_BY]
    ADDR x12, c_s_empty_obj
    mov x13, #2
    stp x12, x13, [x11, #D_METADATA]
    stp xzr, xzr, [x11, #D_THREAD]
    ldr x12, [x20, #CC_NOW]
    ldr w13, [x20, #(CC_NOW + 8)]
    str x12, [x11, #D_CREATED_SEC]
    str w13, [x11, #D_CREATED_NS]
    add x28, x28, #1
    b 97b

98: // 20. Apply DB write via tables.S::change_issue(ch, before=0, after=iss) unless --no-db!
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 980f
    ldr x9, [sp, #344]              // is_q?
    cbnz x9, 978f
    add x0, x20, #CC_LINE
    mov x1, #3
    add x2, sp, #464
    bl SYM(change_resolve_attr)
    add x0, sp, #464
    bl SYM(change_set_attribution)
    b 979f
978:
    mov x0, #0
    bl SYM(change_set_attribution)
979:
    add x0, x19, #WC_CHANGE
    mov x1, #0
    mov x2, x26
    bl SYM(change_issue)
    mov x23, x0
    mov x0, #0
    bl SYM(change_set_attribution)
    cbnz x23, .csc_nm

980:
99: // 22. Register single changed issue & last-touched ID with write_run
    ldr x26, [x20, #CC_ISSUE]
    str x26, [x20, #CC_ISSUE_PTR]
    add x9, x20, #CC_ISSUE_PTR
    str x9, [x19, #WC_CHANGED]
    mov x9, #1
    str x9, [x19, #WC_NCHANGED]
    ldp x9, x10, [x21, #CV_OUT_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x0, #0
    b .csc_ret

.csc_nm:
    mov x0, #NOT_MINE
.csc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #528
    ret

// ============================================================================
// SECTION 5B: Markdown bulk import (`br create -f / --file FILE`, S31.9)
// ============================================================================

// c_append_warn_clean(x0 = C_CTX *cc, x1 = p, x2 = n): appends out_clean(p, n, 0) to CC_WARN.
.p2align 2
c_append_warn_clean:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // cc
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // saved out_len
    mov x0, x1
    mov x1, x2
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x2, x9, x21                 // delta
    cbz x2, 1f
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x0, x19
    bl c_append_warn
1:  str x21, [x20, #CTX_OUT_LEN]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_is_md_ext(x0 = p, x1 = n) -> 1 if basename extension is .md or .markdown (ASCII ci), else 0.
.p2align 2
c_is_md_ext:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    // Find basename start (after last '/')
    mov x21, x20
1:  cbz x21, 2f
    sub x21, x21, #1
    ldrb w9, [x19, x21]
    CMP_SEP w9
    b.ne 1b
    add x21, x21, #1
2:  // Find last '.' strictly after x21 (Rust Path::extension: ".md" has no extension)
    mov x22, x20
3:  cmp x22, x21
    b.ls 9f
    sub x22, x22, #1
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.ne 3b
    cmp x22, x21
    b.eq 9f
    add x21, x22, #1                // ext start
    sub x22, x20, x21               // ext len
    cbz x22, 9f
    add x0, x19, x21
    mov x1, x22
    ADDR x2, c_md_ext1
    mov x3, #2
    bl c_str_eq_ci_lit
    cbnz x0, 8f
    add x0, x19, x21
    mov x1, x22
    ADDR x2, c_md_ext2
    mov x3, #8
    bl c_str_eq_ci_lit
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_has_dotdot(x0 = p, x1 = n) -> 1 if any '/'-delimited segment equals "..", else 0. Leaf.
.p2align 2
c_has_dotdot:
    mov x2, #0                      // seg start
    mov x3, #0                      // i
1:  cmp x3, x1
    b.hs 4f
    ldrb w4, [x0, x3]
    CMP_SEP w4
    b.ne 3f
    sub x5, x3, x2
    cmp x5, #2
    b.ne 2f
    ldrb w6, [x0, x2]
    cmp w6, #'.'
    b.ne 2f
    add x7, x2, #1
    ldrb w6, [x0, x7]
    cmp w6, #'.'
    b.eq 8f
2:  add x2, x3, #1
3:  add x3, x3, #1
    b 1b
4:  sub x5, x1, x2
    cmp x5, #2
    b.ne 9f
    ldrb w6, [x0, x2]
    cmp w6, #'.'
    b.ne 9f
    add x7, x2, #1
    ldrb w6, [x0, x7]
    cmp w6, #'.'
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// c_read_markdown_file(x0 = const char *path, x1 = path_n, x2 = STR *out_md, x3 = STR *err_msg)
// -> 0 ok, 1 validation err (*err_msg filled), NOT_MINE (an error of the system that has no text here).
.p2align 2
c_read_markdown_file:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]  = STR parts[2]
    // [sp, #112..127] = STR os_err
    // [sp, #128..135] = read_so_far
    // [sp, #160..]    = STAT_STRUCT
    mov x19, x0                     // path_cstr
    mov x20, x1                     // path_n
    mov x21, x2                     // out_md
    mov x22, x3                     // err_msg
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x22]

    // 1. Extension check (.md / .markdown)
    mov x0, x19
    mov x1, x20
    bl c_is_md_ext
    cbnz x0, 1f
    ADDR x9, c_e_md_ext
    mov x10, #c_e_md_ext_len
    stp x9, x10, [x22]
    b .crmf_err

1:  // 2. No ".." path component
    mov x0, x19
    mov x1, x20
    bl c_has_dotdot
    cbz x0, 2f
    ADDR x9, c_e_md_dotdot
    mov x10, #c_e_md_dotdot_len
    stp x9, x10, [x22]
    b .crmf_err

2:  // 3. full.exists() via sys_stat (follows symlinks; dangling symlink -> file not found)
    mov x0, x19
    add x1, sp, #160
    bl SYM(sys_stat)
    tbz x0, #63, 3f
    ADDR x9, c_e_md_notfound
    mov x10, #c_e_md_notfound_len
    stp x9, x10, [sp, #80]
    stp x19, x20, [sp, #96]
    add x0, sp, #80
    mov x1, #2
    mov x2, x22
    bl c_cat
    b .crmf_err

3:  // 4. symlink_metadata via sys_statat(AT_FDCWD, path, &st)
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #160
    bl SYM(sys_statat)
    tbz x0, #63, 4f
    add x1, sp, #112
    bl SYM(error_os)
    cbnz x0, .crmf_nm
    ADDR x9, c_e_md_inspect
    mov x10, #c_e_md_inspect_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #96]
    add x0, sp, #80
    mov x1, #2
    mov x2, x22
    bl c_cat
    b .crmf_err

4:  add x9, sp, #160
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #C_S_IFMT
    cmp w10, #C_S_IFLNK
    b.ne 41f
    ADDR x9, c_e_md_symlink
    mov x10, #c_e_md_symlink_len
    stp x9, x10, [x22]
    b .crmf_err
41: cmp w10, #C_S_IFREG
    b.eq 42f
    ADDR x9, c_e_md_reg
    mov x10, #c_e_md_reg_len
    stp x9, x10, [x22]
    b .crmf_err

42: // 5. Size <= MAX_MARKDOWN_BYTES (10 MiB)
    ldr x23, [x9, #STAT_SIZE_OFF]
    movz x10, #0x0000
    movk x10, #0x00a0, lsl #16
    cmp x23, x10
    b.ls 5f
    ADDR x9, c_e_md_size
    mov x10, #c_e_md_size_len
    stp x9, x10, [x22]
    b .crmf_err

5:  // 6. Open & read file
    mov x0, x19
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .crmf_read_io
    mov x24, x0                     // fd
    cbz x23, 55f
    add x0, x23, #16
    bl SYM(arena_alloc)
    mov x25, x0                     // buf
    str xzr, [sp, #128]
51: ldr x9, [sp, #128]
    add x10, x23, #1                // read up to size+1 to detect concurrent growth
    sub x2, x10, x9
    cbz x2, 52f
    mov x0, x24
    add x1, x25, x9
    bl SYM(sys_read)
    tbnz x0, #63, .crmf_close_io
    cbz x0, 52f
    ldr x9, [sp, #128]
    add x9, x9, x0
    str x9, [sp, #128]
    b 51b
52: mov x0, x24
    bl SYM(sys_close)
    ldr x26, [sp, #128]
    movz x10, #0x0000
    movk x10, #0x00a0, lsl #16
    cmp x26, x10
    b.ls 6f
    ADDR x9, c_e_md_size
    mov x10, #c_e_md_size_len
    stp x9, x10, [x22]
    b .crmf_err
55: mov x0, x24
    bl SYM(sys_close)
    ADDR x25, c_dot_cstr
    mov x26, #0

6:  // 7. UTF-8 validation
    cbz x26, 7f
    mov x0, x25
    mov x1, x26
    bl SYM(k_utf8)
    cbz x0, .crmf_utf8
7:  stp x25, x26, [x21]
    mov x0, #0
    b .crmf_ret

.crmf_utf8:
    stp x25, x26, [sp, #80]
    add x0, sp, #80
    add x1, sp, #96
    bl SYM(utf8_fault)
    ADDR x9, c_e_md_utf8
    mov x10, #c_e_md_utf8_len
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    mov x1, #2
    mov x2, x22
    bl c_cat
    b .crmf_err

.crmf_close_io:
    mov x25, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x25
.crmf_read_io:
    add x1, sp, #112
    bl SYM(error_os)
    cbnz x0, .crmf_nm
    ADDR x9, c_e_md_read
    mov x10, #c_e_md_read_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #96]
    add x0, sp, #80
    mov x1, #2
    mov x2, x22
    bl c_cat
.crmf_err:
    mov x0, #1
    b .crmf_ret
.crmf_nm:
    mov x0, #NOT_MINE
.crmf_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// c_md_section_of(x0 = lower_p, x1 = lower_n) -> 1..12 (matching changing.rt::section_of).
.p2align 2
c_md_section_of:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, c_md_sec_id
    mov x3, #2
    bl c_str_eq
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_parent
    mov x3, #6
    bl c_str_eq
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_prio
    mov x3, #8
    bl c_str_eq
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_type
    mov x3, #4
    bl c_str_eq
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_desc
    mov x3, #11
    bl c_str_eq
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_design
    mov x3, #6
    bl c_str_eq
    cbnz x0, 6f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_ac1
    mov x3, #19
    bl c_str_eq
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_ac2
    mov x3, #10
    bl c_str_eq
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_asgn
    mov x3, #8
    bl c_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_lbls
    mov x3, #6
    bl c_str_eq
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_deps1
    mov x3, #12
    bl c_str_eq
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_deps2
    mov x3, #4
    bl c_str_eq
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_actx1
    mov x3, #13
    bl c_str_eq
    cbnz x0, 11f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_actx2
    mov x3, #13
    bl c_str_eq
    cbnz x0, 11f
    mov x0, x19
    mov x1, x20
    ADDR x2, c_md_sec_actx3
    mov x3, #13
    bl c_str_eq
    cbnz x0, 11f
    mov x0, #12
    b 99f
1:  mov x0, #1
    b 99f
2:  mov x0, #2
    b 99f
3:  mov x0, #3
    b 99f
4:  mov x0, #4
    b 99f
5:  mov x0, #5
    b 99f
6:  mov x0, #6
    b 99f
7:  mov x0, #7
    b 99f
8:  mov x0, #8
    b 99f
9:  mov x0, #9
    b 99f
10: mov x0, #10
    b 99f
11: mov x0, #11
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_md_is_marker_only(x0 = p, x1 = n) -> 1 if trimmed text is "-", "*", or "+", else 0.
.p2align 2
c_md_is_marker_only:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16..31] = STR trimmed
    add x2, sp, #16
    bl c_trim_utf8
    ldp x9, x10, [sp, #16]
    cmp x10, #1
    b.ne 9f
    ldrb w11, [x9]
    cmp w11, #'-'
    b.eq 8f
    cmp w11, #'*'
    b.eq 8f
    cmp w11, #'+'
    b.eq 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x29, x30, [sp], #32
    ret

// c_md_is_bullet(x0 = p, x1 = n) -> 1 if after Unicode whitespace starts with "- ", "* ", or "+ ".
.p2align 2
c_md_is_bullet:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    add x19, x0, x1
    mov x1, x19
    bl SYM(skip_white)
    sub x9, x19, x0
    cmp x9, #2
    b.lo 9f
    ldrb w10, [x0]
    cmp w10, #'-'
    b.eq 1f
    cmp w10, #'*'
    b.eq 1f
    cmp w10, #'+'
    b.ne 9f
1:  ldrb w10, [x0, #1]
    cmp w10, #' '
    b.ne 9f
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// c_md_strip_list_prefix(x0 = p, x1 = n, x2 = STR *out): strips bullet + optional checkbox ([ ] / [x] / [X] ).
.p2align 2
c_md_strip_list_prefix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    add x19, x0, x1                 // end
    mov x20, x2                     // out
    mov x1, x19
    bl SYM(skip_white)
    mov x21, x0                     // cur
    sub x9, x19, x21
    cmp x9, #2
    b.lo 2f
    ldrb w10, [x21]
    cmp w10, #'-'
    b.eq 1f
    cmp w10, #'*'
    b.eq 1f
    cmp w10, #'+'
    b.ne 2f
1:  ldrb w10, [x21, #1]
    cmp w10, #' '
    b.ne 2f
    add x21, x21, #2
2:  mov x0, x21
    mov x1, x19
    bl SYM(skip_white)
    mov x21, x0
    sub x9, x19, x21
    cmp x9, #4
    b.lo 4f
    ldrb w10, [x21]
    cmp w10, #'['
    b.ne 4f
    ldrb w10, [x21, #1]
    cmp w10, #' '
    b.eq 3f
    cmp w10, #'x'
    b.eq 3f
    cmp w10, #'X'
    b.ne 4f
3:  ldrb w10, [x21, #2]
    cmp w10, #']'
    b.ne 4f
    ldrb w10, [x21, #3]
    cmp w10, #' '
    b.ne 4f
    add x21, x21, #4
4:  sub x9, x19, x21
    stp x21, x9, [x20]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_md_push_str(x0 = STR **arr_p, x1 = u64 *cnt_p, x2 = u64 *cap_p, x3 = p, x4 = n): appends STR to growable arena array.
.p2align 2
c_md_push_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr_p
    mov x20, x1                     // cnt_p
    mov x21, x2                     // cap_p
    mov x22, x3                     // p
    mov x23, x4                     // n
    ldr x9, [x20]
    ldr x10, [x21]
    cmp x9, x10
    b.lo 2f
    lsl x24, x10, #1
    cmp x24, #8
    mov x11, #8
    csel x24, x11, x24, lo
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    mov x11, x0                     // new_arr
    ldr x1, [x19]
    ldr x2, [x20]
    cbz x2, 1f
    lsl x2, x2, #4
    str x11, [x19]                  // save new_arr before bl
    bl c_memcpy
    b 15f
1:  str x11, [x19]
15: str x24, [x21]
2:  ldr x9, [x19]
    ldr x10, [x20]
    add x11, x9, x10, lsl #4
    stp x22, x23, [x11]
    add x10, x10, #1
    str x10, [x20]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_md_split_list_lines(x0 = keep_bullet, x1 = body_p, x2 = body_n, x3 = STR **out_arr, x4 = u64 *out_cnt):
// Exact port of changing.rt::split_list_lines (handles bullets, checkboxes, commas, ws + trailing-colon pairing).
.p2align 2
c_md_split_list_lines:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = keep_bullet
    // [sp, #104]      = STR *arr
    // [sp, #112]      = u64 cnt
    // [sp, #120]      = u64 cap
    // [sp, #128]      = out_arr
    // [sp, #136]      = out_cnt
    // [sp, #144..159] = STR item / piece
    // [sp, #160..175] = STR pending (for pair_colon_tokens)
    // [sp, #176..183] = next_cur
    str x0, [sp, #96]
    str xzr, [sp, #104]
    str xzr, [sp, #112]
    str xzr, [sp, #120]
    str x3, [sp, #128]
    str x4, [sp, #136]

    mov x19, x1                     // cur
    add x20, x1, x2                 // end
.msll_line:
    cmp x19, x20
    b.hs .msll_done
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x21, x0                     // line_len
    add x9, x19, x21
    cmp x9, x20
    b.hs 1f
    add x9, x9, #1
1:  str x9, [sp, #176]              // next_cur
    // Strip single trailing '\r'
    cbz x21, 2f
    sub x9, x21, #1
    ldrb w10, [x19, x9]
    cmp w10, #'\r'
    b.ne 2f
    mov x21, x9
2:  // strip_list_prefix + trim
    mov x0, x19
    mov x1, x21
    add x2, sp, #144
    bl c_md_strip_list_prefix
    ldp x0, x1, [sp, #144]
    add x2, sp, #144
    bl c_trim_utf8
    ldp x22, x23, [sp, #144]        // item.p, item.n
    cbz x23, .msll_next
    mov x0, x22
    mov x1, x23
    bl c_md_is_marker_only
    cbnz x0, .msll_next

    // If keep_bullet && is_bullet_line(raw): push whole item
    ldr x9, [sp, #96]
    cbz x9, 3f
    mov x0, x19
    mov x1, x21
    bl c_md_is_bullet
    cbz x0, 3f
    add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    mov x3, x22
    mov x4, x23
    bl c_md_push_str
    b .msll_next

3:  // Check if item contains ','
    mov x9, #0
    mov x10, #0
31: cmp x9, x23
    b.hs 32f
    ldrb w11, [x22, x9]
    cmp w11, #','
    b.ne 315f
    mov x10, #1
    b 32f
315:
    add x9, x9, #1
    b 31b
32: cbz x10, 4f

    // Comma split: split_comma(item)
    mov x24, x22                    // piece_start
    add x25, x22, x23               // item_end
    mov x26, x22                    // p
33: cmp x26, x25
    b.hs 34f
    ldrb w9, [x26]
    cmp w9, #','
    b.ne 335f
    mov x0, x24
    sub x1, x26, x24
    add x2, sp, #144
    bl c_trim_utf8
    ldp x27, x28, [sp, #144]
    cbz x28, 332f
    mov x0, x27
    mov x1, x28
    bl c_md_is_marker_only
    cbnz x0, 332f
    add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    mov x3, x27
    mov x4, x28
    bl c_md_push_str
332:
    add x24, x26, #1
335:
    add x26, x26, #1
    b 33b
34: // Final comma piece
    mov x0, x24
    sub x1, x25, x24
    add x2, sp, #144
    bl c_trim_utf8
    ldp x27, x28, [sp, #144]
    cbz x28, .msll_next
    mov x0, x27
    mov x1, x28
    bl c_md_is_marker_only
    cbnz x0, .msll_next
    add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    mov x3, x27
    mov x4, x28
    bl c_md_push_str
    b .msll_next

4:  // split_ws_colon(item) + pair_colon_tokens
    stp xzr, xzr, [sp, #160]        // pending = None
    mov x24, x22                    // cur
    add x25, x22, x23               // item_end
41: mov x0, x24
    mov x1, x25
    bl SYM(skip_white)
    mov x26, x0                     // tok_start
    cmp x26, x25
    b.hs 48f
    mov x27, x26                    // tok_end
42: cmp x27, x25
    b.hs 43f
    mov x0, x27
    mov x1, x25
    bl SYM(white)
    cbnz x0, 43f
    add x27, x27, #1
    b 42b
43: mov x24, x27                    // next cur
    sub x28, x27, x26               // tok_len
    cbz x28, 41b
    mov x0, x26
    mov x1, x28
    bl c_md_is_marker_only
    cbnz x0, 41b
    ldp x9, x10, [sp, #160]         // pending
    cbz x10, 45f
    // Join pending + ' ' + tok
    add x0, x10, x28
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x27, x0                     // joined ptr
    ldp x1, x2, [sp, #160]
    bl c_memcpy
    ldp x9, x10, [sp, #160]
    mov w11, #' '
    strb w11, [x27, x10]
    add x0, x27, x10
    add x0, x0, #1
    mov x1, x26
    mov x2, x28
    bl c_memcpy
    ldp x9, x10, [sp, #160]
    add x4, x10, x28
    add x4, x4, #1
    stp xzr, xzr, [sp, #160]
    add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    mov x3, x27
    bl c_md_push_str
    b 41b
45: // Check ends_colon(tok) && tok != ":"
    cmp x28, #1
    b.ls 46f
    sub x9, x28, #1
    ldrb w10, [x26, x9]
    cmp w10, #':'
    b.ne 46f
    stp x26, x28, [sp, #160]
    b 41b
46: add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    mov x3, x26
    mov x4, x28
    bl c_md_push_str
    b 41b
48: ldp x3, x4, [sp, #160]
    cbz x4, .msll_next
    add x0, sp, #104
    add x1, sp, #112
    add x2, sp, #120
    bl c_md_push_str

.msll_next:
    ldr x19, [sp, #176]
    b .msll_line

.msll_done:
    ldr x9, [sp, #104]
    ldr x10, [sp, #112]
    ldr x11, [sp, #128]
    ldr x12, [sp, #136]
    str x9, [x11]
    str x10, [x12]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// c_md_apply_section(x0 = MD_ITEM *it, x1 = sec, x2 = STR *lines, x3 = nlines)
.p2align 2
c_md_apply_section:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR body
    mov x19, x0                     // it
    mov x20, x1                     // sec
    mov x21, x2                     // lines
    mov x22, x3                     // nlines
    cbz x22, .mas_ret
    cmp x20, #12
    b.hs .mas_ret

    // Join lines[0..nlines) with '\n'
    mov x23, #0
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    add x10, x21, x9, lsl #4
    ldr x11, [x10, #8]
    add x23, x23, x11
    cbz x9, 15f
    add x23, x23, #1
15: add x9, x9, #1
    b 1b
2:  add x0, x23, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // joined
    mov x9, #0                      // i
    mov x10, #0                     // off
3:  cmp x9, x22
    b.hs 4f
    cbz x9, 31f
    mov w11, #'\n'
    strb w11, [x24, x10]
    add x10, x10, #1
31: add x11, x21, x9, lsl #4
    ldp x1, x2, [x11]
    str x9, [sp, #80]
    str x10, [sp, #88]
    add x0, x24, x10
    bl c_memcpy
    ldr x9, [sp, #80]
    ldr x10, [sp, #88]
    add x11, x21, x9, lsl #4
    ldr x12, [x11, #8]
    add x10, x10, x12
    add x9, x9, #1
    b 3b
4:  strb wzr, [x24, x23]
    mov x0, x24
    mov x1, x23
    add x2, sp, #64
    bl c_trim_utf8
    ldp x23, x24, [sp, #64]         // body.p, body.n
    cbz x24, .mas_ret

    cmp x20, #0
    b.ne 10f
    ldr x9, [x19, #MI_DESC]
    cbnz x9, .mas_ret
    stp x23, x24, [x19, #MI_DESC]
    b .mas_ret
10: cmp x20, #1
    b.ne 11f
    stp x23, x24, [x19, #MI_STANDIN]
    b .mas_ret
11: cmp x20, #2
    b.ne 12f
    stp x23, x24, [x19, #MI_PARENT]
    b .mas_ret
12: cmp x20, #3
    b.ne 13f
    stp x23, x24, [x19, #MI_PRIO]
    b .mas_ret
13: cmp x20, #4
    b.ne 14f
    stp x23, x24, [x19, #MI_TYPE]
    b .mas_ret
14: cmp x20, #5
    b.ne 15f
    stp x23, x24, [x19, #MI_DESC]
    b .mas_ret
15: cmp x20, #6
    b.ne 16f
    stp x23, x24, [x19, #MI_DESIGN]
    b .mas_ret
16: cmp x20, #7
    b.ne 17f
    stp x23, x24, [x19, #MI_AC]
    b .mas_ret
17: cmp x20, #8
    b.ne 18f
    stp x23, x24, [x19, #MI_ASSIGNEE]
    b .mas_ret
18: cmp x20, #9
    b.ne 19f
    mov x0, #0
    mov x1, x23
    mov x2, x24
    add x3, x19, #MI_LABELS
    add x4, x19, #MI_NLABELS
    bl c_md_split_list_lines
    b .mas_ret
19: cmp x20, #10
    b.ne 20f
    mov x0, #1
    mov x1, x23
    mov x2, x24
    add x3, x19, #MI_DEPS
    add x4, x19, #MI_NDEPS
    bl c_md_split_list_lines
    b .mas_ret
20: cmp x20, #11
    b.ne .mas_ret
    stp x23, x24, [x19, #MI_ACTX]

.mas_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// c_parse_markdown(x0 = md_p, x1 = md_n, x2 = MD_ITEM **out_items, x3 = u64 *out_nitems)
// -> 0 ok (may be 0 items if blank file), 1 if non-blank file has 0 "## " headers.
.p2align 2
c_parse_markdown:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = out_items
    // [sp, #104]      = out_nitems
    // [sp, #112]      = MD_ITEM *items
    // [sp, #120]      = nitems
    // [sp, #128]      = items_cap
    // [sp, #136]      = STR *sec_lines
    // [sp, #144]      = sec_nlines
    // [sp, #152]      = sec_cap
    // [sp, #160]      = cur MD_ITEM * (0 if none)
    // [sp, #168]      = sec (0..12)
    // [sp, #176]      = got_imp (0/1)
    // [sp, #184]      = has_non_white (0/1)
    // [sp, #192..207] = STR tmp
    str x2, [sp, #96]
    str x3, [sp, #104]
    str xzr, [sp, #112]
    str xzr, [sp, #120]
    str xzr, [sp, #128]
    str xzr, [sp, #136]
    str xzr, [sp, #144]
    str xzr, [sp, #152]
    str xzr, [sp, #160]
    str xzr, [sp, #168]
    str xzr, [sp, #176]
    str xzr, [sp, #184]

    mov x19, x0                     // cur ptr
    add x20, x0, x1                 // end
.cpm_loop:
    cmp x19, x20
    b.hs .cpm_finish
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x21, x0                     // line_len
    add x22, x19, x21               // next_cur
    cmp x22, x20
    b.hs 1f
    add x22, x22, #1
1:  // Strip single trailing '\r'
    cbz x21, 2f
    sub x9, x21, #1
    ldrb w10, [x19, x9]
    cmp w10, #'\r'
    b.ne 2f
    mov x21, x9
2:  // Track has_non_white
    ldr x9, [sp, #184]
    cbnz x9, 3f
    mov x0, x19
    mov x1, x21
    bl SYM(write_is_blank)
    cbnz x0, 3f
    mov x9, #1
    str x9, [sp, #184]

3:  // Check starts with "## "
    cmp x21, #3
    b.lo 4f
    ldrb w9, [x19]
    cmp w9, #'#'
    b.ne 4f
    ldrb w9, [x19, #1]
    cmp w9, #'#'
    b.ne 4f
    ldrb w9, [x19, #2]
    cmp w9, #' '
    b.ne 4f

    // Flush current item if any
    ldr x0, [sp, #160]
    cbz x0, 31f
    ldr x1, [sp, #168]
    ldr x2, [sp, #136]
    ldr x3, [sp, #144]
    bl c_md_apply_section
31: // Grow items array if needed
    ldr x23, [sp, #120]             // nitems
    ldr x24, [sp, #128]             // cap
    cmp x23, x24
    b.lo 33f
    lsl x25, x24, #1
    cmp x25, #8
    mov x9, #8
    csel x25, x9, x25, lo
    mov x9, #MI_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // new_items
    ldr x1, [sp, #112]
    cbz x23, 32f
    mov x9, #MI_SIZE
    mul x2, x23, x9
    bl c_memcpy
32: str x26, [sp, #112]
    str x25, [sp, #128]
33: ldr x9, [sp, #112]
    mov x10, #MI_SIZE
    madd x27, x23, x10, x9          // &items[nitems]
    add x23, x23, #1
    str x23, [sp, #120]
    str x27, [sp, #160]
    str xzr, [sp, #168]             // sec = 0
    str xzr, [sp, #144]             // sec_nlines = 0
    str xzr, [sp, #176]             // got_imp = 0
    // title = trimmed(line[3..])
    add x0, x19, #3
    sub x1, x21, #3
    add x2, x27, #MI_TITLE
    bl c_trim_utf8
    b .cpm_next

4:  // Check starts with "### "
    cmp x21, #4
    b.lo 5f
    ldrb w9, [x19]
    cmp w9, #'#'
    b.ne 5f
    ldrb w9, [x19, #1]
    cmp w9, #'#'
    b.ne 5f
    ldrb w9, [x19, #2]
    cmp w9, #'#'
    b.ne 5f
    ldrb w9, [x19, #3]
    cmp w9, #' '
    b.ne 5f
    ldr x0, [sp, #160]
    cbz x0, .cpm_next
    ldr x1, [sp, #168]
    ldr x2, [sp, #136]
    ldr x3, [sp, #144]
    bl c_md_apply_section
    str xzr, [sp, #144]
    add x0, x19, #4
    sub x1, x21, #4
    add x2, sp, #192
    bl c_trim_utf8
    ldp x0, x1, [sp, #192]
    add x2, sp, #192
    bl c_lower
    ldp x0, x1, [sp, #192]
    bl c_md_section_of
    str x0, [sp, #168]
    b .cpm_next

5:  // Body line for current item
    ldr x9, [sp, #160]
    cbz x9, .cpm_next
    ldr x10, [sp, #168]             // sec
    cbnz x10, 52f
    ldr x11, [sp, #176]             // got_imp
    cbnz x11, .cpm_next
    mov x0, x19
    mov x1, x21
    bl SYM(write_is_blank)
    cbnz x0, .cpm_next
    mov x9, #1
    str x9, [sp, #176]
52: add x0, sp, #136
    add x1, sp, #144
    add x2, sp, #152
    mov x3, x19
    mov x4, x21
    bl c_md_push_str

.cpm_next:
    mov x19, x22
    b .cpm_loop

.cpm_finish:
    ldr x0, [sp, #160]
    cbz x0, 6f
    ldr x1, [sp, #168]
    ldr x2, [sp, #136]
    ldr x3, [sp, #144]
    bl c_md_apply_section

6:  ldr x23, [sp, #120]             // nitems
    cbnz x23, 7f
    ldr x9, [sp, #184]              // has_non_white
    cbz x9, 8f
    mov x0, #1                      // non-blank with 0 headers -> validation err
    b .cpm_ret

7:  // Precompute MI_STANDIN_KEY and MI_TITLE_KEY (without case) for all items
    ldr x24, [sp, #112]
    mov x25, #0
71: cmp x25, x23
    b.hs 8f
    mov x9, #MI_SIZE
    madd x26, x25, x9, x24
    ldp x0, x1, [x26, #MI_STANDIN]
    cbz x1, 72f
    add x2, sp, #192
    bl c_trim_utf8
    ldp x0, x1, [sp, #192]
    add x2, x26, #MI_STANDIN_KEY
    bl c_lower
72: ldp x0, x1, [x26, #MI_TITLE]
    cbz x1, 73f
    add x2, x26, #MI_TITLE_KEY
    bl c_lower
73: add x25, x25, #1
    b 71b

8:  ldr x9, [sp, #112]
    ldr x10, [sp, #120]
    ldr x11, [sp, #96]
    ldr x12, [sp, #104]
    str x9, [x11]
    str x10, [x12]
    mov x0, #0
.cpm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// c_workset_hash_put(x0 = SET *ws, x1 = idx (0-based)): inserts ws->issues[idx].I_ID into ws->S_HASH.
.p2align 2
c_workset_hash_put:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // ws
    mov x20, x1                     // idx
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x11, x20, x10, x9
    ldp x0, x1, [x11, #I_ID]
    bl SYM(k_hash)
    ldr x9, [x19, #S_HASH_MASK]
    ldr x10, [x19, #S_HASH]
    and x21, x0, x9
1:  ldr w11, [x10, x21, lsl #2]
    cbz w11, 2f
    add x21, x21, #1
    and x21, x21, x9
    b 1b
2:  add w11, w20, #1
    str w11, [x10, x21, lsl #2]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_workset_init(x0 = const SET *orig, x1 = extra_cap, x2 = SET *dst): copies orig into mutable SET with S_HASH.
.p2align 2
c_workset_init:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // orig
    mov x20, x1                     // extra_cap
    mov x21, x2                     // dst
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]

    ldr x22, [x19, #S_COUNT]        // orig_count
    add x23, x22, x20
    add x23, x23, #1                // total_cap
    mov x9, #ISSUE_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [x21, #S_ISSUES]
    cbz x22, 1f
    ldr x1, [x19, #S_ISSUES]
    mov x9, #ISSUE_SIZE
    mul x2, x22, x9
    bl c_memcpy
1:  str x22, [x21, #S_COUNT]

    // Hash table size = next_pow2(max(16, total_cap * 2))
    lsl x9, x23, #1
    mov x24, #16
2:  cmp x24, x9
    b.hs 3f
    lsl x24, x24, #1
    b 2b
3:  sub x9, x24, #1
    str x9, [x21, #S_HASH_MASK]
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [x21, #S_HASH]

    mov x23, #0
4:  cmp x23, x22
    b.hs 5f
    mov x0, x21
    mov x1, x23
    bl c_workset_hash_put
    add x23, x23, #1
    b 4b
5:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_workset_push(x0 = SET *ws, x1 = const ISSUE *iss): appends iss to ws and inserts into S_HASH.
.p2align 2
c_workset_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // ws
    mov x20, x1                     // iss
    ldr x21, [x19, #S_COUNT]
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x21, x10, x9
    mov x1, x20
    mov x2, #ISSUE_SIZE
    bl c_memcpy
    add x9, x21, #1
    str x9, [x19, #S_COUNT]
    mov x0, x19
    mov x1, x21
    bl c_workset_hash_put
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// c_md_key_count(x0 = MD_ITEM *items, x1 = nitems, x2 = use_standin, x3 = key_p, x4 = key_n) -> count.
.p2align 2
c_md_key_count:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2                     // 1 = MI_STANDIN_KEY, 0 = MI_TITLE_KEY
    mov x22, x3
    mov x23, x4
    mov x24, #0                     // cnt
    mov x25, #0                     // i
    cbz x23, 9f
1:  cmp x25, x20
    b.hs 9f
    mov x9, #MI_SIZE
    madd x10, x25, x9, x19
    cbz x21, 2f
    ldp x0, x1, [x10, #MI_STANDIN_KEY]
    b 3f
2:  ldp x0, x1, [x10, #MI_TITLE_KEY]
3:  cbz x1, 4f
    mov x2, x22
    mov x3, x23
    bl c_str_eq
    cbz x0, 4f
    add x24, x24, #1
4:  add x25, x25, #1
    b 1b
9:  mov x0, x24
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_md_lookup_refs(x0 = MD_MADE *made, x1 = nmade, x2 = raw_p, x3 = raw_n, x4 = STR **out_ids) -> match count.
// Exact import_ref_ids: stand-in matches first; if none, title matches.
.p2align 2
c_md_lookup_refs:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = STR key
    // [sp, #96..103] = out_ids
    mov x19, x0                     // made
    mov x20, x1                     // nmade
    str x4, [sp, #96]
    str xzr, [x4]
    cbz x20, .mlr_zero

    mov x0, x2
    mov x1, x3
    add x2, sp, #80
    bl c_trim_utf8
    ldp x0, x1, [sp, #80]
    cbz x1, .mlr_zero
    add x2, sp, #80
    bl c_lower
    ldp x21, x22, [sp, #80]         // key.p, key.n

    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // buf
    mov x24, #0                     // cnt
    // Pass 1: stand-in keys
    mov x25, #0
1:  cmp x25, x20
    b.hs 2f
    mov x9, #MM_SIZE
    madd x26, x25, x9, x19
    ldp x0, x1, [x26, #MM_STANDIN_KEY]
    cbz x1, 15f
    mov x2, x21
    mov x3, x22
    bl c_str_eq
    cbz x0, 15f
    ldp x9, x10, [x26, #MM_ID]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
15: add x25, x25, #1
    b 1b
2:  cbnz x24, 5f
    // Pass 2: title keys
    mov x25, #0
3:  cmp x25, x20
    b.hs 5f
    mov x9, #MM_SIZE
    madd x26, x25, x9, x19
    ldp x0, x1, [x26, #MM_TITLE_KEY]
    cbz x1, 35f
    mov x2, x21
    mov x3, x22
    bl c_str_eq
    cbz x0, 35f
    ldp x9, x10, [x26, #MM_ID]
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
35: add x25, x25, #1
    b 3b
5:  ldr x9, [sp, #96]
    str x23, [x9]
    mov x0, x24
    b .mlr_ret
.mlr_zero:
    mov x0, #0
.mlr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// c_md_is_deferred_parent(x0 = items, x1 = nitems, x2 = made, x3 = nmade, x4 = const STR *p_parent) -> 1 or 0.
.p2align 2
c_md_is_deferred_parent:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR key
    // [sp, #80..87] = STR *dummy
    // [sp, #88..103]= STR raw_parent
    mov x19, x0                     // items
    mov x20, x1                     // nitems
    mov x21, x2                     // made
    mov x22, x3                     // nmade
    ldp x0, x1, [x4]
    cbz x1, 9f
    stp x0, x1, [sp, #88]
    add x2, sp, #64
    bl c_trim_utf8
    ldp x0, x1, [sp, #64]
    cbz x1, 9f
    add x2, sp, #64
    bl c_lower
    ldp x23, x24, [sp, #64]

    // dup in all_standins?
    mov x0, x19
    mov x1, x20
    mov x2, #1
    mov x3, x23
    mov x4, x24
    bl c_md_key_count
    cmp x0, #1
    b.hi 8f
    mov x9, x0                      // standin_cnt (0 or 1)
    str x9, [sp, #80]

    // dup in all_titles?
    mov x0, x19
    mov x1, x20
    mov x2, #0
    mov x3, x23
    mov x4, x24
    bl c_md_key_count
    cmp x0, #1
    b.hi 8f
    ldr x9, [sp, #80]
    orr x9, x9, x0                  // any_in_file
    cbz x9, 9f

    // In file (not dup): deferred iff lookup_count(made, raw) != 1
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [sp, #88]
    add x4, sp, #80
    bl c_md_lookup_refs
    cmp x0, #1
    b.ne 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// c_md_append_id_err(x0 = C_CTX *cc, x1 = rc (1..4), x2 = const ID_RES *res): appends exact br ID error text to CC_WARN.
.p2align 2
c_md_append_id_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // cc
    mov x20, x1                     // rc
    mov x21, x2                     // res
    cmp x20, #1
    b.ne 2f
    ADDR x1, c_e_md_nf
    mov x2, #c_e_md_nf_len
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [x21, #IDR_ID]
    bl c_append_warn
    b 9f
2:  cmp x20, #3
    b.eq 3f
    ADDR x1, c_e_md_amb1
    mov x2, #c_e_md_amb1_len
    ADDR x9, c_e_md_multi_t1
    mov x10, #c_e_md_multi_t1_len
    cmp x20, #4
    csel x1, x9, x1, eq
    csel x2, x10, x2, eq
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [x21, #IDR_ID]
    bl c_append_warn
    mov x0, x19
    ADDR x1, c_e_md_amb2
    mov x2, #c_e_md_amb2_len
    ADDR x9, c_e_md_multi_t2
    mov x10, #c_e_md_multi_t2_len
    cmp x20, #4
    csel x1, x9, x1, eq
    csel x2, x10, x2, eq
    bl c_append_warn
    ldr x22, [x21, #IDR_MATCHES]
    ldr x23, [x21, #IDR_NMATCHES]
    mov x20, #0
21: cmp x20, x23
    b.hs 9f
    cbz x20, 22f
    mov x0, x19
    ADDR x1, c_t_commasp
    mov x2, #2
    bl c_append_warn
22: mov x0, x19
    add x9, x22, x20, lsl #4
    ldp x1, x2, [x9]
    bl c_append_warn
    add x20, x20, #1
    b 21b
3:  ADDR x1, c_e_md_invid
    mov x2, #c_e_md_invid_len
    bl c_append_warn
    mov x0, x19
    ldp x1, x2, [x21, #IDR_ID]
    bl c_append_warn
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// c_md_emit_deps(x0 = C_CTX *cc, x1 = const ISSUE *, x2 = is_dry): the links of a new issue, by target, and else as they were written.
.p2align 2
c_md_emit_deps:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr w22, [x20, #I_NDEPS]
    cbz x22, 9f
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // DEP *[], by target
    mov x24, #0
1:  cmp x24, x22
    b.hs 4f
    ldr x9, [x20, #I_DEPS]
    add x25, x9, x24, lsl #7        // DEP_SIZE
    mov x26, x24
2:  cbz x26, 3f
    sub x9, x26, #1
    ldr x27, [x23, x9, lsl #3]
    add x0, x27, #D_TARGET
    add x1, x25, #D_TARGET
    bl SYM(k_compare)
    cmp x0, #0
    b.le 3f
    str x27, [x23, x26, lsl #3]
    sub x26, x26, #1
    b 2b
3:  str x25, [x23, x26, lsl #3]
    add x24, x24, #1
    b 1b

4:  ADDR x0, c_j_deps
    mov x1, #c_j_deps_len
    bl SYM(out_bytes)
    mov x24, #0
5:  cmp x24, x22
    b.hs 8f
    cbz x24, 6f
    ADDR x0, c_j_comma
    mov x1, #1
    bl SYM(out_bytes)
6:  ldr x25, [x23, x24, lsl #3]
    ADDR x0, c_j_dep_iid
    mov x1, #c_j_dep_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #D_ISSUE_ID]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_tgt
    mov x1, #c_j_dep_tgt_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #D_TARGET]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_type
    mov x1, #c_j_dep_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #D_TYPE]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_cat
    mov x1, #c_j_dep_cat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q
    ADDR x0, c_j_dep_cby
    mov x1, #c_j_dep_cby_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_ACTOR]
    bl SYM(out_quoted)
    ADDR x0, c_j_dep_meta
    mov x1, #c_j_dep_meta_len
    ADDR x9, c_j_rbrace
    mov x10, #1
    cmp x21, #0
    csel x0, x0, x9, eq
    csel x1, x1, x10, eq
    bl SYM(out_bytes)
    add x24, x24, #1
    b 5b
8:  ADDR x0, c_j_rbrack
    mov x1, #1
    bl SYM(out_bytes)
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// c_md_emit_item_json(x0 = C_CTX *cc, x1 = MD_MADE *m, x2 = is_dry): emits one JSON object (no trailing '\n').
.p2align 2
c_md_emit_item_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cc
    mov x20, x1                     // m
    mov x21, x2                     // is_dry
    ldr x22, [x19, #CC_VALS]        // vals
    ldr x23, [x20, #MM_ITEM]        // item
    ldr x24, [x19, #CC_FLAGS]       // flags

    // id, title
    ADDR x0, c_j_id
    mov x1, #c_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #MM_ID]
    bl SYM(out_quoted)

    ADDR x0, c_j_title
    mov x1, #c_j_title_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #MM_TITLE]
    bl SYM(out_quoted)

    // description, design, acceptance_criteria, prerequisites
    ADDR x0, c_j_desc
    mov x1, #c_j_desc_len
    ldp x2, x3, [x23, #MI_DESC]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_design
    mov x1, #c_j_design_len
    ldp x2, x3, [x23, #MI_DESIGN]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_ac
    mov x1, #c_j_ac_len
    ldp x2, x3, [x23, #MI_AC]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_prereq
    mov x1, #c_j_prereq_len
    ldp x2, x3, [x22, #CV_PREREQ]
    mov x4, x21
    bl c_emit_str_opt

    // status, priority, issue_type
    ADDR x0, c_j_status
    mov x1, #c_j_status_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #CV_STATUS_NORM]
    bl SYM(out_quoted)

    ADDR x0, c_j_prio
    mov x1, #c_j_prio_len
    bl SYM(out_bytes)
    ldr x0, [x20, #MM_PRIO]
    bl SYM(out_u64)

    ADDR x0, c_j_type
    mov x1, #c_j_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #MM_TYPE_NORM]
    bl SYM(out_quoted)

    // assignee (item.assignee else CLI assignee), owner
    ldp x2, x3, [x23, #MI_ASSIGNEE]
    cbnz x3, 1f
    ldp x2, x3, [x22, #CV_ASSIGNEE]
1:  ADDR x0, c_j_asgn
    mov x1, #c_j_asgn_len
    mov x4, x21
    bl c_emit_str_opt

    ADDR x0, c_j_owner
    mov x1, #c_j_owner_len
    ldp x2, x3, [x22, #CV_OWNER]
    mov x4, x21
    bl c_emit_str_opt

    // estimated_minutes
    tbz x24, #CB_HAS_EST, 2f
    ADDR x0, c_j_mins
    mov x1, #c_j_mins_len
    bl SYM(out_bytes)
    ldr x0, [x19, #CC_EST]
    bl SYM(out_i64)

2:  // created_at, (NO created_by for -f!), updated_at
    ADDR x0, c_j_cat
    mov x1, #c_j_cat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

    ADDR x0, c_j_uat
    mov x1, #c_j_uat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

    // closed_at if status == "closed"
    ldp x0, x1, [x22, #CV_STATUS_NORM]
    ADDR x2, c_s_closed
    mov x3, #6
    bl c_str_eq
    cbz x0, 3f
    ADDR x0, c_j_clsat
    mov x1, #c_j_clsat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q

3:  // due_at, defer_until
    ldp x2, x3, [x22, #CV_DUE_STR]
    cbz x3, 31f
    ADDR x0, c_j_due
    mov x1, #c_j_due_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #CV_DUE_STR]
    bl SYM(out_quoted)
31: ldp x2, x3, [x22, #CV_DEFER_STR]
    cbz x3, 32f
    ADDR x0, c_j_defer
    mov x1, #c_j_defer_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #CV_DEFER_STR]
    bl SYM(out_quoted)

32: // source_repo, source_repo_path, agent_context
    ADDR x0, c_j_repo
    mov x1, #c_j_repo_len
    ldp x2, x3, [x22, #CV_REPO_NAME]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_repopath
    mov x1, #c_j_repopath_len
    ldp x2, x3, [x22, #CV_REPO_PATH]
    mov x4, #0
    bl c_emit_str_opt

    ADDR x0, c_j_actx
    mov x1, #c_j_actx_len
    ldp x2, x3, [x23, #MI_ACTX]
    mov x4, #0
    bl c_emit_str_opt

    // deleted_at, deleted_by if status == "tombstone"
    ldp x0, x1, [x22, #CV_STATUS_NORM]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 4f
    ADDR x0, c_j_delat
    mov x1, #c_j_delat_len
    bl SYM(out_bytes)
    add x0, x19, #CC_NOW
    bl c_out_date_q
    ADDR x0, c_j_delby
    mov x1, #c_j_delby_len
    ldp x2, x3, [x19, #CC_ACTOR]
    mov x4, #0
    bl c_emit_str_opt

4:  // compaction_level, original_size (!dry), ephemeral
    ADDR x0, c_j_comp
    mov x1, #c_j_comp_len
    bl SYM(out_bytes)
    cbnz x21, 41f
    ADDR x0, c_j_osize
    mov x1, #c_j_osize_len
    bl SYM(out_bytes)
41: tbz x24, #CB_IS_EPHEMERAL, 5f
    ADDR x0, c_j_eph
    mov x1, #c_j_eph_len
    bl SYM(out_bytes)

5:  // labels: sorted for real create, CLI order for dry-run
    ldr x25, [x20, #MM_NLABELS]
    cbz x25, 6f
    ldr x26, [x20, #MM_LABELS]
    cbnz x21, 51f
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x26
    lsl x2, x25, #4
    bl c_memcpy
    mov x0, x23
    mov x1, x25
    bl c_sort_strs
    mov x26, x23
51: ADDR x0, c_j_labels
    mov x1, #c_j_labels_len
    bl SYM(out_bytes)
    mov x23, #0
52: cmp x23, x25
    b.hs 53f
    cbz x23, 525f
    ADDR x0, c_j_comma
    mov x1, #1
    bl SYM(out_bytes)
525:
    add x9, x26, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 52b
53: ADDR x0, c_j_rbrack
    mov x1, #1
    bl SYM(out_bytes)

6:  // dependencies
    mov x0, x19
    ldr x1, [x20, #MM_ISSUE]
    mov x2, x21
    bl c_md_emit_deps

7:  ADDR x0, c_j_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// c_md_resolve_storage_dep(x0 = SET *ws, x1 = STR *pfx, x2 = raw_p, x3 = raw_n, x4 = ID_RES *res)
// -> 0 found (res filled), 1..3 unresolved (id_resolve err in res), 4 several issues have this title (c_resolve_title), NOT_MINE.
.p2align 2
c_md_resolve_storage_dep:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x2
    mov x21, x3
    mov x22, x4
    bl SYM(id_resolve_target)
    cmn x0, #1
    b.eq 9f
    cbz x0, 9f
    mov x4, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl c_resolve_title
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// A link that the second phase of `create --file` found, as `br` keeps it before it writes: ED_SRC is the place of the new issue in made[]
#define ED_SRC          0       // u64
#define ED_TYPE         8       // STR
#define ED_DST          24      // STR
#define ED_SIZE         48

RODATA
TEXT_LIT c_w_md_bulk1,      "warning: bulk dependency import failed ("
TEXT_LIT c_w_md_bulk2,      "); retrying dependencies one by one\n"
TEXT_LIT c_w_md_one1,       "warning: failed to add dependency "
TEXT_LIT c_w_md_one2,       " \xe2\x86\x92 "
TEXT_LIT c_e_md_local,      "Validation failed: depends_on_id: parent-child dependencies must link local issues: "
TEXT_LIT c_e_md_tomb,       "Validation failed: issue_id: cannot add dependency from tombstone issue: "
TEXT_LIT c_e_md_dtomb,      "Validation failed: depends_on_id: cannot depend on tombstone issue: "
TEXT_LIT c_e_md_par0,       "Validation failed: depends_on_id: issue "
TEXT_LIT c_e_md_par1,       " has multiple imported parents: "
TEXT_LIT c_e_md_par2,       " and "
TEXT_LIT c_e_md_par3,       " already has parent "
TEXT_LIT c_e_md_par4,       "; clear or replace the existing parent before adding "
TEXT_LIT c_e_md_cyc,        "Cycle detected in dependencies: "
TEXT

// c_md_links(x0 = SET *ws, x1 = C_CTX *cc, x2 = MD_MADE *made, x3 = nmade, x4 = edges, x5 = how many, at least one)
// -> x0 = how many of them are written, x1 = these, in their order. NOT_MINE when unsure.
// As `br` (sqlite.rs, add_dependencies_bulk_for_import): all links at once, and when one of them can't be, a warning, and then each
// by itself, with a warning for each that is dropped (CC_IMPORT_FAIL). The new issues are the last nmade of ws. There they get the links.
.p2align 2
c_md_links:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = place of made[0] in ws
    // [sp, #104]      = u32 *: how many links each new issue had before (its --parent)
    // [sp, #112]      = 1 when each link is tried by itself
    // [sp, #120]      = 1 when a link was dropped
    // [sp, #128..143] = STR why
    // [sp, #144]      = ISSUE * in ws
    // [sp, #152]      = its place
    // [sp, #160..255] = STR parts[6]
    // [sp, #256]      = k
    // [sp, #264]      = 1 when the target is external:
    // [sp, #272]      = DEP *
    // [sp, #280]      = kind
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x24, x5
    ldr x9, [x19, #S_COUNT]
    sub x9, x9, x22
    str x9, [sp, #96]
    stp xzr, xzr, [sp, #112]

    // Room for the links of each new issue
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    str x0, [sp, #104]
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // u32 *: links that are asked for
    mov x9, #0
1:  cmp x9, x24
    b.hs 2f
    mov x10, #ED_SIZE
    madd x10, x9, x10, x23
    ldr x11, [x10, #ED_SRC]
    ldr w12, [x25, x11, lsl #2]
    add w12, w12, #1
    str w12, [x25, x11, lsl #2]
    add x9, x9, #1
    b 1b
2:  mov x27, #0
3:  cmp x27, x22
    b.hs 5f
    ldr x9, [sp, #96]
    add x9, x9, x27
    mov x10, #ISSUE_SIZE
    ldr x11, [x19, #S_ISSUES]
    madd x28, x9, x10, x11
    ldr w9, [x28, #I_NDEPS]
    ldr x10, [sp, #104]
    str w9, [x10, x27, lsl #2]
    ldr w10, [x25, x27, lsl #2]
    cbz x10, 4f
    add x0, x9, x10
    lsl x0, x0, #7                  // DEP_SIZE
    bl SYM(arena_alloc)
    mov x26, x0
    ldr x1, [x28, #I_DEPS]
    ldr w2, [x28, #I_NDEPS]
    lsl x2, x2, #7
    bl c_memcpy
    str x26, [x28, #I_DEPS]
4:  add x27, x27, #1
    b 3b

5:  mov x9, #ED_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x25, x0                     // the links that are written

10: // One way through all links
    mov x26, #0                     // how many are written
    mov x27, #0
11: cmp x27, x24
    b.hs 50f
    mov x9, #ED_SIZE
    madd x28, x27, x9, x23          // the link
    ldr x10, [x28, #ED_SRC]
    ldr x9, [sp, #96]
    add x9, x9, x10
    str x9, [sp, #152]
    mov x11, #ISSUE_SIZE
    ldr x12, [x19, #S_ISSUES]
    madd x9, x9, x11, x12
    str x9, [sp, #144]

    // A parent is an issue of this tracker
    ldp x0, x1, [x28, #ED_DST]
    bl SYM(id_is_external)
    str x0, [sp, #264]
    cbz x0, 20f
    ldp x0, x1, [x28, #ED_TYPE]
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbz x0, 20f
    ADDR x9, c_e_md_local
    mov x10, #c_e_md_local_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [sp, #176]
    mov x1, #2
    b 40f

20: ldr x9, [sp, #144]
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 21f
    ADDR x9, c_e_md_tomb
    mov x10, #c_e_md_tomb_len
    stp x9, x10, [sp, #160]
    ldr x9, [sp, #144]
    ldp x9, x10, [x9, #I_ID]
    stp x9, x10, [sp, #176]
    mov x1, #2
    b 40f

21: // .. nor to one
    ldr x9, [sp, #264]
    cbnz x9, 215f
    mov x0, x19
    ldp x1, x2, [x28, #ED_DST]
    bl SYM(set_find)
    tbnz x0, #63, 90f
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x0, x10, x9
    mov x1, #I_STATUS
    add x2, sp, #128
    bl SYM(issue_text)
    cbnz x0, 90f
    ldp x0, x1, [sp, #128]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 215f
    ADDR x9, c_e_md_dtomb
    mov x10, #c_e_md_dtomb_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [sp, #176]
    mov x1, #2
    b 40f

215:
    // The same link is there already: nothing to do
    str xzr, [sp, #256]
22: ldr x9, [sp, #144]
    ldr x10, [sp, #256]
    ldr w11, [x9, #I_NDEPS]
    cmp x10, x11
    b.hs 30f
    ldr x9, [x9, #I_DEPS]
    add x9, x9, x10, lsl #7
    str x9, [sp, #272]
    ldp x0, x1, [x9, #D_TYPE]
    ldp x2, x3, [x28, #ED_TYPE]
    bl c_str_eq
    cbz x0, 23f
    ldr x9, [sp, #272]
    ldp x0, x1, [x9, #D_TARGET]
    ldp x2, x3, [x28, #ED_DST]
    bl c_str_eq
    cbnz x0, 49f
23: ldr x10, [sp, #256]
    add x10, x10, #1
    str x10, [sp, #256]
    b 22b

30: // One parent only. There is at most one here.
    ldp x0, x1, [x28, #ED_TYPE]
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbz x0, 45f
    str xzr, [sp, #256]
31: ldr x9, [sp, #144]
    ldr x10, [sp, #256]
    ldr w11, [x9, #I_NDEPS]
    cmp x10, x11
    b.hs 45f
    ldr x9, [x9, #I_DEPS]
    add x9, x9, x10, lsl #7
    str x9, [sp, #272]
    ldp x0, x1, [x9, #D_TYPE]
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbnz x0, 32f
    ldr x10, [sp, #256]
    add x10, x10, #1
    str x10, [sp, #256]
    b 31b
32: ADDR x9, c_e_md_par0
    mov x10, #c_e_md_par0_len
    stp x9, x10, [sp, #160]
    ldr x9, [sp, #144]
    ldp x9, x10, [x9, #I_ID]
    stp x9, x10, [sp, #176]
    ADDR x9, c_e_md_par3
    mov x10, #c_e_md_par3_len
    stp x9, x10, [sp, #192]
    ldr x9, [sp, #272]
    ldp x9, x10, [x9, #D_TARGET]
    stp x9, x10, [sp, #208]
    ADDR x9, c_e_md_par4
    mov x10, #c_e_md_par4_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [sp, #240]
    mov x1, #6
    ldr x9, [sp, #112]
    cbnz x9, 40f
    ldr x9, [sp, #104]              // all at once: is the other one from this file, too?
    ldr x10, [x28, #ED_SRC]
    ldr w9, [x9, x10, lsl #2]
    ldr x10, [sp, #256]
    cmp x10, x9
    b.lo 40f
    ADDR x9, c_e_md_par1
    mov x10, #c_e_md_par1_len
    stp x9, x10, [sp, #192]
    ADDR x9, c_e_md_par2
    mov x10, #c_e_md_par2_len
    stp x9, x10, [sp, #224]
    b 40f

45: // By itself: does it close a ring? A parent waits for its children, and any other link's issue for the target.
    ldr x9, [sp, #112]
    cbz x9, 47f
    ldr x9, [sp, #264]
    cbnz x9, 47f
    ldp x0, x1, [x28, #ED_TYPE]
    bl SYM(link_kind)
    cbz x0, 47f
    str x0, [sp, #280]
    mov x0, x19
    ldp x1, x2, [x28, #ED_DST]
    bl SYM(set_find)
    tbnz x0, #63, 90f
    ldr x9, [sp, #280]
    ldr x10, [sp, #152]
    cmp x9, #2
    csel x1, x10, x0, eq
    csel x2, x0, x10, eq
    mov x0, x19
    mov x3, #500
    bl c_is_reached
    cbz x0, 47f
    ADDR x9, c_e_md_cyc
    mov x10, #c_e_md_cyc_len
    stp x9, x10, [sp, #160]
    ADDR x9, c_e_cyc1
    mov x10, #c_e_cyc1_len
    stp x9, x10, [sp, #176]
    ldr x9, [sp, #144]
    ldp x9, x10, [x9, #I_ID]
    stp x9, x10, [sp, #192]
    ADDR x9, c_e_cyc2
    mov x10, #c_e_cyc2_len
    stp x9, x10, [sp, #208]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [sp, #224]
    ADDR x9, c_e_cyc3
    mov x10, #c_e_cyc3_len
    stp x9, x10, [sp, #240]
    mov x1, #6
    b 40f

47: // It is taken: behind the links that the issue has
    ldr x9, [sp, #144]
    ldr w10, [x9, #I_NDEPS]
    ldr x11, [x9, #I_DEPS]
    add x11, x11, x10, lsl #7
    add w10, w10, #1
    str w10, [x9, #I_NDEPS]
    ldp x9, x10, [x9, #I_ID]
    stp x9, x10, [x11, #D_ISSUE_ID]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [x11, #D_TARGET]
    ldp x9, x10, [x28, #ED_TYPE]
    stp x9, x10, [x11, #D_TYPE]
    ldr x9, [x20, #CC_VALS]
    ldp x9, x10, [x9, #CV_NOW_STR]
    stp x9, x10, [x11, #D_CREATED_AT]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x11, #D_CREATED_BY]
    ADDR x9, c_s_empty_obj
    mov x10, #2
    stp x9, x10, [x11, #D_METADATA]
    stp xzr, xzr, [x11, #D_THREAD]
    ldr x9, [x20, #CC_NOW]
    ldr w10, [x20, #(CC_NOW + 8)]
    str x9, [x11, #D_CREATED_SEC]
    str w10, [x11, #D_CREATED_NS]
    mov x9, #ED_SIZE
    madd x11, x26, x9, x25
    ldr x9, [x28, #ED_SRC]
    str x9, [x11, #ED_SRC]
    ldp x9, x10, [x28, #ED_TYPE]
    stp x9, x10, [x11, #ED_TYPE]
    ldp x9, x10, [x28, #ED_DST]
    stp x9, x10, [x11, #ED_DST]
    add x26, x26, #1
49: add x27, x27, #1
    b 11b

40: // It can't be: x1 texts say why
    add x0, sp, #160
    add x2, sp, #128
    bl c_cat
    ldr x9, [sp, #112]
    cbnz x9, 42f

41: // Not all at once. Then each by itself, from what was there before.
    mov x0, x20
    ADDR x1, c_w_md_bulk1
    mov x2, #c_w_md_bulk1_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #128]
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_w_md_bulk2
    mov x2, #c_w_md_bulk2_len
    bl c_append_warn
    mov x9, #1
    str x9, [sp, #112]
    mov x9, #0
    ldr x10, [sp, #96]
    mov x11, #ISSUE_SIZE
    ldr x12, [x19, #S_ISSUES]
    madd x10, x10, x11, x12
    ldr x11, [sp, #104]
415:
    cmp x9, x22
    b.hs 10b
    ldr w12, [x11, x9, lsl #2]
    str w12, [x10, #I_NDEPS]
    add x10, x10, #ISSUE_SIZE
    add x9, x9, #1
    b 415b

42: mov x9, #1
    str x9, [sp, #120]
    mov x0, x20
    ADDR x1, c_w_md_one1
    mov x2, #c_w_md_one1_len
    bl c_append_warn
    ldr x9, [sp, #144]
    ldp x1, x2, [x9, #I_ID]
    mov x0, x20
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_one2
    mov x2, #c_w_md_one2_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x28, #ED_DST]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #128]
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 49b

50: // All links seen. Together they may close a ring.
    ldr x9, [sp, #112]
    cbnz x9, 55f
    mov x0, x19
    add x1, sp, #176
    bl SYM(dep_cycle_witness)
    cbz x0, 55f
    ADDR x9, c_e_md_cyc
    mov x10, #c_e_md_cyc_len
    stp x9, x10, [sp, #160]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #128
    bl c_cat
    b 41b

55: ldr x9, [sp, #120]
    cbz x9, 56f
    str x9, [x20, #CC_IMPORT_FAIL]
56: mov x0, x26
    mov x1, x25
    b 99f
90: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// c_import_cb(x0 = WRITE_CTX *wc, x1 = C_CTX *cc):
// write_run callback for `br create -f FILE` (S31.9).
.p2align 2
c_import_cb:
    sub sp, sp, #704
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #624..687] = STR attr4[4] (64B)
    // [sp, #96..111]  = STR tmp1 / md
    // [sp, #112..127] = STR tmp2 / err_msg
    // [sp, #128..143] = STR eff_pfx
    // [sp, #144..159] = STR pfx_for_resolve
    // [sp, #160..207] = ID_RES (48B)
    // [sp, #208..319] = ID_SPEC (112B)
    // [sp, #320..383] = SET work_set (64B)
    // [sp, #384]      = MD_ITEM *items
    // [sp, #392]      = nitems
    // [sp, #400]      = MD_MADE *made
    // [sp, #408]      = nmade
    // [sp, #416]      = is_dry
    // [sp, #424]      = work_count (for id_size_for)
    // [sp, #432..447] = STR cur_inl_parent (Phase 1) / dep_kind (Phase 2)
    // [sp, #448..463] = STR cur_def_parent (Phase 1) / dep_id (Phase 2)
    // [sp, #464..479] = STR cur_type_norm
    // [sp, #480]      = cur_prio
    // [sp, #488]      = STR *ref_ids
    // [sp, #496..511] = STR cur_out_id
    // [sp, #512]      = cur_item_idx
    // [sp, #520]      = how many links phase 2 found, and then how many are written
    // [sp, #528]      = any_p2_failed
    // [sp, #536]      = ISSUE *iss
    // [sp, #688]      = these links (ED_*)
    mov x19, x0                     // wc
    mov x20, x1                     // cc
    ldr x21, [x20, #CC_VALS]        // vals
    ldr x22, [x20, #CC_FLAGS]       // flags

    ubfx x9, x22, #CB_IS_DRY, #1
    str x9, [sp, #416]
    cbz x19, 05f                    // WRF_ARGS

    // Copy clock & actor, format NOW
    ldp x9, x10, [x19, #WC_CH_NOW]
    stp x9, x10, [x20, #CC_NOW]
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x20, #CC_ACTOR]
    add x0, x20, #CC_NOW
    add x1, x21, #CV_NOW_STR
    bl SYM(write_date_str)

    // 0. Load & validate policy.yaml (unknown-key warning; refuse strict/capacity bulk imports conservatively)
    str xzr, [x20, #CC_POLICY]
    add x0, x20, #CC_SETUP
    add x1, x20, #CC_POLICY
    bl SYM(policy_load)
    cbnz x0, .cic_ret
    ldr x26, [x20, #CC_POLICY]
    cbz x26, 05f
    mov x0, x26
    bl SYM(policy_is_strict)
    cbnz x0, .cic_nm
    mov x0, x26
    bl SYM(policy_has_capacity)
    cbnz x0, .cic_nm
05:

    // 1. Conflict checks: title and --external-ref
    tbz x22, #CB_HAS_TITLE, 1f
    ADDR x0, c_f_file
    ADDR x1, c_e_md_title_comb
    mov x2, #c_e_md_title_comb_len
    bl SYM(error_validation)
    b .cic_ret
1:  tbz x22, #CB_HAS_EXT_REF, 2f
    ADDR x0, c_f_ext_ref
    ADDR x1, c_e_md_extref
    mov x2, #c_e_md_extref_len
    bl SYM(error_validation)
    b .cic_ret

2:  // 2. Read & validate markdown file
    ldp x0, x1, [x21, #CV_IMPORT_FILE]
    add x2, sp, #96                 // md
    add x3, sp, #112                // err_msg
    bl c_read_markdown_file
    cmn x0, #1
    b.eq .cic_nm
    cbz x0, 21f
    ADDR x0, c_f_file
    ldp x1, x2, [sp, #112]
    bl SYM(error_validation)
    b .cic_ret

21: // Parse markdown into MD_ITEM[]
    ldp x0, x1, [sp, #96]
    add x2, sp, #384                // items
    add x3, sp, #392                // nitems
    bl c_parse_markdown
    cbz x0, 22f
    ADDR x0, c_f_file
    ADDR x1, c_e_md_no_hdr
    mov x2, #c_e_md_no_hdr_len
    bl SYM(error_validation)
    b .cic_ret

22: cbnz x19, 225f
    ldr x9, [sp, #392]
    cbz x9, 23f
    mov x0, #0
    b .cic_ret
225:
    // 3. Load creation config (4-layer + DB config table)
    mov x0, x20
    ldr x1, [x19, #WC_CH_DB]
    bl c_load_creation_config
    cbnz x0, .cic_ret
    ldr x22, [x20, #CC_FLAGS]

23: // 4. Empty / whitespace-only markdown file -> 0 issues, no writes, exit 0!
    ldr x9, [sp, #392]
    cbnz x9, 24f
    mov x9, #1
    str x9, [x20, #CC_IMPORT_EMPTY]
    mov x0, #-2
    cbz x19, .cic_ret
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .cic_ret

24: // 5. Parse CLI --due and --defer
    tbz x22, #CB_HAS_DUE, 25f
    ldp x0, x1, [x21, #CV_DUE_RAW]
    bl SYM(write_is_blank)
    cbnz x0, 25f
    ldp x0, x1, [x21, #CV_DUE_RAW]
    add x2, x20, #CC_NOW
    mov x3, #0
    add x4, x20, #CC_DUE_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 245f
    ADDR x1, c_f_date
    add x2, x20, #CC_DUE_DATE
    bl SYM(date_emit_error)
    b .cic_ret
245:
    add x0, x20, #CC_DUE_DATE
    add x1, x21, #CV_DUE_STR
    bl SYM(write_date_str)

25: tbz x22, #CB_HAS_DEFER, 26f
    ldp x0, x1, [x21, #CV_DEFER_RAW]
    bl SYM(write_is_blank)
    cbnz x0, 26f
    ldp x0, x1, [x21, #CV_DEFER_RAW]
    add x2, x20, #CC_NOW
    mov x3, #0
    add x4, x20, #CC_DEFER_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 255f
    ADDR x1, c_f_date
    add x2, x20, #CC_DEFER_DATE
    bl SYM(date_emit_error)
    b .cic_ret
255:
    add x0, x20, #CC_DEFER_DATE
    add x1, x21, #CV_DEFER_STR
    bl SYM(write_date_str)

26: // 6. Normalize CLI status (default "open")
    tbz x22, #CB_HAS_STATUS, 261f
    ldp x0, x1, [x21, #CV_STATUS_RAW]
    add x2, x21, #CV_STATUS_NORM
    bl c_norm_status
    cbnz x0, .cic_nm
    b 262f
261:
    ADDR x9, c_s_open
    mov x10, #4
    stp x9, x10, [x21, #CV_STATUS_NORM]

262: // 7. Resolve effective prefix (4-layer normalized via id_prefix_make > DB config > first non-tombstone)
    bl SYM(setup_has_configured_prefix)
    cbz x0, 267f
    ldp x0, x1, [x20, #(CC_SETUP + SU_PREFIX)]
    add x2, sp, #128
    bl SYM(id_prefix_make)
    ldr x9, [sp, #136]
    cbnz x9, 269f
    b .cic_nm
267:
    tbz x22, #CB_HAS_DB_PREFIX, 268f
    ldp x0, x1, [x21, #CV_DB_PREFIX]
    add x2, sp, #128
    bl SYM(id_prefix_make)
    ldr x9, [sp, #136]
    cbnz x9, 269f
    b .cic_nm
268:
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 2681f
    add x0, x20, #CC_SETUP
    add x1, sp, #128
    bl SYM(id_prefix_of_file)
    cbnz x0, .cic_nm
    b 269f
2681:
    stp xzr, xzr, [sp, #160]        // empty settings STR
    mov x2, #0
    ldr w9, [x20, #(CC_SETUP + SU_HAS_JSONL)]
    cbz w9, 2682f
    ldr x0, [x20, #(CC_SETUP + SU_JSONL)]
    add x1, sp, #176
    bl SYM(file_map)
    tbnz x0, #63, .cic_nm
    add x2, sp, #176
2682:
    add x0, sp, #160
    ldr x1, [x20, #(CC_SETUP + SU_DIR)]
    add x3, sp, #128
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .cic_nm
269:
    ldp x9, x10, [sp, #128]
    cbnz x10, 270f
    ADDR x9, c_s_br
    mov x10, #2
270:
    stp x9, x10, [sp, #144]         // pfx_for_resolve

    // 8. Initialize mutable work_set and MD_MADE[nitems]
    ldr x0, [x19, #WC_SET]
    ldr x1, [sp, #392]
    add x2, sp, #320
    bl c_workset_init
    ldr x9, [sp, #(320 + S_COUNT)]
    str x9, [sp, #424]              // work_count

    ldr x9, [sp, #392]
    mov x10, #MM_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    str x0, [sp, #400]              // made
    str xzr, [sp, #408]             // nmade = 0

    // ========================================================================
    // Phase 1: validate & prepare each parsed markdown item in memory
    // ========================================================================
    str xzr, [sp, #512]             // cur_item_idx = 0
.cic_p1_loop:
    ldr x23, [sp, #512]
    ldr x9, [sp, #392]
    cmp x23, x9
    b.hs .cic_p1_done
    ldr x10, [sp, #384]
    mov x11, #MI_SIZE
    madd x24, x23, x11, x10         // MD_ITEM *p

    // 1a. Empty title check
    ldp x0, x1, [x24, #MI_TITLE]
    cbnz x1, 30f
    mov x0, x20
    ADDR x1, c_e_md_fail_empty
    mov x2, #c_e_md_fail_empty_len
    bl c_append_warn
    b .cic_p1_next

30: // 1b. Parent resolution (inline vs deferred vs unresolved)
    stp xzr, xzr, [sp, #432]        // cur_inl_parent = empty
    stp xzr, xzr, [sp, #448]        // cur_def_parent = empty
    ldp x25, x26, [x24, #MI_PARENT] // p.parent
    mov x27, #1                     // is_from_item = 1
    cbnz x26, 301f
    mov x27, #0
    tbz x22, #CB_HAS_PARENT, 31f
    ldp x25, x26, [x21, #CV_PARENT_RAW]
    cbz x26, 31f
301:
    // If p.parent came from item, check is_deferred_parent
    cbz x27, 302f
    ldr x0, [sp, #384]
    ldr x1, [sp, #392]
    ldr x2, [sp, #400]
    ldr x3, [sp, #408]
    add x4, x24, #MI_PARENT
    bl c_md_is_deferred_parent
    cbz x0, 302f
    stp x25, x26, [sp, #448]        // deferred to Phase 2!
    b 31f
302:
    // Check lookup_refs among already-made items
    ldr x0, [sp, #400]
    ldr x1, [sp, #408]
    mov x2, x25
    mov x3, x26
    add x4, sp, #488
    bl c_md_lookup_refs
    cmp x0, #1
    b.ne 305f
    // Matched a previously created item!
    ldr x9, [sp, #488]
    ldp x25, x26, [x9]              // made_id
    ldr x10, [sp, #416]             // is_dry?
    cbz x10, 303f
    // Dry-run cannot create child of just-dry-created item!
    mov x0, x20
    ADDR x1, c_e_md_fail_cr
    mov x2, #c_e_md_fail_cr_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x24, #MI_TITLE]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_e_md_nf
    mov x2, #c_e_md_nf_len
    bl c_append_warn
    mov x0, x20
    mov x1, x25
    mov x2, x26
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b .cic_p1_next
303:
    stp x25, x26, [sp, #432]        // cur_inl_parent
    b 31f

305: // Resolve against work_set via id_resolve
    add x0, sp, #320                // work_set
    add x1, sp, #144                // pfx_for_resolve
    mov x2, x25
    mov x3, x26
    add x4, sp, #160                // ID_RES
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .cic_nm
    cbz x0, 306f
    // Unresolved parent -> warn & skip item
    mov x27, x0                     // rc
    mov x0, x20
    ADDR x1, c_e_md_fail_par
    mov x2, #c_e_md_fail_par_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x24, #MI_TITLE]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x20
    mov x1, x27
    add x2, sp, #160
    bl c_md_append_id_err
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b .cic_p1_next
306:
    // Reject tombstone parent (real create fails; dry-run check -> conservative NOT_MINE if tombstone parent in -f)
    ldr x27, [sp, #(160 + IDR_INDEX)]
    ldr x9, [sp, #(320 + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x0, x27, x10, x9
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .cic_nm
    ldp x0, x1, [sp, #96]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbnz x0, .cic_nm
    ldp x9, x10, [sp, #(160 + IDR_ID)]
    stp x9, x10, [sp, #432]

31: // 1c. Priority (p.priority else CC_DEF_PRIO)
    ldr x9, [x20, #CC_DEF_PRIO]
    str x9, [sp, #480]
    ldp x0, x1, [x24, #MI_PRIO]
    cbz x1, 32f
    add x2, sp, #480
    add x3, sp, #96                 // bad_val
    bl c_parse_priority
    cmn x0, #1
    b.eq .cic_nm
    cbz x0, 32f
    mov x0, x20
    ADDR x1, c_e_md_fail_cr
    mov x2, #c_e_md_fail_cr_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x24, #MI_TITLE]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_e_md_invpr
    mov x2, #c_e_md_invpr_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #96]
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b .cic_p1_next

32: // 1d. Type (p.type else CV_DEF_TYPE)
    ldp x9, x10, [x21, #CV_DEF_TYPE]
    stp x9, x10, [sp, #464]
    ldp x0, x1, [x24, #MI_TYPE]
    cbz x1, 34f
    add x2, sp, #464
    bl SYM(policy_uni_lower)

34: // 1f. Generate ID (child ID if cur_inl_parent, else hash ID with empty actor!)
    ldp x2, x3, [sp, #432]
    cbz x3, 341f
    add x0, sp, #320                // work_set
    ldr x1, [x19, #WC_CH_DB]
    add x4, sp, #496                // cur_out_id
    bl SYM(id_make_child)
    cbnz x0, .cic_nm
    b 35f

341:
    add x26, sp, #208               // ID_SPEC
    mov x9, #0
342:
    str xzr, [x26, x9]
    add x9, x9, #8
    cmp x9, #IDS_SIZE
    b.lo 342b
    ldp x9, x10, [sp, #128]         // eff_pfx
    cbz x10, .cic_nm
    stp x9, x10, [x26, #IDS_PREFIX]
    mov x9, #IDS_FLAG_RAW_PREFIX
    str x9, [x26, #IDS_FLAGS]
    ldp x9, x10, [x24, #MI_TITLE]
    stp x9, x10, [x26, #IDS_TITLE]
    ldp x9, x10, [x24, #MI_DESC]
    stp x9, x10, [x26, #IDS_DESC]
    // IDS_ACTOR stays {0, 0} (import_seed uses empty actor!)
    ldp x9, x10, [x20, #CC_NOW]
    stp x9, x10, [x26, #IDS_NOW]
    add x0, sp, #320                // work_set
    bl c_non_wisp_count
    mov x1, x20
    bl c_optimal_hash_len
    cmn x0, #1
    b.eq .cic_nm
    str w0, [x26, #IDS_MIN_LEN]
    ldr w9, [x20, #CC_MAX_LEN]
    str w9, [x26, #IDS_MAX_LEN]
    add x0, sp, #320
    mov x1, x26
    add x2, sp, #496
    bl SYM(id_make_hash)
    cbnz x0, .cic_nm

35: // 1g. Build ISSUE struct in arena (I_CREATED_BY stays {0,0} for -f!)
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // ISSUE *iss
    ldp x9, x10, [sp, #496]
    stp x9, x10, [x25, #I_ID]
    ldp x9, x10, [x24, #MI_TITLE]
    stp x9, x10, [x25, #I_TITLE]
    ldp x9, x10, [x24, #MI_DESC]
    stp x9, x10, [x25, #I_DESCRIPTION]
    ldp x9, x10, [x24, #MI_DESIGN]
    stp x9, x10, [x25, #I_DESIGN]
    ldp x9, x10, [x24, #MI_AC]
    stp x9, x10, [x25, #I_ACCEPTANCE]
    ldp x9, x10, [x21, #CV_PREREQ]
    stp x9, x10, [x25, #I_PREREQUISITES]
    ldp x9, x10, [x21, #CV_STATUS_NORM]
    stp x9, x10, [x25, #I_STATUS]
    ldp x9, x10, [sp, #464]
    stp x9, x10, [x25, #I_TYPE]
    ldp x9, x10, [x24, #MI_ASSIGNEE]
    cbnz x10, 361f
    ldp x9, x10, [x21, #CV_ASSIGNEE]
361:
    stp x9, x10, [x25, #I_ASSIGNEE]
    ldp x9, x10, [x21, #CV_OWNER]
    stp x9, x10, [x25, #I_OWNER]
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x25, #I_CREATED_AT]
    stp x9, x10, [x25, #I_UPDATED_AT]
    ldp x9, x10, [x21, #CV_DUE_STR]
    stp x9, x10, [x25, #I_DUE_AT]
    ldp x9, x10, [x21, #CV_DEFER_STR]
    stp x9, x10, [x25, #I_DEFER_UNTIL]
    ldp x9, x10, [x21, #CV_REPO_NAME]
    stp x9, x10, [x25, #I_SOURCE_REPO]
    ldp x9, x10, [x21, #CV_REPO_PATH]
    stp x9, x10, [x25, #I_SOURCE_REPO_PATH]
    ldp x9, x10, [x24, #MI_ACTX]
    stp x9, x10, [x25, #I_AGENT_CONTEXT]

    // closed_at / deleted_at+deleted_by / bits / priority / minutes / numeric dates
    mov w26, #0
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_closed
    mov x3, #6
    bl c_str_eq
    cbz x0, 362f
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x25, #I_CLOSED_AT]
    orr w26, w26, #IB_TERMINAL
    b 363f
362:
    ldp x0, x1, [x21, #CV_STATUS_NORM]
    ADDR x2, c_s_tombstone
    mov x3, #9
    bl c_str_eq
    cbz x0, 363f
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x25, #I_DELETED_AT]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x25, #I_DELETED_BY]
    orr w26, w26, #IB_TERMINAL
363:
    ldr w9, [sp, #480]
    str w9, [x25, #I_PRIORITY]
    tbz x22, #CB_IS_EPHEMERAL, 3635f
    orr w26, w26, #IB_WISP
3635:
    tbz x22, #CB_HAS_EST, 364f
    orr w26, w26, #IB_MINUTES
    ldr x9, [x20, #CC_EST]
    str x9, [x25, #I_MINUTES]
364:
    str w26, [x25, #I_BITS]
    ldr x9, [x20, #CC_NOW]
    ldr w10, [x20, #(CC_NOW + 8)]
    str x9, [x25, #I_CREATED_SEC]
    str x9, [x25, #I_UPDATED_SEC]
    str w10, [x25, #I_CREATED_NS]
    str w10, [x25, #I_UPDATED_NS]
    mov x9, #1
    lsl x9, x9, #63
    ldr x10, [x21, #(CV_DEFER_STR + 8)]
    cbz x10, 365f
    ldr x9, [x20, #CC_DEFER_DATE]
365:
    str x9, [x25, #I_DEFER_SEC]
    str x25, [sp, #536]

    // The issue as a whole, still without its labels and links
    mov x0, #(VE_MOST * VE_SIZE)
    bl SYM(arena_alloc)
    mov x26, x0
    mov x0, x25
    mov x1, x26
    mov x2, #0
    bl c_whole
    cbz x0, 37f
    mov x3, x0
    mov x2, x26
.cic_p1_bad:
    mov x0, x20
    add x1, x24, #MI_TITLE
    bl c_page_bad
    b .cic_p1_next

37: // 1h. Labels: p.labels ++ cli_labels -> warn & skip invalid, dedup preserving order
    ldr x25, [x24, #MI_NLABELS]
    ldr x26, [x20, #CC_NRAW_LABELS]
    add x9, x25, x26                // max_lbls
    mov x27, #0                     // valid_arr
    mov x28, #0                     // nvalid
    cbz x9, 36f
    lsl x0, x9, #4
    bl SYM(arena_alloc)
    mov x27, x0

    // Loop over k = 0 .. (p.nlabels + cli.nlabels - 1)
    mov x23, #0
351:
    add x9, x25, x26
    cmp x23, x9
    b.hs 359f
    cmp x23, x25
    b.hs 352f
    ldr x10, [x24, #MI_LABELS]
    add x11, x10, x23, lsl #4
    b 353f
352:
    sub x12, x23, x25
    ldr x10, [x20, #CC_RAW_LABELS]
    add x11, x10, x12, lsl #4
353:
    ldp x0, x1, [x11]
    add x2, sp, #96
    bl c_trim_utf8
    ldp x9, x10, [sp, #96]
    cbz x10, 358f
    mov x0, x9
    mov x1, x10
    bl c_check_label
    cbz x0, 355f
    // Invalid label -> warn & skip!
    str x0, [sp, #568]
    mov x0, x20
    ADDR x1, c_w_md_lbl1
    mov x2, #c_w_md_lbl1_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #96]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #496]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    ldr x9, [sp, #568]
    ADDR x1, c_e_lbl_50
    mov x2, #c_e_lbl_50_len
    cmp x9, #2
    b.eq 354f
    ADDR x1, c_e_lbl_chars
    mov x2, #c_e_lbl_chars_len
354:
    mov x0, x20
    bl c_append_warn
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 358f
355:
    // Dedup against valid_arr[0..nvalid)
    mov x9, #0
356:
    cmp x9, x28
    b.hs 357f
    str x9, [sp, #568]
    add x10, x27, x9, lsl #4
    ldp x0, x1, [x10]
    ldp x2, x3, [sp, #96]
    bl c_str_eq
    ldr x9, [sp, #568]
    cbnz x0, 358f
    add x9, x9, #1
    b 356b
357:
    ldp x9, x10, [sp, #96]
    add x11, x27, x28, lsl #4
    stp x9, x10, [x11]
    add x28, x28, #1
358:
    add x23, x23, #1
    b 351b
359:
    cmp x28, #64
    b.ls 36f
    ldr x9, [sp, #416]
    cbnz x9, 36f                    // --dry-run doesn't look at them again
    mov x0, #VE_SIZE
    bl SYM(arena_alloc)
    mov x2, x0
    ADDR x9, c_f_labels
    ADDR x10, c_e_lbl_64
    mov x11, #c_e_lbl_64_len
    str x9, [x2, #VE_FIELD]
    stp x10, x11, [x2, #VE_MSG]
    mov x3, #1
    b .cic_p1_bad

36: ldr x25, [sp, #536]
    str x27, [x25, #I_LABELS]
    str w28, [x25, #I_NLABELS]

    // Inline parent DEP (if any)
    ldp x9, x10, [sp, #432]
    cbz x10, 366f
    mov x0, #DEP_SIZE
    bl SYM(arena_alloc)
    str x0, [x25, #I_DEPS]
    mov w9, #1
    str w9, [x25, #I_NDEPS]
    ldp x9, x10, [sp, #496]
    stp x9, x10, [x0, #D_ISSUE_ID]
    ldp x9, x10, [sp, #432]
    stp x9, x10, [x0, #D_TARGET]
    ADDR x9, c_s_parent_child
    mov x10, #12
    stp x9, x10, [x0, #D_TYPE]
    ldp x9, x10, [x21, #CV_NOW_STR]
    stp x9, x10, [x0, #D_CREATED_AT]
    ldp x9, x10, [x20, #CC_ACTOR]
    stp x9, x10, [x0, #D_CREATED_BY]
    ADDR x9, c_s_empty_obj
    mov x10, #2
    stp x9, x10, [x0, #D_METADATA]
    stp xzr, xzr, [x0, #D_THREAD]
    ldr x9, [x20, #CC_NOW]
    ldr w10, [x20, #(CC_NOW + 8)]
    str x9, [x0, #D_CREATED_SEC]
    str w10, [x0, #D_CREATED_NS]

366: // 1i. Record MD_MADE entry
    ldr x9, [sp, #400]
    ldr x10, [sp, #408]
    mov x11, #MM_SIZE
    madd x26, x10, x11, x9          // &made[nmade]
    add x10, x10, #1
    str x10, [sp, #408]
    ldp x9, x10, [sp, #496]
    stp x9, x10, [x26, #MM_ID]
    ldp x9, x10, [x24, #MI_TITLE]
    stp x9, x10, [x26, #MM_TITLE]
    ldp x9, x10, [x24, #MI_STANDIN_KEY]
    stp x9, x10, [x26, #MM_STANDIN_KEY]
    ldp x9, x10, [x24, #MI_TITLE_KEY]
    stp x9, x10, [x26, #MM_TITLE_KEY]
    ldp x9, x10, [sp, #448]
    stp x9, x10, [x26, #MM_DEF_PARENT]
    ldp x9, x10, [sp, #432]
    stp x9, x10, [x26, #MM_INL_PARENT]
    str x24, [x26, #MM_ITEM]
    str x25, [x26, #MM_ISSUE]
    str x27, [x26, #MM_LABELS]
    str x28, [x26, #MM_NLABELS]
    ldr x9, [sp, #480]
    str x9, [x26, #MM_PRIO]
    ldp x9, x10, [sp, #464]
    stp x9, x10, [x26, #MM_TYPE_NORM]

    // Increment work_count; if !is_dry, also push ISSUE onto work_set!
    ldr x9, [sp, #424]
    add x9, x9, #1
    str x9, [sp, #424]
    ldr x9, [sp, #416]
    cbnz x9, .cic_p1_next
    add x0, sp, #320
    mov x1, x25
    bl c_workset_push

.cic_p1_next:
    ldr x9, [sp, #512]
    add x9, x9, #1
    str x9, [sp, #512]
    b .cic_p1_loop

.cic_p1_done:
    // If 0 issues created from >=1 parsed -> NOTHING_TO_DO, preserving CC_WARN ahead of stderr error in text mode!
    ldr x23, [sp, #408]             // nmade
    cbnz x23, 40f
    mov x0, x20
    bl c_flush_warnings
    mov x0, #(2 * 16)
    bl SYM(arena_alloc)
    ADDR x9, c_e_md_none
    mov x10, #c_e_md_none_len
    stp x9, x10, [x0]
    ldp x9, x10, [x21, #CV_IMPORT_FILE]
    stp x9, x10, [x0, #16]
    mov x1, #2
    add x2, sp, #96
    bl c_cat
    ldp x0, x1, [sp, #96]
    bl SYM(error_nothing_to_do)
    b .cic_ret

40: // Save made array in C_CTX
    ldr x9, [sp, #400]
    str x9, [x20, #CC_IMPORT_MADE]
    str x23, [x20, #CC_IMPORT_NMADE]

    // If --dry-run, skip Phase 2 and DB writes (br 0.7.6 STILL writes last-touched for create -f --dry-run!)
    ldr x9, [sp, #416]
    cbz x9, 50f
    str xzr, [x19, #WC_NCHANGED]
    ldr x9, [sp, #400]
    sub x10, x23, #1
    mov x11, #MM_SIZE
    madd x25, x10, x11, x9
    ldp x9, x10, [x25, #MM_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x0, #0
    b .cic_ret

50: // ========================================================================
    // Phase 2: resolve deferred parents & dependencies (in memory before DB!)
    // ========================================================================
    str xzr, [sp, #520]             // links = 0
    str xzr, [sp, #528]             // any_p2_failed = 0
    // Room for all of them: a parent, the dependencies in the file, and those of --deps, for each new issue
    ldr x0, [x20, #CC_NRAW_DEPS]
    add x0, x0, #1
    mul x0, x0, x23
    ldr x9, [sp, #400]
    mov x10, #0
501:
    cmp x10, x23
    b.hs 502f
    ldr x11, [x9, #MM_ITEM]
    ldr x11, [x11, #MI_NDEPS]
    add x0, x0, x11
    add x9, x9, #MM_SIZE
    add x10, x10, #1
    b 501b
502:
    mov x9, #ED_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    str x0, [sp, #688]

    // 2a. Deferred parents
    mov x24, #0                     // i = 0..nmade-1
51: cmp x24, x23
    b.hs 55f
    ldr x9, [sp, #400]
    mov x10, #MM_SIZE
    madd x25, x24, x10, x9          // &made[i]
    ldp x26, x27, [x25, #MM_DEF_PARENT]
    cbz x27, 54f
    ldr x0, [sp, #400]
    mov x1, x23
    mov x2, x26
    mov x3, x27
    add x4, sp, #488
    bl c_md_lookup_refs
    cbnz x0, 511f
    // Unresolved parent
    mov x9, #1
    str x9, [sp, #528]
    mov x0, x20
    ADDR x1, c_w_md_unres_p
    mov x2, #c_w_md_unres_p_len
    bl c_append_warn
    mov x0, x20
    mov x1, x26
    mov x2, x27
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 54f
511:
    cmp x0, #1
    b.eq 513f
    // Ambiguous parent (>=2 matches)
    mov x28, x0
    mov x0, x20
    ADDR x1, c_w_md_amb_p
    mov x2, #c_w_md_amb_p_len
    bl c_append_warn
    mov x0, x20
    mov x1, x26
    mov x2, x27
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_amb_m
    mov x2, #c_w_md_amb_m_len
    bl c_append_warn
    mov x26, #0
512:
    cmp x26, x28
    b.hs 5125f
    cbz x26, 5121f
    mov x0, x20
    ADDR x1, c_t_commasp
    mov x2, #2
    bl c_append_warn
5121:
    ldr x9, [sp, #488]
    add x10, x9, x26, lsl #4
    mov x0, x20
    ldp x1, x2, [x10]
    bl c_append_warn_clean
    add x26, x26, #1
    b 512b
5125:
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 54f
513:
    // 1 match: check self-parent
    ldr x9, [sp, #488]
    ldp x0, x1, [x9]
    ldp x2, x3, [x25, #MM_ID]
    bl c_str_eq
    cbz x0, 514f
    mov x0, x20
    ADDR x1, c_w_md_self_p
    mov x2, #c_w_md_self_p_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 54f
514:
    ldr x9, [sp, #688]
    ldr x10, [sp, #520]
    mov x11, #ED_SIZE
    madd x9, x10, x11, x9
    add x10, x10, #1
    str x10, [sp, #520]
    str x24, [x9, #ED_SRC]
    ADDR x10, c_s_parent_child
    mov x11, #12
    stp x10, x11, [x9, #ED_TYPE]
    ldr x10, [sp, #488]
    ldp x10, x11, [x10]
    stp x10, x11, [x9, #ED_DST]
54: add x24, x24, #1
    b 51b

55: // 2b. Dependencies (m.item.deps ++ cli_deps)
    mov x24, #0                     // i = 0..nmade-1
551:
    cmp x24, x23
    b.hs 60f
    ldr x9, [sp, #400]
    mov x10, #MM_SIZE
    madd x25, x24, x10, x9          // &made[i]
    ldr x26, [x25, #MM_ITEM]
    ldr x27, [x26, #MI_NDEPS]
    ldr x28, [x20, #CC_NRAW_DEPS]
    add x9, x27, x28
    cbz x9, 599f
    str xzr, [sp, #512]             // d_idx = 0..(m_ndeps + cli_ndeps - 1)
552:
    ldr x9, [sp, #512]
    add x10, x27, x28
    cmp x9, x10
    b.hs 599f
    cmp x9, x27
    b.hs 553f
    ldr x11, [x26, #MI_DEPS]
    add x12, x11, x9, lsl #4
    b 554f
553:
    sub x13, x9, x27
    ldr x11, [x20, #CC_RAW_DEPS]
    add x12, x11, x13, lsl #4
554:
    ldp x0, x1, [x12]               // raw dep
    stp x0, x1, [sp, #96]           // save raw dep
    // Step 1: lookup whole dep in (standins, titles)
    ldr x0, [sp, #400]
    mov x1, x23
    ldp x2, x3, [sp, #96]
    add x4, sp, #488
    bl c_md_lookup_refs
    cbz x0, 560f
    cmp x0, #1
    b.eq 558f
    // Ambiguous whole dep
    str x0, [sp, #568]
    mov x0, x20
    ADDR x1, c_w_md_amb_d
    mov x2, #c_w_md_amb_d_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #96]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_amb_m
    mov x2, #c_w_md_amb_m_len
    bl c_append_warn
    mov x9, #0
556:
    ldr x10, [sp, #568]
    cmp x9, x10
    b.hs 557f
    str x9, [sp, #112]
    cbz x9, 5565f
    mov x0, x20
    ADDR x1, c_t_commasp
    mov x2, #2
    bl c_append_warn
5565:
    ldr x9, [sp, #112]
    ldr x10, [sp, #488]
    add x11, x10, x9, lsl #4
    mov x0, x20
    ldp x1, x2, [x11]
    bl c_append_warn_clean
    ldr x9, [sp, #112]
    add x9, x9, #1
    b 556b
557:
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 595f
558:
    ADDR x9, c_s_blocks
    mov x10, #6
    stp x9, x10, [sp, #432]
    ldr x9, [sp, #488]
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #448]
    b 580f

560: // Step 2: parse kind:dep_id, lookup dep_id in (standins, titles)
    ldp x0, x1, [sp, #96]
    add x2, sp, #432                // dep_kind
    add x3, sp, #448                // dep_id
    bl c_parse_dep_spec
    cbnz x0, .cic_nm
    ldr x0, [sp, #400]
    mov x1, x23
    ldp x2, x3, [sp, #448]
    add x4, sp, #488
    bl c_md_lookup_refs
    cbz x0, 565f
    cmp x0, #1
    b.eq 564f
    // Ambiguous dep_id
    str x0, [sp, #568]
    mov x0, x20
    ADDR x1, c_w_md_amb_d
    mov x2, #c_w_md_amb_d_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #448]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_amb_m
    mov x2, #c_w_md_amb_m_len
    bl c_append_warn
    mov x9, #0
562:
    ldr x10, [sp, #568]
    cmp x9, x10
    b.hs 563f
    str x9, [sp, #112]
    cbz x9, 5625f
    mov x0, x20
    ADDR x1, c_t_commasp
    mov x2, #2
    bl c_append_warn
5625:
    ldr x9, [sp, #112]
    ldr x10, [sp, #488]
    add x11, x10, x9, lsl #4
    mov x0, x20
    ldp x1, x2, [x11]
    bl c_append_warn_clean
    ldr x9, [sp, #112]
    add x9, x9, #1
    b 562b
563:
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 595f
564:
    ldr x9, [sp, #488]
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #448]
    b 580f

565: // Step 3: resolve against work_set (id_resolve_target + exact unique title fallback)
    add x0, sp, #320
    add x1, sp, #144
    ldp x2, x3, [sp, #448]
    add x4, sp, #160
    bl c_md_resolve_storage_dep
    cmn x0, #1
    b.eq .cic_nm
    cbz x0, 575f
    str x0, [sp, #568]              // save rc (1/2/3)
    mov x9, #1
    str x9, [sp, #528]
    mov x0, x20
    ADDR x1, c_w_md_unres_d
    mov x2, #c_w_md_unres_d_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #448]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_colsp
    mov x2, #2
    bl c_append_warn
    mov x0, x20
    ldr x1, [sp, #568]
    add x2, sp, #160
    bl c_md_append_id_err
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 595f

575: // Resolved in work_set (or external:)
    ldp x9, x10, [sp, #(160 + IDR_ID)]
    stp x9, x10, [sp, #448]

580: // Check self-dep & marker-only
    ldp x0, x1, [sp, #448]
    ldp x2, x3, [x25, #MM_ID]
    bl c_str_eq
    cbz x0, 581f
    mov x0, x20
    ADDR x1, c_w_md_self_d
    mov x2, #c_w_md_self_d_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 595f
581:
    ldp x0, x1, [sp, #448]
    bl c_md_is_marker_only
    cbz x0, 582f
    mov x0, x20
    ADDR x1, c_w_md_inv_d
    mov x2, #c_w_md_inv_d_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [sp, #448]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_w_md_for
    mov x2, #c_w_md_for_len
    bl c_append_warn
    mov x0, x20
    ldp x1, x2, [x25, #MM_ID]
    bl c_append_warn_clean
    mov x0, x20
    ADDR x1, c_t_nl
    mov x2, #1
    bl c_append_warn
    b 595f
582:
    // Duplicate of inline parent?
    ldp x0, x1, [sp, #432]
    ADDR x2, c_s_parent_child
    mov x3, #12
    bl c_str_eq
    cbz x0, 583f
    ldp x0, x1, [x25, #MM_INL_PARENT]
    cbz x1, 583f
    ldp x2, x3, [sp, #448]
    bl c_str_eq
    cbnz x0, 595f                   // duplicate of inline parent -> skip!
583:
    ldr x9, [sp, #688]
    ldr x10, [sp, #520]
    mov x11, #ED_SIZE
    madd x9, x10, x11, x9
    add x10, x10, #1
    str x10, [sp, #520]
    str x24, [x9, #ED_SRC]
    ldp x10, x11, [sp, #432]
    stp x10, x11, [x9, #ED_TYPE]
    ldp x10, x11, [sp, #448]
    stp x10, x11, [x9, #ED_DST]

595:
    ldr x9, [sp, #512]
    add x9, x9, #1
    str x9, [sp, #512]
    b 552b

599:
    add x24, x24, #1
    b 551b

60: // Which of the links are written? Nothing is, before that is sure.
    ldr x5, [sp, #520]
    cbz x5, 62f
    add x0, sp, #320
    mov x1, x20
    ldr x2, [sp, #400]
    mov x3, x23
    ldr x4, [sp, #688]
    bl c_md_links
    cmn x0, #1
    b.eq .cic_nm
    str x0, [sp, #520]
    str x1, [sp, #688]

62: // Commit all Phase 1 issues via tables.S::change_issue(ch, 0, made[i].issue) unless --no-db
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 625f
    add x0, x20, #CC_LINE
    mov x1, #3
    add x2, sp, #624
    bl SYM(change_resolve_attr)
    add x0, sp, #624
    bl SYM(change_set_attribution)
625:
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // const ISSUE **changed_ptrs
    mov x24, #0
63: cmp x24, x23
    b.hs 64f
    ldr x9, [sp, #400]
    mov x10, #MM_SIZE
    madd x25, x24, x10, x9
    ldr x27, [x25, #MM_ISSUE]
    str x27, [x26, x24, lsl #3]
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 635f
    add x0, x19, #WC_CHANGE
    mov x1, #0
    mov x2, x27
    bl SYM(change_issue)
    cbnz x0, .cic_nm
635:
    add x24, x24, #1
    b 63b

64: // The links, one after the other, as `br` tells them in its events. They have no attribution.
    mov x0, #0
    bl SYM(change_set_attribution)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 640f
    ldr x9, [sp, #520]
    cbz x9, 640f
    add x0, x19, #WC_CHANGE
    bl SYM(change_blocked_now)
    cbnz x0, .cic_nm
640:
    mov x24, #0
641:
    ldr x9, [sp, #520]
    cmp x24, x9
    b.hs 645f
    ldr x9, [sp, #688]
    mov x10, #ED_SIZE
    madd x25, x24, x10, x9
    ldr x10, [x25, #ED_SRC]
    ldr x27, [x26, x10, lsl #3]     // the issue as it is
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x27
    mov x2, #ISSUE_SIZE
    bl c_memcpy
    ldr x10, [x25, #ED_SRC]
    ldr x9, [sp, #(320 + S_COUNT)]  // c_md_links has put its links into the work set
    sub x9, x9, x23
    add x9, x9, x10
    mov x11, #ISSUE_SIZE
    ldr x12, [sp, #(320 + S_ISSUES)]
    madd x9, x9, x11, x12
    ldr x9, [x9, #I_DEPS]
    str x9, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    add w9, w9, #1
    str w9, [x28, #I_NDEPS]
    str x28, [x26, x10, lsl #3]
    ldr x9, [sp, #400]
    mov x11, #MM_SIZE
    madd x9, x10, x11, x9
    str x28, [x9, #MM_ISSUE]
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 642f
    add x0, x19, #WC_CHANGE
    mov x1, x27
    mov x2, x28
    bl SYM(change_touch)
    cbnz x0, .cic_nm
642:
    add x24, x24, #1
    b 641b
645: // Register changed_ptrs, nmade, and last created ID for last-touched
    str x26, [x19, #WC_CHANGED]
    str x23, [x19, #WC_NCHANGED]
    ldr x9, [sp, #400]
    sub x10, x23, #1
    mov x11, #MM_SIZE
    madd x25, x10, x11, x9
    ldp x9, x10, [x25, #MM_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    ldr x9, [sp, #528]
    ldr x10, [x20, #CC_IMPORT_FAIL]
    orr x9, x9, x10
    str x9, [x20, #CC_IMPORT_FAIL]
    mov x0, #0
    b .cic_ret

.cic_nm:
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, #NOT_MINE
.cic_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #704
    ret

// ============================================================================
// SECTION 6: Entry points: cmd_create and cmd_q
// ============================================================================

// c_parse_estimate_val(x0 = const char *s, x1 = C_CTX *cc) -> 0 ok (sets CB_HAS_EST / CB_EST_NEG / CC_EST), NOT_MINE if unparseable.
.p2align 2
c_parse_estimate_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..39] = int64_t val
    mov x19, x0
    mov x20, x1
    bl c_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #32
    bl c_parse_i32_exact
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [x20, #CC_FLAGS]
    orr x10, x10, #(1 << CB_HAS_EST)
    cmp x9, #0
    b.ge 1f
    orr x10, x10, #(1 << CB_EST_NEG)
1:  str x10, [x20, #CC_FLAGS]
    str x9, [x20, #CC_EST]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t cmd_create(void): `br create [OPTIONS] [TITLE]`
FN(cmd_create)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..71] = const char **arr scratch

    // Refuse RUST_LOG
    ADDR x0, c_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cc_nm
1:  // Allocate C_CTX + C_VALS
    mov x0, #CC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // cc
    mov x0, #CV_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // vals
    str x20, [x19, #CC_VALS]

    mov x0, #CMD_CREATE
    add x1, x19, #CC_LINE
    bl SYM(line_command)
    cbnz x0, .cc_nm

    // Refuse global options not handled by write_run
    add x0, x19, #CC_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cc_nm

4:  // Collect CTX_FLAGS & CLI boolean flags
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    mov x22, #0
    tbz x21, #0, 41f                // F_JSON
    orr x22, x22, #(1 << CB_IS_JSON)
41: tbz x21, #1, 42f                // F_NO_DB
    orr x22, x22, #(1 << CB_IS_NO_DB)
42: tbz x21, #2, 43f                // F_QUIET
    orr x22, x22, #(1 << CB_IS_QUIET)
43:
    add x0, x19, #CC_LINE
    mov w1, #OPT_FILE
    bl SYM(line_value)
    cbz x0, 435f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_IMPORT_FILE]
    orr x22, x22, #(1 << CB_HAS_IMPORT_FILE)
435:
    add x0, x19, #CC_LINE
    mov w1, #OPT_SILENT
    bl SYM(line_flag)
    cbz x0, 44f
    orr x22, x22, #(1 << CB_IS_SILENT)
44: add x0, x19, #CC_LINE
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbz x0, 45f
    orr x22, x22, #(1 << CB_IS_DRY)
45: add x0, x19, #CC_LINE
    mov w1, #OPT_EPHEMERAL
    bl SYM(line_flag)
    cbz x0, 46f
    orr x22, x22, #(1 << CB_IS_EPHEMERAL)
46: str x22, [x19, #CC_FLAGS]

    // Determine rich TTY mode before touching disk
    tbnz x22, #CB_IS_JSON, 5f
    tbnz x22, #CB_IS_QUIET, 5f
    tbnz x22, #CB_IS_SILENT, 5f
    bl SYM(rich_mode)
    tbnz x0, #63, .cc_nm
    cbz x0, 5f
    orr x22, x22, #(1 << CB_IS_RICH)
    str x22, [x19, #CC_FLAGS]

5:  // Title: positional word[0] or --title
    ldr w9, [x19, #(CC_LINE + L_NWORDS)]
    cbz w9, 51f
    ldr x10, [x19, #(CC_LINE + L_WORDS)]
    ldr x23, [x10]
    mov x0, x23
    bl c_c_len
    stp x23, x0, [x20, #CV_TITLE]
    orr x22, x22, #(1 << CB_HAS_TITLE)
    b 52f
51: add x0, x19, #CC_LINE
    mov w1, #OPT_TITLE
    bl SYM(line_value)
    cbz x0, 52f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_TITLE]
    orr x22, x22, #(1 << CB_HAS_TITLE)

52: // Collect string options into C_VALS
    add x0, x19, #CC_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    cbz x0, 53f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_TYPE_RAW]
    orr x22, x22, #(1 << CB_HAS_TYPE)

53: add x0, x19, #CC_LINE
    mov w1, #OPT_PRIORITY
    bl SYM(line_value)
    cbz x0, 54f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_PRIO_RAW]
    orr x22, x22, #(1 << CB_HAS_PRIO)

54: add x0, x19, #CC_LINE
    mov w1, #OPT_DESCRIPTION
    bl SYM(line_value)
    cbz x0, 55f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_DESC]
    orr x22, x22, #(1 << CB_HAS_DESC)

55: add x0, x19, #CC_LINE
    mov w1, #OPT_DESCRIPTION_FILE
    bl SYM(line_value)
    cbz x0, 56f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_DESC_FILE]
    orr x22, x22, #(1 << CB_HAS_DESC_FILE)

56: add x0, x19, #CC_LINE
    mov w1, #OPT_ASSIGNEE
    bl SYM(line_value)
    cbz x0, 57f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_ASSIGNEE]
    orr x22, x22, #(1 << CB_HAS_ASSIGNEE)

57: add x0, x19, #CC_LINE
    mov w1, #OPT_OWNER
    bl SYM(line_value)
    cbz x0, 58f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_OWNER]
    orr x22, x22, #(1 << CB_HAS_OWNER)

58: add x0, x19, #CC_LINE
    mov w1, #OPT_PARENT
    bl SYM(line_value)
    cbz x0, 59f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_PARENT_RAW]
    orr x22, x22, #(1 << CB_HAS_PARENT)

59: add x0, x19, #CC_LINE
    mov w1, #OPT_DUE
    bl SYM(line_value)
    cbz x0, 60f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_DUE_RAW]
    orr x22, x22, #(1 << CB_HAS_DUE)

60: add x0, x19, #CC_LINE
    mov w1, #OPT_DEFER
    bl SYM(line_value)
    cbz x0, 61f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_DEFER_RAW]
    orr x22, x22, #(1 << CB_HAS_DEFER)

61: add x0, x19, #CC_LINE
    mov w1, #OPT_EXTERNAL_REF
    bl SYM(line_value)
    cbz x0, 62f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_EXT_REF]
    orr x22, x22, #(1 << CB_HAS_EXT_REF)

62: add x0, x19, #CC_LINE
    mov w1, #OPT_STATUS
    bl SYM(line_value)
    cbz x0, 63f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_STATUS_RAW]
    orr x22, x22, #(1 << CB_HAS_STATUS)

63: add x0, x19, #CC_LINE
    mov w1, #OPT_ACCEPTANCE_CRITERIA
    bl SYM(line_value)
    cbz x0, 64f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_AC]
    orr x22, x22, #(1 << CB_HAS_AC)

64: add x0, x19, #CC_LINE
    mov w1, #OPT_PREREQUISITES
    bl SYM(line_value)
    cbz x0, 65f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_PREREQ]
    orr x22, x22, #(1 << CB_HAS_PREREQ)

65: add x0, x19, #CC_LINE
    mov w1, #OPT_AGENT_CONTEXT
    bl SYM(line_value)
    cbz x0, 66f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_ACTX_RAW]
    orr x22, x22, #(1 << CB_HAS_ACTX)

66: add x0, x19, #CC_LINE
    mov w1, #OPT_SLUG
    bl SYM(line_value)
    cbz x0, 67f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_SLUG]
    orr x22, x22, #(1 << CB_HAS_SLUG)

67: str x22, [x19, #CC_FLAGS]

    // --estimate
    add x0, x19, #CC_LINE
    mov w1, #OPT_ESTIMATE
    bl SYM(line_value)
    cbz x0, 68f
    mov x1, x19
    bl c_parse_estimate_val
    cbnz x0, .cc_nm

68: // --labels (repeatable + comma-separated)
    add x0, x19, #CC_LINE
    mov w1, #OPT_LABELS
    add x2, sp, #64
    bl SYM(line_values)
    cbz x0, 69f
    mov x1, x0
    ldr x0, [sp, #64]
    add x2, x19, #CC_RAW_LABELS
    add x3, x19, #CC_NRAW_LABELS
    bl c_split_commas

69: // --deps (repeatable + comma-separated)
    add x0, x19, #CC_LINE
    mov w1, #OPT_DEPS
    add x2, sp, #64
    bl SYM(line_values)
    cbz x0, 70f
    mov x1, x0
    ldr x0, [sp, #64]
    add x2, x19, #CC_RAW_DEPS
    add x3, x19, #CC_NRAW_DEPS
    bl c_split_commas

70: // Open tracker setup first (resolves BEADS_DIR, parent traversal, .beads/redirect; allows policy.yaml)
    ldr x9, [x19, #CC_FLAGS]
    tbz x9, #CB_HAS_IMPORT_FILE, 701f
    ADDR x0, c_own_file
    mov x1, x19
    bl SYM(setup_words)
701:
    add x0, x19, #CC_SETUP
    bl c_open_setup
    cbnz x0, .cc_nm

    // Sync config/env no_db into CC_FLAGS and g_ctx.CTX_FLAGS
    bl SYM(setup_no_db)
    cbz x0, 71f
    ldr x22, [x19, #CC_FLAGS]
    orr x22, x22, #(1 << CB_IS_NO_DB)
    str x22, [x19, #CC_FLAGS]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]

71: // Derive source_repo & source_repo_path from parent(SU_DIR) (exact canonical_source_repo / canonical_source_repo_path)
    add x0, x19, #(CC_SETUP + SU_DIR)
    add x1, x20, #CV_REPO_NAME
    add x2, x20, #CV_REPO_PATH
    bl c_folder_of_beads
    cbnz x0, .cc_nm

    // Execute via write_run!
    ldr x22, [x19, #CC_FLAGS]
    tbnz x22, #CB_HAS_IMPORT_FILE, 90f

    add x0, x19, #CC_SETUP
    mov x1, #0
    ADDR x2, c_single_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cc_ret

    // ---- Step 5: render single-create answer ----
    ldr x22, [x19, #CC_FLAGS]
    // --silent prints "<id>\n" even with -q, --json, or TOON!
    tbz x22, #CB_IS_SILENT, 80f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON           // prevent main.S from TOON-converting bare ID
    str x10, [x9, #CTX_FLAGS]
    ldp x0, x1, [x20, #CV_OUT_ID]
    bl SYM(out_bytes)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    bl c_say_limits
    mov x0, #0
    b .cc_ret

80: tbz x22, #CB_IS_JSON, 82f
    ldr x9, [x19, #CC_NWARNS]
    cbz x9, 801f
    ADDR x0, c_j_created            // with something to add, the issue becomes a member
    mov x1, #c_j_created_len
    bl SYM(out_bytes)
801:
    mov x0, x19
    ubfx x1, x22, #CB_IS_DRY, #1
    bl c_emit_single_json
    ldp x0, x1, [x19, #CC_WARNS]
    cbz x1, 802f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    sub x10, x10, #1                // its new line stands behind the object
    str x10, [x9, #CTX_OUT_LEN]
    bl SYM(capacity_json)
    ADDR x0, c_j_rbrace_nl
    mov x1, #c_j_rbrace_nl_len
    bl SYM(out_bytes)
802:
    mov x0, #0
    b .cc_ret

82: // Text mode (silent if -q)
    tbnz x22, #CB_IS_QUIET, 85f
    tbz x22, #CB_IS_DRY, 83f
    mov x0, x19
    bl c_emit_dry_human
    mov x0, #0
    b .cc_ret
83: tbz x22, #CB_IS_RICH, 831f
    bl SYM(out_success)
    ADDR x0, c_t_created_body
    mov x1, #c_t_created_body_len
    bl SYM(out_bytes)
    b 832f
831:
    ADDR x0, c_t_created
    mov x1, #c_t_created_len
    bl SYM(out_bytes)
832:
    ldp x0, x1, [x20, #CV_OUT_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_colsp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    bl c_say_limits
85: mov x0, #0
    b .cc_ret

90: // ---- Markdown bulk import (`-f / --file`) ----
    add x0, x19, #CC_SETUP
    mov x1, #WRF_ARGS
    ADDR x2, c_import_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cc_ret

    mov x0, x19
    bl c_flush_warnings

    ldr x22, [x19, #CC_FLAGS]
    ldr x9, [x19, #CC_IMPORT_EMPTY]
    cbz x9, 91f
    tbnz x22, #CB_IS_SILENT, 98f
    tbz x22, #CB_IS_JSON, 98f
    ADDR x0, c_j_empty_arr
    mov x1, #c_j_empty_arr_len
    bl SYM(out_bytes)
    b 98f

91: ldr x23, [x19, #CC_IMPORT_MADE]
    ldr x24, [x19, #CC_IMPORT_NMADE]
    // --silent: one ID per line (clear F_TOON)
    tbz x22, #CB_IS_SILENT, 93f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    mov x21, #0
92: cmp x21, x24
    b.hs 98f
    mov x9, #MM_SIZE
    madd x10, x21, x9, x23
    ldp x0, x1, [x10, #MM_ID]
    bl SYM(out_bytes)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x21, x21, #1
    b 92b

93: // --json (and TOON via main.S)
    tbz x22, #CB_IS_JSON, 95f
    ADDR x0, c_j_lbrack
    mov x1, #1
    bl SYM(out_bytes)
    mov x21, #0
94: cmp x21, x24
    b.hs 945f
    cbz x21, 941f
    ADDR x0, c_j_comma
    mov x1, #1
    bl SYM(out_bytes)
941:
    mov x9, #MM_SIZE
    madd x1, x21, x9, x23
    mov x0, x19
    ubfx x2, x22, #CB_IS_DRY, #1
    bl c_md_emit_item_json
    add x21, x21, #1
    b 94b
945:
    ADDR x0, c_j_rbrack_nl
    mov x1, #c_j_rbrack_nl_len
    bl SYM(out_bytes)
    b 98f

95: // Human text mode (silent if -q)
    tbnz x22, #CB_IS_QUIET, 98f
    tbz x22, #CB_IS_DRY, 951f
    tbz x22, #CB_IS_RICH, 950f
    bl SYM(out_info)
950:
    ADDR x0, c_t_md_dry1
    mov x1, #c_t_md_dry1_len
    b 952f
951:
    tbz x22, #CB_IS_RICH, 9515f
    bl SYM(out_success)
    ADDR x0, c_t_created_body
    mov x1, #c_t_created_body_len
    b 952f
9515:
    ADDR x0, c_t_md_cr1
    mov x1, #c_t_md_cr1_len
952:
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, c_t_md_from
    mov x1, #c_t_md_from_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_IMPORT_FILE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_md_colon_nl
    mov x1, #c_t_md_colon_nl_len
    bl SYM(out_bytes)
    mov x21, #0
96: cmp x21, x24
    b.hs 98f
    ADDR x0, c_t_md_indent
    mov x1, #c_t_md_indent_len
    bl SYM(out_bytes)
    mov x9, #MM_SIZE
    madd x10, x21, x9, x23
    ldp x0, x1, [x10, #MM_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_colsp
    mov x1, #2
    bl SYM(out_bytes)
    mov x9, #MM_SIZE
    madd x10, x21, x9, x23
    ldp x0, x1, [x10, #MM_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x21, x21, #1
    b 96b

98: ldr x9, [x19, #CC_IMPORT_FAIL]
    mov x0, #5
    cmp x9, #0
    csel x0, x0, xzr, ne
    b .cc_ret

.cc_nm:
    mov x0, #NOT_MINE
.cc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_create)

// int64_t cmd_q(void): `br q [OPTIONS] [TITLE]...`
FN(cmd_q)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..71] = const char **arr scratch

    ADDR x0, c_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cq_nm
1:  mov x0, #CC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CV_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    str x20, [x19, #CC_VALS]

    mov x0, #CMD_Q
    add x1, x19, #CC_LINE
    bl SYM(line_command)
    cbnz x0, .cq_nm

    add x0, x19, #CC_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cq_nm

    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    mov x22, #(1 << CB_IS_Q)
    tbz x21, #0, 21f
    orr x22, x22, #(1 << CB_IS_JSON)
21: tbz x21, #1, 22f
    orr x22, x22, #(1 << CB_IS_NO_DB)
22: tbz x21, #2, 23f
    orr x22, x22, #(1 << CB_IS_QUIET)
23: str x22, [x19, #CC_FLAGS]

    // Determine rich TTY mode and terminal width before touching disk
    tbnz x22, #CB_IS_JSON, 3f
    tbnz x22, #CB_IS_QUIET, 3f
    bl SYM(rich_mode)
    tbnz x0, #63, .cq_nm
    cbz x0, 3f
    bl SYM(rich_width)
    tbnz x0, #63, .cq_nm
    orr x22, x22, #(1 << CB_IS_RICH)
    str x22, [x19, #CC_FLAGS]

3:  // Join positional words[0..nwords) with ' ' and Unicode-trim (Quickly.antt)
    ldr w23, [x19, #(CC_LINE + L_NWORDS)]
    cbz w23, 4f
    ldr x24, [x19, #(CC_LINE + L_WORDS)]
    mov x21, #0                     // total len
    mov x9, #0
31: cmp w9, w23
    b.hs 32f
    ldr x0, [x24, x9, lsl #3]
    str x9, [sp, #64]
    bl c_c_len
    ldr x9, [sp, #64]
    add x21, x21, x0
    add x9, x9, #1
    cmp w9, w23
    b.hs 32f
    add x21, x21, #1                // space
    b 31b
32: add x0, x21, #1
    bl SYM(arena_alloc)
    mov x10, x0                     // buf start
    mov x11, x0                     // dst cursor
    mov x9, #0
33: cmp w9, w23
    b.hs 36f
    cbz x9, 34f
    mov w12, #' '
    strb w12, [x11], #1
34: ldr x13, [x24, x9, lsl #3]
35: ldrb w12, [x13], #1
    cbz w12, 355f
    strb w12, [x11], #1
    b 35b
355:
    add x9, x9, #1
    b 33b
36: strb wzr, [x11]
    mov x0, x10
    mov x1, x21
    add x2, x20, #CV_TITLE
    bl c_trim_utf8
    ldr x9, [x20, #(CV_TITLE + 8)]
    cbz x9, 4f
    orr x22, x22, #(1 << CB_HAS_TITLE)

4:  // Collect `q` options: -p, -t, -l, -d, --parent, -e
    add x0, x19, #CC_LINE
    mov w1, #OPT_PRIORITY
    bl SYM(line_value)
    cbz x0, 41f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_PRIO_RAW]
    orr x22, x22, #(1 << CB_HAS_PRIO)

41: add x0, x19, #CC_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    cbz x0, 42f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_TYPE_RAW]
    orr x22, x22, #(1 << CB_HAS_TYPE)

42: add x0, x19, #CC_LINE
    mov w1, #OPT_DESCRIPTION
    bl SYM(line_value)
    cbz x0, 43f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_DESC]
    orr x22, x22, #(1 << CB_HAS_DESC)

43: add x0, x19, #CC_LINE
    mov w1, #OPT_PARENT
    bl SYM(line_value)
    cbz x0, 44f
    mov x23, x0
    bl c_c_len
    stp x23, x0, [x20, #CV_PARENT_RAW]
    orr x22, x22, #(1 << CB_HAS_PARENT)

44: str x22, [x19, #CC_FLAGS]

    add x0, x19, #CC_LINE
    mov w1, #OPT_ESTIMATE
    bl SYM(line_value)
    cbz x0, 45f
    mov x1, x19
    bl c_parse_estimate_val
    cbnz x0, .cq_nm

45: add x0, x19, #CC_LINE
    mov w1, #OPT_LABELS
    add x2, sp, #64
    bl SYM(line_values)
    cbz x0, 46f
    mov x1, x0
    ldr x0, [sp, #64]
    add x2, x19, #CC_RAW_LABELS
    add x3, x19, #CC_NRAW_LABELS
    bl c_split_commas

46: // `q` always uses source_repo = ".", source_repo_path = NULL
    ADDR x9, c_s_dot
    mov x10, #1
    stp x9, x10, [x20, #CV_REPO_NAME]
    stp xzr, xzr, [x20, #CV_REPO_PATH]

    ADDR x0, c_own_title
    mov x1, x19
    bl SYM(setup_words)
    add x0, x19, #CC_SETUP
    bl c_open_setup
    cbnz x0, .cq_nm

    // Sync config/env no_db into CC_FLAGS and g_ctx.CTX_FLAGS
    bl SYM(setup_no_db)
    cbz x0, 47f
    ldr x22, [x19, #CC_FLAGS]
    orr x22, x22, #(1 << CB_IS_NO_DB)
    str x22, [x19, #CC_FLAGS]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]

47: // `br q --no-db` with empty/blank title takes only startup database-family authority (HOLD_TWO: .write.lock + .br-db-write)
    // and never acquires .br-jsonl-write-<hash>.lock before failing validation (v0.7.6 main.rs + q.rs:48).
    ldr x22, [x19, #CC_FLAGS]
    tbnz x22, #CB_HAS_TITLE, 48f
    tbz x22, #CB_IS_NO_DB, 48f
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x23, x0
    add x0, x19, #CC_SETUP
    mov x1, #HOLD_TWO
    mov x2, x23
    bl SYM(hold_take)
    cbnz x0, .cq_ret
    mov x0, x23
    bl SYM(hold_drop)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ADDR x0, c_f_title
    ADDR x1, c_e_empty
    mov x2, #c_e_empty_len
    bl SYM(error_validation)
    b .cq_ret

48: add x0, x19, #CC_SETUP
    mov x1, #WRF_ARGS
    ADDR x2, c_q_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cq_ret

    // Flush any skipped-label warnings to stderr
    mov x0, x19
    bl c_flush_warnings

    // Emit `q` answer
    ldr x22, [x19, #CC_FLAGS]
    tbz x22, #CB_IS_JSON, 50f
    ADDR x0, c_j_id
    mov x1, #c_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_OUT_ID]
    bl SYM(out_quoted)
    ADDR x0, c_j_title
    mov x1, #c_j_title_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CV_TITLE]
    bl SYM(out_quoted)
    ADDR x0, c_j_rbrace_nl
    mov x1, #c_j_rbrace_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cq_ret

50: tbnz x22, #CB_IS_QUIET, 55f
    tbnz x22, #CB_IS_RICH, 52f
    ldp x0, x1, [x20, #CV_OUT_ID]
    bl SYM(out_bytes)
    ADDR x0, c_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b 55f
52: mov x0, x19
    bl c_emit_q_rich
55: mov x0, #0
    b .cq_ret

.cq_nm:
    mov x0, #NOT_MINE
.cq_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_q)

// c_emit_q_rich(x0 = C_CTX *cc): render_quick_created_rich (q.rs:247)
.p2align 2
c_emit_q_rich:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR scratch
    mov x19, x0
    ldr x20, [x19, #CC_VALS]

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0

    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, c_qr_chk
    mov x3, #c_qr_chk_len
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, c_t_created_body
    mov x3, #c_t_created_body_len
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #ST_BOLD
    ldp x2, x3, [x20, #CV_OUT_ID]
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, c_t_nl
    mov x3, #1
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, c_qr_qopen
    mov x3, #c_qr_qopen_len
    bl SYM(txt_add)

    ldp x9, x10, [x20, #CV_TITLE]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl SYM(text_clean)
    mov x0, x21
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #48]
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, c_qr_qclose
    mov x3, #c_qr_qclose_len
    bl SYM(txt_add)

    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, c_t_nl
    mov x3, #1
    bl SYM(txt_add)

    mov x0, #ST_BOLD
    ADDR x1, c_qr_title
    mov x2, #c_qr_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x21
    mov x2, #ST_NONE
    bl SYM(panel_out)

    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

NOTE_STACK
