// tables.S (arm64): what each change writes to br's SQLite database (lane 3, fta-fyk.3.3).
//   change_issue(CHANGE *, const ISSUE *before, const ISSUE *after)
//   change_comment(CHANGE *, const ISSUE *issue, const COMMENT *comment, uint64_t *id)
//   change_done(CHANGE *, const uint8_t file_hash[32])
// Behavior: beads_rust v0.7.6 (src/storage/sqlite.rs, src/storage/schema.rs, src/util/hash.rs, src/sync/mod.rs).
// Maintains every schema-19 table and index via btree.S so PRAGMA integrity_check always says ok.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "db.h"
#include "page.h"

// ---- POLICY_CAP_OCC / POLICY_CAP_EXEMPT / POLICY_CAP_MOVE offsets (matching api.h)
#define PCO_ID          0
#define PCO_ACTOR       16
#define PCO_HARNESS     32
#define PCO_SESSION     48
#define PCO_SIZE        64

#define PCE_ID          0
#define PCE_KIND        16
#define PCE_NAME        32
#define PCE_PROV        48
#define PCE_EXPIRES     64
#define PCE_ENDED       72
#define PCE_SIZE        80

#define PCM_ID          0
#define PCM_FROM        16
#define PCM_TO          32
#define PCM_SIZE        96

#define PCR_NAME        0
#define PCR_IS_GROUP    16
#define PCR_STATUSES    24
#define PCR_NSTATUSES   32
#define PCR_SIZE        56

#define PCI_RULES       0
#define PCI_NRULES      8
#define PCI_SIZE        88

#define CER_ROWID       0
#define CER_VALS        8
#define CER_SIZE        272

// ---- CHANGE struct offsets (matching api.h)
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
#define WH_STATUS  88    // u64: 1 if the line names a status, and WHB_*
#define WHB_DUE    2     // the command says itself what these dates are
#define WHB_DEFER  4
#define WHB_CLOSED 8
#define WHB_OWNER 32
#define WHB_CONTEXT 64
#define WHB_SAID   128             // a status, or --claim
#define WHB_DELETED 16
#define WH_SIZE    96
#define CH_SIZE  64

// ---- Dynamic arena vector (32 bytes)
#define V_P    0
#define V_N    8
#define V_CAP  16
#define V_SIZE 32

// ---- Schema-19 rootpage slots in TB_ROOTS (61 uint32_t entries, 256 bytes)
#define TR_ISSUES         0
#define TR_LABELS         4
#define TR_DEPS           8
#define TR_COMMENTS       12
#define TR_EVENTS         16
#define TR_DIRTY          20
#define TR_META           24
#define TR_EXPORT_HASHES  28
#define TR_BLOCKED        32
#define TR_CHILD_COUNTERS 36
#define TR_CLOSE_META     40
#define TR_CAP_OCC        44
#define TR_SEQUENCE       48
#define TR_CAP_EXEMPT     52
// 17 indexes on issues
#define TR_I_ID           56
#define TR_I_STATUS       60
#define TR_I_PRIORITY     64
#define TR_I_TYPE         68
#define TR_I_ASSIGNEE     72
#define TR_I_CREATED      76
#define TR_I_UPDATED      80
#define TR_I_HASH         84
#define TR_I_EXTREF       88
#define TR_I_EPHEMERAL    92
#define TR_I_PINNED       96
#define TR_I_TOMBSTONE    100
#define TR_I_DUE          104
#define TR_I_DEFER        108
#define TR_I_READY        112
#define TR_I_SPC          116
#define TR_I_ACTIVE       120
// 3 indexes on labels
#define TR_L_AUTO         124
#define TR_L_LABEL        128
#define TR_L_ISSUE        132
// 7 indexes on dependencies
#define TR_D_AUTO         136
#define TR_D_ISSUE        140
#define TR_D_TARGET       144
#define TR_D_TYPE         148
#define TR_D_TARGET_TYPE  152
#define TR_D_THREAD       156
#define TR_D_BLOCKING     160
// 2 indexes on comments
#define TR_C_ISSUE        164
#define TR_C_CREATED      168
// 4 indexes on events
#define TR_E_ISSUE        172
#define TR_E_TYPE         176
#define TR_E_CREATED      180
#define TR_E_ACTOR        184
// 2 indexes on dirty_issues
#define TR_DI_AUTO        188
#define TR_DI_MARKED      192
// 1 index on metadata
#define TR_M_KEY          196
// 1 index on export_hashes
#define TR_EH_AUTO        200
// 2 indexes on blocked_issues_cache
#define TR_B_AUTO         204
#define TR_B_AT           208
// 1 index on child_counters
#define TR_CC_AUTO        212
// 3 indexes on close_metadata
#define TR_CM_AUTO        216
#define TR_CM_REC         220
#define TR_CM_BYP         224
// 4 indexes on capacity_occupancy
#define TR_CO_AUTO        228
#define TR_CO_ACTOR       232
#define TR_CO_HARNESS     236
#define TR_CO_SESSION     240
// capacity_exemption_history + its issue index
#define TR_CAP_EX_HIST    244
#define TR_CEH_ISSUE      248
#define TR_COUNT          63
// Optional single-column user-added index on issues(title) (slot 63, zero if absent)
#define TR_ADDED_TITLE    252
#define TR_SIZE           256

// ---- TB_CTX (allocated in arena, 576 bytes)
#define TC_CH          0    // CHANGE *
#define TC_PAGER       8    // PAGER *
#define TC_NOW_RFC     16   // STR: RFC 3339 with +00:00
#define TC_NOW_SPACE   32   // STR: "YYYY-MM-DD HH:MM:SS"
#define TC_VIEW_CAP    48   // uint64_t: allocated entries in view.wal_table
#define TC_VIEW_NDIRTY 56   // uint32_t: pager->ndirty already reflected in view
#define TC_VIEW        64   // DB (256 bytes, overlaid with pager dirty pages)
#define TC_ROOTS       320  // TB_ROOTS (256 bytes)
#define TC_SIZE        576

// ---- Blocked cache issue node (80 bytes)
#define BN_ID          0    // STR
#define BN_STATUS      16   // STR
#define BN_BLOCKERS    32   // VEC of STR (32 bytes)
#define BN_FLAGS       64   // u32: bit0=terminal, bit1=template, bit2=epic, bit3=seen, and
#define BN_LOST        16   //   only links know it: its issue isn't there
#define BN_SEED        32   //   this command has touched it
#define BN_WAITED      64   //   and those who wait for it are touched, too
#define BN_ROOT        128  //   stands for a family that has a touched one
#define BN_ANEW        256  //   its row is made anew
#define BN_SIZE        80

// ---- Blocked cache parent-child edge (32 bytes)
#define PE_PARENT      0    // STR
#define PE_CHILD       16   // STR
#define PE_SIZE        32

// ---- Key-value STR pair (32 bytes, used for jsonl_row_hashes)
#define KV_KEY         0    // STR
#define KV_VAL         16   // STR
#define KV_SIZE        32

// ---- Dirty row record (48 bytes)
#define DI_ROWID       0    // int64_t
#define DI_ID          8    // STR
#define DI_MARKED      24   // STR
#define DI_SIZE        48

// ---- Blocked cache existing row (48 bytes)
#define BCR_ROWID       0    // int64_t
#define BCR_ID          8    // STR
#define BCR_AT          24   // STR
#define BCR_SIZE        48

#define ISSUE_COLS     39

RODATA
// Schema-19 object lookup table: (slot_index, kind[0=table,1=index], name_len, name_bytes...)
// Ends with slot_index == 255.
tb_schema_table:
    .byte 0,  0, 6
    .ascii "issues"
    .byte 1,  0, 6
    .ascii "labels"
    .byte 2,  0, 12
    .ascii "dependencies"
    .byte 3,  0, 8
    .ascii "comments"
    .byte 4,  0, 6
    .ascii "events"
    .byte 5,  0, 12
    .ascii "dirty_issues"
    .byte 6,  0, 8
    .ascii "metadata"
    .byte 7,  0, 13
    .ascii "export_hashes"
    .byte 8,  0, 20
    .ascii "blocked_issues_cache"
    .byte 9,  0, 14
    .ascii "child_counters"
    .byte 10, 0, 14
    .ascii "close_metadata"
    .byte 11, 0, 18
    .ascii "capacity_occupancy"
    .byte 12, 0, 15
    .ascii "sqlite_sequence"
    .byte 13, 0, 19
    .ascii "capacity_exemptions"
    // 17 issues indexes
    .byte 14, 1, 25
    .ascii "sqlite_autoindex_issues_1"
    .byte 15, 1, 17
    .ascii "idx_issues_status"
    .byte 16, 1, 19
    .ascii "idx_issues_priority"
    .byte 17, 1, 21
    .ascii "idx_issues_issue_type"
    .byte 18, 1, 19
    .ascii "idx_issues_assignee"
    .byte 19, 1, 21
    .ascii "idx_issues_created_at"
    .byte 20, 1, 21
    .ascii "idx_issues_updated_at"
    .byte 21, 1, 23
    .ascii "idx_issues_content_hash"
    .byte 22, 1, 30
    .ascii "idx_issues_external_ref_unique"
    .byte 23, 1, 20
    .ascii "idx_issues_ephemeral"
    .byte 24, 1, 17
    .ascii "idx_issues_pinned"
    .byte 25, 1, 20
    .ascii "idx_issues_tombstone"
    .byte 26, 1, 17
    .ascii "idx_issues_due_at"
    .byte 27, 1, 22
    .ascii "idx_issues_defer_until"
    .byte 28, 1, 16
    .ascii "idx_issues_ready"
    .byte 29, 1, 34
    .ascii "idx_issues_status_priority_created"
    .byte 30, 1, 28
    .ascii "idx_issues_list_active_order"
    // 3 labels indexes
    .byte 31, 1, 25
    .ascii "sqlite_autoindex_labels_1"
    .byte 32, 1, 16
    .ascii "idx_labels_label"
    .byte 33, 1, 16
    .ascii "idx_labels_issue"
    // 7 dependencies indexes
    .byte 34, 1, 31
    .ascii "sqlite_autoindex_dependencies_1"
    .byte 35, 1, 22
    .ascii "idx_dependencies_issue"
    .byte 36, 1, 27
    .ascii "idx_dependencies_depends_on"
    .byte 37, 1, 21
    .ascii "idx_dependencies_type"
    .byte 38, 1, 32
    .ascii "idx_dependencies_depends_on_type"
    .byte 39, 1, 23
    .ascii "idx_dependencies_thread"
    .byte 40, 1, 25
    .ascii "idx_dependencies_blocking"
    // 2 comments indexes
    .byte 41, 1, 18
    .ascii "idx_comments_issue"
    .byte 42, 1, 23
    .ascii "idx_comments_created_at"
    // 4 events indexes
    .byte 43, 1, 16
    .ascii "idx_events_issue"
    .byte 44, 1, 15
    .ascii "idx_events_type"
    .byte 45, 1, 21
    .ascii "idx_events_created_at"
    .byte 46, 1, 16
    .ascii "idx_events_actor"
    // 2 dirty_issues indexes
    .byte 47, 1, 31
    .ascii "sqlite_autoindex_dirty_issues_1"
    .byte 48, 1, 26
    .ascii "idx_dirty_issues_marked_at"
    // 1 metadata index
    .byte 49, 1, 16
    .ascii "idx_metadata_key"
    // 1 export_hashes index
    .byte 50, 1, 32
    .ascii "sqlite_autoindex_export_hashes_1"
    // 2 blocked_issues_cache indexes
    .byte 51, 1, 39
    .ascii "sqlite_autoindex_blocked_issues_cache_1"
    .byte 52, 1, 28
    .ascii "idx_blocked_cache_blocked_at"
    // 1 child_counters index
    .byte 53, 1, 33
    .ascii "sqlite_autoindex_child_counters_1"
    // 3 close_metadata indexes
    .byte 54, 1, 33
    .ascii "sqlite_autoindex_close_metadata_1"
    .byte 55, 1, 30
    .ascii "idx_close_metadata_recorded_at"
    .byte 56, 1, 27
    .ascii "idx_close_metadata_bypassed"
    // 4 capacity_occupancy indexes
    .byte 57, 1, 37
    .ascii "sqlite_autoindex_capacity_occupancy_1"
    .byte 58, 1, 28
    .ascii "idx_capacity_occupancy_actor"
    .byte 59, 1, 30
    .ascii "idx_capacity_occupancy_harness"
    .byte 60, 1, 30
    .ascii "idx_capacity_occupancy_session"
    // capacity_exemption_history + its issue index
    .byte 61, 0, 26
    .ascii "capacity_exemption_history"
    .byte 62, 1, 36
    .ascii "idx_capacity_exemption_history_issue"
    .byte 255

// 13 tables we mutate (unknown indexes on any of these -> NOT_MINE)
tb_mutated_tbls:
    .byte 6
    .ascii "issues"
    .byte 6
    .ascii "labels"
    .byte 12
    .ascii "dependencies"
    .byte 8
    .ascii "comments"
    .byte 6
    .ascii "events"
    .byte 12
    .ascii "dirty_issues"
    .byte 8
    .ascii "metadata"
    .byte 13
    .ascii "export_hashes"
    .byte 20
    .ascii "blocked_issues_cache"
    .byte 14
    .ascii "child_counters"
    .byte 14
    .ascii "close_metadata"
    .byte 18
    .ascii "capacity_occupancy"
    .byte 26
    .ascii "capacity_exemption_history"
    .byte 0

// Constant 137-byte placeholder tail for v0.7.6 content_hash (4 empty + "0" + 12 empty)
tb_hash_tail:
    .space 32, 0
    .byte 1, 0, 0, 0, 0, 0, 0, 0, '0'
    .space 96, 0

tb_s_table:             .ascii "table"
tb_s_index:             .ascii "index"
tb_s_issues:            .ascii "issues"
tb_s_paren_title:       .ascii "(title)"
tb_s_utc_plus:          .ascii "+00:00"
tb_s_dot:               .ascii "."
tb_s_empty_obj:         .ascii "{}"
tb_s_open:              .ascii "open"
tb_s_closed:            .ascii "closed"
tb_s_tombstone:         .ascii "tombstone"
tb_s_epic:              .ascii "epic"
tb_s_pinned:            .ascii "pinned"
tb_s_template:          .ascii "template"
tb_s_prereq:            .ascii "prerequisites"
tb_s_wisp:              .ascii "-wisp-"
tb_s_external:          .ascii "external:"
tb_s_blocks:            .ascii "blocks"
tb_s_parent_child:      .ascii "parent-child"
tb_s_cond_blocks:       .ascii "conditional-blocks"
tb_s_waits_for:         .ascii "waits-for"
tb_s_comments:          .ascii "comments"
tb_s_events:            .ascii "events"
tb_s_unknown:           .ascii "unknown"
tb_s_parent_blocked:    .ascii ":parent-blocked"
tb_s_child_open:        .ascii ":child-open"
tb_s_colon:             .ascii ":"
tb_s_false:             .ascii "false"
tb_s_true:              .ascii "true"
tb_s_one:               .ascii "1"
tb_s_stale:             .ascii "stale"
TEXT_LIT tb_et_gr,      "gate_results"
TEXT_LIT tb_et_grh,     "gate_result_history"
TEXT_LIT tb_et_co,      "capacity_occupancy"
TEXT_LIT tb_et_ce,      "capacity_exemptions"
TEXT_LIT tb_et_ceh,     "capacity_exemption_history"
TEXT_LIT tb_s_status_w, "status"
TEXT_LIT tb_s_group_w,  "group"
TEXT_LIT tb_s_left_status, "left_status"
TEXT_LIT tb_s_left_why1,   "issue left the applicable status set ("
TEXT_LIT tb_s_left_why2,   " -> "
// Event types
tb_ev_created:          .ascii "created"
tb_ev_updated:          .ascii "updated"
tb_ev_status:           .ascii "status_changed"
tb_ev_priority:         .ascii "priority_changed"
tb_ev_assignee:         .ascii "assignee_changed"
tb_ev_closed:           .ascii "closed"
tb_ev_reopened:         .ascii "reopened"
tb_ev_deleted:          .ascii "deleted"
tb_ev_commented:        .ascii "commented"
tb_ev_lbl_add:          .ascii "label_added"
tb_ev_lbl_rem:          .ascii "label_removed"
tb_ev_dep_add:          .ascii "dependency_added"
tb_ev_dep_rem:          .ascii "dependency_removed"
tb_ev_bypass:           .ascii "workflow_policy_bypassed"
tb_s_lbrack:            .ascii "["
tb_s_rbrack:            .ascii "]"
tb_s_jcomma:            .ascii ","
// Event comment fragments
tb_c_created:           .ascii "Created issue: "
tb_c_title:             .ascii "Title changed"
tb_c_deleted:           .ascii "Deleted issue: "
tb_c_lbl_add:           .ascii "Added label "
tb_c_lbl_set:           .ascii "Labels "
tb_c_lbl_gone:          .ascii "removed: "
tb_c_lbl_new:           .ascii "added: "
tb_c_lbl_semi:          .ascii "; "
tb_c_lbl_comma:         .ascii ", "
tb_c_parent_set:        .ascii "Set parent to "
tb_c_parent_gone:       .ascii "Removed parent"
tb_c_lbl_rem:           .ascii "Removed label "
tb_c_dep_add:           .ascii "Added dependency on "
tb_c_dep_rem:           .ascii "Removed dependency on "
tb_c_rem_prefix:        .ascii "Removed "
tb_c_rem_suffix:        .ascii " dependency links"
tb_c_lparen:            .ascii " ("
tb_c_rparen:            .ascii ")"
// Metadata keys
tb_mk_hash:             .ascii "jsonl_content_hash"
tb_mk_export_time:      .ascii "last_export_time"
tb_mk_import_time:      .ascii "last_import_time"
tb_mk_needs_flush:      .ascii "needs_flush"
tb_mk_row_hashes:       .ascii "jsonl_row_hashes"
tb_mk_receipt_ver:      .ascii "jsonl_row_receipt_version"
tb_mk_unimported:       .ascii "jsonl_unimported_source"
TEXT_LIT tb_mk_witness, "runtime_schema_witness_v1"
TEXT_LIT tb_mv_witness, "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-"
tb_mk_blocked_state:    .ascii "blocked_cache_state"
tb_mk_fast_witness:     .ascii "jsonl_fast_witness"
tb_mk_mtime:            .ascii "jsonl_mtime"
tb_mk_size:             .ascii "jsonl_size"
TEXT_LIT tb_mk_purged,      "purged_ids_pending_export"
TEXT_LIT tb_mk_omitted,     "import_omitted_ids"
TEXT_LIT tb_mk_merge1,      "sync_merge_pending_v1"
TEXT_LIT tb_mk_merge2,      "sync_merge_pending_v2"
// Attribution env vars (refuse if set & non-blank)
tb_env_agent:           .asciz "BR_AGENT_NAME="
tb_env_harness:         .asciz "BR_HARNESS="
tb_env_model:           .asciz "BR_MODEL="
tb_env_session:         .asciz "BR_SESSION="

TEXT

// ============================================================================
// Section 1: Low-level helpers
// ============================================================================

// tb_memcpy(x0 = dst, x1 = src, x2 = n). Leaf; clobbers x0-x4.
tb_memcpy:
    cbz x2, 3f
1:  cmp x2, #16
    b.lo 2f
    ldp x3, x4, [x1], #16
    stp x3, x4, [x0], #16
    sub x2, x2, #16
    cbnz x2, 1b
    ret
2:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 2b
3:  ret

// tb_dup_str(x0 = const STR *src, x1 = STR *dst): copies bytes into arena so B-tree page mutations cannot alias.
tb_dup_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1                     // dst
    ldp x20, x21, [x0]              // p, n
    cbz x20, 1f
    cbz x21, 2f
    mov x0, x21
    bl SYM(arena_alloc)
    stp x0, x21, [x19]
    mov x1, x20
    mov x2, x21
    bl tb_memcpy
    b 3f
1:  stp xzr, xzr, [x19]
    b 3f
2:  ADDR x9, tb_s_dot
    stp x9, xzr, [x19]
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_dup_vals(x0 = DB_VAL *vals, x1 = uint64_t count): arena-copies every TEXT/BLOB value in vals[0..count-1].
tb_dup_vals:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 3f
    ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.eq 2f
    cmp x9, #DB_VAL_BLOB
    b.ne 25f
2:  add x0, x19, #DV_PTR
    add x1, x19, #DV_PTR
    bl tb_dup_str
25: add x19, x19, #DV_SIZE
    sub x20, x20, #1
    b 1b
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_vec_push(x0 = VEC *, x1 = item_size) -> x0 = pointer to zeroed new slot.
tb_vec_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #V_P]
    ldr x9, [x19, #V_CAP]
    cmp x22, x9
    b.lo 2f
    lsl x9, x9, #1
    mov x10, #16
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #V_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #V_P]
    cbz x22, 1f
    mov x1, x21
    mul x2, x22, x20
    mov x21, x0
    bl tb_memcpy
    b 2f
1:  mov x21, x0
2:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #V_N]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_str_eq(x0 = const STR *a, x1 = const uint8_t *b, x2 = uint64_t blen) -> x0 (1 or 0)
tb_str_eq:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.ne 1f
    cbz x2, 2f
    mov x0, x9
    b SYM(k_equal)
1:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// tb_str_eq_str(x0 = const STR *a, x1 = const STR *b) -> x0 (1 or 0)
tb_str_eq_str:
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x3, x5
    b.ne 1f
    cbz x3, 2f
    mov x0, x2
    mov x1, x4
    mov x2, x3
    b SYM(k_equal)
1:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// tb_c_len(x0 = const char *s) -> x0 = len. Leaf.
tb_c_len:
    mov x1, x0
1:  ldrb w2, [x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:  sub x0, x1, x0
    ret

// tb_is_blank(x0 = const uint8_t *p, x1 = uint64_t n) -> x0 (1 if empty/Unicode-blank, else 0)
tb_is_blank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbz x0, 1f
    cbz x1, 1f
    add x19, x0, x1
    mov x1, x19
    bl SYM(skip_white)
    cmp x0, x19
    cset x0, eq
    b 2f
1:  mov x0, #1
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tb_trim_str(x0 = const STR *in, x1 = STR *out): trims leading and trailing Unicode whitespace.
tb_trim_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1                     // out
    ldp x20, x21, [x0]              // p, n
    cbz x20, 8f
    cbz x21, 8f
    add x22, x20, x21               // end
    mov x0, x20
    mov x1, x22
    bl SYM(skip_white)
    mov x20, x0                     // start after leading ws
    cmp x20, x22
    b.hs 8f
    mov x21, x20                    // cur
    mov x23, x20                    // last_nonws_end
1:  cmp x21, x22
    b.hs 4f
    mov x0, x21
    mov x1, x22
    bl SYM(white)
    cbnz x0, 2f
    add x21, x21, #1
    mov x23, x21
    b 1b
2:  add x21, x21, x0
    b 1b
4:  sub x9, x23, x20
    stp x20, x9, [x19]
    b 10f
8:  stp xzr, xzr, [x19]
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_has_wisp_marker(x0 = const uint8_t *p, x1 = uint64_t n) -> x0 (1 if contains "-wisp-", else 0). Leaf.
tb_has_wisp_marker:
    cmp x1, #6
    b.lo 9f
    sub x2, x1, #6
    mov x3, #0
1:  add x4, x0, x3
    ldrb w5, [x4]
    cmp w5, #'-'
    b.ne 2f
    ldrb w5, [x4, #1]
    cmp w5, #'w'
    b.ne 2f
    ldrb w5, [x4, #2]
    cmp w5, #'i'
    b.ne 2f
    ldrb w5, [x4, #3]
    cmp w5, #'s'
    b.ne 2f
    ldrb w5, [x4, #4]
    cmp w5, #'p'
    b.ne 2f
    ldrb w5, [x4, #5]
    cmp w5, #'-'
    b.eq 8f
2:  cmp x3, x2
    b.hs 9f
    add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// tb_is_terminal(x0 = const uint8_t *p, x1 = uint64_t n) -> x0 (1 if "closed" or "tombstone")
tb_is_terminal:
    cmp x1, #6
    b.eq 1f
    cmp x1, #9
    b.eq 2f
    mov x0, #0
    ret
1:  ADDR x1, tb_s_closed
    mov x2, #6
    b SYM(k_equal)
2:  ADDR x1, tb_s_tombstone
    mov x2, #9
    b SYM(k_equal)

// tb_is_direct_blocking_type(x0 = p, x1 = n) -> x0 (1 if blocks/conditional-blocks/waits-for)
tb_is_direct_blocking_type:
    cmp x1, #6
    b.eq 1f
    cmp x1, #18
    b.eq 2f
    cmp x1, #9
    b.eq 3f
    mov x0, #0
    ret
1:  ADDR x1, tb_s_blocks
    mov x2, #6
    b SYM(k_equal)
2:  ADDR x1, tb_s_cond_blocks
    mov x2, #18
    b SYM(k_equal)
3:  ADDR x1, tb_s_waits_for
    mov x2, #9
    b SYM(k_equal)

// tb_is_blocking_type(x0 = p, x1 = n) -> x0 (1 if blocks/parent-child/conditional-blocks/waits-for)
tb_is_blocking_type:
    cmp x1, #12
    b.eq 1f
    b tb_is_direct_blocking_type
1:  ADDR x1, tb_s_parent_child
    mov x2, #12
    b SYM(k_equal)

// tb_check_one_env(x0 = const char *name) -> x0 (0 if unset/blank, NOT_MINE if set & non-blank)
tb_check_one_env:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    bl tb_c_len
    mov x1, x0
    mov x0, x19
    bl tb_is_blank
    cbnz x0, 8f
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tb_check_attr_envs(void) -> x0 (0 if none of BR_AGENT_NAME/BR_HARNESS/BR_MODEL/BR_SESSION is set & non-blank, else NOT_MINE)
tb_check_attr_envs:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, tb_env_agent
    bl tb_check_one_env
    cbnz x0, 9f
    ADDR x0, tb_env_harness
    bl tb_check_one_env
    cbnz x0, 9f
    ADDR x0, tb_env_model
    bl tb_check_one_env
    cbnz x0, 9f
    ADDR x0, tb_env_session
    bl tb_check_one_env
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #16
    ret

// tb_concat2(x0 = p1, x1 = n1, x2 = p2, x3 = n2, x4 = STR *out): arena-allocated concatenation.
tb_concat2:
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
    add x24, x20, x22
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x23]
    mov x23, x0
    mov x1, x19
    mov x2, x20
    bl tb_memcpy
    add x0, x23, x20
    mov x1, x21
    mov x2, x22
    bl tb_memcpy
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_concat_dep_msg(x0 = prefix_p, x1 = prefix_n, x2 = target_p, x3 = target_n, x4 = const STR *type, x5 = STR *out)
// Builds "<prefix><target> (<type>)" in arena.
tb_concat_dep_msg:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x23, x24, [x4]              // type.p, type.n
    mov x25, x5                     // out
    add x26, x20, x22
    add x26, x26, x24
    add x26, x26, #3                // " (" + ")"
    mov x0, x26
    bl SYM(arena_alloc)
    stp x0, x26, [x25]
    mov x25, x0                     // cur
    mov x1, x19
    mov x2, x20
    bl tb_memcpy
    add x25, x25, x20
    mov x0, x25
    mov x1, x21
    mov x2, x22
    bl tb_memcpy
    add x25, x25, x22
    mov w9, #' '
    strb w9, [x25], #1
    mov w9, #'('
    strb w9, [x25], #1
    mov x0, x25
    mov x1, x23
    mov x2, x24
    bl tb_memcpy
    add x25, x25, x24
    mov w9, #')'
    strb w9, [x25]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Section 2: Date & Content Hash Helpers
// ============================================================================

// tb_valid_date(x0 = const DATE *d) -> x0 (0 or NOT_MINE). Leaf.
tb_valid_date:
    ldr x1, [x0]                    // sec (signed, 0000-01-01 .. 9999-12-31)
    ldr w2, [x0, #8]                // ns
    movz x3, #0x8400
    movk x3, #0x868b, lsl #16
    movk x3, #0xfff1, lsl #32
    movk x3, #0xffff, lsl #48       // -62167219200 (0000-01-01T00:00:00Z)
    cmp x1, x3
    b.lt 9f
    movz x3, #0x417f
    movk x3, #0xfff4, lsl #16
    movk x3, #0x003a, lsl #32       // 253402300799 (9999-12-31T23:59:59Z)
    cmp x1, x3
    b.gt 9f
    movz x3, #0x9400
    movk x3, #0x7735, lsl #16       // 2000000000 (supports leap second :60)
    cmp x2, x3
    b.hs 9f
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// tb_fmt_rfc3339_plus(x0 = const DATE *d, x1 = STR *out): formats into arena with "+00:00" suffix.
tb_fmt_rfc3339_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1                     // out
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // saved len
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1                  // drop 'Z'
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, tb_s_utc_plus
    mov x1, #6
    bl SYM(out_bytes)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21                // len
    str x21, [x20, #CTX_OUT_LEN]    // restore out_len
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x19]
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl tb_memcpy
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_fmt_sqlite_space(x0 = const DATE *d, x1 = STR *out): formats "YYYY-MM-DD HH:MM:SS" (19B) into arena.
tb_fmt_sqlite_space:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = DATE with ns=0
    mov x19, x1                     // out
    ldr x9, [x0]                    // sec
    str x9, [sp, #48]
    str xzr, [sp, #56]              // ns = 0
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    add x0, sp, #48
    bl SYM(out_date)
    str x21, [x20, #CTX_OUT_LEN]    // restore
    mov x0, #19
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, #19
    bl tb_memcpy
    mov w9, #' '
    strb w9, [x22, #10]
    mov x9, #19
    stp x22, x9, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_parse_date_any(x0 = p, x1 = n, x2 = DATE *out) -> 0 or NOT_MINE.
// Accepts RFC 3339 (Z or offset) AND 19-byte SQLite "YYYY-MM-DD HH:MM:SS".
tb_parse_date_any:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = 20-byte temp buffer
    cmp x1, #19
    b.ne 1f
    ldrb w9, [x0, #10]
    cmp w9, #' '
    b.ne 1f
    mov x19, x2
    add x20, sp, #32
    mov x9, #0
0:  ldrb w10, [x0, x9]
    strb w10, [x20, x9]
    add x9, x9, #1
    cmp x9, #19
    b.lo 0b
    mov w10, #'T'
    strb w10, [x20, #10]
    mov w10, #'Z'
    strb w10, [x20, #19]
    mov x0, x20
    mov x1, #20
    mov x2, x19
1:  bl SYM(date_read)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_date_to_rfc_plus(x0 = p, x1 = n, x2 = STR *out) -> 0 or NOT_MINE.
tb_date_to_rfc_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = DATE
    mov x19, x2
    add x2, sp, #32
    bl tb_parse_date_any
    cbnz x0, 9f
    add x0, sp, #32
    bl tb_valid_date
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    bl tb_fmt_rfc3339_plus
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_issue_str(x0 = const ISSUE *iss, x1 = uint64_t off, x2 = STR *out) -> 0 or NOT_MINE.
// Resolves I_RAW via issue_text and validates UTF-8.
tb_issue_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [x19]
    cbz x0, 8f
    cbz x1, 8f
    bl SYM(k_utf8)
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tb_hash_field(x0 = const uint8_t *p, x1 = uint64_t n): appends u64_le(n) + bytes to g_ctx out buffer.
tb_hash_field:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..39] = u64 length
    mov x19, x0
    mov x20, x1
    cbnz x19, 1f
    mov x20, #0
1:  str x20, [sp, #32]
    add x0, sp, #32
    mov x1, #8
    bl SYM(out_bytes)
    cbz x20, 2f
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_hash_issue_field(x0 = const ISSUE *iss, x1 = uint64_t off) -> 0 or NOT_MINE.
tb_hash_issue_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16..31] = STR
    add x2, sp, #16
    bl tb_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl tb_hash_field
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #32
    ret

// tb_content_hash(x0 = const ISSUE *iss, x1 = STR *hex_out) -> 0 or NOT_MINE.
// Exact v0.7.6:src/util/hash.rs length-prefixed SHA-256 hex digest (64 lowercase bytes in arena).
tb_content_hash:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = sha256 digest (32B)
    // [sp, #80..95] = STR temp (16B)
    // [sp, #96..103] = priority digit byte
    mov x19, x0                     // iss
    mov x20, x1                     // hex_out
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]    // saved out len

    // 1..5: title, description, design, acceptance_criteria, notes
    mov x0, x19
    mov x1, #I_TITLE
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DESCRIPTION
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DESIGN
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_NOTES
    bl tb_hash_issue_field
    cbnz x0, 9f
    // 6: status
    mov x0, x19
    mov x1, #I_STATUS
    bl tb_hash_issue_field
    cbnz x0, 9f
    // 7: priority ("0".."4")
    ldr w9, [x19, #I_PRIORITY]
    cmp w9, #4
    b.hi 9f
    add w9, w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #96
    mov x1, #1
    bl tb_hash_field
    // 8..13: issue_type, assignee, owner, created_by, external_ref, source_system
    mov x0, x19
    mov x1, #I_TYPE
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ASSIGNEE
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_OWNER
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_CREATED_BY
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_EXTERNAL_REF
    bl tb_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_SOURCE_SYSTEM
    bl tb_hash_issue_field
    cbnz x0, 9f
    // 14: pinned ? "pinned" : ""
    ldr w9, [x19, #I_BITS]
    tbz w9, #0, 1f
    ADDR x0, tb_s_pinned
    mov x1, #6
    b 2f
1:  mov x0, #0
    mov x1, #0
2:  bl tb_hash_field
    // 15: is_template ? "template" : ""
    ldr w9, [x19, #I_BITS]
    tbz w9, #1, 3f
    ADDR x0, tb_s_template
    mov x1, #8
    b 4f
3:  mov x0, #0
    mov x1, #0
4:  bl tb_hash_field
    // 16..32: 17 constant placeholders (137 bytes)
    ADDR x0, tb_hash_tail
    mov x1, #137
    bl SYM(out_bytes)
    // Optional suffix: if prerequisites is non-empty, field("prerequisites") + field(prerequisites)
    mov x0, x19
    mov x1, #I_PREREQUISITES
    add x2, sp, #80
    bl tb_issue_str
    cbnz x0, 9f
    ldp x9, x10, [sp, #80]
    cbz x9, 5f
    cbz x10, 5f
    ADDR x0, tb_s_prereq
    mov x1, #13
    bl tb_hash_field
    ldp x0, x1, [sp, #80]
    bl tb_hash_field

5:  // Hash out_buf[x22 .. cur_len], restore out_len, hex32 into arena
    ldr x9, [x21, #CTX_OUT_LEN]
    sub x1, x9, x22
    ldr x0, [x21, #CTX_OUT_PTR]
    add x0, x0, x22
    str x22, [x21, #CTX_OUT_LEN]
    add x2, sp, #48
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [x20]
    mov x1, x0
    add x0, sp, #48
    bl SYM(hex32)
    mov x0, #0
    b 10f
9:  str x22, [x21, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// Section 3: View Overlay, Schema Root Resolution & Generic B-tree Primitives
// ============================================================================

// tb_sync_view(x0 = TB_CTX *tc): updates tc->view to reflect all dirty/new pages in tc->pager.
tb_sync_view:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // tc
    ldr x20, [x19, #TC_PAGER]       // pager
    ldr w21, [x20, #PG_PAGE_COUNT]  // cur_pc (u32)
    str x21, [x19, #(TC_VIEW + DB_PAGE_COUNT)]
    ldr x9, [x19, #TC_VIEW_CAP]
    cmp x21, x9
    b.lo 3f
    // Reallocate wal_table with room for cur_pc + 64
    add x22, x21, #64
    str x22, [x19, #TC_VIEW_CAP]
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x10, x0                     // new wt
    // Copy committed db->wal_table (if any)
    ldr x11, [x19, #TC_CH]
    ldr x11, [x11, #CH_DB]
    ldr x12, [x11, #DB_WAL_TABLE]
    cbz x12, 2f
    ldr x13, [x11, #DB_PAGE_COUNT]
    cmp x13, x21
    csel x13, x21, x13, hi          // n = min(db->page_count, cur_pc)
    mov x14, #1
1:  cmp x14, x13
    b.hi 2f
    ldr x15, [x12, x14, lsl #3]
    str x15, [x10, x14, lsl #3]
    add x14, x14, #1
    b 1b
2:  str x10, [x19, #(TC_VIEW + DB_WAL_TABLE)]
    str wzr, [x19, #TC_VIEW_NDIRTY] // replay all dirty pages into fresh table

3:  // Overlay pager->dirty[view_ndirty .. ndirty-1]
    ldr w9, [x19, #TC_VIEW_NDIRTY]
    ldr w10, [x20, #PG_NDIRTY]
    cmp w9, w10
    b.hs 5f
    ldr x11, [x19, #(TC_VIEW + DB_WAL_TABLE)]
    ldr x12, [x20, #PG_DIRTY]
    ldr x13, [x20, #PG_PAGES]
4:  cmp w9, w10
    b.hs 45f
    ldr w14, [x12, x9, lsl #2]      // pgno
    cbz w14, 41f
    cmp w14, w21
    b.hi 41f
    ldr x15, [x13, x14, lsl #3]     // dirty copy ptr
    str x15, [x11, x14, lsl #3]
41: add w9, w9, #1
    b 4b
45: str w10, [x19, #TC_VIEW_NDIRTY]
5:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_schema_cb(x0 = const DB_ROW *row, x1 = TB_ROOTS *roots) -> 0 or NOT_MINE.
tb_schema_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..183] = DB_VAL vals[5] (120B)
    // [sp, #192] = ncols
    mov x19, x1                     // roots
    add x1, sp, #64
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 0b
    mov x2, #5
    add x3, sp, #192
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #192]
    cmp x9, #5
    b.ne 9f
    // Check col 0 (type), col 1 (name), col 2 (tbl_name) are TEXT, col 3 (rootpage) is INT
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(64 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    // Determine kind: 0=table, 1=index, 2=other
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_table
    mov x2, #5
    bl tb_str_eq
    cbnz x0, 1f
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_index
    mov x2, #5
    bl tb_str_eq
    cbz x0, 8f                      // trigger/view: ignore unless checked elsewhere (db_open rejects them)
    mov w20, #1                     // index
    b 2f
1:  mov w20, #0                     // table
2:  ldp x21, x22, [sp, #(64 + 1 * DV_SIZE + DV_PTR)] // name.p, name.n
    ldr x23, [sp, #(64 + 3 * DV_SIZE + DV_INT)]      // rootpage
    // Scan tb_schema_table
    ADDR x24, tb_schema_table
3:  ldrb w9, [x24]
    cmp w9, #255
    b.eq 5f                         // not in our 61 slots
    ldrb w10, [x24, #1]             // expected kind
    ldrb w11, [x24, #2]             // expected len
    add x12, x24, #3                // expected name ptr
    cmp w10, w20
    b.ne 4f
    cmp x11, x22
    b.ne 4f
    mov x0, x21
    mov x1, x12
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 4f
    // Matched slot w9! Rootpage must be valid (> 0) and not already set
    cbz x23, 9f
    ldrb w9, [x24]
    ldr w10, [x19, x9, lsl #2]
    cbnz w10, 9f
    str w23, [x19, x9, lsl #2]
    b 8f
4:  ldrb w11, [x24, #2]
    add x24, x24, #3
    add x24, x24, x11
    b 3b

5:  // Unmatched row: if it's an index on one of our 12 mutated tables -> NOT_MINE!
    // Exception: plain user-added index on issues(title) (validated by db.S::L_is_added_index) -> track in TR_ADDED_TITLE!
    cbz w20, 8f                     // unmatched table is fine
    ADDR x9, SYM(g_mend_alone)      // write_ready_rows has looked whether it's one on `metadata`
    ldr x9, [x9]
    cbnz x9, 8f
    ldp x21, x22, [sp, #(64 + 2 * DV_SIZE + DV_PTR)] // tbl_name
    cmp x22, #6
    b.ne 55f
    mov x0, x21
    ADDR x1, tb_s_issues
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 55f
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 55f
    ldp x9, x10, [sp, #(64 + 4 * DV_SIZE + DV_PTR)]  // sql.p, sql.n
    cmp x10, #7
    b.lo 55f
    add x0, x9, x10
    sub x0, x0, #7
    ADDR x1, tb_s_paren_title
    mov x2, #7
    bl SYM(k_equal)
    cbz x0, 55f
    cbz x23, 9f
    ldr w10, [x19, #TR_ADDED_TITLE]
    cbnz w10, 9f                    // at most one added issues(title) index
    str w23, [x19, #TR_ADDED_TITLE]
    b 8f
55: ADDR x24, tb_mutated_tbls
6:  ldrb w11, [x24]
    cbz w11, 8f
    add x12, x24, #1
    cmp x11, x22
    b.ne 7f
    mov x0, x21
    mov x1, x12
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 9f                     // unknown index on a table we mutate -> NOT_MINE!
7:  ldrb w11, [x24]
    add x24, x24, #1
    add x24, x24, x11
    b 6b

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// tb_init_ctx(x0 = CHANGE *ch, x1 = TB_CTX **out) -> 0 or NOT_MINE.
tb_init_ctx:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // ch
    mov x20, x1                     // out
    cbz x19, 9f
    ldr x9, [x19, #CH_PAGER]
    cbz x9, 9f
    ldr x10, [x19, #CH_DB]
    cbz x10, 9f
    add x0, x19, #CH_NOW
    bl tb_valid_date
    cbnz x0, 9f

    mov x0, #TC_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // tc
    str x19, [x21, #TC_CH]
    ldr x9, [x19, #CH_PAGER]
    str x9, [x21, #TC_PAGER]
    // Copy DB (256 bytes) into tc->view
    add x0, x21, #TC_VIEW
    ldr x1, [x19, #CH_DB]
    mov x2, #DB_SIZE
    bl tb_memcpy
    mov x0, x21
    bl tb_sync_view

    // Format now_rfc (+00:00) and now_space (YYYY-MM-DD HH:MM:SS)
    add x0, x19, #CH_NOW
    add x1, x21, #TC_NOW_RFC
    bl tb_fmt_rfc3339_plus
    add x0, x19, #CH_NOW
    add x1, x21, #TC_NOW_SPACE
    bl tb_fmt_sqlite_space

    // Walk sqlite_master (root 1) to populate all 61 rootpages
    add x0, x21, #TC_VIEW
    mov w1, #1
    ADDR x2, tb_schema_cb
    add x3, x21, #TC_ROOTS
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Verify all 61 slots are non-zero
    add x9, x21, #TC_ROOTS
    mov x10, #0
1:  ldr w11, [x9, x10, lsl #2]
    cbz w11, 9f
    add x10, x10, #1
    cmp x10, #TR_COUNT
    b.lo 1b

    mov x0, x19                     // before the first change: the rows that br puts right when it opens a database
    add x1, x21, #TC_VIEW
    bl SYM(mend_rows)
    cbnz x0, 9f
    mov x0, x21
    bl tb_sync_view
    str x21, [x20]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- DB_VAL setter leaf helpers (x0 = DB_VAL *)
tb_set_null:
    stp xzr, xzr, [x0]
    str xzr, [x0, #16]
    ret

tb_set_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #16]
    ret

// tb_set_text(x0 = DB_VAL *, x1 = p, x2 = n): always TEXT (uses tb_s_dot for non-null empty ptr).
tb_set_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    cbnz x1, 1f
    ADDR x1, tb_s_dot
    mov x2, #0
1:  stp x1, x2, [x0, #DV_PTR]
    ret

// tb_set_text_nonempty(x0 = DB_VAL *, x1 = p, x2 = n): NULL if p==0 || n==0, else TEXT.
tb_set_text_nonempty:
    cbz x1, 1f
    cbz x2, 1f
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret
1:  b tb_set_null

// tb_set_text_opt(x0 = DB_VAL *, x1 = p, x2 = n): NULL if p==0, else TEXT (preserving explicit "").
tb_set_text_opt:
    cbz x1, 1f
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret
1:  b tb_set_null

// tb_hurt_op(the same): of the index whose first page is hurt (g_hurt). `br` changes one that has all rows only when the entry isn't the same
// afterwards, and one that has some rows also when it is: then its engine finds the page, and so does this port.
tb_hurt_op:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR key
    ADDR x19, SYM(g_hurt)
    mov x20, x4
    ldr x9, [x19, #HU_PARTIAL]
    cbnz x9, 7f
    cmp x20, #2
    b.eq 8f
    mov x0, x2
    mov x1, x3
    add x2, sp, #32
    bl SYM(record_make)
    ldp x1, x3, [x19, #HU_LEFT]
    cbnz x20, 2f
    cbnz x3, 7f
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x19, #HU_LEFT]
    b 8f
2:  ldp x0, x2, [sp, #32]
    cmp x2, x3
    b.ne 7f
    bl SYM(k_equal)
    cbz x0, 7f
    stp xzr, xzr, [x19, #HU_LEFT]
8:  mov x0, #0
    b 9f
7:  ldr x9, [x19, #HU_PAGE]
    str x9, [x19, #HU_TOUCHED]
    mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_hurt_issue(x0 = PAGER *, x1 = const TB_ROOTS *, x2 = const DB_VAL vals[39], x3 = rowid) -> 0, or NOT_MINE where a change of this row, whichever
// it is, has something to say to the hurt index
tb_hurt_issue:
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_INDEX]
    cbz x9, 8f
    mov x4, #2
    b tb_issue_indexes
8:  mov x0, #0
    ret

// tb_idx_op(x0 = PAGER *, w1 = root, x2 = const DB_VAL *vals, x3 = ncols, x4 = 1 put, 0 drop, 2 only tb_hurt_issue's question) -> 0 or NOT_MINE.
tb_idx_op:
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_PAGE]
    cbz x9, 5f
    uxtw x10, w1
    cmp x9, x10
    b.eq tb_hurt_op
5:  cmp x4, #2
    b.ne 6f
    mov x0, #0
    ret
6:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR key
    mov x19, x0                     // pager
    mov w20, w1                     // root
    mov x21, x4                     // is_put
    mov x0, x2
    mov x1, x3
    add x2, sp, #48
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #48
    cbz x21, 1f
    bl SYM(index_put)
    b 2f
1:  bl SYM(index_drop)
2:  cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_idx_op_lax(x0 = PAGER *, w1 = root, x2 = const DB_VAL *vals, x3 = ncols, x4 = is_put) -> 0 or NOT_MINE.
// Like tb_idx_op for partial indexes (TR_I_READY, TR_I_ACTIVE): treats index_drop returning 1 (key already absent) as 0.
tb_idx_op_lax:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR key
    mov x19, x0
    mov w20, w1
    mov x21, x4
    mov x0, x2
    mov x1, x3
    add x2, sp, #48
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #48
    cbz x21, 1f
    bl SYM(index_put)
    cbnz x0, 9f
    b 8f
1:  bl SYM(index_drop)
    tbnz x0, #63, 9f                // corruption (< 0) -> NOT_MINE; 0 (dropped) or 1 (absent) -> OK
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Callback for change_comment fallback when sqlite_autoindex_issues_1 is damaged:
// ctx = { STR id (16), int64_t rowid (8), uint64_t cnt (8) }
tb_scan_issue_id_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL col 0
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x2, [sp, #(32 + DV_PTR)]
    ldp x1, x9, [x20, #0]
    cmp x2, x9
    b.ne 8f
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [x20, #24]
    add x9, x9, #1
    str x9, [x20, #24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t issue_row_of(const DB *db, const STR *id): how many rows of `issues` have this very id, without any index; or NOT_MINE
FN(issue_row_of)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    // [sp, #16]: what the callback wants
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #16]
    stp xzr, xzr, [sp, #32]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, tb_scan_issue_id_cb
    add x3, sp, #16
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x0, [sp, #40]
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #48
    ret
END(issue_row_of)

// Callback for tb_find_one_text: ctx = { int64_t rowid, uint64_t count, uint64_t ncols_expected }
tb_find_one_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..103] = DB_VAL[3] (72B), [sp, #104] = ncols
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    add x3, sp, #104
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #104]              // ncols
    cmp x9, #2
    b.lo 9f
    sub x9, x9, #1                  // last col = rowid
    add x10, x9, x9, lsl #1
    add x11, sp, #32
    add x11, x11, x10, lsl #3       // &vals[ncols - 1]
    ldr x12, [x11, #DV_TYPE]
    cmp x12, #DB_VAL_INT
    b.ne 9f
    ldr x12, [x11, #DV_INT]
    ldr x13, [x19, #8]              // count
    cbnz x13, 1f
    str x12, [x19, #0]              // save first rowid
1:  add x13, x13, #1
    str x13, [x19, #8]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tb_find_one_text(x0 = TB_CTX *tc, w1 = idx_root, x2 = const STR *key, x3 = int64_t *rowid_out, x4 = uint64_t *cnt_out) -> 0 or NOT_MINE.
tb_find_one_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = { rowid, count }
    mov x19, x3
    mov x20, x4
    stp xzr, xzr, [sp, #32]
    add x0, x0, #TC_VIEW
    ldp x2, x3, [x2]                // key.p, key.n
    ADDR x4, tb_find_one_cb
    add x5, sp, #32
    bl SYM(index_seek)
    cbnz x0, 9f
    ldp x9, x10, [sp, #32]
    cbz x19, 1f
    str x9, [x19]
1:  cbz x20, 2f
    str x10, [x20]
2:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Callback for tb_find_all_text: ctx = VEC * of int64_t rowids (supports up to 4-col index keys).
tb_find_all_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..127] = DB_VAL[4] (96B), [sp, #128] = ncols
    mov x19, x1                     // VEC *
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #96
    b.lo 0b
    mov x2, #4
    add x3, sp, #128
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #128]
    cmp x9, #2
    b.lo 9f
    sub x9, x9, #1
    add x10, x9, x9, lsl #1
    add x11, sp, #32
    add x11, x11, x10, lsl #3
    ldr x12, [x11, #DV_TYPE]
    cmp x12, #DB_VAL_INT
    b.ne 9f
    ldr x12, [x11, #DV_INT]
    str x12, [sp, #136]
    mov x0, x19
    mov x1, #8
    bl tb_vec_push
    ldr x12, [sp, #136]
    str x12, [x0]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tb_find_all_text(x0 = TB_CTX *tc, w1 = idx_root, x2 = const STR *key, x3 = VEC *rowids_out) -> 0 or NOT_MINE.
tb_find_all_text:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp xzr, xzr, [x3, #V_P]
    str xzr, [x3, #V_CAP]
    mov x5, x3
    add x0, x0, #TC_VIEW
    ldp x2, x3, [x2]
    ADDR x4, tb_find_all_cb
    bl SYM(index_seek)
    ldp x29, x30, [sp], #16
    ret

// Callback for sqlite_sequence walk: ctx = { STR name (0..15), int64_t found_rowid (16), int64_t seq (24) }
tb_seq_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2] (48B), [sp, #80] = ncols
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32 + DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ldp x1, x2, [x20]
    bl tb_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_INT)]
    str x9, [x20, #24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tb_next_seq(x0 = TB_CTX *tc, w1 = tbl_root, x2 = name_p, x3 = name_n, x4 = int64_t *out_id) -> 0 or NOT_MINE.
// Allocates next AUTOINCREMENT id = max(table_last, sqlite_sequence[name]) + 1 and updates sqlite_sequence.
tb_next_seq:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = seq_ctx { name.p, name.n, found_rowid, seq_val }
    // [sp, #80..87]   = max_rowid
    // [sp, #88..135]  = DB_VAL[2] (48B)
    // [sp, #136..151] = STR rec (16B)
    mov x19, x0                     // tc
    mov w20, w1                     // tbl_root
    stp x2, x3, [sp, #48]
    stp xzr, xzr, [sp, #64]
    mov x21, x4                     // out_id

    ldr x0, [x19, #TC_PAGER]
    mov w1, w20
    add x2, sp, #80
    bl SYM(table_last)
    cbnz x0, 9f

    mov x0, x19
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    ADDR x2, tb_seq_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f

    ldr x22, [sp, #80]              // max_rowid
    ldr x9, [sp, #72]               // seq_val
    cmp x9, x22
    csel x22, x9, x22, gt
    tbnz x22, #63, 9f
    mov x9, #0x7fffffffffffffff
    cmp x22, x9
    b.hs 91f
    add x22, x22, #1                // next_id

    // Build (name, next_id) record
    add x0, sp, #88
    ldp x1, x2, [sp, #48]
    bl tb_set_text
    add x0, sp, #(88 + DV_SIZE)
    mov x1, x22
    bl tb_set_int
    add x0, sp, #88
    mov x1, #2
    add x2, sp, #136
    bl SYM(record_make)

    ldr x9, [sp, #64]               // found_rowid
    cbnz x9, 1f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    add x2, sp, #80
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    add x9, x9, #1
1:  ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    mov x2, x9
    add x3, sp, #136
    bl SYM(table_put)
    cbnz x0, 9f

    str x22, [x21]
    mov x0, #0
    b 10f
91: mov x0, #-2                     // SQLITE_FULL (AUTOINCREMENT at INT64_MAX)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// tb_has_any_row_cb: returns 1 on first row (used to check if capacity_exemptions is non-empty).
tb_has_any_row_cb:
    mov x0, #1
    ret

// ============================================================================
// Section 4: Per-Table Row & Index Mutators
// ============================================================================

// tb_copy_val(x0 = dst DB_VAL *, x1 = src const DB_VAL *). Leaf; clobbers x9-x11.
tb_copy_val:
    ldp x9, x10, [x1]
    ldr x11, [x1, #16]
    stp x9, x10, [x0]
    str x11, [x0, #16]
    ret

// tb_val_addr(x0 = vals_base, x1 = col_index) -> x0 = &vals[col_index]. Leaf.
tb_val_addr:
    add x9, x1, x1, lsl #1          // col * 3
    add x0, x0, x9, lsl #3          // base + col * 24
    ret

// tb_idx1(x0 = pager, w1 = root, x2 = &val0, x3 = rowid, x4 = is_put) -> 0 or NOT_MINE.
tb_idx1:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    // [sp, #16..63] = DB_VAL k[2] (48B)
    stp x0, x1, [sp, #64]           // save pager, root (temp)
    add x0, sp, #16
    mov x1, x2
    bl tb_copy_val
    add x0, sp, #(16 + DV_SIZE)
    mov x1, x3
    bl tb_set_int
    ldp x0, x1, [sp, #64]
    add x2, sp, #16
    mov x3, #2
    bl tb_idx_op
    ldp x29, x30, [sp], #80
    ret

// tb_id_is_new(x0 = TB_CTX *, x1 = const STR *id) -> 0 if no issue has it, else NOT_MINE: SQLite wouldn't take a second one either
tb_id_is_new:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x20
    mov x3, #0
    add x4, sp, #32
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cbz x9, 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_issue_indexes(x0 = PAGER *, x1 = const TB_ROOTS *, x2 = const DB_VAL vals[39], x3 = int64_t rowid, x4 = is_put) -> 0 or NOT_MINE.
// Maintains all 17 indexes on `issues` (including every partial index predicate from schema.rs).
tb_issue_indexes:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..159] = DB_VAL k[4] (96B)
    mov x19, x0                     // pager
    mov x20, x1                     // roots
    mov x21, x2                     // vals[39]
    mov x22, x3                     // rowid
    mov x23, x4                     // is_put

    // 1. sqlite_autoindex_issues_1: (col 0 [id], rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_ID]
    add x2, x21, #(0 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 2. idx_issues_status: (col 7, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_STATUS]
    add x2, x21, #(7 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 3. idx_issues_priority: (col 8, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_PRIORITY]
    add x2, x21, #(8 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 4. idx_issues_issue_type: (col 9, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_TYPE]
    add x2, x21, #(9 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 5. idx_issues_assignee: (col 10, rowid) WHERE assignee IS NOT NULL
    ldr x9, [x21, #(10 * DV_SIZE + DV_TYPE)]
    cbz x9, 1f
    mov x0, x19
    ldr w1, [x20, #TR_I_ASSIGNEE]
    add x2, x21, #(10 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
1:  // 6. idx_issues_created_at: (col 13, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_CREATED]
    add x2, x21, #(13 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 7. idx_issues_updated_at: (col 15, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_UPDATED]
    add x2, x21, #(15 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 8. idx_issues_content_hash: (col 1, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_I_HASH]
    add x2, x21, #(1 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 9. idx_issues_external_ref_unique: (col 21, rowid) WHERE external_ref IS NOT NULL
    ldr x9, [x21, #(21 * DV_SIZE + DV_TYPE)]
    cbz x9, 2f
    mov x0, x19
    ldr w1, [x20, #TR_I_EXTREF]
    add x2, x21, #(21 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
2:  // 10. idx_issues_ephemeral: (col 33, rowid) WHERE ephemeral = 1
    ldr x9, [x21, #(33 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 3f
    ldr x9, [x21, #(33 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 3f
    mov x0, x19
    ldr w1, [x20, #TR_I_EPHEMERAL]
    add x2, x21, #(33 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
3:  // 11. idx_issues_pinned: (col 34, rowid) WHERE pinned = 1
    ldr x9, [x21, #(34 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 4f
    ldr x9, [x21, #(34 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 4f
    mov x0, x19
    ldr w1, [x20, #TR_I_PINNED]
    add x2, x21, #(34 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
4:  // 12. idx_issues_tombstone: (col 7, rowid) WHERE status = 'tombstone'
    ldr x9, [x21, #(7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 5f
    add x0, x21, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl tb_str_eq
    cbz x0, 5f
    mov x0, x19
    ldr w1, [x20, #TR_I_TOMBSTONE]
    add x2, x21, #(7 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
5:  // 13. idx_issues_due_at: (col 19, rowid) WHERE due_at IS NOT NULL
    ldr x9, [x21, #(19 * DV_SIZE + DV_TYPE)]
    cbz x9, 6f
    mov x0, x19
    ldr w1, [x20, #TR_I_DUE]
    add x2, x21, #(19 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
6:  // 14. idx_issues_defer_until: (col 20, rowid) WHERE defer_until IS NOT NULL
    ldr x9, [x21, #(20 * DV_SIZE + DV_TYPE)]
    cbz x9, 7f
    mov x0, x19
    ldr w1, [x20, #TR_I_DEFER]
    add x2, x21, #(20 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
7:  // 15. idx_issues_status_priority_created: (col 7, col 8, col 13, rowid) — unconditional
    add x0, sp, #64
    add x1, x21, #(7 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(8 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    add x1, x21, #(13 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 3 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_I_SPC]
    add x2, sp, #64
    mov x3, #4
    mov x4, x23
    bl tb_idx_op
    cbnz x0, 9f
    // 16. idx_issues_ready: (col 7, col 8, col 13, rowid) WHERE status='open' AND ephemeral=0 AND pinned=0 AND is_template=0
    ldr x9, [x21, #(7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, x21, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_open
    mov x2, #4
    bl tb_str_eq
    cbz x0, 8f
    ldr x9, [x21, #(33 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [x21, #(33 * DV_SIZE + DV_INT)]
    cbnz x9, 8f
    ldr x9, [x21, #(34 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [x21, #(34 * DV_SIZE + DV_INT)]
    cbnz x9, 8f
    ldr x9, [x21, #(35 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [x21, #(35 * DV_SIZE + DV_INT)]
    cbnz x9, 8f
    mov x0, x19
    ldr w1, [x20, #TR_I_READY]
    add x2, sp, #64                 // k[0..3] still holds (col 7, col 8, col 13, rowid)
    mov x3, #4
    mov x4, x23
    bl tb_idx_op_lax
    cbnz x0, 9f
8:  // 17. idx_issues_list_active_order: (col 8, col 13, rowid)
    //     WHERE status NOT IN ('closed', 'tombstone') AND (is_template = 0 OR is_template IS NULL)
    ldr x9, [x21, #(7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 81f
    ldp x0, x1, [x21, #(7 * DV_SIZE + DV_PTR)]
    bl tb_is_terminal
    cbnz x0, 85f
81: ldr x9, [x21, #(35 * DV_SIZE + DV_TYPE)]
    cbz x9, 82f                     // NULL ok
    cmp x9, #DB_VAL_INT
    b.ne 85f
    ldr x9, [x21, #(35 * DV_SIZE + DV_INT)]
    cbnz x9, 85f
82: add x0, sp, #64
add x1, x21, #(8 * DV_SIZE)
bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(13 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_I_ACTIVE]
    add x2, sp, #64
    mov x3, #3
    mov x4, x23
    bl tb_idx_op_lax
    cbnz x0, 9f
85: // Optional user-added index on issues(title) (col 2, rowid)
    ldr w1, [x20, #TR_ADDED_TITLE]
    cbz w1, 86f
    mov x0, x19
    add x2, x21, #(2 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
86: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// Helper for tb_issue_build_vals: fill TEXT col (empty "" if missing) from ISSUE field.
// tb_bv_str(x0 = iss, x1 = field_off, x2 = DB_VAL *dst, x3 = mode[0=always_text, 1=null_if_empty, 2=null_if_ptr0, 3=dot_if_empty]) -> 0 or NOT_MINE.
tb_bv_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR
    mov x19, x2
    mov x20, x3
    add x2, sp, #32
    bl tb_issue_str
    cbnz x0, 9f
    ldp x1, x2, [sp, #32]
    mov x0, x19
    cbz x20, 1f
    cmp x20, #1
    b.eq 2f
    cmp x20, #2
    b.eq 3f
    // mode 3: "." if empty
    cbz x1, 31f
    cbnz x2, 1f
31: ADDR x1, tb_s_dot
    mov x2, #1
1:  bl tb_set_text
    b 8f
2:  bl tb_set_text_nonempty
    b 8f
3:  bl tb_set_text_opt
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Helper for tb_issue_build_vals: optional date column -> +00:00 TEXT or NULL.
// tb_bv_opt_date(x0 = iss, x1 = field_off, x2 = DB_VAL *dst) -> 0 or NOT_MINE.
tb_bv_opt_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR raw, [sp, #48..63] = STR formatted
    mov x19, x2
    mov x20, x1                     // field offset
    add x2, sp, #32
    bl tb_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    cbz x0, 1f
    cbz x1, 1f
    add x2, sp, #48
    bl tb_date_to_rfc_plus
    cbz x0, 05f
    // Allow chrono out-of-range RFC 3339 string ([+-]YYYY... +00:00) on I_DEFER_UNTIL and I_DUE_AT
    cmp x20, #I_DEFER_UNTIL
    b.eq 03f
    cmp x20, #I_DUE_AT
    b.ne 9f
03:
    ldp x9, x10, [sp, #32]
    cmp x10, #16
    b.lo 9f
    ldrb w11, [x9]
    cmp w11, #'+'
    b.eq 04f
    cmp w11, #'-'
    b.ne 9f
04: sub x11, x10, #6
    ldrb w12, [x9, x11]
    cmp w12, #'+'
    b.ne 9f
    stp x9, x10, [sp, #48]
05: mov x0, x19
    ldp x1, x2, [sp, #48]
    bl tb_set_text
    mov x0, #0
    b 10f
1:  mov x0, x19
    bl tb_set_null
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_issue_build_vals(x0 = TB_CTX *tc, x1 = const ISSUE *iss, x2 = DB_VAL vals[39]) -> 0 or NOT_MINE.
// Populates all 39 SQLite columns of `issues`, computes content_hash, and checks schema constraints.
tb_issue_build_vals:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR tmp1
    // [sp, #64..79] = STR tmp2
    // [sp, #80..95] = DATE tmp
    mov x19, x0                     // tc
    mov x20, x1                     // iss
    mov x21, x2                     // vals

    // 0: id (non-empty)
    mov x0, x20
    mov x1, #I_ID
    add x2, x21, #(0 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    ldr x9, [x21, #(0 * DV_SIZE + DV_LEN)]
    cbz x9, 9f

    // 1: content_hash (64 hex chars)
    mov x0, x20
    add x1, sp, #48
    bl tb_content_hash
    cbnz x0, 9f
    add x0, x21, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #48]
    bl tb_set_text

    // 2: title (non-empty, Unicode char count <= 500 matching SQLite length(title))
    mov x0, x20
    mov x1, #I_TITLE
    add x2, x21, #(2 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    ldr x10, [x21, #(2 * DV_SIZE + DV_PTR)]
    ldr x9, [x21, #(2 * DV_SIZE + DV_LEN)]
    cbz x9, 9f
    mov x11, #0                     // char count (non-continuation UTF-8 bytes)
    mov x12, #0
101:
    cmp x12, x9
    b.hs 102f
    ldrb w13, [x10, x12]
    and w13, w13, #0xc0
    cmp w13, #0x80
    cinc x11, x11, ne
    add x12, x12, #1
    b 101b
102:
    cmp x11, #500
    b.hi 9f

    // 3..6: description, design, acceptance_criteria, notes (TEXT, "" if absent)
    mov x0, x20
    mov x1, #I_DESCRIPTION
    add x2, x21, #(3 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_DESIGN
    add x2, x21, #(4 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_ACCEPTANCE
    add x2, x21, #(5 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_NOTES
    add x2, x21, #(6 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    // 7: status (TEXT, "" allowed by SQLite schema)
    mov x0, x20
    mov x1, #I_STATUS
    add x2, x21, #(7 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    // 8: priority (0..4)
    ldr w9, [x20, #I_PRIORITY]
    cmp w9, #4
    b.hi 9f
    add x0, x21, #(8 * DV_SIZE)
    mov x1, x9
    bl tb_set_int

    // 9: issue_type (TEXT, "" allowed by SQLite schema)
    mov x0, x20
    mov x1, #I_TYPE
    add x2, x21, #(9 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    // 10: assignee (NULL if empty), 11: owner ("" if empty)
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, x21, #(10 * DV_SIZE)
    mov x3, #2
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_OWNER
    add x2, x21, #(11 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    // 12: estimated_minutes (INT if IB_MINUTES else NULL)
    ldr w9, [x20, #I_BITS]
    add x0, x21, #(12 * DV_SIZE)
    tbz w9, #3, 1f
    ldr x1, [x20, #I_MINUTES]
    bl tb_set_int
    b 2f
1:  bl tb_set_null

2:  // 13: created_at (TEXT +00:00, fallback I_CREATED_SEC/NS)
    mov x0, x20
    mov x1, #I_CREATED_AT
    add x2, sp, #48
    bl tb_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbz x0, 21f
    cbz x1, 21f
    add x2, sp, #64
    bl tb_date_to_rfc_plus
    cbnz x0, 9f
    b 22f
21: ldr x9, [x20, #I_CREATED_SEC]
    ldr w10, [x20, #I_CREATED_NS]
    str x9, [sp, #80]
    str w10, [sp, #88]
    str wzr, [sp, #92]
    add x0, sp, #80
    bl tb_valid_date
    cbnz x0, 9f
    add x0, sp, #80
    add x1, sp, #64
    bl tb_fmt_rfc3339_plus
22: add x0, x21, #(13 * DV_SIZE)
    ldp x1, x2, [sp, #64]
    bl tb_set_text

    // 14: created_by ("" if absent)
    mov x0, x20
    mov x1, #I_CREATED_BY
    add x2, x21, #(14 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    // 15: updated_at (TEXT +00:00, fallback I_UPDATED_SEC/NS)
    mov x0, x20
    mov x1, #I_UPDATED_AT
    add x2, sp, #48
    bl tb_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbz x0, 25f
    cbz x1, 25f
    add x2, sp, #64
    bl tb_date_to_rfc_plus
    cbnz x0, 9f
    b 26f
25: ldr x9, [x20, #I_UPDATED_SEC]
    ldr w10, [x20, #I_UPDATED_NS]
    str x9, [sp, #80]
    str w10, [sp, #88]
    str wzr, [sp, #92]
    add x0, sp, #80
    bl tb_valid_date
    cbnz x0, 9f
    add x0, sp, #80
    add x1, sp, #64
    bl tb_fmt_rfc3339_plus
26: add x0, x21, #(15 * DV_SIZE)
    ldp x1, x2, [sp, #64]
    bl tb_set_text

    // 16: closed_at (NULL or +00:00)
    mov x0, x20
    mov x1, #I_CLOSED_AT
    add x2, x21, #(16 * DV_SIZE)
    bl tb_bv_opt_date
    cbnz x0, 9f
    // Enforce schema CHECK: (status='closed' && closed_at!=NULL) || status='tombstone' || (non-terminal && closed_at==NULL)
    add x0, x21, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl tb_str_eq
    cbnz x0, 28f                    // tombstone allows either NULL or non-NULL closed_at
    add x0, x21, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_closed
    mov x2, #6
    bl tb_str_eq
    ldr x9, [x21, #(16 * DV_SIZE + DV_TYPE)]
    cbz x0, 27f
    cbz x9, 9f                      // closed requires closed_at != NULL
    b 28f
27: cbnz x9, 9f                     // non-terminal requires closed_at == NULL

28: // 17..18: close_reason, closed_by_session
    mov x0, x20
    mov x1, #I_CLOSE_REASON
    add x2, x21, #(17 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_CLOSED_BY_SESSION
    add x2, x21, #(18 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    // 19..20: due_at, defer_until
    mov x0, x20
    mov x1, #I_DUE_AT
    add x2, x21, #(19 * DV_SIZE)
    bl tb_bv_opt_date
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_DEFER_UNTIL
    add x2, x21, #(20 * DV_SIZE)
    bl tb_bv_opt_date
    cbnz x0, 9f
    // 21..23: external_ref (NULL if ptr==0, preserving explicit ""), source_system (""), source_repo ("." if empty)
    mov x0, x20
    mov x1, #I_EXTERNAL_REF
    add x2, x21, #(21 * DV_SIZE)
    mov x3, #2
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_SOURCE_SYSTEM
    add x2, x21, #(22 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_SOURCE_REPO
    add x2, x21, #(23 * DV_SIZE)
    mov x3, #3
    bl tb_bv_str
    cbnz x0, 9f
    // 24..27: deleted_at, deleted_by, delete_reason, original_type
    mov x0, x20
    mov x1, #I_DELETED_AT
    add x2, x21, #(24 * DV_SIZE)
    bl tb_bv_opt_date
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_DELETED_BY
    add x2, x21, #(25 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_DELETE_REASON
    add x2, x21, #(26 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_ORIGINAL_TYPE
    add x2, x21, #(27 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    // 28: compaction_level (None sentinel -> 0 on create; UPDATE preserves old_vals[28])
    add x0, x21, #(28 * DV_SIZE)
    ldr x1, [x20, #I_COMPACTION]
    mov x9, #(1 << 63)
    cmp x1, x9
    csel x1, xzr, x1, eq
    bl tb_set_int
    // 29..30: compacted_at, compacted_at_commit (NULL if p==0)
    mov x0, x20
    mov x1, #I_COMPACTED_AT
    add x2, x21, #(29 * DV_SIZE)
    bl tb_bv_opt_date
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_COMPACTED_AT_COMMIT
    add x2, x21, #(30 * DV_SIZE)
    mov x3, #2
    bl tb_bv_str
    cbnz x0, 9f
    // 31: original_size (None sentinel -> 0 on create; UPDATE preserves old_vals[31]), 32: sender
    add x0, x21, #(31 * DV_SIZE)
    ldr x1, [x20, #I_ORIGINAL_SIZE]
    mov x9, #(1 << 63)
    cmp x1, x9
    csel x1, xzr, x1, eq
    bl tb_set_int
    mov x0, x20
    mov x1, #I_SENDER
    add x2, x21, #(32 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f
    // 33..35: ephemeral, pinned, is_template
    ldr w22, [x20, #I_BITS]
    add x0, x21, #(33 * DV_SIZE)
    ubfx x1, x22, #2, #1
    bl tb_set_int
    add x0, x21, #(34 * DV_SIZE)
    ubfx x1, x22, #0, #1
    bl tb_set_int
    add x0, x21, #(35 * DV_SIZE)
    ubfx x1, x22, #1, #1
    bl tb_set_int
    // 36..38: source_repo_path (NULL if empty), agent_context (NULL if empty), prerequisites ("")
    mov x0, x20
    mov x1, #I_SOURCE_REPO_PATH
    add x2, x21, #(36 * DV_SIZE)
    mov x3, #1
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_AGENT_CONTEXT
    add x2, x21, #(37 * DV_SIZE)
    mov x3, #1
    bl tb_bv_str
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_PREREQUISITES
    add x2, x21, #(38 * DV_SIZE)
    mov x3, #0
    bl tb_bv_str
    cbnz x0, 9f

    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ---- labels (table + 3 indexes: TR_L_AUTO, TR_L_LABEL, TR_L_ISSUE) ----

// tb_label_indexes(x0 = pager, x1 = roots, x2 = DB_VAL vals[2], x3 = rowid, x4 = is_put) -> 0 or NOT_MINE.
tb_label_indexes:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..135] = DB_VAL k[3] (72B)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    // 1. sqlite_autoindex_labels_1: (issue_id, label, rowid)
    add x0, sp, #64
    add x1, x21, #(0 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(1 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_L_AUTO]
    add x2, sp, #64
    mov x3, #3
    mov x4, x23
    bl tb_idx_op
    cbnz x0, 9f
    // 2. idx_labels_label: (label, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_L_LABEL]
    add x2, x21, #(1 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 3. idx_labels_issue: (issue_id, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_L_ISSUE]
    add x2, x21, #(0 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tb_label_put(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *label) -> 0 or NOT_MINE.
tb_label_put:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]  = DB_VAL vals[2] (48B)
    // [sp, #80..95]  = STR rec
    // [sp, #96..103] = rowid
    mov x19, x0                     // tc
    mov x20, x2                     // label
    add x0, sp, #32
    ldp x1, x2, [x1]
    bl tb_set_text
    add x0, sp, #(32 + DV_SIZE)
    ldp x1, x2, [x20]
    bl tb_set_text
    add x0, sp, #32
    mov x1, #2
    add x2, sp, #80
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_LABELS)]
    add x2, sp, #96
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x20, [sp, #96]
    add x20, x20, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_LABELS)]
    mov x2, x20
    add x3, sp, #80
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    add x2, sp, #32
    mov x3, x20
    mov x4, #1
    bl tb_label_indexes
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// tb_label_drop(x0 = TB_CTX *tc, x1 = int64_t rowid, x2 = const DB_VAL vals[2]) -> 0 or NOT_MINE.
tb_label_drop:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x21
    mov x3, x20
    mov x4, #0
    bl tb_label_indexes
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_LABELS)]
    mov x2, x20
    bl SYM(table_drop)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- dependencies (table + 7 indexes) ----

// tb_dep_indexes(x0 = pager, x1 = roots, x2 = DB_VAL vals[7], x3 = rowid, x4 = is_put) -> 0 or NOT_MINE.
tb_dep_indexes:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..159] = DB_VAL k[4] (96B)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    // 1. sqlite_autoindex_dependencies_1: (col 0, col 1, col 2, rowid)
    add x0, sp, #64
    add x1, x21, #(0 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(1 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    add x1, x21, #(2 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 3 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_D_AUTO]
    add x2, sp, #64
    mov x3, #4
    mov x4, x23
    bl tb_idx_op
    cbnz x0, 9f
    // 2. idx_dependencies_issue: (col 0, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_D_ISSUE]
    add x2, x21, #(0 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 3. idx_dependencies_depends_on: (col 1, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_D_TARGET]
    add x2, x21, #(1 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 4. idx_dependencies_type: (col 2, rowid)
    mov x0, x19
    ldr w1, [x20, #TR_D_TYPE]
    add x2, x21, #(2 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
    // 5. idx_dependencies_depends_on_type: (col 1, col 2, rowid)
    add x0, sp, #64
    add x1, x21, #(1 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(2 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_D_TARGET_TYPE]
    add x2, sp, #64
    mov x3, #3
    mov x4, x23
    bl tb_idx_op
    cbnz x0, 9f
    // 6. idx_dependencies_thread: (col 6, rowid) WHERE thread_id != ''
    ldr x9, [x21, #(6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldr x9, [x21, #(6 * DV_SIZE + DV_LEN)]
    cbz x9, 1f
    mov x0, x19
    ldr w1, [x20, #TR_D_THREAD]
    add x2, x21, #(6 * DV_SIZE)
    mov x3, x22
    mov x4, x23
    bl tb_idx1
    cbnz x0, 9f
1:  // 7. idx_dependencies_blocking: (col 1 [depends_on_id], col 0 [issue_id], rowid)
    //    WHERE type IN ('blocks','parent-child','conditional-blocks','waits-for')
    ldr x9, [x21, #(2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x0, x1, [x21, #(2 * DV_SIZE + DV_PTR)]
    bl tb_is_blocking_type
    cbz x0, 2f
    add x0, sp, #64
    add x1, x21, #(1 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + DV_SIZE)
    add x1, x21, #(0 * DV_SIZE)
    bl tb_copy_val
    add x0, sp, #(64 + 2 * DV_SIZE)
    mov x1, x22
    bl tb_set_int
    mov x0, x19
    ldr w1, [x20, #TR_D_BLOCKING]
    add x2, sp, #64
    mov x3, #3
    mov x4, x23
    bl tb_idx_op
    cbnz x0, 9f
2:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// tb_dep_put(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const DEP *dep) -> 0 or NOT_MINE.
tb_dep_put:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..215]  = DB_VAL vals[7] (168B)
    // [sp, #224..239] = STR rec
    // [sp, #240..255] = STR date_fmt
    // [sp, #256..263] = rowid
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    mov x21, x2                     // dep

    // col 0: issue_id
    add x0, sp, #48
    ldp x1, x2, [x20]
    bl tb_set_text
    // col 1: depends_on_id
    add x0, sp, #(48 + 1 * DV_SIZE)
    ldp x1, x2, [x21, #D_TARGET]
    bl tb_set_text
    // col 2: type
    add x0, sp, #(48 + 2 * DV_SIZE)
    ldp x1, x2, [x21, #D_TYPE]
    bl tb_set_text
    // col 3: created_at (+00:00, fallback tc->now_rfc)
    ldp x0, x1, [x21, #D_CREATED_AT]
    cbz x0, 1f
    cbz x1, 1f
    add x2, sp, #240
    bl tb_date_to_rfc_plus
    cbnz x0, 9f
    ldp x1, x2, [sp, #240]
    b 2f
1:  ldp x1, x2, [x19, #TC_NOW_RFC]
2:  add x0, sp, #(48 + 3 * DV_SIZE)
bl tb_set_text
    // col 4: created_by (dep.created_by if p!=0 else ch->actor)
    ldp x1, x2, [x21, #D_CREATED_BY]
    cbnz x1, 3f
    ldr x9, [x19, #TC_CH]
    ldp x1, x2, [x9, #CH_ACTOR]
3:  add x0, sp, #(48 + 4 * DV_SIZE)
bl tb_set_text
    // col 5: metadata (dep.metadata if non-blank else "{}")
    ldp x0, x1, [x21, #D_METADATA]
    bl tb_is_blank
    cbz x0, 4f
    ADDR x1, tb_s_empty_obj
    mov x2, #2
    b 5f
4:  ldp x1, x2, [x21, #D_METADATA]
5:  add x0, sp, #(48 + 5 * DV_SIZE)
bl tb_set_text
    // col 6: thread_id ("" if absent)
    add x0, sp, #(48 + 6 * DV_SIZE)
    ldp x1, x2, [x21, #D_THREAD]
    bl tb_set_text

    add x0, sp, #48
    mov x1, #7
    add x2, sp, #224
    bl SYM(record_make)

    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    add x2, sp, #256
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #256]
    add x22, x22, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    mov x2, x22
    add x3, sp, #224
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    add x2, sp, #48
    mov x3, x22
    mov x4, #1
    bl tb_dep_indexes
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// tb_dep_drop(x0 = TB_CTX *tc, x1 = int64_t rowid, x2 = const DB_VAL vals[7]) -> 0 or NOT_MINE.
tb_dep_drop:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x21
    mov x3, x20
    mov x4, #0
    bl tb_dep_indexes
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    mov x2, x20
    bl SYM(table_drop)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- comments (table + 2 indexes + sqlite_sequence) ----

// tb_comment_put(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *author,
//                x3 = const STR *text, x4 = const STR *created_at, x5 = int64_t *out_id) -> 0 or NOT_MINE.
tb_comment_put:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..183]  = DB_VAL vals[5] (120B)
    // [sp, #192..207] = STR rec
    // [sp, #208..215] = new_id
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    mov x21, x2                     // author
    mov x22, x3                     // text
    mov x23, x4                     // created_at
    mov x24, x5                     // out_id

    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    ADDR x2, tb_s_comments
    mov x3, #8
    add x4, sp, #208
    bl tb_next_seq
    cmn x0, #2
    b.eq 91f
    cbnz x0, 9f

    // col 0: NULL (INTEGER PRIMARY KEY AUTOINCREMENT)
    add x0, sp, #64
    bl tb_set_null
    // col 1: issue_id
    add x0, sp, #(64 + 1 * DV_SIZE)
    ldp x1, x2, [x20]
    bl tb_set_text
    // col 2: author
    add x0, sp, #(64 + 2 * DV_SIZE)
    ldp x1, x2, [x21]
    bl tb_set_text
    // col 3: text
    add x0, sp, #(64 + 3 * DV_SIZE)
    ldp x1, x2, [x22]
    bl tb_set_text
    // col 4: created_at
    add x0, sp, #(64 + 4 * DV_SIZE)
    ldp x1, x2, [x23]
    bl tb_set_text

    add x0, sp, #64
    mov x1, #5
    add x2, sp, #192
    bl SYM(record_make)

    ldr x20, [sp, #208]             // new_id
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    mov x2, x20
    add x3, sp, #192
    bl SYM(table_put)
    cbnz x0, 9f

    // idx_comments_issue: (col 1, new_id)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_ISSUE)]
    add x2, sp, #(64 + 1 * DV_SIZE)
    mov x3, x20
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    // idx_comments_created_at: (col 4, new_id)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_CREATED)]
    add x2, sp, #(64 + 4 * DV_SIZE)
    mov x3, x20
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f

    cbz x24, 8f
    str x20, [x24]
8:  mov x0, #0
    b 10f
91: mov x0, #-2
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// ---- events (table + 4 indexes + sqlite_sequence) ----

// tb_event_put(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *ev_type,
//              x3 = const STR *actor, x4 = const STR *old_v [or 0], x5 = const STR *new_v [or 0],
//              [sp_caller? No! Keep <= 6 args: pass old_v/new_v/cmt in a 3-ptr array or 48B struct!])
// Wait: let's take 6 args:
//   x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *ev_type,
//   x3 = const STR *actor, x4 = const STR *old_v (or 0), x5 = const STR *new_v_and_cmt[2] (or use a clean 3-STR block!)
// Even cleaner: x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *ev_type,
//               x3 = const STR *actor, x4 = const STR *extras (array of 3 STRs: old, new, comment; p==0 means NULL; or x4==0 for all NULL!)
tb_event_put:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..327]  = DB_VAL vals[11] (264B)
    // [sp, #336..351] = STR rec
    // [sp, #352..359] = new_id
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    mov x21, x2                     // ev_type
    mov x22, x3                     // actor
    mov x23, x4                     // extras (3 STRs: old, new, comment) or 0

    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_EVENTS)]
    ADDR x2, tb_s_events
    mov x3, #6
    add x4, sp, #352
    bl tb_next_seq
    cbnz x0, 9f

    // col 0: NULL (INTEGER PRIMARY KEY AUTOINCREMENT)
    add x0, sp, #64
    bl tb_set_null
    // col 1: issue_id
    add x0, sp, #(64 + 1 * DV_SIZE)
    ldp x1, x2, [x20]
    bl tb_set_text
    // col 2: event_type
    add x0, sp, #(64 + 2 * DV_SIZE)
    ldp x1, x2, [x21]
    bl tb_set_text
    // col 3: actor (NOT NULL DEFAULT '')
    add x0, sp, #(64 + 3 * DV_SIZE)
    ldp x1, x2, [x22]
    bl tb_set_text
    // col 4..6: old_value, new_value, comment (NULL if extras==0 or STR.p==0)
    cbnz x23, 1f
    add x0, sp, #(64 + 4 * DV_SIZE)
    bl tb_set_null
    add x0, sp, #(64 + 5 * DV_SIZE)
    bl tb_set_null
    add x0, sp, #(64 + 6 * DV_SIZE)
    bl tb_set_null
    b 2f
1:  add x0, sp, #(64 + 4 * DV_SIZE)
ldp x1, x2, [x23, #0]
bl tb_set_text_opt
    add x0, sp, #(64 + 5 * DV_SIZE)
    ldp x1, x2, [x23, #16]
    bl tb_set_text_opt
    add x0, sp, #(64 + 6 * DV_SIZE)
    ldp x1, x2, [x23, #32]
    bl tb_set_text_opt
2:  // col 7: created_at (+00:00)
    add x0, sp, #(64 + 7 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    // col 8..10: agent_name, harness, model (from tb_pending_attr, NULL if empty)
    ADDR x24, SYM(tb_pending_attr)
    add x0, sp, #(64 + 8 * DV_SIZE)
    ldp x1, x2, [x24, #0]
    bl tb_set_text_nonempty
    add x0, sp, #(64 + 9 * DV_SIZE)
    ldp x1, x2, [x24, #16]
    bl tb_set_text_nonempty
    add x0, sp, #(64 + 10 * DV_SIZE)
    ldp x1, x2, [x24, #32]
    bl tb_set_text_nonempty

    add x0, sp, #64
    mov x1, #11
    add x2, sp, #336
    bl SYM(record_make)

    ldr x9, [x19, #TC_CH]
    ldr x9, [x9, #CH_WISH]
    cbz x9, 3f
    mov x10, #1
    str x10, [x9, #WH_WRITTEN]
3:
    ldr x24, [sp, #352]             // new_id
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EVENTS)]
    mov x2, x24
    add x3, sp, #336
    bl SYM(table_put)
    cbnz x0, 9f

    // 4 indexes on events:
    // 1. idx_events_issue: (col 1, new_id)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_E_ISSUE)]
    add x2, sp, #(64 + 1 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    // 2. idx_events_type: (col 2, new_id)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_E_TYPE)]
    add x2, sp, #(64 + 2 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    // 3. idx_events_created_at: (col 7, new_id)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_E_CREATED)]
    add x2, sp, #(64 + 7 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    // 4. idx_events_actor: (col 3, new_id) WHERE actor != ''
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_LEN)]
    cbz x9, 8f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_E_ACTOR)]
    add x2, sp, #(64 + 3 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl tb_idx1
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

// ---- dirty_issues (table + 2 indexes: TR_DI_AUTO, TR_DI_MARKED) ----

// tb_dirty_drop_row(x0 = TB_CTX *tc, x1 = int64_t rowid, x2 = const STR *issue_id, x3 = const STR *marked_at) -> 0 or NOT_MINE.
tb_dirty_drop_row:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95] = DB_VAL vals[2]
    mov x19, x0
    mov x20, x1
    mov x21, x3
    add x0, sp, #48
    ldp x1, x2, [x2]
    bl tb_set_text
    add x0, sp, #(48 + DV_SIZE)
    ldp x1, x2, [x21]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_AUTO)]
    add x2, sp, #48
    mov x3, x20
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_MARKED)]
    add x2, sp, #(48 + DV_SIZE)
    mov x3, x20
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    mov x2, x20
    bl SYM(table_drop)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tb_dirty_mark(x0 = TB_CTX *tc, x1 = const STR *issue_id) -> 0 or NOT_MINE.
tb_dirty_mark:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = VEC rowids (32B)
    // [sp, #80..103]  = DB_ROW (24B)
    // [sp, #104..151] = DB_VAL vals[2] (48B)
    // [sp, #152..167] = STR rec
    // [sp, #168..175] = last_rowid
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    mov x0, x19
    bl tb_sync_view

    // Drop any existing dirty_issues row(s) for issue_id
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_DI_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x21, x22, [sp, #48]         // ptr, count
1:  cbz x22, 2f
    ldr x2, [x21], #8               // rowid
    str x2, [sp, #168]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #80
    add x1, sp, #104
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_AUTO)]
    add x2, sp, #104
    ldr x3, [sp, #168]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_MARKED)]
    add x2, sp, #(104 + DV_SIZE)
    ldr x3, [sp, #168]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    ldr x2, [sp, #168]
    bl SYM(table_drop)
    cbnz x0, 9f
    sub x22, x22, #1
    b 1b

2:  // Insert (issue_id, tc->now_rfc)
    add x0, sp, #104
    ldp x1, x2, [x20]
    bl tb_set_text
    add x0, sp, #(104 + DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    add x0, sp, #104
    mov x1, #2
    add x2, sp, #152
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    add x2, sp, #168
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x21, [sp, #168]
    add x21, x21, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    mov x2, x21
    add x3, sp, #152
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_AUTO)]
    add x2, sp, #104
    mov x3, x21
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DI_MARKED)]
    add x2, sp, #(104 + DV_SIZE)
    mov x3, x21
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// ---- metadata (table + 1 index: TR_M_KEY) ----

// tb_meta_get(x0 = TB_CTX *tc, x1 = key_p, x2 = key_n, x3 = STR *val_out) -> 0 (found), 1 (not found), NOT_MINE.
// If duplicate keys exist, reads the newest (highest rowid), matching br's sqlite.rs.
tb_meta_get:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]   = STR key
    // [sp, #48..79]   = VEC rowids
    // [sp, #80..103]  = DB_ROW
    // [sp, #104..151] = DB_VAL[2]
    mov x19, x0                     // tc
    mov x20, x3                     // val_out
    stp x1, x2, [sp, #32]
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #32
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x9, x10, [sp, #48]
    cbz x10, 7f
    // Pick highest rowid
    ldr x2, [x9]
    sub x10, x10, #1
1:  cbz x10, 2f
    add x9, x9, #8
    ldr x11, [x9]
    cmp x11, x2
    csel x2, x11, x2, gt
    sub x10, x10, #1
    b 1b
2:  add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #80
    add x1, sp, #104
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(104 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(104 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x20]
    mov x0, #0
    b 10f
7:  stp xzr, xzr, [x20]
    mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// tb_meta_upsert(x0 = TB_CTX *tc, x1 = key_p, x2 = key_n, x3 = val_p, x4 = val_n) -> 0 or NOT_MINE.
tb_meta_upsert:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   = STR key
    // [sp, #64..95]   = VEC rowids
    // [sp, #96..143]  = DB_VAL[2]
    // [sp, #144..159] = STR rec
    // [sp, #160..167] = rowid
    mov x19, x0                     // tc
    stp x1, x2, [sp, #48]
    cmp x2, #19                     // blocked_cache_state = stale: change_done has to make the table again
    ccmp x4, #5, #0, eq
    b.ne 10f
    ldrb w9, [x1]
    cmp w9, #'b'
    b.ne 10f
    ADDR x9, SYM(tb_marked_stale)
    ldr x10, [x9]
    cbnz x10, 10f
    mov x10, #1
    str x10, [x9]
    stp x3, x4, [sp, #64]           // marked before: then the whole table is made anew
    add x3, sp, #96
    bl tb_meta_get
    tbnz x0, #63, 11f
    cbnz x0, 9f
    add x0, sp, #96
    ADDR x1, tb_s_stale
    mov x2, #5
    bl tb_str_eq
    cbz x0, 9f
11: bl tb_whole
9:  ldp x1, x2, [sp, #48]
    ldp x3, x4, [sp, #64]
10: add x0, sp, #96
    bl tb_set_text
    add x0, sp, #(96 + DV_SIZE)
    mov x1, x3
    mov x2, x4
    bl tb_set_text
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)

    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #48
    add x3, sp, #64
    bl tb_find_all_text
    cbnz x0, 9f

    ldp x20, x21, [sp, #64]         // rowids ptr, count
    cbz x21, 3f
    // Keep rowids[0] in place (key & rowid unchanged -> idx_metadata_key unchanged!); drop any duplicates [1..count-1]
    ldr x22, [x20]                  // keep_rowid
    add x20, x20, #8
    sub x21, x21, #1
1:  cbz x21, 2f
    ldr x3, [x20], #8
    str x3, [sp, #160]
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #96
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    ldr x2, [sp, #160]
    bl SYM(table_drop)
    cbnz x0, 9f
    sub x21, x21, #1
    b 1b
2:  ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    mov x2, x22
    add x3, sp, #144
    bl SYM(table_put)
    cbnz x0, 9f
    mov x0, #0
    b 10f

3:  // Insert new row + idx_metadata_key
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    add x2, sp, #160
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #160]
    add x22, x22, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    mov x2, x22
    add x3, sp, #144
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #96
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// tb_fast_first(x0 = TB_CTX *tc) -> 0 or NOT_MINE: a place for jsonl_fast_witness, if it has none. Its text comes when the file is written
tb_fast_first:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, tb_mk_fast_witness
    mov x2, #18
    add x3, sp, #32
    bl tb_meta_get
    cmp x0, #1
    b.ne 9f
    mov x0, x19
    ADDR x1, tb_mk_fast_witness
    mov x2, #18
    ADDR x3, tb_s_false
    mov x4, #0
    bl tb_meta_upsert
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_meta_delete(x0 = TB_CTX *tc, x1 = key_p, x2 = key_n) -> 0 or NOT_MINE.
tb_meta_delete:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]   = STR key
    // [sp, #64..95]   = VEC rowids
    // [sp, #96..119]  = DB_VAL key_val
    // [sp, #120..127] = rowid
    mov x19, x0
    stp x1, x2, [sp, #48]
    add x0, sp, #96
    bl tb_set_text
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #48
    add x3, sp, #64
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x20, x21, [sp, #64]
1:  cbz x21, 8f
    ldr x3, [x20], #8
    str x3, [sp, #120]
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_M_KEY)]
    add x2, sp, #96
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_META)]
    ldr x2, [sp, #120]
    bl SYM(table_drop)
    cbnz x0, 9f
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ---- export_hashes (table + 1 index: TR_EH_AUTO) ----

// tb_export_hash_delete(x0 = TB_CTX *tc, x1 = const STR *issue_id) -> 0 or NOT_MINE.
// Drops any export_hashes row (+ TR_EH_AUTO index entry) for issue_id.
tb_export_hash_delete:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = VEC rowids
    // [sp, #80..103]  = DB_VAL[1] (24B)
    // [sp, #104..119] = count, rowid
    mov x19, x0
    mov x20, x1
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x21, x22, [sp, #48]
1:  cbz x22, 8f
    sub x22, x22, #1
    ldr x3, [x21], #8
    str x3, [sp, #112]
    add x0, sp, #80
    ldp x1, x2, [x20]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    add x2, sp, #80
    ldr x3, [sp, #112]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    ldr x2, [sp, #112]
    bl SYM(table_drop)
    cbnz x0, 9f
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// tb_copy_col(x0 = const DB_VAL *src, x1 = DB_VAL *dst, x2 = col_index): copies 24-byte DB_VAL[col_index]. Leaf.
tb_copy_col:
    mov x3, #DV_SIZE
    mul x3, x2, x3
    add x4, x0, x3
    add x5, x1, x3
    ldp x9, x10, [x4]
    ldr x11, [x4, #16]
    stp x9, x10, [x5]
    str x11, [x5, #16]
    ret

// tb_keep_null(x24 = DB_VAL new_vals[], x25 = const DB_VAL old_vals[], x2 = a column): where one of them is NULL and the other the empty text, the row keeps what it has. Leaf.
tb_keep_null:
    mov x3, #DV_SIZE
    mul x3, x2, x3
    add x4, x25, x3
    add x5, x24, x3
    ldp x9, x10, [x4]
    ldr x11, [x4, #DV_LEN]
    ldr x12, [x5, #DV_TYPE]
    ldr x13, [x5, #DV_LEN]
    cmp x12, #DB_VAL_NULL
    b.eq 1f
    cmp x12, #DB_VAL_TEXT
    b.ne 3f
    cbnz x13, 3f
    cmp x9, #DB_VAL_NULL
    b.eq 2f
    ret
1:  cmp x9, #DB_VAL_TEXT
    b.ne 3f
    cbnz x11, 3f
2:  stp x9, x10, [x5]
    str x11, [x5, #DV_LEN]
3:  ret

// tb_names_date(x19 = CHANGE *, w1 = WHB_*) -> not 0 if the command says itself what this date is. Leaf.
tb_names_date:
    ldr x9, [x19, #CH_WISH]
    mov w0, #0
    cbz x9, 1f
    ldr w9, [x9, #WH_STATUS]
    and w0, w9, w1
1:  ret

// tb_preserve_same_date(x0 = const DB_VAL *old_v, x1 = DB_VAL *new_v):
// If new_v is TEXT and old_v, a text or a number, names the same instant, copy old_v into new_v,
// so untouched dates in another form (e.g. trailing 'Z') are not rewritten on UPDATE.
tb_preserve_same_date:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = DATE old_d, [sp, #48..63] = DATE new_d
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #DV_TYPE]
    cbnz x9, 1f
    ldr x9, [x19, #DV_TYPE]         // no date, and none before: an empty text stays
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [x19, #DV_LEN]
    cbz x9, 2f
    b 9f
1:  cmp x9, #DB_VAL_TEXT
    b.ne 9f
    mov x0, x19
    add x1, sp, #32
    bl SYM(row_date_of)
    cmp x0, #3                      // a stand-in
    b.eq 11f
    cbnz x0, 9f
11: ldp x0, x1, [x20, #DV_PTR]
    add x2, sp, #48
    bl tb_parse_date_any
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #48]
    cmp x9, x10
    b.ne 9f
    ldr w9, [sp, #40]
    ldr w10, [sp, #56]
    cmp w9, w10
    b.ne 9f
2:  ldp x9, x10, [x19]
    ldr x11, [x19, #16]
    stp x9, x10, [x20]
    str x11, [x20, #16]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tb_export_hash_upsert(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *content_hash) -> 0 or NOT_MINE.
// Preserves original exported_at if existing content_hash matches (matching set_changed_export_hashes_in_tx).
tb_export_hash_upsert:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = VEC rowids
    // [sp, #80..103]  = DB_ROW
    // [sp, #104..175] = DB_VAL[3] (72B)
    // [sp, #176..191] = STR rec
    // [sp, #192..199] = rowid
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x9, x10, [sp, #48]
    cmp x10, #1
    b.ne 1f
    // Check if existing row already has same content_hash
    ldr x22, [x9]                   // existing rowid
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    mov x2, x22
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #80
    add x1, sp, #104
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(104 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    add x0, sp, #(104 + DV_SIZE + DV_PTR)
    mov x1, x21
    bl tb_str_eq_str
    cbnz x0, 8f                     // unchanged -> preserve exported_at!
    // Update in place (key & rowid unchanged -> autoindex unchanged!)
    add x0, sp, #104
    ldp x1, x2, [x20]
    bl tb_set_text
    add x0, sp, #(104 + DV_SIZE)
    ldp x1, x2, [x21]
    bl tb_set_text
    add x0, sp, #(104 + 2 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    add x0, sp, #104
    mov x1, #3
    add x2, sp, #176
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    mov x2, x22
    add x3, sp, #176
    bl SYM(table_put)
    cbnz x0, 9f
    b 8f

1:  // Drop any existing rows (0 or >1) then insert fresh
    ldp x22, x9, [sp, #48]
    str x9, [sp, #192]
2:  ldr x9, [sp, #192]
    cbz x9, 3f
    sub x9, x9, #1
    str x9, [sp, #192]
    ldr x3, [x22], #8
    str x3, [sp, #200]
    add x0, sp, #104
    ldp x1, x2, [x20]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    add x2, sp, #104
    ldr x3, [sp, #200]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    ldr x2, [sp, #200]
    bl SYM(table_drop)
    cbnz x0, 9f
    b 2b
3:  add x0, sp, #104
ldp x1, x2, [x20]
bl tb_set_text
    add x0, sp, #(104 + DV_SIZE)
    ldp x1, x2, [x21]
    bl tb_set_text
    add x0, sp, #(104 + 2 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    add x0, sp, #104
    mov x1, #3
    add x2, sp, #176
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    add x2, sp, #192
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #192]
    add x22, x22, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    mov x2, x22
    add x3, sp, #176
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    add x2, sp, #104
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ---- capacity_occupancy (table + 4 indexes: AUTO, ACTOR, HARNESS, SESSION) ----

// tb_cap_occ_upsert(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = const STR *actor) -> 0 or NOT_MINE.
tb_cap_occ_upsert:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = VEC rowids
    // [sp, #80..103]  = DB_ROW
    // [sp, #104..247] = DB_VAL vals[6] (144B)
    // [sp, #248..263] = STR trimmed_actor
    // [sp, #264..279] = STR rec
    // [sp, #280..287] = rowid
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x19
    bl tb_sync_view

    // Delete any existing capacity_occupancy rows for issue_id (+ all 4 indexes)
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_CO_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x22, x9, [sp, #48]
    str x9, [sp, #288]
1:  ldr x9, [sp, #288]
    cbz x9, 2f
    sub x9, x9, #1
    str x9, [sp, #288]
    ldr x2, [x22], #8
    str x2, [sp, #280]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_OCC)]
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #104
    mov x9, #0
11: str xzr, [x0, x9]
add x9, x9, #8
cmp x9, #144
b.lo 11b
    add x0, sp, #80
    add x1, sp, #104
    mov x2, #6
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_AUTO)]
    add x2, sp, #104
    ldr x3, [sp, #280]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x9, [sp, #(104 + 1 * DV_SIZE + DV_TYPE)]
    cbz x9, 12f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_ACTOR)]
    add x2, sp, #(104 + 1 * DV_SIZE)
    ldr x3, [sp, #280]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
12: ldr x9, [sp, #(104 + 3 * DV_SIZE + DV_TYPE)]
    cbz x9, 13f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_HARNESS)]
    add x2, sp, #(104 + 3 * DV_SIZE)
    ldr x3, [sp, #280]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
13: ldr x9, [sp, #(104 + 4 * DV_SIZE + DV_TYPE)]
    cbz x9, 14f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_SESSION)]
    add x2, sp, #(104 + 4 * DV_SIZE)
    ldr x3, [sp, #280]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
14: ldr x0, [x19, #TC_PAGER]
ldr w1, [x19, #(TC_ROOTS + TR_CAP_OCC)]
ldr x2, [sp, #280]
bl SYM(table_drop)
cbnz x0, 9f
    b 1b

2:  // Insert new row: (issue_id, trimmed_actor or NULL, agent_name, harness, session, now_rfc)
    mov x0, x21
    add x1, sp, #248
    bl tb_trim_str
    ADDR x21, SYM(tb_pending_attr)
    add x0, sp, #104
    ldp x1, x2, [x20]
    bl tb_set_text
    add x0, sp, #(104 + 1 * DV_SIZE)
    ldp x1, x2, [sp, #248]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 2 * DV_SIZE)
    ldp x1, x2, [x21, #0]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 3 * DV_SIZE)
    ldp x1, x2, [x21, #16]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 4 * DV_SIZE)
    ldp x1, x2, [x21, #48]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 5 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    add x0, sp, #104
    mov x1, #6
    add x2, sp, #264
    bl SYM(record_make)

    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_OCC)]
    add x2, sp, #280
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #280]
    add x22, x22, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_OCC)]
    mov x2, x22
    add x3, sp, #264
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_AUTO)]
    add x2, sp, #104
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    ldr x9, [sp, #(104 + 1 * DV_SIZE + DV_TYPE)]
    cbz x9, 5f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_ACTOR)]
    add x2, sp, #(104 + 1 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
5:  ldr x9, [sp, #(104 + 3 * DV_SIZE + DV_TYPE)]
    cbz x9, 6f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_HARNESS)]
    add x2, sp, #(104 + 3 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
6:  ldr x9, [sp, #(104 + 4 * DV_SIZE + DV_TYPE)]
    cbz x9, 8f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CO_SESSION)]
    add x2, sp, #(104 + 4 * DV_SIZE)
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// ---- close_metadata (table + 3 indexes: AUTO, REC, BYP) ----

// tb_close_meta_delete(x0 = TB_CTX *tc, x1 = const STR *issue_id) -> 0 or NOT_MINE.
tb_close_meta_delete:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = VEC rowids
    // [sp, #80..103]  = DB_ROW
    // [sp, #104..295] = DB_VAL vals[8] (192B)
    // [sp, #296..303] = rowid
    mov x19, x0
    mov x20, x1
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_CM_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldp x21, x22, [sp, #48]
1:  cbz x22, 8f
    ldr x2, [x21], #8
    str x2, [sp, #296]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_CLOSE_META)]
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #104
    mov x9, #0
11: str xzr, [x0, x9]
add x9, x9, #8
cmp x9, #192
b.lo 11b
    add x0, sp, #80
    add x1, sp, #104
    mov x2, #8
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CM_AUTO)]
    add x2, sp, #104
    ldr x3, [sp, #296]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CM_REC)]
    add x2, sp, #(104 + 7 * DV_SIZE)
    ldr x3, [sp, #296]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x9, [sp, #(104 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 12f
    ldr x9, [sp, #(104 + 4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 12f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CM_BYP)]
    add x2, sp, #(104 + 4 * DV_SIZE)
    ldr x3, [sp, #296]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
12: ldr x0, [x19, #TC_PAGER]
ldr w1, [x19, #(TC_ROOTS + TR_CLOSE_META)]
ldr x2, [sp, #296]
bl SYM(table_drop)
cbnz x0, 9f
    sub x22, x22, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// tb_audit_put(x0 = TB_CTX *, x1 = const STR *issue_id, x2 = DB_VAL[8] with columns 4 to 6): INSERT OR IGNORE. 0 or NOT_MINE.
tb_audit_put:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = VEC, [sp, #80..95] = STR record, [sp, #96] = the row's number
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_CM_AUTO)]
    mov x2, x20
    add x3, sp, #48
    bl tb_find_all_text
    cbnz x0, 9f
    ldr x9, [sp, #(48 + V_N)]
    cbnz x9, 8f                     // there is one, and it stays
    mov x0, #(8 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #DB_VAL_TEXT
    str x9, [x22, #DV_TYPE]
    ldp x9, x10, [x20]
    stp x9, x10, [x22, #DV_PTR]
    mov x9, #DB_VAL_TEXT            // recorded_at is CURRENT_TIMESTAMP
    str x9, [x22, #(7 * DV_SIZE + DV_TYPE)]
    ldp x9, x10, [x19, #TC_NOW_SPACE]
    stp x9, x10, [x22, #(7 * DV_SIZE + DV_PTR)]
    mov x9, #(4 * DV_SIZE)
1:  ldr x10, [x21, x9]
    str x10, [x22, x9]
    add x9, x9, #8
    cmp x9, #(7 * DV_SIZE)
    b.lo 1b
    mov x0, x22
    mov x1, #8
    add x2, sp, #80
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CLOSE_META)]
    add x2, sp, #96
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #96]
    add x9, x9, #1
    str x9, [sp, #96]
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CLOSE_META)]
    ldr x2, [sp, #96]
    add x3, sp, #80
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CM_AUTO)]
    mov x2, x22
    ldr x3, [sp, #96]
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CM_REC)]
    add x2, x22, #(7 * DV_SIZE)
    ldr x3, [sp, #96]
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]        // bypassed_policy is 1, or there would be no row
    ldr w1, [x19, #(TC_ROOTS + TR_CM_BYP)]
    add x2, x22, #(4 * DV_SIZE)
    ldr x3, [sp, #96]
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// ---- child_counters (table + 1 index: TR_CC_AUTO) ----

// tb_child_counter_update(x0 = TB_CTX *tc, x1 = const STR *child_id) -> 0 or NOT_MINE.
// Parses hierarchical ID per v0.7.6 parse_id(); if hierarchical (parent.N), updates child_counters if N > current.
tb_child_counter_update:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = STR parent_id
    // [sp, #80..111]  = VEC rowids
    // [sp, #112..135] = DB_ROW
    // [sp, #136..183] = DB_VAL[2] (48B)
    // [sp, #184..199] = STR rec
    // [sp, #200..207] = rowid
    mov x19, x0                     // tc
    ldp x20, x21, [x1]              // id.p, id.n
    cbz x20, 8f
    cbz x21, 8f

    // Find last '-' (prefix separator)
    mov x9, x21
1:  cbz x9, 8f                      // no '-' -> not hierarchical
    sub x9, x9, #1
    ldrb w10, [x20, x9]
    cmp w10, #'-'
    b.ne 1b
    // x9 = dash_pos; prefix is [0..dash_pos), remainder is [dash_pos+1..len)
    cbz x9, 8f
    cmp x9, #64
    b.hi 8f
    add x22, x9, #1                 // rem_start
    cmp x22, x21
    b.hs 8f
    // Validate prefix chars: [a-z0-9_.:#-]
    mov x10, #0
2:  cmp x10, x9
    b.hs 3f
    ldrb w11, [x20, x10]
    sub w12, w11, #'a'
    cmp w12, #26
    b.lo 21f
    sub w12, w11, #'0'
    cmp w12, #10
    b.lo 21f
    cmp w11, #'_'
    b.eq 21f
    cmp w11, #'-'
    b.eq 21f
    cmp w11, #'.'
    b.eq 21f
    cmp w11, #':'
    b.eq 21f
    cmp w11, #'#'
    b.ne 8f
21: add x10, x10, #1
    b 2b

3:  // Find first '.' in remainder (after hash)
    mov x10, x22
31: cmp x10, x21
    b.hs 8f                         // no '.' after dash -> root ID
    ldrb w11, [x20, x10]
    cmp w11, #'.'
    b.eq 32f
    // Validate hash char [a-z0-9]
    sub w12, w11, #'a'
    cmp w12, #26
    b.lo 311f
    sub w12, w11, #'0'
    cmp w12, #10
    b.hs 8f
311:
    add x10, x10, #1
    b 31b
32: sub x11, x10, x22               // hash len
    cbz x11, 8f
    cmp x11, #64
    b.hi 8f

    // Parse all '.<u32>' segments, tracking last_dot and last_num
    mov x23, #0                     // last_dot
    mov x24, #0                     // last_num
4:  mov x23, x10                    // dot position
    add x10, x10, #1                // start of digits
    cmp x10, x21
    b.hs 8f                         // empty segment
    ldrb w13, [x20, x10]            // save first char to detect leading zero on multi-digit segment
    mov w9, w13
    mov x11, #0                     // acc
    mov x12, #0                     // ndigits
41: cmp x10, x21
    b.hs 42f
    ldrb w13, [x20, x10]
    cmp w13, #'.'
    b.eq 42f
    sub w14, w13, #'0'
    cmp w14, #10
    b.hs 8f                         // non-digit
    mov x15, #10
    mul x11, x11, x15
    add x11, x11, x14
    movz x15, #0xffff
    movk x15, #0xffff, lsl #16      // u32::MAX
    cmp x11, x15
    b.hi 8f                         // overflow u32
    add x12, x12, #1
    add x10, x10, #1
    b 41b
42: cbz x12, 8f
    // Leading-zero multi-digit segment (e.g. .01.2) would normalize parent differently -> NOT_MINE
    cmp x12, #1
    b.ls 421f
    cmp w9, #'0'
    b.eq 9f
421:
    mov x24, x11                    // last_num
    cmp x10, x21
    b.lo 4b

    // Parent is id[0..last_dot), child_num is x24
    stp x20, x23, [sp, #64]
    cbz x24, 8f                     // child_num == 0 can never exceed current_max >= 0

    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_CC_AUTO)]
    add x2, sp, #64
    add x3, sp, #80
    bl tb_find_all_text
    cbnz x0, 9f

    ldp x9, x10, [sp, #80]
    cbz x10, 6f
    // Check current max across matching row(s)
    ldr x2, [x9]
    str x2, [sp, #200]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    add x3, sp, #112
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #112
    add x1, sp, #136
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(136 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 5f
    ldr x9, [sp, #(136 + DV_SIZE + DV_INT)]
    cmp x24, x9
    b.le 8f                         // child_num <= current_max -> nothing to do!
5:  // Update in place (parent_id & rowid unchanged -> autoindex unchanged)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl tb_set_text
    add x0, sp, #(136 + DV_SIZE)
    mov x1, x24
    bl tb_set_int
    add x0, sp, #136
    mov x1, #2
    add x2, sp, #184
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    ldr x2, [sp, #200]
    add x3, sp, #184
    bl SYM(table_put)
    cbnz x0, 9f
    b 8f

6:  // Insert new child_counters row + TR_CC_AUTO
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl tb_set_text
    add x0, sp, #(136 + DV_SIZE)
    mov x1, x24
    bl tb_set_int
    add x0, sp, #136
    mov x1, #2
    add x2, sp, #184
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    add x2, sp, #200
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x22, [sp, #200]
    add x22, x22, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    mov x2, x22
    add x3, sp, #184
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CC_AUTO)]
    add x2, sp, #136
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// ============================================================================
// Section 5: Sorting, Cycle Check, Blocked Cache Rebuild, Hydration & Row Hashes
// ============================================================================

// tb_sort_strs(x0 = STR *arr, x1 = uint64_t count): in-place shell sort by k_compare.
tb_sort_strs:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR key
    mov x19, x0                     // arr
    mov x20, x1                     // count
    cmp x20, #2
    b.lo 9f
    // Compute initial Knuth gap h = 1, 4, 13, 40, ... < count/3
    mov x21, #1                     // gap
    mov x9, #3
1:  madd x10, x21, x9, xzr
    add x10, x10, #1
    cmp x10, x20
    b.hs 2f
    mov x21, x10
    b 1b
2:  cbz x21, 9f
    mov x22, x21                    // i = gap
3:  cmp x22, x20
    b.hs 6f
    add x9, x19, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #64]         // key = arr[i]
    mov x23, x22                    // j = i
4:  cmp x23, x21
    b.lo 5f
    sub x24, x23, x21               // j - gap
    add x0, x19, x24, lsl #4
    add x1, sp, #64
    bl SYM(k_compare)
    cmp x0, #0
    b.le 5f
    add x9, x19, x24, lsl #4
    add x10, x19, x23, lsl #4
    ldp x11, x12, [x9]
    stp x11, x12, [x10]
    mov x23, x24
    b 4b
5:  add x9, x19, x23, lsl #4
    ldp x10, x11, [sp, #64]
    stp x10, x11, [x9]
    add x22, x22, #1
    b 3b
6:  mov x9, #3
    udiv x21, x21, x9
    b 2b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tb_dedup_strs(x0 = STR *arr, x1 = uint64_t count) -> x0 = new_count (arr must be sorted).
tb_dedup_strs:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // arr
    mov x20, x1                     // count
    cmp x20, #2
    b.lo 8f
    mov x21, #1                     // write_idx
    mov x22, #1                     // read_idx
1:  cmp x22, x20
    b.hs 7f
    sub x9, x21, #1
    add x0, x19, x9, lsl #4
    add x1, x19, x22, lsl #4
    bl tb_str_eq_str
    cbnz x0, 2f
    add x9, x19, x22, lsl #4
    add x10, x19, x21, lsl #4
    ldp x11, x12, [x9]
    stp x11, x12, [x10]
    add x21, x21, #1
2:  add x22, x22, #1
    b 1b
7:  mov x20, x21
8:  mov x0, x20
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_sort_kvs(x0 = KV *arr [32B each], x1 = uint64_t count): in-place shell sort by KV_KEY (k_compare).
tb_sort_kvs:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95] = KV tmp (32B)
    mov x19, x0
    mov x20, x1
    cmp x20, #2
    b.lo 9f
    mov x21, #1
    mov x9, #3
1:  madd x10, x21, x9, xzr
    add x10, x10, #1
    cmp x10, x20
    b.hs 2f
    mov x21, x10
    b 1b
2:  cbz x21, 9f
    mov x22, x21
3:  cmp x22, x20
    b.hs 6f
    add x9, x19, x22, lsl #5
    ldp x10, x11, [x9]
    ldp x12, x13, [x9, #16]
    stp x10, x11, [sp, #64]
    stp x12, x13, [sp, #80]
    mov x23, x22
4:  cmp x23, x21
    b.lo 5f
    sub x24, x23, x21
    add x0, x19, x24, lsl #5
    add x1, sp, #64
    bl SYM(k_compare)
    cmp x0, #0
    b.le 5f
    add x9, x19, x24, lsl #5
    add x10, x19, x23, lsl #5
    ldp x11, x12, [x9]
    ldp x13, x14, [x9, #16]
    stp x11, x12, [x10]
    stp x13, x14, [x10, #16]
    mov x23, x24
    b 4b
5:  add x9, x19, x23, lsl #5
    ldp x10, x11, [sp, #64]
    ldp x12, x13, [sp, #80]
    stp x10, x11, [x9]
    stp x12, x13, [x9, #16]
    add x22, x22, #1
    b 3b
6:  mov x9, #3
    udiv x21, x21, x9
    b 2b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ---- Blocked Issues Cache Rebuild (exact v0.7.6 compute_blocked_issues_map_impl) ----

#define BCS_NODES 0     // VEC of BN_* (32B)
#define BCS_EDGES 32    // VEC of PE_* (32B)
#define BCS_HASH  64    // uint32_t * (node_idx + 1)
#define BCS_MASK  72    // uint64_t
#define BCS_EXIST 80    // VEC of BR_* (32B)
#define BCS_IN_PART 112 // uint64_t: only the rows of the touched ones, and of their families
#define BCS_SIZE  128

// ---- What this command has touched of who is blocked, for the settling at its end
#define BS_SEEDS  0     // VEC of BE_*
#define BS_WHOLE  32    // uint64_t: `br` makes the whole table anew
#define BS_CLOSES 40    // uint64_t: changes of the status refresh a part, as in `close`
#define BS_SIZE   48
#define BE_ID     0     // STR
#define BE_WAITED 16    // uint64_t: those who wait for it, too
#define BE_SIZE   32

BSS_SYM(tb_touched, BS_SIZE, 3)
BSS_SYM(tb_lost_waits, 8, 3)        // not 0: an issue that isn't there has a row among those who wait
TEXT

// tb_seed(x0 = const STR *id, x1 = 1 if those who wait for it are touched, too)
tb_seed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x0, SYM(tb_touched)
    mov x1, #BE_SIZE
    bl tb_vec_push
    ldp x9, x10, [x19]
    stp x9, x10, [x0, #BE_ID]
    str x20, [x0, #BE_WAITED]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tb_whole(): the whole table
tb_whole:
    ADDR x9, SYM(tb_touched)
    mov x10, #1
    str x10, [x9, #BS_WHOLE]
    ret

// tb_like_external(x0 = p, x1 = n) -> 1 if SQL's LIKE 'external:%' takes it: capitals or not
tb_like_external:
    cmp x1, #9
    b.lo 8f
    ADDR x9, tb_s_external
    mov x10, #0
1:  ldrb w11, [x0, x10]
    ldrb w12, [x9, x10]
    sub w13, w11, #'A'
    cmp w13, #26
    b.hs 2f
    add w11, w11, #32
2:  cmp w11, w12
    b.ne 8f
    add x10, x10, #1
    cmp x10, #9
    b.lo 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// tb_bc_hash(x0 = BC_STATE *): the table over all nodes, at most half full
tb_bc_hash:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #(BCS_NODES + V_P)]
    lsl x9, x21, #2
    mov x22, #16
1:  cmp x22, x9
    b.hs 2f
    lsl x22, x22, #1
    b 1b
2:  lsl x0, x22, #2
    bl SYM(arena_alloc)
    sub x22, x22, #1
    str x0, [x19, #BCS_HASH]
    str x22, [x19, #BCS_MASK]
    mov x23, x0
    mov x24, #0
3:  cmp x24, x21
    b.hs 9f
    ldp x0, x1, [x20, #BN_ID]
    bl SYM(k_hash)
    and x10, x0, x22
4:  ldr w11, [x23, x10, lsl #2]
    cbz w11, 5f
    add x10, x10, #1
    and x10, x10, x22
    b 4b
5:  add x24, x24, #1
    str w24, [x23, x10, lsl #2]
    add x20, x20, #BN_SIZE
    b 3b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret


// tb_bc_lookup(x0 = BC_STATE *, x1 = const STR *id) -> x0 = node index, or -1.
tb_bc_lookup:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // bcs
    mov x20, x1                     // id STR *
    ldr x21, [x19, #BCS_HASH]
    cbz x21, 9f
    ldr x22, [x19, #BCS_MASK]
    ldp x0, x1, [x20]
    bl SYM(k_hash)
    and x23, x0, x22                // slot
    ldr x24, [x19, #(BCS_NODES + V_P)]
1:  ldr w9, [x21, x23, lsl #2]
    cbz w9, 9f
    sub x10, x9, #1                 // idx
    mov x11, #BN_SIZE
    madd x0, x10, x11, x24          // &nodes[idx].id
    mov x1, x20
    bl tb_str_eq_str
    cbnz x0, 8f
    add x23, x23, #1
    and x23, x23, x22
    b 1b
8:  ldr w9, [x21, x23, lsl #2]
    sub x0, x9, #1
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_bc_add(x0 = BC_STATE *, x1 = const STR *id) -> x0 = node index: a new one that is BN_LOST where no issue has this id. `br` asks
// `dependencies` without looking whether the issues are there
tb_bc_add:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl tb_bc_lookup
    tbz x0, #63, 9f
    add x0, x19, #BCS_NODES
    mov x1, #BN_SIZE
    bl tb_vec_push
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #BN_ID]
    mov w9, #BN_LOST
    str w9, [x0, #BN_FLAGS]
    ldr x20, [x19, #(BCS_NODES + V_N)]
    ldr x9, [x19, #BCS_MASK]
    lsl x10, x20, #1
    cmp x9, x10
    b.hs 1f
    mov x0, x19
    bl tb_bc_hash
    b 3f
1:  ldr x9, [x19, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x9, x20, x10, x9
    sub x9, x9, #BN_SIZE
    ldp x0, x1, [x9, #BN_ID]
    bl SYM(k_hash)
    ldr x9, [x19, #BCS_HASH]
    ldr x10, [x19, #BCS_MASK]
    and x0, x0, x10
2:  ldr w11, [x9, x0, lsl #2]
    cbz w11, 21f
    add x0, x0, #1
    and x0, x0, x10
    b 2b
21: str w20, [x9, x0, lsl #2]
3:  sub x0, x20, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tb_bc_seeds(x0 = BC_STATE *): the touched ones among the nodes
tb_bc_seeds:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x9, SYM(tb_touched)
    ldp x20, x21, [x9, #(BS_SEEDS + V_P)]
1:  cbz x21, 9f
    mov x0, x19
    add x1, x20, #BE_ID
    bl tb_bc_add
    ldr x9, [x19, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #BN_FLAGS]
    orr w10, w10, #BN_SEED
    ldr x11, [x20, #BE_WAITED]
    cbz x11, 2f
    orr w10, w10, #BN_WAITED
2:  str w10, [x9, #BN_FLAGS]
    add x20, x20, #BE_SIZE
    sub x21, x21, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_bc_root(x0 = uint32_t *up, x1 = node) -> x0 = who stands for its family
tb_bc_root:
1:  ldr w9, [x0, x1, lsl #2]
    cmp x9, x1
    b.eq 2f
    ldr w10, [x0, x9, lsl #2]
    str w10, [x0, x1, lsl #2]
    mov x1, x10
    b 1b
2:  mov x0, x1
    ret

// tb_bc_reach(x0 = BC_STATE *): BN_ANEW for each touched one and all that parent and child links join to it, up and down
//   x19 bcs  x20 nodes  x21 how many  x22 up: u32 for each  x23 edges  x24 how many  x25, x26
tb_bc_reach:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldp x20, x21, [x19, #(BCS_NODES + V_P)]
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    str w9, [x22, x9, lsl #2]
    add x9, x9, #1
    b 1b
2:  ldp x23, x24, [x19, #(BCS_EDGES + V_P)]
3:  cbz x24, 4f
    mov x0, x19
    add x1, x23, #PE_PARENT
    bl tb_bc_lookup
    mov x1, x0
    mov x0, x22
    bl tb_bc_root
    mov x25, x0
    mov x0, x19
    add x1, x23, #PE_CHILD
    bl tb_bc_lookup
    mov x1, x0
    mov x0, x22
    bl tb_bc_root
    str w25, [x22, x0, lsl #2]
    add x23, x23, #PE_SIZE
    sub x24, x24, #1
    b 3b
4:  mov x25, #0                     // the families
    mov x26, x20
5:  cmp x25, x21
    b.hs 6f
    ldr w9, [x26, #BN_FLAGS]
    tst w9, #BN_SEED
    b.eq 51f
    mov x0, x22
    mov x1, x25
    bl tb_bc_root
    mov x10, #BN_SIZE
    madd x10, x0, x10, x20
    ldr w9, [x10, #BN_FLAGS]
    orr w9, w9, #BN_ROOT
    str w9, [x10, #BN_FLAGS]
51: add x26, x26, #BN_SIZE
    add x25, x25, #1
    b 5b
6:  mov x25, #0                     // and all of theirs
    mov x26, x20
7:  cmp x25, x21
    b.hs 9f
    mov x0, x22
    mov x1, x25
    bl tb_bc_root
    mov x10, #BN_SIZE
    madd x10, x0, x10, x20
    ldr w9, [x10, #BN_FLAGS]
    tst w9, #BN_ROOT
    b.eq 71f
    ldr w9, [x26, #BN_FLAGS]
    orr w9, w9, #BN_ANEW
    str w9, [x26, #BN_FLAGS]
71: add x26, x26, #BN_SIZE
    add x25, x25, #1
    b 7b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Walk callback over `issues` for tb_blocked_cache_rebuild.
// Needs col 0 (id), col 7 (status), col 9 (issue_type), col 35 (is_template).
tb_bc_issue_cb:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..967] = DB_VAL[39] (936B)
    mov x19, x1                     // bcs
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(ISSUE_COLS * DV_SIZE)
    b.lo 0b
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, x19, #BCS_NODES
    mov x1, #BN_SIZE
    bl tb_vec_push
    mov x20, x0                     // node
    ldp x9, x10, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #BN_ID]
    ldp x9, x10, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #BN_STATUS]
    // Compute flags: bit0=terminal, bit1=template, bit2=epic
    mov w19, #0
    ldp x0, x1, [x20, #BN_STATUS]
    bl tb_is_terminal
    cbz x0, 1f
    orr w19, w19, #1
1:  ldr x9, [sp, #(32 + 35 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 2f
    ldr x9, [sp, #(32 + 35 * DV_SIZE + DV_INT)]
    cbz x9, 2f
    orr w19, w19, #2
2:  ldr x9, [sp, #(32 + 9 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    add x0, sp, #(32 + 9 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_epic
    mov x2, #4
    bl tb_str_eq
    cbz x0, 3f
    orr w19, w19, #4
3:  str w19, [x20, #BN_FLAGS]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

// Walk callback over `dependencies` for tb_blocked_cache_rebuild.
tb_bc_dep_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..119]  = DB_VAL[3] (72B)
    // [sp, #128..143] = STR blocker_str
    mov x19, x1                     // bcs
    add x1, sp, #48
    mov x9, #0
0:  str xzr, [x1, x9]
add x9, x9, #8
cmp x9, #72
b.lo 0b
    mov x2, #3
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
    // Check direct blocking type ('blocks','conditional-blocks','waits-for')
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    bl tb_is_direct_blocking_type
    cbz x0, 3f
    // Ignore external targets
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl tb_like_external
    cbnz x0, 8f
    // its issue, there or not
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_LEN)]
    cbz x9, 8f
    mov x0, x19
    add x1, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    bl tb_bc_add
    mov x20, x0                     // src node idx
    // Lookup depends_on_id
    mov x0, x19
    add x1, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    bl tb_bc_lookup
    tbnz x0, #63, 1f
    // Target exists: must be non-terminal and non-template
    ldr x9, [x19, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x21, x0, x10, x9           // target node
    madd x11, x20, x10, x9
    ldr w9, [x21, #BN_FLAGS]
    tst w9, #BN_WAITED
    b.eq 11f
    ldr w10, [x11, #BN_FLAGS]
    orr w10, w10, #BN_SEED
    str w10, [x11, #BN_FLAGS]
11: tst w9, #BN_LOST
    b.ne 1f
    tst w9, #3                      // terminal or template -> does not block
    b.ne 8f
    // Build "<depends_on_id>:<target.status>"
    ldp x22, x9, [x21, #BN_STATUS]
    b 2f
1:  // Target missing (LEFT JOIN -> COALESCE(i.status, 'unknown'))
    ADDR x22, tb_s_unknown
    mov x9, #7
2:  // Concat depends_on_id + ":" + status(x22, x9)
    str x9, [sp, #144]              // save status_len
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    add x10, x1, x9
    add x10, x10, #1
    str x10, [sp, #136]             // total_len
    mov x0, x10
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // blocker ptr
    mov x21, x0
    ldp x1, x2, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl tb_memcpy
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_LEN)]
    add x21, x21, x9
    mov w10, #':'
    strb w10, [x21], #1
    mov x0, x21
    mov x1, x22
    ldr x2, [sp, #144]
    bl tb_memcpy
    // Append to nodes[x20].blockers
    ldr x9, [x19, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x0, x20, x10, x9
    add x0, x0, #BN_BLOCKERS
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0]
    b 8f

3:  // Check 'parent-child' edge (neither side external)
    add x0, sp, #(48 + 2 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_parent_child
    mov x2, #12
    bl tb_str_eq
    cbz x0, 8f
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    bl tb_like_external
    cbnz x0, 8f
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl tb_like_external
    cbnz x0, 8f
    mov x0, x19
    add x1, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    bl tb_bc_add
    mov x0, x19
    add x1, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    bl tb_bc_add
    add x0, x19, #BCS_EDGES
    mov x1, #PE_SIZE
    bl tb_vec_push
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]  // parent = depends_on_id
    stp x9, x10, [x0, #PE_PARENT]
    ldp x9, x10, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]  // child = issue_id
    stp x9, x10, [x0, #PE_CHILD]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// Walk callback over existing `blocked_issues_cache` rows (to drop them cleanly).
tb_bc_exist_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..103] = DB_VAL[3] (72B)
    mov x19, x0                     // row
    mov x20, x1                     // bcs
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
add x9, x9, #8
cmp x9, #72
b.lo 0b
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x20, #BCS_EXIST
    mov x1, #BCR_SIZE
    bl tb_vec_push
    mov x20, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #BCR_ROWID]
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    add x1, x20, #BCR_ID
    bl tb_dup_str
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    add x1, x20, #BCR_AT
    bl tb_dup_str
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tb_bc_hurt(x0 = TB_CTX *, x1 = BCS *) -> 2 if a row of blocked_issues_cache would go or come, and one of its two indexes is hurt, else 0. `br` makes
// these rows anew in a change of its own, behind the command's: if that fails, the rows and the mark "stale" stay
//   x19 TB_CTX  x20 BCS  x21 the row or the node  x22 how many are left
.p2align 2
tb_bc_hurt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_hurt)
    ldp x10, x11, [x9, #HU_COUNT]
    cbz x10, 8f
    ldr w12, [x19, #(TC_ROOTS + TR_B_AUTO)]
    cmp x11, x12
    b.eq 10f
    ldr w12, [x19, #(TC_ROOTS + TR_B_AT)]
    cmp x11, x12
    b.ne 8f
10: ldp x21, x22, [x20, #(BCS_EXIST + V_P)]
1:  cbz x22, 3f
    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 7f
    mov x0, x20
    add x1, x21, #BCR_ID
    bl tb_bc_lookup
    tbnz x0, #63, 2f
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x9, x0, x10, x9
    ldr w9, [x9, #BN_FLAGS]
    tst w9, #BN_ANEW
    b.ne 7f
2:  add x21, x21, #BCR_SIZE
    sub x22, x22, #1
    b 1b
3:  ldp x21, x22, [x20, #(BCS_NODES + V_P)]
4:  cbz x22, 8f
    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 5f
    ldr w9, [x21, #BN_FLAGS]
    tst w9, #BN_ANEW
    b.eq 6f
5:  ldr x9, [x21, #(BN_BLOCKERS + V_N)]
    cbnz x9, 7f
6:  add x21, x21, #BN_SIZE
    sub x22, x22, #1
    b 4b
7:  mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_blocked_cache_rebuild(x0 = TB_CTX *tc, x1 = 1 for only what tb_touched names) -> 0, NOT_MINE, or 2 if it changed nothing (tb_bc_hurt).
tb_blocked_cache_rebuild:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = VEC queue (u32 node indices) / reused as VEC out_kvs (KV 32B)
    // [sp, #128..199] = DB_VAL[3] (72B)
    // [sp, #200..215] = STR rec
    // [sp, #216..231] = STR marker
    // [sp, #232]      = head_arr (u32 *)
    // [sp, #240]      = next_arr (u32 *)
    // [sp, #248]      = child_arr (u32 *)
    mov x19, x0                     // tc
    mov x21, x1
    mov x0, #BCS_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // bcs
    str x21, [x20, #BCS_IN_PART]

    mov x0, x19
    bl tb_sync_view

    // 1. Walk `issues`
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ADDR x2, tb_bc_issue_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 99f

    // 2. Build hash table over nodes
    mov x0, x20
    bl tb_bc_hash
    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 4f
    mov x0, x20
    bl tb_bc_seeds

4:  // 3. Walk `dependencies`
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ADDR x2, tb_bc_dep_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 99f

    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 40f
    mov x0, x20
    bl tb_bc_reach
40: // 4. Build CSR adjacency for parent-child edges (if any)
    ldr x21, [x20, #(BCS_NODES + V_N)]
    ldr x22, [x20, #(BCS_EDGES + V_N)]
    cbz x22, 50f
    // head[n_nodes] initialized to 0xffffffff, next[n_edges], child[n_edges], parent[n_edges]
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #232]              // head
    mov x9, #0
    mov w10, #-1
41: cmp x9, x21
    b.hs 42f
    str w10, [x0, x9, lsl #2]
    add x9, x9, #1
    b 41b
42: lsl x0, x22, #2
    bl SYM(arena_alloc)
    str x0, [sp, #240]              // next
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    str x0, [sp, #248]              // child_idx

    ldr x23, [x20, #(BCS_EDGES + V_P)]
    mov x24, #0                     // e
    mov x25, #0                     // valid edge count
43: cmp x24, x22
    b.hs 45f
    add x26, x23, x24, lsl #5       // &edges[e]
    mov x0, x20
    add x1, x26, #PE_PARENT
    bl tb_bc_lookup
    tbnz x0, #63, 44f
    mov x27, x0                     // p_idx
    mov x0, x20
    add x1, x26, #PE_CHILD
    bl tb_bc_lookup
    tbnz x0, #63, 44f
    mov x28, x0                     // c_idx
    // Insert (p_idx -> c_idx) at head[p_idx]
    ldr x9, [sp, #232]              // head
    ldr x10, [sp, #240]             // next
    ldr x11, [sp, #248]             // child
    ldr w12, [x9, x27, lsl #2]
    str w12, [x10, x25, lsl #2]
    str w28, [x11, x25, lsl #2]
    str w25, [x9, x27, lsl #2]
    add x25, x25, #1
44: add x24, x24, #1
    b 43b

45: // 5. Propagate blocked parents down parent-child edges (BFS)
    stp xzr, xzr, [sp, #96]         // queue VEC
    str xzr, [sp, #112]
    ldr x24, [x20, #(BCS_NODES + V_P)]
    mov x23, #0
46: cmp x23, x21
    b.hs 47f
    mov x9, #BN_SIZE
    madd x10, x23, x9, x24
    ldr x11, [x10, #(BN_BLOCKERS + V_N)]
    cbz x11, 461f
    add x0, sp, #96
    mov x1, #4
    bl tb_vec_push
    str w23, [x0]
461:
    add x23, x23, #1
    b 46b

47: mov x23, #0                     // q_head
471:
    ldr x9, [sp, #(96 + V_N)]
    cmp x23, x9
    b.hs 48f
    ldr x10, [sp, #(96 + V_P)]
    ldr w24, [x10, x23, lsl #2]     // p_idx
    add x23, x23, #1
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x25, x24, x10, x9          // parent node
    ldr w11, [x25, #BN_FLAGS]
    tbnz w11, #3, 471b              // already seen
    orr w11, w11, #8
    str w11, [x25, #BN_FLAGS]
    ldr x9, [sp, #232]              // head
    ldr w26, [x9, x24, lsl #2]      // e = head[p_idx]
    cmn w26, #1
    b.eq 471b
    // Build marker = "<parent.id>:parent-blocked"
    ldp x0, x1, [x25, #BN_ID]
    ADDR x2, tb_s_parent_blocked
    mov x3, #15
    add x4, sp, #216
    bl tb_concat2
472:
    cmn w26, #1
    b.eq 471b
    ldr x9, [sp, #248]              // child_arr
    ldr w27, [x9, x26, lsl #2]      // c_idx
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x28, x27, x10, x9          // child node
    // Check if marker already in child.blockers
    ldp x9, x10, [x28, #(BN_BLOCKERS + V_P)]
    mov x11, #0
473:
    cmp x11, x10
    b.hs 474f
    add x0, x9, x11, lsl #4
    add x1, sp, #216
    stp x9, x10, [sp, #128]
    str x11, [sp, #144]
    bl tb_str_eq_str
    ldp x9, x10, [sp, #128]
    ldr x11, [sp, #144]
    cbnz x0, 475f                   // already has marker
    add x11, x11, #1
    b 473b
474:
    add x0, x28, #BN_BLOCKERS
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
    add x0, sp, #96
    mov x1, #4
    bl tb_vec_push
    str w27, [x0]
475:
    ldr x9, [sp, #240]              // next_arr
    ldr w26, [x9, x26, lsl #2]
    b 472b

48: // 6. Add open-child blockers for epic parents (AFTER propagation!)
    ldr x23, [x20, #(BCS_EDGES + V_P)]
    ldr x22, [x20, #(BCS_EDGES + V_N)]
    mov x24, #0
481:
    cmp x24, x22
    b.hs 50f
    add x25, x23, x24, lsl #5
    mov x0, x20
    add x1, x25, #PE_PARENT
    bl tb_bc_lookup
    tbnz x0, #63, 482f
    mov x26, x0                     // p_idx
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x27, x26, x10, x9          // parent node
    ldr w11, [x27, #BN_FLAGS]
    tbz w11, #2, 482f               // parent must be epic!
    mov x0, x20
    add x1, x25, #PE_CHILD
    bl tb_bc_lookup
    tbnz x0, #63, 482f
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x28, x0, x10, x9           // child node
    ldr w11, [x28, #BN_FLAGS]
    tst w11, #3                     // child must be non-terminal & non-template
    b.ne 482f
    tst w11, #BN_LOST               // and there
    b.ne 482f
    ldp x0, x1, [x28, #BN_ID]
    ADDR x2, tb_s_child_open
    mov x3, #11
    add x4, sp, #216
    bl tb_concat2
    add x0, x27, #BN_BLOCKERS
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
482:
    add x24, x24, #1
    b 481b

50: // 7. Drop all existing rows in blocked_issues_cache, or those that are made anew
    mov x25, #0                     // the last number of those that stay
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    ADDR x2, tb_bc_exist_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 99f
    mov x0, x19
    mov x1, x20
    bl tb_bc_hurt
    cbnz x0, 100f
    ldp x22, x23, [x20, #(BCS_EXIST + V_P)]
51: cbz x23, 59f
    ldr x24, [x22, #BCR_ROWID]
    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 53f
    mov x0, x20
    add x1, x22, #BCR_ID
    bl tb_bc_lookup
    tbnz x0, #63, 52f
    ldr x9, [x20, #(BCS_NODES + V_P)]
    mov x10, #BN_SIZE
    madd x9, x0, x10, x9
    ldr w9, [x9, #BN_FLAGS]
    tst w9, #BN_ANEW
    b.ne 53f
52: cmp x24, x25
    csel x25, x24, x25, gt
    b 54f
53: add x0, sp, #128
    ldp x1, x2, [x22, #BCR_ID]
    bl tb_set_text
    add x0, sp, #(128 + DV_SIZE)
    ldp x1, x2, [x22, #BCR_AT]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AUTO)]
    add x2, sp, #128
    mov x3, x24
    mov x4, #0
    bl tb_idx1
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AT)]
    add x2, sp, #(128 + DV_SIZE)
    mov x3, x24
    mov x4, #0
    bl tb_idx1
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    mov x2, x24
    bl SYM(table_drop)
    cbnz x0, 99f
54: add x22, x22, #BCR_SIZE
    sub x23, x23, #1
    b 51b
59: str x25, [sp, #232]

    // 8. Serialize non-empty blocker lists and collect (id, json) KVs
    stp xzr, xzr, [sp, #96]         // out_kvs VEC
    str xzr, [sp, #112]
    ldp x22, x21, [x20, #(BCS_NODES + V_P)]
    mov x23, #0
61: cmp x23, x21
    b.hs 70f
    mov x9, #BN_SIZE
    madd x24, x23, x9, x22          // node
    ldr x9, [x20, #BCS_IN_PART]
    cbz x9, 611f
    ldr w9, [x24, #BN_FLAGS]
    tst w9, #BN_ANEW
    b.eq 65f
611:
    ldp x25, x26, [x24, #(BN_BLOCKERS + V_P)]
    cbz x26, 65f
    ldr w9, [x24, #BN_FLAGS]
    tst w9, #BN_LOST
    b.eq 612f
    ADDR x9, SYM(tb_lost_waits)
    str x20, [x9]
612:
    mov x0, x25
    mov x1, x26
    bl tb_sort_strs
    mov x0, x25
    mov x1, x26
    bl tb_dedup_strs
    mov x26, x0                     // deduped count
    cbz x26, 65f
    // Serialize JSON array into g_ctx out buffer temporarily
    ADDR x27, SYM(g_ctx)
    ldr x28, [x27, #CTX_OUT_LEN]
    mov w9, #'['
    strb w9, [sp, #216]
    add x0, sp, #216
    mov x1, #1
    bl SYM(out_bytes)
    mov x10, #0                     // bi
62: cmp x10, x26
    b.hs 63f
    str x10, [sp, #224]
    cbz x10, 621f
    mov w9, #','
    strb w9, [sp, #216]
    add x0, sp, #216
    mov x1, #1
    bl SYM(out_bytes)
621:
    ldr x10, [sp, #224]
    add x9, x25, x10, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    ldr x10, [sp, #224]
    add x10, x10, #1
    b 62b
63: mov w9, #']'
    strb w9, [sp, #216]
    add x0, sp, #216
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x27, #CTX_OUT_LEN]
    sub x25, x9, x28                // json_len
    str x28, [x27, #CTX_OUT_LEN]    // restore out_len
    mov x0, x25
    bl SYM(arena_alloc)
    mov x26, x0                     // json_ptr
    ldr x1, [x27, #CTX_OUT_PTR]
    add x1, x1, x28
    mov x2, x25
    bl tb_memcpy
    add x0, sp, #96
    mov x1, #KV_SIZE
    bl tb_vec_push
    ldp x9, x10, [x24, #BN_ID]
    stp x9, x10, [x0, #KV_KEY]
    stp x26, x25, [x0, #KV_VAL]
65: add x23, x23, #1
    b 61b

70: // 9. Sort KVs by issue_id and insert into blocked_issues_cache + 2 indexes
    ldp x22, x23, [sp, #96]
    mov x0, x22
    mov x1, x23
    bl tb_sort_kvs
    mov x24, #0                     // i
71: cmp x24, x23
    b.hs 80f
    add x25, x22, x24, lsl #5       // &kv[i]
    ldr x9, [sp, #232]
    add x26, x24, x9
    add x26, x26, #1                // behind those that stay
    add x0, sp, #128
    ldp x1, x2, [x25, #KV_KEY]
    bl tb_set_text
    add x0, sp, #(128 + 1 * DV_SIZE)
    ldp x1, x2, [x25, #KV_VAL]
    bl tb_set_text
    add x0, sp, #(128 + 2 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_SPACE]
    bl tb_set_text
    add x0, sp, #128
    mov x1, #3
    add x2, sp, #200
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    mov x2, x26
    add x3, sp, #200
    bl SYM(table_put)
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AUTO)]
    add x2, sp, #128
    mov x3, x26
    mov x4, #1
    bl tb_idx1
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AT)]
    add x2, sp, #(128 + 2 * DV_SIZE)
    mov x3, x26
    mov x4, #1
    bl tb_idx1
    cbnz x0, 99f
    add x24, x24, #1
    b 71b

80: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// ---- Hydrate full ISSUE from tc->view (for change_done export_line / jsonl_row_hashes) ----

// tb_load_col_str(x0 = const DB_VAL *v, x1 = STR *dst, x2 = empty_means_missing): copies TEXT val into *dst.
tb_load_col_str:
    ldr x9, [x0, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [x0, #DV_PTR]
    cbz x2, 2f
    cbz x10, 1f
2:  stp x9, x10, [x1]
    ret
1:  stp xzr, xzr, [x1]
    ret

// tb_fill_issue_from_vals(x0 = TB_CTX *tc, x1 = int64_t rowid, x2 = DB_VAL *vals39, x3 = ISSUE *out, x4 = STR *hash_out)
// -> 0 or NOT_MINE. Populates *out from already-decoded vals[39] + labels + deps + comments on tc->view.
// Caller must have called tb_sync_view(tc). Clobbers vals39[0..6] as scratch after copying scalar fields.
tb_fill_issue_from_vals:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = DB_ROW (24B)
    // [sp, #128..159] = VEC rowids (32B)
    // [sp, #160..175] = DATE tmp
    mov x19, x0                     // tc
    mov x23, x1                     // issue_rowid
    mov x24, x2                     // vals[39]
    mov x21, x3                     // out ISSUE *
    mov x22, x4                     // hash_out (or 0)

    // Zero ISSUE
    mov x9, #0
0:  add x10, x21, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ISSUE_SIZE
    b.lo 0b
    mov x9, #(1 << 63)
    str x9, [x21, #I_DEFER_SEC]
    str x23, [x21, #I_ROWID]

    // Save content_hash (col 1) if requested
    ADDR x25, tb_date_cols
01: ldrb w9, [x25], #1              // dates in another form
    cbz w9, 02f
    ubfx x1, x9, #6, #1
    and x9, x9, #63
    mov x10, #DV_SIZE
    madd x0, x9, x10, x24
    bl SYM(row_date_usual)
    cbnz x0, 99f
    b 01b
02: cbz x22, 1f
    add x0, x24, #(1 * DV_SIZE)
    mov x1, x22
    mov x2, #0                      // "" is a hash for br, too: only NULL leaves {0, 0}
    bl tb_load_col_str

1:  // Map scalar fields (preserving I_LINE = 0, I_RAW = 0)
    add x0, x24, #(0 * DV_SIZE)
    add x1, x21, #I_ID
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(2 * DV_SIZE)
    add x1, x21, #I_TITLE
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(3 * DV_SIZE)
    add x1, x21, #I_DESCRIPTION
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(4 * DV_SIZE)
    add x1, x21, #I_DESIGN
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(5 * DV_SIZE)
    add x1, x21, #I_ACCEPTANCE
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(6 * DV_SIZE)
    add x1, x21, #I_NOTES
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(7 * DV_SIZE)
    add x1, x21, #I_STATUS
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(9 * DV_SIZE)
    add x1, x21, #I_TYPE
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(10 * DV_SIZE)
    add x1, x21, #I_ASSIGNEE
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(11 * DV_SIZE)
    add x1, x21, #I_OWNER
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(13 * DV_SIZE)
    add x1, x21, #I_CREATED_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(14 * DV_SIZE)
    add x1, x21, #I_CREATED_BY
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(15 * DV_SIZE)
    add x1, x21, #I_UPDATED_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(16 * DV_SIZE)
    add x1, x21, #I_CLOSED_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(17 * DV_SIZE)
    add x1, x21, #I_CLOSE_REASON
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(18 * DV_SIZE)
    add x1, x21, #I_CLOSED_BY_SESSION
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(19 * DV_SIZE)
    add x1, x21, #I_DUE_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(20 * DV_SIZE)
    add x1, x21, #I_DEFER_UNTIL
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(21 * DV_SIZE)
    add x1, x21, #I_EXTERNAL_REF
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(22 * DV_SIZE)
    add x1, x21, #I_SOURCE_SYSTEM
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(23 * DV_SIZE)
    add x1, x21, #I_SOURCE_REPO
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(24 * DV_SIZE)
    add x1, x21, #I_DELETED_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(25 * DV_SIZE)
    add x1, x21, #I_DELETED_BY
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(26 * DV_SIZE)
    add x1, x21, #I_DELETE_REASON
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(27 * DV_SIZE)
    add x1, x21, #I_ORIGINAL_TYPE
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(29 * DV_SIZE)
    add x1, x21, #I_COMPACTED_AT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(30 * DV_SIZE)
    add x1, x21, #I_COMPACTED_AT_COMMIT
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(32 * DV_SIZE)
    add x1, x21, #I_SENDER
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(36 * DV_SIZE)
    add x1, x21, #I_SOURCE_REPO_PATH
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(37 * DV_SIZE)
    add x1, x21, #I_AGENT_CONTEXT
    mov x2, #1
    bl tb_load_col_str
    add x0, x24, #(38 * DV_SIZE)
    add x1, x21, #I_PREREQUISITES
    mov x2, #1
    bl tb_load_col_str

    // Integers & flags (NULL compaction_level / original_size -> 1<<63 sentinel matching Option<i32>::None)
    ldr x9, [x24, #(8 * DV_SIZE + DV_INT)]
    str w9, [x21, #I_PRIORITY]
    mov x11, #(1 << 63)
    ldr x10, [x24, #(28 * DV_SIZE + DV_TYPE)]
    ldr x9, [x24, #(28 * DV_SIZE + DV_INT)]
    cmp x10, #DB_VAL_INT
    csel x9, x9, x11, eq
    str x9, [x21, #I_COMPACTION]
    ldr x10, [x24, #(31 * DV_SIZE + DV_TYPE)]
    ldr x9, [x24, #(31 * DV_SIZE + DV_INT)]
    cmp x10, #DB_VAL_INT
    csel x9, x9, x11, eq
    str x9, [x21, #I_ORIGINAL_SIZE]
    mov w25, #0                     // bits
    ldr x9, [x24, #(12 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 11f
    ldr x9, [x24, #(12 * DV_SIZE + DV_INT)]
    str x9, [x21, #I_MINUTES]
    orr w25, w25, #IB_MINUTES
11: ldr x9, [x24, #(34 * DV_SIZE + DV_INT)]
    cbz x9, 12f
    orr w25, w25, #IB_PINNED
12: ldr x9, [x24, #(35 * DV_SIZE + DV_INT)]
    cbz x9, 13f
    orr w25, w25, #IB_TEMPLATE
13: ldr x9, [x24, #(33 * DV_SIZE + DV_INT)]
    cbz x9, 14f
    orr w25, w25, #IB_WISP
14: ldp x0, x1, [x21, #I_STATUS]
    bl tb_is_terminal
    cbz x0, 15f
    orr w25, w25, #IB_TERMINAL
15: str w25, [x21, #I_BITS]

    // Parse created_at and updated_at into sec/ns
    ldp x0, x1, [x21, #I_CREATED_AT]
    add x2, sp, #160
    bl tb_parse_date_any
    cbnz x0, 99f
    ldr x9, [sp, #160]
    str x9, [x21, #I_CREATED_SEC]
    ldr w9, [sp, #168]
    str w9, [x21, #I_CREATED_NS]

    ldp x0, x1, [x21, #I_UPDATED_AT]
    add x2, sp, #160
    bl tb_parse_date_any
    cbnz x0, 99f
    ldr x9, [sp, #160]
    str x9, [x21, #I_UPDATED_SEC]
    ldr w9, [sp, #168]
    str w9, [x21, #I_UPDATED_NS]

    add x20, x21, #I_ID             // const STR *issue_id

    // Hydrate labels via TR_L_ISSUE
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_L_ISSUE)]
    mov x2, x20
    add x3, sp, #128
    bl tb_find_all_text
    cbnz x0, 99f
    ldp x25, x26, [sp, #128]        // rowids ptr, count
    cbz x26, 30f
    lsl x0, x26, #4
    bl SYM(arena_alloc)
    str x0, [x21, #I_LABELS]
    str xzr, [sp, #176]             // out_cnt = 0
    mov x27, x0                     // dst STR *
    mov x28, #0                     // i
20: cmp x28, x26
    b.hs 29f
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_LABELS)]
    ldr x2, [x25, x28, lsl #3]
    add x3, sp, #96
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 28f                        // TableSeek::NotFound -> skip
    cbnz x0, 99f
    add x0, sp, #96
    mov x1, x24
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x12, [sp, #176]
    ldp x9, x10, [x24, #(1 * DV_SIZE + DV_PTR)]
    add x11, x27, x12, lsl #4
    stp x9, x10, [x11]
    add x12, x12, #1
    str x12, [sp, #176]
28: add x28, x28, #1
    b 20b
29: ldr x9, [sp, #176]
    str w9, [x21, #I_NLABELS]

30: // Hydrate dependencies via TR_D_ISSUE (fallback to full scan of TR_DEPS if index is damaged)
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_D_ISSUE)]
    mov x2, x20
    add x3, sp, #128
    bl tb_find_all_text
    cbz x0, 305f
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    add x9, sp, #128
    stp x20, x9, [sp, #160]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ADDR x2, tb_dep_scan_cb
    add x3, sp, #160
    bl SYM(tree_walk)
    cbnz x0, 99f
305: ldp x25, x26, [sp, #128]
    cbz x26, 40f
    lsl x0, x26, #7                 // DEP_SIZE = 128
    bl SYM(arena_alloc)
    str x0, [x21, #I_DEPS]
    str xzr, [sp, #176]             // out_cnt = 0
    mov x27, x0                     // dst DEP *
    mov x28, #0
31: cmp x28, x26
    b.hs 39f
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ldr x2, [x25, x28, lsl #3]
    add x3, sp, #96
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 38f                        // TableSeek::NotFound (e.g. odd_number) -> skip
    cbnz x0, 99f
    mov x9, #0
310:
    str xzr, [x24, x9]
    add x9, x9, #8
    cmp x9, #(7 * DV_SIZE)
    b.lo 310b
    add x0, sp, #96
    mov x1, x24
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x12, [sp, #176]
    add x23, x27, x12, lsl #7       // &deps[out_cnt]
    add x12, x12, #1
    str x12, [sp, #176]
    add x0, x24, #(0 * DV_SIZE)
    add x1, x23, #D_ISSUE_ID
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(1 * DV_SIZE)
    add x1, x23, #D_TARGET
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(2 * DV_SIZE)
    add x1, x23, #D_TYPE
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(3 * DV_SIZE)
    mov x1, #1
    bl SYM(row_date_usual)
    cbnz x0, 99f
    add x0, x24, #(3 * DV_SIZE)
    add x1, x23, #D_CREATED_AT
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(4 * DV_SIZE)
    add x1, x23, #D_CREATED_BY
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(5 * DV_SIZE)
    add x1, x23, #D_METADATA
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(6 * DV_SIZE)
    add x1, x23, #D_THREAD
    mov x2, #0
    bl tb_load_col_str
    ldp x0, x1, [x23, #D_CREATED_AT]
    add x2, sp, #160
    bl tb_parse_date_any
    cbnz x0, 99f
    ldr x9, [sp, #160]
    str x9, [x23, #D_CREATED_SEC]
    ldr w9, [sp, #168]
    str w9, [x23, #D_CREATED_NS]
38: add x28, x28, #1
    b 31b
39: ldr x9, [sp, #176]
    str w9, [x21, #I_NDEPS]

40: // Hydrate comments via TR_C_ISSUE
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_C_ISSUE)]
    mov x2, x20
    add x3, sp, #128
    bl tb_find_all_text
    cbnz x0, 99f
    ldp x25, x26, [sp, #128]
    cbz x26, 80f
    mov x9, #COMMENT_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    str x0, [x21, #I_COMMENTS]
    str w26, [x21, #I_NCOMMENTS]
    mov x27, x0                     // dst COMMENT *
    mov x28, #0
41: cmp x28, x26
    b.hs 80f
    ldr x23, [x25, x28, lsl #3]     // comment rowid = id
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    mov x2, x23
    add x3, sp, #96
    bl SYM(tree_seek)
    cbnz x0, 99f
    mov x9, #0
410:
    str xzr, [x24, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 410b
    add x0, sp, #96
    mov x1, x24
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 99f
    mov x9, #COMMENT_SIZE
    madd x9, x28, x9, x27           // &comments[i]
    str x23, [x9, #C_NUMBER]
    mov x23, x9
    add x0, x24, #(1 * DV_SIZE)
    add x1, x23, #C_ISSUE_ID
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(2 * DV_SIZE)
    add x1, x23, #C_AUTHOR
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(3 * DV_SIZE)
    add x1, x23, #C_TEXT
    mov x2, #0
    bl tb_load_col_str
    add x0, x24, #(4 * DV_SIZE)
    mov x1, #1
    bl SYM(row_date_usual)
    cbnz x0, 99f
    add x0, x24, #(4 * DV_SIZE)
    add x1, x23, #C_CREATED_AT
    mov x2, #0
    bl tb_load_col_str
    ldp x0, x1, [x23, #C_CREATED_AT]
    add x2, sp, #160
    bl tb_parse_date_any
    cbnz x0, 99f
    ldr x9, [sp, #160]
    str x9, [x23, #C_ORDER]
    ldr w9, [sp, #168]
    str w9, [x23, #(C_ORDER + 8)]
    add x28, x28, #1
    b 41b

80: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

RODATA
tb_date_cols:                       // the columns of `issues` with a date, and 64 for one that has to be there
    .byte 13 + 64, 15 + 64, 16, 19, 20, 24, 29, 0
TEXT

// tb_dep_scan_cb(x0 = const DB_ROW *row, x1 = {const STR *iss_id, VEC *rowids} *ctx):
// Fallback scan of `dependencies` table when idx_dependencies_issue is damaged.
.p2align 2
tb_dep_scan_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL col 0 (issue_id)
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ldr x1, [x20, #0]
    bl tb_str_eq_str
    cbz x0, 8f
    ldr x0, [x20, #8]               // VEC *rowids
    mov x1, #8
    bl tb_vec_push
    ldr x9, [x19, #0]               // row->rowid
    str x9, [x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tb_issue_scan_cb(x0 = const DB_ROW *row, x1 = { const STR *id (8), u64 found (8), DB_ROW *out (8) } *ctx)
.p2align 2
tb_issue_scan_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL col 0
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ldr x1, [x20, #0]
    bl tb_str_eq_str
    cbz x0, 8f
    mov x9, #1
    str x9, [x20, #8]
    ldr x10, [x20, #16]
    ldp x11, x12, [x19, #0]
    ldr x13, [x19, #16]
    stp x11, x12, [x10, #0]
    str x13, [x10, #16]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tb_hydrate_issue(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = ISSUE *out, x3 = STR *hash_out)
// -> 0 (found), 1 (not found), NOT_MINE.
// Populates ISSUE from tc->view (row + labels + deps + comments). Supports tombstones with NULL closed_at.
tb_hydrate_issue:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = { rowid, count }
    // [sp, #80..103]  = DB_ROW (24B)
    // [sp, #112]      = ncols
    // [sp, #120..143] = scan ctx { const STR *id, u64 found, DB_ROW *out }
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    mov x21, x2                     // out ISSUE *
    mov x22, x3                     // hash_out (or 0)

    mov x0, x19
    bl tb_sync_view

    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x20
    add x3, sp, #64
    add x4, sp, #72
    bl tb_find_one_text
    cbnz x0, 5f                     // damaged sqlite_autoindex_issues_1 -> fall back to scanning TR_ISSUES
    ldr x9, [sp, #72]
    cbz x9, 98f
    cmp x9, #1
    b.ne 99f
    ldr x23, [sp, #64]

    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x23
    add x3, sp, #80
    bl SYM(tree_seek)
    cbz x0, 10f
    cmp x0, #1
    b.ne 99f
5:  // TableSeek::NotFound or damaged TR_I_ID: scan TR_ISSUES (matches export query)
    str x20, [sp, #120]
    str xzr, [sp, #128]
    add x9, sp, #80
    str x9, [sp, #136]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ADDR x2, tb_issue_scan_cb
    add x3, sp, #120
    bl SYM(tree_walk)
    tbnz x0, #63, 99f
    ldr x9, [sp, #128]
    cbz x9, 98f
    ldr x23, [sp, #(80 + DR_ROWID)]
10: mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x24, x0
    add x0, sp, #80
    mov x1, x24
    mov x2, #ISSUE_COLS
    add x3, sp, #112
    bl SYM(record_decode)
    cbnz x0, 99f
    add x0, x24, #(7 * DV_SIZE)
    mov x1, #1
    bl tb_word
    cbnz x0, 99f
    add x0, x24, #(9 * DV_SIZE)
    mov x1, #0
    bl tb_word
    cbnz x0, 99f

    mov x0, x19
    mov x1, x23
    mov x2, x24
    mov x3, x21
    mov x4, x22
    bl tb_fill_issue_from_vals
    b 100f
98: mov x0, #1
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ---- JSONL row hashes (`metadata.jsonl_row_hashes`) updater ----

// tb_hash_issue_line(x0 = TB_CTX *tc, x1 = const ISSUE *iss, x2 = STR *hex64_out) -> 0 or NOT_MINE.
// Calls export_line_db(iss, &tc->view) into temporary slice of g_ctx out buffer, hashes with sha256 + hex32, restores out len.
tb_hash_issue_line:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = sha256 digest (32B)
    mov x19, x2                     // hex64_out
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    add x9, x0, #TC_VIEW
    mov x0, x1                      // iss
    mov x1, x9                      // &tc->view
    bl SYM(export_line_db)
    cbnz x0, 9f
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x1, x9, x21                 // line len
    ldr x0, [x20, #CTX_OUT_PTR]
    add x0, x0, x21                 // line ptr
    str x21, [x20, #CTX_OUT_LEN]    // restore
    add x2, sp, #48
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [x19]
    mov x1, x0
    add x0, sp, #48
    bl SYM(hex32)
    mov x0, #0
    b 10f
9:  str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tb_parse_json_str(x0 = cur, x1 = end, x2 = STR *out) -> x0 = next_cur (after closing '"'), or 0 on error.
tb_parse_json_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cur
    mov x20, x1                     // end
    mov x21, x2                     // out
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 9f
    add x19, x19, #1                // start of string body
    mov x22, x19                    // scan ptr
    mov w10, #0                     // has_bs
1:  cmp x22, x20
    b.hs 9f
    ldrb w9, [x22]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #'\\'
    b.ne 11f
    mov w10, #1
    add x22, x22, #2
    b 1b
11: cmp w9, #0x20
    b.lo 9f
    add x22, x22, #1
    b 1b
2:  sub x1, x22, x19                // body len
    add x22, x22, #1                // after '"'
    cbnz w10, 3f
    stp x19, x1, [x21]
    mov x0, x22
    b 10f
3:  mov x0, x19
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, x22
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_parse_kv_map(x0 = const STR *json, x1 = VEC *kvs_out) -> 0 or NOT_MINE.
// Parses flat JSON object {"id":"hash",...} into VEC of KV (32B).
tb_parse_kv_map:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR k, [sp, #64..79] = STR v
    ldp x19, x20, [x0]              // cur, len
    mov x21, x1                     // kvs_out
    stp xzr, xzr, [x21, #V_P]
    str xzr, [x21, #V_CAP]
    cbz x19, 9f
    add x20, x19, x20               // end
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #'{'
    b.ne 9f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq 7f
1:  mov x0, x19
mov x1, x20
add x2, sp, #48
bl tb_parse_json_str
    cbz x0, 9f
    mov x19, x0
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #':'
    b.ne 9f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    mov x0, x19
    mov x1, x20
    add x2, sp, #64
    bl tb_parse_json_str
    cbz x0, 9f
    mov x19, x0
    mov x0, x21
    mov x1, #KV_SIZE
    bl tb_vec_push
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x0, #KV_KEY]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x0, #KV_VAL]
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 2f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    b 1b
2:  cmp w9, #'}'
    b.ne 9f
7:  add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Walk callback collecting all non-wisp issue IDs for full jsonl_row_hashes backfill.
tb_all_nonwisp_cb:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..967] = DB_VAL[39]
    mov x19, x1                     // VEC of STR ids
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
add x9, x9, #8
cmp x9, #(ISSUE_COLS * DV_SIZE)
b.lo 0b
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 33 * DV_SIZE + DV_INT)]     // ephemeral
    cbnz x9, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    bl tb_has_wisp_marker
    cbnz x0, 8f
    mov x0, x19
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

// tb_update_jsonl_row_hashes(x0 = TB_CTX *tc, x1 = const VEC *dirty_kvs) -> 0 or NOT_MINE.
// Updates metadata['jsonl_row_hashes'] in sorted BTreeMap order, or builds it from all non-wisp issues if absent.
tb_update_jsonl_row_hashes:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR existing_json
    // [sp, #96..127]  = VEC map_kvs (KV 32B)
    // [sp, #128..159] = VEC all_ids (STR 16B)
    // [sp, #160..175] = STR tmp_hash / byte scratch
    mov x19, x0                     // tc
    mov x20, x1                     // dirty_kvs

    // Check existing metadata['jsonl_row_hashes']
    mov x0, x19
    ADDR x1, tb_mk_row_hashes
    mov x2, #16
    add x3, sp, #80
    bl tb_meta_get
    tbnz x0, #63, 99f
    cbz x0, 10f
    // Absent: in exact incremental mode (bit 1 of tb_pending_unimported), start from {} instead of backfilling DB
    ADDR x9, SYM(tb_pending_unimported)
    ldr x9, [x9]
    tbz x9, #1, 20f
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    b 15f

10: // Parse existing map
    add x0, sp, #80
    add x1, sp, #96
    bl tb_parse_kv_map
    cbnz x0, 20f                    // unparseable -> rebuild full map

15: // Merge dirty_kvs into map_kvs
    ldp x21, x22, [x20, #V_P]       // dirty_kvs ptr, count
    mov x23, #0                     // di
1:  cmp x23, x22
    b.hs 40f
    add x24, x21, x23, lsl #5       // &dirty[di]
    ldp x25, x26, [sp, #96]         // map ptr, map count
    mov x9, #0                      // mi
2:  cmp x9, x26
    b.hs 3f
    add x0, x25, x9, lsl #5
    mov x1, x24
    str x9, [sp, #160]
    bl tb_str_eq_str
    ldr x9, [sp, #160]
    cbnz x0, 21f
    add x9, x9, #1
    b 2b
21: // Replace existing entry val (if val.p == 0, mark removed by setting val.p = 0)
    add x10, x25, x9, lsl #5
    ldp x11, x12, [x24, #KV_VAL]
    stp x11, x12, [x10, #KV_VAL]
    b 4f
3:  // Append new entry if val.p != 0
    ldr x9, [x24, #KV_VAL]
    cbz x9, 4f
    add x0, sp, #96
    mov x1, #KV_SIZE
    bl tb_vec_push
    ldp x9, x10, [x24, #KV_KEY]
    stp x9, x10, [x0, #KV_KEY]
    ldp x9, x10, [x24, #KV_VAL]
    stp x9, x10, [x0, #KV_VAL]
4:  add x23, x23, #1
    b 1b

20: // Build full map from all non-wisp issues in DB
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    mov x0, x19
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ADDR x2, tb_all_nonwisp_cb
    add x3, sp, #128
    bl SYM(tree_walk)
    cbnz x0, 99f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // scratch ISSUE
    ldp x21, x22, [sp, #128]        // ids ptr, count
    mov x23, #0
210:
    cmp x23, x22
    b.hs 40f
    mov x0, x19
    add x1, x21, x23, lsl #4
    mov x2, x24
    mov x3, #0
    bl tb_hydrate_issue
    cbnz x0, 99f
    mov x0, x19
    mov x1, x24
    add x2, sp, #160
    bl tb_hash_issue_line
    cbnz x0, 99f
    add x0, sp, #96
    mov x1, #KV_SIZE
    bl tb_vec_push
    add x9, x21, x23, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0, #KV_KEY]
    ldp x10, x11, [sp, #160]
    stp x10, x11, [x0, #KV_VAL]
    add x23, x23, #1
    b 210b

40: // Sort map_kvs by key and serialize JSON {"k":"v",...}
    ldp x21, x22, [sp, #96]
    mov x0, x21
    mov x1, x22
    bl tb_sort_kvs
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    mov w9, #'{'
    strb w9, [sp, #160]
    add x0, sp, #160
    mov x1, #1
    bl SYM(out_bytes)
    mov x23, #0                     // i
    mov x24, #0                     // emitted count
41: cmp x23, x22
    b.hs 45f
    add x9, x21, x23, lsl #5
    ldr x10, [x9, #KV_VAL]
    cbz x10, 42f                    // deleted entry
    cbz x24, 411f
    mov w9, #','
    strb w9, [sp, #160]
    add x0, sp, #160
    mov x1, #1
    bl SYM(out_bytes)
411:
    add x9, x21, x23, lsl #5
    ldp x0, x1, [x9, #KV_KEY]
    bl SYM(out_quoted)
    mov w9, #':'
    strb w9, [sp, #160]
    add x0, sp, #160
    mov x1, #1
    bl SYM(out_bytes)
    add x9, x21, x23, lsl #5
    ldp x0, x1, [x9, #KV_VAL]
    bl SYM(out_quoted)
    add x24, x24, #1
42: add x23, x23, #1
    b 41b
45: mov w9, #'}'
    strb w9, [sp, #160]
    add x0, sp, #160
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x25, #CTX_OUT_LEN]
    sub x22, x9, x26                // json_len
    str x26, [x25, #CTX_OUT_LEN]    // restore
    mov x0, x22
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x25, #CTX_OUT_PTR]
    add x1, x1, x26
    mov x2, x22
    bl tb_memcpy

    mov x0, x19
    ADDR x1, tb_mk_row_hashes
    mov x2, #16
    mov x3, x21
    mov x4, x22
    bl tb_meta_upsert
    cbnz x0, 99f
    mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// ============================================================================
// Section 6: Public Entry Points (change_comment, change_issue, change_done)
// ============================================================================

// int64_t change_comment(CHANGE *change, const ISSUE *issue, const COMMENT *comment, uint64_t *id)
// Inserts a new comment row (+ 2 indexes + sqlite_sequence), updates issues.updated_at (+ idx_issues_updated_at),
// inserts a 'commented' event (+ 4 indexes + sqlite_sequence), and marks the issue dirty in dirty_issues.
// Returns 0 on success or NOT_MINE (-1) without touching the pager if pre-checks fail.
FN(change_comment)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87]   = TB_CTX *tc
    // [sp, #88..95]   = issue_rowid
    // [sp, #96..103]  = match_count
    // [sp, #104..111] = new_cmt_id
    // [sp, #112..127] = STR iss_id
    // [sp, #128..151] = DB_ROW iss_row (24B)
    // [sp, #152..159] = old_ncols
    // [sp, #160..175] = STR rec
    // [sp, #176..191] = STR ev_type
    // [sp, #192..239] = STR extras[3] (old, new, comment) (48B)
    mov x19, x0                     // change
    mov x20, x1                     // issue
    mov x21, x2                     // comment
    mov x22, x3                     // id out

    cbz x19, 99f
    cbz x20, 99f
    cbz x21, 99f
    cbz x22, 99f

    // Validate comment->author and comment->text (non-empty UTF-8)
    ldp x0, x1, [x21, #C_AUTHOR]
    cbz x0, 99f
    cbz x1, 99f
    bl SYM(k_utf8)
    cbz x0, 99f
    ldp x0, x1, [x21, #C_TEXT]
    cbz x0, 99f
    cbz x1, 99f
    bl SYM(k_utf8)
    cbz x0, 99f

    // Init context & resolve schema roots
    mov x0, x19
    add x1, sp, #80
    bl tb_init_ctx
    cbnz x0, 99f
    ldr x23, [sp, #80]              // tc

    // Resolve issue->id
    mov x0, x20
    mov x1, #I_ID
    add x2, sp, #112
    bl tb_issue_str
    cbnz x0, 99f
    ldr x9, [sp, #120]              // iss_id.n
    cbz x9, 99f

    // Locate issue rowid via TR_I_ID (must exist uniquely); fall back to scanning TR_ISSUES if TR_I_ID is damaged
    mov x0, x23
    ldr w1, [x23, #(TC_ROOTS + TR_I_ID)]
    add x2, sp, #112
    add x3, sp, #88
    add x4, sp, #96
    bl tb_find_one_text
    cbz x0, 24f
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #128]
    stp xzr, xzr, [sp, #144]
    add x0, x23, #TC_VIEW
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    ADDR x2, tb_scan_issue_id_cb
    add x3, sp, #128
    bl SYM(tree_walk)
    cbnz x0, 99f
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #88]
24: ldr x9, [sp, #96]
    cmp x9, #1
    b.ne 99f
    ldr x24, [sp, #88]              // issue_rowid

    // Seek and decode existing issues row (pre-check mutable before any write)
    // If tree_seek returns 1 (NotFound on out-of-order leaf), br's ensure_issue_mutable sees None (not tombstone)
    // and UPDATE issues SET updated_at=? updates 0 rows; return 1 to tell ca_apply to preserve updated_at. The same where the index of the ids is hurt.
    bl SYM(hurt_ids)
    cbnz x0, 25f
    add x0, x23, #TC_VIEW
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x24
    add x3, sp, #128
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 25f
    cbnz x0, 99f
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x25, x0                     // old_vals[39]
    add x0, sp, #128
    mov x1, x25
    mov x2, #ISSUE_COLS
    add x3, sp, #152
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x26, [sp, #152]             // old_ncols
    cmp x26, #16                    // must include updated_at (col 15)
    b.lo 99f
    // Reject tombstone or ephemeral issue
    ldr x9, [x25, #(7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    add x0, x25, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl tb_str_eq
    cbnz x0, 99f
    b 26f
25: mov x25, #0                     // signal: issues row unaddressable -> skip Step 2, return 1
26:
    // ---- All pre-checks passed; apply DB mutations ----

    // 1. Insert comment row (with SQLite CURRENT_TIMESTAMP "YYYY-MM-DD HH:MM:SS")
    mov x0, x23
    add x1, sp, #112                // iss_id
    add x2, x21, #C_AUTHOR
    add x3, x21, #C_TEXT
    add x4, x23, #TC_NOW_SPACE
    add x5, sp, #104                // &new_cmt_id
    bl tb_comment_put
    cmn x0, #2
    b.eq 98f
    cbnz x0, 99f

    // 2. Update issues.updated_at and idx_issues_updated_at (skipped if issues row was NotFound in tree_seek)
    cbz x25, 29f
    ldr x0, [x23, #TC_PAGER]
    add x1, x23, #TC_ROOTS
    mov x2, x25
    mov x3, x24
    bl tb_hurt_issue
    cbnz x0, 99f
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x25, #(15 * DV_SIZE)    // old updated_at
    mov x3, x24
    mov x4, #0
    bl tb_idx1
    cbnz x0, 99f
    add x0, x25, #(15 * DV_SIZE)
    ldp x1, x2, [x23, #TC_NOW_RFC]
    bl tb_set_text
    mov x0, x25
    mov x1, x26
    add x2, sp, #160
    bl SYM(record_make)
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x24
    add x3, sp, #160
    bl SYM(table_put)
    cbnz x0, 99f
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x25, #(15 * DV_SIZE)
    mov x3, x24
    mov x4, #1
    bl tb_idx1
    cbnz x0, 99f
29:

    // 3. Insert 'commented' event (actor = comment->author, matching add_comment in sqlite.rs), unless change_issue has done it
    ldr x9, [x19, #CH_WISH]
    cbz x9, 3f
    ldr x9, [x9, #WH_COMMENT]
    cbnz x9, 4f
3:
    ADDR x9, tb_ev_commented
    mov x10, #9
    stp x9, x10, [sp, #176]
    stp xzr, xzr, [sp, #192]        // old = NULL
    stp xzr, xzr, [sp, #208]        // new = NULL
    ldp x9, x10, [x21, #C_TEXT]
    stp x9, x10, [sp, #224]         // comment = text
    mov x0, x23
    add x1, sp, #112                // iss_id
    add x2, sp, #176                // "commented"
    add x3, x21, #C_AUTHOR          // actor = comment->author
    add x4, sp, #192                // extras
    bl tb_event_put
    cbnz x0, 99f

4:  // 4. Mark dirty_issues
    mov x0, x23
    add x1, sp, #112
    bl tb_dirty_mark
    cbnz x0, 99f

    ldr x9, [sp, #104]
    str x9, [x22]
    cmp x25, #0
    cset x0, eq                     // 0 normal, 1 if issues row was unaddressable (preserve updated_at)
    b 100f
98: mov x0, #-2                     // SQLITE_FULL (comments AUTOINCREMENT at INT64_MAX)
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(change_comment)

// Helper for change_issue: validate labels array (non-empty valid UTF-8).
// tb_validate_labels(x0 = const STR *labels, w1 = nlabels) -> 0 or NOT_MINE.
tb_validate_labels:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w20, w1
1:  cbz w20, 8f
    ldp x0, x1, [x19]
    cbz x0, 9f
    cbz x1, 9f
    bl SYM(k_utf8)
    cbz x0, 9f
    add x19, x19, #16
    sub w20, w20, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Helper for change_issue: validate deps array (non-empty UTF-8, no self-dep, no duplicates, local targets exist, valid dates).
// Existing deps already present in `before` (on UPDATE) may carry legacy empty types or dangling targets and are kept as-is.
// tb_validate_deps(x0 = TB_CTX *tc, x1 = const STR *iss_id, x2 = const DEP *deps, w3 = ndeps, x4 = const ISSUE *before) -> 0 or NOT_MINE.
tb_validate_deps:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = { rowid, cnt }
    // [sp, #96..111] = DATE tmp
    // [sp, #112..119] = inner loop index spill
    mov x19, x0                     // tc
    mov x20, x1                     // iss_id
    mov x21, x2                     // deps
    mov w22, w3                     // ndeps
    mov x25, x4                     // before (0 on create)
    mov x23, #0                     // i
1:  cmp x23, x22
    b.hs 8f
    add x24, x21, x23, lsl #7       // &deps[i]
    // Validate target non-empty UTF-8
    ldp x0, x1, [x24, #D_TARGET]
    cbz x0, 9f
    cbz x1, 9f
    bl SYM(k_utf8)
    cbz x0, 9f
    // Check if (D_TARGET, D_TYPE) already exists in before->deps (unchanged legacy DB dep)
    mov x26, #0
    cbz x25, 105f
    ldr w9, [x25, #I_NDEPS]
    mov x10, #0
101: cmp x10, x9
    b.hs 105f
    str x10, [sp, #112]
    ldr x11, [x25, #I_DEPS]
    add x0, x11, x10, lsl #7
    add x0, x0, #D_TARGET
    add x1, x24, #D_TARGET
    bl tb_str_eq_str
    ldr x10, [sp, #112]
    cbz x0, 102f
    ldr x11, [x25, #I_DEPS]
    add x0, x11, x10, lsl #7
    add x0, x0, #D_TYPE
    add x1, x24, #D_TYPE
    bl tb_str_eq_str
    ldr x10, [sp, #112]
    cbz x0, 102f
    mov x26, #1
    b 105f
102: ldr w9, [x25, #I_NDEPS]
    add x10, x10, #1
    b 101b
105:
    // Validate D_TYPE: UTF-8 (must be non-empty for newly added deps)
    ldp x0, x1, [x24, #D_TYPE]
    cbnz x1, 106f
    cbz x26, 9f
    b 107f
106: cbz x0, 9f
    bl SYM(k_utf8)
    cbz x0, 9f
107:
    // Check no duplicate (target, type) in deps[0..i-1]
    mov x9, #0
2:  cmp x9, x23
    b.hs 22f
    str x9, [sp, #112]
    add x0, x21, x9, lsl #7
    add x0, x0, #D_TARGET
    add x1, x24, #D_TARGET
    bl tb_str_eq_str
    ldr x9, [sp, #112]
    cbz x0, 21f
    add x0, x21, x9, lsl #7
    add x0, x0, #D_TYPE
    add x1, x24, #D_TYPE
    str x9, [sp, #112]
    bl tb_str_eq_str
    ldr x9, [sp, #112]
    cbnz x0, 9f                     // duplicate dep!
21: add x9, x9, #1
    b 2b
22: // Existing unchanged dep from DB does not get re-inserted or re-checked for dangling target
    cbnz x26, 4f
    // Optional created_by, metadata, thread_id UTF-8
    ldp x0, x1, [x24, #D_CREATED_BY]
    cbz x0, 11f
    cbz x1, 11f
    bl SYM(k_utf8)
    cbz x0, 9f
11: ldp x0, x1, [x24, #D_METADATA]
cbz x0, 12f
cbz x1, 12f
bl SYM(k_utf8)
cbz x0, 9f
12: ldp x0, x1, [x24, #D_THREAD]
cbz x0, 13f
cbz x1, 13f
bl SYM(k_utf8)
cbz x0, 9f
13: // Optional created_at must parse if present
    ldp x0, x1, [x24, #D_CREATED_AT]
    cbz x0, 14f
    cbz x1, 14f
    add x2, sp, #96
    bl tb_parse_date_any
    cbnz x0, 9f
14: // No self-dependency
    add x0, x24, #D_TARGET
    mov x1, x20
    bl tb_str_eq_str
    cbnz x0, 9f
3:  // Unless external:, verify target exists in issues
    ldp x0, x1, [x24, #D_TARGET]
    bl SYM(id_like_external)
    cbnz x0, 4f
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    add x2, x24, #D_TARGET
    add x3, sp, #80
    add x4, sp, #88
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #88]
    cbz x9, 9f                      // dependency target does not exist!
4:  add x23, x23, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// Work struct for change_issue (allocated in arena to keep stack frame small)
#define CI_TC        0      // TB_CTX *
#define CI_BEFORE    8      // const ISSUE *
#define CI_AFTER     16     // const ISSUE *
#define CI_NEW_VALS  24     // DB_VAL * (39)
#define CI_OLD_VALS  32     // DB_VAL * (39)
#define CI_ROWID     40     // int64_t
#define CI_NEED_BC   48     // uint64_t (0 or 1)
#define CI_ISS_ID    56     // STR
#define CI_ACTOR     72     // STR
#define CI_REC       88     // STR
#define CI_ROWIDS    104    // VEC (32B)
#define CI_DB_ITEMS  136    // VEC (32B)
#define CI_EV_TYPE   168    // STR
#define CI_EV_EXT    184    // STR[3] (48B: old, new, comment)
#define CI_TMP1      232    // STR
#define CI_TMP2      248    // STR
#define CI_TMP3      264    // STR
#define CI_DB_ROW    280    // DB_ROW (24B)
#define CI_PRIO_BUF  304    // 16B
#define CI_SIZE      320

// Existing DB label entry (64B: rowid + DB_VAL[2])
#define DBL_ROWID 0
#define DBL_VALS  8
#define DBL_SIZE  64

// Existing DB dep entry (176B: rowid + DB_VAL[7])
#define DBD_ROWID 0
#define DBD_VALS  8
#define DBD_SIZE  176

// tb_remove_all_deps(x0 = TB_CTX *tc, x1 = const STR *iss_id, x2 = const STR *actor, x3 = uint64_t *out_removed) -> 0 or NOT_MINE.
// Drops all outgoing and incoming dependencies of iss_id (updating affected dependents' updated_at + dirty_issues)
// and emits one 'dependency_removed' event "Removed <total> dependency links" when total > 0 (matching remove_all_dependencies).
tb_remove_all_deps:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = VEC rowids (32B)
    // [sp, #128..159] = VEC db_deps (DBD_SIZE 176B)
    // [sp, #160..191] = VEC affected_ids (STR 16B)
    // [sp, #192..215] = DB_ROW (24B)
    // [sp, #216..231] = STR ev_type / rec
    // [sp, #232..263] = { rowid, cnt } / misc
    // [sp, #264..271] = uint64_t *out_removed
    mov x19, x0                     // tc
    mov x20, x1                     // iss_id
    mov x21, x2                     // actor
    str x3, [sp, #264]              // out_removed
    mov x22, #0                     // total_removed
    stp xzr, xzr, [sp, #160]
    str xzr, [sp, #176]             // affected_ids VEC

    // 1. Collect & drop all outgoing dependencies (issue_id == iss_id)
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_D_ISSUE)]
    mov x2, x20
    add x3, sp, #96
    bl tb_find_all_text
    cbnz x0, 99f
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    ldp x23, x24, [sp, #96]
    mov x25, #0
1:  cmp x25, x24
    b.hs 2f
    ldr x2, [x23, x25, lsl #3]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    add x3, sp, #192
    bl SYM(tree_seek)
    cbnz x0, 99f
    add x0, sp, #128
    mov x1, #DBD_SIZE
    bl tb_vec_push
    mov x26, x0
    ldr x9, [x23, x25, lsl #3]
    str x9, [x26, #DBD_ROWID]
    add x0, sp, #192
    add x1, x26, #DBD_VALS
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 99f
    add x0, x26, #DBD_VALS
    mov x1, #7
    bl tb_dup_vals
    add x25, x25, #1
    b 1b
2:  ldp x23, x24, [sp, #128]
    mov x25, #0
21: cmp x25, x24
    b.hs 3f
    mov x9, #DBD_SIZE
    madd x26, x25, x9, x23
    mov x0, x19
    ldr x1, [x26, #DBD_ROWID]
    add x2, x26, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, 99f
    add x22, x22, #1
    add x25, x25, #1
    b 21b

3:  // 2. Collect & drop all incoming dependencies (depends_on_id == iss_id)
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_D_TARGET)]
    mov x2, x20
    add x3, sp, #96
    bl tb_find_all_text
    cbnz x0, 99f
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    ldp x23, x24, [sp, #96]
    mov x25, #0
31: cmp x25, x24
    b.hs 4f
    ldr x2, [x23, x25, lsl #3]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    add x3, sp, #192
    bl SYM(tree_seek)
    cbnz x0, 99f
    add x0, sp, #128
    mov x1, #DBD_SIZE
    bl tb_vec_push
    mov x26, x0
    ldr x9, [x23, x25, lsl #3]
    str x9, [x26, #DBD_ROWID]
    add x0, sp, #192
    add x1, x26, #DBD_VALS
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 99f
    add x0, x26, #DBD_VALS
    mov x1, #7
    bl tb_dup_vals
    // Record affected owner issue_id (col 0)
    add x0, sp, #160
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [x26, #(DBD_VALS + 0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
    add x25, x25, #1
    b 31b
4:  ldp x23, x24, [sp, #128]
    mov x25, #0
41: cmp x25, x24
    b.hs 5f
    mov x9, #DBD_SIZE
    madd x26, x25, x9, x23
    mov x0, x19
    ldr x1, [x26, #DBD_ROWID]
    add x2, x26, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, 99f
    add x22, x22, #1
    add x25, x25, #1
    b 41b

5:  // 3. For each distinct affected dependent issue: update updated_at and mark dirty
    ldp x23, x24, [sp, #160]
    cbz x24, 6f
    mov x0, x23
    mov x1, x24
    bl tb_sort_strs
    mov x0, x23
    mov x1, x24
    bl tb_dedup_strs
    mov x24, x0
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x27, x0                     // scratch vals[39]
    mov x25, #0
51: cmp x25, x24
    b.hs 6f
    add x26, x23, x25, lsl #4       // &affected_id
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x26
    add x3, sp, #232
    add x4, sp, #240
    bl tb_find_one_text
    cbnz x0, 99f
    ldr x9, [sp, #240]
    cmp x9, #1
    b.ne 52f
    ldr x28, [sp, #232]             // affected rowid
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x28
    add x3, sp, #192
    bl SYM(tree_seek)
    cbnz x0, 99f
    add x0, sp, #192
    mov x1, x27
    mov x2, #ISSUE_COLS
    add x3, sp, #248
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x27
    mov x3, x28
    bl tb_hurt_issue
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x27, #(15 * DV_SIZE)
    mov x3, x28
    mov x4, #0
    bl tb_idx1
    cbnz x0, 99f
    add x0, x27, #(15 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    mov x0, x27
    ldr x1, [sp, #248]
    add x2, sp, #216
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x28
    add x3, sp, #216
    bl SYM(table_put)
    cbnz x0, 99f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x27, #(15 * DV_SIZE)
    mov x3, x28
    mov x4, #1
    bl tb_idx1
    cbnz x0, 99f
    mov x0, x19
    mov x1, x26
    bl tb_dirty_mark
    cbnz x0, 99f
52: add x25, x25, #1
    b 51b

6:  // 4. If total_removed > 0, emit 'dependency_removed' event "Removed <N> dependency links"
    cbz x22, 8f
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    ADDR x0, tb_c_rem_prefix
    mov x1, #8
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, tb_c_rem_suffix
    mov x1, #17
    bl SYM(out_bytes)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x25, x9, x24                // msg len
    str x24, [x23, #CTX_OUT_LEN]
    mov x0, x25
    bl SYM(arena_alloc)
    mov x26, x0                     // msg ptr
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x25
    bl tb_memcpy

    // Allocate 48B extras in arena
    mov x0, #48
    bl SYM(arena_alloc)
    mov x27, x0
    stp x26, x25, [x27, #32]        // comment = msg
    ADDR x9, tb_ev_dep_rem
    mov x10, #18
    stp x9, x10, [sp, #216]
    mov x0, x19
    mov x1, x20
    add x2, sp, #216
    mov x3, x21
    mov x4, x27
    bl tb_event_put
    cbnz x0, 99f

8:  ldr x9, [sp, #264]
    cbz x9, 85f
    str x22, [x9]
85: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// int64_t change_issue(CHANGE *change, const ISSUE *before, const ISSUE *after)
// Creates (before == 0) or updates (before != 0) an issue row, all 17 issues indexes, labels (+3 indexes),
// dependencies (+7 indexes), comments on create (+2 indexes), events (+4 indexes + sqlite_sequence),
// capacity_occupancy (+4 indexes), close_metadata cleanup on reopen/delete (+3 indexes),
// child_counters on hierarchical create (+1 index), dirty_issues (+2 indexes), and blocked_cache_state.
// Returns 0 on success or NOT_MINE (-1) with pager untouched if pre-checks fail.
FN(change_issue)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // change
    mov x20, x1                     // before
    mov x21, x2                     // after
    cbz x19, .ci_fail
    cbz x21, .ci_fail

    // Allocate CI work struct in arena
    mov x0, #CI_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // ci
    str x20, [x22, #CI_BEFORE]
    str x21, [x22, #CI_AFTER]
    ldp x9, x10, [x19, #CH_ACTOR]
    stp x9, x10, [x22, #CI_ACTOR]

    // Init TB_CTX & resolve schema roots
    mov x0, x19
    add x1, x22, #CI_TC
    bl tb_init_ctx
    cbnz x0, .ci_fail
    ldr x23, [x22, #CI_TC]          // tc

    // Build all 39 DB_VAL columns for `after` (+ validate UTF-8, CHECK constraints, compute content_hash)
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [x22, #CI_NEW_VALS]
    mov x24, x0                     // new_vals
    mov x0, x23
    mov x1, x21
    mov x2, x24
    bl tb_issue_build_vals
    cbnz x0, .ci_fail
    ldp x9, x10, [x24, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #CI_ISS_ID]

    // Validate labels and deps arrays before touching pager
    ldr x0, [x21, #I_LABELS]
    ldr w1, [x21, #I_NLABELS]
    bl tb_validate_labels
    cbnz x0, .ci_fail
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    ldr x2, [x21, #I_DEPS]
    ldr w3, [x21, #I_NDEPS]
    mov x4, x20
    bl tb_validate_deps
    cbnz x0, .ci_fail

    // ---- Branch on CREATE (before == 0) vs UPDATE (before != 0) ----
    cbnz x20, .ci_update_pre

    // ==== CREATE pre-checks ====
    // 1. id must NOT already exist
    mov x0, x23
    ldr w1, [x23, #(TC_ROOTS + TR_I_ID)]
    add x2, x22, #CI_ISS_ID
    add x3, x22, #CI_ROWID
    add x4, x22, #CI_TMP1
    bl tb_find_one_text
    cbnz x0, .ci_fail
    ldr x9, [x22, #CI_TMP1]
    cbnz x9, .ci_fail               // ID collision!
    // 2. external_ref (if non-NULL) must NOT already exist
    ldr x9, [x24, #(21 * DV_SIZE + DV_TYPE)]
    cbz x9, 1f
    mov x0, x23
    ldr w1, [x23, #(TC_ROOTS + TR_I_EXTREF)]
    add x2, x24, #(21 * DV_SIZE + DV_PTR)
    add x3, x22, #CI_ROWID
    add x4, x22, #CI_TMP1
    bl tb_find_one_text
    cbnz x0, .ci_fail
    ldr x9, [x22, #CI_TMP1]
    cbnz x9, .ci_fail               // external_ref collision!
1:  // 3. Validate any initial comments on create
    ldr x25, [x21, #I_COMMENTS]
    ldr w26, [x21, #I_NCOMMENTS]
    mov x27, #0
11: cmp x27, x26
    b.hs 2f
    mov x9, #COMMENT_SIZE
    madd x28, x27, x9, x25
    ldp x0, x1, [x28, #C_AUTHOR]
    cbz x0, .ci_fail
    cbz x1, .ci_fail
    bl SYM(k_utf8)
    cbz x0, .ci_fail
    ldp x0, x1, [x28, #C_TEXT]
    cbz x0, .ci_fail
    cbz x1, .ci_fail
    bl SYM(k_utf8)
    cbz x0, .ci_fail
    ldp x0, x1, [x28, #C_CREATED_AT]
    cbz x0, 12f
    cbz x1, 12f
    add x2, x22, #CI_TMP1
    bl tb_date_to_rfc_plus
    cbnz x0, .ci_fail
12: add x27, x27, #1
    b 11b

2:  // ==== CREATE mutations ====
    // 1. Insert `issues` row + 17 indexes
    mov x0, x23
    add x1, x24, #DV_PTR
    bl tb_id_is_new
    cbnz x0, .ci_fail
    mov x0, x24
    mov x1, #ISSUE_COLS
    add x2, x22, #CI_REC
    bl SYM(record_make)
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    add x2, x22, #CI_ROWID
    bl SYM(table_last)
    cbnz x0, .ci_fail
    ldr x25, [x22, #CI_ROWID]
    add x25, x25, #1
    str x25, [x22, #CI_ROWID]
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x25
    add x3, x22, #CI_REC
    bl SYM(table_put)
    cbnz x0, .ci_fail
    ldr x0, [x23, #TC_PAGER]
    add x1, x23, #TC_ROOTS
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tb_issue_indexes
    cbnz x0, .ci_fail

    // 2. capacity_occupancy
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_ACTOR
    bl tb_cap_occ_upsert
    cbnz x0, .ci_fail

    // 3. child_counters (if hierarchical ID)
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    bl tb_child_counter_update
    cbnz x0, .ci_fail

    // 4. Insert deduplicated labels + label_added events
    ldr x25, [x21, #I_LABELS]
    ldr w26, [x21, #I_NLABELS]
    mov x27, #0
3:  cmp x27, x26
    b.hs 4f
    add x28, x25, x27, lsl #4       // &labels[i]
    // Skip duplicate in labels[0..i-1]
    mov x9, #0
31: cmp x9, x27
    b.hs 32f
    str x9, [x22, #CI_TMP3]
    add x0, x25, x9, lsl #4
    mov x1, x28
    bl tb_str_eq_str
    ldr x9, [x22, #CI_TMP3]
    cbnz x0, 33f
    add x9, x9, #1
    b 31b
32: mov x0, x23
add x1, x22, #CI_ISS_ID
mov x2, x28
bl tb_label_put
cbnz x0, .ci_fail
    // Event: label_added, comment = "Added label <l>"
    ADDR x0, tb_c_lbl_add
    mov x1, #12
    ldp x2, x3, [x28]
    add x4, x22, #(CI_EV_EXT + 32)
    bl tb_concat2
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_lbl_add
    mov x10, #11
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
33: add x27, x27, #1
    b 3b

4:  // 5. Insert dependencies + dependency_added events
    ldr x25, [x21, #I_DEPS]
    ldr w26, [x21, #I_NDEPS]
    mov x27, #0
41: cmp x27, x26
    b.hs 5f
    add x28, x25, x27, lsl #7       // &deps[i]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    mov x2, x28
    bl tb_dep_put
    cbnz x0, .ci_fail
    ADDR x0, tb_c_dep_add
    mov x1, #20
    ldp x2, x3, [x28, #D_TARGET]
    add x4, x28, #D_TYPE
    add x5, x22, #(CI_EV_EXT + 32)
    bl tb_concat_dep_msg
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_dep_add
    mov x10, #16
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]
    add x0, x22, #CI_ISS_ID
    mov x1, #0
    bl tb_seed
    add x0, x28, #D_TARGET
    mov x1, #0
    bl tb_seed
    add x27, x27, #1
    b 41b

5:  // 6. Insert initial comments (if any) + commented events
    ldr x25, [x21, #I_COMMENTS]
    ldr w26, [x21, #I_NCOMMENTS]
    mov x27, #0
51: cmp x27, x26
    b.hs 6f
    mov x9, #COMMENT_SIZE
    madd x28, x27, x9, x25
    ldp x0, x1, [x28, #C_CREATED_AT]
    cbz x0, 52f
    cbz x1, 52f
    add x2, x22, #CI_TMP1
    bl tb_date_to_rfc_plus
    cbnz x0, .ci_fail
    b 53f
52: ldp x9, x10, [x23, #TC_NOW_RFC]
    stp x9, x10, [x22, #CI_TMP1]
53: mov x0, x23
add x1, x22, #CI_ISS_ID
add x2, x28, #C_AUTHOR
add x3, x28, #C_TEXT
add x4, x22, #CI_TMP1
mov x5, #0
    bl tb_comment_put
    cbnz x0, .ci_fail
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ldp x9, x10, [x28, #C_TEXT]
    stp x9, x10, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_commented
    mov x10, #9
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    add x27, x27, #1
    b 51b

6:  // 7. Insert `created` event: comment = "Created issue: <title>"
    ADDR x0, tb_c_created
    mov x1, #15
    ldp x2, x3, [x24, #(2 * DV_SIZE + DV_PTR)]
    add x4, x22, #(CI_EV_EXT + 32)
    bl tb_concat2
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_created
    mov x10, #7
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail

    b .ci_finish                    // links that waited for this id already change nothing: `br` doesn't look for them

    // ==== UPDATE pre-checks (before != 0) ====
.ci_update_pre:
    // 1. before->id must equal after->id
    mov x0, x20
    mov x1, #I_ID
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, .ci_fail
    add x0, x22, #CI_TMP1
    add x1, x22, #CI_ISS_ID
    bl tb_str_eq_str
    cbz x0, .ci_fail
    // 2. Locate existing rowid uniquely
    mov x0, x23
    ldr w1, [x23, #(TC_ROOTS + TR_I_ID)]
    add x2, x22, #CI_ISS_ID
    add x3, x22, #CI_ROWID
    add x4, x22, #CI_TMP1
    bl tb_find_one_text
    cbnz x0, .ci_fail
    ldr x9, [x22, #CI_TMP1]
    cmp x9, #1
    b.ne .ci_fail
    // 3. Check external_ref uniqueness against other rows
    ldr x9, [x24, #(21 * DV_SIZE + DV_TYPE)]
    cbz x9, 10f
    mov x0, x23
    ldr w1, [x23, #(TC_ROOTS + TR_I_EXTREF)]
    add x2, x24, #(21 * DV_SIZE + DV_PTR)
    add x3, x22, #CI_ROWIDS
    bl tb_find_all_text
    cbnz x0, .ci_fail
    ldp x9, x10, [x22, #CI_ROWIDS]
    ldr x11, [x22, #CI_ROWID]
101:
    cbz x10, 10f
    ldr x12, [x9], #8
    cmp x12, x11
    b.ne .ci_fail                   // collision with another issue!
    sub x10, x10, #1
    b 101b

10: // 4. Seek & decode existing DB row into old_vals[39]
    add x0, x23, #TC_VIEW
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [x22, #CI_ROWID]
    add x3, x22, #CI_DB_ROW
    bl SYM(tree_seek)
    cbnz x0, .ci_fail
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [x22, #CI_OLD_VALS]
    mov x25, x0                     // old_vals
    add x0, x22, #CI_DB_ROW
    mov x1, x25
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .ci_fail
    // Arena-copy TEXT/BLOB pointers in old_vals so page mutations cannot alias them
    mov x0, x25
    mov x1, #ISSUE_COLS
    bl tb_dup_vals

15: // ==== UPDATE mutations ====
    // The comment that comes with this change has its place in sqlite_sequence before the change's own events have theirs
    ldr x9, [x19, #CH_WISH]
    cbz x9, 159f
    ldr x9, [x9, #WH_COMMENT]
    cbz x9, 159f
    mov x0, x23
    ADDR x1, tb_s_comments
    mov x2, #8
    mov x3, #0
    bl tb_seq_raise
    cbnz x0, .ci_fail
159:
    // When clearing deleted_at (old!=NULL -> new==NULL): after->I_DELETED_BY.p==0 (close) stores NULL; p!=0,n==0 (reopen) stores ''.
    ldr x9, [x25, #(24 * DV_SIZE + DV_TYPE)]
    cbz x9, 151f
    ldr x9, [x24, #(24 * DV_SIZE + DV_TYPE)]
    cbnz x9, 151f
    ldr x9, [x21, #I_DELETED_BY]
    cbnz x9, 150f
    add x0, x24, #(25 * DV_SIZE)
    bl tb_set_null
150:
    ldr x9, [x21, #I_DELETE_REASON]
    cbnz x9, 151f
    add x0, x24, #(26 * DV_SIZE)
    bl tb_set_null
151:
    // Preserve columns that SQL UPDATE issues SET ... never modifies (13,14,22,28,29,30,31,32)
    // plus source_repo (23) and source_repo_path (36) ONLY when unchanged between before and after,
    // and untouched date strings (16,19,20,24) verbatim from old_vals so SQL-modified rows match br exactly.
    mov x0, x25
    mov x1, x24
    ADDR x9, SYM(tb_only_touches)
    ldr x9, [x9]
    cbz x9, 152f
    mov x2, #1
    bl tb_copy_col
152:
    mov x2, #13
    bl tb_copy_col
    mov x2, #14
    bl tb_copy_col
    mov x2, #22
    bl tb_copy_col
    mov x2, #28
    bl tb_copy_col
    mov x2, #29
    bl tb_copy_col
    mov x2, #30
    bl tb_copy_col
    mov x2, #31
    bl tb_copy_col
    mov x2, #32
    bl tb_copy_col
    // Col 23 (source_repo): preserve old_vals[23] only if before == after
    mov x0, x20
    mov x1, #I_SOURCE_REPO
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, 153f
    mov x0, x21
    mov x1, #I_SOURCE_REPO
    add x2, x22, #CI_TMP2
    bl tb_issue_str
    cbnz x0, 153f
    add x0, x22, #CI_TMP1
    add x1, x22, #CI_TMP2
    bl tb_str_eq_str
    cbz x0, 153f
    mov x0, x25
    mov x1, x24
    mov x2, #23
    bl tb_copy_col
153:
    // Col 36 (source_repo_path): preserve old_vals[36] only if before == after
    mov x0, x20
    mov x1, #I_SOURCE_REPO_PATH
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, 154f
    mov x0, x21
    mov x1, #I_SOURCE_REPO_PATH
    add x2, x22, #CI_TMP2
    bl tb_issue_str
    cbnz x0, 154f
    add x0, x22, #CI_TMP1
    add x1, x22, #CI_TMP2
    bl tb_str_eq_str
    cbz x0, 154f
    mov x0, x25
    mov x1, x24
    mov x2, #36
    bl tb_copy_col
154:
    // owner, agent_context: as they were, unless the line says what they are
    mov w1, #WHB_OWNER
    bl tb_names_date
    cbnz x0, 1531f
    mov x2, #11
    bl tb_keep_null
1531:
    mov w1, #WHB_CONTEXT
    bl tb_names_date
    cbnz x0, 1532f
    mov x2, #37
    bl tb_keep_null
1532:                               // original_type: `delete` puts a word there
    mov x2, #27
    bl tb_keep_null
    // close_reason, closed_by_session: `reopen` empties them, and so does each other status than `closed`, if the line names it or if the issue was closed
    mov w1, #WHB_CLOSED
    bl tb_names_date
    cbnz x0, 1535f
    ldr x9, [x25, #(16 * DV_SIZE + DV_TYPE)]
    cbz x9, 1533f
    ldr x9, [x24, #(16 * DV_SIZE + DV_TYPE)]
    cbz x9, 1535f
1533:
    mov w1, #WHB_SAID
    bl tb_names_date
    cbz x0, 1534f
    add x0, x24, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_closed
    mov x2, #6
    bl tb_str_eq
    cbz x0, 1535f
1534:
    mov x2, #17
    bl tb_keep_null
    mov x2, #18
    bl tb_keep_null
1535:                               // deleted_by, delete_reason: `reopen` empties them, and whatever makes a tombstone says both
    mov w1, #WHB_DELETED
    bl tb_names_date
    cbnz x0, 1536f
    add x0, x24, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl tb_str_eq
    cbnz x0, 1536f
    mov x2, #25
    bl tb_keep_null
    mov x2, #26
    bl tb_keep_null
1536:
    mov w1, #WHB_CLOSED
    bl tb_names_date
    cbnz x0, 1541f
    add x0, x25, #(16 * DV_SIZE)
    add x1, x24, #(16 * DV_SIZE)
    bl tb_preserve_same_date
1541:
    mov w1, #WHB_DUE
    bl tb_names_date
    cbnz x0, 155f
    add x0, x25, #(19 * DV_SIZE)
    add x1, x24, #(19 * DV_SIZE)
    bl tb_preserve_same_date
155:
    mov w1, #WHB_DEFER
    bl tb_names_date
    cbnz x0, 156f
    add x0, x25, #(20 * DV_SIZE)
    add x1, x24, #(20 * DV_SIZE)
    bl tb_preserve_same_date
156:
    mov w1, #WHB_DELETED
    bl tb_names_date
    cbnz x0, 157f
    add x0, x25, #(24 * DV_SIZE)
    add x1, x24, #(24 * DV_SIZE)
    bl tb_preserve_same_date
157:

    // 1. Replace `issues` row & all 17 indexes (drop old indexes using old_vals, put row, put new indexes using new_vals)
    ldr x0, [x23, #TC_PAGER]
    add x1, x23, #TC_ROOTS
    mov x2, x25                     // old_vals
    ldr x3, [x22, #CI_ROWID]
    mov x4, #0
    bl tb_issue_indexes
    cbnz x0, .ci_fail

    mov x0, x24                     // new_vals
    mov x1, #ISSUE_COLS
    add x2, x22, #CI_REC
    bl SYM(record_make)
    ldr x0, [x23, #TC_PAGER]
    ldr w1, [x23, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [x22, #CI_ROWID]
    add x3, x22, #CI_REC
    bl SYM(table_put)
    cbnz x0, .ci_fail

    ldr x0, [x23, #TC_PAGER]
    add x1, x23, #TC_ROOTS
    mov x2, x24                     // new_vals
    ldr x3, [x22, #CI_ROWID]
    mov x4, #1
    bl tb_issue_indexes
    cbnz x0, .ci_fail

    // 2. Field change events in exact v0.7.6 order
    // 2a. Title changed
    mov x0, x20
    mov x1, #I_TITLE
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, .ci_fail
    ldr x9, [x19, #CH_WISH]
    cbz x9, 19f
    ldr x9, [x9, #WH_TITLE]
    cbz x9, 20f
    b 195f
19: add x0, x22, #CI_TMP1
    add x1, x24, #(2 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    cbnz x0, 20f
195:
    ldp x9, x10, [x22, #CI_TMP1]
    stp x9, x10, [x22, #CI_EV_EXT]
    ldp x9, x10, [x24, #(2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_c_title
    mov x10, #13
    stp x9, x10, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_updated
    mov x10, #7
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail

20: // 2b. Status changed
    mov x0, x20
    mov x1, #I_STATUS
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, .ci_fail
    add x0, x22, #CI_TMP1
    add x1, x24, #(7 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    cbz x0, 200f
    // Even if requested status equals current status, br still rebuilds blocked cache (sqlite.rs:7740)
    ldr x9, [x19, #CH_WISH]
    cbz x9, 30f
    ldr x9, [x9, #WH_STATUS]
    and x9, x9, #1
    cbz x9, 30f
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]
    bl tb_whole
    b 30f
200:
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]
    ADDR x9, SYM(tb_touched)
    ldr x9, [x9, #BS_CLOSES]
    cbz x9, 201f
    add x0, x22, #CI_ISS_ID
    mov x1, #1
    bl tb_seed
    b 202f
201:
    bl tb_whole
202:
    // Determine was_terminal, now_closed, now_tombstone
    ldp x0, x1, [x22, #CI_TMP1]
    bl tb_is_terminal
    mov x26, x0    // x26 = was_terminal
    add x0, x24, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl tb_str_eq
    cbz x0, 22f
    // Now tombstone: distinguish delete_issue (original_type non-empty) vs update --status tombstone
    ldr x9, [x24, #(27 * DV_SIZE + DV_LEN)]
    cbz x9, 21f
    // delete_issue path: first remove_all_dependencies (if after->ndeps == 0), then delete close_metadata,
    // upsert capacity_occupancy, emit 'deleted' with "Deleted issue: <reason>"
    ldr w9, [x21, #I_NDEPS]
    cbnz w9, 205f
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_ACTOR
    mov x3, #0
    bl tb_remove_all_deps
    cbnz x0, .ci_fail
205:
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    bl tb_close_meta_delete
    cbnz x0, .ci_fail
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_ACTOR
    bl tb_cap_occ_upsert
    cbnz x0, .ci_fail
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_TMP1
    add x3, x24, #(7 * DV_SIZE + DV_PTR)
    add x4, x22, #CI_ACTOR
    bl tb_end_leaving_exemptions
    cbnz x0, .ci_fail
    cbnz x26, 30f                   // was already terminal
    add x9, x24, #(26 * DV_SIZE + DV_PTR)
    ADDR x0, tb_c_deleted
    mov x1, #15
    ldp x2, x3, [x9]
    add x4, x22, #(CI_EV_EXT + 32)
    bl tb_concat2
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_deleted
    mov x10, #7
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    b 30f

21: // update --status tombstone: status_changed + deleted (reason or NULL) + capacity_occupancy
    ldp x9, x10, [x22, #CI_TMP1]
    stp x9, x10, [x22, #CI_EV_EXT]
    ldp x9, x10, [x24, #(7 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #(CI_EV_EXT + 16)]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_status
    mov x10, #14
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    mov x0, x23
    mov x1, x22
    bl tb_tell_comment
    cbnz x0, .ci_fail
    cbnz x26, 25f
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    add x11, x24, #(26 * DV_SIZE + DV_PTR)
    ldp x9, x10, [x11]
    cbnz x10, 211f
    mov x9, #0
211:
    stp x9, x10, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_deleted
    mov x10, #7
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    b 25f

22: // Non-tombstone status change: emit status_changed
    ldp x9, x10, [x22, #CI_TMP1]
    stp x9, x10, [x22, #CI_EV_EXT]
    ldp x9, x10, [x24, #(7 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #(CI_EV_EXT + 16)]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_status
    mov x10, #14
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail

    mov x0, x23
    mov x1, x22
    bl tb_tell_comment
    cbnz x0, .ci_fail
    // Optional workflow_policy_bypassed event (set via change_set_bypass before change_issue)
    ADDR x9, SYM(tb_pending_bypass)
    ldp x10, x11, [x9]
    cbz x10, 220f
    stp xzr, xzr, [x9]
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    stp x10, x11, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_bypass
    mov x10, #24
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
220:
    // Check if now closed
    add x0, x24, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_closed
    mov x2, #6
    bl tb_str_eq
    cbz x0, 23f
    cbnz x26, 25f                   // was already terminal
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ldp x9, x10, [x24, #(17 * DV_SIZE + DV_PTR)]    // close_reason: NULL if after->I_CLOSE_REASON.p==0 (update), '' if p!=0,n==0 (close --reason '')
    ldr x11, [x21, #I_CLOSE_REASON]
    cbnz x11, 221f
    mov x9, #0
221:
    stp x9, x10, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_closed
    mov x10, #6
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    b 25f

23: // Now non-terminal: if was_terminal -> emit reopened + delete close_metadata
    cbz x26, 25f
    ADDR x9, tb_ev_reopened
    mov x10, #8
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    mov x4, #0
    bl tb_event_put
    cbnz x0, .ci_fail
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    bl tb_close_meta_delete
    cbnz x0, .ci_fail

25: // All status transitions update capacity_occupancy and end departed capacity exemptions
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_ACTOR
    bl tb_cap_occ_upsert
    cbnz x0, .ci_fail
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_TMP1
    add x3, x24, #(7 * DV_SIZE + DV_PTR)
    add x4, x22, #CI_ACTOR
    bl tb_end_leaving_exemptions
    cbnz x0, .ci_fail

30: // 2c. Priority changed
    ldr w9, [x20, #I_PRIORITY]
    ldr w10, [x21, #I_PRIORITY]
    cmp w9, w10
    b.eq 32f
    add w9, w9, #'0'
    add w10, w10, #'0'
    strb w9, [x22, #CI_PRIO_BUF]
    strb w10, [x22, #(CI_PRIO_BUF + 1)]
    add x9, x22, #CI_PRIO_BUF
    mov x11, #1
    stp x9, x11, [x22, #CI_EV_EXT]
    add x9, x22, #(CI_PRIO_BUF + 1)
    stp x9, x11, [x22, #(CI_EV_EXT + 16)]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_priority
    mov x10, #16
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail

32: // 2d. Issue type or is_template changed -> invalidate blocked cache
    mov x0, x20
    mov x1, #I_TYPE
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, .ci_fail
    add x0, x22, #CI_TMP1
    add x1, x24, #(9 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    cbnz x0, 320f
    add x0, x22, #CI_ISS_ID
    mov x1, #0
    bl tb_seed
    b 321f
320:
    ldr w9, [x20, #I_BITS]
    ldr w10, [x21, #I_BITS]
    eor w9, w9, w10
    tbz w9, #1, 35f                 // IB_TEMPLATE unchanged
    bl tb_whole
321:
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]

35: // 2e. Assignee changed (treat NULL and "" identically as None)
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, x22, #CI_TMP1
    bl tb_issue_str
    cbnz x0, .ci_fail
    ldp x9, x10, [x22, #CI_TMP1]
    cbnz x10, 351f
    mov x9, #0
    stp x9, x10, [x22, #CI_TMP1]
351:
    ldr x11, [x24, #(10 * DV_SIZE + DV_TYPE)]
    cbnz x11, 352f
    stp xzr, xzr, [x22, #CI_TMP2]
    b 353f
352:
    ldp x11, x12, [x24, #(10 * DV_SIZE + DV_PTR)]
    stp x11, x12, [x22, #CI_TMP2]
353:
    add x0, x22, #CI_TMP1
    add x1, x22, #CI_TMP2
    bl tb_str_eq_str
    cbnz x0, 40f
    ldp x9, x10, [x22, #CI_TMP1]
    stp x9, x10, [x22, #CI_EV_EXT]
    ldp x9, x10, [x22, #CI_TMP2]
    stp x9, x10, [x22, #(CI_EV_EXT + 16)]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_assignee
    mov x10, #16
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail

40: ldr x9, [x19, #CH_WISH]         // with a wish: change_labels and change_parent do the rest
    cbnz x9, .ci_finish
    // 3. Sync `labels` table (add new first, then drop removed — matching apply_label_update_in_tx)
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_DB_ITEMS
    bl tb_labels_read
    cbnz x0, .ci_fail

42: // Add labels in after->labels not in CI_DB_ITEMS (deduplicated)
    ldr x25, [x21, #I_LABELS]
    ldr w26, [x21, #I_NLABELS]
    mov x27, #0
43: cmp x27, x26
    b.hs 46f
    add x28, x25, x27, lsl #4
    // Dedup against after->labels[0..i-1]
    mov x9, #0
431:
    cmp x9, x27
    b.hs 432f
    str x9, [x22, #CI_TMP3]
    add x0, x25, x9, lsl #4
    mov x1, x28
    bl tb_str_eq_str
    ldr x9, [x22, #CI_TMP3]
    cbnz x0, 45f
    add x9, x9, #1
    b 431b
432:
    // Check if already in CI_DB_ITEMS
    ldp x9, x10, [x22, #CI_DB_ITEMS]
    mov x11, #0
44: cmp x11, x10
    b.hs 445f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    add x0, x9, x11, lsl #6         // DBL_SIZE = 64
    add x0, x0, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)
    mov x1, x28
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbnz x0, 45f                    // already in DB
    add x11, x11, #1
    b 44b
445:
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    mov x2, x28
    bl tb_label_put
    cbnz x0, .ci_fail
    ADDR x0, tb_c_lbl_add
    mov x1, #12
    ldp x2, x3, [x28]
    add x4, x22, #(CI_EV_EXT + 32)
    bl tb_concat2
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_lbl_add
    mov x10, #11
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
45: add x27, x27, #1
    b 43b

46: // Drop labels in CI_DB_ITEMS not in after->labels
    ldp x25, x26, [x22, #CI_DB_ITEMS]
    mov x27, #0
47: cmp x27, x26
    b.hs 50f
    add x28, x25, x27, lsl #6       // &db_labels[i]
    ldr x9, [x21, #I_LABELS]
    ldr w10, [x21, #I_NLABELS]
    mov x11, #0
48: cmp x11, x10
    b.hs 485f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    add x0, x9, x11, lsl #4
    add x1, x28, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbnz x0, 49f                    // still present
    add x11, x11, #1
    b 48b
485:
    mov x0, x23
    ldr x1, [x28, #DBL_ROWID]
    add x2, x28, #DBL_VALS
    bl tb_label_drop
    cbnz x0, .ci_fail
    ADDR x0, tb_c_lbl_rem
    mov x1, #14
    ldp x2, x3, [x28, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)]
    add x4, x22, #(CI_EV_EXT + 32)
    bl tb_concat2
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_lbl_rem
    mov x10, #13
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
49: add x27, x27, #1
    b 47b

50: // 4. Sync `dependencies` table (outgoing deps of iss_id, keyed by (target, type))
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_DB_ITEMS
    bl tb_deps_read
    cbnz x0, .ci_fail

52: // Add deps in after->deps not in CI_DB_ITEMS
    ldr x25, [x21, #I_DEPS]
    ldr w26, [x21, #I_NDEPS]
    mov x27, #0
53: cmp x27, x26
    b.hs 56f
    add x28, x25, x27, lsl #7       // &after->deps[i]
    ldp x9, x10, [x22, #CI_DB_ITEMS]
    mov x11, #0
54: cmp x11, x10
    b.hs 545f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    mov x12, #DBD_SIZE
    madd x0, x11, x12, x9
    add x0, x0, #(DBD_VALS + 1 * DV_SIZE + DV_PTR)
    add x1, x28, #D_TARGET
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbz x0, 541f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    mov x12, #DBD_SIZE
    madd x0, x11, x12, x9
    add x0, x0, #(DBD_VALS + 2 * DV_SIZE + DV_PTR)
    add x1, x28, #D_TYPE
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbnz x0, 55f                    // already in DB
541:
    add x11, x11, #1
    b 54b
545:
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    mov x2, x28
    bl tb_dep_put
    cbnz x0, .ci_fail
    ADDR x0, tb_c_dep_add
    mov x1, #20
    ldp x2, x3, [x28, #D_TARGET]
    add x4, x28, #D_TYPE
    add x5, x22, #(CI_EV_EXT + 32)
    bl tb_concat_dep_msg
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_dep_add
    mov x10, #16
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]
    bl tb_whole
55: add x27, x27, #1
    b 53b

56: // Drop deps in CI_DB_ITEMS not in after->deps
    ldp x25, x26, [x22, #CI_DB_ITEMS]
    mov x27, #0
57: cmp x27, x26
    b.hs .ci_finish
    mov x9, #DBD_SIZE
    madd x28, x27, x9, x25
    ldr x9, [x21, #I_DEPS]
    ldr w10, [x21, #I_NDEPS]
    mov x11, #0
58: cmp x11, x10
    b.hs 585f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    add x0, x9, x11, lsl #7
    add x0, x0, #D_TARGET
    add x1, x28, #(DBD_VALS + 1 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbz x0, 581f
    stp x9, x10, [x22, #CI_TMP1]
    str x11, [x22, #CI_TMP3]
    add x0, x9, x11, lsl #7
    add x0, x0, #D_TYPE
    add x1, x28, #(DBD_VALS + 2 * DV_SIZE + DV_PTR)
    bl tb_str_eq_str
    ldp x9, x10, [x22, #CI_TMP1]
    ldr x11, [x22, #CI_TMP3]
    cbnz x0, 59f                    // still present
581:
    add x11, x11, #1
    b 58b
585:
    mov x0, x23
    ldr x1, [x28, #DBD_ROWID]
    add x2, x28, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, .ci_fail
    ADDR x0, tb_c_dep_rem
    mov x1, #22
    ldp x2, x3, [x28, #(DBD_VALS + 1 * DV_SIZE + DV_PTR)]
    add x4, x28, #(DBD_VALS + 2 * DV_SIZE + DV_PTR)
    add x5, x22, #(CI_EV_EXT + 32)
    bl tb_concat_dep_msg
    stp xzr, xzr, [x22, #CI_EV_EXT]
    stp xzr, xzr, [x22, #(CI_EV_EXT + 16)]
    ADDR x9, tb_ev_dep_rem
    mov x10, #18
    stp x9, x10, [x22, #CI_EV_TYPE]
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    add x2, x22, #CI_EV_TYPE
    add x3, x22, #CI_ACTOR
    add x4, x22, #CI_EV_EXT
    bl tb_event_put
    cbnz x0, .ci_fail
    mov x9, #1
    str x9, [x22, #CI_NEED_BC]
    bl tb_whole
59: add x27, x27, #1
    b 57b

.ci_finish:
    // Mark dirty_issues
    mov x0, x23
    add x1, x22, #CI_ISS_ID
    bl tb_dirty_mark
    cbnz x0, .ci_fail

    // If blocked cache was invalidated, mark metadata['blocked_cache_state'] = 'stale'
    ldr x9, [x22, #CI_NEED_BC]
    cbz x9, .ci_ok
    mov x0, x23
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_stale
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .ci_fail

.ci_ok:
    ADDR x9, SYM(tb_pending_bypass)
    stp xzr, xzr, [x9]
    mov x0, #0
    b .ci_ret
.ci_fail:
    ADDR x9, SYM(tb_pending_bypass)
    stp xzr, xzr, [x9]
    mov x0, #NOT_MINE
.ci_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(change_issue)

// tb_tell_comment(x0 = TB_CTX *tc, x1 = CI *ci): the event of --transition-comment, if there is one. 0 or NOT_MINE.
tb_tell_comment:
    ldr x9, [x0, #TC_CH]
    ldr x9, [x9, #CH_WISH]
    cbz x9, 1f
    ldp x10, x11, [x9, #WH_COMMENT]
    cbz x10, 1f
    stp xzr, xzr, [x1, #CI_EV_EXT]
    stp xzr, xzr, [x1, #(CI_EV_EXT + 16)]
    stp x10, x11, [x1, #(CI_EV_EXT + 32)]
    ADDR x9, tb_ev_commented
    mov x10, #9
    stp x9, x10, [x1, #CI_EV_TYPE]
    mov x9, x1
    add x1, x9, #CI_ISS_ID
    add x2, x9, #CI_EV_TYPE
    add x3, x9, #CI_ACTOR
    add x4, x9, #CI_EV_EXT
    b tb_event_put
1:  mov x0, #0
    ret

// tb_labels_read(x0 = TB_CTX *tc, x1 = const STR *issue_id, x2 = VEC *out): the issue's rows of `labels` as DBL_*, in the rows' order.
// tb_deps_read: those of `dependencies` as DBD_*. 0 or NOT_MINE.
tb_labels_read:
    mov x3, #TR_L_ISSUE
    mov x4, #TR_LABELS
    mov x5, #2
    b tb_rows_read
tb_deps_read:
    mov x3, #TR_D_ISSUE
    mov x4, #TR_DEPS
    mov x5, #7
tb_rows_read:                       // x3 = index's place in TB_ROOTS, x4 = table's, x5 = columns. An item is the row's number and its values
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]  = VEC rowids
    // [sp, #112..135] = DB_ROW row
    // [sp, #144..159] = STR issue_id
    mov x19, x0                     // tc
    mov x21, x2                     // out
    mov x22, x4
    mov x23, x5                     // columns
    mov x24, x3
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #144]
    stp xzr, xzr, [x21]
    str xzr, [x21, #V_CAP]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    bl tb_sync_view
    add x9, x19, #TC_ROOTS
    ldr w1, [x9, x24]
    mov x0, x19
    add x2, sp, #144
    add x3, sp, #80
    bl tb_find_all_text
    cbz x0, 10f
    cmp x24, #TR_D_ISSUE
    b.ne 9f
    // Fallback to scanning TR_DEPS when idx_dependencies_issue is damaged
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    add x9, sp, #144
    add x10, sp, #80
    stp x9, x10, [sp, #160]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ADDR x2, tb_dep_scan_cb
    add x3, sp, #160
    bl SYM(tree_walk)
    cbnz x0, 9f
10: ldp x25, x26, [sp, #80]
1:  cbz x26, 8f
    ldr x2, [x25]
    add x0, x19, #TC_VIEW
    add x9, x19, #TC_ROOTS
    ldr w1, [x9, x22]
    add x3, sp, #112
    bl SYM(tree_seek)
    cbnz x0, 9f
    mov x0, x21
    mov x9, #DV_SIZE
    mul x1, x23, x9
    add x1, x1, #(8 + 15)
    and x1, x1, #~15                // DBL_SIZE, DBD_SIZE
    bl tb_vec_push
    mov x20, x0
    ldr x9, [x25], #8
    str x9, [x20]
    add x0, sp, #112
    add x1, x20, #8
    mov x2, x23
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x20, #8
    mov x1, x23
    bl tb_dup_vals
    sub x26, x26, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// tb_among(x0 = const STR *label, x1 = VEC * of DBL_*) -> x0 = its item, or 0.
tb_among:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1]
1:  cbz x21, 2f
    add x0, x20, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)
    mov x1, x19
    bl tb_str_eq_str
    cbnz x0, 3f
    add x20, x20, #DBL_SIZE
    sub x21, x21, #1
    b 1b
2:  mov x20, #0
3:  mov x0, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_among_strs(x0 = const STR *label, x1 = const STR *labels, x2 = count) -> x0 = 1 or 0.
tb_among_strs:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 2f
    mov x0, x20
    mov x1, x19
    bl tb_str_eq_str
    cbnz x0, 3f
    add x20, x20, #16
    sub x21, x21, #1
    b 1b
2:  mov x0, #0
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_sort_labels(x0 = VEC * of DBL_*): by the bytes of the label. A few of them, so one goes in after the other. Leaf.
tb_sort_labels:
    ldp x1, x2, [x0]
    mov x3, #DBL_SIZE
    madd x2, x2, x3, x1             // the end
    add x3, x1, #DBL_SIZE           // the next to go in
1:  cmp x3, x2
    b.hs 9f
    mov x4, x3
2:  cmp x4, x1
    b.ls 8f
    ldp x9, x10, [x4, #(DBL_VALS + 1 * DV_SIZE + DV_PTR - DBL_SIZE)]    // the one before it
    ldp x11, x12, [x4, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)]
3:  cbz x12, 6f                     // x4's text ends first, or they are the same
    cbz x10, 8f
    ldrb w13, [x9], #1
    ldrb w14, [x11], #1
    sub x10, x10, #1
    sub x12, x12, #1
    cmp w14, w13
    b.eq 3b
    b.hi 8f
    b 7f
6:  cbz x10, 8f
7:  sub x5, x4, #DBL_SIZE           // before it: they change places
    ldp q0, q1, [x4]
    ldp q2, q3, [x4, #32]
    ldp q4, q5, [x5]
    ldp q6, q7, [x5, #32]
    stp q4, q5, [x4]
    stp q6, q7, [x4, #32]
    stp q0, q1, [x5]
    stp q2, q3, [x5, #32]
    mov x4, x5
    b 2b
8:  add x3, x3, #DBL_SIZE
    b 1b
9:  ret

// The frame of change_labels and change_parent, behind the saved registers
#define CL_ROWS   80                // VEC
#define CL_ID     112               // STR
#define CL_TC     128               // TB_CTX *
#define CL_TYPE   144               // STR
#define CL_EXT    160               // STR[3]
#define CL_ACTOR  208               // STR
#define CL_FRAME  240

// tb_wish_open(x0 = CHANGE *, x1 = const ISSUE *, x2 = the frame of the caller): its context, the issue's id, the actor. 0 or NOT_MINE.
tb_wish_open:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #CH_WISH]
    cbz x9, 9f
    ldp x9, x10, [x19, #CH_ACTOR]
    stp x9, x10, [x21, #CL_ACTOR]
    add x1, x21, #CL_TC
    bl tb_init_ctx
    cbnz x0, 9f
    mov x0, x20
    mov x1, #I_ID
    add x2, x21, #CL_ID
    bl tb_issue_str
    cbnz x0, 9f
    ldr x9, [x21, #(CL_ID + 8)]
    cbz x9, 9f
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_wish_tell(x0 = the frame of the caller, x1 = event, x2 = its length, x3 = comment, x4 = its length): one event. 0 or NOT_MINE.
tb_wish_tell:
    stp x1, x2, [x0, #CL_TYPE]
    stp xzr, xzr, [x0, #CL_EXT]
    stp xzr, xzr, [x0, #(CL_EXT + 16)]
    stp x3, x4, [x0, #(CL_EXT + 32)]
    mov x9, x0
    ldr x0, [x9, #CL_TC]
    add x1, x9, #CL_ID
    add x2, x9, #CL_TYPE
    add x3, x9, #CL_ACTOR
    add x4, x9, #CL_EXT
    b tb_event_put

// change_labels(CHANGE *, const ISSUE *) as api.h says: those of --add-label, those of --remove-label, and then the list of --set-labels
// (apply_label_update_in_tx, set_labels_in_tx).
FN(change_labels)
    sub sp, sp, #CL_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldr x20, [x0, #CH_WISH]
    mov x2, sp
    bl tb_wish_open
    cbnz x0, .cl_fail
    ldr x19, [sp, #CL_TC]
    mov x0, x19
    add x1, sp, #CL_ID
    add x2, sp, #CL_ROWS
    bl tb_labels_read
    cbnz x0, .cl_fail

    ldp x21, x22, [x20, #WH_IN]
1:  cbz x22, 3f
    mov x0, x21
    add x1, sp, #CL_ROWS
    bl tb_among
    cbnz x0, 2f
    mov x0, x19
    add x1, sp, #CL_ID
    mov x2, x21
    bl tb_label_put
    cbnz x0, .cl_fail
    ADDR x0, tb_c_lbl_add
    mov x1, #12
    ldp x2, x3, [x21]
    add x4, sp, #CL_EXT
    bl tb_concat2
    ldp x3, x4, [sp, #CL_EXT]
    mov x0, sp
    ADDR x1, tb_ev_lbl_add
    mov x2, #11
    bl tb_wish_tell
    cbnz x0, .cl_fail
    mov x0, x19
    add x1, sp, #CL_ID
    add x2, sp, #CL_ROWS
    bl tb_labels_read
    cbnz x0, .cl_fail
2:  add x21, x21, #16
    sub x22, x22, #1
    b 1b

3:  ldp x21, x22, [x20, #WH_OUT]
4:  cbz x22, 6f
    mov x0, x21
    add x1, sp, #CL_ROWS
    bl tb_among
    cbz x0, 5f
    ldr x1, [x0, #DBL_ROWID]
    add x2, x0, #DBL_VALS
    mov x0, x19
    bl tb_label_drop
    cbnz x0, .cl_fail
    ADDR x0, tb_c_lbl_rem
    mov x1, #14
    ldp x2, x3, [x21]
    add x4, sp, #CL_EXT
    bl tb_concat2
    ldp x3, x4, [sp, #CL_EXT]
    mov x0, sp
    ADDR x1, tb_ev_lbl_rem
    mov x2, #13
    bl tb_wish_tell
    cbnz x0, .cl_fail
    mov x0, x19
    add x1, sp, #CL_ID
    add x2, sp, #CL_ROWS
    bl tb_labels_read
    cbnz x0, .cl_fail
5:  add x21, x21, #16
    sub x22, x22, #1
    b 4b

6:  ldr x9, [x20, #WH_SETS]
    cbz x9, .cl_ok
    ldr x9, [x20, #WH_WRITTEN]
    ldr x10, [x20, #(WH_OUT + 8)]   // a --remove-label is a statement that writes, if it finds nothing, too
    orr x9, x9, x10
    cbz x9, 7f
    add x0, sp, #CL_ROWS
    bl tb_sort_labels
7:  // How long can the comment be: all texts with ", " before them, and 32 bytes of words
    mov x23, #32
    ldp x21, x22, [sp, #CL_ROWS]
8:  cbz x22, 9f
    ldr x9, [x21, #(DBL_VALS + 1 * DV_SIZE + DV_PTR + 8)]
    add x23, x23, x9
    add x23, x23, #2
    add x21, x21, #DBL_SIZE
    sub x22, x22, #1
    b 8b
9:  ldp x21, x22, [x20, #WH_SET]
10: cbz x22, 11f
    ldr x9, [x21, #8]
    add x23, x23, x9
    add x23, x23, #2
    add x21, x21, #16
    sub x22, x22, #1
    b 10b
11: mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // the comment
    ADDR x1, tb_c_lbl_set
    mov x2, #7
    bl tb_memcpy
    add x23, x24, #7                // where it goes on
    mov x26, #0                     // how many went or came
    // Those that go
    ldp x21, x22, [sp, #CL_ROWS]
12: cbz x22, 14f
    add x0, x21, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)
    ldp x1, x2, [x20, #WH_SET]
    bl tb_among_strs
    cbnz x0, 13f
    ADDR x1, tb_c_lbl_gone
    mov x2, #9
    add x0, x21, #(DBL_VALS + 1 * DV_SIZE + DV_PTR)
    bl tb_push_label
13: add x21, x21, #DBL_SIZE
    sub x22, x22, #1
    b 12b
14: // Those that come, each once
    mov x25, x26
    mov x26, #0
    ldp x21, x22, [x20, #WH_SET]
15: cbz x22, 18f
    mov x0, x21
    add x1, sp, #CL_ROWS
    bl tb_among
    cbnz x0, 17f
    mov x0, x21
    ldr x1, [x20, #WH_SET]
    sub x2, x21, x1
    lsr x2, x2, #4
    bl tb_among_strs
    cbnz x0, 17f
    cbnz x26, 16f
    cbz x25, 16f
    mov x0, x23                     // behind "removed: .."
    ADDR x1, tb_c_lbl_semi
    mov x2, #2
    bl tb_memcpy
    add x23, x23, #2
16: ADDR x1, tb_c_lbl_new
    mov x2, #7
    mov x0, x21
    bl tb_push_label
17: add x21, x21, #16
    sub x22, x22, #1
    b 15b
18: orr x9, x25, x26
    cbz x9, .cl_ok                  // the same ones
    // All of them go, and the list comes in, in its order
    ldp x21, x22, [sp, #CL_ROWS]
19: cbz x22, 20f
    mov x0, x19
    ldr x1, [x21, #DBL_ROWID]
    add x2, x21, #DBL_VALS
    bl tb_label_drop
    cbnz x0, .cl_fail
    add x21, x21, #DBL_SIZE
    sub x22, x22, #1
    b 19b
20: ldp x21, x22, [x20, #WH_SET]
21: cbz x22, 23f
    mov x0, x21
    ldr x1, [x20, #WH_SET]
    sub x2, x21, x1
    lsr x2, x2, #4
    bl tb_among_strs
    cbnz x0, 22f
    mov x0, x19
    add x1, sp, #CL_ID
    mov x2, x21
    bl tb_label_put
    cbnz x0, .cl_fail
22: add x21, x21, #16
    sub x22, x22, #1
    b 21b
23: mov x0, sp
    ADDR x1, tb_ev_updated
    mov x2, #7
    mov x3, x24
    sub x4, x23, x24
    bl tb_wish_tell
    cbnz x0, .cl_fail
.cl_ok:
    mov x0, #0
    b .cl_ret
.cl_fail:
    mov x0, #NOT_MINE
.cl_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CL_FRAME
    ret

// Of change_labels alone: the label (x0 = STR *) goes behind x23, with the words (x1, x2) before the first of its kind, and ", " before the
// others. x26 counts them.
tb_push_label:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    cbz x26, 1f
    ADDR x1, tb_c_lbl_comma
    mov x2, #2
1:  str x2, [sp, #24]
    mov x0, x23
    bl tb_memcpy
    ldr x9, [sp, #24]
    add x23, x23, x9
    ldr x9, [sp, #16]
    ldp x1, x2, [x9]
    str x2, [sp, #24]
    mov x0, x23
    bl tb_memcpy
    ldr x9, [sp, #24]
    add x23, x23, x9
    add x26, x26, #1
    ldp x29, x30, [sp], #32
    ret
END(change_labels)

// change_parent(CHANGE *, const ISSUE *) as api.h says (set_parent_with_options): nothing if the only parent is the same one. Else all go,
// the new one comes, and one event tells it.
FN(change_parent)
    sub sp, sp, #CL_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x1                     // issue
    mov x2, sp
    bl tb_wish_open
    cbnz x0, .cl_fail
    ldr x19, [sp, #CL_TC]
    mov x0, x19
    add x1, sp, #CL_ID
    add x2, sp, #CL_ROWS
    bl tb_deps_read
    cbnz x0, .cl_fail

    mov x21, #0                     // DEP * of the parent now, or 0
    ldr x25, [x20, #I_DEPS]
    ldr w26, [x20, #I_NDEPS]
1:  cbz x26, 3f
    add x0, x25, #D_TYPE
    ADDR x1, tb_s_parent_child
    mov x2, #12
    bl tb_str_eq
    cbz x0, 2f
    mov x21, x25
2:  add x25, x25, #DEP_SIZE
    sub x26, x26, #1
    b 1b
3:  mov x22, #0                     // how many parents it had
    mov x24, #0                     // the last one's DBD *
    ldp x25, x26, [sp, #CL_ROWS]
4:  cbz x26, 6f
    add x0, x25, #(DBD_VALS + 2 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_parent_child
    mov x2, #12
    bl tb_str_eq
    cbz x0, 5f
    add x22, x22, #1
    mov x24, x25
5:  add x25, x25, #DBD_SIZE
    sub x26, x26, #1
    b 4b
6:  cbnz x21, 7f
    cbz x22, 14f                    // none before and none now: `br` makes the table of blocked issues again all the same
    b 8f
7:  cmp x22, #1
    b.ne 8f
    add x0, x24, #(DBD_VALS + 1 * DV_SIZE + DV_PTR)
    add x1, x21, #D_TARGET
    bl tb_str_eq_str
    cbnz x0, 14f                    // the same
8:  ldp x25, x26, [sp, #CL_ROWS]
9:  cbz x26, 11f
    add x0, x25, #(DBD_VALS + 2 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_parent_child
    mov x2, #12
    bl tb_str_eq
    cbz x0, 10f
    mov x0, x19
    ldr x1, [x25, #DBD_ROWID]
    add x2, x25, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, .cl_fail
10: add x25, x25, #DBD_SIZE
    sub x26, x26, #1
    b 9b
11: cbz x21, 12f
    mov x0, x19
    add x1, sp, #CL_ID
    mov x2, x21
    bl tb_dep_put
    cbnz x0, .cl_fail
    ADDR x0, tb_c_parent_set
    mov x1, #14
    ldp x2, x3, [x21, #D_TARGET]
    add x4, sp, #CL_EXT
    bl tb_concat2
    ldp x3, x4, [sp, #CL_EXT]
    ADDR x1, tb_ev_dep_add
    mov x2, #16
    b 13f
12: ADDR x3, tb_c_parent_gone
    mov x4, #14
    ADDR x1, tb_ev_dep_rem
    mov x2, #18
13: mov x0, sp
    bl tb_wish_tell
    cbnz x0, .cl_fail
14: bl tb_whole
    mov x0, x19                     // who is blocked can be different now
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_stale
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .cl_fail
    b .cl_ok
END(change_parent)

// Walk callback collecting all rows from dirty_issues into VEC of DI_* (48B).
tb_dirty_walk_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2] (48B)
    mov x19, x0                     // row
    mov x20, x1                     // VEC *
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x0, x20
    mov x1, #DI_SIZE
    bl tb_vec_push
    mov x20, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #DI_ROWID]
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    add x1, x20, #DI_ID
    bl tb_dup_str
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #DI_MARKED
    bl tb_dup_str
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t change_done(CHANGE *change, const uint8_t file_hash[32])
// Finalizes a flushed write transaction: rebuilds blocked_issues_cache if stale, reconciles export_hashes
// and jsonl_row_hashes for all dirty issues, clears dirty_issues, and updates metadata
// (jsonl_content_hash, last_export_time, needs_flush, jsonl_row_receipt_version, jsonl_unimported_source,
// blocked_cache_state, clearing stale fast-witness/mtime/size). Without a hash nothing was exported: then blocked_issues_cache is all.
// Returns 0 or NOT_MINE (-1).
// tb_update_import_omitted(x0 = TB_CTX *tc, x1 = VEC *dirty_kvs):
// Mirrors br v0.7.6 finalize_incremental_auto_flush: removes flushed/removed dirty IDs from metadata['import_omitted_ids'].
// Deletes the key if empty, leaves untouched if absent or unchanged. Returns 0 or NOT_MINE.
.p2align 2
tb_update_import_omitted:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR existing_json
    // [sp, #112..135] = JSONV (24B)
    // [sp, #144..175] = JSONV_ERR (32B)
    // [sp, #176]      = byte scratch
    mov x19, x0                     // tc
    mov x20, x1                     // dirty_kvs
    mov x0, x19
    ADDR x1, tb_mk_omitted
    mov x2, #tb_mk_omitted_len
    add x3, sp, #96
    bl tb_meta_get
    tbnz x0, #63, .tuio_fail
    cbnz x0, .tuio_ok               // absent -> nothing to update

    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    add x3, sp, #144
    bl SYM(jsonv_parse)
    cbnz x0, .tuio_fail
    ldr x9, [sp, #112]
    cmp x9, #6                      // JV_ARRAY
    b.ne .tuio_fail
    ldp x21, x22, [sp, #120]        // JSONV *arr, cnt
    cbz x22, .tuio_ok

    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // const STR **kept
    mov x24, #0                     // kept_cnt
    mov x25, #0                     // i
1:  cmp x25, x22
    b.hs 4f
    mov x9, #24
    madd x26, x25, x9, x21          // &arr[i]
    ldr x9, [x26, #0]
    cmp x9, #5                      // JV_STR
    b.ne .tuio_fail
    ldr x9, [x26, #16]
    cbz x9, .tuio_fail
    add x26, x26, #8                // &arr[i].a (STR)
    // Skip if present in dirty_kvs
    ldp x27, x28, [x20, #V_P]
    mov x9, #0
2:  cmp x9, x28
    b.hs 3f
    add x0, x27, x9, lsl #5         // &dirty_kvs[j].KV_KEY
    mov x1, x26
    str x9, [sp, #176]
    bl tb_str_eq_str
    ldr x9, [sp, #176]
    cbnz x0, 35f                    // found in dirty_kvs -> omit!
    add x9, x9, #1
    b 2b
3:  str x26, [x23, x24, lsl #3]
    add x24, x24, #1
35: add x25, x25, #1
    b 1b

4:  cmp x24, x22
    b.eq .tuio_ok                   // unchanged!
    cbnz x24, 5f
    // Now empty -> delete key
    mov x0, x19
    ADDR x1, tb_mk_omitted
    mov x2, #tb_mk_omitted_len
    bl tb_meta_delete
    cbnz x0, .tuio_fail
    b .tuio_ok

5:  // Insertion-sort kept[0..kept_cnt) by k_compare
    mov x25, #1
51: cmp x25, x24
    b.hs 6f
    ldr x26, [x23, x25, lsl #3]     // key
    mov x27, x25
52: cbz x27, 53f
    sub x28, x27, #1
    ldr x0, [x23, x28, lsl #3]
    mov x1, x26
    bl SYM(k_compare)
    cmp x0, #0
    b.le 53f
    ldr x9, [x23, x28, lsl #3]
    str x9, [x23, x27, lsl #3]
    mov x27, x28
    b 52b
53: str x26, [x23, x27, lsl #3]
    add x25, x25, #1
    b 51b

6:  // Format JSON array ["id1","id2",...] via out_bytes / out_quoted
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    mov w9, #'['
    strb w9, [sp, #176]
    add x0, sp, #176
    mov x1, #1
    bl SYM(out_bytes)
    mov x27, #0
61: cmp x27, x24
    b.hs 65f
    cbz x27, 62f
    mov w9, #','
    strb w9, [sp, #176]
    add x0, sp, #176
    mov x1, #1
    bl SYM(out_bytes)
62: ldr x9, [x23, x27, lsl #3]
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x27, x27, #1
    b 61b
65: mov w9, #']'
    strb w9, [sp, #176]
    add x0, sp, #176
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x25, #CTX_OUT_LEN]
    sub x22, x9, x26
    str x26, [x25, #CTX_OUT_LEN]
    mov x0, x22
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x25, #CTX_OUT_PTR]
    add x1, x1, x26
    mov x2, x22
    bl tb_memcpy
    mov x0, x19
    ADDR x1, tb_mk_omitted
    mov x2, #tb_mk_omitted_len
    mov x3, x21
    mov x4, x22
    bl tb_meta_upsert
    cbnz x0, .tuio_fail
.tuio_ok:
    mov x0, #0
    b .tuio_ret
.tuio_fail:
    mov x0, #NOT_MINE
.tuio_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// tb_blocked_settle(x0 = TB_CTX *) -> 0, or not 0 on a fault: makes blocked_issues_cache again where this command marked it "stale".
// A mark from before stays, when nothing of this command changes who is blocked: `br` leaves it so. Where the table was right before, `br`
// makes only the rows of what the command touched. In a sound database that is the same, but not behind somebody's own SQL.
.p2align 2
tb_blocked_settle:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x21, [sp, #16]
    // [sp, #32..47] = STR state
    mov x21, x0
    ADDR x9, SYM(tb_leave_stale)
    ldr x9, [x9]
    cbnz x9, 2f
    mov x0, x21
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    add x3, sp, #32
    bl tb_meta_get
    tbnz x0, #63, 3f
    cbnz x0, 1f                     // absent -> ""
    add x0, sp, #32
    ADDR x1, tb_s_stale
    mov x2, #5
    bl tb_str_eq
    cbz x0, 2f                      // already fresh
    ADDR x9, SYM(tb_marked_stale)
    ldr x9, [x9]
    cbz x9, 2f
    ADDR x9, SYM(tb_touched)
    ldr x10, [x9, #(BS_SEEDS + V_N)]
    cmp x10, #0
    cset x1, ne
    ldr x10, [x9, #BS_WHOLE]
    cmp x10, #0
    csel x1, xzr, x1, ne
    mov x0, x21
    bl tb_blocked_cache_rebuild
    cmp x0, #2
    b.eq 2f
    cbnz x0, 3f
    ADDR x9, SYM(tb_touched)
    str xzr, [x9, #(BS_SEEDS + V_N)]
    str xzr, [x9, #BS_WHOLE]
1:  mov x0, x21
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_dot               // non-null ptr, len 0 -> ""
    mov x4, #0
    bl tb_meta_upsert
    cbnz x0, 3f
2:  mov x0, #0
3:  ldr x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

FN(change_done)
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87]   = TB_CTX *tc
    // [sp, #88..103]  = STR bc_state
    // [sp, #104..135] = VEC dirty_rows (DI_SIZE 48B)
    // [sp, #136..167] = VEC dirty_kvs (KV_SIZE 32B)
    // [sp, #168..183] = STR iss_hash
    // [sp, #184..199] = STR line_hash
    // [sp, #208..271] = uint8_t file_hash_hex[64]
    mov x19, x0                     // change
    mov x20, x1                     // file_hash[32]
    cbz x19, .cd_fail

    mov x0, x19
    add x1, sp, #80
    bl tb_init_ctx
    cbnz x0, .cd_fail
    ldr x21, [sp, #80]              // tc

    // 1. Rebuild blocked_issues_cache if blocked_cache_state == "stale"
    mov x0, x21
    bl tb_blocked_settle
    cbnz x0, .cd_fail

2:  cbz x20, .cd_ok                 // no export
    // 2. Collect all dirty_issues rows
    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]
    stp xzr, xzr, [sp, #136]
    str xzr, [sp, #152]
    mov x0, x21
    bl tb_sync_view
    add x0, x21, #TC_VIEW
    ldr w1, [x21, #(TC_ROOTS + TR_DIRTY)]
    ADDR x2, tb_dirty_walk_cb
    add x3, sp, #104
    bl SYM(tree_walk)
    cbnz x0, .cd_fail

    // 3. Reconcile export_hashes + collect line hashes + clear dirty_issues
    ldp x22, x23, [sp, #104]        // dirty_rows ptr, count
    cbz x23, 5f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // scratch ISSUE
    mov x25, #0                     // i
3:  cmp x25, x23
    b.hs 5f
    mov x9, #DI_SIZE
    madd x26, x25, x9, x22          // &dirty[i]
    stp xzr, xzr, [sp, #168]
    mov x0, x21
    add x1, x26, #DI_ID
    mov x2, x24
    add x3, sp, #168
    bl tb_hydrate_issue
    tbnz x0, #63, .cd_fail
    cbnz x0, 34f                    // missing issue -> mark deleted in row_hashes
    // Skip wisps from export_hashes & jsonl_row_hashes
    ldr w9, [x24, #I_BITS]
    tbnz w9, #2, 34f
    ldp x0, x1, [x26, #DI_ID]
    bl tb_has_wisp_marker
    cbnz x0, 34f
    // Ensure content_hash is populated
    ldr x9, [sp, #168]
    cbnz x9, 31f
    mov x0, x24
    add x1, sp, #168
    bl tb_content_hash
    cbnz x0, .cd_fail
31: // Upsert export_hashes (preserving exported_at if hash unchanged)
    mov x0, x21
    add x1, x26, #DI_ID
    add x2, sp, #168
    bl tb_export_hash_upsert
    cbnz x0, .cd_fail
    // Compute SHA-256 of canonical JSONL line for jsonl_row_hashes
    mov x0, x21
    mov x1, x24
    add x2, sp, #184
    bl tb_hash_issue_line
    cbnz x0, .cd_fail
    add x0, sp, #136
    mov x1, #KV_SIZE
    bl tb_vec_push
    ldp x9, x10, [x26, #DI_ID]
    stp x9, x10, [x0, #KV_KEY]
    ldp x9, x10, [sp, #184]
    stp x9, x10, [x0, #KV_VAL]
    b 35f
34: // Removed or wisp issue -> drop from export_hashes and mark val={0,0} so jsonl_row_hashes drops it if present
    mov x0, x21
    add x1, x26, #DI_ID
    bl tb_export_hash_delete
    cbnz x0, .cd_fail
    add x0, sp, #136
    mov x1, #KV_SIZE
    bl tb_vec_push
    ldp x9, x10, [x26, #DI_ID]
    stp x9, x10, [x0, #KV_KEY]
    stp xzr, xzr, [x0, #KV_VAL]
35: // Drop from dirty_issues (+ both indexes)
    mov x0, x21
    ldr x1, [x26, #DI_ROWID]
    add x2, x26, #DI_ID
    add x3, x26, #DI_MARKED
    bl tb_dirty_drop_row
    cbnz x0, .cd_fail
    add x25, x25, #1
    b 3b

5:  // 4. Update metadata['jsonl_row_hashes']
    mov x0, x21
    bl tb_fast_first
    cbnz x0, .cd_fail
    mov x0, x21
    add x1, sp, #136
    bl tb_update_jsonl_row_hashes
    cbnz x0, .cd_fail

    // 5. Update core sync metadata keys
    ADDR x9, SYM(tb_pending_unimported)
    ldr x9, [x9]
    tbnz x9, #2, 53f                // the file stays as it is
    mov x0, x20
    add x1, sp, #208
    bl SYM(hex32)
    mov x0, x21
    ADDR x1, tb_mk_hash
    mov x2, #18
    add x3, sp, #208
    mov x4, #64
    bl tb_meta_upsert
    cbnz x0, .cd_fail
    mov x0, x21
    ADDR x1, tb_mk_export_time
    mov x2, #16
    ldp x3, x4, [x21, #TC_NOW_RFC]
    bl tb_meta_upsert
    cbnz x0, .cd_fail
53: mov x0, x21
    ADDR x1, tb_mk_needs_flush
    mov x2, #11
    ADDR x3, tb_s_false
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .cd_fail
    mov x0, x21
    ADDR x1, tb_mk_receipt_ver
    mov x2, #25
    ADDR x3, tb_s_one
    mov x4, #1
    bl tb_meta_upsert
    cbnz x0, .cd_fail
    mov x0, x21
    ADDR x1, tb_mk_unimported
    mov x2, #23
    ADDR x9, SYM(tb_pending_unimported)
    ldr x9, [x9]
    ADDR x3, tb_s_false
    mov x4, #5
    tbz x9, #0, 55f
    ADDR x3, tb_s_true
    mov x4, #4
55: bl tb_meta_upsert
    cbnz x0, .cd_fail

    // 5b. Clear purged_ids_pending_export and remove flushed IDs from import_omitted_ids
    mov x0, x21
    ADDR x1, tb_mk_purged
    mov x2, #tb_mk_purged_len
    bl tb_meta_delete
    cbnz x0, .cd_fail
    mov x0, x21
    add x1, sp, #136
    bl tb_update_import_omitted
    cbnz x0, .cd_fail

    // 6. The file's times and size come with the file itself: commit_export (commit.S)

.cd_ok:
    mov x0, #0
    b .cd_ret
.cd_fail:
    mov x0, #NOT_MINE
.cd_ret:
    ADDR x9, SYM(tb_pending_unimported)
    str xzr, [x9]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret
END(change_done)

// int64_t change_clear_dirty(CHANGE *change)
// Rebuilds blocked_issues_cache if stale and clears all dirty_issues rows without touching export_hashes
// or sync metadata (used when incremental auto-flush finds only wisp/ephemeral dirty issues: FlushOutcome::NoChange).
// Returns 0 or NOT_MINE (-1).
FN(change_clear_dirty)
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..87]   = TB_CTX *tc
    // [sp, #88..103]  = STR bc_state
    // [sp, #104..135] = VEC dirty_rows (DI_SIZE 48B)
    mov x19, x0
    cbz x19, .ccd_fail

    mov x0, x19
    add x1, sp, #80
    bl tb_init_ctx
    cbnz x0, .ccd_fail
    ldr x21, [sp, #80]              // tc

    // 1. Rebuild blocked_issues_cache if blocked_cache_state == "stale"
    mov x0, x21
    bl tb_blocked_settle
    cbnz x0, .ccd_fail

2:  // 2. Collect and drop all dirty_issues rows
    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]
    mov x0, x21
    bl tb_sync_view
    add x0, x21, #TC_VIEW
    ldr w1, [x21, #(TC_ROOTS + TR_DIRTY)]
    ADDR x2, tb_dirty_walk_cb
    add x3, sp, #104
    bl SYM(tree_walk)
    cbnz x0, .ccd_fail

    ldp x22, x23, [sp, #104]        // dirty_rows ptr, count
    mov x25, #0
3:  cmp x25, x23
    b.hs .ccd_ok
    mov x9, #DI_SIZE
    madd x26, x25, x9, x22
    mov x0, x21
    add x1, x26, #DI_ID
    bl tb_export_hash_delete
    cbnz x0, .ccd_fail
    mov x0, x21
    ldr x1, [x26, #DI_ROWID]
    add x2, x26, #DI_ID
    add x3, x26, #DI_MARKED
    bl tb_dirty_drop_row
    cbnz x0, .ccd_fail
    add x25, x25, #1
    b 3b

.ccd_ok:
    mov x0, #0
    b .ccd_ret
.ccd_fail:
    mov x0, #NOT_MINE
.ccd_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret
END(change_clear_dirty)

// ============================================================================
// Section 7: What an import writes into a database that is there (import.S decides, page.h has the plan)
// ============================================================================

// tb_texts(x0 = DB_VAL *, x1 = const STR *, x2 = how many): that many values of text
tb_texts:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 2f
    mov x0, x19
    ldp x1, x2, [x20]
    bl tb_set_text
    add x19, x19, #DV_SIZE
    add x20, x20, #16
    sub x21, x21, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

#define DBC_SIZE 128                // an item of tb_rows_read with 5 columns: the row's number, and the values from 8 on

// tb_comments_clear(x0 = TB_CTX *tc, x1 = const STR *issue_id): the rows of its comments go. 0 or NOT_MINE
tb_comments_clear:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = VEC of the rows
    mov x19, x0
    add x2, sp, #48
    mov x3, #TR_C_ISSUE
    mov x4, #TR_COMMENTS
    mov x5, #5
    bl tb_rows_read
    cbnz x0, 9f
    ldp x20, x21, [sp, #48]
1:  cbz x21, 8f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_ISSUE)]
    add x2, x20, #(8 + 1 * DV_SIZE)
    ldr x3, [x20]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_CREATED)]
    add x2, x20, #(8 + 4 * DV_SIZE)
    ldr x3, [x20]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    ldr x2, [x20]
    bl SYM(table_drop)
    cbnz x0, 9f
    add x20, x20, #DBC_SIZE
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tb_relations_clear(x0 = TB_CTX *tc, x1 = const STR *issue_id): the rows of its labels and of its links go. 0 or NOT_MINE
tb_relations_clear:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = VEC of the rows
    mov x19, x0
    mov x22, x1
    add x2, sp, #48
    bl tb_labels_read
    cbnz x0, 9f
    ldp x20, x21, [sp, #48]
1:  cbz x21, 2f
    mov x0, x19
    ldr x1, [x20, #DBL_ROWID]
    add x2, x20, #DBL_VALS
    bl tb_label_drop
    cbnz x0, 9f
    add x20, x20, #DBL_SIZE
    sub x21, x21, #1
    b 1b
2:  mov x0, x19
    mov x1, x22
    add x2, sp, #48
    bl tb_deps_read
    cbnz x0, 9f
    ldp x20, x21, [sp, #48]
3:  cbz x21, 8f
    mov x0, x19
    ldr x1, [x20, #DBD_ROWID]
    add x2, x20, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, 9f
    add x20, x20, #DBD_SIZE
    sub x21, x21, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tb_link_put(x0 = TB_CTX *tc, x1 = const STR link[7]): a row of `dependencies`, its columns as they are. 0 or NOT_MINE
tb_link_put:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..199] = DB_VAL[7], [sp, #200..215] = STR record, [sp, #216] = the row's number
    mov x19, x0
    add x0, sp, #32
    mov x2, #7
    bl tb_texts
    add x0, sp, #32
    mov x1, #7
    add x2, sp, #200
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    add x2, sp, #216
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x20, [sp, #216]
    add x20, x20, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    mov x2, x20
    add x3, sp, #200
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    add x2, sp, #32
    mov x3, x20
    mov x4, #1
    bl tb_dep_indexes
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// tb_seq_raise(x0 = TB_CTX *tc, x1 = name, x2 = its length, x3 = number): sqlite_sequence says at least that number. 0 or NOT_MINE
tb_seq_raise:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..79] = { name, its row, its number }, [sp, #80] = the last row, [sp, #88..135] = DB_VAL[2], [sp, #136..151] = STR record
    mov x19, x0
    mov x20, x3
    stp x1, x2, [sp, #48]
    stp xzr, xzr, [sp, #64]
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    ADDR x2, tb_seq_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cbz x9, 1f
    ldr x10, [sp, #72]
    cmp x10, x20
    b.ge 8f
1:  add x0, sp, #88
    ldp x1, x2, [sp, #48]
    bl tb_set_text
    add x0, sp, #(88 + DV_SIZE)
    mov x1, x20
    bl tb_set_int
    add x0, sp, #88
    mov x1, #2
    add x2, sp, #136
    bl SYM(record_make)
    ldr x9, [sp, #64]
    cbnz x9, 2f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    add x2, sp, #80
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    add x9, x9, #1
2:  ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_SEQUENCE)]
    mov x2, x9
    add x3, sp, #136
    bl SYM(table_put)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// tb_comment_import(x0 = TB_CTX *tc, x1 = const IMPORT_COMMENT *): a comment with the number that it has, if that one is above 0 and free,
// and with the next one otherwise. 0 or NOT_MINE
tb_comment_import:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..167] = DB_VAL[5], [sp, #168..183] = STR record, [sp, #184..207] = DB_ROW, [sp, #208] = a number
    mov x19, x0
    mov x20, x1
    ldr x21, [x20, #IWC_NUMBER]
    cmp x21, #0
    b.le 1f
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    mov x2, x21
    add x3, sp, #184
    bl SYM(tree_seek)
    tbnz x0, #63, 9f
    cbz x0, 1f                      // another one has it
    mov x0, x19
    ADDR x1, tb_s_comments
    mov x2, #8
    mov x3, x21
    bl tb_seq_raise
    cbnz x0, 9f
    b 2f
1:  mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    ADDR x2, tb_s_comments
    mov x3, #8
    add x4, sp, #208
    bl tb_next_seq
    cbnz x0, 9f
    ldr x21, [sp, #208]
2:  add x0, sp, #48
    bl tb_set_null
    add x0, sp, #(48 + DV_SIZE)
    add x1, x20, #IWC_TEXTS
    mov x2, #4
    bl tb_texts
    add x0, sp, #48
    mov x1, #5
    add x2, sp, #168
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_COMMENTS)]
    mov x2, x21
    add x3, sp, #168
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_ISSUE)]
    add x2, sp, #(48 + 1 * DV_SIZE)
    mov x3, x21
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_C_CREATED)]
    add x2, sp, #(48 + 4 * DV_SIZE)
    mov x3, x21
    mov x4, #1
    bl tb_idx1
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// tb_import_row(x0 = TB_CTX *tc, x1 = const IMPORT_ROW *): an issue with its labels, links and comments. 0 or NOT_MINE
tb_import_row:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR record, [sp, #80] = the row's number, [sp, #88] = how many, [sp, #96..119] = DB_ROW
    mov x19, x0
    mov x20, x1
    ldr w9, [x20, #IW_KIND]
    cmp w9, #IW_NOTHING
    b.eq 88f
    cmp w9, #IW_COMMENTS
    b.eq 7f
    ldr x21, [x20, #IW_VALS]
    cmp w9, #IW_NEW
    b.eq 2f

    // In place: the row keeps its number, and source_repo_path if it has one
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    add x2, x20, #IW_ID
    add x3, sp, #80
    add x4, sp, #88
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #88]
    cmp x9, #1
    b.ne 9f
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #80]
    add x3, sp, #96
    bl SYM(tree_seek)
    cbnz x0, 9f
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, sp, #96
    mov x1, x22
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [x22, #(36 * DV_SIZE + DV_TYPE)]
    cbz x9, 1f                      // NULL
    add x0, x21, #(36 * DV_SIZE)
    add x1, x22, #(36 * DV_SIZE)
    bl tb_copy_val
1:  ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x22
    ldr x3, [sp, #80]
    mov x4, #0
    bl tb_issue_indexes
    cbnz x0, 9f
    b 3f

2:  mov x0, x19
    add x1, x20, #IW_ID
    bl tb_id_is_new
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    add x2, sp, #80
    bl SYM(table_last)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    add x9, x9, #1
    str x9, [sp, #80]

3:  ldr x9, [x21, #(21 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 31f
    mov x0, x19                     // nor a second one with its external_ref
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_EXTREF)]
    add x2, x21, #(21 * DV_SIZE + DV_PTR)
    mov x3, #0
    add x4, sp, #88
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #88]
    cbnz x9, 9f
31: mov x0, x21
    mov x1, #ISSUE_COLS
    add x2, sp, #64
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #80]
    add x3, sp, #64
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x21
    ldr x3, [sp, #80]
    mov x4, #1
    bl tb_issue_indexes
    cbnz x0, 9f

    // Its labels and links: all of them go, and the file's come. Also where the issue is new: somebody may have deleted it here, and left these
    mov x0, x19
    add x1, x20, #IW_ID
    bl tb_relations_clear
    cbnz x0, 9f
    ldp x23, x24, [x20, #IW_LABELS]
5:  cbz x24, 55f
    mov x0, x19
    add x1, x20, #IW_ID
    mov x2, x23
    bl tb_label_put
    cbnz x0, 9f
    add x23, x23, #16
    sub x24, x24, #1
    b 5b
55: ldp x23, x24, [x20, #IW_LINKS]
6:  cbz x24, 65f
    mov x0, x19
    mov x1, x23
    bl tb_link_put
    cbnz x0, 9f
    add x23, x23, #IWL_SIZE
    sub x24, x24, #1
    b 6b
65:
7:  mov x0, x19                     // clear target comments (also covers repeat IW_IN_PLACE for same target)
    add x1, x20, #IW_ID
    bl tb_comments_clear
    cbnz x0, 9f
    ldp x23, x24, [x20, #IW_CMTS]
85: cbz x24, 88f
    mov x0, x19
    mov x1, x23
    bl tb_comment_import
    cbnz x0, 9f
    add x23, x23, #IWC_SIZE
    sub x24, x24, #1
    b 85b
88: ldr x2, [x20, #IW_AUDIT]
    cbz x2, 89f
    mov x0, x19
    add x1, x20, #IW_ID
    bl tb_audit_put
    b 10f
89: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// A row of a table whose first column is its key
#define KR_ROWID  0
#define KR_KEY    8                 // STR
#define KR_SECOND 24                // STR: the second column, if it is a text
#define KR_SIZE   48

// tb_keyed_cb(x0 = const DB_ROW *row, x1 = VEC * of KR_*)
tb_keyed_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2]
    mov x19, x0
    mov x20, x1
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
    mov x0, x20
    mov x1, #KR_SIZE
    bl tb_vec_push
    mov x20, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #KR_ROWID]
    add x0, sp, #(32 + DV_PTR)
    add x1, x20, #KR_KEY
    bl tb_dup_str
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_SIZE + DV_PTR)
    add x1, x20, #KR_SECOND
    bl tb_dup_str
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tb_keyed_read(x0 = TB_CTX *tc, x1 = the table's place in TB_ROOTS, x2 = VEC *out of KR_*): all its rows. 0 or NOT_MINE
tb_keyed_read:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    str xzr, [x21, #V_CAP]
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    add x9, x19, #TC_ROOTS
    ldr w1, [x9, x20]
    ADDR x2, tb_keyed_cb
    mov x3, x21
    bl SYM(tree_walk)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_keyed_drop(x0 = TB_CTX *tc, x1 = the table's place, x2 = its index's, x3 = const KR *): the row goes. 0 or NOT_MINE
tb_keyed_drop:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40..63] = DB_VAL
    mov x19, x0
    mov x20, x3
    add x9, x19, #TC_ROOTS
    ldr w21, [x9, x1]
    ldr w10, [x9, x2]
    str x10, [sp, #64]
    add x0, sp, #40
    ldp x1, x2, [x20, #KR_KEY]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr x1, [sp, #64]
    add x2, sp, #40
    ldr x3, [x20, #KR_ROWID]
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    mov w1, w21
    ldr x2, [x20, #KR_ROWID]
    bl SYM(table_drop)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tb_keyed_clear(x0 = TB_CTX *tc, x1 = the table's place, x2 = its index's): all rows go. 0 or NOT_MINE
tb_keyed_clear:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56..87] = VEC of KR_*
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x2, sp, #56
    bl tb_keyed_read
    cbnz x0, 9f
    ldp x22, x23, [sp, #56]
1:  cbz x23, 9f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl tb_keyed_drop
    cbnz x0, 9f
    add x22, x22, #KR_SIZE
    sub x23, x23, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tb_plan_pair(x0 = pairs of STR, x1 = how many, x2 = const STR *key, x3 = uint64_t *hint) -> the pair with that key, or 0. The search begins
// at *hint, and *hint is the next one's place behind it: rows mostly come in the pairs' order
tb_plan_pair:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x23, [x22]                  // the place
    mov x24, x20                    // how many are left
1:  cbz x24, 7f
    cmp x23, x20
    csel x23, x23, xzr, lo
    add x0, x19, x23, lsl #5
    mov x1, x21
    bl tb_str_eq_str
    cbnz x0, 2f
    add x23, x23, #1
    sub x24, x24, #1
    b 1b
2:  add x9, x23, #1
    str x9, [x22]
    add x0, x19, x23, lsl #5
    b 8f
7:  mov x0, #0
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

#define DBE_SIZE 80                 // an item of tb_rows_read with 3 columns

// tb_certificate_other(x0 = TB_CTX *tc, x1 = const STR pair[2], an id and a hash): its row of `export_hashes` goes if it has another hash
tb_certificate_other:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = VEC of the rows, [sp, #80..127] = KR_*
    mov x19, x0
    mov x20, x1
    add x2, sp, #48
    mov x3, #TR_EH_AUTO
    mov x4, #TR_EXPORT_HASHES
    mov x5, #3
    bl tb_rows_read
    cbnz x0, 9f
    ldp x21, x22, [sp, #48]
1:  cbz x22, 8f
    add x0, x21, #(8 + DV_SIZE + DV_PTR)
    add x1, x20, #KV_VAL
    bl tb_str_eq_str
    cbnz x0, 2f
    ldr x9, [x21]
    str x9, [sp, #(80 + KR_ROWID)]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #(80 + KR_KEY)]
    mov x0, x19
    mov x1, #TR_EXPORT_HASHES
    mov x2, #TR_EH_AUTO
    add x3, sp, #80
    bl tb_keyed_drop
    cbnz x0, 9f
2:  add x21, x21, #DBE_SIZE
    sub x22, x22, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// tb_certificates(x0 = TB_CTX *tc, x1 = const IMPORT_PLAN *): the rows of `export_hashes`. 0 or NOT_MINE.
// Where a line was new or newer all rows have gone before. Else a row that stays right stays as it is, another hash comes as a new row, and the
// rows of what the file doesn't certify go last. In a merge these go first, and with them the row of each issue that it writes.
tb_certificates:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = hint, [sp, #72..103] = VEC of KR_*, [sp, #104] = is there a row with another hash
    mov x19, x0
    mov x20, x1
    str xzr, [sp, #64]
    str xzr, [sp, #104]
    ldr x9, [x20, #IP_ONLY_SKIPS]
    cbz x9, 4f
    mov x1, #TR_EXPORT_HASHES
    add x2, sp, #72
    bl tb_keyed_read
    cbnz x0, 9f
    ldp x21, x22, [sp, #72]
1:  cbz x22, 4f                     // is there one with another hash?
    ldr x9, [x20, #IP_ONLY_SKIPS]
    cmp x9, #2
    b.ne 11f
    mov x0, x20                     // a merge has dropped those of all that it writes, whatever they say
    add x1, x21, #KR_KEY
    bl tb_plan_writes
    cbnz x0, 12f
11: ldp x0, x1, [x20, #IP_CERTS]
    add x2, x21, #KR_KEY
    add x3, sp, #64
    bl tb_plan_pair
    cbz x0, 2f
    add x0, x0, #KV_VAL
    add x1, x21, #KR_SECOND
    bl tb_str_eq_str
    cbnz x0, 3f
    mov x9, #1
    str x9, [sp, #104]
    b 3f
2:  ldr x9, [x20, #IP_ONLY_SKIPS]
    cmp x9, #2
    b.ne 21f
12: mov x0, x19                     // and a whole export begins with what the file no longer has
    mov x1, #TR_EXPORT_HASHES
    mov x2, #TR_EH_AUTO
    mov x3, x21
    bl tb_keyed_drop
    cbnz x0, 9f
    b 3f
21: mov x9, #1                      // not certified: later
    str x9, [x21, #(KR_SIZE - 8)]
3:  add x21, x21, #KR_SIZE
    sub x22, x22, #1
    b 1b
4:  ldp x23, x24, [x20, #IP_CERTS]
5:  cbz x24, 6f
    ldr x9, [sp, #104]
    cbz x9, 55f
    mov x0, x19
    mov x1, x23
    bl tb_certificate_other         // one goes and comes before the next: that is what gives the new rows their numbers
    cbnz x0, 9f
55: mov x0, x19
    mov x1, x23
    add x2, x23, #KV_VAL
    bl tb_export_hash_upsert
    cbnz x0, 9f
    add x23, x23, #KV_SIZE
    sub x24, x24, #1
    b 5b
6:  ldr x9, [x20, #IP_ONLY_SKIPS]
    cbz x9, 8f
    ldp x21, x22, [sp, #72]
7:  cbz x22, 8f
    ldr x9, [x21, #(KR_SIZE - 8)]
    cbz x9, 75f
    mov x0, x19
    mov x1, #TR_EXPORT_HASHES
    mov x2, #TR_EH_AUTO
    mov x3, x21
    bl tb_keyed_drop
    cbnz x0, 9f
75: add x21, x21, #KR_SIZE
    sub x22, x22, #1
    b 7b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// tb_link_end_cb(x0 = const DB_ROW *, x1 = VEC * of KR_*): a link's row and what it leads to, unless that is another tracker's
tb_link_end_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2]
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    bl SYM(id_like_external)
    cbnz x0, 8f
    mov x0, x20
    mov x1, #KR_SIZE
    bl tb_vec_push
    mov x20, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #KR_ROWID]
    add x0, sp, #(32 + DV_SIZE + DV_PTR)
    add x1, x20, #KR_KEY
    bl tb_dup_str
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tb_plan_writes(x0 = const IMPORT_PLAN *, x1 = const STR *id) -> 1 where that issue is in IP_ROWS
tb_plan_writes:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x1
    ldp x19, x20, [x0, #IP_ROWS]
    mov x0, #0
1:  cbz x20, 9f
    add x0, x19, #IW_ID
    mov x1, x21
    bl tb_str_eq_str
    cbnz x0, 9f
    add x19, x19, #IW_SIZE
    sub x20, x20, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_links_prune(x0 = TB_CTX *tc, x1 = uint64_t *how_many, x2 = const IMPORT_PLAN *): the links to what isn't an issue here go. 0 or NOT_MINE
tb_links_prune:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = VEC of KR_*, [sp, #80] = how many, [sp, #88..111] = DB_ROW, [sp, #112..279] = DB_VAL[7], [sp, #280] = the plan
    str x2, [sp, #280]
    mov x19, x0
    mov x22, x1
    str xzr, [x22]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ADDR x2, tb_link_end_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldp x20, x21, [sp, #48]
1:  cbz x21, 8f
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    add x2, x20, #KR_KEY
    mov x3, #0
    add x4, sp, #80
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cbnz x9, 2f
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DEPS)]
    ldr x2, [x20, #KR_ROWID]
    add x3, sp, #88
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #88
    add x1, sp, #112
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, sp, #112
    mov x1, #7
    bl tb_dup_vals
    ldr x0, [sp, #280]
    ldr x9, [x0, #IP_KEEPS]
    cbz x9, 3f
    add x1, sp, #(112 + DV_PTR)
    bl tb_plan_writes
    cbz x0, 2f
3:  mov x0, x19
    ldr x1, [x20, #KR_ROWID]
    add x2, sp, #112
    bl tb_dep_drop
    cbnz x0, 9f
    ldr x9, [x22]
    add x9, x9, #1
    str x9, [x22]
2:  add x20, x20, #KR_SIZE
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// tb_counters(x0 = TB_CTX *tc, x1 = const IMPORT_PLAN *): `child_counters` anew. 0 or NOT_MINE
tb_counters:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] = DB_VAL[2], [sp, #96..111] = STR record
    mov x19, x0
    ldp x20, x21, [x1, #IP_COUNTERS]
    mov x1, #TR_CHILD_COUNTERS
    mov x2, #TR_CC_AUTO
    bl tb_keyed_clear
    cbnz x0, 9f
    mov x22, #1
1:  cbz x21, 8f
    add x0, sp, #48
    ldp x1, x2, [x20]
    bl tb_set_text
    add x0, sp, #(48 + DV_SIZE)
    ldr x1, [x20, #16]
    bl tb_set_int
    add x0, sp, #48
    mov x1, #2
    add x2, sp, #96
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    mov x2, x22
    add x3, sp, #96
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CC_AUTO)]
    add x2, sp, #48
    mov x3, x22
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    add x20, x20, #KV_SIZE
    add x22, x22, #1
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tb_meta_pairs(x0 = TB_CTX *tc, x1 = pairs of STR, x2 = how many): keys of `metadata` and their values. A pointer of 0 takes the row away
tb_meta_pairs:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 8f
    mov x0, x19
    ldp x1, x2, [x20, #KV_KEY]
    ldp x3, x4, [x20, #KV_VAL]
    cbz x3, 2f
    bl tb_meta_upsert
    b 3f
2:  bl tb_meta_delete
3:  cbnz x0, 9f
    add x20, x20, #KV_SIZE
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_compacted(x0 = TB_CTX *tc, x1 = const IMPORT_PLAN *): behind `sync --import-only` br packs the database, if a line was new or newer or one
// of the two caches has a row. The packing shows in the number of the schema in the first page, which `metadata` repeats. 0 or NOT_MINE
tb_compacted:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = VEC of KR_*, [sp, #80..99] = digits
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #IP_PACKED]
    cbz x9, 8f
    ldr x9, [x20, #IP_ONLY_SKIPS]
    cbz x9, 1f
    ldr x9, [x20, #IP_NCOUNTERS]
    cbnz x9, 1f
    mov x0, x19
    mov x1, #TR_BLOCKED
    add x2, sp, #48
    bl tb_keyed_read
    cbnz x0, 9f
    ldr x9, [sp, #(48 + V_N)]
    cbz x9, 8f
1:  ADDR x9, SYM(g_keep)
    mov x10, #KEEP_PACKED
    str x10, [x9]
    ldr x0, [x19, #TC_PAGER]
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 9f
    ldr w21, [x0, #40]              // big-endian
    rev w21, w21
    add w21, w21, #1
    rev w9, w21
    str w9, [x0, #40]
    mov x0, #(tb_mv_witness_len + 16)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, tb_mv_witness
    mov x2, #0
    mov x3, #tb_mv_witness_len
2:  ldrb w9, [x1, x2]
    strb w9, [x22, x2]
    add x2, x2, #1
    cmp x2, x3
    b.lo 2b
    add x4, sp, #100                // the number, from its end
    mov w10, #10
3:  udiv w9, w21, w10
    msub w11, w9, w10, w21
    add w11, w11, #'0'
    sub x4, x4, #1
    strb w11, [x4]
    mov w21, w9
    cbnz w21, 3b
    add x5, sp, #100
4:  ldrb w9, [x4]
    strb w9, [x22, x2]
    add x4, x4, #1
    add x2, x2, #1
    cmp x4, x5
    b.lo 4b
    mov x4, x2
    mov x0, x19
    ADDR x1, tb_mk_witness
    mov x2, #tb_mk_witness_len
    mov x3, x22
    bl tb_meta_upsert
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t change_metadata(CHANGE *change, const STR *key, const STR *value): this row of metadata, new or in place of the old one. 0 or NOT_MINE
FN(change_metadata)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = TB_CTX *
    mov x19, x1
    mov x20, x2
    add x1, sp, #32
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x0, [sp, #32]
    ldp x1, x2, [x19]
    ldp x3, x4, [x20]
    bl tb_meta_upsert
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(change_metadata)

// int64_t change_waits_anew(CHANGE *change): `br` makes blocked_issues_cache anew at the command's end, though perhaps no issue changes. 0 or NOT_MINE
FN(change_waits_anew)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ADDR x9, SYM(tb_touched)
    ldr x10, [x9, #BS_WHOLE]
    cbnz x10, 8f
    bl tb_whole
    add x1, sp, #16
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x0, [sp, #16]
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_stale
    mov x4, #5
    bl tb_meta_upsert
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret
END(change_waits_anew)

// uint64_t change_is_anew(void): 1 once this command makes that whole table anew
FN(change_is_anew)
    ADDR x9, SYM(tb_touched)
    ldr x0, [x9, #BS_WHOLE]
    ret
END(change_is_anew)

// int64_t change_import(CHANGE *change, IMPORT_PLAN *plan): what an import changes, row by row and in br's order, so that the rows have the
// numbers that br gives them. No events, and nothing is dirty for it. 0 or NOT_MINE. In a merge (IP_ONLY_SKIPS 2) 1: a foreign key doesn't hold
FN(change_import)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56] = TB_CTX *
    mov x20, x1
    add x1, sp, #56
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x19, [sp, #56]

    // The comments of all that is replaced go first: a number can move from one issue to another, whatever the lines' order
    ldp x21, x22, [x20, #IP_ROWS]
1:  cbz x22, 2f
    ldr w9, [x21, #IW_KIND]
    cmp w9, #IW_IN_PLACE
    b.eq 10f
    cmp w9, #IW_NEW
    b.ne 11f
10: mov x0, x19
    add x1, x21, #IW_ID
    bl tb_comments_clear
    cbnz x0, 9f
11: add x21, x21, #IW_SIZE
    sub x22, x22, #1
    b 1b
2:  ldr x9, [x20, #IP_ONLY_SKIPS]
    cbnz x9, 3f
    mov x0, x19
    mov x1, #TR_EXPORT_HASHES
    mov x2, #TR_EH_AUTO
    bl tb_keyed_clear
    cbnz x0, 9f

3:  ldp x21, x22, [x20, #IP_ROWS]
4:  cbz x22, 5f
    mov x0, x19
    mov x1, x21
    bl tb_import_row
    cbnz x0, 9f
    add x21, x21, #IW_SIZE
    sub x22, x22, #1
    b 4b

5:  mov x0, x19
    mov x1, x20
    bl tb_certificates
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [x20, #IP_BEFORE]
    bl tb_meta_pairs
    cbnz x0, 9f
    str xzr, [x20, #IP_PRUNED]
    ldr x9, [x20, #IP_KEEPS]
    cmp x9, #1
    b.eq 6f
    mov x0, x19
    add x1, x20, #IP_PRUNED
    mov x2, x20
    bl tb_links_prune
    cbnz x0, 9f

6:  mov x0, x19
    mov x1, #0
    bl tb_blocked_cache_rebuild
    cbnz x0, 9f
    ldr x9, [x20, #IP_ONLY_SKIPS]
    cmp x9, #2
    b.ne 61f
    ADDR x9, SYM(tb_lost_waits)          // in a merge br's foreign keys are on
    ldr x9, [x9]
    cbz x9, 61f
    mov x0, #1
    b 10f
61: mov x0, x19
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_dot               // not a pointer of 0: the text is empty
    mov x4, #0
    bl tb_meta_upsert
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl tb_counters
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [x20, #IP_BEHIND]
    bl tb_meta_pairs
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl tb_compacted
    cbz x0, 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(change_import)

// ============================================================================
// Section 8: Full Export (change_all, change_done_all — fta-fyk.3.6)
// ============================================================================

// TB_ALL_CTX (80 bytes) for change_all index walk
#define TAC_TC      0       // TB_CTX *
#define TAC_DAYS    8       // uint64_t retention_days
#define TAC_VALS    16      // DB_VAL * reusable vals[39] buffer
#define TAC_VEC     24      // VEC of const ISSUE * (32 bytes: 24..55)
#define TAC_PREV    56      // STR prev_id (16 bytes: 56..71)
#define TAC_SIZE    80

// tb_tomb_expired(x0 = const DATE *deleted_at, x1 = uint64_t days, x2 = const DATE *now) -> x0 (1 expired, 0 keep).
// Exact match of beads_rust::model::tombstone_expired_at (clamped to 365_000 days, strict as_of > expiration_time).
tb_tomb_expired:
    cbz x1, 9f
    movz x9, #0x91c8
    movk x9, #0x0005, lsl #16       // 365_000
    cmp x1, x9
    csel x1, x9, x1, hi
    movz x9, #0x5180
    movk x9, #1, lsl #16            // 86_400
    mul x9, x1, x9                  // delta_sec (<= 31_536_000_000)
    ldr x10, [x0]                   // deleted_at.sec
    adds x10, x10, x9               // expiration_sec
    b.vs 9f                         // signed overflow -> retain
    ldr x11, [x2]                   // now.sec
    cmp x11, x10
    b.gt 8f
    b.lt 9f
    ldr w12, [x2, #8]               // now.ns
    ldr w13, [x0, #8]               // deleted_at.ns
    cmp w12, w13
    b.hi 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// tb_word(x0 = DB_VAL *, x1 = 1 a status, 0 an issue type) -> 0, or NOT_MINE if it is no UTF-8 text. As br reads the two: in small letters, all of Unicode, and
// `inprogress` is in_progress. A new text only where that changes something
tb_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x19, #DV_PTR]
    cbz x1, 8f
    bl SYM(k_utf8)
    cbz x0, 9f
    ldp x9, x10, [x19, #DV_PTR]
    cmp x10, #10                    // as long as inprogress
    b.eq 3f
    add x10, x9, x10
1:  ldrb w11, [x9], #1
    sub w12, w11, #'A'
    cmp w12, #26
    b.lo 3f
    cmp w11, #0x80
    b.hs 3f
    cmp x9, x10
    b.ne 1b
    b 8f
3:  ldp x0, x1, [x19, #DV_PTR]
    add x2, sp, #32
    cbz x20, 4f
    bl SYM(policy_norm_status)
    b 5f
4:  bl SYM(policy_uni_lower)
5:  ldp x9, x10, [sp, #32]
    stp x9, x10, [x19, #DV_PTR]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tb_opt_date_ok(x0 = const DB_VAL *v) -> x0 (1 if NULL or TEXT, else 0). Leaf.
tb_opt_date_ok:
    ldr x9, [x0, #DV_TYPE]
    cbz x9, 1f
    cmp x9, #DB_VAL_TEXT
    cset x0, eq
    ret
1:  mov x0, #1
    ret

// tb_all_walk_cb(x0 = const DB_ROW *idx_row, x1 = TB_ALL_CTX *ctx) -> 0 or NOT_MINE.
// Walks sqlite_autoindex_issues_1 in ascending id order; hydrates exportable non-wisp, non-expired issues.
tb_all_walk_cb:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..127]  = DB_VAL idx_vals[2] (48B)
    // [sp, #128]      = ncols
    // [sp, #136..159] = DB_ROW issue_row (24B)
    // [sp, #160..175] = DATE del_date
    // [sp, #176..191] = STR idx_id
    mov x19, x1                     // TB_ALL_CTX *
    ldr x20, [x19, #TAC_TC]         // TB_CTX *

    add x1, sp, #80
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    add x3, sp, #128
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x9, [sp, #128]
    cmp x9, #2
    b.ne 99f
    ldr x9, [sp, #(80 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [sp, #(80 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 99f

    ldp x21, x22, [sp, #(80 + 0 * DV_SIZE + DV_PTR)]  // id.p, id.n
    cbz x22, 99f
    stp x21, x22, [sp, #176]
    ldr x23, [sp, #(80 + 1 * DV_SIZE + DV_INT)]       // rowid

    // Verify strictly ascending id order
    ldr x9, [x19, #(TAC_PREV + 8)]
    cbz x9, 1f
    add x0, x19, #TAC_PREV
    add x1, sp, #176
    bl SYM(k_compare)
    tbz x0, #63, 99f
1:  add x0, sp, #176
    add x1, x19, #TAC_PREV
    bl tb_dup_str

    // SQL `id NOT LIKE '%-wisp-%'` (ASCII case-insensitive)
    mov x0, x21
    mov x1, x22
    ADDR x2, tb_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 80f                    // skip wisp

    // Seek TR_ISSUES at rowid and decode 39 columns into reusable buffer
    add x0, x20, #TC_VIEW
    ldr w1, [x20, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x23
    add x3, sp, #136
    bl SYM(tree_seek)
    cbnz x0, 99f
    ldr x24, [x19, #TAC_VALS]       // DB_VAL vals[39]
    mov x9, #0
2:  str xzr, [x24, x9]
    add x9, x9, #8
    cmp x9, #(ISSUE_COLS * DV_SIZE)
    b.lo 2b
    add x0, sp, #136
    mov x1, x24
    mov x2, #ISSUE_COLS
    add x3, sp, #128
    bl SYM(record_decode)
    cbnz x0, 99f
    ldr x9, [sp, #128]
    cmp x9, #ISSUE_COLS
    b.hi 99f

    // Verify row's id matches index id
    ldr x9, [x24, #(0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    add x0, x24, #(0 * DV_SIZE + DV_PTR)
    add x1, sp, #176
    bl tb_str_eq_str
    cbz x0, 99f

    // Exclude ephemeral issues (col 33 != 0)
    ldr x9, [x24, #(33 * DV_SIZE + DV_TYPE)]
    cbz x9, 3f                      // NULL -> 0
    cmp x9, #DB_VAL_INT
    b.ne 99f
    ldr x9, [x24, #(33 * DV_SIZE + DV_INT)]
    cbnz x9, 80f                    // skip ephemeral wisp

3:  // Validate status (col 7) and issue_type (col 9)
    add x0, x24, #(7 * DV_SIZE)
    mov x1, #1
    bl tb_word
    cbnz x0, 99f
    ldp x25, x26, [x24, #(7 * DV_SIZE + DV_PTR)]      // status.p, status.n
    add x0, x24, #(9 * DV_SIZE)
    mov x1, #0
    bl tb_word
    cbnz x0, 99f

    // Tombstone expiration check (col 24 deleted_at vs retention_days)
    cmp x26, #9
    b.ne 5f
    mov x0, x25
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 5f
    ldr x25, [x19, #TAC_DAYS]
    cbz x25, 6f                     // retention disabled -> keep
    ldr x9, [x24, #(24 * DV_SIZE + DV_TYPE)]
    cbz x9, 6f                      // NULL deleted_at -> keep
    cmp x9, #DB_VAL_TEXT
    b.ne 47f
    ldr x9, [x24, #(24 * DV_SIZE + DV_LEN)]
    cbz x9, 6f                      // empty deleted_at -> keep
47: add x0, x24, #(24 * DV_SIZE)
    add x1, sp, #160
    bl SYM(row_date_of)
    cbnz x0, 99f
    add x0, sp, #160
    mov x1, x25
    ldr x2, [x20, #TC_CH]
    add x2, x2, #CH_NOW
    bl tb_tomb_expired
    cbnz x0, 80f                    // expired tombstone -> skip!
    b 6f

5:  // If status == "closed", closed_at (col 16) must be non-empty TEXT (else br omits it while export_line falls back)
    cmp x26, #6
    b.ne 6f
    mov x0, x25
    ADDR x1, tb_s_closed
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 6f
    ldr x9, [x24, #(16 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [x24, #(16 * DV_SIZE + DV_LEN)]
    cbz x9, 99f

6:  // Strict column-type checks so export_line matches br byte for byte
    // priority (col 8) must be INT; original_size (col 31) and compaction_level (col 28) INT or NULL
    ldr x9, [x24, #(8 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 99f
    ldr x9, [x24, #(31 * DV_SIZE + DV_TYPE)]
    cbz x9, 60f
    cmp x9, #DB_VAL_INT
    b.ne 99f
60: ldr x9, [x24, #(28 * DV_SIZE + DV_TYPE)]
    cbz x9, 61f
    cmp x9, #DB_VAL_INT
    b.ne 99f
61: // source_repo (col 23) must be non-empty TEXT
    ldr x9, [x24, #(23 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [x24, #(23 * DV_SIZE + DV_LEN)]
    cbz x9, 99f
    // external_ref (col 21): empty TEXT "" is emitted by br as "", omitted by EF_TEXT -> NOT_MINE
    ldr x9, [x24, #(21 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 62f
    ldr x9, [x24, #(21 * DV_SIZE + DV_LEN)]
    cbz x9, 99f
62: // Optional dates (cols 16, 19, 20, 24, 29) must be NULL or TEXT
    add x0, x24, #(16 * DV_SIZE)
    bl tb_opt_date_ok
    cbz x0, 99f
    add x0, x24, #(19 * DV_SIZE)
    bl tb_opt_date_ok
    cbz x0, 99f
    add x0, x24, #(20 * DV_SIZE)
    bl tb_opt_date_ok
    cbz x0, 99f
    add x0, x24, #(24 * DV_SIZE)
    bl tb_opt_date_ok
    cbz x0, 99f
    add x0, x24, #(29 * DV_SIZE)
    bl tb_opt_date_ok
    cbz x0, 99f

    // Allocate ISSUE and hydrate all fields + labels + deps + comments
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // ISSUE *iss
    mov x0, x20                     // tc
    mov x1, x23                     // rowid
    mov x2, x24                     // vals39
    mov x3, x25                     // iss
    mov x4, #0                      // hash_out
    bl tb_fill_issue_from_vals
    cbnz x0, 99f

    // Append iss pointer to ctx->issues
    add x0, x19, #TAC_VEC
    mov x1, #8
    bl tb_vec_push
    str x25, [x0]

80: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// int64_t change_all(CHANGE *change, uint64_t days, ISSUES *out)
// Walks sqlite_autoindex_issues_1 on the live pager view, hydrates every exportable issue
// (leaving out wisps and tombstones past `days`), and stores sorted pointers in *out. 0 or NOT_MINE.
FN(change_all)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]       = TB_CTX *tc
    // [sp, #64..143]  = TB_ALL_CTX (80B)
    mov x19, x0                     // change
    mov x20, x1                     // days
    mov x21, x2                     // out
    cbz x19, 9f
    cbz x21, 9f
    stp xzr, xzr, [x21]

    mov x0, x19
    add x1, sp, #48
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x22, [sp, #48]              // tc
    mov x0, x22
    bl tb_sync_view

    // Zero TB_ALL_CTX and allocate reusable vals[39] buffer
    add x9, sp, #64
    stp xzr, xzr, [x9]
    stp xzr, xzr, [x9, #16]
    stp xzr, xzr, [x9, #32]
    stp xzr, xzr, [x9, #48]
    stp xzr, xzr, [x9, #64]
    str x22, [x9, #TAC_TC]
    str x20, [x9, #TAC_DAYS]
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [sp, #(64 + TAC_VALS)]

    add x0, x22, #TC_VIEW
    ldr w1, [x22, #(TC_ROOTS + TR_I_ID)]
    ADDR x2, tb_all_walk_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f

    ldp x9, x10, [sp, #(64 + TAC_VEC)]
    stp x9, x10, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(change_all)

// tb_issues_find(x0 = const ISSUES *all, x1 = const STR *id) -> x0 (index >= 0, or -1 if absent).
// Binary search over sorted all->p[0..all->n).
tb_issues_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x22, [x0]              // ptrs, hi = n
    mov x20, x1                     // id
    mov x21, #0                     // lo = 0
1:  cmp x21, x22
    b.hs 8f
    add x23, x21, x22
    lsr x23, x23, #1                // mid
    ldr x0, [x19, x23, lsl #3]      // &all->p[mid]->I_ID (offset 0)
    mov x1, x20
    bl SYM(k_compare)
    cbz x0, 7f
    tbz x0, #63, 2f
    add x21, x23, #1                // mid < id -> lo = mid + 1
    b 1b
2:  mov x22, x23                    // mid > id -> hi = mid
    b 1b
7:  mov x0, x23
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tb_dirty_ok_excluded(x0 = TB_CTX *tc, x1 = const STR *id) -> x0 (0 if excluded wisp or tombstone in issues, else NOT_MINE).
// Matches beads_rust finalize_export_under_authority: dirty rows must be exported, skipped expired tombstones, or wisps.
tb_dirty_ok_excluded:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]  = { rowid, count }
    // [sp, #48..71]  = DB_ROW (24B)
    // [sp, #72..95]  = DB_VAL (24B)
    mov x19, x0                     // tc
    mov x20, x1                     // id
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x20
    add x3, sp, #32
    add x4, sp, #40
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cmp x9, #1
    b.ne 9f                         // orphan dirty row (issue missing) -> br fails remaining_dirty_rows!

    // Case-sensitive "-wisp-" in id -> intentionally excluded
    ldp x0, x1, [x20]
    bl tb_has_wisp_marker
    cbnz x0, 8f

    // Seek issue row to check ephemeral (col 33) or status == "tombstone" (col 7)
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #32]
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #33                     // ephemeral
    add x2, sp, #72
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(72 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x9, [sp, #(72 + DV_INT)]
    cbnz x9, 8f                     // ephemeral == 1 -> intentionally excluded
1:  add x0, sp, #48
    mov x1, #7                      // status
    add x2, sp, #72
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(72 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(72 + DV_PTR)]
    cmp x9, #9
    b.ne 9f
    ADDR x1, tb_s_tombstone
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// int64_t change_done_all(CHANGE *change, const uint8_t file_hash[32], const STR *new_file, const ISSUES *all)
// Finalizes a full export: blocked cache as change_done step 1; dirty_issues validated and cleared;
// export_hashes reconciled to exactly `all` (unchanged keep exported_at); jsonl_row_hashes computed
// from `new_file`'s lines; metadata updated as change_done steps 5 & 6 with needs_flush="false",
// purged_ids_pending_export and import_omitted_ids removed. Returns 0 or NOT_MINE.
FN(change_done_all)
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = TB_CTX *tc
    // [sp, #104..119] = STR bc_state / tmp
    // [sp, #120..151] = VEC dirty_rows / existing_eh (32B)
    // [sp, #152..175] = DB_ROW (24B)
    // [sp, #176..199] = DB_VAL (24B)
    // [sp, #200..215] = STR hash_str
    // [sp, #216..247] = uint8_t sha32[32]
    // [sp, #248..311] = uint8_t hex64[64]
    // [sp, #312]      = orig_out_len
    // [sp, #320]      = const uint8_t *file_hash
    // [sp, #328]      = const STR *new_file
    // [sp, #336]      = const ISSUES *all

    cbz x0, .cda_fail
    cbz x1, .cda_fail
    cbz x2, .cda_fail
    cbz x3, .cda_fail
    mov x19, x0                     // change
    str x1, [sp, #320]              // file_hash
    str x2, [sp, #328]              // new_file
    str x3, [sp, #336]              // all

    mov x0, x19
    add x1, sp, #96
    bl tb_init_ctx
    cbnz x0, .cda_fail
    ldr x20, [sp, #96]              // tc

    // ---- 1. Rebuild blocked_issues_cache if blocked_cache_state == "stale" ----
    mov x0, x20
    bl tb_blocked_settle
    cbnz x0, .cda_fail

2:  // ---- 2. Validate and clear ALL dirty_issues rows ----
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    mov x0, x20
    bl tb_sync_view
    add x0, x20, #TC_VIEW
    ldr w1, [x20, #(TC_ROOTS + TR_DIRTY)]
    ADDR x2, tb_dirty_walk_cb
    add x3, sp, #120
    bl SYM(tree_walk)
    cbnz x0, .cda_fail

    ldp x21, x22, [sp, #120]        // dirty ptr, count
    mov x23, #0
21: cmp x23, x22
    b.hs 3f
    mov x9, #DI_SIZE
    madd x24, x23, x9, x21          // &dirty[i]
    ldr x0, [sp, #336]              // all
    add x1, x24, #DI_ID
    bl tb_issues_find
    tbz x0, #63, 22f                // exported -> ok
    mov x0, x20
    add x1, x24, #DI_ID
    bl tb_dirty_ok_excluded
    cbnz x0, .cda_fail
22: mov x0, x20
    ldr x1, [x24, #DI_ROWID]
    add x2, x24, #DI_ID
    add x3, x24, #DI_MARKED
    bl tb_dirty_drop_row
    cbnz x0, .cda_fail
    add x23, x23, #1
    b 21b

3:  // ---- 3. Reconcile export_hashes to exactly `all` (unchanged keep exported_at) ----
    mov x0, x20
    mov x1, #TR_EXPORT_HASHES
    add x2, sp, #120
    bl tb_keyed_read
    cbnz x0, .cda_fail

    // 3a. Drop stale export_hashes rows not in `all`
    ldp x21, x22, [sp, #120]        // KR ptr, count
    mov x23, #0
31: cmp x23, x22
    b.hs 32f
    mov x9, #KR_SIZE
    madd x24, x23, x9, x21
    ldr x0, [sp, #336]
    add x1, x24, #KR_KEY
    bl tb_issues_find
    tbz x0, #63, 315f               // present in all -> keep / upsert in 3b
    mov x0, x20
    mov x1, #TR_EXPORT_HASHES
    mov x2, #TR_EH_AUTO
    mov x3, x24
    bl tb_keyed_drop
    cbnz x0, .cda_fail
315:
    add x23, x23, #1
    b 31b

32: // 3b. Upsert export_hashes for each exported issue (preserves exported_at if hash unchanged)
    mov x0, x20
    ldr x1, [sp, #336]
    bl tb_exported_hashes
    cbnz x0, .cda_fail

4:  // ---- 4. Build metadata['jsonl_row_hashes'] directly from new_file's lines ----
    ADDR x25, SYM(g_ctx)
    ldr x9, [x25, #CTX_OUT_LEN]
    str x9, [sp, #312]
    mov w9, #'{'
    strb w9, [sp, #104]
    add x0, sp, #104
    mov x1, #1
    bl SYM(out_bytes)

    ldr x9, [sp, #328]              // new_file
    ldp x21, x22, [x9]              // cur, len
    add x22, x21, x22               // end
    ldr x9, [sp, #336]              // all
    ldp x26, x27, [x9]              // all->p, all->n
    mov x28, #0                     // line_idx

41: cmp x21, x22
    b.hs 45f
    mov x0, x21
    sub x1, x22, x21
    bl SYM(k_line)
    add x23, x21, x0                // line_end
    mov x24, x23                    // next_cur
    cmp x24, x22
    b.hs 411f
    add x24, x24, #1
411:
    // Strip trailing '\r'
    cmp x23, x21
    b.ls 44f
    ldrb w9, [x23, #-1]
    cmp w9, #13
    b.ne 412f
    sub x23, x23, #1
    b 411b
412:
    sub x1, x23, x21                // line_len
    cbz x1, 44f
    cmp x28, x27
    b.hs .cda_fail_out              // more lines than issues!

    // SHA-256 of line bytes
    mov x0, x21
    add x2, sp, #216
    bl SYM(sha256)
    add x0, sp, #216
    add x1, sp, #248
    bl SYM(hex32)

    cbz x28, 42f
    mov w9, #','
    strb w9, [sp, #104]
    add x0, sp, #104
    mov x1, #1
    bl SYM(out_bytes)
42: ldr x9, [x26, x28, lsl #3]      // all->p[line_idx]
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_quoted)
    mov w9, #':'
    strb w9, [sp, #104]
    add x0, sp, #104
    mov x1, #1
    bl SYM(out_bytes)
    add x0, sp, #248
    mov x1, #64
    bl SYM(out_quoted)
    add x28, x28, #1
44: mov x21, x24
    b 41b

45: cmp x28, x27
    b.ne .cda_fail_out              // line count must match all->n
    mov w9, #'}'
    strb w9, [sp, #104]
    add x0, sp, #104
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x25, #CTX_OUT_LEN]
    ldr x10, [sp, #312]
    sub x22, x9, x10                // json_len
    str x10, [x25, #CTX_OUT_LEN]
    mov x0, x22
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x25, #CTX_OUT_PTR]
    ldr x10, [sp, #312]
    add x1, x1, x10
    mov x2, x22
    bl tb_memcpy

    mov x0, x20
    bl tb_fast_first
    cbnz x0, .cda_fail
    mov x0, x20
    ADDR x1, tb_mk_row_hashes
    mov x2, #16
    mov x3, x21
    mov x4, x22
    bl tb_meta_upsert
    cbnz x0, .cda_fail

    // ---- 5. Update core sync metadata keys (same as change_done step 5) ----
    ldr x0, [sp, #320]              // file_hash
    add x1, sp, #248
    bl SYM(hex32)
    mov x0, x20
    ADDR x1, tb_mk_hash
    mov x2, #18
    add x3, sp, #248
    mov x4, #64
    bl tb_meta_upsert
    cbnz x0, .cda_fail
    mov x0, x20
    ADDR x1, tb_mk_export_time
    mov x2, #16
    ldp x3, x4, [x20, #TC_NOW_RFC]
    bl tb_meta_upsert
    cbnz x0, .cda_fail
    mov x0, x20
    ADDR x1, tb_mk_needs_flush
    mov x2, #11
    ADDR x3, tb_s_false
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .cda_fail
    mov x0, x20
    ADDR x1, tb_mk_receipt_ver
    mov x2, #25
    ADDR x3, tb_s_one
    mov x4, #1
    bl tb_meta_upsert
    cbnz x0, .cda_fail
    mov x0, x20
    ADDR x1, tb_mk_unimported
    mov x2, #23
    ADDR x3, tb_s_false
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .cda_fail

    // ---- 6. purged_ids_pending_export and import_omitted_ids go (the file's times and size: commit_export, commit.S) ----
    mov x0, x20
    ADDR x1, tb_mk_purged
    mov x2, #tb_mk_purged_len
    bl tb_meta_delete
    cbnz x0, .cda_fail

    // Only delete import_omitted_ids if no pending sync_merge receipt exists
    mov x0, x20
    ADDR x1, tb_mk_merge1
    mov x2, #tb_mk_merge1_len
    add x3, sp, #104
    bl tb_meta_get
    tbnz x0, #63, .cda_fail
    cbz x0, .cda_ok
    mov x0, x20
    ADDR x1, tb_mk_merge2
    mov x2, #tb_mk_merge2_len
    add x3, sp, #104
    bl tb_meta_get
    tbnz x0, #63, .cda_fail
    cbz x0, .cda_ok
    mov x0, x20
    ADDR x1, tb_mk_omitted
    mov x2, #tb_mk_omitted_len
    bl tb_meta_delete
    cbnz x0, .cda_fail

.cda_ok:
    mov x0, #0
    b .cda_ret
.cda_fail_out:
    ldr x10, [sp, #312]
    str x10, [x25, #CTX_OUT_LEN]
.cda_fail:
    mov x0, #NOT_MINE
.cda_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret
END(change_done_all)

// ============================================================================
// Policy bypass & close_metadata hooks (lane 5, additive)
// ============================================================================

BSS_SYM(tb_pending_bypass, 16, 3)
BSS_SYM(tb_pending_unimported, 8, 3)
BSS_SYM(tb_pending_attr, 64, 3)
BSS_SYM(tb_marked_stale, 8, 3)
BSS_SYM(tb_only_touches, 8, 3)
BSS_SYM(tb_leave_stale, 8, 3)
TEXT

// change_blocked_now(x0 = CHANGE *) -> 0 or NOT_MINE: blocked_issues_cache as it is up to here. What comes behind it only marks it
// "stale", and the next command makes it again, as after `br`'s bulk insertion of links in `create --file`.
FN(change_blocked_now)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16] = TB_CTX *tc
    add x1, sp, #16
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x0, [sp, #16]
    bl tb_blocked_settle
    cbnz x0, 9f
    mov x9, #1
    ADDR x10, SYM(tb_leave_stale)
    str x9, [x10]
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #32
    ret
END(change_blocked_now)

// change_closes(): the changes of the status that follow are those of `close`: who is blocked is worked out again for these issues, those
// who wait for them, and their parents and children. `update --status`, `reopen` and `defer` work it out for all.
FN(change_closes)
    mov x9, #1
    ADDR x10, SYM(tb_touched)
    str x9, [x10, #BS_CLOSES]
    ret
END(change_closes)

// change_touch(x0 = CHANGE *, x1 = before, x2 = after) -> as change_issue, where `br` writes nothing but updated_at (links and labels):
// the content_hash stays as it is stored
FN(change_touch)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x9, #1
    ADDR x10, SYM(tb_only_touches)
    str x9, [x10]
    bl SYM(change_issue)
    ADDR x10, SYM(tb_only_touches)
    str xzr, [x10]
    ldp x29, x30, [sp], #16
    ret
END(change_touch)

// void change_set_attribution(const STR *attr4)
// Arms (non-null: 4 STRs [agent_name, harness, model, session]) or clears (0) pending Tier-1 attribution.
FN(change_set_attribution)
    ADDR x9, SYM(tb_pending_attr)
    cbz x0, 1f
    ldp x10, x11, [x0, #0]
    stp x10, x11, [x9, #0]
    ldp x10, x11, [x0, #16]
    stp x10, x11, [x9, #16]
    ldp x10, x11, [x0, #32]
    stp x10, x11, [x9, #32]
    ldp x10, x11, [x0, #48]
    stp x10, x11, [x9, #48]
    ret
1:  stp xzr, xzr, [x9, #0]
    stp xzr, xzr, [x9, #16]
    stp xzr, xzr, [x9, #32]
    stp xzr, xzr, [x9, #48]
    ret
END(change_set_attribution)

// tb_resolve_one_attr(x0 = const LINE *line, w1 = uint32_t opt_slot, x2 = const char *env_name, x3 = STR *out)
// Precedence matches clap env = "BR_*": if CLI option present (even blank), use CLI; else read env;
// UTF-8 lossy normalize if needed, trim Unicode whitespace; empty -> {0, 0}.
tb_resolve_one_attr:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR raw
    // [sp, #64..79] = STR lossy
    mov x19, x2                     // env_name
    mov x20, x3                     // out
    stp xzr, xzr, [x20]
    cbz x0, 1f
    cbz w1, 1f
    bl SYM(line_value)
    cbnz x0, 2f
1:  mov x0, x19
    bl SYM(env_find)
    cbz x0, 9f
2:  mov x21, x0                     // C string ptr
    mov x22, #0
3:  ldrb w9, [x21, x22]
    cbz w9, 4f
    add x22, x22, #1
    b 3b
4:  cbz x22, 9f
    stp x21, x22, [sp, #48]
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbnz x0, 5f
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl SYM(text_lossy)
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #48]
5:  add x0, sp, #48
    mov x1, x20
    bl tb_trim_str
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// void change_resolve_attr(const LINE *line, uint64_t flags, STR out4[4])
// bit 0: resolve [0]=agent_name, [1]=harness, [2]=model (CLI > BR_* env)
// bit 1: resolve [3]=session (BR_SESSION env only)
FN(change_resolve_attr)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // line
    mov x20, x1                     // flags
    mov x21, x2                     // out4
    stp xzr, xzr, [x21, #0]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]
    tbz x20, #0, 1f
    mov x0, x19
    mov w1, #OPT_AGENT_NAME
    ADDR x2, tb_env_agent
    add x3, x21, #0
    bl tb_resolve_one_attr
    mov x0, x19
    mov w1, #OPT_HARNESS
    ADDR x2, tb_env_harness
    add x3, x21, #16
    bl tb_resolve_one_attr
    mov x0, x19
    mov w1, #OPT_MODEL
    ADDR x2, tb_env_model
    add x3, x21, #32
    bl tb_resolve_one_attr
1:  tbz x20, #1, 2f
    mov x0, #0
    mov w1, #0
    ADDR x2, tb_env_session
    add x3, x21, #48
    bl tb_resolve_one_attr
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(change_resolve_attr)

// ---- Capacity state reader (capacity_occupancy + capacity_exemptions) & leaving-exemption check ----

// tb_cap_master_cb(x0 = DB_ROW *, x1 = uint32_t roots[2]) -> 0 or NOT_MINE.
// roots[0] = capacity_occupancy rootpage, roots[1] = capacity_exemptions rootpage.
tb_cap_master_cb:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151] = DB_VAL vals[5]
    // [sp, #160]     = ncols
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 1b
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #5
    b.lo 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_table
    mov x2, #5
    bl tb_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    cbz x20, 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_co
    mov x2, #tb_et_co_len
    bl tb_str_eq
    cbz x0, 2f
    str w20, [x19, #0]
    b 8f
2:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_ce
    mov x2, #tb_et_ce_len
    bl tb_str_eq
    cbz x0, 8f
    str w20, [x19, #4]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// tb_cap_occ_row_cb(x0 = DB_ROW *, x1 = VEC *occ_vec) -> 0 or NOT_MINE.
tb_cap_occ_row_cb:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..175] = DB_VAL vals[6] (144B)
    // [sp, #176]     = ncols
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #144
    b.lo 1b
    mov x2, #6
    add x3, sp, #176
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #176]
    cmp x9, #1
    b.lo 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x19
    mov x1, #PCO_SIZE
    bl tb_vec_push
    mov x20, x0
    stp xzr, xzr, [x20, #0]
    stp xzr, xzr, [x20, #16]
    stp xzr, xzr, [x20, #32]
    stp xzr, xzr, [x20, #48]
    // col 0: issue_id
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    add x1, x20, #PCO_ID
    bl tb_dup_str
    // col 1: actor
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #PCO_ACTOR
    bl tb_dup_str
2:  // col 3: harness
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    add x0, sp, #(32 + 3 * DV_SIZE + DV_PTR)
    add x1, x20, #PCO_HARNESS
    bl tb_dup_str
3:  // col 4: session
    ldr x9, [sp, #(32 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 4 * DV_SIZE + DV_PTR)
    add x1, x20, #PCO_SESSION
    bl tb_dup_str
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// tb_cap_ex_row_cb(x0 = DB_ROW *, x1 = VEC *ex_vec) -> 0 or NOT_MINE.
tb_cap_ex_row_cb:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..247] = DB_VAL vals[9] (216B)
    // [sp, #256]     = ncols
    // [sp, #272..287]= DATE exp_dt
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #216
    b.lo 1b
    mov x2, #9
    add x3, sp, #256
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #256]
    cmp x9, #4
    b.lo 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x19
    mov x1, #PCE_SIZE
    bl tb_vec_push
    mov x20, x0
    stp xzr, xzr, [x20, #0]
    stp xzr, xzr, [x20, #16]
    stp xzr, xzr, [x20, #32]
    stp xzr, xzr, [x20, #48]
    mov x9, #1
    lsl x9, x9, #63                 // INT64_MIN = no expiry
    stp x9, xzr, [x20, #64]
    // col 0..3: issue_id, capacity_kind, capacity_name, provider
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    add x1, x20, #PCE_ID
    bl tb_dup_str
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #PCE_KIND
    bl tb_dup_str
2:  ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    add x1, x20, #PCE_NAME
    bl tb_dup_str
3:  ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 4f
    add x0, sp, #(32 + 3 * DV_SIZE + DV_PTR)
    add x1, x20, #PCE_PROV
    bl tb_dup_str
4:  // col 7: expires_at (NULL/empty -> INT64_MIN; valid date -> sec [+1 if ns>0]; unparseable -> INT64_MIN+1 expired)
    ldr x9, [sp, #(32 + 7 * DV_SIZE + DV_TYPE)]
    cbz x9, 6f
    cmp x9, #DB_VAL_TEXT
    b.ne 5f
    ldp x0, x1, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    cbz x1, 6f
    add x2, sp, #272
    bl tb_parse_date_any
    cbnz x0, 5f
    ldr x9, [sp, #272]              // sec
    ldr w10, [sp, #280]             // ns
    cbz w10, 45f
    add x9, x9, #1
45: str x9, [x20, #PCE_EXPIRES]
    b 6f
5:  mov x9, #1
    lsl x9, x9, #63
    add x9, x9, #1                  // INT64_MIN + 1 (always <= now_sec -> expired)
    str x9, [x20, #PCE_EXPIRES]
6:  // col 8: ended_at (non-NULL -> ended = 1)
    ldr x9, [sp, #256]
    cmp x9, #9
    b.lo 8f
    ldr x9, [sp, #(32 + 8 * DV_SIZE + DV_TYPE)]
    cbz x9, 8f
    mov x9, #1
    str x9, [x20, #PCE_ENDED]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// int64_t change_read_cap_state(const DB *db, POLICY_CAP_OCC **occ_out, uint64_t *nocc_out,
//                               POLICY_CAP_EXEMPT **ex_out, uint64_t *nex_out)
// Reads capacity_occupancy and capacity_exemptions rows from `db` into arena arrays (db==0 -> empty).
// Returns 0 on success or NOT_MINE on read/decode error.
FN(change_read_cap_state)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..71]   = uint32_t roots[2]
    // [sp, #80..111]  = VEC occ_vec (32B)
    // [sp, #112..143] = VEC ex_vec (32B)
    mov x19, x0                     // db
    mov x20, x1                     // occ_out
    mov x21, x2                     // nocc_out
    mov x22, x3                     // ex_out
    mov x23, x4                     // nex_out
    str xzr, [x20]
    str xzr, [x21]
    str xzr, [x22]
    str xzr, [x23]
    cbz x19, 8f

    str xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]

    mov x0, x19
    mov w1, #1
    ADDR x2, tb_cap_master_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f

    ldr w1, [sp, #64]               // capacity_occupancy root
    cbz w1, 1f
    mov x0, x19
    ADDR x2, tb_cap_occ_row_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    cbnz x0, 9f

1:  ldr w1, [sp, #68]               // capacity_exemptions root
    cbz w1, 2f
    mov x0, x19
    ADDR x2, tb_cap_ex_row_cb
    add x3, sp, #112
    bl SYM(tree_walk)
    cbnz x0, 9f

2:  ldp x9, x10, [sp, #80]
    str x9, [x20]
    str x10, [x21]
    ldp x9, x10, [sp, #112]
    str x9, [x22]
    str x10, [x23]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(change_read_cap_state)

// tb_norm_cap_str(x0 = const STR *in, x1 = STR *out): trims whitespace and Unicode-lowercases into arena.
tb_norm_cap_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR trimmed
    mov x19, x1
    add x1, sp, #32
    bl tb_trim_str
    ldp x0, x1, [sp, #32]
    cbz x1, 1f
    mov x2, x19
    bl SYM(policy_uni_lower)
    b 2f
1:  stp xzr, xzr, [x19]
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint64_t change_has_leaving_exemption(const POLICY_CAP_EXEMPT *ex, uint64_t nex,
//                                       const POLICY_CAP_MOVE *moves, uint64_t nmoves)
// Leaving exemptions (both status and group) are now ended natively by tb_end_leaving_exemptions in change_issue.
FN(change_has_leaving_exemption)
    mov x0, #0
    ret
END(change_has_leaving_exemption)

// tb_ce_collect_cb(x0 = DB_ROW *, x1 = st { STR iss_id [0..15]; VEC rows [16..47] }) -> 0 or NOT_MINE.
// Collects all active (ended_at IS NULL) capacity_exemptions rows for st->iss_id into st->rows (VEC of CE_ROW *).
tb_ce_collect_cb:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..311] = DB_VAL vals[11] (264B)
    // [sp, #312..319]= ncols
    mov x20, x0                     // row
    mov x19, x1                     // st
    add x1, sp, #48
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(11 * DV_SIZE)
    b.lo 1b
    mov x0, x20
    add x1, sp, #48
    mov x2, #11
    add x3, sp, #312
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #312]
    cmp x9, #11
    b.lo 9f
    ldr x9, [sp, #(48 + 8 * DV_SIZE + DV_TYPE)]
    cbnz x9, 8f                     // ended_at IS NOT NULL -> inactive
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    mov x1, x19                     // &st->iss_id
    bl tb_str_eq_str
    cbz x0, 8f
    mov x0, #CER_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // CE_ROW *
    ldr x9, [x20, #DR_ROWID]
    str x9, [x21, #CER_ROWID]
    add x0, x21, #CER_VALS
    add x1, sp, #48
    mov x2, #(11 * DV_SIZE)
    bl tb_memcpy
    add x0, x21, #CER_VALS
    mov x1, #11
    bl tb_dup_vals
    add x0, x19, #16                // &st->rows
    mov x1, #8
    bl tb_vec_push
    str x21, [x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// tb_ce_group_left(x0 = const POLICY_CAP_INFO *pci, x1 = const STR *name, x2 = const STR *from, x3 = const STR *to) -> 1 or 0.
// Exact port of dbwrite.rt::is_limit_left for capacity_kind == "group".
tb_ce_group_left:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR name_low (uni_lower(name), NOT trimmed)
    // [sp, #112..127] = STR tmp_low
    // [sp, #128..143] = u64 has_from, u64 has_to
    mov x19, x0                     // pci
    mov x20, x2                     // from
    mov x21, x3                     // to
    ldp x0, x1, [x1]
    cbz x1, 0f
    add x2, sp, #96
    bl SYM(policy_uni_lower)
    b 01f
0:  stp xzr, xzr, [sp, #96]
01: ldp x22, x23, [x19, #PCI_RULES]
    mov x24, #0                     // ri
1:  cmp x24, x23
    b.hs 8f
    mov x9, #PCR_SIZE
    madd x25, x24, x9, x22          // rule*
    ldr x9, [x25, #PCR_IS_GROUP]
    cbz x9, 5f
    add x0, x25, #PCR_NAME
    add x1, sp, #112
    bl tb_norm_cap_str
    add x0, sp, #112
    add x1, sp, #96
    bl tb_str_eq_str
    cbz x0, 5f
    // Matched group rule: check has(from) && !has(to)
    ldp x26, x27, [x25, #PCR_STATUSES]
    mov x28, #0                     // si
    stp xzr, xzr, [sp, #128]
2:  cmp x28, x27
    b.hs 4f
    add x0, x26, x28, lsl #4
    add x1, sp, #112
    bl tb_norm_cap_str
    add x0, sp, #112
    mov x1, x20                     // from
    bl tb_str_eq_str
    cbz x0, 21f
    mov x9, #1
    str x9, [sp, #128]
21: add x0, sp, #112
    mov x1, x21                     // to
    bl tb_str_eq_str
    cbz x0, 22f
    mov x9, #1
    str x9, [sp, #136]
22: add x28, x28, #1
    b 2b
4:  ldp x9, x10, [sp, #128]
    cbz x9, 8f
    cbnz x10, 8f
    mov x0, #1
    b 9f
5:  add x24, x24, #1
    b 1b
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// tb_end_leaving_exemptions(x0 = TB_CTX *tc, x1 = const STR *iss_id, x2 = const STR *old_st,
//                           x3 = const STR *new_st, x4 = const STR *actor) -> 0 or NOT_MINE.
// Ends active capacity_exemptions rows when an issue leaves its exempted status/group and logs
// capacity_exemption_history rows + idx_capacity_exemption_history_issue entries in (kind, name) order.
tb_end_leaving_exemptions:
    sub sp, sp, #608
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR from_low
    // [sp, #112..127] = STR to_low
    // [sp, #128..175] = collect_st (48B: [128]=iss_id, [144]=VEC rows)
    // [sp, #176..207] = VEC ended (32B of CE_ROW *)
    // [sp, #208..215] = POLICY *pol
    // [sp, #216..223] = int64_t pol_rc
    // [sp, #224..311] = POLICY_CAP_INFO pci (88B)
    // [sp, #312..327] = STR why
    // [sp, #328..343] = STR rec
    // [sp, #344..351] = int64_t new_id
    // [sp, #352..591] = DB_VAL hvals[10] (240B, also reused for 3-col index key)
    // [sp, #592..599] = const STR *actor
    // [sp, #600..607] = const STR *iss_id
    mov x19, x0                     // tc
    str x1, [sp, #600]              // iss_id
    str x4, [sp, #592]              // actor
    mov x20, x2                     // old_st
    mov x21, x3                     // new_st

    ldr w9, [x19, #(TC_ROOTS + TR_CAP_EXEMPT)]
    cbz w9, .Lce_ok
    mov x0, x20
    add x1, sp, #96
    bl tb_norm_cap_str
    ldr x9, [sp, #104]              // from_low.n
    cbz x9, .Lce_ok
    mov x0, x21
    add x1, sp, #112
    bl tb_norm_cap_str
    add x0, sp, #96
    add x1, sp, #112
    bl tb_str_eq_str
    cbnz x0, .Lce_ok

    // Sync view & collect all active exemptions for iss_id
    mov x0, x19
    bl tb_sync_view
    ldr x9, [sp, #600]
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #128]
    stp xzr, xzr, [sp, #144]
    stp xzr, xzr, [sp, #160]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_EXEMPT)]
    ADDR x2, tb_ce_collect_cb
    add x3, sp, #128
    bl SYM(tree_walk)
    tbnz x0, #63, .Lce_fail
    ldr x22, [sp, #(144 + V_N)]
    cbz x22, .Lce_ok                // fast path: no active exemptions for this issue

    // Load policy quietly for group definitions (if policy.yaml absent, empty default policy succeeds)
    str xzr, [sp, #208]
    str xzr, [sp, #216]
    ldr x9, [x19, #TC_CH]
    ldr x0, [x9, #CH_SETUP]
    cbz x0, 1f
    add x1, sp, #208
    bl SYM(policy_load_quiet)
    str x0, [sp, #216]
    cbz x0, 1f
    str xzr, [sp, #208]
1:  ldr x0, [sp, #208]
    add x1, sp, #224
    bl SYM(policy_capacity_info)

    // Filter active rows matching is_limit_left into ended VEC
    stp xzr, xzr, [sp, #176]
    stp xzr, xzr, [sp, #192]
    ldr x21, [sp, #(144 + V_P)]     // CE_ROW **rows
    mov x23, #0                     // i
2:  cmp x23, x22
    b.hs 3f
    ldr x24, [x21, x23, lsl #3]     // CE_ROW *
    ldr x9, [x24, #(CER_VALS + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 29f
    ldr x9, [x24, #(CER_VALS + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 29f
    // kind == "status"? (exact bytes)
    add x0, x24, #(CER_VALS + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_status_w
    mov x2, #tb_s_status_w_len
    bl tb_str_eq
    cbz x0, 22f
    // name == from_low? (exact bytes)
    add x0, x24, #(CER_VALS + 2 * DV_SIZE + DV_PTR)
    add x1, sp, #96
    bl tb_str_eq_str
    cbz x0, 29f
    b 25f
22: // kind == "group"? (exact bytes)
    add x0, x24, #(CER_VALS + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_group_w
    mov x2, #tb_s_group_w_len
    bl tb_str_eq
    cbz x0, 29f
    ldr x9, [sp, #216]              // if policy_load_quiet failed with NOT_MINE, fail closed!
    tbnz x9, #63, .Lce_fail
    add x0, sp, #224                // &pci
    add x1, x24, #(CER_VALS + 2 * DV_SIZE + DV_PTR)
    add x2, sp, #96                 // &from_low
    add x3, sp, #112                // &to_low
    bl tb_ce_group_left
    cbz x0, 29f
25: add x0, sp, #176                // &ended
    mov x1, #8
    bl tb_vec_push
    str x24, [x0]
29: add x23, x23, #1
    b 2b

3:  ldp x21, x22, [sp, #176]        // ended.p, ended.n
    cbz x22, .Lce_ok

    // Sort ended[0..n-1] by (kind, name) ascending (SQLite PRIMARY KEY order)
    mov x23, #1                     // i
31: cmp x23, x22
    b.hs 4f
    mov x24, x23                    // j
32: cbz x24, 34f
    sub x25, x24, #1
    ldr x26, [x21, x25, lsl #3]     // A = ended[j-1]
    ldr x27, [x21, x24, lsl #3]     // B = ended[j]
    add x0, x26, #(CER_VALS + 1 * DV_SIZE + DV_PTR)
    add x1, x27, #(CER_VALS + 1 * DV_SIZE + DV_PTR)
    bl SYM(k_compare)
    cmp x0, #0
    b.lt 34f
    b.gt 33f
    add x0, x26, #(CER_VALS + 2 * DV_SIZE + DV_PTR)
    add x1, x27, #(CER_VALS + 2 * DV_SIZE + DV_PTR)
    bl SYM(k_compare)
    cmp x0, #0
    b.le 34f
33: str x27, [x21, x25, lsl #3]
    str x26, [x21, x24, lsl #3]
    mov x24, x25
    b 32b
34: add x23, x23, #1
    b 31b

4:  // Build why = "issue left the applicable status set (" (38B) + from_low + " -> " (4B) + to_low + ")" (1B)
    ldr x9, [sp, #104]              // from_low.n
    ldr x10, [sp, #120]             // to_low.n
    add x25, x9, x10
    add x25, x25, #43
    mov x0, x25
    bl SYM(arena_alloc)
    mov x26, x0                     // buf
    stp x26, x25, [sp, #312]        // why
    mov x0, x26
    ADDR x1, tb_s_left_why1
    mov x2, #38
    bl tb_memcpy
    add x26, x26, #38
    mov x0, x26
    ldp x1, x2, [sp, #96]           // from_low
    bl tb_memcpy
    ldr x9, [sp, #104]
    add x26, x26, x9
    mov x0, x26
    ADDR x1, tb_s_left_why2
    mov x2, #4
    bl tb_memcpy
    add x26, x26, #4
    mov x0, x26
    ldp x1, x2, [sp, #112]          // to_low
    bl tb_memcpy
    ldr x9, [sp, #120]
    add x26, x26, x9
    mov w9, #')'
    strb w9, [x26]

    // Apply updates in sorted order: update capacity_exemptions + append capacity_exemption_history + index
    mov x23, #0
5:  cmp x23, x22
    b.hs .Lce_ok
    ldr x24, [x21, x23, lsl #3]     // CE_ROW *

    // 5a. Update capacity_exemptions cols 8..10 in place (zero indexed columns changed)
    add x0, x24, #(CER_VALS + 8 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_SPACE]
    bl tb_set_text
    add x0, x24, #(CER_VALS + 9 * DV_SIZE)
    ADDR x1, tb_s_left_status
    mov x2, #tb_s_left_status_len
    bl tb_set_text
    add x0, x24, #(CER_VALS + 10 * DV_SIZE)
    ldr x9, [sp, #592]              // actor*
    ldp x1, x2, [x9]
    bl tb_set_text
    add x0, x24, #CER_VALS
    mov x1, #11
    add x2, sp, #328                // &rec
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_EXEMPT)]
    ldr x2, [x24, #CER_ROWID]
    add x3, sp, #328
    bl SYM(table_put)
    cbnz x0, .Lce_fail

    // 5b. Allocate autoincrement id for capacity_exemption_history
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_EX_HIST)]
    ADDR x2, tb_et_ceh
    mov x3, #tb_et_ceh_len
    add x4, sp, #344
    bl tb_next_seq
    cbnz x0, .Lce_fail

    // 5c. Build 10-column capacity_exemption_history record
    add x0, sp, #352
    bl tb_set_null                                      // col 0: id (NULL -> rowid)
    add x0, sp, #(352 + 1 * DV_SIZE)
    ldr x9, [sp, #600]                                  // col 1: issue_id
    ldp x1, x2, [x9]
    bl tb_set_text
    add x0, sp, #(352 + 2 * DV_SIZE)
    add x1, x24, #(CER_VALS + 1 * DV_SIZE)              // col 2: capacity_kind
    bl tb_copy_val
    add x0, sp, #(352 + 3 * DV_SIZE)
    add x1, x24, #(CER_VALS + 2 * DV_SIZE)              // col 3: capacity_name
    bl tb_copy_val
    add x0, sp, #(352 + 4 * DV_SIZE)
    ADDR x1, tb_s_left_status
    mov x2, #tb_s_left_status_len                       // col 4: action ("left_status")
    bl tb_set_text
    add x0, sp, #(352 + 5 * DV_SIZE)
    add x1, x24, #(CER_VALS + 3 * DV_SIZE)              // col 5: provider
    bl tb_copy_val
    add x0, sp, #(352 + 6 * DV_SIZE)
    ldp x1, x2, [sp, #312]                              // col 6: reason (why)
    bl tb_set_text
    add x0, sp, #(352 + 7 * DV_SIZE)
    ldr x9, [sp, #592]                                  // col 7: actor
    ldp x1, x2, [x9]
    bl tb_set_text
    add x0, sp, #(352 + 8 * DV_SIZE)
    add x1, x24, #(CER_VALS + 7 * DV_SIZE)              // col 8: expires_at
    bl tb_copy_val
    add x0, sp, #(352 + 9 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_SPACE]                    // col 9: recorded_at
    bl tb_set_text

    add x0, sp, #352
    mov x1, #10
    add x2, sp, #328
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CAP_EX_HIST)]
    ldr x2, [sp, #344]
    add x3, sp, #328
    bl SYM(table_put)
    cbnz x0, .Lce_fail

    // 5d. Maintain idx_capacity_exemption_history_issue (issue_id, id, rowid) — 3-element index tuple!
    add x0, sp, #352
    ldr x9, [sp, #600]
    ldp x1, x2, [x9]
    bl tb_set_text
    add x0, sp, #(352 + 1 * DV_SIZE)
    ldr x1, [sp, #344]
    bl tb_set_int
    add x0, sp, #(352 + 2 * DV_SIZE)
    ldr x1, [sp, #344]
    bl tb_set_int
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CEH_ISSUE)]
    add x2, sp, #352
    mov x3, #3
    mov x4, #1
    bl tb_idx_op
    cbnz x0, .Lce_fail

    add x23, x23, #1
    b 5b

.Lce_ok:
    mov x0, #0
    b .Lce_ret
.Lce_fail:
    mov x0, #NOT_MINE
.Lce_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #608
    ret

// void change_set_unimported(uint64_t mode)
// Arms jsonl_unimported_source mode for the next change_done (bit 0 = "true", bit 1 = exact v0.7.6 incremental receipts, bit 2 = no line of the file
// changes, so its hash and the time of the last export stay).
FN(change_set_unimported)
    ADDR x9, SYM(tb_pending_unimported)
    str x0, [x9]
    ret
END(change_set_unimported)

// void change_set_bypass(const STR *trimmed_reason)
// Arm (non-null) or clear (null) the pending workflow_policy_bypassed event for the next status-changing change_issue.
FN(change_set_bypass)
    ADDR x9, SYM(tb_pending_bypass)
    cbz x0, 1f
    ldp x10, x11, [x0]
    stp x10, x11, [x9]
    ret
1:  stp xzr, xzr, [x9]
    ret
END(change_set_bypass)

// int64_t change_close_metadata(CHANGE *ch, const STR *issue_id, const STR *bypass_reason,
//                               const STR *gates, uint64_t ngates)
// Upserts a schema-19 `close_metadata` row (and its 3 indexes: AUTO, REC, and partial BYP when bypassed_policy==1).
// bypass_reason: raw --bypass-reason STR when --bypass-policy was set, or NULL (0) when not bypassing.
// bypassed_policy = (bypass_reason != 0 && ngates > 0) ? 1 : 0.
// Returns 0 on success, NOT_MINE on error.
FN(change_close_metadata)
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack locals:
    //   [sp, #96..103]  = TB_CTX *tc
    //   [sp, #104..295] = DB_VAL vals[8] (192B)
    //   [sp, #296..311] = STR gates_json (16B)
    //   [sp, #312..327] = STR rec (16B)
    //   [sp, #328..335] = int64_t rowid
    //   [sp, #336..343] = uint64_t bypassed (0 or 1)
    //   [sp, #344..351] = uint64_t saved_out_len
    mov x19, x0                     // ch
    mov x20, x1                     // issue_id
    mov x21, x2                     // bypass_reason (or 0)
    mov x22, x3                     // gates (or 0)
    mov x23, x4                     // ngates

    mov x0, x19
    add x1, sp, #96
    bl tb_init_ctx
    cbnz x0, .ccm_fail
    ldr x24, [sp, #96]              // TB_CTX *tc

    // Delete any existing close_metadata row for this issue_id
    mov x0, x24
    mov x1, x20
    bl tb_close_meta_delete
    cbnz x0, .ccm_fail

    // Format policy_gates_fired JSON array into arena via g_ctx output buffer
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    str x26, [sp, #344]
    ADDR x0, tb_s_lbrack
    mov x1, #1
    bl SYM(out_bytes)
    mov x27, #0
1:  cmp x27, x23
    b.hs 2f
    cbz x27, 11f
    ADDR x0, tb_s_jcomma
    mov x1, #1
    bl SYM(out_bytes)
11: add x9, x22, x27, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x27, x27, #1
    b 1b
2:  ADDR x0, tb_s_rbrack
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x25, #CTX_OUT_LEN]
    sub x28, x9, x26                // json_len
    str x26, [x25, #CTX_OUT_LEN]
    mov x0, x28
    bl SYM(arena_alloc)
    stp x0, x28, [sp, #296]
    ldr x1, [x25, #CTX_OUT_PTR]
    add x1, x1, x26
    mov x2, x28
    bl tb_memcpy

    // bypassed_policy = (bypass_reason != 0 && ngates > 0) ? 1 : 0
    mov x9, #0
    cbz x21, 3f
    cbz x23, 3f
    mov x9, #1
3:  str x9, [sp, #336]

    // Build vals[8]
    // col 0: issue_id (TEXT)
    add x0, sp, #104
    ldp x1, x2, [x20]
    bl tb_set_text
    // col 1..3: closed_by_agent_name, closed_by_harness, closed_by_model (from tb_pending_attr)
    ADDR x27, SYM(tb_pending_attr)
    add x0, sp, #(104 + 1 * DV_SIZE)
    ldp x1, x2, [x27, #0]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 2 * DV_SIZE)
    ldp x1, x2, [x27, #16]
    bl tb_set_text_nonempty
    add x0, sp, #(104 + 3 * DV_SIZE)
    ldp x1, x2, [x27, #32]
    bl tb_set_text_nonempty
    // col 4: bypassed_policy (INT 0/1)
    add x0, sp, #(104 + 4 * DV_SIZE)
    ldr x1, [sp, #336]
    bl tb_set_int
    // col 5: bypass_reason (TEXT if bypass_reason != 0, else NULL)
    add x0, sp, #(104 + 5 * DV_SIZE)
    cbz x21, 4f
    ldp x1, x2, [x21]
    bl tb_set_text
    b 5f
4:  bl tb_set_null
5:  // col 6: policy_gates_fired (TEXT JSON array)
    add x0, sp, #(104 + 6 * DV_SIZE)
    ldp x1, x2, [sp, #296]
    bl tb_set_text
    // col 7: recorded_at (TEXT "YYYY-MM-DD HH:MM:SS")
    add x0, sp, #(104 + 7 * DV_SIZE)
    ldp x1, x2, [x24, #TC_NOW_SPACE]
    bl tb_set_text

    add x0, sp, #104
    mov x1, #8
    add x2, sp, #312
    bl SYM(record_make)

    ldr x0, [x24, #TC_PAGER]
    ldr w1, [x24, #(TC_ROOTS + TR_CLOSE_META)]
    add x2, sp, #328
    bl SYM(table_last)
    cbnz x0, .ccm_fail
    ldr x26, [sp, #328]
    add x26, x26, #1                // new rowid

    ldr x0, [x24, #TC_PAGER]
    ldr w1, [x24, #(TC_ROOTS + TR_CLOSE_META)]
    mov x2, x26
    add x3, sp, #312
    bl SYM(table_put)
    cbnz x0, .ccm_fail

    // Index 1: TR_CM_AUTO (issue_id)
    ldr x0, [x24, #TC_PAGER]
    ldr w1, [x24, #(TC_ROOTS + TR_CM_AUTO)]
    add x2, sp, #104
    mov x3, x26
    mov x4, #1
    bl tb_idx1
    cbnz x0, .ccm_fail

    // Index 2: TR_CM_REC (recorded_at)
    ldr x0, [x24, #TC_PAGER]
    ldr w1, [x24, #(TC_ROOTS + TR_CM_REC)]
    add x2, sp, #(104 + 7 * DV_SIZE)
    mov x3, x26
    mov x4, #1
    bl tb_idx1
    cbnz x0, .ccm_fail

    // Index 3: TR_CM_BYP (partial WHERE bypassed_policy = 1)
    ldr x9, [sp, #336]
    cbz x9, 8f
    ldr x0, [x24, #TC_PAGER]
    ldr w1, [x24, #(TC_ROOTS + TR_CM_BYP)]
    add x2, sp, #(104 + 4 * DV_SIZE)
    mov x3, x26
    mov x4, #1
    bl tb_idx1
    cbnz x0, .ccm_fail

8:  mov x0, #0
    b .ccm_ret
.ccm_fail:
    mov x0, #NOT_MINE
.ccm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret
END(change_close_metadata)

// ============================================================================
// Delete unlink & hard-delete purge hooks (lane 5, additive)
// ============================================================================

// tb_bump_updated_dirty(x0 = TB_CTX *tc, x1 = const STR *issue_id) -> 0 or NOT_MINE.
// Updates issue_id's updated_at (col 15 + TR_I_UPDATED) to tc->now_rfc and marks it in dirty_issues.
tb_bump_updated_dirty:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]  = DB_ROW (24B)
    // [sp, #72..87]  = STR rec (16B)
    // [sp, #88..95]  = rowid
    // [sp, #96..103] = cnt
    // [sp, #104..111]= ncols
    mov x19, x0                     // tc
    mov x20, x1                     // issue_id
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x20
    add x3, sp, #88
    add x4, sp, #96
    bl tb_find_one_text
    cbnz x0, 9f
    ldr x9, [sp, #96]
    cmp x9, #1
    b.ne 8f                         // absent -> ok
    ldr x21, [sp, #88]              // rowid
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0                     // vals[39]
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x21
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, x22
    mov x2, #ISSUE_COLS
    add x3, sp, #104
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x22
    mov x3, x21
    bl tb_hurt_issue
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x22, #(15 * DV_SIZE)
    mov x3, x21
    mov x4, #0
    bl tb_idx1
    cbnz x0, 9f
    add x0, x22, #(15 * DV_SIZE)
    ldp x1, x2, [x19, #TC_NOW_RFC]
    bl tb_set_text
    mov x0, x22
    ldr x1, [sp, #104]
    add x2, sp, #72
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x21
    add x3, sp, #72
    bl SYM(table_put)
    cbnz x0, 9f
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_UPDATED)]
    add x2, x22, #(15 * DV_SIZE)
    mov x3, x21
    mov x4, #1
    bl tb_idx1
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl tb_dirty_mark
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// int64_t change_unlink_all(CHANGE *ch, const STR *issue_id, uint64_t *out_removed)
// Removes all outgoing & incoming dependencies of issue_id in DB, updates affected dependents' AND issue_id's
// updated_at + dirty_issues (when total_removed > 0), emits one 'dependency_removed' event on issue_id,
// and marks blocked_cache_state = 'stale'. Returns 0 or NOT_MINE.
FN(change_unlink_all)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] = TB_CTX *tc
    // [sp, #56..63] = uint64_t removed
    mov x19, x0                     // ch
    mov x20, x1                     // issue_id
    mov x21, x2                     // out_removed
    cbz x19, 9f
    cbz x20, 9f
    mov x0, x19
    add x1, sp, #48
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x22, [sp, #48]              // tc
    str xzr, [sp, #56]
    mov x0, x22
    mov x1, x20
    add x2, x19, #CH_ACTOR
    add x3, sp, #56
    bl tb_remove_all_deps
    cbnz x0, 9f
    ldr x9, [sp, #56]
    cbz x9, 8f
    mov x0, x22
    mov x1, x20
    bl tb_bump_updated_dirty
    cbnz x0, 9f
    bl tb_whole
    mov x0, x22
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_stale
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, 9f
8:  cbz x21, 85f
    ldr x9, [sp, #56]
    str x9, [x21]
85: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(change_unlink_all)

// tb_parse_str_array(x0 = const STR *json, x1 = VEC *out) -> 0 or NOT_MINE.
// Parses JSON string array ["a","b",...] into VEC of STR (16B).
tb_parse_str_array:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR item
    ldp x19, x20, [x0]
    mov x21, x1
    cbz x19, 9f
    add x20, x19, x20               // end
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #'['
    b.ne 9f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 1f
    add x19, x19, #1
    b 7f
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl tb_parse_json_str
    cbz x0, 9f
    mov x19, x0
    mov x0, x21
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x0]
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #']'
    b.eq 7f
    cmp w9, #','
    b.ne 9f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    b 1b
7:  mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    cmp x0, x20
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Extra-table check state (32B):
//   +0  = uint32_t roots[4] (0=gate_results, 1=gate_result_history, 2=capacity_exemptions, 3=capacity_exemption_history)
//   +16 = const STR *ids
//   +24 = uint64_t nids
//   +32 = uint64_t col_idx (0 or 1)
//   +40 = uint64_t hit (0 or 1)

tb_extra_master_cb:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151] = DB_VAL vals[5]
    // [sp, #160]     = ncols
    mov x19, x1                     // state
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 0b
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #5
    b.ne 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, tb_s_table
    mov x2, #5
    bl tb_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    cbz x20, 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_gr
    mov x2, #tb_et_gr_len
    bl tb_str_eq
    cbz x0, 1f
    str w20, [x19, #0]
    b 8f
1:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_grh
    mov x2, #tb_et_grh_len
    bl tb_str_eq
    cbz x0, 2f
    str w20, [x19, #4]
    b 8f
2:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_ce
    mov x2, #tb_et_ce_len
    bl tb_str_eq
    cbz x0, 3f
    str w20, [x19, #8]
    b 8f
3:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, tb_et_ceh
    mov x2, #tb_et_ceh_len
    bl tb_str_eq
    cbz x0, 8f
    str w20, [x19, #12]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

tb_extra_row_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] = DB_VAL (24B)
    mov x19, x1                     // state
    ldr x1, [x19, #32]              // col_idx
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [x19, #16]        // ids, nids
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    add x0, sp, #(48 + DV_PTR)
    add x1, x20, x22, lsl #4
    bl tb_str_eq_str
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  mov x9, #1
    str x9, [x19, #40]              // hit = 1
    mov x0, #1                      // stop walk
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tb_check_extra_tables(x0 = TB_CTX *tc, x1 = const STR *ids, x2 = uint64_t nids) -> 0 (ok) or NOT_MINE.
tb_check_extra_tables:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = extra state (48B)
    mov x19, x0                     // tc
    stp xzr, xzr, [sp, #32]
    stp x1, x2, [sp, #48]
    stp xzr, xzr, [sp, #64]
    add x0, x19, #TC_VIEW
    mov w1, #1
    ADDR x2, tb_extra_master_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x20, #0                     // slot 0..3
1:  cmp x20, #4
    b.hs 8f
    add x9, sp, #32
    ldr w1, [x9, x20, lsl #2]
    cbz w1, 2f
    and x10, x20, #1                // slot 0,2 -> col 0; slot 1,3 -> col 1
    str x10, [sp, #64]
    add x0, x19, #TC_VIEW
    ADDR x2, tb_extra_row_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    ldr x9, [sp, #72]
    cbnz x9, 9f
2:  add x20, x20, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t change_purge_issues(CHANGE *ch, const STR *ids, uint64_t nids, uint64_t *out_events_deleted)
// Hard-deletes ids[0..nids-1] across all 11 issue-scoped tables (+ all indexes) without modifying sqlite_sequence,
// merges ids into metadata['purged_ids_pending_export'], and sets needs_flush='true' & blocked_cache_state='stale'.
// Returns 0 on success or NOT_MINE (-1) with pager untouched if pre-checks fail.
FN(change_purge_issues)
    sub sp, sp, #336
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = TB_CTX *tc
    // [sp, #104]      = uint64_t *out_events_deleted
    // [sp, #112]      = uint64_t ev_total
    // [sp, #120..151] = VEC purged_vec (32B of STR)
    // [sp, #152..183] = VEC tmp_vec (32B)
    // [sp, #184..207] = DB_ROW (24B)
    // [sp, #208..231] = DB_VAL tmp_dv (24B)
    // [sp, #232..247] = STR meta_val / tmp_str
    // [sp, #248..255] = rowid
    // [sp, #256..263] = cnt
    // [sp, #264..271] = DB_VAL *iss_vals (ISSUE_COLS * DV_SIZE)
    // [sp, #272..279] = uint64_t saved_out_len
    // [sp, #280..287] = const STR *ids
    // [sp, #288..295] = uint64_t nids
    // [sp, #296..303] = uint64_t loop_i
    cbz x2, .cpi_empty
    cbz x0, .cpi_fail
    cbz x1, .cpi_fail
    mov x19, x0                     // ch
    str x1, [sp, #280]              // ids
    str x2, [sp, #288]              // nids
    str x3, [sp, #104]              // out_events_deleted
    str xzr, [sp, #112]             // ev_total = 0
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]             // purged_vec = {}

    mov x0, x19
    add x1, sp, #96
    bl tb_init_ctx
    cbnz x0, .cpi_fail
    ldr x20, [sp, #96]              // tc

    // ---- Pre-check 1: every id exists in issues ----
    ldp x21, x22, [sp, #280]        // ids, nids
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x0, x20
    ldr w1, [x20, #(TC_ROOTS + TR_I_ID)]
    add x2, x21, x23, lsl #4
    add x3, sp, #248
    add x4, sp, #256
    bl tb_find_one_text
    cbnz x0, .cpi_fail
    ldr x9, [sp, #256]
    cmp x9, #1
    b.ne .cpi_fail
    add x23, x23, #1
    b 1b

2:  // ---- Pre-check 2: no rows for purged ids in extra schema-19 tables ----
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl tb_check_extra_tables
    cbnz x0, .cpi_fail

    // ---- Pre-check 3: parse existing metadata['purged_ids_pending_export'] if present ----
    mov x0, x20
    ADDR x1, tb_mk_purged
    mov x2, #tb_mk_purged_len
    add x3, sp, #232
    bl tb_meta_get
    tbnz x0, #63, .cpi_fail
    cbnz x0, 3f                     // absent -> empty purged_vec
    ldr x9, [sp, #240]
    cbz x9, 3f
    add x0, sp, #232
    add x1, sp, #120
    bl tb_parse_str_array
    cbnz x0, .cpi_fail

3:  // Allocate scratch DB_VAL[ISSUE_COLS] once
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    str x0, [sp, #264]

    // ---- Main purge loop over ids[0..nids-1] ----
    str xzr, [sp, #296]             // loop_i = 0
.cpi_loop:
    ldr x23, [sp, #296]
    ldr x22, [sp, #288]             // nids
    cmp x23, x22
    b.hs .cpi_meta
    ldr x21, [sp, #280]
    add x21, x21, x23, lsl #4       // x21 = const STR *id

    // 1. issues (+ 17 indexes)
    mov x0, x20
    bl tb_sync_view
    mov x0, x20
    ldr w1, [x20, #(TC_ROOTS + TR_I_ID)]
    mov x2, x21
    add x3, sp, #248
    add x4, sp, #256
    bl tb_find_one_text
    cbnz x0, .cpi_fail
    ldr x9, [sp, #256]
    cmp x9, #1
    b.ne .cpi_fail
    ldr x24, [sp, #248]             // iss rowid
    add x0, x20, #TC_VIEW
    ldr w1, [x20, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x24
    add x3, sp, #184
    bl SYM(tree_seek)
    cbnz x0, .cpi_fail
    ldr x25, [sp, #264]             // iss_vals
    mov x9, #0
10: str xzr, [x25, x9]
    add x9, x9, #8
    cmp x9, #(ISSUE_COLS * DV_SIZE)
    b.lo 10b
    add x0, sp, #184
    mov x1, x25
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .cpi_fail
    mov x0, x25
    mov x1, #ISSUE_COLS
    bl tb_dup_vals
    ldr x0, [x20, #TC_PAGER]
    add x1, x20, #TC_ROOTS
    mov x2, x25
    mov x3, x24
    mov x4, #0
    bl tb_issue_indexes
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_ISSUES)]
    mov x2, x24
    bl SYM(table_drop)
    cbnz x0, .cpi_fail

    // 2. labels (+ 3 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    bl tb_labels_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]
12: cbz x25, 13f
    mov x0, x20
    ldr x1, [x24, #DBL_ROWID]
    add x2, x24, #DBL_VALS
    bl tb_label_drop
    cbnz x0, .cpi_fail
    add x24, x24, #DBL_SIZE
    sub x25, x25, #1
    b 12b

13: // 3a. dependencies outgoing (TR_D_ISSUE, + 7 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    bl tb_deps_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]
14: cbz x25, 15f
    mov x0, x20
    ldr x1, [x24, #DBD_ROWID]
    add x2, x24, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, .cpi_fail
    add x24, x24, #DBD_SIZE
    sub x25, x25, #1
    b 14b

15: // 3b. dependencies incoming (TR_D_TARGET, + 7 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    mov x3, #TR_D_TARGET
    mov x4, #TR_DEPS
    mov x5, #7
    bl tb_rows_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]
16: cbz x25, 17f
    mov x0, x20
    ldr x1, [x24, #DBD_ROWID]
    add x2, x24, #DBD_VALS
    bl tb_dep_drop
    cbnz x0, .cpi_fail
    add x24, x24, #DBD_SIZE
    sub x25, x25, #1
    b 16b

17: // 4. comments (+ 2 indexes)
    mov x0, x20
    mov x1, x21
    bl tb_comments_clear
    cbnz x0, .cpi_fail

    // 5. events (+ 4 indexes; count deleted rows into ev_total; do NOT touch sqlite_sequence)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    mov x3, #TR_E_ISSUE
    mov x4, #TR_EVENTS
    mov x5, #11
    bl tb_rows_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]        // item stride = (8 + 11*24 + 15) & ~15 = 272
18: cbz x25, 20f
    ldr x26, [x24]                  // rowid
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_E_ISSUE)]
    add x2, x24, #(8 + 1 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_E_TYPE)]
    add x2, x24, #(8 + 2 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_E_CREATED)]
    add x2, x24, #(8 + 7 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x9, [x24, #(8 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 185f
    ldr x9, [x24, #(8 + 3 * DV_SIZE + DV_LEN)]
    cbz x9, 185f
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_E_ACTOR)]
    add x2, x24, #(8 + 3 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
185:
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_EVENTS)]
    mov x2, x26
    bl SYM(table_drop)
    cbnz x0, .cpi_fail
    ldr x9, [sp, #112]
    add x9, x9, #1
    str x9, [sp, #112]
    add x24, x24, #272
    sub x25, x25, #1
    b 18b

20: // 6. dirty_issues (+ 2 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    mov x3, #TR_DI_AUTO
    mov x4, #TR_DIRTY
    mov x5, #2
    bl tb_rows_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]        // stride = 64
21: cbz x25, 22f
    mov x0, x20
    ldr x1, [x24]
    add x2, x24, #(8 + 0 * DV_SIZE + DV_PTR)
    add x3, x24, #(8 + 1 * DV_SIZE + DV_PTR)
    bl tb_dirty_drop_row
    cbnz x0, .cpi_fail
    add x24, x24, #64
    sub x25, x25, #1
    b 21b

22: // 7. export_hashes (+ 1 index)
    mov x0, x20
    bl tb_sync_view
    mov x0, x20
    ldr w1, [x20, #(TC_ROOTS + TR_EH_AUTO)]
    mov x2, x21
    add x3, sp, #152
    bl tb_find_all_text
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]
23: cbz x25, 24f
    ldr x26, [x24], #8
    add x0, sp, #208
    ldp x1, x2, [x21]
    bl tb_set_text
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_EH_AUTO)]
    add x2, sp, #208
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_EXPORT_HASHES)]
    mov x2, x26
    bl SYM(table_drop)
    cbnz x0, .cpi_fail
    sub x25, x25, #1
    b 23b

24: // 8. blocked_issues_cache (+ 2 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    mov x3, #TR_B_AUTO
    mov x4, #TR_BLOCKED
    mov x5, #3
    bl tb_rows_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]        // stride = (8 + 3*24 + 15) & ~15 = 80
25: cbz x25, 26f
    ldr x26, [x24]
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_B_AUTO)]
    add x2, x24, #(8 + 0 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_B_AT)]
    add x2, x24, #(8 + 2 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_BLOCKED)]
    mov x2, x26
    bl SYM(table_drop)
    cbnz x0, .cpi_fail
    add x24, x24, #80
    sub x25, x25, #1
    b 25b

26: // 9. child_counters (+ 1 index)
    mov x0, x20
    bl tb_sync_view
    mov x0, x20
    ldr w1, [x20, #(TC_ROOTS + TR_CC_AUTO)]
    mov x2, x21
    add x3, sp, #152
    bl tb_find_all_text
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]
27: cbz x25, 28f
    ldr x26, [x24], #8
    add x0, sp, #208
    ldp x1, x2, [x21]
    bl tb_set_text
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CC_AUTO)]
    add x2, sp, #208
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    mov x2, x26
    bl SYM(table_drop)
    cbnz x0, .cpi_fail
    sub x25, x25, #1
    b 27b

28: // 10. close_metadata (+ 3 indexes)
    mov x0, x20
    mov x1, x21
    bl tb_close_meta_delete
    cbnz x0, .cpi_fail

    // 11. capacity_occupancy (+ 4 indexes)
    mov x0, x20
    mov x1, x21
    add x2, sp, #152
    mov x3, #TR_CO_AUTO
    mov x4, #TR_CAP_OCC
    mov x5, #6
    bl tb_rows_read
    cbnz x0, .cpi_fail
    ldp x24, x25, [sp, #152]        // stride = (8 + 6*24 + 15) & ~15 = 160
29: cbz x25, 30f
    ldr x26, [x24]
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CO_AUTO)]
    add x2, x24, #(8 + 0 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
    ldr x9, [x24, #(8 + 1 * DV_SIZE + DV_TYPE)]
    cbz x9, 291f
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CO_ACTOR)]
    add x2, x24, #(8 + 1 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
291:
    ldr x9, [x24, #(8 + 3 * DV_SIZE + DV_TYPE)]
    cbz x9, 292f
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CO_HARNESS)]
    add x2, x24, #(8 + 3 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
292:
    ldr x9, [x24, #(8 + 4 * DV_SIZE + DV_TYPE)]
    cbz x9, 293f
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CO_SESSION)]
    add x2, x24, #(8 + 4 * DV_SIZE)
    mov x3, x26
    mov x4, #0
    bl tb_idx1
    cbnz x0, .cpi_fail
293:
    ldr x0, [x20, #TC_PAGER]
    ldr w1, [x20, #(TC_ROOTS + TR_CAP_OCC)]
    mov x2, x26
    bl SYM(table_drop)
    cbnz x0, .cpi_fail
    add x24, x24, #160
    sub x25, x25, #1
    b 29b

30: // Append id to purged_vec
    add x0, sp, #120
    mov x1, #16
    bl tb_vec_push
    ldp x9, x10, [x21]
    stp x9, x10, [x0]

    ldr x9, [sp, #296]
    add x9, x9, #1
    str x9, [sp, #296]
    b .cpi_loop

.cpi_meta:
    // Sort + dedup purged_vec and serialize JSON array ["id1","id2",...]
    ldp x21, x22, [sp, #120]
    mov x0, x21
    mov x1, x22
    bl tb_sort_strs
    mov x0, x21
    mov x1, x22
    bl tb_dedup_strs
    mov x22, x0

    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    str x26, [sp, #272]
    ADDR x0, tb_s_lbrack
    mov x1, #1
    bl SYM(out_bytes)
    mov x27, #0
40: cmp x27, x22
    b.hs 41f
    cbz x27, 405f
    ADDR x0, tb_s_jcomma
    mov x1, #1
    bl SYM(out_bytes)
405:
    add x9, x21, x27, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x27, x27, #1
    b 40b
41: ADDR x0, tb_s_rbrack
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x25, #CTX_OUT_LEN]
    sub x28, x9, x26
    str x26, [x25, #CTX_OUT_LEN]
    mov x0, x28
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x25, #CTX_OUT_PTR]
    add x1, x1, x26
    mov x2, x28
    bl tb_memcpy

    mov x0, x20
    ADDR x1, tb_mk_purged
    mov x2, #tb_mk_purged_len
    mov x3, x24
    mov x4, x28
    bl tb_meta_upsert
    cbnz x0, .cpi_fail

    mov x0, x20
    ADDR x1, tb_mk_needs_flush
    mov x2, #11
    ADDR x3, tb_s_true
    mov x4, #4
    bl tb_meta_upsert
    cbnz x0, .cpi_fail

    bl tb_whole
    mov x0, x20
    ADDR x1, tb_mk_blocked_state
    mov x2, #19
    ADDR x3, tb_s_stale
    mov x4, #5
    bl tb_meta_upsert
    cbnz x0, .cpi_fail

    ldr x9, [sp, #104]
    cbz x9, .cpi_ok
    ldr x10, [sp, #112]
    str x10, [x9]
    b .cpi_ok

.cpi_empty:
    cbz x3, .cpi_ok
    str xzr, [x3]
.cpi_ok:
    mov x0, #0
    b .cpi_ret
.cpi_fail:
    mov x0, #NOT_MINE
.cpi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #336
    ret
END(change_purge_issues)

// tb_exported_hashes(x0 = TB_CTX *tc, x1 = const ISSUES *exported) -> 0 or NOT_MINE. A row of export_hashes for each issue: the content_hash that is
// stored with it, as it stands there, also where that is empty or no hash. Only for NULL `br` computes one. An equal row keeps its exported_at.
tb_exported_hashes:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #64..87] = DB_ROW, [sp, #88..111] = DB_VAL, [sp, #112..127] = STR hash
    mov x19, x0
    ldp x21, x22, [x1]
    bl tb_sync_view
1:  cbz x22, 8f
    ldr x20, [x21], #8              // const ISSUE *
    sub x22, x22, #1
    ldr x2, [x20, #I_ROWID]
    cmp x2, #0
    b.le 3f
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    add x3, sp, #64
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #64
    mov x1, #1                      // content_hash
    add x2, sp, #88
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(88 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    add x0, sp, #(88 + DV_PTR)
    add x1, sp, #112
    bl tb_dup_str
    b 4f
2:  cbnz x9, 9f
3:  mov x0, x20
    add x1, sp, #112
    bl tb_content_hash
    cbnz x0, 9f
4:  mov x0, x19
    add x1, x20, #I_ID
    add x2, sp, #112
    bl tb_export_hash_upsert
    cbz x0, 1b
9:  mov x0, #NOT_MINE
    b 10f
8:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// int64_t change_hashes(CHANGE *change, const ISSUES *exported): the same for a caller that has done with change_done, which looks at the dirty issues only
FN(change_hashes)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = TB_CTX *
    mov x19, x1
    add x1, sp, #32
    bl tb_init_ctx
    cbnz x0, 9f
    ldr x0, [sp, #32]
    mov x1, x19
    bl tb_exported_hashes
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(change_hashes)

// ============================================================================
// Section 9: Additive Reconciliation Apply (change_additive_apply — fta-fyk.6.7)
// Exact transactional DB mutation for `br sync --reconcile-additive --apply`:
//   - Create rows (issues + 17 indexes + labels + deps + comments + sqlite_sequence)
//   - Scalar-only Update rows (issues + 17 indexes; relations untouched)
//   - Content-hash repairs (col 1 + idx_issues_content_hash only)
//   - Export-hash upserts with exact poststate_timestamp (AAP_MTIME)
//   - Selective dirty_issues clear for synchronized IDs only
//   - Conditional blocked_issues_cache (with AAP_MTIME) & child_counters rebuild
//   - Exact metadata key-value upserts (no events written)
// ============================================================================
#define AAP_ROWS       0
#define AAP_NROWS      8
#define AAP_REPAIRS    16
#define AAP_NREPAIRS   24
#define AAP_EH         32
#define AAP_NEH        40
#define AAP_SYNC_IDS   48
#define AAP_NSYNC_IDS  56
#define AAP_REBUILD    64
#define AAP_BLOCKED    72
#define AAP_NBLOCKED   80
#define AAP_COUNTERS   88
#define AAP_NCOUNTERS  96
#define AAP_MARKS      104
#define AAP_NMARKS     112
#define AAP_MTIME      120
#define AAP_SIZE       144

// int64_t change_carry(PAGER *pager, const DB *db, const DATE *now, IMPORT_ROW *rows, uint64_t n) -> 0 or NOT_MINE. Each row in place of
// the issue with its id, if there is one
//   x19 tc  x20 rows  x21 left
FN(change_carry)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40]: TB_CTX *  [sp, #48]: rowid  [sp, #56]: how many  [sp, #64]: CHANGE
    mov x20, x3
    mov x21, x4
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    stp xzr, xzr, [sp, #112]
    str x0, [sp, #(64 + CH_PAGER)]
    str x1, [sp, #(64 + CH_DB)]
    ldp x9, x10, [x2]
    add x11, sp, #(64 + CH_NOW)
    stp x9, x10, [x11]
    add x0, sp, #64
    add x1, sp, #40
    bl tb_init_ctx
    cbnz x0, 8f
    ldr x19, [sp, #40]
1:  cbz x21, 2f
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    add x2, x20, #IW_ID
    add x3, sp, #48
    add x4, sp, #56
    bl tb_find_one_text
    cbnz x0, 8f
    ldr x9, [sp, #56]
    cmp x9, #1
    b.hi 8f
    mov w10, #IW_NEW
    mov w11, #IW_IN_PLACE
    csel w10, w11, w10, eq
    str w10, [x20, #IW_KIND]
    mov x0, x19
    mov x1, x20
    bl tb_import_row
    cbnz x0, 8f
    add x20, x20, #IW_SIZE
    sub x21, x21, #1
    b 1b
2:  mov x0, x19
    mov x1, #0
    bl tb_blocked_cache_rebuild
    cbz x0, 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(change_carry)

// int64_t change_additive_apply(CHANGE *change, const ADD_APPLY_PLAN *ap) -> 0 or NOT_MINE
FN(change_additive_apply)
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103]:  TB_CTX *tc
    // [sp, #104..111]: int64_t rowid
    // [sp, #112..119]: uint64_t count
    // [sp, #120..135]: STR rec
    // [sp, #136..159]: DB_ROW row (24)
    // [sp, #160..231]: DB_VAL v[3] (72)
    // [sp, #232..263]: VEC dirty (32)
    // [sp, #264..375]: BCS bcs (112)
    mov x20, x1                     // ap
    add x1, sp, #96
    bl tb_init_ctx
    cbnz x0, .Lcaa_fail
    ldr x19, [sp, #96]              // tc

    // 1. Apply Create & UpdateScalars rows
    ldp x21, x22, [x20, #AAP_ROWS]
.Lcaa_row:
    cbz x22, .Lcaa_repairs
    ldr w9, [x21, #IW_KIND]
    cmp w9, #IW_NEW
    b.eq .Lcaa_new

    // Scalar-only in-place update: preserve rowid, leave labels/deps/comments untouched
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    add x2, x21, #IW_ID
    add x3, sp, #104
    add x4, sp, #112
    bl tb_find_one_text
    cbnz x0, .Lcaa_fail
    ldr x9, [sp, #112]
    cmp x9, #1
    b.ne .Lcaa_fail
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #104]
    add x3, sp, #136
    bl SYM(tree_seek)
    cbnz x0, .Lcaa_fail
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0                     // old vals[39]
    add x0, sp, #136
    mov x1, x23
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .Lcaa_fail
    mov x0, x23
    mov x1, #ISSUE_COLS
    bl tb_dup_vals
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x23
    ldr x3, [sp, #104]
    mov x4, #0
    bl tb_issue_indexes
    cbnz x0, .Lcaa_fail
    ldr x24, [x21, #IW_VALS]        // new vals[39]
    mov x0, x24
    mov x1, #ISSUE_COLS
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #104]
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x24
    ldr x3, [sp, #104]
    mov x4, #1
    bl tb_issue_indexes
    cbnz x0, .Lcaa_fail
    b .Lcaa_row_next

.Lcaa_new:
    // Create issue + 17 indexes + labels + deps + comments (explicit rowid & sqlite_sequence)
    mov x0, x19
    add x1, x21, #IW_ID
    bl tb_id_is_new
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    add x2, sp, #104
    bl SYM(table_last)
    cbnz x0, .Lcaa_fail
    ldr x9, [sp, #104]
    add x9, x9, #1
    str x9, [sp, #104]
    ldr x24, [x21, #IW_VALS]
    mov x0, x24
    mov x1, #ISSUE_COLS
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #104]
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    add x1, x19, #TC_ROOTS
    mov x2, x24
    ldr x3, [sp, #104]
    mov x4, #1
    bl tb_issue_indexes
    cbnz x0, .Lcaa_fail
    // Labels
    ldp x23, x24, [x21, #IW_LABELS]
1:  cbz x24, 2f
    mov x0, x19
    add x1, x21, #IW_ID
    mov x2, x23
    bl tb_label_put
    cbnz x0, .Lcaa_fail
    add x23, x23, #16
    sub x24, x24, #1
    b 1b
2:  // Dependencies
    ldp x23, x24, [x21, #IW_LINKS]
3:  cbz x24, 4f
    mov x0, x19
    mov x1, x23
    bl tb_link_put
    cbnz x0, .Lcaa_fail
    add x23, x23, #IWL_SIZE
    sub x24, x24, #1
    b 3b
4:  // Comments
    ldp x23, x24, [x21, #IW_CMTS]
5:  cbz x24, .Lcaa_row_next
    mov x0, x19
    mov x1, x23
    bl tb_comment_import
    cbnz x0, .Lcaa_fail
    add x23, x23, #IWC_SIZE
    sub x24, x24, #1
    b 5b

.Lcaa_row_next:
    add x21, x21, #IW_SIZE
    sub x22, x22, #1
    b .Lcaa_row

    // 2. Content-hash repairs (col 1 + TR_I_HASH only)
.Lcaa_repairs:
    ldp x21, x22, [x20, #AAP_REPAIRS]
.Lcaa_rep_loop:
    cbz x22, .Lcaa_eh
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    ldr w1, [x19, #(TC_ROOTS + TR_I_ID)]
    mov x2, x21                     // &pair.key (id STR)
    add x3, sp, #104
    add x4, sp, #112
    bl tb_find_one_text
    cbnz x0, .Lcaa_fail
    ldr x9, [sp, #112]
    cmp x9, #1
    b.ne .Lcaa_fail
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #104]
    add x3, sp, #136
    bl SYM(tree_seek)
    cbnz x0, .Lcaa_fail
    mov x0, #(ISSUE_COLS * DV_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    add x0, sp, #136
    mov x1, x23
    mov x2, #ISSUE_COLS
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .Lcaa_fail
    mov x0, x23
    mov x1, #ISSUE_COLS
    bl tb_dup_vals
    // Drop old idx_issues_content_hash entry
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_HASH)]
    add x2, x23, #(1 * DV_SIZE)
    ldr x3, [sp, #104]
    mov x4, #0
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    // Update col 1 to new content_hash TEXT
    add x0, x23, #(1 * DV_SIZE)
    ldp x1, x2, [x21, #KV_VAL]
    bl tb_set_text
    mov x0, x23
    mov x1, #ISSUE_COLS
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_ISSUES)]
    ldr x2, [sp, #104]
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    // Put new idx_issues_content_hash entry
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_I_HASH)]
    add x2, x23, #(1 * DV_SIZE)
    ldr x3, [sp, #104]
    mov x4, #1
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    add x21, x21, #KV_SIZE
    sub x22, x22, #1
    b .Lcaa_rep_loop

    // 3. Export-hash upserts (delete old if any, insert with AAP_MTIME)
.Lcaa_eh:
    ldp x21, x22, [x20, #AAP_EH]
.Lcaa_eh_loop:
    cbz x22, .Lcaa_dirty
    mov x0, x19
    bl tb_sync_view
    mov x0, x19
    mov x1, x21                     // &id STR
    bl tb_export_hash_delete
    cbnz x0, .Lcaa_fail
    add x0, sp, #160
    ldp x1, x2, [x21, #KV_KEY]
    bl tb_set_text
    add x0, sp, #(160 + 1 * DV_SIZE)
    ldp x1, x2, [x21, #KV_VAL]
    bl tb_set_text
    add x0, sp, #(160 + 2 * DV_SIZE)
    ldp x1, x2, [x20, #AAP_MTIME]
    bl tb_set_text
    add x0, sp, #160
    mov x1, #3
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    add x2, sp, #104
    bl SYM(table_last)
    cbnz x0, .Lcaa_fail
    ldr x23, [sp, #104]
    add x23, x23, #1
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EXPORT_HASHES)]
    mov x2, x23
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_EH_AUTO)]
    add x2, sp, #160
    mov x3, x23
    mov x4, #1
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    add x21, x21, #KV_SIZE
    sub x22, x22, #1
    b .Lcaa_eh_loop

    // 4. Selective dirty_issues clear (drop only rows whose issue_id is in AAP_SYNC_IDS)
.Lcaa_dirty:
    ldr x9, [x20, #AAP_NSYNC_IDS]
    cbz x9, .Lcaa_caches
    stp xzr, xzr, [sp, #232]
    stp xzr, xzr, [sp, #248]
    mov x0, x19
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_DIRTY)]
    ADDR x2, tb_dirty_walk_cb
    add x3, sp, #232
    bl SYM(tree_walk)
    cbnz x0, .Lcaa_fail
    ldp x21, x22, [sp, #232]        // DI *rows, count
.Lcaa_di_loop:
    cbz x22, .Lcaa_caches
    // Linear check in AAP_SYNC_IDS (or binary search since sorted)
    ldp x23, x24, [x20, #AAP_SYNC_IDS]
    mov x25, #0
.Lcaa_di_find:
    cmp x25, x24
    b.hs .Lcaa_di_next
    add x0, x21, #DI_ID
    add x1, x23, x25, lsl #4
    bl tb_str_eq_str
    cbnz x0, .Lcaa_di_drop
    add x25, x25, #1
    b .Lcaa_di_find
.Lcaa_di_drop:
    mov x0, x19
    ldr x1, [x21, #DI_ROWID]
    add x2, x21, #DI_ID
    add x3, x21, #DI_MARKED
    bl tb_dirty_drop_row
    cbnz x0, .Lcaa_fail
.Lcaa_di_next:
    add x21, x21, #DI_SIZE
    sub x22, x22, #1
    b .Lcaa_di_loop

    // 5. Conditional blocked_issues_cache + child_counters rebuild
.Lcaa_caches:
    ldr x9, [x20, #AAP_REBUILD]
    cbz x9, .Lcaa_marks
    // 5a. Clear existing blocked_issues_cache rows + TR_B_AUTO + TR_B_AT
    add x26, sp, #264
    mov x9, #0
11: str xzr, [x26, x9]
    add x9, x9, #8
    cmp x9, #BCS_SIZE
    b.lo 11b
    mov x0, x19
    bl tb_sync_view
    add x0, x19, #TC_VIEW
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    ADDR x2, tb_bc_exist_cb
    mov x3, x26
    bl SYM(tree_walk)
    cbnz x0, .Lcaa_fail
    ldp x21, x22, [x26, #(BCS_EXIST + V_P)]
12: cbz x22, 13f
    ldr x23, [x21, #BCR_ROWID]
    add x0, sp, #160
    ldp x1, x2, [x21, #BCR_ID]
    bl tb_set_text
    add x0, sp, #(160 + DV_SIZE)
    ldp x1, x2, [x21, #BCR_AT]
    bl tb_set_text
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AUTO)]
    add x2, sp, #160
    mov x3, x23
    mov x4, #0
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AT)]
    add x2, sp, #(160 + DV_SIZE)
    mov x3, x23
    mov x4, #0
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    mov x2, x23
    bl SYM(table_drop)
    cbnz x0, .Lcaa_fail
    add x21, x21, #BCR_SIZE
    sub x22, x22, #1
    b 12b
13: // 5b. Insert planned blocked_issues_cache rows with AAP_MTIME
    ldp x21, x22, [x20, #AAP_BLOCKED]
    mov x23, #1                     // rowid = 1..n
14: cbz x22, 15f
    add x0, sp, #160
    ldp x1, x2, [x21, #KV_KEY]
    bl tb_set_text
    add x0, sp, #(160 + 1 * DV_SIZE)
    ldp x1, x2, [x21, #KV_VAL]
    bl tb_set_text
    add x0, sp, #(160 + 2 * DV_SIZE)
    ldp x1, x2, [x20, #AAP_MTIME]
    bl tb_set_text
    add x0, sp, #160
    mov x1, #3
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_BLOCKED)]
    mov x2, x23
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AUTO)]
    add x2, sp, #160
    mov x3, x23
    mov x4, #1
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_B_AT)]
    add x2, sp, #(160 + 2 * DV_SIZE)
    mov x3, x23
    mov x4, #1
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    add x21, x21, #KV_SIZE
    add x23, x23, #1
    sub x22, x22, #1
    b 14b

15: // 5c. Clear & insert child_counters
    mov x0, x19
    mov x1, #TR_CHILD_COUNTERS
    mov x2, #TR_CC_AUTO
    bl tb_keyed_clear
    cbnz x0, .Lcaa_fail
    ldp x21, x22, [x20, #AAP_COUNTERS]
    mov x23, #1
16: cbz x22, .Lcaa_marks
    add x0, sp, #160
    ldp x1, x2, [x21]
    bl tb_set_text
    add x0, sp, #(160 + DV_SIZE)
    ldr x1, [x21, #16]
    bl tb_set_int
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #120
    bl SYM(record_make)
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CHILD_COUNTERS)]
    mov x2, x23
    add x3, sp, #120
    bl SYM(table_put)
    cbnz x0, .Lcaa_fail
    ldr x0, [x19, #TC_PAGER]
    ldr w1, [x19, #(TC_ROOTS + TR_CC_AUTO)]
    add x2, sp, #160
    mov x3, x23
    mov x4, #1
    bl tb_idx1
    cbnz x0, .Lcaa_fail
    add x21, x21, #32
    add x23, x23, #1
    sub x22, x22, #1
    b 16b

    // 6. Upsert metadata marks
.Lcaa_marks:
    mov x0, x19
    ldp x1, x2, [x20, #AAP_MARKS]
    bl tb_meta_pairs
    cbnz x0, .Lcaa_fail
    mov x0, #0
    b .Lcaa_ret

.Lcaa_fail:
    mov x0, #NOT_MINE
.Lcaa_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret
END(change_additive_apply)

NOTE_STACK
