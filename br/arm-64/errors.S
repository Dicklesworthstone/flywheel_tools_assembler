// errors.S (arm64): br's structured errors (JSON on stdout or sanitized text on stderr),
// error codes/statuses/retryable, OS error texts, and issues.jsonl error diagnostics.
// Mirrors beads_rattle/shell/src/brerror.rt and jsonlerr.rt (S9, S63..S67).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"
#include "page.h"
#include "typed.h"
#include "inplace.h"

RODATA
// ---- Error code strings
ec_DATABASE_NOT_FOUND:         .asciz "DATABASE_NOT_FOUND"
ec_DATABASE_LOCKED:            .asciz "DATABASE_LOCKED"
ec_SCHEMA_MISMATCH:            .asciz "SCHEMA_MISMATCH"
ec_DATABASE_ERROR:             .asciz "DATABASE_ERROR"
ec_NOT_INITIALIZED:            .asciz "NOT_INITIALIZED"
ec_ALREADY_INITIALIZED:        .asciz "ALREADY_INITIALIZED"
ec_ISSUE_NOT_FOUND:            .asciz "ISSUE_NOT_FOUND"
ec_AMBIGUOUS_ID:               .asciz "AMBIGUOUS_ID"
ec_ID_COLLISION:               .asciz "ID_COLLISION"
ec_INVALID_ID:                 .asciz "INVALID_ID"
ec_NOTHING_TO_DO:              .asciz "NOTHING_TO_DO"
ec_CLOSE_INCOMPLETE:           .asciz "CLOSE_INCOMPLETE"
ec_VALIDATION_FAILED:          .asciz "VALIDATION_FAILED"
ec_INVALID_STATUS:             .asciz "INVALID_STATUS"
ec_INVALID_TYPE:               .asciz "INVALID_TYPE"
ec_INVALID_PRIORITY:           .asciz "INVALID_PRIORITY"
ec_REQUIRED_FIELD:             .asciz "REQUIRED_FIELD"
ec_POLICY_VIOLATION:           .asciz "POLICY_VIOLATION"
ec_WORKFLOW_CAPACITY_EXCEEDED: .asciz "WORKFLOW_CAPACITY_EXCEEDED"
ec_CYCLE_DETECTED:             .asciz "CYCLE_DETECTED"
ec_DEPENDENCY_NOT_FOUND:       .asciz "DEPENDENCY_NOT_FOUND"
ec_HAS_DEPENDENTS:             .asciz "HAS_DEPENDENTS"
ec_SELF_DEPENDENCY:            .asciz "SELF_DEPENDENCY"
ec_DUPLICATE_DEPENDENCY:       .asciz "DUPLICATE_DEPENDENCY"
ec_JSONL_PARSE_ERROR:          .asciz "JSONL_PARSE_ERROR"
ec_PREFIX_MISMATCH:            .asciz "PREFIX_MISMATCH"
ec_IMPORT_COLLISION:           .asciz "IMPORT_COLLISION"
ec_SYNC_CONFLICT:              .asciz "SYNC_CONFLICT"
ec_UPDATE_PRECONDITION_FAILED: .asciz "UPDATE_PRECONDITION_FAILED"
ec_CONFLICT_MARKERS:           .asciz "CONFLICT_MARKERS"
ec_PATH_TRAVERSAL:             .asciz "PATH_TRAVERSAL"
ec_CONFIG_ERROR:               .asciz "CONFIG_ERROR"
ec_CONFIG_NOT_FOUND:           .asciz "CONFIG_NOT_FOUND"
ec_CONFIG_PARSE_ERROR:         .asciz "CONFIG_PARSE_ERROR"
ec_IO_ERROR:                   .asciz "IO_ERROR"
ec_JSON_ERROR:                 .asciz "JSON_ERROR"
ec_YAML_ERROR:                 .asciz "YAML_ERROR"
ec_INTERNAL_ERROR:             .asciz "INTERNAL_ERROR"
ec_SHUTTING_DOWN:              .asciz "SHUTTING_DOWN"

// ---- Env / CLI strings
e_env_rust_log:    .asciz "RUST_LOG="
e_env_no_color:    .asciz "NO_COLOR="
e_env_term:        .asciz "TERM="
e_env_br_out_fmt:  .asciz "BR_OUTPUT_FORMAT="
e_env_toon_def:    .asciz "TOON_DEFAULT_FORMAT="
e_str_dumb:        .asciz "dumb"
e_str_json:        .asciz "json"
e_str_toon:        .asciz "toon"
e_str_text:        .asciz "text"
e_str_plain:       .asciz "plain"
e_str_csv:         .asciz "csv"
e_opt_json:        .asciz "--json"
e_opt_robot:       .asciz "--robot"
e_opt_robot_tri:   .asciz "--robot-triage"
e_opt_format:      .asciz "--format"
e_opt_format_eq:   .asciz "--format="
e_opt_no_color:    .asciz "--no-color"
e_opt_dashes:      .asciz "--"
// Commands that have their own --format option (lib.rt::error_json, line 2317)
e_fmt_cmds:
    .byte CMD_READY, CMD_BLOCKED, CMD_SHOW, CMD_LIST, CMD_SEARCH
    .byte CMD_COORDINATION_STATUS, CMD_CAPABILITIES, CMD_ROBOT_DOCS_GUIDE
    .byte CMD_SCHEDULER, CMD_STATS, CMD_STATUS, CMD_SCHEMA, CMD_DEP_LIST, CMD_QUERY_RUN, 0

// ---- Formatting literals
TEXT_LIT e_busy_db,     "database is busy"
TEXT_LIT e_peers,       "WAL checkpoint skipped: another br process has the database open (FrankenSQLite checkpoints are only safe for a sole opener)"
TEXT_LIT e_j_open,      "{\n  \"error\": {\n    \"code\": "
TEXT_LIT e_j_msg,       ",\n    \"message\": "
TEXT_LIT e_j_hint,      ",\n    \"hint\": "
TEXT_LIT e_j_retry_t,   ",\n    \"retryable\": true,\n    \"context\": "
TEXT_LIT e_j_retry_f,   ",\n    \"retryable\": false,\n    \"context\": "
TEXT_LIT e_j_null,      "null"
TEXT_LIT e_j_close,     "\n  }\n}\n"
TEXT_LIT e_j_colon_sp,  ": "
TEXT_LIT e_j_nl,        "\n"
TEXT_LIT e_j_sp2,       "  "
TEXT_LIT e_j_false,     "false"

TEXT_LIT e_h_err_plain, "Error: "
TEXT_LIT e_h_err_color, "\x1b[31mError:\x1b[0m "
TEXT_LIT e_h_hnt_plain, "\nHint: "
TEXT_LIT e_h_hnt_color, "\n\x1b[33mHint:\x1b[0m "

e_hex: .ascii "0123456789abcdef"

// ---- Error message / hint / key literals
TEXT_LIT e_m_nf,        "Issue not found: "
TEXT_LIT e_h_nf,        "Run 'br list' to see available issues."
e_k_searched_id:        .asciz "searched_id"

TEXT_LIT e_m_amb1,      "Ambiguous ID '"
TEXT_LIT e_m_amb2,      "': matches "
TEXT_LIT e_h_amb,       "Provide more characters of the ID"
e_k_partial_id:         .asciz "partial_id"
e_k_matches:            .asciz "matches"

TEXT_LIT e_m_inv_id,    "Invalid issue ID format: "
TEXT_LIT e_m_id_col,    "Issue ID collision: "
e_k_id:                 .asciz "id"

TEXT_LIT e_m_val1,      "Validation failed: "
TEXT_LIT e_m_colon_sp,  ": "
e_k_field:              .asciz "field"
e_k_reason:             .asciz "reason"
e_k_hint:               .asciz "hint"

TEXT_LIT e_m_inv_st,    "Invalid status: "
TEXT_LIT e_h_inv_st,    "Valid statuses: open, in_progress, blocked, deferred, draft, closed, tombstone, pinned"
e_k_status:             .asciz "status"

TEXT_LIT e_m_inv_tp,    "Invalid issue type: "
TEXT_LIT e_h_inv_tp,    "Valid types: task, bug, feature, epic, chore, docs, question"
e_k_issue_type:         .asciz "issue_type"

TEXT_LIT e_m_inv_pr,    "Priority must be 0-4, got: "
TEXT_LIT e_h_pr_short,  "Priority must be 0-4 or P0-P4 (0=critical, 4=backlog); list filters also accept ranges and comma lists such as 0-1 or 0,2."
TEXT_LIT e_h_pr_rng1,   "Ranges run low to high: use "
TEXT_LIT e_h_pr_dash,   "-"
TEXT_LIT e_h_pr_dot,    "."
e_k_priority:           .asciz "priority"

TEXT_LIT e_dym_1,       "Did you mean --"
TEXT_LIT e_dym_sp,      " "
TEXT_LIT e_dym_q,       "?"
TEXT_LIT e_w_status,    "status"
TEXT_LIT e_w_type,      "type"
TEXT_LIT e_w_priority,  "priority"

TEXT_LIT e_m_cfg,       "Configuration error: "
TEXT_LIT e_m_db,        "Database error: "
TEXT_LIT e_m_busy_rec,  "database is busy (recovery in progress)"
TEXT_LIT e_h_busy_rec,  "The WAL index (.beads/beads.db-shm) must be rebuilt before br can read the database. Run `br doctor migrate-schema recover`: it rebuilds the index, keeps the pre-recovery files under .beads/.br_recovery, and does not change issue data. If another br process is recovering the database right now, retry after it finishes."

TEXT_LIT e_m_not_init,  "Beads not initialized: run 'br init' first"
TEXT_LIT e_h_not_init,  "Run: br init"

TEXT_LIT e_m_alr_init,  "Already initialized at '"
TEXT_LIT e_m_squote,    "'"
TEXT_LIT e_h_alr_init,  "Use --force to reinitialize"
e_k_path:               .asciz "path"

TEXT_LIT e_m_db_nf,     "Database not found at '"
TEXT_LIT e_h_db_nf,     "Check path or run: br init"
TEXT_LIT e_m_db_lock,   "Database is locked: "

TEXT_LIT e_m_wlt1,      "Timed out after "
TEXT_LIT e_m_wlt2,      "ms waiting for write lock ("
TEXT_LIT e_m_wlt3,      ") at "
TEXT_LIT e_h_wlt_r,     "Retry after the active writer finishes; investigate a stuck process if contention persists. Do not delete the lock file."
TEXT_LIT e_h_wlt_nr,    "Inspect the operation state before retrying: this authority may be acquired after writes. Do not delete the lock file or blindly repeat the primary mutation."
e_k_lock_role:          .asciz "lock_role"
e_k_timeout_ms:         .asciz "timeout_ms"

TEXT_LIT e_m_sch1,      "Schema version mismatch: expected "
TEXT_LIT e_m_sch2,      ", found "
e_k_expected:           .asciz "expected"
e_k_found:              .asciz "found"

TEXT_LIT e_m_sc,        "Sync conflict: "
TEXT_LIT e_m_sc_wrap,   ": Sync conflict: "
e_k_message:            .asciz "message"
e_k_wrapper_context:    .asciz "wrapper_context"

TEXT_LIT e_m_io,        "I/O error: "
TEXT_LIT e_m_json,      "JSON error: "
TEXT_LIT e_m_yaml,      "YAML error: "
TEXT_LIT e_m_int,       "Internal error: "

TEXT_LIT e_m_jp1,       "JSONL parse error at line "
TEXT_LIT e_h_jp1,       "Check line "
TEXT_LIT e_h_jp2,       " of the JSONL file for syntax errors."
e_k_line:               .asciz "line"

TEXT_LIT e_m_pm1,       "Prefix mismatch: expected '"
TEXT_LIT e_m_pm2,       "', found '"

TEXT_LIT e_m_ic1,       "Import collision: "
TEXT_LIT e_m_ic2,       " issues have conflicting content"
TEXT_LIT e_h_ic,        "Use --force to overwrite or resolve manually"
e_k_col_cnt:            .asciz "collision_count"

TEXT_LIT e_m_cyc,       "Cycle detected in dependencies: "
TEXT_LIT e_h_cyc,       "Remove one dependency to break the cycle. Note: epic containment participates in blocking cycles \xe2\x80\x94 depending on an epic implies depending on its entire subtree, so the cycle may traverse parent-child edges that the message does not list (see docs/CLI_REFERENCE.md, `dep add`)"
e_k_cycle_path:         .asciz "cycle_path"

TEXT_LIT e_m_sdep,      "Issue cannot depend on itself: "
TEXT_LIT e_h_sdep,      "An issue cannot depend on itself"
TEXT_LIT e_m_dnf,       "Dependency target not found: "
TEXT_LIT e_m_ddup1,     "Dependency already exists: "
TEXT_LIT e_m_ddup2,     " -> "
e_k_from:               .asciz "from"
e_k_to:                 .asciz "to"

TEXT_LIT e_m_hdep1,     "Cannot delete: "
TEXT_LIT e_m_hdep2,     " has "
TEXT_LIT e_m_hdep3,     " dependents"
TEXT_LIT e_h_hdep,      "Use --force or --cascade to delete anyway"
e_k_dep_cnt:            .asciz "dependent_count"

TEXT_LIT e_m_ntd,       "Nothing to do: "
TEXT_LIT e_m_ci1,       "Partially applied: "
TEXT_LIT e_m_ci2,       " closed, "
TEXT_LIT e_m_ci3,       " skipped \xe2\x80\x94 "
TEXT_LIT e_sk_blk,      "blocked by"
TEXT_LIT e_sk_oc,       "open children"
TEXT_LIT e_sk_ci,       "child issue"
TEXT_LIT e_h_sk_blk,    "Skipped issue(s) have open blocking dependencies. Close the blockers first, or re-run with --force to close anyway."
TEXT_LIT e_h_sk_ch,     "Skipped issue(s) have open children. Close the children first, or re-run with --force to close anyway."
TEXT_LIT e_h_sk_def,    "Skipped issue(s) were already closed or not found."
e_k_closed:             .asciz "closed"
e_k_skipped:            .asciz "skipped"

TEXT_LIT e_m_up1,       " changed since you read it: expected updated_at "
TEXT_LIT e_m_up2,       ", found "
TEXT_LIT e_m_up3,       ". Nothing was written \xe2\x80\x94 re-read the issue and reapply your edit to the current value."
TEXT_LIT e_h_up1,       "Re-read it (`br show "
TEXT_LIT e_h_up2,       " --json`), reapply your edit to the current value, and retry with the new --if-unchanged token."
e_k_issue_id:           .asciz "issue_id"
e_k_exp_upd:            .asciz "expected_updated_at"
e_k_act_upd:            .asciz "actual_updated_at"
e_k_written:            .asciz "written"

TEXT_LIT e_os_mid,      " (os error "
TEXT_LIT e_os_end,      ")"

// ---- Valid status/type/priority words and synonyms (brerror.rt)
es_open:        .asciz "open"
es_in_progress: .asciz "in_progress"
es_blocked:     .asciz "blocked"
es_deferred:    .asciz "deferred"
es_draft:       .asciz "draft"
es_closed:      .asciz "closed"
es_tombstone:   .asciz "tombstone"
es_pinned:      .asciz "pinned"

es_done:        .asciz "done"
es_complete:    .asciz "complete"
es_completed:   .asciz "completed"
es_finished:    .asciz "finished"
es_resolved:    .asciz "resolved"
es_wontfix:     .asciz "wontfix"
es_wip:         .asciz "wip"
es_working:     .asciz "working"
es_active:      .asciz "active"
es_started:     .asciz "started"
es_new:         .asciz "new"
es_todo:        .asciz "todo"
es_pending:     .asciz "pending"
es_waiting:     .asciz "waiting"
es_hold:        .asciz "hold"
es_later:       .asciz "later"
es_postponed:   .asciz "postponed"

et_task:        .asciz "task"
et_bug:         .asciz "bug"
et_feature:     .asciz "feature"
et_epic:        .asciz "epic"
et_chore:       .asciz "chore"
et_docs:        .asciz "docs"
et_question:    .asciz "question"

et_story:       .asciz "story"
et_enhancement: .asciz "enhancement"
et_improvement: .asciz "improvement"
et_issue:       .asciz "issue"
et_defect:      .asciz "defect"
et_problem:     .asciz "problem"
et_ticket:      .asciz "ticket"
et_item:        .asciz "item"
et_work:        .asciz "work"
et_documentation: .asciz "documentation"
et_doc:         .asciz "doc"
et_readme:      .asciz "readme"
et_cleanup:     .asciz "cleanup"
et_refactor:    .asciz "refactor"
et_maintenance: .asciz "maintenance"
et_parent:      .asciz "parent"
et_initiative:  .asciz "initiative"
et_ask:         .asciz "ask"
et_help:        .asciz "help"

ep_0:           .asciz "0"
ep_1:           .asciz "1"
ep_2:           .asciz "2"
ep_3:           .asciz "3"
ep_4:           .asciz "4"
ep_critical:    .asciz "critical"
ep_crit:        .asciz "crit"
ep_urgent:      .asciz "urgent"
ep_highest:     .asciz "highest"
ep_high:        .asciz "high"
ep_important:   .asciz "important"
ep_medium:      .asciz "medium"
ep_normal:      .asciz "normal"
ep_default:     .asciz "default"
ep_low:         .asciz "low"
ep_minor:       .asciz "minor"
ep_backlog:     .asciz "backlog"
ep_lowest:      .asciz "lowest"
ep_trivial:     .asciz "trivial"

// ---- OS error strings (glibc on Linux, libSystem on macOS)
eo_1:  .asciz "Operation not permitted"
eo_2:  .asciz "No such file or directory"
eo_4:  .asciz "Interrupted system call"
eo_5:  .asciz "Input/output error"
#ifdef OS_MAC
eo_6:  .asciz "Device not configured"
eo_16: .asciz "Resource busy"
eo_18: .asciz "Cross-device link"
eo_19: .asciz "Operation not supported by device"
eo_etimedout: .asciz "Operation timed out"
eo_estale:    .asciz "Stale NFS file handle"
eo_eilseq:    .asciz "Illegal byte sequence"
#else
eo_6:  .asciz "No such device or address"
eo_16: .asciz "Device or resource busy"
eo_18: .asciz "Invalid cross-device link"
eo_19: .asciz "No such device"
eo_etimedout: .asciz "Connection timed out"
eo_estale:    .asciz "Stale file handle"
eo_eilseq:    .asciz "Invalid or incomplete multibyte or wide character"
#endif
eo_9:  .asciz "Bad file descriptor"
eo_12: .asciz "Cannot allocate memory"
eo_13: .asciz "Permission denied"
eo_14: .asciz "Bad address"
eo_17: .asciz "File exists"
eo_20: .asciz "Not a directory"
eo_21: .asciz "Is a directory"
eo_22: .asciz "Invalid argument"
eo_23: .asciz "Too many open files in system"
eo_24: .asciz "Too many open files"
eo_26: .asciz "Text file busy"
eo_27: .asciz "File too large"
eo_28: .asciz "No space left on device"
eo_29: .asciz "Illegal seek"
eo_30: .asciz "Read-only file system"
eo_31: .asciz "Too many links"
eo_32: .asciz "Broken pipe"
eo_eagain:  .asciz "Resource temporarily unavailable"
eo_edeadlk: .asciz "Resource deadlock avoided"
eo_enametoolong: .asciz "File name too long"
eo_enotempty:    .asciz "Directory not empty"
eo_eloop:        .asciz "Too many levels of symbolic links"
eo_enosys:       .asciz "Function not implemented"
eo_eopnotsupp:   .asciz "Operation not supported"

RELRO
.p2align 3
// Error code table: (const char *code, uint32_t status, uint32_t retryable), 16 bytes each
err_code_table:
    .quad ec_DATABASE_NOT_FOUND
    .long 2, 0
    .quad ec_DATABASE_LOCKED
    .long 2, 1
    .quad ec_SCHEMA_MISMATCH
    .long 2, 0
    .quad ec_DATABASE_ERROR
    .long 2, 0
    .quad ec_NOT_INITIALIZED
    .long 2, 0
    .quad ec_ALREADY_INITIALIZED
    .long 2, 0
    .quad ec_ISSUE_NOT_FOUND
    .long 3, 0
    .quad ec_AMBIGUOUS_ID
    .long 3, 1
    .quad ec_ID_COLLISION
    .long 3, 0
    .quad ec_INVALID_ID
    .long 3, 0
    .quad ec_NOTHING_TO_DO
    .long 3, 0
    .quad ec_CLOSE_INCOMPLETE
    .long 3, 0
    .quad ec_VALIDATION_FAILED
    .long 4, 1
    .quad ec_INVALID_STATUS
    .long 4, 1
    .quad ec_INVALID_TYPE
    .long 4, 1
    .quad ec_INVALID_PRIORITY
    .long 4, 1
    .quad ec_REQUIRED_FIELD
    .long 4, 1
    .quad ec_POLICY_VIOLATION
    .long 4, 0
    .quad ec_WORKFLOW_CAPACITY_EXCEEDED
    .long 4, 1
    .quad ec_CYCLE_DETECTED
    .long 5, 0
    .quad ec_DEPENDENCY_NOT_FOUND
    .long 5, 0
    .quad ec_HAS_DEPENDENTS
    .long 5, 0
    .quad ec_SELF_DEPENDENCY
    .long 5, 0
    .quad ec_DUPLICATE_DEPENDENCY
    .long 5, 0
    .quad ec_JSONL_PARSE_ERROR
    .long 6, 0
    .quad ec_PREFIX_MISMATCH
    .long 6, 0
    .quad ec_IMPORT_COLLISION
    .long 6, 0
    .quad ec_SYNC_CONFLICT
    .long 6, 0
    .quad ec_UPDATE_PRECONDITION_FAILED
    .long 6, 1
    .quad ec_CONFLICT_MARKERS
    .long 6, 0
    .quad ec_PATH_TRAVERSAL
    .long 6, 0
    .quad ec_CONFIG_ERROR
    .long 7, 0
    .quad ec_CONFIG_NOT_FOUND
    .long 7, 0
    .quad ec_CONFIG_PARSE_ERROR
    .long 7, 0
    .quad ec_IO_ERROR
    .long 8, 0
    .quad ec_JSON_ERROR
    .long 8, 0
    .quad ec_YAML_ERROR
    .long 8, 0
    .quad ec_SHUTTING_DOWN
    .long 130, 1
    .quad 0
    .long 1, 0

.p2align 3
err_valid_statuses:
    .quad es_open, es_in_progress, es_blocked, es_deferred, es_draft, es_closed, es_tombstone, es_pinned, 0

.p2align 3
err_syn_statuses:
    .quad es_done, es_closed
    .quad es_complete, es_closed
    .quad es_completed, es_closed
    .quad es_finished, es_closed
    .quad es_resolved, es_closed
    .quad es_wontfix, es_closed
    .quad es_wip, es_in_progress
    .quad es_working, es_in_progress
    .quad es_active, es_in_progress
    .quad es_started, es_in_progress
    .quad es_new, es_open
    .quad es_todo, es_open
    .quad es_pending, es_open
    .quad es_waiting, es_blocked
    .quad es_hold, es_deferred
    .quad es_later, es_deferred
    .quad es_postponed, es_deferred
    .quad 0, 0

.p2align 3
err_valid_types:
    .quad et_task, et_bug, et_feature, et_epic, et_chore, et_docs, et_question, 0

.p2align 3
err_syn_types:
    .quad et_story, et_feature
    .quad et_enhancement, et_feature
    .quad et_improvement, et_feature
    .quad et_issue, et_bug
    .quad et_defect, et_bug
    .quad et_problem, et_bug
    .quad et_ticket, et_task
    .quad et_item, et_task
    .quad et_work, et_task
    .quad et_documentation, et_docs
    .quad et_doc, et_docs
    .quad et_readme, et_docs
    .quad et_cleanup, et_chore
    .quad et_refactor, et_chore
    .quad et_maintenance, et_chore
    .quad et_parent, et_epic
    .quad et_initiative, et_epic
    .quad et_ask, et_question
    .quad et_help, et_question
    .quad 0, 0

.p2align 3
err_syn_prios:
    .quad ep_critical, ep_0
    .quad ep_crit, ep_0
    .quad ep_urgent, ep_0
    .quad ep_highest, ep_0
    .quad ep_high, ep_1
    .quad ep_important, ep_1
    .quad ep_medium, ep_2
    .quad ep_normal, ep_2
    .quad ep_default, ep_2
    .quad ep_low, ep_3
    .quad ep_minor, ep_3
    .quad ep_backlog, ep_4
    .quad ep_lowest, ep_4
    .quad ep_trivial, ep_4
    .quad 0, 0

.p2align 3
// OS error table: (uint64_t errno, const char *text)
err_os_table:
    .quad 1, eo_1
    .quad 2, eo_2
    .quad 4, eo_4
    .quad 5, eo_5
    .quad 6, eo_6
    .quad 9, eo_9
    .quad 12, eo_12
    .quad 13, eo_13
    .quad 14, eo_14
    .quad 16, eo_16
    .quad 17, eo_17
    .quad 18, eo_18
    .quad 19, eo_19
    .quad 20, eo_20
    .quad 21, eo_21
    .quad 22, eo_22
    .quad 23, eo_23
    .quad 24, eo_24
    .quad 26, eo_26
    .quad 27, eo_27
    .quad 28, eo_28
    .quad 29, eo_29
    .quad 30, eo_30
    .quad 31, eo_31
    .quad 32, eo_32
#ifdef OS_MAC
    .quad 11, eo_edeadlk
    .quad 35, eo_eagain
    .quad 45, eo_eopnotsupp
    .quad 60, eo_etimedout
    .quad 62, eo_eloop
    .quad 63, eo_enametoolong
    .quad 66, eo_enotempty
    .quad 70, eo_estale
    .quad 78, eo_enosys
    .quad 92, eo_eilseq
#else
    .quad 11, eo_eagain
    .quad 35, eo_edeadlk
    .quad 36, eo_enametoolong
    .quad 38, eo_enosys
    .quad 39, eo_enotempty
    .quad 40, eo_eloop
    .quad 84, eo_eilseq
    .quad 95, eo_eopnotsupp
    .quad 110, eo_etimedout
    .quad 116, eo_estale
#endif
    .quad 0, 0

TEXT

// ============================================================================
// Small internal helpers
// ============================================================================

// e_c_len(x0 = C string) -> x0
e_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// e_c_eq(x0 = a, x1 = b) -> 1 if equal C strings, else 0
e_c_eq:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// e_str_eq_c(x0 = p, x1 = n, x2 = C string) -> 1 if equal, else 0
e_str_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// e_c_starts(x0 = str, x1 = prefix) -> 1 if str starts with prefix
e_c_starts:
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// e_str_starts_c(x0 = str_p, x1 = str_n, x2 = prefix_p, x3 = prefix_n) -> 1 if str starts with prefix
e_str_starts:
    cmp x1, x3
    b.lo 3f
    mov x4, #0
1:  cmp x4, x3
    b.hs 2f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 3f
    add x4, x4, #1
    b 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// e_contains(x0 = hay_p, x1 = hay_n, x2 = needle_p, x3 = needle_n) -> 1 if needle in hay
e_contains:
    cbz x3, 8f
    cmp x3, x1
    b.hi 9f
    sub x4, x1, x3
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

// e_code_lookup(x0 = const char *code) -> x0 = pointer to err_code_table entry (or sentinel entry)
e_code_lookup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, err_code_table
1:  ldr x1, [x20]
    cbz x1, 2f
    mov x0, x19
    bl e_c_eq
    cbnz x0, 2f
    add x20, x20, #16
    b 1b
2:  mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint64_t error_status(const char *code)
FN(error_status)
    ENTER 16
    bl e_code_lookup
    ldr w0, [x0, #8]
    LEAVE 16
END(error_status)

// uint64_t error_retryable(const char *code)
FN(error_retryable)
    ENTER 16
    bl e_code_lookup
    ldr w0, [x0, #12]
    LEAVE 16
END(error_retryable)

// e_parse_fmt_word(x0 = const char *val) -> 1 json/toon, 0 text/plain/csv, -1 unknown/null/non-UTF-8
// Matches toon.rt::parse_env (valid UTF-8, Unicode-whitespace trimmed, ASCII lowercased).
e_parse_fmt_word:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x0, 9f
    mov x19, x0
    bl e_c_len
    mov x20, x0
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
    add x20, x19, x20               // end
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0                     // start after leading Unicode whitespace
    // Trim trailing Unicode whitespace (up to 3 UTF-8 bytes per char, as toon.S::tn_env_word)
1:  sub x9, x20, x19
    cbz x9, 9f
    mov x21, #1
2:  sub x9, x20, x19
    cmp x21, x9
    b.hi 3f
    sub x0, x20, x21
    mov x1, x20
    bl SYM(white)
    cmp x0, x21
    b.eq 21f
    add x21, x21, #1
    cmp x21, #3
    b.ls 2b
    b 3f
21: sub x20, x20, x21
    b 1b
3:  sub x20, x20, x19               // trimmed len
    cbz x20, 9f
    cmp x20, #5
    b.hi 9f
    // Copy ASCII-lowercased to [sp, #48..55]
    add x9, sp, #48
    mov x10, #0
6:  cmp x10, x20
    b.hs 7f
    ldrb w11, [x19, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 61f
    add w11, w11, #32
61: strb w11, [x9, x10]
    add x10, x10, #1
    b 6b
7:  strb wzr, [x9, x20]
    add x0, sp, #48
    ADDR x1, e_str_json
    bl e_c_eq
    cbnz x0, 81f
    add x0, sp, #48
    ADDR x1, e_str_toon
    bl e_c_eq
    cbnz x0, 81f
    add x0, sp, #48
    ADDR x1, e_str_text
    bl e_c_eq
    cbnz x0, 80f
    add x0, sp, #48
    ADDR x1, e_str_plain
    bl e_c_eq
    cbnz x0, 80f
    add x0, sp, #48
    ADDR x1, e_str_csv
    bl e_c_eq
    cbnz x0, 80f
9:  mov x0, #-1
    b 10f
80: mov x0, #0
    b 10f
81: mov x0, #1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// uint64_t error_is_json(void): exact beads_rattle/shell/src/lib.rt::error_json (br src/main.rs:2025).
// 1. --json, --robot or doctor's --robot-triage -> 1
// 2. If command is one of the 13 commands with its own --format and --format was given -> 1 iff "json" or "toon" (beats env!)
// 3. Else BR_OUTPUT_FORMAT -> TOON_DEFAULT_FORMAT (even with -q): 1 iff json or toon.
FN(error_is_json)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl SYM(line_cmd_id)
    mov x19, x0
    tbnz x19, #63, 70f              // line_read() not run (unit test): fall back to CTX_FLAGS
    mov w0, #OPT_JSON
    bl SYM(line_global)
    cbnz x0, 81f
    mov w0, #OPT_ROBOT
    bl SYM(line_global)
    cbnz x0, 81f
    mov w0, #OPT_ROBOT_TRIAGE
    bl SYM(line_global)
    cbnz x0, 81f
    mov w0, #OPT_ROBOT_TRIAGE       // only `doctor` has it
    bl SYM(line_global)
    cbnz x0, 81f
    ADDR x9, e_fmt_cmds
1:  ldrb w10, [x9], #1
    cbz w10, 20f
    cmp w10, w19
    b.ne 1b
    mov w0, #OPT_FORMAT
    bl SYM(line_global)
    cbz x0, 20f
    mov x20, x0
    ADDR x1, e_str_json
    bl e_c_eq
    cbnz x0, 81f
    mov x0, x20
    ADDR x1, e_str_toon
    bl e_c_eq
    cbnz x0, 81f
    b 80f
20: ADDR x0, e_env_br_out_fmt
    bl SYM(env_find)
    bl e_parse_fmt_word
    cmn x0, #1
    b.ne 90f
    ADDR x0, e_env_toon_def
    bl SYM(env_find)
    bl e_parse_fmt_word
    cmp x0, #1
    cset x0, eq
    b 90f
70: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    cset x0, ne
    b 90f
80: mov x0, #0
    b 90f
81: mov x0, #1
90: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(error_is_json)

// uint64_t error_is_color(void): br's should_color_human_errors_for_cli
FN(error_is_color)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ldr x9, [x19, #CTX_FLAGS]
    tst x9, #F_NO_COLOR
    b.ne 80f
    // Also check argv before "--" for "--no-color"
    ldp x20, x21, [x19, #CTX_ARGC]
    cbz x21, 10f
    mov x22, #1
1:  cmp x22, x20
    b.ge 10f
    ldr x0, [x21, x22, lsl #3]
    cbz x0, 10f
    ADDR x1, e_opt_dashes
    bl e_c_eq
    cbnz x0, 10f
    ldr x0, [x21, x22, lsl #3]
    ADDR x1, e_opt_no_color
    bl e_c_eq
    cbnz x0, 80f
    add x22, x22, #1
    b 1b
10: ADDR x0, e_env_no_color
    bl SYM(env_find)
    cbz x0, 20f
    ldrb w9, [x0]
    cbnz w9, 80f                    // non-empty NO_COLOR disables color
20: ADDR x0, e_env_term
    bl SYM(env_find)
    cbz x0, 30f
    ADDR x1, e_str_dumb
    bl e_c_eq
    cbnz x0, 80f
30: mov x0, #2                      // stderr
    bl SYM(sys_isatty)
    cmp x0, #0
    cset x0, ne
    b 90f
80: mov x0, #0
90: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(error_is_color)

// e_has_rust_log(void): 1 if RUST_LOG is set and non-empty
e_has_rust_log:
    ENTER 16
    ADDR x0, e_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #0
    cset x0, ne
    LEAVE 16
1:  mov x0, #0
    LEAVE 16

// ============================================================================
// Arena string & JSON formatting helpers
// ============================================================================

// e_cat(const STR *parts, uint64_t nparts, STR *out): concatenates STR parts into arena
e_cat:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // parts
    mov x20, x1                     // nparts
    mov x21, x2                     // out
    mov x22, #0                     // total len
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    lsl x10, x9, #4
    add x11, x19, x10
    ldr x12, [x11, #8]
    add x22, x22, x12
    add x9, x9, #1
    b 1b
2:  add x0, x22, #1                 // +1 so non-null even if 0
    bl SYM(arena_alloc)
    stp x0, x22, [x21]
    mov x9, x0                      // dst
    mov x10, #0                     // i
3:  cmp x10, x20
    b.hs 9f
    lsl x11, x10, #4
    add x12, x19, x11
    ldp x13, x14, [x12]
    mov x15, #0
4:  cmp x15, x14
    b.hs 5f
    ldrb w16, [x13, x15]
    strb w16, [x9], #1
    add x15, x15, #1
    b 4b
5:  add x10, x10, #1
    b 3b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// e_i64_str(int64_t val, STR *out): decimal representation in arena
e_i64_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // val
    mov x20, x1                     // out
    mov x0, #32
    bl SYM(arena_alloc)
    // Write backwards into [sp, #32..63], then copy forward into x0
    add x9, sp, #63                 // end ptr
    mov x10, x9
    mov x11, #0                     // neg flag
    cmp x19, #0
    b.ge 1f
    mov x11, #1
    neg x19, x19                    // works even for INT64_MIN as unsigned!
1:  mov x12, #10
2:  udiv x13, x19, x12
    msub x14, x13, x12, x19
    add w14, w14, #'0'
    sub x10, x10, #1
    strb w14, [x10]
    mov x19, x13
    cbnz x19, 2b
    cbz x11, 3f
    mov w14, #'-'
    sub x10, x10, #1
    strb w14, [x10]
3:  sub x12, x9, x10                // len
    stp x0, x12, [x20]
    mov x13, #0
4:  cmp x13, x12
    b.hs 5f
    ldrb w14, [x10, x13]
    strb w14, [x0, x13]
    add x13, x13, #1
    b 4b
5:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// void err_jtext(const uint8_t *p, uint64_t n, STR *out): JSON-quoted string in arena
FN(err_jtext)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2                     // out
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // saved_len
    bl SYM(out_quoted)
    ldp x9, x10, [x20, #CTX_OUT_PTR]
    str x21, [x20, #CTX_OUT_LEN]    // restore out_len
    sub x22, x10, x21               // quoted_len
    add x20, x9, x21                // src ptr
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x19]
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(err_jtext)

// e_write_u_esc(w0 = cp (0..0xffff), x1 = dst) -> x0 = bytes written ("\u{hex}")
e_write_u_esc:
    mov w2, #'\\'
    strb w2, [x1]
    mov w2, #'u'
    strb w2, [x1, #1]
    mov w2, #'{'
    strb w2, [x1, #2]
    add x3, x1, #3
    ADDR x4, e_hex
    mov w5, #0                      // started
    mov w6, #12                     // shift = 12, 8, 4, 0
1:  lsr w7, w0, w6
    and w7, w7, #15
    cbnz w5, 2f
    cbnz w7, 2f
    cbnz w6, 3f
2:  mov w5, #1
    ldrb w9, [x4, x7]
    strb w9, [x3], #1
3:  cbz w6, 4f
    sub w6, w6, #4
    b 1b
4:  mov w2, #'}'
    strb w2, [x3], #1
    sub x0, x3, x1
    ret

// e_char_there(x0 = p, x1 = how many bytes are left, one at least) -> how many of them are one character of UTF-8 that isn't ASCII, or 0
.p2align 2
e_char_there:
    ldrb w9, [x0]
    mov x10, #2
    cmp w9, #0xe0
    b.lo 1f
    mov x10, #3
    cmp w9, #0xf0
    b.lo 1f
    mov x10, #4
1:  cmp x10, x1
    b.hi 9f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x10, [sp, #16]
    mov x1, x10
    bl SYM(k_utf8)
    ldr x10, [sp, #16]
    ldp x29, x30, [sp], #32
    cmp x0, #0
    csel x0, x10, xzr, ne
    ret
9:  mov x0, #0
    ret

// void err_debug_quote(const uint8_t *p, uint64_t n, STR *out): Rust {:?}-quoted string in arena, or an OsStr that way
FN(err_debug_quote)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    // Worst case: 8 * n + 2 bytes
    lsl x0, x20, #3
    add x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // dst
    mov w9, #'"'
    strb w9, [x22]
    mov x23, #1                     // out_len
    mov x24, #0                     // i
1:  cmp x24, x20
    b.hs 80f
    ldrb w9, [x19, x24]
    cmp w9, #'"'
    b.eq 10f
    cmp w9, #'\\'
    b.eq 10f
    cmp w9, #9
    b.eq 11f
    cmp w9, #10
    b.eq 12f
    cmp w9, #13
    b.eq 13f
    cbz w9, 14f
    cmp w9, #0x20
    b.lo 15f
    cmp w9, #0x7f
    b.eq 15f
    tbz w9, #7, 30f
    add x0, x19, x24
    sub x1, x20, x24
    bl e_char_there
    cbz x0, 16f
    add x0, x19, x24                // any other: as it is, if Rust prints it
    bl SYM(uni_char)
    str x0, [sp, #64]
    mov w0, w0
    bl SYM(uni_is_plain)
    ldr x9, [sp, #64]
    lsr x10, x9, #32
    cbnz x0, 21f
    add x24, x24, x10
    mov w0, w9
    add x1, x22, x23
    bl e_write_u_esc
    add x23, x23, x0
    b 1b
21: ldrb w9, [x19, x24]
    strb w9, [x22, x23]
    add x23, x23, #1
    add x24, x24, #1
    subs x10, x10, #1
    b.ne 21b
    b 1b
10: mov w10, #'\\'
    strb w10, [x22, x23]
    add x23, x23, #1
    strb w9, [x22, x23]
    add x23, x23, #1
    add x24, x24, #1
    b 1b
11: mov w10, #'t'
    b 145f
12: mov w10, #'n'
    b 145f
13: mov w10, #'r'
    b 145f
14: mov w10, #'0'
145:
    mov w11, #'\\'
    strb w11, [x22, x23]
    add x23, x23, #1
    strb w10, [x22, x23]
    add x23, x23, #1
    add x24, x24, #1
    b 1b
15: mov w0, w9
    add x1, x22, x23
    bl e_write_u_esc
    add x23, x23, x0
    add x24, x24, #1
    b 1b
16: ldrb w9, [x19, x24]             // a byte that isn't UTF-8, as OsStr shows it
    add x24, x24, #1
    add x10, x22, x23
    mov w11, #'\\'
    strb w11, [x10]
    mov w11, #'x'
    strb w11, [x10, #1]
    lsr w11, w9, #4
    and w12, w9, #15
    add w13, w11, #('A' - 10)
    add w14, w11, #'0'
    cmp w11, #10
    csel w11, w13, w14, hs
    strb w11, [x10, #2]
    add w13, w12, #('A' - 10)
    add w14, w12, #'0'
    cmp w12, #10
    csel w12, w13, w14, hs
    strb w12, [x10, #3]
    add x23, x23, #4
    b 1b
30: strb w9, [x22, x23]
    add x23, x23, #1
    add x24, x24, #1
    b 1b
80: mov w9, #'"'
    strb w9, [x22, x23]
    add x23, x23, #1
    stp x22, x23, [x21]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(err_debug_quote)

// void err_ctx_object(const char *const *keys, const STR *json_vals, uint64_t count, STR *out)
// Builds compact JSON object `{"k1":v1,"k2":v2}` in arena. Keys are ASCII/plain C strings.
FN(err_ctx_object)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // keys
    mov x20, x1                     // json_vals
    mov x21, x2                     // count
    mov x22, x3                     // out
    // Save CTX_OUT_LEN and build into out buffer, then copy to arena (handles arbitrary key quoting via out_quoted)
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]    // saved_len
    mov w9, #'{'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    mov x9, #0                      // idx -> save in [sp, #72]
    str x9, [sp, #72]
1:  ldr x9, [sp, #72]
    cmp x9, x21
    b.hs 3f
    cbz x9, 2f
    mov w10, #','
    strb w10, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
2:  ldr x9, [sp, #72]
    ldr x0, [x19, x9, lsl #3]       // key C string
    str x0, [sp, #64]               // temp save key ptr? wait: need len first!
    bl e_c_len
    mov x1, x0
    ldr x0, [sp, #64]
    bl SYM(out_quoted)
    mov w10, #':'
    strb w10, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [sp, #72]
    lsl x10, x9, #4
    add x11, x20, x10
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    ldr x9, [sp, #72]
    add x9, x9, #1
    str x9, [sp, #72]
    b 1b
3:  mov w9, #'}'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    ldp x9, x10, [x23, #CTX_OUT_PTR]
    str x24, [x23, #CTX_OUT_LEN]
    sub x21, x10, x24               // len
    add x23, x9, x24                // src
    mov x0, x21
    bl SYM(arena_alloc)
    stp x0, x21, [x22]
    mov x9, #0
4:  cmp x9, x21
    b.hs 5f
    ldrb w10, [x23, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 4b
5:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(err_ctx_object)

// ============================================================================
// Pretty-printer for compact JSON context at indent level 2 (brerror.rt::pretty)
// ============================================================================

e_out_indent:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  cbz x19, 2f
    ADDR x0, e_j_sp2
    mov x1, #2
    bl SYM(out_bytes)
    sub x19, x19, #1
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// e_out_pretty(x0 = p, x1 = n, x2 = start_level)
e_out_pretty:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // level
    mov x22, #0                     // i
    mov x23, #0                     // in_string
1:  cmp x22, x20
    b.hs 90f
    ldrb w24, [x19, x22]
    cbz x23, 10f
    // Inside JSON string
    add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    cmp w24, #'\\'
    b.ne 5f
    add x9, x22, #1
    cmp x9, x20
    b.hs 6f
    add x0, x19, x9
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #2
    b 1b
5:  cmp w24, #'"'
    b.ne 6f
    mov x23, #0
6:  add x22, x22, #1
    b 1b

10: // Outside string
    cmp w24, #'"'
    b.ne 15f
    mov x23, #1
    add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
15: cmp w24, #'{'
    b.eq 16f
    cmp w24, #'['
    b.ne 20f
16: mov w9, #'}'
    mov w10, #']'
    cmp w24, #'{'
    csel w9, w9, w10, eq            // close char
    add x10, x22, #1
    cmp x10, x20
    b.hs 17f
    ldrb w11, [x19, x10]
    cmp w11, w9
    b.ne 17f
    // Empty {} or []
    add x0, x19, x22
    mov x1, #2
    bl SYM(out_bytes)
    add x22, x22, #2
    b 1b
17: add x21, x21, #1
    add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, e_j_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    bl e_out_indent
    add x22, x22, #1
    b 1b
20: cmp w24, #'}'
    b.eq 21f
    cmp w24, #']'
    b.ne 25f
21: cbz x21, 22f
    sub x21, x21, #1
22: ADDR x0, e_j_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    bl e_out_indent
    add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
25: cmp w24, #','
    b.ne 30f
    add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, e_j_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    bl e_out_indent
    add x22, x22, #1
    b 1b
30: cmp w24, #':'
    b.ne 35f
    ADDR x0, e_j_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
35: add x0, x19, x22
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Core emitter: error_put_retry & error_put
// ============================================================================

BSS_SYM(g_error_words, 24, 3)       /* STR the words of the last error; 1: errors are made for their words alone */
TEXT

// void error_quiet(uint64_t on): 1: from now on an error puts nothing out, and only gives its status. 0: as usual
FN(error_quiet)
    ADDR x9, SYM(g_error_words)
    str x0, [x9, #16]
    ret
END(error_quiet)

// void error_words(STR *words): what the last error said of itself, without "Error: " and hints
FN(error_words)
    ADDR x9, SYM(g_error_words)
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    ret
END(error_words)

// int64_t error_put_retry(const char *code, const STR *msg, const STR *hint, const STR *context, int64_t retryable)
// retryable: -1 = default from error_retryable(code), 0 = false, 1 = true.
// Emits JSON on stdout or sanitized text on stderr; returns exit status, or NOT_MINE if RUST_LOG is non-empty.
FN(error_put_retry)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // code
    mov x20, x1                     // msg STR*
    mov x21, x2                     // hint STR* (or 0)
    mov x22, x3                     // context STR* (or 0)
    mov x23, x4                     // retryable (-1, 0, 1)
    ldp x9, x10, [x20]
    ADDR x11, SYM(g_error_words)
    stp x9, x10, [x11]

    // Guard: RUST_LOG non-empty -> NOT_MINE (answer without log isn't br's)
    bl e_has_rust_log
    cbnz x0, 95f

    // Look up status & default retryable
    mov x0, x19
    bl e_code_lookup
    ldr w24, [x0, #8]               // status
    tbnz x23, #63, 1f
    cmp x23, #0
    cset w23, ne
    b 2f
1:  ldr w23, [x0, #12]              // default retryable
2:  ADDR x9, SYM(g_error_words)
    ldr x9, [x9, #16]
    mov x0, x24
    cbnz x9, 99f
    // Clear any partial stdout bytes accumulated before the error, and clear F_TOON so errors stay JSON (not TOON)
    ADDR x25, SYM(g_ctx)
    str xzr, [x25, #CTX_OUT_LEN]
#ifdef F_TOON
    ldr x9, [x25, #CTX_FLAGS]
    tst x9, #F_TOON
    b.eq 25f
    sub x9, x9, #F_TOON
    str x9, [x25, #CTX_FLAGS]
25:
#endif

    bl SYM(error_is_json)
    cbz x0, 40f

    // ---- JSON mode (stdout) ----
    ADDR x0, e_j_open
    mov x1, #e_j_open_len
    bl SYM(out_bytes)
    mov x0, x19
    bl e_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(out_quoted)
    ADDR x0, e_j_msg
    mov x1, #e_j_msg_len
    bl SYM(out_bytes)
    cbz x20, 10f
    ldp x0, x1, [x20]
    cbnz x0, 11f
10: mov x0, x19                     // non-null dummy for 0-len
    mov x1, #0
11: bl SYM(out_quoted)
    ADDR x0, e_j_hint
    mov x1, #e_j_hint_len
    bl SYM(out_bytes)
    cbz x21, 12f
    ldp x0, x1, [x21]
    cbz x0, 12f
    bl SYM(out_quoted)
    b 13f
12: ADDR x0, e_j_null
    mov x1, #e_j_null_len
    bl SYM(out_bytes)
13: cbz w23, 14f
    ADDR x0, e_j_retry_t
    mov x1, #e_j_retry_t_len
    b 15f
14: ADDR x0, e_j_retry_f
    mov x1, #e_j_retry_f_len
15: bl SYM(out_bytes)
    cbz x22, 16f
    ldp x0, x1, [x22]
    cbz x0, 16f
    mov x2, #2                      // indent level inside "error": { ... }
    bl e_out_pretty
    b 17f
16: ADDR x0, e_j_null
    mov x1, #e_j_null_len
    bl SYM(out_bytes)
17: ADDR x0, e_j_close
    mov x1, #e_j_close_len
    bl SYM(out_bytes)
    mov x0, x24
    b 99f

40: // ---- Human text mode (stderr via CTX_NOTE) ----
    // Preserve any existing stderr warning in CTX_NOTE
    ldp x9, x10, [x25, #CTX_NOTE]
    stp x9, x10, [sp, #80]
    bl SYM(error_is_color)
    mov x26, x0                     // color
    cbz x26, 41f
    ADDR x0, e_h_err_color
    mov x1, #e_h_err_color_len
    b 42f
41: ADDR x0, e_h_err_plain
    mov x1, #e_h_err_plain_len
42: bl SYM(out_bytes)
    cbz x20, 43f
    ldp x0, x1, [x20]
    cbz x0, 43f
    mov x2, #1                      // sanitize_terminal_text keeps \n and \t
    bl SYM(out_clean)
43: cbz x21, 46f
    ldp x9, x10, [x21]
    cbz x9, 46f
    cbz x26, 44f
    ADDR x0, e_h_hnt_color
    mov x1, #e_h_hnt_color_len
    b 45f
44: ADDR x0, e_h_hnt_plain
    mov x1, #e_h_hnt_plain_len
45: bl SYM(out_bytes)
    ldp x0, x1, [x21]
    mov x2, #1
    bl SYM(out_clean)
46: ADDR x0, e_j_nl
    mov x1, #1
    bl SYM(out_bytes)

    // Move out[0..out_len] to CTX_NOTE, appending after any existing note
    ldp x19, x20, [sp, #80]         // old_note.p, old_note.n
    cbnz x20, 50f
    mov x0, #0
    bl SYM(out_as_note)
    mov x0, x24
    b 99f
50: ldp x21, x22, [x25, #CTX_OUT_PTR]
    str xzr, [x25, #CTX_OUT_LEN]
    add x0, x20, x22
    bl SYM(arena_alloc)
    add x9, x20, x22
    stp x0, x9, [x25, #CTX_NOTE]
    mov x9, #0
51: cmp x9, x20
    b.hs 52f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 51b
52: add x11, x0, x20
    mov x9, #0
53: cmp x9, x22
    b.hs 54f
    ldrb w10, [x21, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    b 53b
54: mov x0, x24
    b 99f

95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_put_retry)

// int64_t error_put(const char *code, const STR *parts, uint64_t nparts, const STR *hint, const STR *context)
FN(error_put)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // code
    mov x20, x3                     // hint
    mov x21, x4                     // context
    mov x0, x1                      // parts
    mov x1, x2                      // nparts
    add x2, sp, #48                 // STR msg
    bl e_cat
    mov x0, x19
    add x1, sp, #48
    mov x2, x20
    mov x3, x21
    mov x4, #-1
    bl SYM(error_put_retry)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(error_put)

// ============================================================================
// OS error formatter: error_os(int64_t neg_errno, STR *out)
// ============================================================================

// int64_t error_os(int64_t neg_errno, STR *out): "<strerror> (os error N)" in arena; 0 or NOT_MINE
FN(error_os)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out
    // Accept negative (-errno) or positive (errno)
    cmp x0, #0
    b.eq 9f
    b.gt 1f
    neg x0, x0
1:  mov x20, x0                     // errno
    cmp x20, #E_BUSY_DB
    b.eq 12f
    cmp x20, #E_PEERS
    b.ne 11f
    ADDR x9, e_peers                // this one, too
    mov x10, #e_peers_len
    stp x9, x10, [x19]
    mov x0, #0
    b 10f
12: ADDR x9, e_busy_db              // no number of the system: error_io knows this text
    mov x10, #e_busy_db_len
    stp x9, x10, [x19]
    mov x0, #0
    b 10f
11:
#ifdef OS_WIN
    add x1, sp, #32                 // parts[0]: what the system says, and its own number for it
    bl SYM(sys_error_text)
    cbz x0, 9f
    mov x20, x0
    b 4f
#endif
    ADDR x9, err_os_table
2:  ldr x10, [x9]
    cbz x10, 9f
    cmp x10, x20
    b.eq 3f
    add x9, x9, #16
    b 2b
3:  ldr x10, [x9, #8]               // text C string
    str x10, [sp, #32]              // parts[0].p
    mov x0, x10
    bl e_c_len
    str x0, [sp, #40]               // parts[0].n
4:  ADDR x9, e_os_mid
    mov x10, #e_os_mid_len
    stp x9, x10, [sp, #48]          // parts[1] = " (os error "
    mov x0, x20
    add x1, sp, #64                 // parts[2] = N
    bl e_i64_str
    ADDR x9, e_os_end
    mov x10, #e_os_end_len
    stp x9, x10, [sp, #80]          // parts[3] = ")"
    add x0, sp, #32
    mov x1, #4
    mov x2, x19
    bl e_cat
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_os)

// ============================================================================
// Typed BeadsError constructors (brerror.rt)
// ============================================================================

// Helper: e_emit_1key(code, parts, nparts, hint_str_or_0, key_cstr, val_p, val_n)
// Wait: keep internal helpers <= 5 args? Between local functions in the same translated module x5..x6 work,
// or just build a 1-key context in 3 lines with e_ctx_1str(key_cstr, val_p, val_n, STR *out)!
e_ctx_1str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // key_cstr
    mov x20, x3                     // out
    mov x0, x1
    mov x1, x2
    add x2, sp, #32                 // STR jval
    bl SYM(err_jtext)
    str x19, [sp, #48]              // keys[0]
    add x0, sp, #48
    add x1, sp, #32
    mov x2, #1
    mov x3, x20
    bl SYM(err_ctx_object)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t error_not_found(const uint8_t *id, uint64_t n, const STR *nearest, uint64_t nnearest)
FN(error_not_found)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    // parts[0] = "Issue not found: ", parts[1] = id
    ADDR x9, e_m_nf
    mov x10, #e_m_nf_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    // hint
    ADDR x9, e_h_nf
    mov x10, #e_h_nf_len
    stp x9, x10, [sp, #64]
    // context = {"searched_id": jtext(id)}
    ADDR x0, e_k_searched_id
    mov x1, x19
    mov x2, x20
    add x3, sp, #80
    bl e_ctx_1str
    ADDR x0, ec_ISSUE_NOT_FOUND
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #80
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_not_found)

// int64_t error_ambiguous(const uint8_t *partial, uint64_t n, const STR *matches, uint64_t count)
FN(error_ambiguous)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // partial.p
    mov x20, x1                     // partial.n
    mov x21, x2                     // matches (STR*)
    mov x22, x3                     // count

    // 1. Build debug_list(matches) into arena: "[" + debug_quote(m[0]) + ", " + ... + "]"
    // Also build jtexts(matches) into arena: "[" + jtext(m[0]) + "," + ... + "]"
    // Use out buffer save/restore to build both cleanly!
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]

    // Build debug_list in out buffer
    mov w9, #'['
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    mov x9, #0
    str x9, [sp, #72]               // idx
1:  ldr x9, [sp, #72]
    cmp x9, x22
    b.hs 3f
    cbz x9, 2f
    mov w10, #','
    strb w10, [sp, #64]
    mov w10, #' '
    strb w10, [sp, #65]
    add x0, sp, #64
    mov x1, #2
    bl SYM(out_bytes)
2:  ldr x9, [sp, #72]
    lsl x10, x9, #4
    add x11, x21, x10
    ldp x0, x1, [x11]
    add x2, sp, #80                 // STR dq
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ldr x9, [sp, #72]
    add x9, x9, #1
    str x9, [sp, #72]
    b 1b
3:  mov w9, #']'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    // Copy debug_list to arena -> [sp, #112..127] (parts[3])
    ldp x9, x10, [x23, #CTX_OUT_PTR]
    str x24, [x23, #CTX_OUT_LEN]
    sub x11, x10, x24
    add x12, x9, x24
    str x11, [sp, #72]              // len
    str x12, [sp, #80]              // src
    mov x0, x11
    bl SYM(arena_alloc)
    ldr x11, [sp, #72]
    ldr x12, [sp, #80]
    stp x0, x11, [sp, #112]
    mov x9, #0
4:  cmp x9, x11
    b.hs 5f
    ldrb w10, [x12, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 4b
5:
    // Build jtexts(matches) in out buffer
    mov w9, #'['
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    mov x9, #0
    str x9, [sp, #72]
6:  ldr x9, [sp, #72]
    cmp x9, x22
    b.hs 8f
    cbz x9, 7f
    mov w10, #','
    strb w10, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
7:  ldr x9, [sp, #72]
    lsl x10, x9, #4
    add x11, x21, x10
    ldp x0, x1, [x11]
    bl SYM(out_quoted)
    ldr x9, [sp, #72]
    add x9, x9, #1
    str x9, [sp, #72]
    b 6b
8:  mov w9, #']'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    // Copy jtexts to arena -> [sp, #96..111] (jvals[1])
    ldp x9, x10, [x23, #CTX_OUT_PTR]
    str x24, [x23, #CTX_OUT_LEN]
    sub x11, x10, x24
    add x12, x9, x24
    str x11, [sp, #72]
    str x12, [sp, #80]
    mov x0, x11
    bl SYM(arena_alloc)
    ldr x11, [sp, #72]
    ldr x12, [sp, #80]
    stp x0, x11, [sp, #96]          // jvals[1] = matches json array
    mov x9, #0
9:  cmp x9, x11
    b.hs 10f
    ldrb w10, [x12, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 9b
10:
    // jvals[0] at [sp, #80..95] = jtext(partial)
    mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl SYM(err_jtext)
    // keys[0..1] at [sp, #64..79]
    ADDR x9, e_k_partial_id
    ADDR x10, e_k_matches
    stp x9, x10, [sp, #64]
    // ctx at [sp, #128..143]
    add x0, sp, #64
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #128
    bl SYM(err_ctx_object)

    // Message parts: allocate 4 STRs in arena or reuse stack!
    // Put parts[0..3] at [sp, #64..127]! Notice [sp, #112..127] ALREADY has parts[3] (debug_list)!
    ADDR x9, e_m_amb1
    mov x10, #e_m_amb1_len
    stp x9, x10, [sp, #64]          // parts[0]
    stp x19, x20, [sp, #80]         // parts[1] = partial
    ADDR x9, e_m_amb2
    mov x10, #e_m_amb2_len
    stp x9, x10, [sp, #96]          // parts[2]
    // Concatenate message into arena (x21, x22 free now!)
    add x0, sp, #64
    mov x1, #4
    add x2, sp, #64                 // overwrite [sp, #64..79] with msg STR (e_cat reads parts before writing? NO! e_cat writes out before loop!)
    // Use [sp, #80..95] AFTER? No, allocate a 16-byte STR? Wait: we can put hint at [sp, #64..79] after e_cat!
    mov x0, #16
    bl SYM(arena_alloc)
    mov x21, x0                     // msg STR*
    add x0, sp, #64
    mov x1, #4
    mov x2, x21
    bl e_cat
    ADDR x9, e_h_amb
    mov x10, #e_h_amb_len
    stp x9, x10, [sp, #64]          // hint STR
    ADDR x0, ec_AMBIGUOUS_ID
    mov x1, x21
    add x2, sp, #64
    add x3, sp, #128
    mov x4, #-1
    bl SYM(error_put_retry)

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(error_ambiguous)

// int64_t error_invalid_id(const uint8_t *id, uint64_t n)
FN(error_invalid_id)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_inv_id
    mov x10, #e_m_inv_id_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_id
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_INVALID_ID
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_invalid_id)

// int64_t error_id_collision(const uint8_t *id, uint64_t n)
FN(error_id_collision)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_id_col
    mov x10, #e_m_id_col_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_id
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_ID_COLLISION
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_id_collision)

// int64_t error_validation(const char *field, const uint8_t *reason, uint64_t n)
FN(error_validation)
    mov x3, #0
    b SYM(error_validation_hint)
END(error_validation)

// int64_t error_validation_hint(const char *field, const uint8_t *reason, uint64_t n, const STR *hint)
FN(error_validation_hint)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // field C str
    mov x20, x1                     // reason.p
    mov x21, x2                     // reason.n
    mov x22, x3                     // hint STR* or 0
    mov x0, x19
    bl e_c_len
    mov x23, x0                     // field_len
    // jvals at [sp, #64..111] (up to 3 STRs), keys at [sp, #112..135] (up to 3 ptrs)
    mov x0, x19
    mov x1, x23
    add x2, sp, #64                 // jvals[0] = jtext(field)
    bl SYM(err_jtext)
    mov x0, x20
    mov x1, x21
    add x2, sp, #80                 // jvals[1] = jtext(reason)
    bl SYM(err_jtext)
    ADDR x9, e_k_field
    ADDR x10, e_k_reason
    stp x9, x10, [sp, #112]
    mov x24, #2
    cbz x22, 1f
    ldp x0, x1, [x22]
    cbz x0, 1f
    add x2, sp, #96                 // jvals[2] = jtext(hint)
    bl SYM(err_jtext)
    ADDR x9, e_k_hint
    str x9, [sp, #128]
    mov x24, #3
1:  add x0, sp, #112
    add x1, sp, #64
    mov x2, x24
    add x3, sp, #144                // ctx STR
    bl SYM(err_ctx_object)
    // Message parts[0..3] at [sp, #64..127]
    ADDR x9, e_m_val1
    mov x10, #e_m_val1_len
    stp x9, x10, [sp, #64]
    stp x19, x23, [sp, #80]
    ADDR x9, e_m_colon_sp
    mov x10, #e_m_colon_sp_len
    stp x9, x10, [sp, #96]
    stp x20, x21, [sp, #112]
    ADDR x0, ec_VALIDATION_FAILED
    add x1, sp, #64
    mov x2, #4
    mov x3, x22
    add x4, sp, #144
    bl SYM(error_put)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(error_validation_hint)

// ---- Status / Type / Priority intent detection (brerror.rt)

// e_ascii_lower(x0 = p, x1 = n, x2 = STR *out): in small letters, all of Unicode
e_ascii_lower:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x0, x1, [x2]
    mov x0, x2
    mov x1, x2
    bl SYM(text_lower)
    ldp x29, x30, [sp], #16
    ret

// e_detect(x0 = input_p, x1 = input_n, x2 = valid_table, x3 = syn_table) -> x0 = matched C string or 0
e_detect:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x21, x2                     // valid_table
    mov x22, x3                     // syn_table
    add x2, sp, #64                 // low STR
    bl e_ascii_lower
    ldp x19, x20, [sp, #64]         // low.p, low.n
    // 1. Exact in valid_table
    mov x23, x21
1:  ldr x2, [x23]
    cbz x2, 10f
    mov x0, x19
    mov x1, x20
    bl e_str_eq_c
    cbnz x0, 8f
    add x23, x23, #8
    b 1b
8:  ldr x0, [x23]
    b 90f
10: // 2. Exact in syn_table (pairs: said, meant)
    mov x23, x22
11: ldr x2, [x23]
    cbz x2, 20f
    mov x0, x19
    mov x1, x20
    bl e_str_eq_c
    cbnz x0, 18f
    add x23, x23, #16
    b 11b
18: ldr x0, [x23, #8]
    b 90f
20: // 3. Prefix in valid_table: valid_name starts with low
    mov x23, x21
21: ldr x0, [x23]
    cbz x0, 80f
    bl e_c_len
    mov x1, x0                      // valid_len
    ldr x0, [x23]                   // valid_p
    mov x2, x19                     // low_p
    mov x3, x20                     // low_n
    bl e_str_starts
    cbnz x0, 8b
    add x23, x23, #8
    b 21b
80: mov x0, #0
90: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// e_did_you_mean(x0 = flag_p, x1 = flag_n, x2 = det_p, x3 = det_n, x4 = STR *out)
e_did_you_mean:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    ADDR x9, e_dym_1
    mov x10, #e_dym_1_len
    stp x9, x10, [sp, #16]          // parts[0] = "Did you mean --"
    stp x0, x1, [sp, #32]           // parts[1] = flag
    ADDR x9, e_dym_sp
    mov x10, #e_dym_sp_len
    stp x9, x10, [sp, #48]          // parts[2] = " "
    stp x2, x3, [sp, #64]           // parts[3] = detected
    ADDR x9, e_dym_q
    mov x10, #e_dym_q_len
    stp x9, x10, [sp, #80]          // parts[4] = "?"
    add x0, sp, #16
    mov x1, #5
    mov x2, x4
    bl e_cat
    ldp x29, x30, [sp], #112
    ret

// int64_t error_invalid_status(const uint8_t *status, uint64_t n)
FN(error_invalid_status)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, err_valid_statuses
    ADDR x3, err_syn_statuses
    bl e_detect
    cbz x0, 1f
    mov x9, x0
    str x9, [sp, #32]
    bl e_c_len
    mov x3, x0
    ldr x2, [sp, #32]
    ADDR x0, e_w_status
    mov x1, #e_w_status_len
    add x4, sp, #32                 // dym STR
    bl e_did_you_mean
    ldp x0, x1, [sp, #32]
    add x2, sp, #80                 // jvals[1] = jtext(dym)
    bl SYM(err_jtext)
    b 2f
1:  ADDR x9, e_j_null
    mov x10, #e_j_null_len
    stp x9, x10, [sp, #80]          // jvals[1] = "null"
2:  mov x0, x19
    mov x1, x20
    add x2, sp, #64                 // jvals[0] = jtext(status)
    bl SYM(err_jtext)
    ADDR x9, e_k_status
    ADDR x10, e_k_hint
    stp x9, x10, [sp, #96]
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    add x3, sp, #112                // ctx
    bl SYM(err_ctx_object)
    ADDR x9, e_m_inv_st
    mov x10, #e_m_inv_st_len
    stp x9, x10, [sp, #64]
    stp x19, x20, [sp, #80]
    ADDR x9, e_h_inv_st
    mov x10, #e_h_inv_st_len
    stp x9, x10, [sp, #128]
    ADDR x0, ec_INVALID_STATUS
    add x1, sp, #64
    mov x2, #2
    add x3, sp, #128
    add x4, sp, #112
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(error_invalid_status)

// int64_t error_invalid_type(const uint8_t *kind, uint64_t n)
FN(error_invalid_type)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, err_valid_types
    ADDR x3, err_syn_types
    bl e_detect
    cbz x0, 1f
    mov x9, x0
    str x9, [sp, #32]
    bl e_c_len
    mov x3, x0
    ldr x2, [sp, #32]
    ADDR x0, e_w_type
    mov x1, #e_w_type_len
    add x4, sp, #32
    bl e_did_you_mean
    ldp x0, x1, [sp, #32]
    add x2, sp, #80
    bl SYM(err_jtext)
    b 2f
1:  ADDR x9, e_j_null
    mov x10, #e_j_null_len
    stp x9, x10, [sp, #80]
2:  mov x0, x19
    mov x1, x20
    add x2, sp, #64
    bl SYM(err_jtext)
    ADDR x9, e_k_issue_type
    ADDR x10, e_k_hint
    stp x9, x10, [sp, #96]
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ADDR x9, e_m_inv_tp
    mov x10, #e_m_inv_tp_len
    stp x9, x10, [sp, #64]
    stp x19, x20, [sp, #80]
    ADDR x9, e_h_inv_tp
    mov x10, #e_h_inv_tp_len
    stp x9, x10, [sp, #128]
    ADDR x0, ec_INVALID_TYPE
    add x1, sp, #64
    mov x2, #2
    add x3, sp, #128
    add x4, sp, #112
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(error_invalid_type)

// e_small_num(x0 = p, x1 = n) -> 0..255, or -1 (brerror.rt::small_number)
e_small_num:
1:  cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #32
    b.eq 2f
    sub w10, w9, #9
    cmp w10, #4
    b.hi 3f
2:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
3:  cbz x1, 9f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    cmp w10, #32
    b.eq 4f
    sub w11, w10, #9
    cmp w11, #4
    b.hi 5f
4:  sub x1, x1, #1
    b 3b
5:  ldrb w9, [x0]
    cmp w9, #'+'
    b.ne 6f
    add x0, x0, #1
    sub x1, x1, #1
6:  cbz x1, 9f
    mov x2, #0
    mov x3, #10
7:  cbz x1, 8f
    ldrb w9, [x0], #1
    sub x1, x1, #1
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    madd x2, x2, x3, x9
    cmp x2, #255
    b.hi 9f
    b 7b
8:  mov x0, x2
    ret
9:  mov x0, #-1
    ret

// e_detect_priority(x0 = p, x1 = n) -> C string "0".."4" or 0
e_detect_priority:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    add x2, sp, #48
    bl e_ascii_lower
    ldp x19, x20, [sp, #48]
    cmp x20, #1
    b.ne 1f
    ldrb w9, [x19]
    sub w10, w9, #'0'
    cmp w10, #4
    b.hi 20f
    b 15f
1:  cmp x20, #2
    b.ne 20f
    ldrb w9, [x19]
    cmp w9, #'p'
    b.ne 20f
    ldrb w9, [x19, #1]
    sub w10, w9, #'0'
    cmp w10, #4
    b.hi 20f
15: // Map 0..4 to ep_0..ep_4
    ADDR x0, ep_0
    add x0, x0, x10, lsl #1         // each ep_N is 2 bytes ('N', '\0')? Don't assume! Branch cleanly.
    cmp w10, #0
    b.eq 160f
    cmp w10, #1
    b.eq 161f
    cmp w10, #2
    b.eq 162f
    cmp w10, #3
    b.eq 163f
    ADDR x0, ep_4
    b 90f
160: ADDR x0, ep_0
    b 90f
161: ADDR x0, ep_1
    b 90f
162: ADDR x0, ep_2
    b 90f
163: ADDR x0, ep_3
    b 90f
20: ADDR x21, err_syn_prios
21: ldr x2, [x21]
    cbz x2, 80f
    mov x0, x19
    mov x1, x20
    bl e_str_eq_c
    cbnz x0, 28f
    add x21, x21, #16
    b 21b
28: ldr x0, [x21, #8]
    b 90f
80: mov x0, #0
90: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t error_invalid_priority(const uint8_t *prio, uint64_t n)
FN(error_invalid_priority)
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // prio.p
    mov x20, x1                     // prio.n

    // 1. Compute in_context hint at [sp, #48..63]
    bl e_detect_priority
    cbz x0, 1f
    mov x2, x0
    mov x3, #1
    ADDR x0, e_w_priority
    mov x1, #e_w_priority_len
    add x4, sp, #48
    bl e_did_you_mean
    b 2f
1:  ADDR x9, e_h_pr_short
    mov x10, #e_h_pr_short_len
    stp x9, x10, [sp, #48]
2:
    // 2. Compute top-level hint at [sp, #64..79] (reversed range check first!)
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #64]
    mov x21, #0                     // dash index
3:  cmp x21, x20
    b.hs 10f
    ldrb w9, [x19, x21]
    cmp w9, #'-'
    b.eq 4f
    add x21, x21, #1
    b 3b
4:  mov x0, x19
    mov x1, x21
    bl e_small_num
    tbnz x0, #63, 10f
    mov x22, x0                     // low
    add x0, x19, x21
    add x0, x0, #1
    sub x1, x20, x21
    sub x1, x1, #1
    bl e_small_num
    tbnz x0, #63, 10f
    cmp x22, x0
    b.ls 10f
    // Reversed range: "Ranges run low to high: use " + high + "-" + low + "."
    // Use [sp, #80..159] for 5 STR parts
    mov x21, x0                     // high
    ADDR x9, e_h_pr_rng1
    mov x10, #e_h_pr_rng1_len
    stp x9, x10, [sp, #80]
    mov x0, x21
    add x1, sp, #96
    bl e_i64_str
    ADDR x9, e_h_pr_dash
    mov x10, #1
    stp x9, x10, [sp, #112]
    mov x0, x22
    add x1, sp, #128
    bl e_i64_str
    ADDR x9, e_h_pr_dot
    mov x10, #1
    stp x9, x10, [sp, #144]
    add x0, sp, #80
    mov x1, #5
    add x2, sp, #64                 // top-level hint
    bl e_cat

10: // 3. Build context {"priority": jtext(prio), "hint": jtext(in_context)} at [sp, #160..175]
    mov x0, x19
    mov x1, x20
    add x2, sp, #80                 // jvals[0]
    bl SYM(err_jtext)
    ldp x0, x1, [sp, #48]
    add x2, sp, #96                 // jvals[1]
    bl SYM(err_jtext)
    ADDR x9, e_k_priority
    ADDR x10, e_k_hint
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #160
    bl SYM(err_ctx_object)

    // 4. Emit INVALID_PRIORITY
    ADDR x9, e_m_inv_pr
    mov x10, #e_m_inv_pr_len
    stp x9, x10, [sp, #80]
    stp x19, x20, [sp, #96]
    ADDR x0, ec_INVALID_PRIORITY
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #160
    bl SYM(error_put)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret
END(error_invalid_priority)

// Helper for plain prefix + msg errors with no hint and no context:
// e_emit_plain(x0 = code, x1 = pfx_p, x2 = pfx_n, x3 = msg_p, x4 = msg_n)
e_emit_plain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x1, x2, [sp, #16]
    stp x3, x4, [sp, #32]
    add x1, sp, #16
    mov x2, #2
    mov x3, #0
    mov x4, #0
    bl SYM(error_put)
    ldp x29, x30, [sp], #64
    ret

// int64_t error_config(const uint8_t *msg, uint64_t n)
FN(error_config)
    mov x3, x0
    mov x4, x1
    ADDR x0, ec_CONFIG_ERROR
    ADDR x1, e_m_cfg
    mov x2, #e_m_cfg_len
    b e_emit_plain
END(error_config)

// int64_t error_database(const uint8_t *msg, uint64_t n)
FN(error_database)
    mov x3, x0
    mov x4, x1
    ADDR x0, ec_DATABASE_ERROR
    ADDR x1, e_m_db
    mov x2, #e_m_db_len
    b e_emit_plain
END(error_database)

// int64_t error_busy(void): the same for -E_BUSY_DB
FN(error_busy)
    ADDR x0, e_busy_db
    mov x1, #e_busy_db_len
    b SYM(error_database)
END(error_busy)

// int64_t error_peers(void): the same for -E_PEERS
FN(error_peers)
    ADDR x0, e_peers
    mov x1, #e_peers_len
    b SYM(error_config)
END(error_peers)

// int64_t error_database_busy_recovery(void)
FN(error_database_busy_recovery)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    ADDR x9, e_m_db
    mov x10, #e_m_db_len
    stp x9, x10, [sp, #16]
    ADDR x9, e_m_busy_rec
    mov x10, #e_m_busy_rec_len
    stp x9, x10, [sp, #32]
    ADDR x9, e_h_busy_rec
    mov x10, #e_h_busy_rec_len
    stp x9, x10, [sp, #48]
    ADDR x0, ec_DATABASE_ERROR
    add x1, sp, #16
    mov x2, #2
    add x3, sp, #48
    mov x4, #0
    bl SYM(error_put)
    ldp x29, x30, [sp], #80
    ret
END(error_database_busy_recovery)

// int64_t error_not_initialized(void)
FN(error_not_initialized)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    ADDR x9, e_m_not_init
    mov x10, #e_m_not_init_len
    stp x9, x10, [sp, #16]
    ADDR x9, e_h_not_init
    mov x10, #e_h_not_init_len
    stp x9, x10, [sp, #32]
    ADDR x0, ec_NOT_INITIALIZED
    add x1, sp, #16
    add x2, sp, #32
    mov x3, #0
    mov x4, #-1
    bl SYM(error_put_retry)
    ldp x29, x30, [sp], #64
    ret
END(error_not_initialized)

// int64_t error_already_initialized(const uint8_t *path, uint64_t n)
FN(error_already_initialized)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_alr_init
    mov x10, #e_m_alr_init_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x9, e_m_squote
    mov x10, #1
    stp x9, x10, [sp, #64]
    ADDR x9, e_h_alr_init
    mov x10, #e_h_alr_init_len
    stp x9, x10, [sp, #80]
    ADDR x0, e_k_path
    mov x1, x19
    mov x2, x20
    add x3, sp, #96
    bl e_ctx_1str
    ADDR x0, ec_ALREADY_INITIALIZED
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #80
    add x4, sp, #96
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(error_already_initialized)

// int64_t error_database_not_found(const uint8_t *path, uint64_t n)
FN(error_database_not_found)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_db_nf
    mov x10, #e_m_db_nf_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x9, e_m_squote
    mov x10, #1
    stp x9, x10, [sp, #64]
    ADDR x9, e_h_db_nf
    mov x10, #e_h_db_nf_len
    stp x9, x10, [sp, #80]
    ADDR x0, e_k_path
    mov x1, x19
    mov x2, x20
    add x3, sp, #96
    bl e_ctx_1str
    ADDR x0, ec_DATABASE_NOT_FOUND
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #80
    add x4, sp, #96
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(error_database_not_found)

// int64_t error_database_locked(const uint8_t *path, uint64_t n)
FN(error_database_locked)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_db_lock
    mov x10, #e_m_db_lock_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_path
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_DATABASE_LOCKED
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_database_locked)

// int64_t error_write_lock_timeout(const char *role, const uint8_t *path, uint64_t path_n, int64_t timeout_ms, uint64_t retryable)
FN(error_write_lock_timeout)
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // role C str
    mov x20, x1                     // path.p
    mov x21, x2                     // path.n
    mov x22, x3                     // timeout_ms
    mov x23, x4                     // retryable
    mov x0, x19
    bl e_c_len
    mov x24, x0                     // role_len
    // Format timeout_ms into [sp, #64..79]
    mov x0, x22
    add x1, sp, #64
    bl e_i64_str
    // Context: {"lock_role": jtext(role), "path": jtext(path), "timeout_ms": num}
    mov x0, x19
    mov x1, x24
    add x2, sp, #80                 // jvals[0]
    bl SYM(err_jtext)
    mov x0, x20
    mov x1, x21
    add x2, sp, #96                 // jvals[1]
    bl SYM(err_jtext)
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #112]         // jvals[2] = timeout_ms decimal
    ADDR x9, e_k_lock_role
    ADDR x10, e_k_path
    ADDR x11, e_k_timeout_ms
    stp x9, x10, [sp, #128]
    str x11, [sp, #144]
    add x0, sp, #128
    add x1, sp, #80
    mov x2, #3
    add x3, sp, #160                // ctx STR
    bl SYM(err_ctx_object)
    // Message: 6 parts at [sp, #80..175]? Put parts at [sp, #80..175]? No, ctx is at 160!
    // Put ctx at [sp, #208..223] by copying!
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #208]
    // 6 parts at [sp, #80..175]
    ADDR x9, e_m_wlt1
    mov x10, #e_m_wlt1_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #96]
    ADDR x9, e_m_wlt2
    mov x10, #e_m_wlt2_len
    stp x9, x10, [sp, #112]
    stp x19, x24, [sp, #128]
    ADDR x9, e_m_wlt3
    mov x10, #e_m_wlt3_len
    stp x9, x10, [sp, #144]
    stp x20, x21, [sp, #160]
    add x0, sp, #80
    mov x1, #6
    add x2, sp, #176                // msg STR
    bl e_cat
    // Hint at [sp, #192..207]
    cbz x23, 1f
    ADDR x9, e_h_wlt_r
    mov x10, #e_h_wlt_r_len
    b 2f
1:  ADDR x9, e_h_wlt_nr
    mov x10, #e_h_wlt_nr_len
2:  stp x9, x10, [sp, #192]
    ADDR x0, ec_DATABASE_LOCKED
    add x1, sp, #176
    add x2, sp, #192
    add x3, sp, #208
    cmp x23, #0
    cset x4, ne
    bl SYM(error_put_retry)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret
END(error_write_lock_timeout)

// int64_t error_schema_mismatch(int64_t expected, int64_t found)
FN(error_schema_mismatch)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x19
    add x1, sp, #32                 // jvals[0] = expected
    bl e_i64_str
    mov x0, x20
    add x1, sp, #48                 // jvals[1] = found
    bl e_i64_str
    ADDR x9, e_k_expected
    ADDR x10, e_k_found
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #144                // ctx
    bl SYM(err_ctx_object)
    ADDR x9, e_m_sch1
    mov x10, #e_m_sch1_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [sp, #96]
    ADDR x9, e_m_sch2
    mov x10, #e_m_sch2_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #128]
    ADDR x0, ec_SCHEMA_MISMATCH
    add x1, sp, #80
    mov x2, #4
    mov x3, #0
    add x4, sp, #144
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(error_schema_mismatch)

// int64_t error_sync_conflict(const uint8_t *msg, uint64_t n)
FN(error_sync_conflict)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_sc
    mov x10, #e_m_sc_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_message
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_SYNC_CONFLICT
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_sync_conflict)

// int64_t error_sync_conflict_wrapped(const uint8_t *wrap, uint64_t wrap_n, const uint8_t *msg, uint64_t msg_n)
// Emits SYNC_CONFLICT with message "<wrap>: Sync conflict: <msg>" and context {"message": msg, "wrapper_context": wrap}.
FN(error_sync_conflict_wrapped)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]   = jvals[2] (32B)
    // [sp, #80..95]   = keys[2] (16B)
    // [sp, #96..111]  = ctx STR (16B)
    // [sp, #112..159] = parts[3] (48B)
    mov x19, x0                     // wrap.p
    mov x20, x1                     // wrap.n
    mov x21, x2                     // msg.p
    mov x22, x3                     // msg.n
    mov x0, x21
    mov x1, x22
    add x2, sp, #48                 // jvals[0] = jtext(msg)
    bl SYM(err_jtext)
    mov x0, x19
    mov x1, x20
    add x2, sp, #64                 // jvals[1] = jtext(wrap)
    bl SYM(err_jtext)
    ADDR x9, e_k_message
    ADDR x10, e_k_wrapper_context
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96                 // ctx STR
    bl SYM(err_ctx_object)
    stp x19, x20, [sp, #112]        // parts[0] = wrap
    ADDR x9, e_m_sc_wrap
    mov x10, #e_m_sc_wrap_len
    stp x9, x10, [sp, #128]         // parts[1] = ": Sync conflict: "
    stp x21, x22, [sp, #144]        // parts[2] = msg
    ADDR x0, ec_SYNC_CONFLICT
    add x1, sp, #112
    mov x2, #3
    mov x3, #0
    add x4, sp, #96
    bl SYM(error_put)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(error_sync_conflict_wrapped)

// int64_t error_io(const uint8_t *msg, uint64_t n)
FN(error_io)
    ADDR x9, e_busy_db
    cmp x0, x9
    b.ne 1f
    b SYM(error_database)
1:  ADDR x9, e_peers
    cmp x0, x9
    b.ne 2f
    b SYM(error_config)
2:  mov x3, x0
    mov x4, x1
    ADDR x0, ec_IO_ERROR
    ADDR x1, e_m_io
    mov x2, #e_m_io_len
    b e_emit_plain
END(error_io)

// int64_t error_json(const uint8_t *msg, uint64_t n)
FN(error_json)
    mov x3, x0
    mov x4, x1
    ADDR x0, ec_JSON_ERROR
    ADDR x1, e_m_json
    mov x2, #e_m_json_len
    b e_emit_plain
END(error_json)

// int64_t error_yaml(const uint8_t *msg, uint64_t n)
FN(error_yaml)
    mov x3, x0
    mov x4, x1
    ADDR x0, ec_YAML_ERROR
    ADDR x1, e_m_yaml
    mov x2, #e_m_yaml_len
    b e_emit_plain
END(error_yaml)

// int64_t error_internal(const uint8_t *msg, uint64_t n)
FN(error_internal)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_int
    mov x10, #e_m_int_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_message
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_INTERNAL_ERROR
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_internal)

// int64_t error_jsonl_parse(int64_t line, const uint8_t *reason, uint64_t n)
FN(error_jsonl_parse)
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // line
    mov x20, x1                     // reason.p
    mov x21, x2                     // reason.n
    mov x0, x19
    add x1, sp, #48                 // line_str = jvals[0]
    bl e_i64_str
    mov x0, x20
    mov x1, x21
    add x2, sp, #64                 // jvals[1] = jtext(reason)
    bl SYM(err_jtext)
    ADDR x9, e_k_line
    ADDR x10, e_k_reason
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #176                // ctx
    bl SYM(err_ctx_object)
    // Hint: "Check line " + line + " of the JSONL file for syntax errors."
    ADDR x9, e_h_jp1
    mov x10, #e_h_jp1_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #112]
    ADDR x9, e_h_jp2
    mov x10, #e_h_jp2_len
    stp x9, x10, [sp, #128]
    add x0, sp, #96
    mov x1, #3
    add x2, sp, #192                // hint STR
    bl e_cat
    // Msg: "JSONL parse error at line " + line + ": " + reason
    ADDR x9, e_m_jp1
    mov x10, #e_m_jp1_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #112]
    ADDR x9, e_m_colon_sp
    mov x10, #e_m_colon_sp_len
    stp x9, x10, [sp, #128]
    stp x20, x21, [sp, #144]
    ADDR x0, ec_JSONL_PARSE_ERROR
    add x1, sp, #96
    mov x2, #4
    add x3, sp, #192
    add x4, sp, #176
    bl SYM(error_put)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret
END(error_jsonl_parse)

// int64_t error_prefix_mismatch(const STR *expected, const STR *found)
FN(error_prefix_mismatch)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // expected STR*
    mov x20, x1                     // found STR*
    ldp x0, x1, [x19]
    add x2, sp, #32
    bl SYM(err_jtext)
    ldp x0, x1, [x20]
    add x2, sp, #48
    bl SYM(err_jtext)
    ADDR x9, e_k_expected
    ADDR x10, e_k_found
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #176                // ctx
    bl SYM(err_ctx_object)
    ADDR x9, e_m_pm1
    mov x10, #e_m_pm1_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #96]
    ADDR x9, e_m_pm2
    mov x10, #e_m_pm2_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #128]
    ADDR x9, e_m_squote
    mov x10, #1
    stp x9, x10, [sp, #144]
    ADDR x0, ec_PREFIX_MISMATCH
    add x1, sp, #80
    mov x2, #5
    mov x3, #0
    add x4, sp, #176
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(error_prefix_mismatch)

// int64_t error_import_collision(int64_t count)
FN(error_import_collision)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    add x1, sp, #16                 // jvals[0] = count
    bl e_i64_str
    ADDR x9, e_k_col_cnt
    str x9, [sp, #32]
    add x0, sp, #32
    add x1, sp, #16
    mov x2, #1
    add x3, sp, #112                // ctx
    bl SYM(err_ctx_object)
    ADDR x9, e_m_ic1
    mov x10, #e_m_ic1_len
    stp x9, x10, [sp, #48]
    ldp x9, x10, [sp, #16]
    stp x9, x10, [sp, #64]
    ADDR x9, e_m_ic2
    mov x10, #e_m_ic2_len
    stp x9, x10, [sp, #80]
    ADDR x9, e_h_ic
    mov x10, #e_h_ic_len
    stp x9, x10, [sp, #128]
    ADDR x0, ec_IMPORT_COLLISION
    add x1, sp, #48
    mov x2, #3
    add x3, sp, #128
    add x4, sp, #112
    bl SYM(error_put)
    ldp x29, x30, [sp], #144
    ret
END(error_import_collision)

// int64_t error_dependency_cycle(const uint8_t *path, uint64_t n)
FN(error_dependency_cycle)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_cyc
    mov x10, #e_m_cyc_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x9, e_h_cyc
    mov x10, #e_h_cyc_len
    stp x9, x10, [sp, #64]
    ADDR x0, e_k_cycle_path
    mov x1, x19
    mov x2, x20
    add x3, sp, #80
    bl e_ctx_1str
    ADDR x0, ec_CYCLE_DETECTED
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #80
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_dependency_cycle)

// const STR *link_outside(const STR *type, const STR *id, const STR *target) -> 0, or that one of the two that is an issue of another project, if
// the link is one of a child to its parent: br refuses it (validate_parent_child_endpoints)
FN(link_outside)
    ldp x9, x10, [x0]
    cmp x10, #12
    b.ne 8f
    ADDR x11, je_parent
1:  ldrb w12, [x9], #1
    ldrb w13, [x11], #1
    sub w14, w12, #'A'
    cmp w14, #26
    b.hs 2f
    orr w12, w12, #0x20
2:  cmp w12, w13
    b.ne 8f
    subs x10, x10, #1
    b.ne 1b
    mov x0, x1
3:  ldp x9, x10, [x0]
    cmp x10, #9
    b.lo 5f
    ADDR x11, je_external
    mov x10, #9
4:  ldrb w12, [x9], #1
    ldrb w13, [x11], #1
    cmp w12, w13
    b.ne 5f
    subs x10, x10, #1
    b.ne 4b
    ret
5:  cmp x0, x2
    b.eq 8f
    mov x0, x2
    b 3b
8:  mov x0, #0
    ret
END(link_outside)

// int64_t link_refused(const STR *type, const STR *id, const STR *target) -> 0, or the status of br's refusal of such a link
//   x19 what link_outside found  x20 the field's name  x21 CTX_OUT_LEN
FN(link_refused)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] STR
    mov x19, x1
    bl SYM(link_outside)
    cbz x0, 9f
    ADDR x20, je_f_from
    cmp x0, x19
    b.eq 1f
    ADDR x20, je_f_to
1:  mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, je_dep_local
    mov x1, #je_dep_local_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    mov x0, x20
    ldp x1, x2, [sp, #48]
    bl SYM(error_validation)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(link_refused)

// int64_t error_self_dependency(const uint8_t *id, uint64_t n)
FN(error_self_dependency)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_sdep
    mov x10, #e_m_sdep_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x9, e_h_sdep
    mov x10, #e_h_sdep_len
    stp x9, x10, [sp, #64]
    ADDR x0, e_k_id
    mov x1, x19
    mov x2, x20
    add x3, sp, #80
    bl e_ctx_1str
    ADDR x0, ec_SELF_DEPENDENCY
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #80
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_self_dependency)

// int64_t error_dependency_not_found(const uint8_t *id, uint64_t n)
FN(error_dependency_not_found)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, e_m_dnf
    mov x10, #e_m_dnf_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, e_k_id
    mov x1, x19
    mov x2, x20
    add x3, sp, #64
    bl e_ctx_1str
    ADDR x0, ec_DEPENDENCY_NOT_FOUND
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(error_dependency_not_found)

// int64_t error_duplicate_dependency(const STR *from, const STR *to)
FN(error_duplicate_dependency)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    add x2, sp, #32
    bl SYM(err_jtext)
    ldp x0, x1, [x20]
    add x2, sp, #48
    bl SYM(err_jtext)
    ADDR x9, e_k_from
    ADDR x10, e_k_to
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #160
    bl SYM(err_ctx_object)
    ADDR x9, e_m_ddup1
    mov x10, #e_m_ddup1_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #96]
    ADDR x9, e_m_ddup2
    mov x10, #e_m_ddup2_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #128]
    ADDR x0, ec_DUPLICATE_DEPENDENCY
    add x1, sp, #80
    mov x2, #4
    mov x3, #0
    add x4, sp, #160
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(error_duplicate_dependency)

// int64_t error_has_dependents(const uint8_t *id, uint64_t n, int64_t count)
FN(error_has_dependents)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x19
    mov x1, x20
    add x2, sp, #48                 // jvals[0]
    bl SYM(err_jtext)
    mov x0, x21
    add x1, sp, #64                 // jvals[1] = count
    bl e_i64_str
    ADDR x9, e_k_id
    ADDR x10, e_k_dep_cnt
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #160                // ctx
    bl SYM(err_ctx_object)
    ADDR x9, e_m_hdep1
    mov x10, #e_m_hdep1_len
    stp x9, x10, [sp, #80]
    stp x19, x20, [sp, #96]
    ADDR x9, e_m_hdep2
    mov x10, #e_m_hdep2_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #128]
    ADDR x9, e_m_hdep3
    mov x10, #e_m_hdep3_len
    stp x9, x10, [sp, #144]
    ADDR x9, e_h_hdep
    mov x10, #e_h_hdep_len
    stp x9, x10, [sp, #176]
    ADDR x0, ec_HAS_DEPENDENTS
    add x1, sp, #80
    mov x2, #5
    add x3, sp, #176
    add x4, sp, #160
    bl SYM(error_put)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(error_has_dependents)

// e_skip_hint(x0 = reason_p, x1 = reason_n, x2 = STR *out)
e_skip_hint:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x2, e_sk_blk
    mov x3, #e_sk_blk_len
    bl e_contains
    cbz x0, 1f
    ADDR x9, e_h_sk_blk
    mov x10, #e_h_sk_blk_len
    b 9f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, e_sk_oc
    mov x3, #e_sk_oc_len
    bl e_contains
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, e_sk_ci
    mov x3, #e_sk_ci_len
    bl e_contains
    cbz x0, 3f
2:  ADDR x9, e_h_sk_ch
    mov x10, #e_h_sk_ch_len
    b 9f
3:  ADDR x9, e_h_sk_def
    mov x10, #e_h_sk_def_len
9:  stp x9, x10, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t error_nothing_to_do(const uint8_t *reason, uint64_t n)
FN(error_nothing_to_do)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x2, sp, #64                 // hint
    bl e_skip_hint
    ADDR x0, e_k_reason
    mov x1, x19
    mov x2, x20
    add x3, sp, #80                 // ctx
    bl e_ctx_1str
    ADDR x9, e_m_ntd
    mov x10, #e_m_ntd_len
    stp x9, x10, [sp, #32]
    stp x19, x20, [sp, #48]
    ADDR x0, ec_NOTHING_TO_DO
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #80
    bl SYM(error_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_nothing_to_do)

// int64_t error_close_incomplete(int64_t closed, int64_t skipped, const uint8_t *summary, uint64_t n)
FN(error_close_incomplete)
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // closed
    mov x20, x1                     // skipped
    mov x21, x2                     // summary.p
    mov x22, x3                     // summary.n
    mov x0, x19
    add x1, sp, #48                 // jvals[0] = closed
    bl e_i64_str
    mov x0, x20
    add x1, sp, #64                 // jvals[1] = skipped
    bl e_i64_str
    mov x0, x21
    mov x1, x22
    add x2, sp, #80                 // jvals[2] = jtext(summary)
    bl SYM(err_jtext)
    ADDR x9, e_k_closed
    ADDR x10, e_k_skipped
    ADDR x11, e_k_reason
    stp x9, x10, [sp, #96]
    str x11, [sp, #112]
    add x0, sp, #96
    add x1, sp, #48
    mov x2, #3
    add x3, sp, #224                // ctx
    bl SYM(err_ctx_object)
    mov x0, x21
    mov x1, x22
    add x2, sp, #240                // hint
    bl e_skip_hint
    // 6 parts at [sp, #128..223]
    ADDR x9, e_m_ci1
    mov x10, #e_m_ci1_len
    stp x9, x10, [sp, #128]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #144]
    ADDR x9, e_m_ci2
    mov x10, #e_m_ci2_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #176]
    ADDR x9, e_m_ci3
    mov x10, #e_m_ci3_len
    stp x9, x10, [sp, #192]
    stp x21, x22, [sp, #208]
    ADDR x0, ec_CLOSE_INCOMPLETE
    add x1, sp, #128
    mov x2, #6
    add x3, sp, #240
    add x4, sp, #224
    bl SYM(error_put)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret
END(error_close_incomplete)

// int64_t error_update_precondition(const STR *id, const STR *expected, const STR *actual)
FN(error_update_precondition)
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // id
    mov x20, x1                     // expected
    mov x21, x2                     // actual
    // Context: 4 fields at jvals [sp, #48..111], keys [sp, #112..143]
    ldp x0, x1, [x19]
    add x2, sp, #48
    bl SYM(err_jtext)
    ldp x0, x1, [x20]
    add x2, sp, #64
    bl SYM(err_jtext)
    ldp x0, x1, [x21]
    add x2, sp, #80
    bl SYM(err_jtext)
    ADDR x9, e_j_false
    mov x10, #e_j_false_len
    stp x9, x10, [sp, #96]
    ADDR x9, e_k_issue_id
    ADDR x10, e_k_exp_upd
    stp x9, x10, [sp, #112]
    ADDR x9, e_k_act_upd
    ADDR x10, e_k_written
    stp x9, x10, [sp, #128]
    add x0, sp, #112
    add x1, sp, #48
    mov x2, #4
    add x3, sp, #256                // ctx
    bl SYM(err_ctx_object)
    // Hint: 3 parts at [sp, #48..95] -> [sp, #272..287]
    ADDR x9, e_h_up1
    mov x10, #e_h_up1_len
    stp x9, x10, [sp, #48]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #64]
    ADDR x9, e_h_up2
    mov x10, #e_h_up2_len
    stp x9, x10, [sp, #80]
    add x0, sp, #48
    mov x1, #3
    add x2, sp, #272                // hint
    bl e_cat
    // Msg: 6 parts at [sp, #144..239]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #144]
    ADDR x9, e_m_up1
    mov x10, #e_m_up1_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #176]
    ADDR x9, e_m_up2
    mov x10, #e_m_up2_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x21]
    stp x9, x10, [sp, #208]
    ADDR x9, e_m_up3
    mov x10, #e_m_up3_len
    stp x9, x10, [sp, #224]
    ADDR x0, ec_UPDATE_PRECONDITION_FAILED
    add x1, sp, #144
    mov x2, #6
    add x3, sp, #272
    add x4, sp, #256
    bl SYM(error_put)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #288
    ret
END(error_update_precondition)

// ============================================================================
// issues.jsonl Error Diagnostics (jsonlerr.rt: S9, S66)
// ============================================================================

// JR: JsonReader (64 bytes)
#define JR_PTR    0
#define JR_LEN    8
#define JR_POS    16
#define JR_ERR_P  24
#define JR_ERR_N  32
#define JR_ERR_LN 40
#define JR_ERR_CL 48
#define JR_BAIL   56
#define JR_SIZE   64

// PDATE: ParsedDate (32 bytes)
#define PD_YEAR   0    // i32
#define PD_MONTH  4    // u32
#define PD_DAY    8    // u32
#define PD_HOUR   12   // u32
#define PD_MIN    16   // u32
#define PD_SEC    20   // u32
#define PD_NANO   24   // u32 (+1e9 for leap second)
#define PD_HAS    28   // u32 (1 if present)
#define PD_SIZE   32

// PDEP: ParsedDep (112 bytes)
#define PDEP_ISSUE_ID 0    // STR
#define PDEP_TARGET   16   // STR
#define PDEP_TYPE     32   // STR
#define PDEP_META     48   // STR (p==0 if None/blank)
#define PDEP_DATE     64   // PDATE (32)
#define PDEP_CUSTOM   96   // u32
#define PDEP_SIZE     112

// PCMT: ParsedComment (96 bytes)
#define PCMT_ID       0    // i64
#define PCMT_ISSUE_ID 8    // STR
#define PCMT_AUTHOR   24   // STR
#define PCMT_BODY     40   // STR
#define PCMT_DATE     56   // PDATE (32)
#define PCMT_SIZE     96

// PISS: ParsedIssue (560 bytes)
#define PI_ID         0    // STR
#define PI_TITLE      16   // STR
#define PI_DESC       32   // STR
#define PI_DESIGN     48   // STR
#define PI_AC         64   // STR
#define PI_PREREQ     80   // STR
#define PI_NOTES      96   // STR
#define PI_STATUS     112  // STR
#define PI_TYPE       128  // STR
#define PI_ASSIGNEE   144  // STR
#define PI_OWNER      160  // STR
#define PI_CREATED_BY 176  // STR
#define PI_EXT_REF    192  // STR
#define PI_SRC_SYS    208  // STR
#define PI_SRC_REPO   224  // STR
#define PI_AGENT_CTX  240  // STR
#define PI_CREATED    256  // PDATE (32)
#define PI_UPDATED    288  // PDATE (32)
#define PI_CLOSED     320  // PDATE (32)
#define PI_DUE        352  // PDATE (32)
#define PI_DEFER      384  // PDATE (32)
#define PI_DELETED    416  // PDATE (32)
#define PI_COMPACTED  448  // PDATE (32)
#define PI_LABELS     480  // STR *
#define PI_NLABELS    488  // u64
#define PI_DEPS       496  // PDEP *
#define PI_NDEPS      504  // u64
#define PI_CMTS       512  // PCMT *
#define PI_NCMTS      520  // u64
#define PI_PRIO       528  // i32
#define PI_EST_MIN    532  // i32
#define PI_HAS_EST    536  // u32
#define PI_FLAGS      540  // u32 (bit0=st_cust, 1=tp_cust, 2=eph, 3=agent_empty, 4=src_repo_empty)
#define PI_LINE       544  // u64
#define PI_SIZE       560

// CMARK: ConflictMarker (32 bytes)
#define CM_LINE   0
#define CM_KIND   8    // 0=Start, 1=Separator, 2=End
#define CM_BRANCH 16   // STR (p==0 for Separator)
#define CM_SIZE   32

// Issue field kinds for table-driven parse_issue_line
#define JK_STR       0
#define JK_OPT_STR   1
#define JK_STATUS    2
#define JK_TYPE      3
#define JK_I32       4
#define JK_OPT_I32   5
#define JK_DATE      6
#define JK_OPT_DATE  7
#define JK_BOOL      8
#define JK_OPT_BOOL  9
#define JK_VEC_STR   10
#define JK_OPT_VSTR  11
#define JK_DEPS      12
#define JK_CMTS      13

// ParsedNum kinds
#define PN_U64   0
#define PN_I64   1
#define PN_FLOAT 2

RODATA
TEXT_LIT je_bad_utf8,    "stream did not contain valid UTF-8"
TEXT_LIT je_at_line,     " at line "
TEXT_LIT je_column,      " column "

TEXT_LIT je_eof_val,     "EOF while parsing a value"
TEXT_LIT je_eof_str,     "EOF while parsing a string"
TEXT_LIT je_eof_list,    "EOF while parsing a list"
TEXT_LIT je_eof_obj,     "EOF while parsing an object"
TEXT_LIT je_exp_val,     "expected value"
TEXT_LIT je_exp_ident,   "expected ident"
TEXT_LIT je_exp_colon,   "expected `:`"
TEXT_LIT je_exp_c_rb,    "expected `,` or `]`"
TEXT_LIT je_exp_c_rc,    "expected `,` or `}`"
TEXT_LIT je_key_str,     "key must be a string"
TEXT_LIT je_trail_c,     "trailing comma"
TEXT_LIT je_trail_ch,    "trailing characters"
TEXT_LIT je_inv_esc,     "invalid escape"
TEXT_LIT je_inv_num,     "invalid number"
TEXT_LIT je_num_oor,     "number out of range"
TEXT_LIT je_lone_sur,    "lone leading surrogate in hex escape"
TEXT_LIT je_end_hex,     "unexpected end of hex escape"
TEXT_LIT je_ctrl_ch,     "control character (\\u0000-\\u001F) found while parsing a string"
TEXT_LIT je_rec_lim,     "recursion limit exceeded"

TEXT_LIT je_inv_type1,   "invalid type: "
TEXT_LIT je_inv_type2,   ", expected "
TEXT_LIT je_inv_val1,    "invalid value: integer `"
TEXT_LIT je_inv_val2,    "`, expected "
TEXT_LIT je_t_null,      "null"
TEXT_LIT je_t_true,      "boolean `true`"
TEXT_LIT je_t_false,     "boolean `false`"
TEXT_LIT je_t_int1,      "integer `"
TEXT_LIT je_t_flt1,      "floating point `"
TEXT_LIT je_t_str1,      "string "
TEXT_LIT je_t_bt,        "`"
TEXT_LIT je_t_seq,       "sequence"
TEXT_LIT je_t_map,       "map"
TEXT_LIT je_neg_zero,    "-0.0"

TEXT_LIT je_e_str,       "a string"
TEXT_LIT je_e_bool,      "a boolean"
TEXT_LIT je_e_i32,       "i32"
TEXT_LIT je_e_i64,       "i64"
TEXT_LIT je_e_u64,       "u64"
TEXT_LIT je_e_seq,       "a sequence"
TEXT_LIT je_e_dt,        "an RFC 3339 formatted date and time string"
TEXT_LIT je_e_issue,     "struct Issue"
TEXT_LIT je_e_id,        "struct PartialId"
TEXT_LIT je_e_dep,       "struct Dependency"
TEXT_LIT je_e_cmt,       "struct Comment"
TEXT_LIT je_e_metadata,  "struct Metadata"
jf_meta_db:              .asciz "database"
jf_meta_jsonl:           .asciz "jsonl_export"
jf_meta_backend:         .asciz "backend"
jf_meta_ret:             .asciz "deletions_retention_days"
TEXT_LIT je_len_n,       "invalid length "
TEXT_LIT je_len_iss,     ", expected struct Issue with 44 elements"
TEXT_LIT je_len_dep,     ", expected struct Dependency with 7 elements"
TEXT_LIT je_len_cmt,     ", expected struct Comment with 5 elements"

TEXT_LIT je_dup_f1,      "duplicate field `"
TEXT_LIT je_miss_f1,     "missing field `"

TEXT_LIT je_ch_prem,     "premature end of input"
TEXT_LIT je_ch_inv,      "input contains invalid characters"
TEXT_LIT je_ch_none,     "no possible date and time matching input"
TEXT_LIT je_ch_oor,      "input is out of range"
TEXT_LIT je_ch_trail,    "trailing input"

TEXT_LIT je_id_ull,      "ull"
TEXT_LIT je_id_rue,      "rue"
TEXT_LIT je_id_alse,     "alse"

TEXT_LIT je_mk_start,    "Start"
TEXT_LIT je_mk_sep,      "Separator"
TEXT_LIT je_mk_end,      "End"
TEXT_LIT je_cm_head,     "Merge conflict markers detected in "
TEXT_LIT je_cm_dot_nl,   ".\n"
TEXT_LIT je_cm_tail,     "Resolve conflicts before importing."
TEXT_LIT je_cm_lp,       " ("
TEXT_LIT je_cm_rp,       ")"

TEXT_LIT je_pf_head,     "Preflight checks failed:\n"
TEXT_LIT je_pf_mk1,      "  - no_conflict_markers: Found "
TEXT_LIT je_pf_mk2,      " conflict marker(s): "
TEXT_LIT je_pf_mk_h,     "\n    Hint: Resolve git merge conflicts before importing.\n"
TEXT_LIT je_pf_jv1,      "  - json_valid: Found "
TEXT_LIT je_pf_jv2,      " invalid issue record(s): "
TEXT_LIT je_pf_jv_h,     "\n    Hint: Fix or remove malformed issue records before importing.\n"
TEXT_LIT je_pf_line,     "line "
TEXT_LIT je_pf_semi,     "; "
TEXT_LIT je_pf_more,     " ..."
TEXT_LIT je_pf_dup1,     "Duplicate issue id '"
TEXT_LIT je_pf_sq,       "'"

TEXT_LIT je_dir_inv1,    "Invalid JSON at line "
TEXT_LIT je_dir_val1,    "Validation failed for issue "
TEXT_LIT je_dir_dupin,   "' in "
TEXT_LIT je_dir_ext,     "Duplicate external_ref: "

TEXT_LIT je_v_empty,     "cannot be empty"
TEXT_LIT je_v_nul,       "cannot contain NUL bytes"
TEXT_LIT je_v_105,       "exceeds 105 characters"
TEXT_LIT je_v_idfmt,     "invalid format (expected prefix-hash)"
TEXT_LIT je_v_500,       "exceeds 500 characters"
TEXT_LIT je_v_50st,      "custom status exceeds 50 characters"
TEXT_LIT je_v_50tp,      "custom issue type exceeds 50 characters"
TEXT_LIT je_v_200,       "exceeds 200 characters"
TEXT_LIT je_v_ws,        "cannot contain whitespace"
TEXT_LIT je_v_64lbl,     "exceeds 64 labels"
TEXT_LIT je_v_lbl1,      "label at index "
TEXT_LIT je_v_lbl_e,     ": cannot be empty"
TEXT_LIT je_v_lbl_50,    ": exceeds 50 characters"
TEXT_LIT je_v_lbl_ch,    ": invalid characters (only alphanumeric, hyphen, underscore, colon allowed)"
TEXT_LIT je_v_prio,      "must be 0-4"
TEXT_LIT je_v_before,    "cannot be before created_at"
TEXT_LIT je_v_neg,       "cannot be negative"
TEXT_LIT je_v_maxmin,    "exceeds maximum (525960 minutes / ~1 year)"
TEXT_LIT je_v_cl_req,    "closed issues must set closed_at"
TEXT_LIT je_v_cl_only,   "only closed or tombstone issues may set closed_at"
TEXT_LIT je_comma_sp,    ", "

TEXT_LIT je_cmt_mis1,    "comment issue_id '"
TEXT_LIT je_cmt_mis2,    "' does not match import issue '"
TEXT_LIT je_cmt_dup,     "duplicate import comment id "
TEXT_LIT je_dep_mis1,    "dependency issue_id '"
TEXT_LIT je_dm_1,        "dependencies["
TEXT_LIT je_dm_2,        "].metadata"
TEXT_LIT je_dm_r1,       "dependency metadata must be valid JSON for issue "
TEXT_LIT je_dm_r2,       " -> "
TEXT_LIT je_dm_r3,       " (type="
TEXT_LIT je_dm_r4,       "); found "
TEXT_LIT je_dm_empty,    "empty string"
TEXT_LIT je_dm_hint,     " (suggested fix: replace \"\" with \"{}\")"

TEXT_LIT je_sem1,        "Import semantic verification failed: issue "
TEXT_LIT je_sem2,        " does not match its normalized JSONL payload (differing fields: "
TEXT_LIT je_sem3,        "); rolling back the import"
TEXT_LIT je_w_agent_ctx, "agent_context"
TEXT_LIT je_w_deps,      "dependencies"
TEXT_LIT je_w_src_repo,  "source_repo"
TEXT_LIT je_w_wisp,      "-wisp-"
TEXT_LIT je_w_ext_low,   "external:"
TEXT_LIT je_unp_dt,      "unparseable datetime: "
TEXT_LIT je_cmt_ts1,     "invalid comment timestamp for "
TEXT_LIT je_cmt_ts2,     ": unparseable datetime: "
TEXT_LIT je_dt_z,        "+00:00"
TEXT_LIT je_mv_open,     "Validation errors: ["
TEXT_LIT je_mv_item1,    "ValidationError { field: "
TEXT_LIT je_mv_item2,    ", message: "
TEXT_LIT je_mv_item3,    " }"
TEXT_LIT je_mv_copen,    "{\"errors\":["
TEXT_LIT je_mv_cf1,      "{\"field\":"
TEXT_LIT je_mv_cf2,      ",\"message\":"
TEXT_LIT je_mv_cclose,   "]}"

je_f_cmt_iid:   .asciz "comment.issue_id"
je_f_cmt_id:    .asciz "comment.id"
je_f_dep_iid:   .asciz "dependency.issue_id"
je_f_from:      .asciz "issue_id"
je_f_to:        .asciz "depends_on_id"
je_parent:      .ascii "parent-child"
je_external:    .ascii "external:"
TEXT_LIT je_dep_local, "parent-child dependencies must link local issues: "
je_f_content:   .asciz "content"
je_f_author:    .asciz "author"

// Issue / Dep / Comment field name C strings
jf_id:                 .asciz "id"
jf_title:              .asciz "title"
jf_description:        .asciz "description"
jf_design:             .asciz "design"
jf_acceptance_criteria:.asciz "acceptance_criteria"
jf_prerequisites:      .asciz "prerequisites"
jf_notes:              .asciz "notes"
jf_status:             .asciz "status"
jf_priority:           .asciz "priority"
jf_issue_type:         .asciz "issue_type"
jf_assignee:           .asciz "assignee"
jf_owner:              .asciz "owner"
jf_estimated_minutes:  .asciz "estimated_minutes"
jf_created_at:         .asciz "created_at"
jf_created_by:         .asciz "created_by"
jf_updated_at:         .asciz "updated_at"
jf_closed_at:          .asciz "closed_at"
jf_close_reason:       .asciz "close_reason"
jf_closed_by_session:  .asciz "closed_by_session"
jf_bypassed_policy:    .asciz "bypassed_policy"
jf_bypass_reason:      .asciz "bypass_reason"
jf_policy_gates_fired: .asciz "policy_gates_fired"
jf_due_at:             .asciz "due_at"
jf_defer_until:        .asciz "defer_until"
jf_external_ref:       .asciz "external_ref"
jf_source_system:      .asciz "source_system"
jf_source_repo:        .asciz "source_repo"
jf_source_repo_path:   .asciz "source_repo_path"
jf_agent_context:      .asciz "agent_context"
jf_deleted_at:         .asciz "deleted_at"
jf_deleted_by:         .asciz "deleted_by"
jf_delete_reason:      .asciz "delete_reason"
jf_original_type:      .asciz "original_type"
jf_compaction_level:   .asciz "compaction_level"
jf_compacted_at:       .asciz "compacted_at"
jf_compacted_at_commit:.asciz "compacted_at_commit"
jf_original_size:      .asciz "original_size"
jf_sender:             .asciz "sender"
jf_ephemeral:          .asciz "ephemeral"
jf_pinned:             .asciz "pinned"
jf_is_template:        .asciz "is_template"
jf_labels:             .asciz "labels"
jf_dependencies:       .asciz "dependencies"
jf_comments:           .asciz "comments"
jf_issue_id:           .asciz "issue_id"
jf_depends_on_id:      .asciz "depends_on_id"
jf_type:               .asciz "type"
jf_metadata:           .asciz "metadata"
jf_thread_id:          .asciz "thread_id"
jf_author:             .asciz "author"
jf_text:               .asciz "text"

// Dep built-in types
jdt_0:  .asciz "blocks"
jdt_1:  .asciz "parent-child"
jdt_2:  .asciz "conditional-blocks"
jdt_3:  .asciz "waits-for"
jdt_4:  .asciz "related"
jdt_5:  .asciz "discovered-from"
jdt_6:  .asciz "replies-to"
jdt_7:  .asciz "relates-to"
jdt_8:  .asciz "duplicates"
jdt_9:  .asciz "supersedes"
jdt_10: .asciz "caused-by"

RELRO
.p2align 3
je_dep_names:
    .quad jf_issue_id, 8, jf_depends_on_id, 13, jf_type, 4, jf_created_at, 10, jf_created_by, 10, jf_metadata, 8, jf_thread_id, 9
je_cmt_names:
    .quad jf_id, 2, jf_issue_id, 8, jf_author, 6, jf_text, 4, jf_created_at, 10
// Table of 44 Issue fields in their order: (const char *name, u16 kind, u16 bit, u32 dst_off), 16 bytes each.
// dst_off == 0xffff means discard value after validating syntax/type.
je_issue_fields:
    .quad jf_id
    .hword JK_STR, 0
    .word PI_ID
    .quad jf_title
    .hword JK_STR, 1
    .word PI_TITLE
    .quad jf_description
    .hword JK_OPT_STR, 2
    .word PI_DESC
    .quad jf_design
    .hword JK_OPT_STR, 3
    .word PI_DESIGN
    .quad jf_acceptance_criteria
    .hword JK_OPT_STR, 4
    .word PI_AC
    .quad jf_prerequisites
    .hword JK_OPT_STR, 5
    .word PI_PREREQ
    .quad jf_notes
    .hword JK_OPT_STR, 6
    .word PI_NOTES
    .quad jf_status
    .hword JK_STATUS, 7
    .word PI_STATUS
    .quad jf_priority
    .hword JK_I32, 8
    .word PI_PRIO
    .quad jf_issue_type
    .hword JK_TYPE, 9
    .word PI_TYPE
    .quad jf_assignee
    .hword JK_OPT_STR, 10
    .word PI_ASSIGNEE
    .quad jf_owner
    .hword JK_OPT_STR, 11
    .word PI_OWNER
    .quad jf_estimated_minutes
    .hword JK_OPT_I32, 12
    .word PI_EST_MIN
    .quad jf_created_at
    .hword JK_DATE, 13
    .word PI_CREATED
    .quad jf_created_by
    .hword JK_OPT_STR, 14
    .word PI_CREATED_BY
    .quad jf_updated_at
    .hword JK_DATE, 15
    .word PI_UPDATED
    .quad jf_closed_at
    .hword JK_OPT_DATE, 16
    .word PI_CLOSED
    .quad jf_close_reason
    .hword JK_OPT_STR, 17
    .word 0xffff
    .quad jf_closed_by_session
    .hword JK_OPT_STR, 18
    .word 0xffff
    .quad jf_bypassed_policy
    .hword JK_OPT_BOOL, 19
    .word 0xffff
    .quad jf_bypass_reason
    .hword JK_OPT_STR, 20
    .word 0xffff
    .quad jf_policy_gates_fired
    .hword JK_OPT_VSTR, 21
    .word 0xffff
    .quad jf_due_at
    .hword JK_OPT_DATE, 22
    .word PI_DUE
    .quad jf_defer_until
    .hword JK_OPT_DATE, 23
    .word PI_DEFER
    .quad jf_external_ref
    .hword JK_OPT_STR, 24
    .word PI_EXT_REF
    .quad jf_source_system
    .hword JK_OPT_STR, 25
    .word PI_SRC_SYS
    .quad jf_source_repo
    .hword JK_OPT_STR, 26
    .word PI_SRC_REPO
    .quad jf_source_repo_path
    .hword JK_OPT_STR, 27
    .word 0xffff
    .quad jf_agent_context
    .hword JK_OPT_STR, 28
    .word PI_AGENT_CTX
    .quad jf_deleted_at
    .hword JK_OPT_DATE, 29
    .word PI_DELETED
    .quad jf_deleted_by
    .hword JK_OPT_STR, 30
    .word 0xffff
    .quad jf_delete_reason
    .hword JK_OPT_STR, 31
    .word 0xffff
    .quad jf_original_type
    .hword JK_OPT_STR, 32
    .word 0xffff
    .quad jf_compaction_level
    .hword JK_OPT_I32, 33
    .word 0xffff
    .quad jf_compacted_at
    .hword JK_OPT_DATE, 34
    .word PI_COMPACTED
    .quad jf_compacted_at_commit
    .hword JK_OPT_STR, 35
    .word 0xffff
    .quad jf_original_size
    .hword JK_OPT_I32, 36
    .word 0xffff
    .quad jf_sender
    .hword JK_OPT_STR, 37
    .word 0xffff
    .quad jf_ephemeral
    .hword JK_BOOL, 38
    .word 1                         // 1 => store in PI_FLAGS bit 2
    .quad jf_pinned
    .hword JK_BOOL, 39
    .word 0xffff
    .quad jf_is_template
    .hword JK_BOOL, 40
    .word 0xffff
    .quad jf_labels
    .hword JK_VEC_STR, 41
    .word PI_LABELS
    .quad jf_dependencies
    .hword JK_DEPS, 42
    .word PI_DEPS
    .quad jf_comments
    .hword JK_CMTS, 43
    .word PI_CMTS
    .quad 0
    .hword 0, 0
    .word 0

.p2align 3
je_dep_types:
    .quad jdt_0, jdt_1, jdt_2, jdt_3, jdt_4, jdt_5, jdt_6, jdt_7, jdt_8, jdt_9, jdt_10, 0

.p2align 3
je_done_syns:
    .quad es_done, es_complete, es_completed, es_finished, es_resolved, 0

TEXT

// ---- JsonReader primitives

// jr_set_err(x0 = JR*, x1 = msg_p, x2 = msg_n, x3 = pos) -> returns 1
jr_set_err:
    stp x1, x2, [x0, #JR_ERR_P]
    ldp x9, x10, [x0, #JR_PTR]
    cmp x3, x10
    csel x3, x10, x3, hi
    mov x11, #1                     // line
    mov x12, #0                     // col
    mov x13, #0                     // i
1:  cmp x13, x3
    b.hs 3f
    ldrb w14, [x9, x13]
    cmp w14, #10
    b.ne 2f
    add x11, x11, #1
    mov x12, #0
    b 25f
2:  add x12, x12, #1
25: add x13, x13, #1
    b 1b
3:  stp x11, x12, [x0, #JR_ERR_LN]
    mov x0, #1
    ret

// jr_err(x0 = JR*, x1 = msg_p, x2 = msg_n) -> 1 (at r->pos)
jr_err:
    ldr x3, [x0, #JR_POS]
    b jr_set_err

// jr_peek_err(x0 = JR*, x1 = msg_p, x2 = msg_n) -> 1 (at min(pos+1, len))
jr_peek_err:
    ldr x3, [x0, #JR_POS]
    ldr x9, [x0, #JR_LEN]
    cmp x3, x9
    b.hs 1f
    add x3, x3, #1
1:  b jr_set_err

// jr_skip_ws(x0 = JR*) -> x0 = next byte (0..255), or -1 at EOF
jr_skip_ws:
    ldp x9, x10, [x0, #JR_PTR]
    ldr x11, [x0, #JR_POS]
1:  cmp x11, x10
    b.hs 3f
    ldrb w12, [x9, x11]
    cmp w12, #' '
    b.eq 2f
    cmp w12, #10
    b.eq 2f
    cmp w12, #9
    b.eq 2f
    cmp w12, #13
    b.ne 4f
2:  add x11, x11, #1
    b 1b
3:  str x11, [x0, #JR_POS]
    mov x0, #-1
    ret
4:  str x11, [x0, #JR_POS]
    mov x0, x12
    ret

// jr_parse_ident(x0 = JR*, x1 = expected_p, x2 = expected_n) -> 0 ok, 1 err
jr_parse_ident:
    ldp x9, x10, [x0, #JR_PTR]
    ldr x11, [x0, #JR_POS]
    mov x12, #0
1:  cmp x12, x2
    b.hs 8f
    cmp x11, x10
    b.hs 5f
    ldrb w13, [x9, x11]
    add x11, x11, #1
    ldrb w14, [x1, x12]
    cmp w13, w14
    b.ne 6f
    add x12, x12, #1
    b 1b
5:  str x11, [x0, #JR_POS]
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    b jr_err
6:  str x11, [x0, #JR_POS]
    ADDR x1, je_exp_ident
    mov x2, #je_exp_ident_len
    b jr_err
8:  str x11, [x0, #JR_POS]
    mov x0, #0
    ret

// jr_hex_nibble(w0) -> w0 = 0..15 or -1
jr_hex_nibble:
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls 1f
    sub w1, w0, #'a'
    cmp w1, #5
    b.ls 2f
    sub w1, w0, #'A'
    cmp w1, #5
    b.ls 2f
    mov w0, #-1
    ret
1:  mov w0, w1
    ret
2:  add w0, w1, #10
    ret

// jr_decode_hex4(x0 = JR*, x1 = u32 *out) -> 0 ok, 1 err
jr_decode_hex4:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov w21, #0                     // acc
    mov w22, #0                     // i = 0..3
1:  cmp w22, #4
    b.hs 8f
    ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 5f
    ldrb w0, [x9, x11]
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    bl jr_hex_nibble
    tbnz w0, #31, 6f
    lsl w21, w21, #4
    orr w21, w21, w0
    add w22, w22, #1
    b 1b
5:  mov x0, x19
    ADDR x1, je_eof_str
    mov x2, #je_eof_str_len
    bl jr_err
    b 9f
6:  // Consume remaining hex positions up to 4 (checking EOF first, matching jsonlerr.rt:1429)
    add w22, w22, #1
7:  cmp w22, #4
    b.hs 75f
    ldr x10, [x19, #JR_LEN]
    ldr x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 5b
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    add w22, w22, #1
    b 7b
75: mov x0, x19
    ADDR x1, je_inv_esc
    mov x2, #je_inv_esc_len
    bl jr_err
    b 9f
8:  str w21, [x20]
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jr_push_utf8(x0 = dst, w1 = cp) -> x0 = new dst
jr_push_utf8:
    cmp w1, #0x80
    b.hs 1f
    strb w1, [x0], #1
    ret
1:  cmp w1, #0x800
    b.hs 2f
    lsr w2, w1, #6
    orr w2, w2, #0xc0
    strb w2, [x0], #1
    and w2, w1, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    ret
2:  cmp w1, #0x10000
    b.hs 3f
    lsr w2, w1, #12
    orr w2, w2, #0xe0
    strb w2, [x0], #1
    lsr w2, w1, #6
    and w2, w2, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    and w2, w1, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    ret
3:  lsr w2, w1, #18
    orr w2, w2, #0xf0
    strb w2, [x0], #1
    lsr w2, w1, #12
    and w2, w2, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    lsr w2, w1, #6
    and w2, w2, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    and w2, w1, #0x3f
    orr w2, w2, #0x80
    strb w2, [x0], #1
    ret

// jr_copy(x0 = to, x1 = from, x2 = how many)
jr_copy:
    subs x2, x2, #16
    b.lo 2f
1:  ldp x9, x10, [x1], #16
    stp x9, x10, [x0], #16
    subs x2, x2, #16
    b.hs 1b
2:  adds x2, x2, #16
    b.eq 4f
3:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  ret

// jr_parse_str_body(x0 = JR*, x1 = validate (0/1), x2 = STR *out (or 0 to discard)) -> 0 ok, 1 err
// Opening '"' was already consumed.
jr_parse_str_body:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // jr
    mov x20, x1                     // validate
    mov x21, x2                     // out
    mov x22, #0                     // buf_start
    mov x23, #0                     // buf_cur
    cbz x21, 1f
    ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    add x22, x9, x11
    sub x24, x10, x11               // the rest of the text
    mov x0, x22
    mov x1, x24
    bl SYM(k_plain)
    cmp x0, x24
    b.hs 5f
    ldrb w9, [x22, x0]
    cmp w9, #'"'
    b.ne 4f
    mov x23, x0                     // nothing to decode: all at once
    add x0, x0, #16
    bl SYM(arena_alloc)
    stp x0, x23, [x21]
    mov x1, x22
    mov x2, x23
    bl jr_copy
    ldr x9, [x19, #JR_POS]
    add x9, x9, x23
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 71f
4:  cmp x0, x24                     // how long it is at most: never longer than what is written (even \uXXXX is 6->3 bytes)
    b.hs 5f
    ldrb w9, [x22, x0]
    add x0, x0, #1
    cmp w9, #'"'
    b.eq 5f
    cmp w9, #'\\'
    b.ne 4b
    add x0, x0, #1
    b 4b
5:  cmp x0, x24
    csel x0, x0, x24, lo
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, x0
1:  ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 80f
    ldrb w24, [x9, x11]
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    cmp w24, #'"'
    b.eq 70f
    cmp w24, #'\\'
    b.eq 10f
    cmp w24, #0x20
    b.lo 85f
    cbz x21, 1b
    strb w24, [x23], #1
    b 1b
10: // Backslash escape
    ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 80f
    ldrb w24, [x9, x11]
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    cmp w24, #'"'
    b.eq 19f
    cmp w24, #'\\'
    b.eq 19f
    cmp w24, #'/'
    b.eq 19f
    cmp w24, #'b'
    b.eq 11f
    cmp w24, #'f'
    b.eq 12f
    cmp w24, #'n'
    b.eq 13f
    cmp w24, #'r'
    b.eq 14f
    cmp w24, #'t'
    b.eq 15f
    cmp w24, #'u'
    b.eq 20f
    mov x0, x19
    ADDR x1, je_inv_esc
    mov x2, #je_inv_esc_len
    bl jr_err
    b 99f
11: mov w24, #8
    b 19f
12: mov w24, #12
    b 19f
13: mov w24, #10
    b 19f
14: mov w24, #13
    b 19f
15: mov w24, #9
19: cbz x21, 1b
    strb w24, [x23], #1
    b 1b
20: // \uXXXX
    mov x0, x19
    add x1, sp, #64
    bl jr_decode_hex4
    cbnz x0, 99f
    ldr w24, [sp, #64]
    cbz x20, 1b                     // validate == 0: ignore surrogates & don't store
    mov w9, #0xdc00
    cmp w24, w9
    b.lo 21f
    mov w9, #0xdfff
    cmp w24, w9
    b.ls 82f                        // lone trailing surrogate!
21: mov w9, #0xd800
    cmp w24, w9
    b.lo 28f
    mov w9, #0xdbff
    cmp w24, w9
    b.hi 28f
    // High surrogate: must be followed by \uXXXX low surrogate
    ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 80f
    ldrb w12, [x9, x11]
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    cmp w12, #'\\'
    b.ne 83f
    cmp x11, x10
    b.hs 80f
    ldrb w12, [x9, x11]
    add x11, x11, #1
    str x11, [x19, #JR_POS]
    cmp w12, #'u'
    b.ne 83f
    mov x0, x19
    add x1, sp, #68
    bl jr_decode_hex4
    cbnz x0, 99f
    ldr w12, [sp, #68]
    mov w9, #0xdc00
    cmp w12, w9
    b.lo 82f
    mov w9, #0xdfff
    cmp w12, w9
    b.hi 82f
    mov w9, #0xd800
    sub w24, w24, w9
    mov w9, #0xdc00
    sub w12, w12, w9
    lsl w24, w24, #10
    orr w24, w24, w12
    add w24, w24, #0x10000
28: cbz x21, 1b
    mov x0, x23
    mov w1, w24
    bl jr_push_utf8
    mov x23, x0
    b 1b
70: cbz x21, 71f
    sub x9, x23, x22
    stp x22, x9, [x21]
71: mov x0, #0
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_str
    mov x2, #je_eof_str_len
    bl jr_err
    b 99f
82: mov x0, x19
    ADDR x1, je_lone_sur
    mov x2, #je_lone_sur_len
    bl jr_err
    b 99f
83: mov x0, x19
    ADDR x1, je_end_hex
    mov x2, #je_end_hex_len
    bl jr_err
    b 99f
85: mov x0, x19
    ADDR x1, je_ctrl_ch
    mov x2, #je_ctrl_ch_len
    ldr x3, [x19, #JR_POS]
    cbnz x20, 86f
    sub x3, x3, #1                  // validate == 0 reports pos - 1 (jsonlerr.rt:1509)
86: bl jr_set_err
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// jr_ignore_number(x0 = JR*) -> 0 ok, 1 err (serde_json ignore_integer)
jr_ignore_number:
    ldp x9, x10, [x0, #JR_PTR]
    ldr x11, [x0, #JR_POS]
    cmp x11, x10
    b.hs 80f
    ldrb w12, [x9, x11]
    add x11, x11, #1
    cmp w12, #'0'
    b.ne 1f
    cmp x11, x10
    b.hs 3f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 82f                        // leading zero followed by digit
    b 3f
1:  sub w14, w12, #'1'
    cmp w14, #8
    b.hi 81f
2:  cmp x11, x10
    b.hs 3f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 3f
    add x11, x11, #1
    b 2b
3:  // Optional decimal part
    cmp x11, x10
    b.hs 5f
    ldrb w13, [x9, x11]
    cmp w13, #'.'
    b.ne 5f
    add x11, x11, #1
    mov x15, #0
4:  cmp x11, x10
    b.hs 45f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 45f
    add x11, x11, #1
    mov x15, #1
    b 4b
45: cbz x15, 82f
5:  // Optional exponent
    cmp x11, x10
    b.hs 7f
    ldrb w13, [x9, x11]
    cmp w13, #'e'
    b.eq 55f
    cmp w13, #'E'
    b.ne 7f
55: add x11, x11, #1
    cmp x11, x10
    b.hs 82f
    ldrb w13, [x9, x11]
    cmp w13, #'+'
    b.eq 56f
    cmp w13, #'-'
    b.ne 57f
56: add x11, x11, #1
57: mov x15, #0
6:  cmp x11, x10
    b.hs 65f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 65f
    add x11, x11, #1
    mov x15, #1
    b 6b
65: cbz x15, 82f
7:  str x11, [x0, #JR_POS]
    mov x0, #0
    ret
80: str x11, [x0, #JR_POS]
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    b jr_err
81: str x11, [x0, #JR_POS]
    ADDR x1, je_inv_num
    mov x2, #je_inv_num_len
    b jr_err
82: str x11, [x0, #JR_POS]
    ADDR x1, je_inv_num
    mov x2, #je_inv_num_len
    b jr_peek_err

// jr_parse_num(x0 = JR*, x1 = positive (1/0), x2 = uint64_t *kind_out, x3 = uint64_t *val_out, x4 = STR *raw_out)
// Returns 0 ok, 1 SerdeErr
jr_parse_num:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // jr
    mov x20, x1                     // positive
    mov x21, x2                     // kind_out
    mov x22, x3                     // val_out
    mov x23, x4                     // raw_out
    ldp x9, x10, [x19, #JR_PTR]
    ldr x11, [x19, #JR_POS]
    sub x24, x11, #1
    cmp x20, #0
    csel x24, x11, x24, ne          // num_start
    cmp x11, x10
    b.hs 80f
    ldrb w12, [x9, x11]
    add x11, x11, #1
    mov x25, #0                     // significand
    mov x26, #0                     // bit0=is_float, bit1=nonzero_sig
    mov x15, #0                     // int_digits_after_first_nz (for rough exp)
    cmp w12, #'0'
    b.ne 1f
    cmp x11, x10
    b.hs 10f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 82f
    b 10f
1:  sub w14, w12, #'1'
    cmp w14, #8
    b.hi 81f
    sub w25, w12, #'0'
    orr x26, x26, #2                // nonzero_sig
    mov x6, #10
    mov x7, #0x9999                 // UINT64_MAX / 10 = 1844674407370955161 = 0x1999999999999999
    movk x7, #0x9999, lsl #16
    movk x7, #0x9999, lsl #32
    movk x7, #0x1999, lsl #48
2:  cmp x11, x10
    b.hs 10f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 10f
    add x11, x11, #1
    add x15, x15, #1
    tbnz x26, #0, 2b
    cmp x25, x7
    b.hi 21f
    b.lo 22f
    cmp w14, #5
    b.hi 21f
22: madd x25, x25, x6, x14
    b 2b
21: orr x26, x26, #1                // overflowed u64 -> float
    b 2b

10: // Decimal part
    cmp x11, x10
    b.hs 20f
    ldrb w13, [x9, x11]
    cmp w13, #'.'
    b.ne 20f
    orr x26, x26, #1                // is_float
    add x11, x11, #1
    mov x5, #0                      // any digit
11: cmp x11, x10
    b.hs 12f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 12f
    tbnz x26, #1, 114f
    sub x15, x15, #1                // nothing but zeros so far: this place makes it smaller
114:
    cbz w14, 115f
    orr x26, x26, #2                // nonzero_sig
115:
    add x11, x11, #1
    mov x5, #1
    b 11b
12: cbnz x5, 20f
    str x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 83f
    b 82f

20: // Exponent
    mov x4, #0                      // signed exp value (for f64 range check)
    cmp x11, x10
    b.hs 40f
    ldrb w13, [x9, x11]
    cmp w13, #'e'
    b.eq 21f
    cmp w13, #'E'
    b.ne 40f
21: orr x26, x26, #1                // is_float
    add x11, x11, #1
    mov x5, #1                      // pos_exp
    cmp x11, x10
    b.hs 83f
    ldrb w13, [x9, x11]
    cmp w13, #'+'
    b.eq 22f
    cmp w13, #'-'
    b.ne 23f
    mov x5, #0
22: add x11, x11, #1
23: mov x6, #0                      // any
    mov x7, #0                      // exp (i32)
    mov x12, #10
    mov x16, #0xcccc                // 214748364 = 0x0ccccccc
    movk x16, #0x0ccc, lsl #16
24: cmp x11, x10
    b.hs 28f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 28f
    mov x6, #1
    cmp x7, x16
    b.hi 26f
    b.lo 25f
    cmp w14, #7
    b.hi 26f
25: madd x7, x7, x12, x14
    add x11, x11, #1
    b 24b
26: // i32 exponent overflow
    tbz x26, #1, 27f                // zero sig -> underflow/0 ok
    cbnz x5, 84f                    // pos_exp && nonzero_sig -> number out of range!
27: cmp x11, x10
    b.hs 28f
    ldrb w13, [x9, x11]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 28f
    add x11, x11, #1
    b 27b
28: cbnz x6, 29f
    str x11, [x19, #JR_POS]
    cmp x11, x10
    b.hs 83f
    b 82f
29: mov x4, x7
    cbnz x5, 40f
    neg x4, x4

40: str x11, [x19, #JR_POS]
    cbz x23, 41f
    add x12, x9, x24
    sub x13, x11, x24
    stp x12, x13, [x23]
41: tbnz x26, #0, 50f               // float path
    cbz x20, 42f
    // Positive u64
    mov x9, #PN_U64
    str x9, [x21]
    str x25, [x22]
    mov x0, #0
    b 99f
42: cbz x25, 45f                    // -0 -> Float("-0.0")
    mov x12, #1
    lsl x12, x12, #63               // 9223372036854775808
    cmp x25, x12
    b.hi 50f                        // < i64::MIN -> float
    neg x25, x25
    mov x9, #PN_I64
    str x9, [x21]
    str x25, [x22]
    mov x0, #0
    b 99f
45: mov x9, #PN_FLOAT
    str x9, [x21]
    cbz x23, 46f
    ADDR x9, je_neg_zero
    mov x10, #je_neg_zero_len
    stp x9, x10, [x23]
46: mov x0, #0
    b 99f

50: // Float finiteness check (rough effective exponent = x15 + x4)
    tbz x26, #1, 55f                // zero significand is always finite (0.0)
    add x12, x15, x4
    cmp x12, #309
    b.ge 85f                        // definitely > f64::MAX -> number out of range!
    cmp x12, #307
    b.lt 55f
    add x0, x9, x24                 // about 1e307 to 1e309
    sub x1, x11, x24
    add x2, sp, #80
    bl SYM(f64_parse)
    tbnz x0, #63, 85f
55: mov x9, #PN_FLOAT
    str x9, [x21]
    mov x0, #0
    b 99f

80: str x11, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_err
    b 99f
81: str x11, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_inv_num
    mov x2, #je_inv_num_len
    bl jr_err
    b 99f
82: str x11, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_inv_num
    mov x2, #je_inv_num_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
84: str x11, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_num_oor
    mov x2, #je_num_oor_len
    bl jr_peek_err
    b 99f
85: mov x0, x19
    ADDR x1, je_num_oor
    mov x2, #je_num_oor_len
    bl jr_err
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jr_u64_str(x0 = u64, x1 = STR *out)
jr_u64_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    add x9, sp, #63
    mov x10, x9
    mov x12, #10
1:  udiv x13, x19, x12
    msub x14, x13, x12, x19
    add w14, w14, #'0'
    sub x10, x10, #1
    strb w14, [x10]
    mov x19, x13
    cbnz x19, 1b
    sub x12, x9, x10
    stp x0, x12, [x20]
    mov x13, #0
2:  cmp x13, x12
    b.hs 3f
    ldrb w14, [x10, x13]
    strb w14, [x0, x13]
    add x13, x13, #1
    b 2b
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jr_float_text(x0 = a number as it stands, x1 = its length, x2 = STR *out) -> 0 or NOT_MINE. As serde_json writes that f64
jr_float_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #24] = f64
    mov x19, x2
    add x2, sp, #24
    bl SYM(f64_parse)
    cbnz x0, 8f
    mov x0, #48
    bl SYM(arena_alloc)
    str x0, [x19]
    mov x1, x0
    ldr x0, [sp, #24]
    bl SYM(f64_format)
    str x0, [x19, #8]
    cbz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// A struct may stand as an array too, its fields in their order.
// jr_seq_next(x0 = JR*, x1 = fields read, x2 = fields in all) -> 0: the next one begins here, 1: error, 2: the array ended
jr_seq_next:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl jr_skip_ws
    tbnz x0, #63, 5f
    cmp w0, #']'
    b.eq 4f
    cmp x20, x21
    b.eq 2f                         // all are read
    cbz x20, 3f
    cmp w0, #','
    b.ne 6f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 7f
    cmp w0, #']'
    b.eq 8f
    b 3f
2:  cmp w0, #','
    b.ne 21f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.eq 8f
21: ADDR x1, je_trail_ch
    mov x2, #je_trail_ch_len
    b 88f
3:  mov x0, #0
    b 9f
4:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, #2
    b 9f
5:  ADDR x1, je_eof_list
    mov x2, #je_eof_list_len
    b 88f
6:  ADDR x1, je_exp_c_rb
    mov x2, #je_exp_c_rb_len
    b 88f
7:  ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    b 88f
8:  ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
88: mov x0, x19
    bl jr_peek_err
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jr_seq_short(x0 = JR*, x1 = bits of the fields read, x2 = bits of those that have no default, x3, x4 = the end of the message) -> 0, or 1: error
jr_seq_short:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR; [sp, #48..95] = STR[3]
    mov x19, x0
    mvn x1, x1
    and x1, x1, x2
    cbz x1, 3f
    stp x3, x4, [sp, #80]
    mov x0, #0                      // the first that isn't there
1:  tbnz x1, #0, 2f
    lsr x1, x1, #1
    add x0, x0, #1
    b 1b
2:  add x1, sp, #64
    bl jr_u64_str
    ADDR x9, je_len_n
    mov x10, #je_len_n_len
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    mov x1, #3
    add x2, sp, #32
    bl e_cat
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl jr_err
    b 9f
3:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// jr_unexpected_type(x0 = JR*, x1 = exp_p, x2 = exp_n) -> 1 (SerdeErr) or NOT_MINE
jr_unexpected_type:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl jr_skip_ws
    tbnz x0, #63, 80f
    mov x22, x0
    cmp x22, #'n'
    b.eq 1f
    cmp x22, #'t'
    b.eq 2f
    cmp x22, #'f'
    b.eq 3f
    cmp x22, #'-'
    b.eq 4f
    sub w9, w22, #'0'
    cmp w9, #9
    b.ls 5f
    cmp x22, #'"'
    b.eq 6f
    cmp x22, #'['
    b.eq 7f
    cmp x22, #'{'
    b.eq 8f
    mov x0, x19
    ADDR x1, je_exp_val
    mov x2, #je_exp_val_len
    bl jr_peek_err
    b 99f
1:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 99f
    ADDR x9, je_t_null
    mov x10, #je_t_null_len
    stp x9, x10, [sp, #48]
    b 50f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_rue
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 99f
    ADDR x9, je_t_true
    mov x10, #je_t_true_len
    stp x9, x10, [sp, #48]
    b 50f
3:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_alse
    mov x2, #4
    bl jr_parse_ident
    cbnz x0, 99f
    ADDR x9, je_t_false
    mov x10, #je_t_false_len
    stp x9, x10, [sp, #48]
    b 50f
4:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x1, #0
    b 55f
5:  mov x1, #1
55: mov x0, x19
    add x2, sp, #64                 // kind
    add x3, sp, #72                 // val
    add x4, sp, #80                 // raw STR
    bl jr_parse_num
    cbnz x0, 99f
    ldr x9, [sp, #64]
    cmp x9, #PN_FLOAT
    b.eq 58f
    ldr x0, [sp, #72]
    add x1, sp, #96                 // dec STR
    cmp x9, #PN_U64
    b.ne 56f
    bl jr_u64_str
    b 57f
56: bl e_i64_str
57: ADDR x9, je_t_int1
    mov x10, #je_t_int1_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #128]
    ADDR x9, je_t_bt
    mov x10, #1
    stp x9, x10, [sp, #144]
    add x0, sp, #112
    mov x1, #3
    add x2, sp, #48
    bl e_cat
    b 50f
58: ldp x0, x1, [sp, #80]
    add x2, sp, #80
    bl jr_float_text
    cbnz x0, 95f
    ldp x9, x10, [sp, #80]
    ADDR x11, je_t_flt1
    mov x12, #je_t_flt1_len
    stp x11, x12, [sp, #112]
    stp x9, x10, [sp, #128]
    ADDR x11, je_t_bt
    mov x12, #1
    stp x11, x12, [sp, #144]
    add x0, sp, #112
    mov x1, #3
    add x2, sp, #48
    bl e_cat
    b 50f
6:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #80                 // decoded STR
    bl jr_parse_str_body
    cbnz x0, 99f
    ldp x0, x1, [sp, #80]
    add x2, sp, #96                 // debug_quoted STR
    bl SYM(err_debug_quote)
    ADDR x9, je_t_str1
    mov x10, #je_t_str1_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #128]
    add x0, sp, #112
    mov x1, #2
    add x2, sp, #48
    bl e_cat
    b 50f
7:  ADDR x9, je_t_seq
    mov x10, #je_t_seq_len
    stp x9, x10, [sp, #48]
    b 50f
8:  ADDR x9, je_t_map
    mov x10, #je_t_map_len
    stp x9, x10, [sp, #48]
50: // Build "invalid type: " + found + ", expected " + expected
    ADDR x9, je_inv_type1
    mov x10, #je_inv_type1_len
    stp x9, x10, [sp, #112]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #128]
    ADDR x9, je_inv_type2
    mov x10, #je_inv_type2_len
    stp x9, x10, [sp, #144]
    stp x20, x21, [sp, #160]
    add x0, sp, #112
    mov x1, #4
    add x2, sp, #48
    bl e_cat
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl jr_err
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
95: mov x9, #1
    str x9, [x19, #JR_BAIL]
    mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// jr_expect_eof(x0 = JR*) -> 0 ok, 1 err ("trailing characters")
jr_expect_eof:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl jr_skip_ws
    tbnz x0, #63, 1f
    mov x0, x19
    ADDR x1, je_trail_ch
    mov x2, #je_trail_ch_len
    bl jr_peek_err
    b 2f
1:  mov x0, #0
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_ignore_value(x0 = JR*) -> 0 ok, 1 err (iterative, no recursion limit, exact jsonlerr.rt:1703)
jr_ignore_value:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // jr
    mov x0, #256                    // stack of enclosing '['/'{' bytes
    bl SYM(arena_alloc)
    mov x20, x0                     // stack_buf
    mov x21, #0                     // stack_len
    mov x22, #256                   // stack_cap
    mov w23, #0                     // enclosing (0 = None, '[' or '{')
1:  mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    mov w24, w0                     // peek
    cmp w24, #'n'
    b.eq 10f
    cmp w24, #'t'
    b.eq 11f
    cmp w24, #'f'
    b.eq 12f
    cmp w24, #'-'
    b.eq 13f
    sub w9, w24, #'0'
    cmp w9, #9
    b.ls 14f
    cmp w24, #'"'
    b.eq 15f
    cmp w24, #'['
    b.eq 16f
    cmp w24, #'{'
    b.eq 16f
    mov x0, x19
    ADDR x1, je_exp_val
    mov x2, #je_exp_val_len
    bl jr_peek_err
    b 99f
10: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 99f
    b 20f
11: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_rue
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 99f
    b 20f
12: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_alse
    mov x2, #4
    bl jr_parse_ident
    cbnz x0, 99f
    b 20f
13: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
14: mov x0, x19
    bl jr_ignore_number
    cbnz x0, 99f
    b 20f
15: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #0                      // validate = false
    mov x2, #0
    bl jr_parse_str_body
    cbnz x0, 99f
    b 20f
16: // '[' or '{': push old enclosing if non-zero
    cbz w23, 18f
    cmp x21, x22
    b.lo 17f
    lsl x22, x22, #1
    mov x0, x22
    bl SYM(arena_alloc)
    mov x9, #0
165:
    cmp x9, x21
    b.hs 166f
    ldrb w10, [x20, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 165b
166:
    mov x20, x0
17: strb w23, [x20, x21]
    add x21, x21, #1
18: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov w23, #0                     // taken
    mov w9, #0                      // accept_comma = false
    // w24 = cur_frame ('[' or '{')
    b 25f
20: // Primitive value done
    mov w9, #1                      // accept_comma = true
    cbz w23, 21f
    mov w24, w23
    mov w23, #0
    b 25f
21: cbz x21, 70f                    // done!
    sub x21, x21, #1
    ldrb w24, [x20, x21]
25: // Close loop: w9 = accept_comma (save across jr_skip_ws in [sp, #64]), w24 = cur_frame
    str w9, [sp, #64]
    mov x0, x19
    bl jr_skip_ws
    ldr w9, [sp, #64]
    tbnz x0, #63, 81f
    cmp w0, #','
    b.ne 26f
    cbz w9, 27f
    ldr x10, [x19, #JR_POS]
    add x10, x10, #1
    str x10, [x19, #JR_POS]
    b 30f
26: cmp w24, #'['
    b.ne 265f
    cmp w0, #']'
    b.eq 28f
    b 27f
265:
    cmp w0, #'}'
    b.eq 28f
27: cbz w9, 30f
    mov x0, x19
    cmp w24, #'['
    b.ne 275f
    ADDR x1, je_exp_c_rb
    mov x2, #je_exp_c_rb_len
    bl jr_peek_err
    b 99f
275:
    ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
    bl jr_peek_err
    b 99f
28: // Matching ']' or '}'
    ldr x10, [x19, #JR_POS]
    add x10, x10, #1
    str x10, [x19, #JR_POS]
    cbz x21, 70f
    sub x21, x21, #1
    ldrb w24, [x20, x21]
    mov w9, #1
    b 25b
30: // Next item in cur_frame
    cmp w24, #'{'
    b.ne 35f
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 82f
    cmp w0, #'"'
    b.ne 83f
    ldr x10, [x19, #JR_POS]
    add x10, x10, #1
    str x10, [x19, #JR_POS]
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl jr_parse_str_body
    cbnz x0, 99f
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 82f
    cmp w0, #':'
    b.ne 84f
    ldr x10, [x19, #JR_POS]
    add x10, x10, #1
    str x10, [x19, #JR_POS]
35: mov w23, w24
    b 1b
70: mov x0, #0
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    cmp w24, #'['
    b.ne 82f
    ADDR x1, je_eof_list
    mov x2, #je_eof_list_len
    bl jr_peek_err
    b 99f
82: mov x0, x19
    ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_key_str
    mov x2, #je_key_str_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    bl jr_peek_err
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// jr_parse_strict_value(x0 = JR*, x1 = remaining_depth) -> 0 ok, 1 SerdeErr, NOT_MINE
jr_parse_strict_value:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'n'
    b.eq 1f
    cmp w0, #'t'
    b.eq 2f
    cmp w0, #'f'
    b.eq 3f
    cmp w0, #'-'
    b.eq 4f
    sub w9, w0, #'0'
    cmp w9, #9
    b.ls 5f
    cmp w0, #'"'
    b.eq 6f
    cmp w0, #'['
    b.eq 10f
    cmp w0, #'{'
    b.eq 20f
    mov x0, x19
    ADDR x1, je_exp_val
    mov x2, #je_exp_val_len
    bl jr_peek_err
    b 99f
1:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    b 99f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_rue
    mov x2, #3
    bl jr_parse_ident
    b 99f
3:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_alse
    mov x2, #4
    bl jr_parse_ident
    b 99f
4:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x1, #0
    b 55f
5:  mov x1, #1
55: mov x0, x19
    add x2, sp, #32
    add x3, sp, #40
    mov x4, #0
    bl jr_parse_num
    b 99f
6:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    mov x2, #0
    bl jr_parse_str_body
    b 99f
10: // Array
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    cbz x20, 81f
    sub x20, x20, #1
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.ne 11f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, #0
    b 99f
11: mov x0, x19
    mov x1, x20
    bl jr_parse_strict_value
    cbnz x0, 99f
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 82f
    cmp w0, #','
    b.ne 12f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.eq 83f
    b 11b
12: cmp w0, #']'
    b.ne 84f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, #0
    b 99f
20: // Object
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    cbz x20, 81f
    sub x20, x20, #1
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #'}'
    b.ne 21f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, #0
    b 99f
21: mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 85f
    cmp w0, #'"'
    b.ne 86f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    mov x2, #0
    bl jr_parse_str_body
    cbnz x0, 99f
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 85f
    cmp w0, #':'
    b.ne 87f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, x20
    bl jr_parse_strict_value
    cbnz x0, 99f
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 85f
    cmp w0, #','
    b.ne 22f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'}'
    b.eq 83f
    b 21b
22: cmp w0, #'}'
    b.ne 88f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, #0
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_rec_lim
    mov x2, #je_rec_lim_len
    bl jr_err
    b 99f
82: mov x0, x19
    ADDR x1, je_eof_list
    mov x2, #je_eof_list_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_exp_c_rb
    mov x2, #je_exp_c_rb_len
    bl jr_peek_err
    b 99f
85: mov x0, x19
    ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    bl jr_peek_err
    b 99f
86: mov x0, x19
    ADDR x1, je_key_str
    mov x2, #je_key_str_len
    bl jr_peek_err
    b 99f
87: mov x0, x19
    ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    bl jr_peek_err
    b 99f
88: mov x0, x19
    ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
    bl jr_peek_err
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- Typed field parsers for JsonReader

// jr_parse_string(x0 = JR*, x1 = STR *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_string:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'"'
    b.ne 9f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    mov x2, x20
    bl jr_parse_str_body
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 10f
9:  mov x0, x19
    ADDR x1, je_e_str
    mov x2, #je_e_str_len
    bl jr_unexpected_type
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_parse_opt_string(x0 = JR*, x1 = STR *out or 0) -> 0 ok (out->p=0 if null), 1 err, NOT_MINE
jr_parse_opt_string:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 10f
    cbz x20, 10f
    stp xzr, xzr, [x20]
    b 10f
2:  mov x0, x19
    mov x1, x20
    bl jr_parse_string
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_parse_bool(x0 = JR*, x1 = u32 *out or 0) -> 0 ok, 1 err, NOT_MINE
jr_parse_bool:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'t'
    b.eq 1f
    cmp w0, #'f'
    b.eq 2f
    mov x0, x19
    ADDR x1, je_e_bool
    mov x2, #je_e_bool_len
    bl jr_unexpected_type
    b 10f
1:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_rue
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 10f
    cbz x20, 10f
    mov w9, #1
    str w9, [x20]
    b 10f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_alse
    mov x2, #4
    bl jr_parse_ident
    cbnz x0, 10f
    cbz x20, 10f
    str wzr, [x20]
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_parse_opt_bool(x0 = JR*) -> 0 ok, 1 err, NOT_MINE
jr_parse_opt_bool:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    b 10f
2:  mov x0, x19
    mov x1, #0
    bl jr_parse_bool
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_parse_int(x0 = JR*, x1 = kind (0=i32, 1=i64, 2=u64), x2 = i64 *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_int:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // jr
    mov x20, x1                     // kind (0=i32, 1=i64, 2=u64)
    mov x21, x2                     // out
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'-'
    b.eq 1f
    sub w9, w0, #'0'
    cmp w9, #9
    b.ls 2f
    mov x0, x19
    cmp x20, #2
    b.eq 82f
    cbnz x20, 81f
    ADDR x1, je_e_i32
    mov x2, #je_e_i32_len
    bl jr_unexpected_type
    b 99f
81: ADDR x1, je_e_i64
    mov x2, #je_e_i64_len
    bl jr_unexpected_type
    b 99f
82: ADDR x1, je_e_u64
    mov x2, #je_e_u64_len
    bl jr_unexpected_type
    b 99f
1:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x1, #0
    b 3f
2:  mov x1, #1
3:  mov x0, x19
    add x2, sp, #48                 // kind
    add x3, sp, #56                 // val
    add x4, sp, #64                 // raw STR
    bl jr_parse_num
    cbnz x0, 99f
    ldr x9, [sp, #48]
    ldr x10, [sp, #56]
    cmp x9, #PN_FLOAT
    b.eq 40f
    cbnz x20, 20f
    // i32 check
    cmp x9, #PN_U64
    b.ne 10f
    mov x11, #0xffff
    movk x11, #0x7fff, lsl #16      // 2147483647
    cmp x10, x11
    b.hi 30f
    b 15f
10: mov x11, #-0x80000000
    cmp x10, x11
    b.lt 31f
    mov x11, #0xffff
    movk x11, #0x7fff, lsl #16
    cmp x10, x11
    b.gt 31f
15: cbz x21, 16f
    str x10, [x21]
16: mov x0, #0
    b 99f
20: // i64 or u64 check
    cmp x20, #2
    b.eq 25f
    cmp x9, #PN_U64
    b.ne 15b
    mov x11, #0x7fffffffffffffff
    cmp x10, x11
    b.hi 30f
    b 15b
25: // u64 check: PN_U64 ok, PN_I64 (negative) -> invalid value
    cmp x9, #PN_U64
    b.eq 15b
    b 31f
30: // u64 out of range: "invalid value: integer `<u64>`, expected i32/i64/u64"
    mov x0, x10
    add x1, sp, #80
    bl jr_u64_str
    b 32f
31: // i64 out of range for i32/u64
    mov x0, x10
    add x1, sp, #80
    bl e_i64_str
32: ADDR x9, je_inv_val1
    mov x10, #je_inv_val1_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #112]
    ADDR x9, je_inv_val2
    mov x10, #je_inv_val2_len
    stp x9, x10, [sp, #128]
    ADDR x9, je_e_i32
    mov x10, #je_e_i32_len
    cmp x20, #1
    b.ne 325f
    ADDR x9, je_e_i64
    mov x10, #je_e_i64_len
    b 33f
325:
    cmp x20, #2
    b.ne 33f
    ADDR x9, je_e_u64
    mov x10, #je_e_u64_len
33: stp x9, x10, [sp, #144]
    add x0, sp, #96
    mov x1, #4
    add x2, sp, #80
    bl e_cat
    mov x0, x19
    ldp x1, x2, [sp, #80]
    bl jr_err
    b 99f
40: ldp x0, x1, [sp, #64]
    add x2, sp, #64
    bl jr_float_text
    cbnz x0, 95f
    ldp x9, x10, [sp, #64]
    ADDR x11, je_inv_type1
    mov x12, #je_inv_type1_len
    stp x11, x12, [sp, #96]
    ADDR x11, je_t_flt1
    mov x12, #je_t_flt1_len
    stp x11, x12, [sp, #112]
    stp x9, x10, [sp, #128]
    ADDR x11, je_t_bt
    mov x12, #1
    stp x11, x12, [sp, #144]
    add x0, sp, #96
    mov x1, #4
    add x2, sp, #80
    bl e_cat
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #96]
    ADDR x9, je_inv_type2
    mov x10, #je_inv_type2_len
    stp x9, x10, [sp, #112]
    ADDR x9, je_e_i32
    mov x10, #je_e_i32_len
    cmp x20, #1
    b.ne 435f
    ADDR x9, je_e_i64
    mov x10, #je_e_i64_len
    b 44f
435:
    cmp x20, #2
    b.ne 44f
    ADDR x9, je_e_u64
    mov x10, #je_e_u64_len
44: stp x9, x10, [sp, #128]
    add x0, sp, #96
    mov x1, #3
    add x2, sp, #80
    bl e_cat
    mov x0, x19
    ldp x1, x2, [sp, #80]
    bl jr_err
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
95: mov x9, #1
    str x9, [x19, #JR_BAIL]
    mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// jr_parse_opt_i32(x0 = JR*, x1 = i32 *val_out or 0, x2 = u32 *has_out or 0) -> 0 ok, 1 err, NOT_MINE
jr_parse_opt_i32:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 10f
    cbz x21, 10f
    str wzr, [x21]
    b 10f
2:  mov x0, x19
    mov x1, #0
    add x2, sp, #48
    bl jr_parse_int
    cbnz x0, 10f
    cbz x20, 3f
    ldr x9, [sp, #48]
    str w9, [x20]
3:  cbz x21, 10f
    mov w9, #1
    str w9, [x21]
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Exact chrono RFC 3339 / ISO 8601 datetime parser (jsonlerr.rt:625-1018)

// jr_days_in_month(w0 = year_i32, w1 = month_u32) -> w0 = days
jr_days_in_month:
    cmp w1, #2
    b.eq 2f
    cmp w1, #4
    b.eq 30f
    cmp w1, #6
    b.eq 30f
    cmp w1, #9
    b.eq 30f
    cmp w1, #11
    b.eq 30f
    mov w0, #31
    ret
30: mov w0, #30
    ret
2:  // Leap year: (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0); bias y by +400000 (>= 0)
    sxtw x0, w0
    mov x3, #0x1a80                 // 400000 = 0x61a80
    movk x3, #0x6, lsl #16
    add x0, x0, x3
    tst x0, #3
    b.ne 28f
    mov x2, #100
    udiv x3, x0, x2
    msub x4, x3, x2, x0
    cbnz x4, 29f
    mov x2, #400
    udiv x3, x0, x2
    msub x4, x3, x2, x0
    cbz x4, 29f
28: mov w0, #28
    ret
29: mov w0, #29
    ret

// jr_civil_to_biased(w0 = year_i32, w1 = month, w2 = day) -> x0 = biased days
jr_civil_to_biased:
    sxtw x0, w0
    mov x3, #0x1a80                 // 400000 = 0x61a80
    movk x3, #0x6, lsl #16
    add x0, x0, x3                  // y = year + 400000 (> 0)
    cmp w1, #2
    b.hi 1f
    sub x0, x0, #1
    add w1, w1, #9
    b 2f
1:  sub w1, w1, #3
2:  mov x3, #400
    udiv x4, x0, x3                 // era
    msub x5, x4, x3, x0             // yoe
    mov w6, #153
    mul w6, w6, w1
    add w6, w6, #2
    mov w7, #5
    udiv w6, w6, w7
    add w6, w6, w2
    sub w6, w6, #1                  // doy (u64 in x6)
    mov x7, #365
    mul x7, x5, x7
    lsr x9, x5, #2
    add x7, x7, x9
    mov x9, #100
    udiv x10, x5, x9
    sub x7, x7, x10
    add x7, x7, x6                  // doe
    mov x9, #0x3c91                 // 146097 = 0x23ab1
    mov x9, #0x3ab1
    movk x9, #0x2, lsl #16
    madd x0, x4, x9, x7
    ret

// jr_biased_to_civil(x0 = z, x1 = PDATE *out): stores year, month, day into out
jr_biased_to_civil:
    mov x2, #0x3ab1
    movk x2, #0x2, lsl #16          // 146097
    udiv x3, x0, x2                 // era
    msub x4, x3, x2, x0             // doe
    mov x5, #1460
    udiv x6, x4, x5
    sub x7, x4, x6
    mov x5, #0x8eac                 // 36524 = 0x8eac
    udiv x6, x4, x5
    add x7, x7, x6
    mov x5, #0x3ab0
    movk x5, #0x2, lsl #16          // 146096
    udiv x6, x4, x5
    sub x7, x7, x6
    mov x5, #365
    udiv x8, x7, x5                 // yoe
    mov x5, #400
    madd x9, x3, x5, x8             // y
    mov x5, #365
    mul x10, x8, x5
    lsr x11, x8, #2
    add x10, x10, x11
    mov x5, #100
    udiv x11, x8, x5
    sub x10, x10, x11
    sub x10, x4, x10                // doy
    mov x5, #5
    madd x11, x10, x5, xzr
    add x11, x11, #2
    mov x5, #153
    udiv x11, x11, x5               // mp
    mul x12, x11, x5
    add x12, x12, #2
    mov x5, #5
    udiv x12, x12, x5
    sub x12, x10, x12
    add x12, x12, #1                // day
    cmp x11, #10
    b.hs 1f
    add x13, x11, #3                // month
    b 2f
1:  sub x13, x11, #9
    add x9, x9, #1
2:  mov x5, #0x1a80
    movk x5, #0x6, lsl #16          // 400000
    sub x9, x9, x5                  // year (i32)
    str w9, [x1, #PD_YEAR]
    str w13, [x1, #PD_MONTH]
    str w12, [x1, #PD_DAY]
    ret

// jr_ch_num(x0 = p, x1 = end, x2 = how many digits at most) -> x0 = behind them, x1 = the number, x2 = 0, or what chrono says instead:
// 1 premature end, 2 invalid characters, 3 out of range. A number of 2^32 or more is out of range for whoever asks
.p2align 2
jr_ch_num:
    cmp x0, x1
    b.hs 7f
    mov x3, x0
    mov x4, #0
    mov x5, #10
1:  cbz x2, 3f
    cmp x0, x1
    b.hs 3f
    ldrb w6, [x0]
    sub w6, w6, #'0'
    cmp w6, #10
    b.hs 2f
    madd x4, x4, x5, x6
    lsr x7, x4, #32
    cbnz x7, 9f
    add x0, x0, #1
    sub x2, x2, #1
    b 1b
2:  cmp x0, x3
    b.eq 8f
3:  mov x1, x4
    mov x2, #0
    ret
7:  mov x2, #1
    ret
8:  mov x2, #2
    ret
9:  mov x2, #3
    ret

// jr_ch_next(x0 = p, x1 = end, x2 = the character that has to stand before the number or 0, x3 = the least, x4 = the most) -> as jr_ch_num, for a
// number of two digits. Blanks may stand before both
.p2align 2
jr_ch_next:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    mov x20, x2
    mov x21, x3
    mov x22, x4
    bl SYM(skip_white)
    cbz x20, 1f
    cmp x0, x19
    b.hs 7f
    ldrb w9, [x0]
    cmp w9, w20
    b.ne 8f
    add x0, x0, #1
    mov x1, x19
    bl SYM(skip_white)
1:  mov x1, x19
    mov x2, #2
    bl jr_ch_num
    cbnz x2, 9f
    cmp x1, x21
    b.lo 6f
    cmp x1, x22
    b.ls 9f
6:  mov x2, #3
    b 9f
7:  mov x2, #1
    b 9f
8:  mov x2, #2
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jr_parse_chrono(x0 = b, x1 = len, x2 = PDATE *out, x3 = STR *err_out) -> 0 ok, 1 err: format/parse.rs::parse_rfc3339_relaxed, what may
// stand behind it, and Parsed::to_datetime
jr_parse_chrono:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = month, #100 = day, both 32 bits; [sp, #104] = the zone's seconds
    add x20, x0, x1                 // end
    mov x21, x2                     // out
    mov x22, x3                     // err_out
    mov x1, x20
    bl SYM(skip_white)
    mov x23, x0
    cmp x23, x20
    b.hs 80f
    mov x24, #0                     // a minus
    mov x2, #4
    ldrb w9, [x23]
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.ne 2f
    mov x24, #1
1:  add x23, x23, #1                // with a sign as many digits as there are
    mov x2, #-1
2:  mov x0, x23
    mov x1, x20
    bl jr_ch_num
    mov x23, x0
    cbnz x2, 79f
    mov x9, #0x7fffffff
    add x9, x9, x24
    cmp x1, x9
    b.hi 82f
    mov x27, x1                     // the year
    cbz x24, 3f
    neg x27, x27
3:  mov x0, x23
    mov x1, x20
    mov x2, #'-'
    mov x3, #1
    mov x4, #12
    bl jr_ch_next
    cbnz x2, 79f
    str w1, [sp, #96]
    mov x1, x20
    mov x2, #'-'
    mov x3, #1
    mov x4, #31
    bl jr_ch_next
    cbnz x2, 79f
    str w1, [sp, #100]
    cmp x0, x20
    b.hs 80f
    ldrb w9, [x0], #1
    cmp w9, #' '
    b.eq 4f
    orr w9, w9, #0x20
    cmp w9, #'t'
    b.ne 81f
4:  mov x1, x20
    mov x2, #0
    mov x3, #0
    mov x4, #23
    bl jr_ch_next
    cbnz x2, 79f
    mov x25, x1                     // the hour
    mov x1, x20
    mov x2, #':'
    mov x3, #0
    mov x4, #59
    bl jr_ch_next
    cbnz x2, 79f
    mov x26, x1                     // the minute
    mov x1, x20
    mov x2, #':'
    mov x3, #0
    mov x4, #60
    bl jr_ch_next
    cbnz x2, 79f
    mov x28, x1                     // the second
    mov x23, x0
    mov x24, #0                     // its fraction
    cmp x23, x20
    b.hs 7f
    ldrb w9, [x23]
    cmp w9, #'.'
    b.ne 7f
    add x23, x23, #1
    mov x0, x23
    mov x1, x20
    mov x2, #9
    bl jr_ch_num
    cbnz x2, 79f
    mov x24, x1
    sub x9, x0, x23                 // digits
    mov x10, #10
5:  cmp x9, #9
    b.hs 55f
    mul x24, x24, x10
    add x9, x9, #1
    b 5b
55: mov x23, x0
6:  cmp x23, x20                    // and what stands behind the ninth doesn't count
    b.hs 7f
    ldrb w9, [x23]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 7f
    add x23, x23, #1
    b 6b
7:  mov x0, x23
    mov x1, x20
    bl SYM(skip_white)
    mov x23, x0
    str xzr, [sp, #104]
    sub x9, x20, x23
    cbz x9, 80f
    ldrb w10, [x23]
    cmp x9, #3
    b.lo 8f
    ldrb w11, [x23, #1]
    ldrb w12, [x23, #2]
    orr w13, w10, #0x20
    orr w11, w11, #0x20
    orr w12, w12, #0x20
    cmp w13, #'u'
    b.ne 8f
    cmp w11, #'t'
    b.ne 8f
    cmp w12, #'c'
    b.ne 8f
    add x23, x23, #3
    b 19f
8:  orr w11, w10, #0x20
    cmp w11, #'z'
    b.ne 9f
    add x23, x23, #1
    b 19f
9:  mov x19, #0                     // west
    cmp w10, #'+'
    b.eq 11f
    mov x19, #1
    cmp w10, #'-'
    b.eq 11f
    cmp w10, #0xe2                  // U+2212, a minus sign
    b.ne 81f
    cmp x9, #3
    b.lo 81f
    ldrb w11, [x23, #1]
    ldrb w12, [x23, #2]
    cmp w11, #0x88
    b.ne 81f
    cmp w12, #0x92
    b.ne 81f
    add x23, x23, #2
11: add x23, x23, #1
    sub x9, x20, x23
    cmp x9, #2
    b.lo 80f
    ldrb w10, [x23]
    ldrb w11, [x23, #1]
    sub w10, w10, #'0'
    sub w11, w11, #'0'
    cmp w10, #10
    b.hs 81f
    cmp w11, #10
    b.hs 81f
    mov w12, #10
    madd w10, w10, w12, w11
    mov w12, #3600
    mul w10, w10, w12
    str x10, [sp, #104]
    add x23, x23, #2
12: mov x0, x23                     // colons and blanks, as many as there are
    mov x1, x20
    bl SYM(skip_white)
    mov x23, x0
    cmp x23, x20
    b.hs 80f                        // not without minutes
    ldrb w10, [x23]
    cmp w10, #':'
    b.ne 13f
    add x23, x23, #1
    b 12b
13: sub x9, x20, x23
    cmp x9, #2
    b.lo 80f
    ldrb w11, [x23, #1]
    sub w10, w10, #'0'
    sub w11, w11, #'0'
    cmp w10, #10
    b.hs 81f
    cmp w11, #10
    b.hs 81f
    cmp w10, #6
    b.hs 82f
    mov w12, #10
    madd w10, w10, w12, w11
    mov w12, #60
    mul w10, w10, w12
    ldr x9, [sp, #104]
    add x9, x9, x10
    str x9, [sp, #104]
    add x23, x23, #2
    cbz x19, 19f
    ldr x9, [sp, #104]
    neg x9, x9
    str x9, [sp, #104]
19: mov x0, x23
    mov x1, x20
    bl SYM(skip_white)
    cmp x0, x20
    b.lo 83f                        // trailing input
    mov x10, #0x3ffff               // years from -262143 to 262142
    add x9, x27, x10
    lsl x10, x10, #1
    sub x10, x10, #1
    cmp x9, x10
    b.hi 82f
    mov w0, w27
    ldr w1, [sp, #96]
    bl jr_days_in_month
    ldr w10, [sp, #100]
    cmp w10, w0
    b.hi 82f
    ldr x15, [sp, #104]
    cmp x15, #0
    b.ge 21f
    neg x15, x15
21: mov x9, #0x5180                 // 86400
    movk x9, #1, lsl #16
    cmp x15, x9
    b.hs 82f
    // Leap second adjustment
    cmp w28, #60
    b.ne 25f
    mov w28, #59
    mov w9, #0xca00                 // 1_000_000_000 = 0x3b9aca00
    movk w9, #0x3b9a, lsl #16
    add w24, w24, w9
25: // Normalize to UTC
    sxtw x0, w27
    ldr w1, [sp, #96]
    ldr w2, [sp, #100]
    bl jr_civil_to_biased
    mov x23, x0                     // days
    mov x9, #3600
    mul x10, x25, x9
    mov x9, #60
    madd x10, x26, x9, x10
    add x10, x10, x28               // base_secs
    ldr x15, [sp, #104]
    sub x10, x10, x15               // total_secs
    mov x11, #0x5180
    movk x11, #0x1, lsl #16         // 86400
26: cmp x10, #0
    b.ge 27f
    add x10, x10, x11
    sub x23, x23, #1
    b 26b
27: cmp x10, x11
    b.lt 28f
    sub x10, x10, x11
    add x23, x23, #1
    b 27b
28: mov x0, x23
    mov x1, x21
    str x10, [sp, #104]
    bl jr_biased_to_civil
    ldr x10, [sp, #104]
    mov x9, #3600
    udiv x11, x10, x9               // uh
    msub x10, x11, x9, x10
    mov x9, #60
    udiv x12, x10, x9               // umin
    msub x13, x12, x9, x10          // usec
    str w11, [x21, #PD_HOUR]
    str w12, [x21, #PD_MIN]
    str w13, [x21, #PD_SEC]
    str w24, [x21, #PD_NANO]
    mov w9, #1
    str w9, [x21, #PD_HAS]
    ldr w9, [x21, #PD_YEAR]         // the zone can lead out of the years
    mov w10, #0x3ffff
    add w9, w9, w10
    lsl w10, w10, #1
    sub w10, w10, #1
    cmp w9, w10
    b.hi 84f
    mov x0, #0
    b 99f
79: cmp x2, #2
    b.eq 81f
    b.hi 82f
80: ADDR x9, je_ch_prem
    mov x10, #je_ch_prem_len
    b 89f
81: ADDR x9, je_ch_inv
    mov x10, #je_ch_inv_len
    b 89f
82: ADDR x9, je_ch_oor
    mov x10, #je_ch_oor_len
    b 89f
83: ADDR x9, je_ch_trail
    mov x10, #je_ch_trail_len
    b 89f
84: ADDR x9, je_ch_none
    mov x10, #je_ch_none_len
89: stp x9, x10, [x22]
    mov x0, #1
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t date_read_loose(const uint8_t *p, uint64_t n, DATE *out): each date that chrono's FromStr takes, with its blanks and short numbers, in the
// years 0 to 9999. 0 or NOT_MINE. For where date_read says no: that one is quick, and knows the usual forms
FN(date_read_loose)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = PDATE, [sp, #64] = STR of the error
    mov x19, x2
    add x2, sp, #32
    add x3, sp, #64
    bl jr_parse_chrono
    cbnz x0, 8f
    ldr w0, [sp, #(32 + PD_YEAR)]
    mov w9, #9999
    cmp w0, w9
    b.hi 8f
    ldr w1, [sp, #(32 + PD_MONTH)]
    ldr w2, [sp, #(32 + PD_DAY)]
    bl jr_civil_to_biased
    mov x20, x0
    mov w0, #1970
    mov w1, #1
    mov w2, #1
    bl jr_civil_to_biased
    sub x20, x20, x0
    mov x9, #24
    mul x20, x20, x9
    ldr w10, [sp, #(32 + PD_HOUR)]
    add x20, x20, x10
    mov x9, #60
    ldr w10, [sp, #(32 + PD_MIN)]
    madd x20, x20, x9, x10
    ldr w10, [sp, #(32 + PD_SEC)]
    madd x20, x20, x9, x10
    ldr w10, [sp, #(32 + PD_NANO)]
    str x20, [x19]
    str x10, [x19, #8]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(date_read_loose)

// jr_date_cmp(x0 = const PDATE *a, x1 = const PDATE *b) -> <0, 0, >0
jr_date_cmp:
    ldr w2, [x0, #PD_YEAR]
    ldr w3, [x1, #PD_YEAR]
    cmp w2, w3
    b.ne 1f
    ldr w2, [x0, #PD_MONTH]
    ldr w3, [x1, #PD_MONTH]
    cmp w2, w3
    b.ne 2f
    ldr w2, [x0, #PD_DAY]
    ldr w3, [x1, #PD_DAY]
    cmp w2, w3
    b.ne 2f
    ldr w2, [x0, #PD_HOUR]
    ldr w3, [x1, #PD_HOUR]
    cmp w2, w3
    b.ne 2f
    ldr w2, [x0, #PD_MIN]
    ldr w3, [x1, #PD_MIN]
    cmp w2, w3
    b.ne 2f
    ldr w2, [x0, #PD_SEC]
    ldr w3, [x1, #PD_SEC]
    cmp w2, w3
    b.ne 2f
    ldr w2, [x0, #PD_NANO]
    ldr w3, [x1, #PD_NANO]
    cmp w2, w3
    b.ne 2f
    mov x0, #0
    ret
1:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lt
    ret
2:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lo
    ret

// jr_parse_datetime(x0 = JR*, x1 = PDATE *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_datetime:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'"'
    b.ne 9f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #32                 // decoded STR
    bl jr_parse_str_body
    cbnz x0, 10f
    ldp x0, x1, [sp, #32]
    mov x2, x20
    add x3, sp, #48                 // chrono err STR
    bl jr_parse_chrono
    cbz x0, 10f
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl jr_err
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 10f
9:  mov x0, x19
    ADDR x1, je_e_dt
    mov x2, #je_e_dt_len
    bl jr_unexpected_type
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// jr_parse_opt_datetime(x0 = JR*, x1 = PDATE *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_opt_datetime:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    cbnz x0, 10f
    str wzr, [x20, #PD_HAS]
    b 10f
2:  mov x0, x19
    mov x1, x20
    bl jr_parse_datetime
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jr_parse_vec_str(x0 = JR*, x1 = STR **arr_out or 0, x2 = u64 *cnt_out or 0) -> 0 ok, 1 err, NOT_MINE
jr_parse_vec_str:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // jr
    mov x20, x1                     // arr_out
    mov x21, x2                     // cnt_out
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'['
    b.ne 81f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x22, #0                     // arr
    mov x23, #0                     // cnt
    mov x24, #0                     // cap
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.ne 1f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 70f
1:  mov x0, x19
    add x1, sp, #64
    bl jr_parse_string
    cbnz x0, 99f
    cbz x20, 5f
    cmp x23, x24
    b.lo 3f
    mov x9, #8
    lsl x10, x24, #1
    cmp x24, #0
    csel x24, x10, x9, ne
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    mov x9, #0
2:  cmp x9, x23
    b.hs 25f
    lsl x10, x9, #4
    add x11, x22, x10
    ldp x12, x13, [x11]
    add x11, x0, x10
    stp x12, x13, [x11]
    add x9, x9, #1
    b 2b
25: mov x22, x0
3:  ldp x9, x10, [sp, #64]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
5:  mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 82f
    cmp w0, #','
    b.ne 6f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.eq 83f
    b 1b
6:  cmp w0, #']'
    b.ne 84f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
70: cbz x20, 71f
    str x22, [x20]
    str x23, [x21]
71: mov x0, #0
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_e_seq
    mov x2, #je_e_seq_len
    bl jr_unexpected_type
    b 99f
82: mov x0, x19
    ADDR x1, je_eof_list
    mov x2, #je_eof_list_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_exp_c_rb
    mov x2, #je_exp_c_rb_len
    bl jr_peek_err
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jr_parse_opt_vstr(x0 = JR*) -> 0 ok, 1 err, NOT_MINE
jr_parse_opt_vstr:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    b 10f
2:  mov x0, x19
    mov x1, #0
    mov x2, #0
    bl jr_parse_vec_str
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Helper: jr_dup_or_miss(x0 = JR*, x1 = prefix_p, x2 = prefix_n, x3 = name_cstr, x4 = pos_or_neg1) -> 1
jr_dup_or_miss:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // jr
    mov x20, x3                     // name_cstr
    mov x21, x4                     // pos (-1 => r->pos)
    stp x1, x2, [sp, #48]           // parts[0] = prefix
    mov x0, x20
    bl e_c_len
    stp x20, x0, [sp, #64]          // parts[1] = name
    ADDR x9, je_t_bt
    mov x10, #1
    stp x9, x10, [sp, #80]          // parts[2] = "`"
    add x0, sp, #48
    mov x1, #3
    add x2, sp, #96
    bl e_cat
    mov x0, x19
    ldp x1, x2, [sp, #96]
    tbnz x21, #63, 1f
    mov x3, x21
    bl jr_set_err
    b 2f
1:  bl jr_err
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// jr_lower_ascii_check(x0 = p, x1 = n, x2 = STR *out) -> 0: in small letters
jr_lower_ascii_check:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl e_ascii_lower
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// jr_trim_ascii(x0 = p, x1 = n, x2 = STR *out) -> 0: without white space at both ends
jr_trim_ascii:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x0, x1, [x2]
    mov x0, x2
    bl SYM(text_trim)
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// jr_parse_dep_type(x0 = p, x1 = n, x2 = STR *out, x3 = u32 *custom_out) -> 0 ok, NOT_MINE
jr_parse_dep_type:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    mov x20, x3
    bl jr_lower_ascii_check
    cbnz x0, 9f
    ADDR x21, je_dep_types
1:  ldr x2, [x21]
    cbz x2, 5f
    ldp x0, x1, [x19]
    bl e_str_eq_c
    cbnz x0, 4f
    add x21, x21, #8
    b 1b
4:  str wzr, [x20]
    mov x0, #0
    b 10f
5:  mov w9, #1
    str w9, [x20]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jr_parse_dep_struct(x0 = JR*, x1 = PDEP *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_dep_struct:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // seen_mask (bits 0..6)
    mov x23, #-1                    // fields read of an array, or -1
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'['
    b.ne 1f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x23, #0
.Ljd_seq:
    mov x0, x19
    mov x1, x23
    mov x2, #7
    bl jr_seq_next
    cmp x0, #1
    b.eq 99f
    b.hi .Ljd_seq_end
    ADDR x9, je_dep_names
    add x9, x9, x23, lsl #4
    ldp x9, x10, [x9]
    stp x9, x10, [sp, #64]
    add x23, x23, #1
    b .Ljd_field
.Ljd_seq_end:
    mov x0, x19
    mov x1, x21
    mov x2, #0xf
    ADDR x3, je_len_dep
    mov x4, #je_len_dep_len
    bl jr_seq_short
    cbnz x0, 99f
    b 60f
1:  cmp w0, #'{'
    b.eq 2f
    mov x0, x19
    ADDR x1, je_e_dep
    mov x2, #je_e_dep_len
    bl jr_unexpected_type
    b 99f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #'}'
    b.ne 3f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 60f
3:  mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #'"'
    b.ne 82f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #64                 // key STR
    bl jr_parse_str_body
    cbnz x0, 99f
    ldr x22, [x19, #JR_POS]         // key_end
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #':'
    b.ne 83f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
.Ljd_field:
    ldp x0, x1, [sp, #64]
    ADDR x2, jf_issue_id
    bl e_str_eq_c
    cbz x0, 11f
    tbnz x21, #0, 70f
    orr x21, x21, #1
    mov x0, x19
    add x1, x20, #PDEP_ISSUE_ID
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
11: ldp x0, x1, [sp, #64]
    ADDR x2, jf_depends_on_id
    bl e_str_eq_c
    cbz x0, 12f
    tbnz x21, #1, 71f
    orr x21, x21, #2
    mov x0, x19
    add x1, x20, #PDEP_TARGET
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
12: ldp x0, x1, [sp, #64]
    ADDR x2, jf_type
    bl e_str_eq_c
    cbz x0, 13f
    tbnz x21, #2, 72f
    orr x21, x21, #4
    mov x0, x19
    add x1, sp, #80
    bl jr_parse_string
    cbnz x0, 99f
    ldp x0, x1, [sp, #80]
    add x2, x20, #PDEP_TYPE
    add x3, x20, #PDEP_CUSTOM
    bl jr_parse_dep_type
    cbnz x0, 95f
    b 50f
13: ldp x0, x1, [sp, #64]
    ADDR x2, jf_created_at
    bl e_str_eq_c
    cbz x0, 14f
    tbnz x21, #3, 73f
    orr x21, x21, #8
    mov x0, x19
    add x1, x20, #PDEP_DATE
    bl jr_parse_datetime
    cbnz x0, 99f
    b 50f
14: ldp x0, x1, [sp, #64]
    ADDR x2, jf_created_by
    bl e_str_eq_c
    cbz x0, 15f
    tbnz x21, #4, 74f
    orr x21, x21, #16
    mov x0, x19
    mov x1, #0
    bl jr_parse_opt_string
    cbnz x0, 99f
    b 50f
15: ldp x0, x1, [sp, #64]
    ADDR x2, jf_metadata
    bl e_str_eq_c
    cbz x0, 16f
    tbnz x21, #5, 75f
    orr x21, x21, #32
    mov x0, x19
    add x1, sp, #80
    bl jr_parse_opt_string
    cbnz x0, 99f
    ldp x9, x10, [sp, #80]
    cbz x9, 50f
    // Coerce blank metadata to None (jsonlerr.rt:2754)
    mov x0, x9
    mov x1, x10
    add x2, sp, #96
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x11, [sp, #104]
    cbz x11, 50f
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x20, #PDEP_META]
    b 50f
16: ldp x0, x1, [sp, #64]
    ADDR x2, jf_thread_id
    bl e_str_eq_c
    cbz x0, 17f
    tbnz x21, #6, 76f
    orr x21, x21, #64
    mov x0, x19
    mov x1, #0
    bl jr_parse_opt_string
    cbnz x0, 99f
    b 50f
17: mov x0, x19
    bl jr_ignore_value
    cbnz x0, 99f
50: tbz x23, #63, .Ljd_seq
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #','
    b.ne 51f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'}'
    b.eq 84f
    b 3b
51: cmp w0, #'}'
    b.ne 85f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
60: tbz x21, #0, 61f
    tbz x21, #1, 62f
    tbz x21, #2, 63f
    tbz x21, #3, 64f
    mov x0, #0
    b 99f
61: ADDR x3, jf_issue_id
    b 69f
62: ADDR x3, jf_depends_on_id
    b 69f
63: ADDR x3, jf_type
    b 69f
64: ADDR x3, jf_created_at
69: mov x0, x19
    ADDR x1, je_miss_f1
    mov x2, #je_miss_f1_len
    mov x4, #-1
    bl jr_dup_or_miss
    b 99f
70: ADDR x3, jf_issue_id
    b 79f
71: ADDR x3, jf_depends_on_id
    b 79f
72: ADDR x3, jf_type
    b 79f
73: ADDR x3, jf_created_at
    b 79f
74: ADDR x3, jf_created_by
    b 79f
75: ADDR x3, jf_metadata
    b 79f
76: ADDR x3, jf_thread_id
79: mov x0, x19
    ADDR x1, je_dup_f1
    mov x2, #je_dup_f1_len
    mov x4, x22
    bl jr_dup_or_miss
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    bl jr_peek_err
    b 99f
82: mov x0, x19
    ADDR x1, je_key_str
    mov x2, #je_key_str_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
85: mov x0, x19
    ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
    bl jr_peek_err
    b 99f
95: mov x9, #1
    str x9, [x19, #JR_BAIL]
    mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// jr_parse_cmt_struct(x0 = JR*, x1 = PCMT *out) -> 0 ok, 1 err, NOT_MINE
jr_parse_cmt_struct:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // seen_mask (bits 0..4)
    mov x23, #-1                    // fields read of an array, or -1
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'['
    b.ne 1f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x23, #0
.Ljc_seq:
    mov x0, x19
    mov x1, x23
    mov x2, #5
    bl jr_seq_next
    cmp x0, #1
    b.eq 99f
    b.hi .Ljc_seq_end
    ADDR x9, je_cmt_names
    add x9, x9, x23, lsl #4
    ldp x9, x10, [x9]
    stp x9, x10, [sp, #64]
    add x23, x23, #1
    b .Ljc_field
.Ljc_seq_end:
    mov x0, x19
    mov x1, x21
    mov x2, #0x1f
    ADDR x3, je_len_cmt
    mov x4, #je_len_cmt_len
    bl jr_seq_short
    cbnz x0, 99f
    b 60f
1:  cmp w0, #'{'
    b.eq 2f
    mov x0, x19
    ADDR x1, je_e_cmt
    mov x2, #je_e_cmt_len
    bl jr_unexpected_type
    b 99f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #'}'
    b.ne 3f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 60f
3:  mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #'"'
    b.ne 82f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #64
    bl jr_parse_str_body
    cbnz x0, 99f
    ldr x22, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #':'
    b.ne 83f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
.Ljc_field:
    ldp x0, x1, [sp, #64]
    ADDR x2, jf_id
    bl e_str_eq_c
    cbz x0, 11f
    tbnz x21, #0, 70f
    orr x21, x21, #1
    mov x0, x19
    mov x1, #1                      // i64
    add x2, x20, #PCMT_ID
    bl jr_parse_int
    cbnz x0, 99f
    b 50f
11: ldp x0, x1, [sp, #64]
    ADDR x2, jf_issue_id
    bl e_str_eq_c
    cbz x0, 12f
    tbnz x21, #1, 71f
    orr x21, x21, #2
    mov x0, x19
    add x1, x20, #PCMT_ISSUE_ID
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
12: ldp x0, x1, [sp, #64]
    ADDR x2, jf_author
    bl e_str_eq_c
    cbz x0, 13f
    tbnz x21, #2, 72f
    orr x21, x21, #4
    mov x0, x19
    add x1, x20, #PCMT_AUTHOR
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
13: ldp x0, x1, [sp, #64]
    ADDR x2, jf_text
    bl e_str_eq_c
    cbz x0, 14f
    tbnz x21, #3, 73f
    orr x21, x21, #8
    mov x0, x19
    add x1, x20, #PCMT_BODY
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
14: ldp x0, x1, [sp, #64]
    ADDR x2, jf_created_at
    bl e_str_eq_c
    cbz x0, 15f
    tbnz x21, #4, 74f
    orr x21, x21, #16
    mov x0, x19
    add x1, x20, #PCMT_DATE
    bl jr_parse_datetime
    cbnz x0, 99f
    b 50f
15: mov x0, x19
    bl jr_ignore_value
    cbnz x0, 99f
50: tbz x23, #63, .Ljc_seq
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #','
    b.ne 51f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'}'
    b.eq 84f
    b 3b
51: cmp w0, #'}'
    b.ne 85f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
60: tbz x21, #0, 61f
    tbz x21, #1, 62f
    tbz x21, #2, 63f
    tbz x21, #3, 64f
    tbz x21, #4, 65f
    mov x0, #0
    b 99f
61: ADDR x3, jf_id
    b 69f
62: ADDR x3, jf_issue_id
    b 69f
63: ADDR x3, jf_author
    b 69f
64: ADDR x3, jf_text
    b 69f
65: ADDR x3, jf_created_at
69: mov x0, x19
    ADDR x1, je_miss_f1
    mov x2, #je_miss_f1_len
    mov x4, #-1
    bl jr_dup_or_miss
    b 99f
70: ADDR x3, jf_id
    b 79f
71: ADDR x3, jf_issue_id
    b 79f
72: ADDR x3, jf_author
    b 79f
73: ADDR x3, jf_text
    b 79f
74: ADDR x3, jf_created_at
79: mov x0, x19
    ADDR x1, je_dup_f1
    mov x2, #je_dup_f1_len
    mov x4, x22
    bl jr_dup_or_miss
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    bl jr_peek_err
    b 99f
82: mov x0, x19
    ADDR x1, je_key_str
    mov x2, #je_key_str_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
85: mov x0, x19
    ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
    bl jr_peek_err
    b 99f
95: mov x9, #1
    str x9, [x19, #JR_BAIL]
    mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jr_parse_vec_elem(x0 = JR*, x1 = elem_size, x2 = parse_fn, x3 = void **arr_out, x4 = u64 *cnt_out)
jr_parse_vec_elem:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // jr
    mov x20, x1                     // elem_size
    mov x21, x2                     // parse_fn
    mov x22, x3                     // arr_out
    mov x23, x4                     // cnt_out
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'['
    b.ne 81f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x24, #0                     // arr
    mov x25, #0                     // cnt
    mov x26, #0                     // cap
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.ne 1f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 70f
1:  cmp x25, x26
    b.lo 3f
    mov x9, #4
    lsl x10, x26, #1
    cmp x26, #0
    csel x26, x10, x9, ne
    mul x0, x26, x20
    bl SYM(arena_alloc)
    mov x27, x0                     // new_arr
    mul x9, x25, x20
    mov x10, #0
2:  cmp x10, x9
    b.hs 25f
    ldrb w11, [x24, x10]
    strb w11, [x27, x10]
    add x10, x10, #1
    b 2b
25: mov x24, x27
3:  madd x1, x25, x20, x24
    mov x0, x19
    blr x21
    cbnz x0, 99f
    add x25, x25, #1
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 82f
    cmp w0, #','
    b.ne 6f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #']'
    b.eq 83f
    b 1b
6:  cmp w0, #']'
    b.ne 84f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
70: str x24, [x22]
    str x25, [x23]
    mov x0, #0
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_e_seq
    mov x2, #je_e_seq_len
    bl jr_unexpected_type
    b 99f
82: mov x0, x19
    ADDR x1, je_eof_list
    mov x2, #je_eof_list_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_exp_c_rb
    mov x2, #je_exp_c_rb_len
    bl jr_peek_err
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jr_parse_issue_line(x0 = JR*, x1 = PISS *out) -> 0 ok, 1 SerdeErr, NOT_MINE
jr_parse_issue_line:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #112]
    mov x19, x0                     // jr
    mov x20, x1                     // out (zeroed PISS)
    mov x21, #0                     // seen_mask (u64)
    mov x27, #-1                    // fields read of an array, or -1
    mov w9, #2
    str w9, [x20, #PI_PRIO]         // default priority = 2
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'['
    b.ne 1f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x27, #0
.Lji_seq:
    mov x0, x19
    mov x1, x27
    mov x2, #44
    bl jr_seq_next
    cmp x0, #1
    b.eq 99f
    b.hi .Lji_seq_end
    ADDR x23, je_issue_fields
    add x23, x23, x27, lsl #4
    add x27, x27, #1
    b 11f
.Lji_seq_end:
    mov x0, x19
    mov x1, x21
    mov x2, #0xa003
    ADDR x3, je_len_iss
    mov x4, #je_len_iss_len
    bl jr_seq_short
    cbnz x0, 99f
    b 60f
1:  cmp w0, #'{'
    b.eq 2f
    mov x0, x19
    ADDR x1, je_e_issue
    mov x2, #je_e_issue_len
    ADDR x9, SYM(g_je_line)
    ldr x9, [x9]
    cbz x9, 14f
    ADDR x1, je_e_id
    mov x2, #je_e_id_len
14: bl jr_unexpected_type
    b 99f
2:  ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    cmp w0, #'}'
    b.ne 3f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    b 60f
3:  mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #'"'
    b.ne 82f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #80                 // key STR
    bl jr_parse_str_body
    cbnz x0, 99f
    ldr x22, [x19, #JR_POS]         // key_end
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #':'
    b.ne 83f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]

    // Lookup key in je_issue_fields table
    ADDR x23, je_issue_fields
10: ldr x2, [x23]
    cbz x2, 48f                     // unknown field -> ignore_value
    ldp x0, x1, [sp, #80]
    bl e_str_eq_c
    cbnz x0, 11f
    add x23, x23, #16
    b 10b
11: // Found entry at x23: kind(u16 @8), bit(u16 @10), dst_off(u32 @12)
    ADDR x9, SYM(g_je_line)         // only the id, which is the first
    ldr x9, [x9]
    cbz x9, 12f
    ADDR x9, je_issue_fields
    cmp x9, x23
    b.ne 48f
12:
    ldrh w24, [x23, #8]             // kind
    ldrh w25, [x23, #10]            // bit
    ldr w26, [x23, #12]             // dst_off
    mov x9, #1
    lsl x9, x9, x25
    tst x21, x9
    b.ne 70f                        // duplicate field!
    orr x21, x21, x9

    cmp w24, #JK_STR
    b.eq 20f
    cmp w24, #JK_OPT_STR
    b.eq 21f
    cmp w24, #JK_STATUS
    b.eq 22f
    cmp w24, #JK_TYPE
    b.eq 23f
    cmp w24, #JK_I32
    b.eq 24f
    cmp w24, #JK_OPT_I32
    b.eq 25f
    cmp w24, #JK_DATE
    b.eq 26f
    cmp w24, #JK_OPT_DATE
    b.eq 27f
    cmp w24, #JK_BOOL
    b.eq 28f
    cmp w24, #JK_OPT_BOOL
    b.eq 29f
    cmp w24, #JK_VEC_STR
    b.eq 30f
    cmp w24, #JK_OPT_VSTR
    b.eq 31f
    cmp w24, #JK_DEPS
    b.eq 32f
    // JK_CMTS
    mov x0, x19
    mov x1, #PCMT_SIZE
    ADDR x2, jr_parse_cmt_struct
    add x3, x20, #PI_CMTS
    add x4, x20, #PI_NCMTS
    bl jr_parse_vec_elem
    cbnz x0, 99f
    b 50f

20: // JK_STR
    mov x0, x19
    add x1, x20, x26
    bl jr_parse_string
    cbnz x0, 99f
    b 50f
21: // JK_OPT_STR
    mov x0, x19
    mov x9, #0xffff
    cmp w26, w9
    b.eq 211f
    add x1, x20, x26
    bl jr_parse_opt_string
    cbnz x0, 99f
    // Track explicit empty "" for agent_context and source_repo (semantic verification!)
    cmp w26, #PI_AGENT_CTX
    b.ne 210f
    ldp x9, x10, [x20, #PI_AGENT_CTX]
    cbz x9, 50f
    cbnz x10, 50f
    ldr w11, [x20, #PI_FLAGS]
    orr w11, w11, #8
    str w11, [x20, #PI_FLAGS]
    b 50f
210:
    cmp w26, #PI_SRC_REPO
    b.ne 50f
    ldp x9, x10, [x20, #PI_SRC_REPO]
    cbz x9, 50f
    cbnz x10, 50f
    ldr w11, [x20, #PI_FLAGS]
    orr w11, w11, #16
    str w11, [x20, #PI_FLAGS]
    b 50f
211:
    mov x1, #0
    bl jr_parse_opt_string
    cbnz x0, 99f
    b 50f
22: // JK_STATUS
    mov x0, x19
    add x1, sp, #96
    bl jr_parse_string
    cbnz x0, 99f
    ldp x0, x1, [sp, #96]
    add x2, x20, #PI_STATUS
    bl jr_lower_ascii_check
    cbnz x0, 95f
    // Check built-in statuses (plus "inprogress" -> "in_progress")
    ldp x0, x1, [x20, #PI_STATUS]
    ADDR x2, es_in_progress
    bl e_str_eq_c
    cbnz x0, 50f
    ldp x0, x1, [x20, #PI_STATUS]
    ADDR x2, je_inprogress_s
    bl e_str_eq_c
    cbz x0, 221f
    ADDR x9, es_in_progress
    mov x10, #11
    stp x9, x10, [x20, #PI_STATUS]
    b 50f
221:
    ADDR x25, err_valid_statuses
222:
    ldr x2, [x25]
    cbz x2, 223f
    ldp x0, x1, [x20, #PI_STATUS]
    bl e_str_eq_c
    cbnz x0, 50f
    add x25, x25, #8
    b 222b
223:
    ldr w9, [x20, #PI_FLAGS]
    orr w9, w9, #1                  // status_custom
    str w9, [x20, #PI_FLAGS]
    b 50f
23: // JK_TYPE
    mov x0, x19
    add x1, sp, #96
    bl jr_parse_string
    cbnz x0, 99f
    ldp x0, x1, [sp, #96]
    add x2, x20, #PI_TYPE
    bl jr_lower_ascii_check
    cbnz x0, 95f
    ADDR x25, err_valid_types
231:
    ldr x2, [x25]
    cbz x2, 232f
    ldp x0, x1, [x20, #PI_TYPE]
    bl e_str_eq_c
    cbnz x0, 50f
    add x25, x25, #8
    b 231b
232:
    ldr w9, [x20, #PI_FLAGS]
    orr w9, w9, #2                  // type_custom
    str w9, [x20, #PI_FLAGS]
    b 50f
24: // JK_I32
    mov x0, x19
    mov x1, #0
    add x2, sp, #96
    bl jr_parse_int
    cbnz x0, 99f
    ldr x9, [sp, #96]
    str w9, [x20, #PI_PRIO]
    b 50f
25: // JK_OPT_I32
    mov x0, x19
    mov x9, #0xffff
    cmp w26, w9
    b.eq 251f
    add x1, x20, #PI_EST_MIN
    add x2, x20, #PI_HAS_EST
    bl jr_parse_opt_i32
    cbnz x0, 99f
    b 50f
251:
    mov x1, #0
    mov x2, #0
    bl jr_parse_opt_i32
    cbnz x0, 99f
    b 50f
26: // JK_DATE
    mov x0, x19
    add x1, x20, x26
    bl jr_parse_datetime
    cbnz x0, 99f
    b 50f
27: // JK_OPT_DATE
    mov x0, x19
    add x1, x20, x26
    bl jr_parse_opt_datetime
    cbnz x0, 99f
    b 50f
28: // JK_BOOL
    mov x0, x19
    add x1, sp, #96
    bl jr_parse_bool
    cbnz x0, 99f
    cmp w26, #1
    b.ne 50f
    ldr w9, [sp, #96]
    cbz w9, 50f
    ldr w10, [x20, #PI_FLAGS]
    orr w10, w10, #4                // ephemeral
    str w10, [x20, #PI_FLAGS]
    b 50f
29: // JK_OPT_BOOL
    mov x0, x19
    bl jr_parse_opt_bool
    cbnz x0, 99f
    b 50f
30: // JK_VEC_STR (labels)
    mov x0, x19
    add x1, x20, #PI_LABELS
    add x2, x20, #PI_NLABELS
    bl jr_parse_vec_str
    cbnz x0, 99f
    b 50f
31: // JK_OPT_VSTR
    mov x0, x19
    bl jr_parse_opt_vstr
    cbnz x0, 99f
    b 50f
32: // JK_DEPS
    mov x0, x19
    mov x1, #PDEP_SIZE
    ADDR x2, jr_parse_dep_struct
    add x3, x20, #PI_DEPS
    add x4, x20, #PI_NDEPS
    bl jr_parse_vec_elem
    cbnz x0, 99f
    b 50f
48: mov x0, x19
    bl jr_ignore_value
    cbnz x0, 99f

50: tbz x27, #63, .Lji_seq
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #','
    b.ne 51f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'}'
    b.eq 84f
    b 3b
51: cmp w0, #'}'
    b.ne 85f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]

60: // Check required fields: id (0), title (1), created_at (13), updated_at (15)
    tbz x21, #0, 61f
    tbz x21, #1, 62f
    tbz x21, #13, 63f
    tbz x21, #15, 64f
    mov x0, x19
    bl jr_expect_eof
    cbnz x0, 99f
    // Default status = "open", issue_type = "task" if omitted
    ldr x9, [x20, #PI_STATUS]
    cbnz x9, 601f
    ADDR x9, es_open
    mov x10, #4
    stp x9, x10, [x20, #PI_STATUS]
601:
    ldr x9, [x20, #PI_TYPE]
    cbnz x9, 602f
    ADDR x9, et_task
    mov x10, #4
    stp x9, x10, [x20, #PI_TYPE]
602:
    mov x0, #0
    b 99f
61: ADDR x3, jf_id
    b 69f
62: ADDR x3, jf_title
    b 69f
63: ADDR x3, jf_created_at
    b 69f
64: ADDR x3, jf_updated_at
69: mov x0, x19
    ADDR x1, je_miss_f1
    mov x2, #je_miss_f1_len
    mov x4, #-1
    bl jr_dup_or_miss
    b 99f
70: mov x0, x19
    ADDR x1, je_dup_f1
    mov x2, #je_dup_f1_len
    ldr x3, [x23]
    mov x4, x22
    bl jr_dup_or_miss
    b 99f
80: mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
    b 99f
81: mov x0, x19
    ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    bl jr_peek_err
    b 99f
82: mov x0, x19
    ADDR x1, je_key_str
    mov x2, #je_key_str_len
    bl jr_peek_err
    b 99f
83: mov x0, x19
    ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    bl jr_peek_err
    b 99f
84: mov x0, x19
    ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    bl jr_peek_err
    b 99f
85: mov x0, x19
    ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
    bl jr_peek_err
    b 99f
95: mov x9, #1
    str x9, [x19, #JR_BAIL]
    mov x0, #NOT_MINE
99: ldr x27, [sp, #112]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

RODATA
je_inprogress_s: .asciz "inprogress"
TEXT

// ---- normalize_issue & validate_issue (jsonlerr.rt:3516-3860)

// je_is_terminal(x0 = p, x1 = n) -> 1 if "closed" or "tombstone"
je_is_terminal:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, es_closed
    bl e_str_eq_c
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, es_tombstone
    bl e_str_eq_c
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// je_str_eq(x0 = const STR *a, x1 = const STR *b) -> 1 if equal, else 0
je_str_eq:
    ldp x9, x10, [x0]
    ldp x11, x12, [x1]
    cmp x10, x12
    b.ne 1f
    mov x0, x9
    mov x1, x11
    mov x2, x10
    b SYM(k_equal)
1:  mov x0, #0
    ret

// je_dep_same_key(x0 = PDEP *a, x1 = PDEP *b) -> 1 if (issue_id, depends_on_id, dep_type) match
je_dep_same_key:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #PDEP_ISSUE_ID
    add x1, x20, #PDEP_ISSUE_ID
    bl je_str_eq
    cbz x0, 9f
    add x0, x19, #PDEP_TARGET
    add x1, x20, #PDEP_TARGET
    bl je_str_eq
    cbz x0, 9f
    add x0, x19, #PDEP_TYPE
    add x1, x20, #PDEP_TYPE
    bl je_str_eq
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// je_cmt_eq(x0 = PCMT *a, x1 = PCMT *b) -> 1 if identical comment (jsonlerr.rt:2520)
je_cmt_eq:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #PCMT_ID]
    ldr x10, [x20, #PCMT_ID]
    cmp x9, x10
    b.ne 8f
    add x0, x19, #PCMT_ISSUE_ID
    add x1, x20, #PCMT_ISSUE_ID
    bl je_str_eq
    cbz x0, 8f
    add x0, x19, #PCMT_AUTHOR
    add x1, x20, #PCMT_AUTHOR
    bl je_str_eq
    cbz x0, 8f
    add x0, x19, #PCMT_BODY
    add x1, x20, #PCMT_BODY
    bl je_str_eq
    cbz x0, 8f
    add x0, x19, #PCMT_DATE
    add x1, x20, #PCMT_DATE
    bl jr_date_cmp
    cmp x0, #0
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// je_normalize_issue(x0 = PISS *) -> 0 ok, NOT_MINE
je_normalize_issue:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    // 1. Sort & dedup labels (insertion sort via k_compare)
    ldp x20, x21, [x19, #PI_LABELS]
    cmp x21, #2
    b.lo 10f
    mov x22, #1
1:  cmp x22, x21
    b.hs 4f
    mov x23, x22
2:  cbz x23, 3f
    sub x9, x23, #1
    add x0, x20, x9, lsl #4
    add x1, x20, x23, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.le 3f
    sub x9, x23, #1
    add x10, x20, x9, lsl #4
    add x11, x20, x23, lsl #4
    ldp x12, x13, [x10]
    ldp x14, x15, [x11]
    stp x14, x15, [x10]
    stp x12, x13, [x11]
    sub x23, x23, #1
    b 2b
3:  add x22, x22, #1
    b 1b
4:  // Dedup sorted labels in-place
    mov x22, #1                     // write idx
    mov x23, #1                     // read idx
5:  cmp x23, x21
    b.hs 6f
    sub x9, x22, #1
    add x0, x20, x9, lsl #4
    add x1, x20, x23, lsl #4
    bl SYM(k_compare)
    cbz x0, 55f
    add x10, x20, x23, lsl #4
    add x11, x20, x22, lsl #4
    ldp x12, x13, [x10]
    stp x12, x13, [x11]
    add x22, x22, #1
55: add x23, x23, #1
    b 5b
6:  str x22, [x19, #PI_NLABELS]

10: // 2. Normalize custom dep types ('_' -> '-')
    ldp x20, x21, [x19, #PI_DEPS]
    mov x22, #0
11: cmp x22, x21
    b.hs 16f
    mov x9, #PDEP_SIZE
    madd x23, x22, x9, x20
    ldr w9, [x23, #PDEP_CUSTOM]
    cbz w9, 15f
    ldp x9, x10, [x23, #PDEP_TYPE]
    add x0, x10, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [x23, #PDEP_TYPE]
    mov x11, #0
12: cmp x11, x10
    b.hs 13f
    ldrb w12, [x9, x11]
    cmp w12, #'_'
    b.ne 125f
    mov w12, #'-'
125:
    strb w12, [x0, x11]
    add x11, x11, #1
    b 12b
13: mov x1, x10
    add x2, sp, #96
    add x3, sp, #112
    bl jr_parse_dep_type
    cbnz x0, 95f
    ldr w9, [sp, #112]
    cbnz w9, 15f
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x23, #PDEP_TYPE]
    str wzr, [x23, #PDEP_CUSTOM]
15: add x22, x22, #1
    b 11b

16: // 2b. Dedup dependencies by (issue_id, depends_on_id, dep_type), keeping latest created_at (tie -> earlier idx)
    ldp x20, x21, [x19, #PI_DEPS]
    cmp x21, #2
    b.lo 18f
    mov x9, #PDEP_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // new deps array
    mov x23, #0                     // out count
    mov x24, #0                     // i
161:
    cmp x24, x21
    b.hs 169f
    mov x9, #PDEP_SIZE
    madd x25, x24, x9, x20          // dep[i]
    mov x26, #0                     // j
    mov x27, #1                     // is_winner = 1
162:
    cmp x26, x21
    b.hs 165f
    cmp x26, x24
    b.eq 164f
    mov x9, #PDEP_SIZE
    madd x28, x26, x9, x20          // dep[j]
    mov x0, x25
    mov x1, x28
    bl je_dep_same_key
    cbz x0, 164f
    add x0, x25, #PDEP_DATE
    add x1, x28, #PDEP_DATE
    bl jr_date_cmp
    cmp x0, #0
    b.lt 163f                       // dep[j] is newer -> i loses
    b.gt 164f                       // dep[i] is newer -> i still winning
    cmp x26, x24
    b.hs 164f                       // same date & j > i -> i keeps tie
163:
    mov x27, #0
    b 165f
164:
    add x26, x26, #1
    b 162b
165:
    cbz x27, 168f
    // Copy PDEP_SIZE (112 bytes) from x25 to x22 + x23 * PDEP_SIZE
    mov x9, #PDEP_SIZE
    madd x10, x23, x9, x22
    mov x11, #0
166:
    cmp x11, #PDEP_SIZE
    b.hs 167f
    ldr x12, [x25, x11]
    str x12, [x10, x11]
    add x11, x11, #8
    b 166b
167:
    add x23, x23, #1
168:
    add x24, x24, #1
    b 161b
169:
    stp x22, x23, [x19, #PI_DEPS]

18: // 2c. Dedup identical comments (comment_eq), keeping first occurrence
    ldr x20, [x19, #PI_CMTS]
    ldr x21, [x19, #PI_NCMTS]
    cmp x21, #2
    b.lo 20f
    mov x22, #0                     // write idx
    mov x23, #0                     // i
181:
    cmp x23, x21
    b.hs 189f
    mov x9, #PCMT_SIZE
    madd x24, x23, x9, x20          // cmt[i]
    mov x25, #0                     // j = 0..write-1
    mov x26, #0                     // dup = 0
182:
    cmp x25, x22
    b.hs 185f
    mov x9, #PCMT_SIZE
    madd x27, x25, x9, x20          // kept[j]
    mov x0, x27
    mov x1, x24
    bl je_cmt_eq
    cbz x0, 184f
    mov x26, #1
    b 185f
184:
    add x25, x25, #1
    b 182b
185:
    cbnz x26, 188f
    cmp x22, x23
    b.eq 187f
    mov x9, #PCMT_SIZE
    madd x10, x22, x9, x20
    mov x11, #0
186:
    cmp x11, #PCMT_SIZE
    b.hs 187f
    ldr x12, [x24, x11]
    str x12, [x10, x11]
    add x11, x11, #8
    b 186b
187:
    add x22, x22, #1
188:
    add x23, x23, #1
    b 181b
189:
    str x22, [x19, #PI_NCMTS]

20: // 3. Custom status synonyms -> "closed" (case-insensitive trimmed)
    ldr w9, [x19, #PI_FLAGS]
    tbz w9, #0, 30f
    ldp x0, x1, [x19, #PI_STATUS]
    add x2, sp, #96
    bl jr_trim_ascii
    cbnz x0, 95f
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl e_ascii_lower
    ADDR x22, je_done_syns
21: ldr x2, [x22]
    cbz x2, 30f
    ldp x0, x1, [sp, #112]
    bl e_str_eq_c
    cbnz x0, 22f
    add x22, x22, #8
    b 21b
22: ADDR x9, es_closed
    mov x10, #6
    stp x9, x10, [x19, #PI_STATUS]
    ldr w9, [x19, #PI_FLAGS]
    and w9, w9, #~1
    str w9, [x19, #PI_FLAGS]

30: // 4. "-wisp-" in id -> ephemeral
    ldp x0, x1, [x19, #PI_ID]
    ADDR x2, je_w_wisp
    mov x3, #je_w_wisp_len
    bl e_contains
    cbz x0, 31f
    ldr w9, [x19, #PI_FLAGS]
    orr w9, w9, #4
    str w9, [x19, #PI_FLAGS]

31: // 5. Terminal status closed_at normalization
    ldp x0, x1, [x19, #PI_STATUS]
    bl je_is_terminal
    cbz x0, 33f
    ldr w9, [x19, #PI_CLOSED + PD_HAS]
    cbnz w9, 34f
    ldp q0, q1, [x19, #PI_UPDATED]
    stp q0, q1, [x19, #PI_CLOSED]
    b 34f
33: str wzr, [x19, #PI_CLOSED + PD_HAS]

34: // 6. external_ref trim (empty -> None)
    ldp x0, x1, [x19, #PI_EXT_REF]
    cbz x0, 35f
    add x2, sp, #96
    bl jr_trim_ascii
    cbnz x0, 95f
    ldp x9, x10, [sp, #96]
    cbnz x10, 345f
    stp xzr, xzr, [x19, #PI_EXT_REF]
    b 35f
345:
    stp x9, x10, [x19, #PI_EXT_REF]

35: // 7. If updated_at < created_at -> updated_at = created_at
    add x0, x19, #PI_UPDATED
    add x1, x19, #PI_CREATED
    bl jr_date_cmp
    cmp x0, #0
    b.ge 80f
    ldp q0, q1, [x19, #PI_CREATED]
    stp q0, q1, [x19, #PI_UPDATED]
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// id_is_right(x0 = p, x1 = n) -> 1 if it has the form of an id, else 0 (jsonlerr.rt:3624)
FN(id_is_right)
    // Find last '-'
    mov x2, x1
1:  cbz x2, 9f
    sub x2, x2, #1
    ldrb w9, [x0, x2]
    cmp w9, #'-'
    b.ne 1b
    // prefix = [0..x2), rem = [x2+1..x1)
    cbz x2, 9f
    cmp x2, #64
    b.hi 9f
    add x3, x2, #1
    cmp x3, x1
    b.hs 9f
    // Check prefix chars: a-z, 0-9, _ - . : #
    mov x4, #0
2:  cmp x4, x2
    b.hs 3f
    ldrb w9, [x0, x4]
    sub w10, w9, #'a'
    cmp w10, #25
    b.ls 25f
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 25f
    cmp w9, #'_'
    b.eq 25f
    cmp w9, #'-'
    b.eq 25f
    cmp w9, #'.'
    b.eq 25f
    cmp w9, #':'
    b.eq 25f
    cmp w9, #'#'
    b.ne 9f
25: add x4, x4, #1
    b 2b
3:  // First segment of rem (up to first '.' or end) is hash: 1..40 of a-z, 0-9
    mov x4, x3
4:  cmp x4, x1
    b.hs 5f
    ldrb w9, [x0, x4]
    cmp w9, #'.'
    b.eq 5f
    sub w10, w9, #'a'
    cmp w10, #25
    b.ls 45f
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 9f
45: add x4, x4, #1
    b 4b
5:  sub x5, x4, x3
    cbz x5, 9f
    cmp x5, #40
    b.hi 9f
6:  cmp x4, x1
    b.hs 8f
    // '.' followed by u32 decimal
    add x4, x4, #1
    mov x5, x4
    mov x6, #0
    mov x7, #10
    mov x11, #0xffffffff
7:  cmp x4, x1
    b.hs 75f
    ldrb w9, [x0, x4]
    cmp w9, #'.'
    b.eq 75f
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 9f
    madd x6, x6, x7, x10
    cmp x6, x11
    b.hi 9f
    add x4, x4, #1
    b 7b
75: cmp x4, x5
    b.eq 9f
    b 6b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret
END(id_is_right)

// je_utf8_chars(x0 = p, x1 = n) -> x0 = number of UTF-8 code points
je_utf8_chars:
    mov x2, #0
    mov x3, #0
1:  cmp x3, x1
    b.hs 2f
    ldrb w9, [x0, x3]
    and w9, w9, #0xc0
    cmp w9, #0x80
    cinc x2, x2, ne
    add x3, x3, #1
    b 1b
2:  mov x0, x2
    ret

// je_has_nul(x0 = p, x1 = n) -> 1 if NUL byte present, else 0
je_has_nul:
    mov x2, #0
1:  cmp x2, x1
    b.hs 2f
    ldrb w9, [x0, x2]
    cbz w9, 3f
    add x2, x2, #1
    b 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// je_has_ws(x0 = p, x1 = n) -> 1 if there is white space, of any script, else 0
je_has_ws:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, x0, x1
1:  cmp x19, x20
    b.hs 2f
    mov x0, x19
    mov x1, x20
    bl SYM(white)
    cbnz x0, 3f
    add x19, x19, #1
    b 1b
2:  mov x0, #0
    b 4f
3:  mov x0, #1
4:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// je_append_verr(x0 = buf_state*, x1 = field_cstr, x2 = reason_p, x3 = reason_n)
// Appends "[', ']field: reason" to out buffer (caller captures via CTX_OUT_LEN!) and increments *count.
je_append_verr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // &count
    mov x20, x1                     // field_cstr
    mov x21, x2                     // reason_p
    mov x22, x3                     // reason_n
    ldr x9, [x19]
    cbz x9, 1f
    ADDR x0, je_comma_sp
    mov x1, #2
    bl SYM(out_bytes)
1:  mov x0, x20
    bl e_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    ldr x9, [x19]
    add x9, x9, #1
    str x9, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// je_validate_issue(x0 = const PISS *, x1 = STR *details_out) -> 0 valid, 1 invalid (details_out filled), NOT_MINE
je_validate_issue:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // iss
    mov x20, x1                     // details_out
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]    // saved_out_len
    str xzr, [sp, #64]              // verr_count = 0

    // 1. id: empty, >105 bytes, format
    ldp x0, x1, [x19, #PI_ID]
    add x2, sp, #80
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #88]
    cbnz x9, 1f
    add x0, sp, #64
    ADDR x1, jf_id
    ADDR x2, je_v_empty
    mov x3, #je_v_empty_len
    bl je_append_verr
1:  ldr x9, [x19, #(PI_ID + 8)]
    cmp x9, #105
    b.ls 2f
    add x0, sp, #64
    ADDR x1, jf_id
    ADDR x2, je_v_105
    mov x3, #je_v_105_len
    bl je_append_verr
2:  ldp x0, x1, [x19, #PI_ID]
    cbz x1, 3f
    bl SYM(id_is_right)
    cbnz x0, 3f
    add x0, sp, #64
    ADDR x1, jf_id
    ADDR x2, je_v_idfmt
    mov x3, #je_v_idfmt_len
    bl je_append_verr

3:  // 2. title: empty, >500 chars, NUL
    ldp x0, x1, [x19, #PI_TITLE]
    add x2, sp, #80
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #88]
    cbnz x9, 4f
    add x0, sp, #64
    ADDR x1, jf_title
    ADDR x2, je_v_empty
    mov x3, #je_v_empty_len
    bl je_append_verr
4:  ldp x0, x1, [x19, #PI_TITLE]
    bl je_utf8_chars
    cmp x0, #500
    b.ls 5f
    add x0, sp, #64
    ADDR x1, jf_title
    ADDR x2, je_v_500
    mov x3, #je_v_500_len
    bl je_append_verr
5:  ldp x0, x1, [x19, #PI_TITLE]
    bl je_has_nul
    cbz x0, 6f
    add x0, sp, #64
    ADDR x1, jf_title
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr

6:  // 3. description, design, acceptance_criteria, prerequisites, notes: NUL
    ldp x0, x1, [x19, #PI_DESC]
    cbz x0, 61f
    bl je_has_nul
    cbz x0, 61f
    add x0, sp, #64
    ADDR x1, jf_description
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
61: ldp x0, x1, [x19, #PI_DESIGN]
    cbz x0, 62f
    bl je_has_nul
    cbz x0, 62f
    add x0, sp, #64
    ADDR x1, jf_design
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
62: ldp x0, x1, [x19, #PI_AC]
    cbz x0, 63f
    bl je_has_nul
    cbz x0, 63f
    add x0, sp, #64
    ADDR x1, jf_acceptance_criteria
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
63: ldp x0, x1, [x19, #PI_PREREQ]
    cbz x0, 64f
    bl je_has_nul
    cbz x0, 64f
    add x0, sp, #64
    ADDR x1, jf_prerequisites
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
64: ldp x0, x1, [x19, #PI_NOTES]
    cbz x0, 7f
    bl je_has_nul
    cbz x0, 7f
    add x0, sp, #64
    ADDR x1, jf_notes
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr

7:  // 4. status & issue_type: NUL and custom >50 chars
    ldp x0, x1, [x19, #PI_STATUS]
    bl je_has_nul
    cbz x0, 71f
    add x0, sp, #64
    ADDR x1, jf_status
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
71: ldr w9, [x19, #PI_FLAGS]
    tbz w9, #0, 72f
    ldp x0, x1, [x19, #PI_STATUS]
    bl je_utf8_chars
    cmp x0, #50
    b.ls 72f
    add x0, sp, #64
    ADDR x1, jf_status
    ADDR x2, je_v_50st
    mov x3, #je_v_50st_len
    bl je_append_verr
72: ldp x0, x1, [x19, #PI_TYPE]
    bl je_has_nul
    cbz x0, 73f
    add x0, sp, #64
    ADDR x1, jf_issue_type
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
73: ldr w9, [x19, #PI_FLAGS]
    tbz w9, #1, 8f
    ldp x0, x1, [x19, #PI_TYPE]
    bl je_utf8_chars
    cmp x0, #50
    b.ls 8f
    add x0, sp, #64
    ADDR x1, jf_issue_type
    ADDR x2, je_v_50tp
    mov x3, #je_v_50tp_len
    bl je_append_verr

8:  // 5. assignee, owner, created_by: NUL & >200 chars
    ldp x0, x1, [x19, #PI_ASSIGNEE]
    cbz x0, 82f
    bl je_has_nul
    cbz x0, 81f
    add x0, sp, #64
    ADDR x1, jf_assignee
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
81: ldp x0, x1, [x19, #PI_ASSIGNEE]
    bl je_utf8_chars
    cmp x0, #200
    b.ls 82f
    add x0, sp, #64
    ADDR x1, jf_assignee
    ADDR x2, je_v_200
    mov x3, #je_v_200_len
    bl je_append_verr
82: ldp x0, x1, [x19, #PI_OWNER]
    cbz x0, 84f
    bl je_has_nul
    cbz x0, 83f
    add x0, sp, #64
    ADDR x1, jf_owner
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
83: ldp x0, x1, [x19, #PI_OWNER]
    bl je_utf8_chars
    cmp x0, #200
    b.ls 84f
    add x0, sp, #64
    ADDR x1, jf_owner
    ADDR x2, je_v_200
    mov x3, #je_v_200_len
    bl je_append_verr
84: ldp x0, x1, [x19, #PI_CREATED_BY]
    cbz x0, 9f
    bl je_has_nul
    cbz x0, 85f
    add x0, sp, #64
    ADDR x1, jf_created_by
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
85: ldp x0, x1, [x19, #PI_CREATED_BY]
    bl je_utf8_chars
    cmp x0, #200
    b.ls 9f
    add x0, sp, #64
    ADDR x1, jf_created_by
    ADDR x2, je_v_200
    mov x3, #je_v_200_len
    bl je_append_verr

9:  // 6. external_ref: NUL, >200 bytes, whitespace
    ldp x0, x1, [x19, #PI_EXT_REF]
    cbz x0, 10f
    bl je_has_nul
    cbz x0, 91f
    add x0, sp, #64
    ADDR x1, jf_external_ref
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
91: ldr x9, [x19, #(PI_EXT_REF + 8)]
    cmp x9, #200
    b.ls 92f
    add x0, sp, #64
    ADDR x1, jf_external_ref
    ADDR x2, je_v_200
    mov x3, #je_v_200_len
    bl je_append_verr
92: ldp x0, x1, [x19, #PI_EXT_REF]
    bl je_has_ws
    cbz x0, 10f
    add x0, sp, #64
    ADDR x1, jf_external_ref
    ADDR x2, je_v_ws
    mov x3, #je_v_ws_len
    bl je_append_verr

10: // 7. source_system: NUL & >200 chars
    ldp x0, x1, [x19, #PI_SRC_SYS]
    cbz x0, 11f
    bl je_has_nul
    cbz x0, 101f
    add x0, sp, #64
    ADDR x1, jf_source_system
    ADDR x2, je_v_nul
    mov x3, #je_v_nul_len
    bl je_append_verr
101:
    ldp x0, x1, [x19, #PI_SRC_SYS]
    bl je_utf8_chars
    cmp x0, #200
    b.ls 11f
    add x0, sp, #64
    ADDR x1, jf_source_system
    ADDR x2, je_v_200
    mov x3, #je_v_200_len
    bl je_append_verr

11: // 8. labels: >64, per label empty / >50 / chars
    ldp x23, x24, [x19, #PI_LABELS]
    cmp x24, #64
    b.ls 111f
    add x0, sp, #64
    ADDR x1, jf_labels
    ADDR x2, je_v_64lbl
    mov x3, #je_v_64lbl_len
    bl je_append_verr
111:
    mov x9, #0
    str x9, [sp, #72]               // lidx
112:
    ldr x9, [sp, #72]
    cmp x9, x24
    b.hs 12f
    add x10, x23, x9, lsl #4
    ldp x11, x12, [x10]             // lbl.p, lbl.n
    cbnz x12, 113f
    ADDR x13, je_v_lbl_e
    mov x14, #je_v_lbl_e_len
    b 117f
113:
    cmp x12, #50
    b.ls 114f
    ADDR x13, je_v_lbl_50
    mov x14, #je_v_lbl_50_len
    b 117f
114:
    mov x15, #0
115:
    cmp x15, x12
    b.hs 118f
    ldrb w16, [x11, x15]
    sub w17, w16, #'a'
    cmp w17, #25
    b.ls 116f
    sub w17, w16, #'A'
    cmp w17, #25
    b.ls 116f
    sub w17, w16, #'0'
    cmp w17, #9
    b.ls 116f
    cmp w16, #'-'
    b.eq 116f
    cmp w16, #'_'
    b.eq 116f
    cmp w16, #':'
    b.ne 1165f
116:
    add x15, x15, #1
    b 115b
1165:
    ADDR x13, je_v_lbl_ch
    mov x14, #je_v_lbl_ch_len
117:
    stp x13, x14, [sp, #112]        // parts[2]
    ADDR x13, je_v_lbl1
    mov x14, #je_v_lbl1_len
    stp x13, x14, [sp, #80]         // parts[0]
    ldr x0, [sp, #72]
    add x1, sp, #96                 // parts[1] = lidx
    bl e_i64_str
    add x0, sp, #80
    mov x1, #3
    add x2, sp, #128
    bl e_cat
    add x0, sp, #64
    ADDR x1, jf_labels
    ldp x2, x3, [sp, #128]
    bl je_append_verr
118:
    ldr x9, [sp, #72]
    add x9, x9, #1
    str x9, [sp, #72]
    b 112b

12: // 9. priority (0..4)
    ldr w9, [x19, #PI_PRIO]
    cmp w9, #0
    b.lt 121f
    cmp w9, #4
    b.le 13f
121:
    add x0, sp, #64
    ADDR x1, jf_priority
    ADDR x2, je_v_prio
    mov x3, #je_v_prio_len
    bl je_append_verr

13: // 10. updated_at < created_at
    add x0, x19, #PI_UPDATED
    add x1, x19, #PI_CREATED
    bl jr_date_cmp
    cmp x0, #0
    b.ge 14f
    add x0, sp, #64
    ADDR x1, jf_updated_at
    ADDR x2, je_v_before
    mov x3, #je_v_before_len
    bl je_append_verr

14: // 11. estimated_minutes
    ldr w9, [x19, #PI_HAS_EST]
    cbz w9, 15f
    ldr w9, [x19, #PI_EST_MIN]
    cmp w9, #0
    b.ge 141f
    add x0, sp, #64
    ADDR x1, jf_estimated_minutes
    ADDR x2, je_v_neg
    mov x3, #je_v_neg_len
    bl je_append_verr
    b 15f
141:
    mov w10, #0x0698                // 525960 = 0x80688
    mov w10, #0x0688
    movk w10, #0x8, lsl #16
    cmp w9, w10
    b.le 15f
    add x0, sp, #64
    ADDR x1, jf_estimated_minutes
    ADDR x2, je_v_maxmin
    mov x3, #je_v_maxmin_len
    bl je_append_verr

15: // 12. closed_at checks
    ldp x0, x1, [x19, #PI_STATUS]
    ADDR x2, es_closed
    bl e_str_eq_c
    cbz x0, 151f
    ldr w9, [x19, #(PI_CLOSED + PD_HAS)]
    cbnz w9, 151f
    add x0, sp, #64
    ADDR x1, jf_closed_at
    ADDR x2, je_v_cl_req
    mov x3, #je_v_cl_req_len
    bl je_append_verr
151:
    ldp x0, x1, [x19, #PI_STATUS]
    bl je_is_terminal
    cbnz x0, 152f
    ldr w9, [x19, #(PI_CLOSED + PD_HAS)]
    cbz w9, 152f
    add x0, sp, #64
    ADDR x1, jf_closed_at
    ADDR x2, je_v_cl_only
    mov x3, #je_v_cl_only_len
    bl je_append_verr
152:
    ldr w9, [x19, #(PI_CLOSED + PD_HAS)]
    cbz w9, 70f
    add x0, x19, #PI_CLOSED
    add x1, x19, #PI_CREATED
    bl jr_date_cmp
    cmp x0, #0
    b.ge 70f
    add x0, sp, #64
    ADDR x1, jf_closed_at
    ADDR x2, je_v_before
    mov x3, #je_v_before_len
    bl je_append_verr

70: // Finalize captured details string
    ldp x9, x10, [x21, #CTX_OUT_PTR]
    str x22, [x21, #CTX_OUT_LEN]
    ldr x11, [sp, #64]
    cbz x11, 75f
    sub x23, x10, x22               // details_len
    add x24, x9, x22                // src
    mov x0, x23
    bl SYM(arena_alloc)
    stp x0, x23, [x20]
    mov x9, #0
71: cmp x9, x23
    b.hs 72f
    ldrb w10, [x24, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 71b
72: mov x0, #1
    b 99f
75: mov x0, #0
    b 99f
95: str x22, [x21, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// jr_format_serde(x0 = const JR *, x1 = STR *out): "<msg> at line <ln> column <col>"
jr_format_serde:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #JR_ERR_P]
    stp x9, x10, [sp, #32]          // parts[0] = msg
    ADDR x9, je_at_line
    mov x10, #je_at_line_len
    stp x9, x10, [sp, #48]          // parts[1]
    ldr x0, [x19, #JR_ERR_LN]
    add x1, sp, #64                 // parts[2] = line
    bl e_i64_str
    ADDR x9, je_column
    mov x10, #je_column_len
    stp x9, x10, [sp, #80]          // parts[3]
    ldr x0, [x19, #JR_ERR_CL]
    add x1, sp, #96                 // parts[4] = col
    bl e_i64_str
    add x0, sp, #32
    mov x1, #5
    mov x2, x20
    bl e_cat
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// je_seen_str(x0 = STR *arr, x1 = count, x2 = p, x3 = n) -> 1 if already present, else 0
je_seen_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x20, 8f
    ldp x0, x9, [x19], #16
    sub x20, x20, #1
    cmp x9, x22
    b.ne 1b
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// je_split_lines(x0 = file_p, x1 = file_n, x2 = STR **lines_out, x3 = u64 *nlines_out)
// Lossless line split matching split_lines_lossless (strips trailing '\r' before '\n' or EOF).
je_split_lines:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // file_p
    mov x20, x1                     // file_n
    mov x21, x2                     // lines_out
    mov x22, x3                     // nlines_out
    // Count '\n' to size array (n_nl + 1)
    mov x9, #1
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x19, x10]
    cmp w11, #10
    cinc x9, x9, eq
    add x10, x10, #1
    b 1b
2:  lsl x0, x9, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
    mov x24, #0                     // cnt
    mov x9, #0                      // start
    mov x10, #0                     // i
3:  cmp x10, x20
    b.hs 5f
    ldrb w11, [x19, x10]
    cmp w11, #10
    b.ne 4f
    mov x12, x10                    // end
    cmp x12, x9
    b.ls 35f
    sub x13, x12, #1
    ldrb w14, [x19, x13]
    cmp w14, #13
    csel x12, x13, x12, eq
35: add x13, x19, x9
    sub x14, x12, x9
    add x15, x23, x24, lsl #4
    stp x13, x14, [x15]
    add x24, x24, #1
    add x9, x10, #1
4:  add x10, x10, #1
    b 3b
5:  cmp x9, x20
    b.hs 6f
    mov x12, x20
    sub x13, x12, #1
    ldrb w14, [x19, x13]
    cmp w14, #13
    csel x12, x13, x12, eq
    add x13, x19, x9
    sub x14, x12, x9
    add x15, x23, x24, lsl #4
    stp x13, x14, [x15]
    add x24, x24, #1
6:  str x23, [x21]
    str x24, [x22]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// je_scan_markers(x0 = STR *lines, x1 = nlines, x2 = CMARK **out, x3 = u64 *nmarkers_out) -> 0 ok, NOT_MINE
je_scan_markers:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // lines
    mov x20, x1                     // nlines
    mov x21, x2                     // out
    mov x22, x3                     // nmarkers_out
    add x0, x20, #1
    lsl x0, x0, #5                  // CM_SIZE = 32
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
    mov x24, #0                     // cnt
    mov x9, #0                      // idx (0-based)
1:  cmp x9, x20
    b.hs 80f
    add x10, x19, x9, lsl #4
    ldp x11, x12, [x10]
    cmp x12, #7
    b.lo 9f
    ldrb w13, [x11]
    cmp w13, #'<'
    b.eq 2f
    cmp w13, #'='
    b.eq 3f
    cmp w13, #'>'
    b.eq 4f
    b 9f
2:  mov w14, #'<'
    mov x15, #0                     // Start
    b 5f
3:  mov w14, #'='
    mov x15, #1                     // Separator
    b 5f
4:  mov w14, #'>'
    mov x15, #2                     // End
5:  mov x16, #1
51: cmp x16, #7
    b.hs 6f
    ldrb w17, [x11, x16]
    cmp w17, w14
    b.ne 9f
    add x16, x16, #1
    b 51b
6:  // Matched marker!
    add x16, x23, x24, lsl #5
    add x17, x9, #1
    str x17, [x16, #CM_LINE]
    str x15, [x16, #CM_KIND]
    cmp x15, #1
    b.eq 65f
    // Trim rest [7..len)
    str x9, [sp, #64]
    str x16, [sp, #72]
    add x0, x11, #7
    sub x1, x12, #7
    add x2, x16, #CM_BRANCH
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #64]
    b 66f
65: stp xzr, xzr, [x16, #CM_BRANCH]
66: add x24, x24, #1
9:  add x9, x9, #1
    b 1b
80: str x23, [x21]
    str x24, [x22]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// je_out_marker_kind(x0 = kind 0/1/2) -> emits Start / Separator / End via out_bytes
je_out_marker_kind:
    cbz x0, 1f
    cmp x0, #1
    b.eq 2f
    ADDR x0, je_mk_end
    mov x1, #je_mk_end_len
    b SYM(out_bytes)
1:  ADDR x0, je_mk_start
    mov x1, #je_mk_start_len
    b SYM(out_bytes)
2:  ADDR x0, je_mk_sep
    mov x1, #je_mk_sep_len
    b SYM(out_bytes)

// je_capture_out_to_arena(x0 = saved_out_len, x1 = STR *out)
je_capture_out_to_arena:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_OUT_PTR]
    str x0, [x9, #CTX_OUT_LEN]
    sub x20, x11, x0
    add x21, x10, x0
    mov x0, x20
    bl SYM(arena_alloc)
    stp x0, x20, [x19]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x21, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t jsonl_salvage(const STR *file, SALVAGE *out): what `sync --import-only --skip-invalid-records` keeps of issues.jsonl
// (salvage_invalid_jsonl_records_under_authority in br's sync/mod.rs). A line goes if it isn't an issue, if the issue isn't valid, or if its id
// was there before. Empty lines stay. 0: every line is good, 1: SG_KEPT to SG_NREJECTED are filled, 2: the file isn't UTF-8 or has the marks
// of a merge, and error_jsonl tells what `br` says of that. Or NOT_MINE.
FN(jsonl_salvage)
    mov x2, #JC_SALVAGE
    b SYM(jsonl_check)
END(jsonl_salvage)

// int64_t jsonl_check(const STR *file, SALVAGE *out, uint64_t how): the same answers, for each of br's readers that look at a line by itself.
// JC_SALVAGE as above. JC_RECORDS (validate_jsonl_snapshot_issue_records): an id that was there before is named instead of what isn't valid in
// its line, and the id of an issue that isn't valid counts, too. JC_READ (read_issues_from_jsonl): nobody asks whether an issue is valid.
// JC_STRICT (parse_strict_additive_issue): the issue has to be valid as it stands there, before anything is repaired.
.macro ASCII_WHITE byte, scratch, no      // goes on if it is space, \t, \n, \f or \r
    cmp \byte, #32
    b.eq 991f
    sub \scratch, \byte, #9
    cmp \scratch, #4
    b.hi \no
    cmp \scratch, #2
    b.eq \no
991:
.endm
#define JS_LINE    96               // the line's number
#define JS_NEXT    104              // where the next one begins
#define JS_ISSUE   112              // PISS *
#define JS_IDS     120              // STR[JS_MASK + 1]: the ids so far, by their hash
#define JS_MASK    128
#define JS_JR      136              // JR
#define JS_TEXT    200              // STR: the line without white space at its ends
#define JS_WRONG   216              // STR: what is wrong with it
#define JS_PARTS   232              // STR[3]
#define JS_LINES   280
#define JS_MARKS   288              // two words
#define JS_HOW     304              // JC_*
#define JS_KIND    312              // SGK_*
#define JS_FRAME   320
FN(jsonl_check)
    stp x29, x30, [sp, #-JS_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    ldp x19, x20, [x0]
    mov x21, x1
    str x2, [sp, #JS_HOW]
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, .Ljs_whole
    mov x0, x19
    mov x1, x20
    add x2, sp, #JS_IDS
    add x3, sp, #JS_LINES
    bl je_split_lines
    ldr x0, [sp, #JS_IDS]
    ldr x1, [sp, #JS_LINES]
    add x2, sp, #JS_MARKS
    add x3, sp, #(JS_MARKS + 8)
    bl je_scan_markers
    cbnz x0, .Ljs_no
    ldr x9, [sp, #(JS_MARKS + 8)]
    cbnz x9, .Ljs_whole
    ldr x22, [sp, #JS_LINES]
    add x20, x19, x20               // the file's end

    mov x9, #16
    lsl x10, x22, #1
1:  cmp x9, x10
    b.hs 2f
    lsl x9, x9, #1
    b 1b
2:  sub x10, x9, #1
    str x10, [sp, #JS_MASK]
    lsl x0, x9, #4
    bl SYM(arena_alloc)
    str x0, [sp, #JS_IDS]
    add x9, x22, #1
    mov x10, #SGR_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    mov x26, x0                     // the bad ones
    sub x0, x20, x19
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // what is kept
    mov x0, #PI_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #JS_ISSUE]
    str xzr, [sp, #JS_LINE]
    mov x23, #0                     // good ones
    mov x25, #0                     // bytes that are kept
    mov x27, #0                     // bad ones
    mov x28, x19

.Ljs_line:
    cmp x28, x20
    b.hs .Ljs_done
    ldr x9, [sp, #JS_LINE]
    add x9, x9, #1
    str x9, [sp, #JS_LINE]
    mov x9, x28
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x9], #1
    cmp w10, #10
    b.ne 1b
2:  str x9, [sp, #JS_NEXT]
    mov x10, x28
3:  cmp x10, x9                     // <[u8]>::trim_ascii: space, \t, \n, \f and \r
    b.hs .Ljs_keep
    ldrb w11, [x10]
    ASCII_WHITE w11, w12, 4f
    add x10, x10, #1
    b 3b
4:  sub x13, x9, #1
    ldrb w11, [x13]
    ASCII_WHITE w11, w12, 5f
    mov x9, x13
    b 4b
5:  sub x9, x9, x10
    stp x10, x9, [sp, #JS_TEXT]
    ldr x11, [sp, #JS_HOW]          // the other two take str::trim, which knows more white space
    cbz x11, 55f
    add x0, sp, #JS_TEXT
    bl SYM(text_trim)
    ldp x10, x9, [sp, #JS_TEXT]
    cbz x9, .Ljs_keep
55: stp x10, x9, [sp, #JS_JR]
    stp xzr, xzr, [sp, #(JS_JR + 16)]
    stp xzr, xzr, [sp, #(JS_JR + 32)]
    stp xzr, xzr, [sp, #(JS_JR + 48)]
    ldr x22, [sp, #JS_ISSUE]
    mov x9, #0
6:  add x10, x22, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #PI_SIZE
    b.lo 6b
    add x0, sp, #JS_JR
    mov x1, x22
    bl jr_parse_issue_line
    tbnz x0, #63, .Ljs_no
    cbz x0, 7f
    add x0, sp, #JS_JR
    add x1, sp, #JS_WRONG
    bl jr_format_serde
    str xzr, [sp, #JS_KIND]         // SGK_NOT_ISSUE
    b .Ljs_bad
7:  ldr x9, [sp, #JS_HOW]
    cmp x9, #JC_READ
    b.eq 75f
    cmp x9, #JC_STRICT
    b.eq 74f
    mov x0, x22
    bl je_normalize_issue
    cbnz x0, .Ljs_no
    ldr x9, [sp, #JS_HOW]
    cbnz x9, 75f
74: mov x9, #SGK_NOT_VALID
    str x9, [sp, #JS_KIND]
    mov x0, x22
    add x1, sp, #JS_WRONG
    bl je_validate_issue
    tbnz x0, #63, .Ljs_no
    cbnz x0, .Ljs_bad
75: ldp x0, x1, [x22, #PI_ID]       // is its id there already?
    bl SYM(k_hash)
    mov w9, w0
    str x9, [sp, #JS_MARKS]
8:  ldr x9, [sp, #JS_MARKS]
    ldr x10, [sp, #JS_MASK]
    and x9, x9, x10
    ldr x10, [sp, #JS_IDS]
    add x10, x10, x9, lsl #4
    ldp x11, x12, [x10]
    ldp x1, x2, [x22, #PI_ID]
    cbz x11, 9f
    add x9, x9, #1
    str x9, [sp, #JS_MARKS]
    cmp x12, x2
    b.ne 8b
    mov x0, x11
    bl SYM(k_equal)
    cbz x0, 8b
    ADDR x9, je_pf_dup1
    mov x10, #je_pf_dup1_len
    stp x9, x10, [sp, #JS_PARTS]
    ldp x9, x10, [x22, #PI_ID]
    stp x9, x10, [sp, #(JS_PARTS + 16)]
    ADDR x9, je_pf_sq
    mov x10, #1
    stp x9, x10, [sp, #(JS_PARTS + 32)]
    add x0, sp, #JS_PARTS
    mov x1, #3
    add x2, sp, #JS_WRONG
    bl e_cat
    mov x9, #SGK_TWICE
    str x9, [sp, #JS_KIND]
    b .Ljs_bad
9:  stp x1, x2, [x10]
    ldr x9, [sp, #JS_HOW]
    cmp x9, #JC_RECORDS
    b.ne 95f
    mov x9, #SGK_NOT_VALID
    str x9, [sp, #JS_KIND]
    mov x0, x22
    add x1, sp, #JS_WRONG
    bl je_validate_issue
    tbnz x0, #63, .Ljs_no
    cbnz x0, .Ljs_bad
95: add x23, x23, #1
.Ljs_keep:
    ldr x9, [sp, #JS_NEXT]
1:  cmp x28, x9
    b.hs .Ljs_line
    ldrb w10, [x28], #1
    strb w10, [x24, x25]
    add x25, x25, #1
    b 1b
.Ljs_bad:
    mov x9, #SGR_SIZE
    madd x9, x27, x9, x26
    ldr x10, [sp, #JS_LINE]
    str x10, [x9, #SGR_LINE]
    ldp x10, x11, [sp, #JS_WRONG]
    stp x10, x11, [x9, #SGR_ERROR]
    ldr x10, [sp, #JS_KIND]
    str x10, [x9, #SGR_KIND]
    add x27, x27, #1
    ldr x28, [sp, #JS_NEXT]
    b .Ljs_line

.Ljs_done:
    stp x24, x25, [x21, #SG_KEPT]
    str x23, [x21, #SG_VALID]
    stp x26, x27, [x21, #SG_REJECTED]
    cmp x27, #0
    cset x0, ne
    b .Ljs_ret
.Ljs_whole:
    mov x0, #2
    b .Ljs_ret
.Ljs_no:
    mov x0, #NOT_MINE
.Ljs_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #JS_FRAME
    ret
END(jsonl_check)

// int64_t error_jsonl(const STR *file, const STR *path, uint64_t use_preflight): 0 as an import says it, 1 as the check before an import, 2 as
// `show --no-db`, which only wants issues and each id once
// Full JSONL error diagnostics matching jsonlerr.rt::diagnose_jsonl.
// Emits the exact br error and returns its exit status (4/5/6/7/8), or NOT_MINE if no error or unhandled edge.
// The words of the check before an import are kept in g_je_checked, too: heal.S has them in a warning. g_je_unread: how many lines are no issue
// at all, and "line N: .." of the first of them
// With JE_CHECK (page.h) added: 0 if an import finds nothing wrong before it writes, and then nothing is printed.
BSS_SYM(g_je_checked, 16, 3)
// g_je_scanned: 1 if every line was an issue, and what is wrong was found behind that
BSS_SYM(g_je_unread, 24, 3)
BSS_SYM(g_je_scanned, 8, 3)
// g_je_line: the number of the line where the file given is only this line, and br wants only its id. Else 0
BSS_SYM(g_je_line, 8, 3)
// g_je_only: a byte for each line of the file, from 1, or 0: links are only looked at in lines whose byte isn't 0, since the others aren't written.
// g_je_each: 1 with that if comments are looked at only there, too, behind the line's links (--reconcile), and not in all lines before that.
// g_je_unsure: 1 if nobody has asked yet which lines are written: NOT_MINE for a link that isn't stored
BSS_SYM(g_je_only, 8, 3)
BSS_SYM(g_je_each, 8, 3)
BSS_SYM(g_je_unsure, 8, 3)
.macro JE_SURE
    ADDR x9, SYM(g_je_unsure)
    ldr x9, [x9]
    cbnz x9, 95f
.endm
FN(error_jsonl)
    stp x29, x30, [sp, #-272]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    // [sp, #96]  = file STR*
    // [sp, #104] = path STR*
    // [sp, #112] = use_preflight
    // [sp, #120] = lines (STR*)
    // [sp, #128] = nlines
    // [sp, #136] = markers (CMARK*)
    // [sp, #144] = nmarkers
    // [sp, #152..215] = JR (64 bytes)
    // [sp, #216..231] = temp STR 1
    // [sp, #232..247] = temp STR 2
    // [sp, #256] = JE_CHECK or 0
    ADDR x9, SYM(g_je_scanned)
    str xzr, [x9]
    and x9, x2, #JE_CHECK
    str x9, [sp, #256]
    and x2, x2, #(JE_CHECK - 1)
    stp x0, x1, [sp, #96]
    str x2, [sp, #112]

    // 1. UTF-8 check
    ldp x19, x20, [x0]
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbnz x0, 1f
    ADDR x0, je_bad_utf8
    mov x1, #je_bad_utf8_len
    bl SYM(error_io)
    b 99f

1:  // 2. Split lines & scan conflict markers
    mov x0, x19
    mov x1, x20
    add x2, sp, #120
    add x3, sp, #128
    bl je_split_lines
    ldp x0, x1, [sp, #120]
    add x2, sp, #136
    add x3, sp, #144
    bl je_scan_markers
    cbnz x0, 95f

    ldr x9, [sp, #112]              // use_preflight
    cbz x9, 30f
    cmp x9, #2
    b.eq 35f

    // =========================================================================
    // 3. Preflight mode (no_conflict_markers + json_valid)
    // =========================================================================
    // Allocate seen_ids STR[nlines] and previews STR[10]
    ldr x0, [sp, #128]
    add x0, x0, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x19, x0                     // seen_ids (STR*)
    mov x20, #0                     // seen_cnt
    mov x0, #(10 * 16)
    bl SYM(arena_alloc)
    mov x21, x0                     // previews (STR[10])
    mov x22, #0                     // preview_cnt
    mov x23, #0                     // invalid_count
    mov x0, #PI_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // scratch PISS
    mov x25, #0                     // line idx (0-based)
10: ldr x9, [sp, #128]
    cmp x25, x9
    b.hs 20f
    ldr x10, [sp, #120]
    add x10, x10, x25, lsl #4
    ldp x0, x1, [x10]
    add x2, sp, #216                // trimmed STR
    bl jr_trim_ascii
    cbnz x0, 95f
    ldp x26, x27, [sp, #216]
    cbz x27, 19f                    // blank line
    // Init JR at [sp, #152] & zero PISS at x24
    stp x26, x27, [sp, #152]
    stp xzr, xzr, [sp, #168]
    stp xzr, xzr, [sp, #184]
    stp xzr, xzr, [sp, #200]
    mov x9, #0
11: cmp x9, #PI_SIZE
    b.hs 12f
    add x10, x24, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    b 11b
12: add x0, sp, #152
    mov x1, x24
    bl jr_parse_issue_line
    tbnz x0, #63, 95f               // NOT_MINE
    cbnz x0, 15f                    // SerdeErr
    mov x0, x24
    bl je_normalize_issue
    cbnz x0, 95f
    // Check duplicate id
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [x24, #PI_ID]
    bl je_seen_str
    cbz x0, 13f
    add x23, x23, #1
    cmp x22, #10
    b.hs 19f
    // Preview: "line N: Duplicate issue id '<id>'"
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_pf_line
    mov x1, #je_pf_line_len
    bl SYM(out_bytes)
    add x0, x25, #1
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ADDR x0, je_pf_dup1
    mov x1, #je_pf_dup1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_pf_sq
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x26
    add x1, x21, x22, lsl #4
    bl je_capture_out_to_arena
    add x22, x22, #1
    b 19f
13: // Insert id into seen_ids
    ldp x9, x10, [x24, #PI_ID]
    add x11, x19, x20, lsl #4
    stp x9, x10, [x11]
    add x20, x20, #1
    // Validate issue
    mov x0, x24
    add x1, sp, #232                // details STR
    bl je_validate_issue
    tbnz x0, #63, 95f
    cbz x0, 19f
    add x23, x23, #1
    cmp x22, #10
    b.hs 19f
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_pf_line
    mov x1, #je_pf_line_len
    bl SYM(out_bytes)
    add x0, x25, #1
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, x21, x22, lsl #4
    bl je_capture_out_to_arena
    add x22, x22, #1
    b 19f
15: // SerdeErr in preflight
    ADDR x9, SYM(g_je_unread)
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    add x23, x23, #1
    cmp x22, #10
    b.hs 19f
    add x0, sp, #152
    add x1, sp, #232
    bl jr_format_serde
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_pf_line
    mov x1, #je_pf_line_len
    bl SYM(out_bytes)
    add x0, x25, #1
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, x21, x22, lsl #4
    bl je_capture_out_to_arena
    ADDR x9, SYM(g_je_unread)
    ldr x10, [x9, #16]
    cbnz x10, 18f
    add x10, x21, x22, lsl #4
    ldp x10, x11, [x10]
    stp x10, x11, [x9, #8]
18: add x22, x22, #1
19: add x25, x25, #1
    b 10b

20: // Did preflight find conflict markers or invalid records?
    ldr x25, [sp, #144]             // nmarkers
    orr x9, x25, x23
    cbz x9, 30f                     // preflight passed -> run direct/semantic checks!
    // Format "Preflight checks failed:\n..."
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_pf_head
    mov x1, #je_pf_head_len
    bl SYM(out_bytes)
    cbz x25, 25f
    ADDR x0, je_pf_mk1
    mov x1, #je_pf_mk1_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, je_pf_mk2
    mov x1, #je_pf_mk2_len
    bl SYM(out_bytes)
    ldr x27, [sp, #136]             // markers
    mov x19, #0
21: cmp x19, x25
    b.hs 23f
    cmp x19, #3
    b.hs 23f
    cbz x19, 22f
    ADDR x0, je_pf_semi
    mov x1, #2
    bl SYM(out_bytes)
22: ADDR x0, je_pf_line
    mov x1, #je_pf_line_len
    bl SYM(out_bytes)
    add x20, x27, x19, lsl #5
    ldr x0, [x20, #CM_LINE]
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldr x0, [x20, #CM_KIND]
    bl je_out_marker_kind
    ldp x9, x10, [x20, #CM_BRANCH]
    cbz x9, 225f
    ADDR x0, je_cm_lp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CM_BRANCH]
    bl SYM(out_bytes)
    ADDR x0, je_cm_rp
    mov x1, #1
    bl SYM(out_bytes)
225:
    add x19, x19, #1
    b 21b
23: cmp x25, #3
    b.ls 24f
    ADDR x0, je_pf_more
    mov x1, #je_pf_more_len
    bl SYM(out_bytes)
24: ADDR x0, je_pf_mk_h
    mov x1, #je_pf_mk_h_len
    bl SYM(out_bytes)
25: cbz x23, 29f
    ADDR x0, je_pf_jv1
    mov x1, #je_pf_jv1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, je_pf_jv2
    mov x1, #je_pf_jv2_len
    bl SYM(out_bytes)
    mov x19, #0
26: cmp x19, x22
    b.hs 28f
    cbz x19, 27f
    ADDR x0, je_pf_semi
    mov x1, #2
    bl SYM(out_bytes)
27: add x9, x21, x19, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    add x19, x19, #1
    b 26b
28: cmp x23, x22
    b.ls 285f
    ADDR x0, je_pf_more
    mov x1, #je_pf_more_len
    bl SYM(out_bytes)
285:
    ADDR x0, je_pf_jv_h
    mov x1, #je_pf_jv_h_len
    bl SYM(out_bytes)
29: mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    ADDR x9, SYM(g_je_checked)
    stp x0, x1, [x9]
    bl SYM(error_config)
    b 99f

    // =========================================================================
    // 4. Direct mode & semantic checks
    // =========================================================================
30: // Check conflict markers in direct mode (needs absolute path!)
    ldr x25, [sp, #144]
    cbz x25, 35f
    ldr x9, [sp, #104]              // path STR*
    cbz x9, 95f
    ldp x10, x11, [x9]
    cbz x11, 95f
    ldrb w12, [x10]
    CMP_ABS x10, w12
    b.eq 301f
    bl SYM(setup_jsonl_named)       // only BEADS_JSONL is said as it's spelled
    cbz x0, 95f
301:
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_cm_head
    mov x1, #je_cm_head_len
    bl SYM(out_bytes)
    ldr x9, [sp, #104]
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, je_cm_dot_nl
    mov x1, #je_cm_dot_nl_len
    bl SYM(out_bytes)
    ldr x27, [sp, #136]
    mov x19, #0
31: cmp x19, x25
    b.hs 33f
    cmp x19, #5
    b.hs 33f
    ldr x9, [sp, #104]
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, e_m_colon_sp
    mov x1, #1                      // ":"
    bl SYM(out_bytes)
    add x20, x27, x19, lsl #5
    ldr x0, [x20, #CM_LINE]
    bl SYM(out_u64)
    ADDR x0, e_dym_sp
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [x20, #CM_KIND]
    bl je_out_marker_kind
    ldp x9, x10, [x20, #CM_BRANCH]
    cbz x9, 32f
    ADDR x0, je_cm_lp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #CM_BRANCH]
    bl SYM(out_bytes)
    ADDR x0, je_cm_rp
    mov x1, #1
    bl SYM(out_bytes)
32: ADDR x0, e_j_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x19, x19, #1
    b 31b
33: ADDR x0, je_cm_tail
    mov x1, #je_cm_tail_len
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f

35: // Parse all lines into issues[] array (PISS[nlines]) + seen_ids
    ldr x21, [sp, #128]             // nlines
    add x9, x21, #1
    mov x10, #PI_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    mov x19, x0                     // issues (PISS*)
    mov x20, #0                     // nissues
    add x0, x21, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // seen_ids (STR*)
    mov x23, #0                     // seen_cnt
    mov x24, #0                     // line idx (0-based)
36: cmp x24, x21
    b.lo 365f
    ldr x9, [sp, #112]
    cmp x9, #2
    b.ne 50f
    ldr x0, [sp, #256]              // as show reads them, each line is good
    cbz x0, 95f
    mov x0, #0
    b 99f
365:
    ldr x10, [sp, #120]
    add x10, x10, x24, lsl #4
    ldp x0, x1, [x10]
    add x2, sp, #216
    bl jr_trim_ascii
    cbnz x0, 95f
    ldp x25, x26, [sp, #216]
    cbz x26, 39f                    // blank line
    ADDR x9, SYM(g_je_line)
    ldr x9, [x9]
    cbz x9, 366f
    ldr x10, [sp, #120]             // who only wants the id, counts what stands before
    ldp x25, x26, [x10]
366: stp x25, x26, [sp, #152]
    stp xzr, xzr, [sp, #168]
    stp xzr, xzr, [sp, #184]
    stp xzr, xzr, [sp, #200]
    mov x9, #PI_SIZE
    madd x27, x20, x9, x19          // &issues[nissues]
    add x9, x24, #1
    str x9, [x27, #PI_LINE]
    add x0, sp, #152
    mov x1, x27
    bl jr_parse_issue_line
    tbnz x0, #63, 95f
    cbz x0, 37f
    // Direct Invalid JSON at line N: <serde_err>
    add x0, sp, #152
    add x1, sp, #232
    bl jr_format_serde
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_dir_inv1
    mov x1, #je_dir_inv1_len
    bl SYM(out_bytes)
    add x0, x24, #1
    ADDR x9, SYM(g_je_line)
    ldr x9, [x9]
    cmp x9, #0
    csel x0, x0, x9, eq
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f
37: mov x0, x27
    bl je_normalize_issue
    cbnz x0, 95f
    ldr x9, [sp, #112]
    cmp x9, #2
    b.eq 38f
    mov x0, x27
    add x1, sp, #232
    bl je_validate_issue
    tbnz x0, #63, 95f
    cbz x0, 38f
    // Direct Validation failed for issue <id> at line N: <details>
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_dir_val1
    mov x1, #je_dir_val1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x27, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_at_line
    mov x1, #je_at_line_len
    bl SYM(out_bytes)
    add x0, x24, #1
    bl SYM(out_u64)
    ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f
38: // Check duplicate issue id
    mov x0, x22
    mov x1, x23
    ldp x2, x3, [x27, #PI_ID]
    bl je_seen_str
    cbz x0, 385f
    // Duplicate issue id '<id>' in <abs_path> at line N
    ldr x9, [sp, #104]
    cbz x9, 95f
    ldp x10, x11, [x9]
    cbz x11, 95f
    ldrb w12, [x10]
    CMP_ABS x10, w12
    b.ne 95f
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_pf_dup1
    mov x1, #je_pf_dup1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x27, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_dir_dupin
    mov x1, #je_dir_dupin_len
    bl SYM(out_bytes)
    ldr x9, [sp, #104]
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, je_at_line
    mov x1, #je_at_line_len
    bl SYM(out_bytes)
    add x0, x24, #1
    bl SYM(out_u64)
    mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f
385:
    ldp x9, x10, [x27, #PI_ID]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    add x20, x20, #1
39: add x24, x24, #1
    b 36b

50: // =========================================================================
    // 5. Cross-issue checks: duplicate external_ref, comment.issue_id, duplicate comment.id
    // =========================================================================
    ADDR x9, SYM(g_je_scanned)
    mov x10, #1
    str x10, [x9]
    add x0, x20, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // seen_ext_refs (STR*)
    mov x22, #0                     // seen_ext_cnt
    mov x24, #0                     // i = 0..nissues
51: cmp x24, x20
    b.hs 60f
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19          // iss
    ldr w9, [x25, #PI_FLAGS]
    tbnz w9, #2, 59f                // skip ephemeral
    // Check duplicate external_ref
    ldp x2, x3, [x25, #PI_EXT_REF]
    cbz x2, 52f
    mov x0, x21
    mov x1, x22
    bl je_seen_str
    cbz x0, 515f
    ADDR x28, SYM(g_ctx)
    ldr x26, [x28, #CTX_OUT_LEN]
    ADDR x0, je_dir_ext
    mov x1, #je_dir_ext_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #PI_EXT_REF]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f
515:
    ldp x9, x10, [x25, #PI_EXT_REF]
    add x11, x21, x22, lsl #4
    stp x9, x10, [x11]
    add x22, x22, #1
52: // Check comments: issue_id match & duplicate positive id
    ADDR x9, SYM(g_je_each)
    ldr x9, [x9]
    cbnz x9, 59f
    ldr x26, [x25, #PI_CMTS]
    ldr x27, [x25, #PI_NCMTS]
    cbz x27, 59f
    mov x28, #0                     // cidx
53: cmp x28, x27
    b.hs 59f
    mov x9, #PCMT_SIZE
    madd x23, x28, x9, x26          // cmt
    ldp x0, x9, [x23, #PCMT_ISSUE_ID]
    ldp x1, x10, [x25, #PI_ID]
    cmp x9, x10
    b.ne 54f
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, 55f
54: // comment.issue_id mismatch
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_cmt_mis1
    mov x1, #je_cmt_mis1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PCMT_ISSUE_ID]
    bl SYM(out_bytes)
    ADDR x0, je_cmt_mis2
    mov x1, #je_cmt_mis2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_pf_sq
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ADDR x0, je_f_cmt_iid
    ldp x1, x2, [sp, #216]
    bl SYM(error_validation)
    b 99f
55: ldr x9, [x23, #PCMT_ID]
    cmp x9, #0
    b.le 58f
    // Check if any earlier comment 0..cidx-1 had same positive id
    mov x10, #0
56: cmp x10, x28
    b.hs 58f
    mov x11, #PCMT_SIZE
    madd x12, x10, x11, x26
    ldr x13, [x12, #PCMT_ID]
    cmp x13, x9
    b.eq 57f
    add x10, x10, #1
    b 56b
57: str x12, [sp, #248]             // the same one in all?
    add x0, x12, #PCMT_AUTHOR
    add x1, x23, #PCMT_AUTHOR
    bl SYM(k_compare)
    cbnz x0, 575f
    ldr x0, [sp, #248]
    add x0, x0, #PCMT_BODY
    add x1, x23, #PCMT_BODY
    bl SYM(k_compare)
    cbnz x0, 575f
    ldr x12, [sp, #248]
    ldp x9, x10, [x12, #PCMT_DATE]
    ldp x11, x13, [x23, #PCMT_DATE]
    cmp x9, x11
    b.ne 575f
    cmp x10, x13
    b.ne 575f
    ldp x9, x10, [x12, #(PCMT_DATE + 16)]
    ldp x11, x13, [x23, #(PCMT_DATE + 16)]
    cmp x9, x11
    b.ne 575f
    cmp x10, x13
    b.eq 58f
575: // duplicate import comment id <N>
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_cmt_dup
    mov x1, #je_cmt_dup_len
    bl SYM(out_bytes)
    ldr x0, [x23, #PCMT_ID]
    bl SYM(out_i64)
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ADDR x0, je_f_cmt_id
    ldp x1, x2, [sp, #216]
    bl SYM(error_validation)
    b 99f
58: ADDR x9, SYM(g_je_each)
    ldr x9, [x9]
    cbnz x9, 73f
    add x28, x28, #1
    b 53b
59: add x24, x24, #1
    b 51b

60: // =========================================================================
    // 6. Per-issue dependencies & comment body/author checks
    // =========================================================================
    mov x24, #0
61: cmp x24, x20
    b.hs 75f
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19          // iss
    ldr w9, [x25, #PI_FLAGS]
    tbnz w9, #2, 74f                // skip ephemeral
    ADDR x9, SYM(g_je_only)
    ldr x9, [x9]
    cbz x9, 611f
    ldr x10, [x25, #PI_LINE]
    ldrb w9, [x9, x10]
    cbz w9, 74f
    ADDR x9, SYM(g_je_each)
    ldr x9, [x9]
    cbz x9, 611f
    add x0, x25, #PI_ID             // the line gets the id of the issue that it stands for before br looks at it
    bl SYM(mg_new_name)
    ldp x26, x27, [x25, #PI_DEPS]
612: cbz x27, 613f
    add x0, x26, #PDEP_ISSUE_ID
    bl SYM(mg_new_name)
    add x0, x26, #PDEP_TARGET
    bl SYM(mg_new_name)
    add x26, x26, #PDEP_SIZE
    sub x27, x27, #1
    b 612b
613: ldr x26, [x25, #PI_CMTS]
    ldr x27, [x25, #PI_NCMTS]
614: cbz x27, 611f
    add x0, x26, #PCMT_ISSUE_ID
    bl SYM(mg_new_name)
    add x26, x26, #PCMT_SIZE
    sub x27, x27, #1
    b 614b
611:
    // Dependencies
    ldp x26, x27, [x25, #PI_DEPS]
    mov x28, #0                     // didx
62: cmp x28, x27
    b.hs 70f
    mov x9, #PDEP_SIZE
    madd x23, x28, x9, x26          // dep
    // dep.issue_id != issue.id
    ldp x0, x9, [x23, #PDEP_ISSUE_ID]
    ldp x1, x10, [x25, #PI_ID]
    cmp x9, x10
    b.ne 63f
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, 64f
63: JE_SURE
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_dep_mis1
    mov x1, #je_dep_mis1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PDEP_ISSUE_ID]
    bl SYM(out_bytes)
    ADDR x0, je_cmt_mis2
    mov x1, #je_cmt_mis2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_pf_sq
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ADDR x0, je_f_dep_iid
    ldp x1, x2, [sp, #216]
    bl SYM(error_validation)
    b 99f
64: // Self-dependency: issue.id == dep.depends_on_id
    ldp x0, x9, [x25, #PI_ID]
    ldp x1, x10, [x23, #PDEP_TARGET]
    cmp x9, x10
    b.ne 65f
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 65f
    JE_SURE
    ldp x0, x1, [x25, #PI_ID]
    bl SYM(error_self_dependency)
    b 99f
65: // dep.metadata strict JSON value check (depth 127)
    ldp x9, x10, [x23, #PDEP_META]
    cbz x9, 69f
    stp x9, x10, [sp, #152]
    stp xzr, xzr, [sp, #168]
    stp xzr, xzr, [sp, #184]
    stp xzr, xzr, [sp, #200]
    add x0, sp, #152
    mov x1, #127
    bl jr_parse_strict_value
    tbnz x0, #63, 95f
    cbnz x0, 66f
    add x0, sp, #152
    bl jr_expect_eof
    cbz x0, 69f
66: // Format dependencies[didx].metadata validation error
    JE_SURE
    add x0, sp, #152
    add x1, sp, #232                // serde err STR
    bl jr_format_serde
    // field = "dependencies[" + didx + "].metadata\0"
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_dm_1
    mov x1, #je_dm_1_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, je_dm_2
    mov x1, #je_dm_2_len
    bl SYM(out_bytes)
    mov x0, #0
    strb w0, [sp, #216]
    add x0, sp, #216
    mov x1, #1                      // NUL terminator
    bl SYM(out_bytes)
    ldr x0, [sp, #248]
    add x1, sp, #216                // field STR (with NUL at end!)
    bl je_capture_out_to_arena
    ldr x21, [sp, #216]             // field C string ptr
    // reason = "dependency metadata must be valid JSON for issue " + id + " -> " + target + " (type=" + type + "); found " + val_shown + ": " + serde_err + [hint]
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_dm_r1
    mov x1, #je_dm_r1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_dm_r2
    mov x1, #je_dm_r2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PDEP_TARGET]
    bl SYM(out_bytes)
    ADDR x0, je_dm_r3
    mov x1, #je_dm_r3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PDEP_TYPE]
    bl SYM(out_bytes)
    ADDR x0, je_dm_r4
    mov x1, #je_dm_r4_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PDEP_META]
    cbnz x1, 67f
    ADDR x0, je_dm_empty
    mov x1, #je_dm_empty_len
    bl SYM(out_bytes)
    b 68f
67: add x2, sp, #216
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #216]
    bl SYM(out_bytes)
68: ADDR x0, e_m_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_bytes)
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    mov x0, x21
    ldp x1, x2, [sp, #216]
    bl SYM(error_validation)
    b 99f
69: add x0, x23, #PDEP_TYPE
    add x1, x25, #PI_ID
    add x2, x23, #PDEP_TARGET
    bl SYM(link_outside)
    cbz x0, 691f
    JE_SURE
    add x0, x23, #PDEP_TYPE
    add x1, x25, #PI_ID
    add x2, x23, #PDEP_TARGET
    bl SYM(link_refused)
    cbnz x0, 99f
691:
    add x28, x28, #1
    b 62b

70: // Comment content / author checks (single error -> error_validation; multi-error -> ValidationErrors)
    ldr x26, [x25, #PI_CMTS]
    ldr x27, [x25, #PI_NCMTS]
    mov x28, #0
71: cmp x28, x27
    b.hs 74f
    mov x9, #PCMT_SIZE
    madd x23, x28, x9, x26
    ADDR x9, SYM(g_je_each)
    ldr x9, [x9]
    cbz x9, 710f
    ldp x0, x9, [x23, #PCMT_ISSUE_ID]
    ldp x1, x10, [x25, #PI_ID]
    cmp x9, x10
    b.ne 54b
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 54b
710: mov x21, #0                    // bitmask: bit0=content empty, bit1=content NUL, bit2=author empty, bit3=author >200
    // 1. content empty
    ldp x0, x1, [x23, #PCMT_BODY]
    add x2, sp, #216
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #224]
    cbnz x9, 711f
    orr x21, x21, #1
711:
    // 2. content NUL
    ldp x0, x1, [x23, #PCMT_BODY]
    bl je_has_nul
    cbz x0, 712f
    orr x21, x21, #2
712:
    // 3. author empty
    ldp x0, x1, [x23, #PCMT_AUTHOR]
    add x2, sp, #216
    bl jr_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #224]
    cbnz x9, 713f
    orr x21, x21, #4
713:
    // 4. author > 200 bytes
    ldr x9, [x23, #(PCMT_AUTHOR + 8)]
    cmp x9, #200
    b.ls 714f
    orr x21, x21, #8
714:
    cbz x21, 715f
    mov x0, x21
    bl je_emit_cmt_verrs
    b 99f
715: ADDR x9, SYM(g_je_each)
    ldr x9, [x9]
    cbnz x9, 55b
73: add x28, x28, #1
    b 71b
74: add x24, x24, #1
    b 61b

75: ldr x9, [sp, #256]
    cbz x9, 750f
    mov x0, #0
    b 99f
750: // =========================================================================
    // 7. Out-of-range datetimes (year < 0 || year > 9999) + Semantic verification
    // =========================================================================
    // 7a. Issue dates (7 contiguous PDATEs at PI_CREATED..PI_COMPACTED)
    mov x24, #0
751:
    cmp x24, x20
    b.hs 754f
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19
    ldr w9, [x25, #PI_FLAGS]
    tbnz w9, #2, 7535f
    mov x26, #0                     // slot 0..6
752:
    cmp x26, #7
    b.hs 7535f
    add x27, x25, #PI_CREATED
    add x27, x27, x26, lsl #5
    cmp x26, #2
    b.lo 7525f
    ldr w9, [x27, #PD_HAS]
    cbz w9, 753f
7525:
    ldr w9, [x27, #PD_YEAR]
    cmp w9, #0
    b.lt 758f
    mov w10, #9999
    cmp w9, w10
    b.gt 758f
753:
    add x26, x26, #1
    b 752b
7535:
    add x24, x24, #1
    b 751b

754: // 7b. Dependency dates
    mov x24, #0
7541:
    cmp x24, x20
    b.hs 756f
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19
    ldr w9, [x25, #PI_FLAGS]
    tbnz w9, #2, 7555f
    ldp x21, x22, [x25, #PI_DEPS]
    mov x26, #0
7542:
    cmp x26, x22
    b.hs 7555f
    mov x9, #PDEP_SIZE
    madd x27, x26, x9, x21
    add x27, x27, #PDEP_DATE
    ldr w9, [x27, #PD_YEAR]
    cmp w9, #0
    b.lt 758f
    mov w10, #9999
    cmp w9, w10
    b.gt 758f
    add x26, x26, #1
    b 7542b
7555:
    add x24, x24, #1
    b 7541b

756: // 7c. Comment dates (tracking next_cid)
    mov x28, #1                     // next_cid
    mov x24, #0
7561:
    cmp x24, x20
    b.hs 76f
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19
    ldr w9, [x25, #PI_FLAGS]
    tbnz w9, #2, 7575f
    ldr x21, [x25, #PI_CMTS]
    ldr x22, [x25, #PI_NCMTS]
    mov x26, #0
7562:
    cmp x26, x22
    b.hs 7575f
    mov x9, #PCMT_SIZE
    madd x27, x26, x9, x21
    ldr x23, [x27, #PCMT_ID]
    cmp x23, #0
    b.le 7563f
    cmp x23, x28
    b.lt 7564f
    add x28, x23, #1
    b 7564f
7563:
    mov x23, x28
    add x28, x28, #1
7564:
    add x27, x27, #PCMT_DATE
    ldr w9, [x27, #PD_YEAR]
    cmp w9, #0
    b.lt 759f
    mov w10, #9999
    cmp w9, w10
    b.gt 759f
    add x26, x26, #1
    b 7562b
7575:
    add x24, x24, #1
    b 7561b

758: // Unparseable datetime on issue or dep: x27 = const PDATE *
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_unp_dt
    mov x1, #je_unp_dt_len
    bl SYM(out_bytes)
    mov x0, x27
    bl je_out_rfc3339_utc
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f

759: // Unparseable datetime on comment: x23 = cid, x27 = const PDATE *
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_cmt_ts1
    mov x1, #je_cmt_ts1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_i64)
    ADDR x0, je_cmt_ts2
    mov x1, #je_cmt_ts2_len
    bl SYM(out_bytes)
    mov x0, x27
    bl je_out_rfc3339_utc
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_config)
    b 99f

76: mov x24, #0
77: cmp x24, x20
    b.hs 95f                        // no error diagnosed -> NOT_MINE
    mov x9, #PI_SIZE
    madd x25, x24, x9, x19
    ldr w26, [x25, #PI_FLAGS]
    tbnz w26, #2, 79f               // skip ephemeral
    mov x27, #0                     // diff bits: bit0=agent_context, bit1=dependencies, bit2=source_repo (sorted!)
    tbz w26, #3, 771f
    orr x27, x27, #1
771:
    tbz w26, #4, 772f
    orr x27, x27, #4
772:
    // Check mixed-case "external:" dep whose target is not a non-ephemeral issue
    ldp x21, x22, [x25, #PI_DEPS]
    mov x28, #0
773:
    cmp x28, x22
    b.hs 78f
    mov x9, #PDEP_SIZE
    madd x23, x28, x9, x21
    ldp x9, x10, [x23, #PDEP_TARGET]
    cmp x10, #9
    b.lo 779f
    // Check if starts with exact lowercase "external:"
    mov x0, x9
    mov x1, #9
    ADDR x2, je_w_ext_low
    mov x3, #9
    bl e_str_starts
    cbnz x0, 779f
    // Check case-insensitive "external:"
    mov x11, #0
    ADDR x12, je_w_ext_low
774:
    cmp x11, #9
    b.hs 775f
    ldrb w13, [x9, x11]
    sub w14, w13, #'A'
    cmp w14, #25
    b.hi 7745f
    add w13, w13, #32
7745:
    ldrb w14, [x12, x11]
    cmp w13, w14
    b.ne 779f
    add x11, x11, #1
    b 774b
775:
    // Is target in non-ephemeral issues?
    mov x11, #0
776:
    cmp x11, x20
    b.hs 777f
    mov x12, #PI_SIZE
    madd x13, x11, x12, x19
    ldr w14, [x13, #PI_FLAGS]
    tbnz w14, #2, 7765f
    ldp x0, x14, [x13, #PI_ID]
    ldp x1, x15, [x23, #PDEP_TARGET]
    cmp x14, x15
    b.ne 7765f
    mov x2, x14
    str x11, [sp, #248]
    bl SYM(k_equal)
    ldr x11, [sp, #248]
    cbnz x0, 779f                   // target IS an imported issue -> ok
7765:
    add x11, x11, #1
    b 776b
777:
    orr x27, x27, #2                // dependencies differs!
    b 78f
779:
    add x28, x28, #1
    b 773b
78: cbz x27, 79f
    // Emit SYNC_CONFLICT semantic verification error!
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_OUT_LEN]
    str x12, [sp, #248]
    ADDR x0, je_sem1
    mov x1, #je_sem1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #PI_ID]
    bl SYM(out_bytes)
    ADDR x0, je_sem2
    mov x1, #je_sem2_len
    bl SYM(out_bytes)
    mov x28, #0                     // printed_any
    tbz x27, #0, 781f
    ADDR x0, je_w_agent_ctx
    mov x1, #je_w_agent_ctx_len
    bl SYM(out_bytes)
    mov x28, #1
781:
    tbz x27, #1, 782f
    cbz x28, 7815f
    ADDR x0, je_comma_sp
    mov x1, #2
    bl SYM(out_bytes)
7815:
    ADDR x0, je_w_deps
    mov x1, #je_w_deps_len
    bl SYM(out_bytes)
    mov x28, #1
782:
    tbz x27, #2, 783f
    cbz x28, 7825f
    ADDR x0, je_comma_sp
    mov x1, #2
    bl SYM(out_bytes)
7825:
    ADDR x0, je_w_src_repo
    mov x1, #je_w_src_repo_len
    bl SYM(out_bytes)
783:
    ADDR x0, je_sem3
    mov x1, #je_sem3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #248]
    add x1, sp, #216
    bl je_capture_out_to_arena
    ldp x0, x1, [sp, #216]
    bl SYM(error_sync_conflict)
    b 99f
79: add x24, x24, #1
    b 77b

95: mov x0, #NOT_MINE
99: cmp x0, #0
    b.le .Lje_out
    mov x19, x0
    ADDR x9, SYM(g_je_scanned)
    ldr x0, [x9]
    mov x1, #0
    bl SYM(bars_opened)
    mov x0, x19
.Lje_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #272
    ret
END(error_jsonl)

// je_out_pad(x0 = u64 val, x1 = min_width <= 16): emits zero-padded decimal to out buffer
je_out_pad:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x9, sp, #48                 // end of 32-byte scratch at [sp+16..48)
    mov x10, x9
    mov x11, #10
1:  udiv x12, x0, x11
    msub x13, x12, x11, x0
    add w13, w13, #'0'
    sub x10, x10, #1
    strb w13, [x10]
    mov x0, x12
    cbnz x0, 1b
2:  sub x12, x9, x10
    cmp x12, x1
    b.hs 3f
    sub x10, x10, #1
    mov w13, #'0'
    strb w13, [x10]
    b 2b
3:  mov x0, x10
    sub x1, x9, x10
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #48
    ret

// je_out_rfc3339_utc(x0 = const PDATE *d): emits format_rfc3339_utc(*d) to out buffer
je_out_rfc3339_utc:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldrsw x20, [x19, #PD_YEAR]
    cmp x20, #0
    b.ge 1f
    mov w9, #'-'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    neg x0, x20
    b 3f
1:  mov x9, #9999
    cmp x20, x9
    b.le 2f
    mov w9, #'+'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
2:  mov x0, x20
3:  mov x1, #4
    bl je_out_pad
    mov w9, #'-'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x19, #PD_MONTH]
    mov x1, #2
    bl je_out_pad
    mov w9, #'-'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x19, #PD_DAY]
    mov x1, #2
    bl je_out_pad
    mov w9, #'T'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x19, #PD_HOUR]
    mov x1, #2
    bl je_out_pad
    mov w9, #':'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr w0, [x19, #PD_MIN]
    mov x1, #2
    bl je_out_pad
    mov w9, #':'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    ldr w20, [x19, #PD_SEC]
    ldr w21, [x19, #PD_NANO]
    mov w9, #0xca00                 // 1_000_000_000 = 0x3b9aca00
    movk w9, #0x3b9a, lsl #16
    cmp w21, w9
    b.lo 4f
    mov w20, #60
    sub w21, w21, w9
4:  mov w0, w20
    mov x1, #2
    bl je_out_pad
    cbz w21, 7f
    mov w9, #'.'
    strb w9, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl SYM(out_bytes)
    mov w9, #0x4240                 // 1_000_000 = 0xf4240
    movk w9, #0xf, lsl #16
    udiv w10, w21, w9
    msub w11, w10, w9, w21
    cbnz w11, 5f
    mov w0, w10
    mov x1, #3
    bl je_out_pad
    b 7f
5:  mov w9, #1000
    udiv w10, w21, w9
    msub w11, w10, w9, w21
    cbnz w11, 6f
    mov w0, w10
    mov x1, #6
    bl je_out_pad
    b 7f
6:  mov w0, w21
    mov x1, #9
    bl je_out_pad
7:  ADDR x0, je_dt_z
    mov x1, #je_dt_z_len
    bl SYM(out_bytes)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// je_cmt_verr_info(x0 = bit index 0..3) -> x0 = field C str, x1 = reason_p, x2 = reason_n
je_cmt_verr_info:
    cmp x0, #0
    b.ne 1f
    ADDR x0, je_f_content
    ADDR x1, je_v_empty
    mov x2, #je_v_empty_len
    ret
1:  cmp x0, #1
    b.ne 2f
    ADDR x0, je_f_content
    ADDR x1, je_v_nul
    mov x2, #je_v_nul_len
    ret
2:  cmp x0, #2
    b.ne 3f
    ADDR x0, je_f_author
    ADDR x1, je_v_empty
    mov x2, #je_v_empty_len
    ret
3:  ADDR x0, je_f_author
    ADDR x1, je_v_200
    mov x2, #je_v_200_len
    ret

// je_emit_cmt_verrs(x0 = non-zero 4-bit mask): emits ValidationFailed or ValidationErrors (brerror.rt:541)
je_emit_cmt_verrs:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // mask
    // Check if exactly 1 bit is set: (mask & (mask - 1)) == 0
    sub x9, x19, #1
    tst x19, x9
    b.ne 10f
    // Single error: find which bit 0..3
    mov x0, #0
1:  mov x9, #1
    lsl x9, x9, x0
    tst x19, x9
    b.ne 2f
    add x0, x0, #1
    b 1b
2:  bl je_cmt_verr_info
    bl SYM(error_validation)
    b 99f

10: // Multi-error ValidationErrors!
    // 1. Build message into out buffer & capture to [sp, #80..95]
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    ADDR x0, je_mv_open
    mov x1, #je_mv_open_len
    bl SYM(out_bytes)
    mov x22, #0                     // bit 0..3
    mov x23, #0                     // printed_any
11: cmp x22, #4
    b.hs 15f
    mov x9, #1
    lsl x9, x9, x22
    tst x19, x9
    b.eq 14f
    cbz x23, 12f
    ADDR x0, je_comma_sp
    mov x1, #2
    bl SYM(out_bytes)
12: mov x23, #1
    mov x0, x22
    bl je_cmt_verr_info
    str x0, [sp, #64]               // field C str
    stp x1, x2, [sp, #112]          // reason STR
    ADDR x0, je_mv_item1
    mov x1, #je_mv_item1_len
    bl SYM(out_bytes)
    ldr x0, [sp, #64]
    bl e_c_len
    mov x1, x0
    ldr x0, [sp, #64]
    add x2, sp, #128
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #128]
    bl SYM(out_bytes)
    ADDR x0, je_mv_item2
    mov x1, #je_mv_item2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    add x2, sp, #128
    bl SYM(err_debug_quote)
    ldp x0, x1, [sp, #128]
    bl SYM(out_bytes)
    ADDR x0, je_mv_item3
    mov x1, #je_mv_item3_len
    bl SYM(out_bytes)
14: add x22, x22, #1
    b 11b
15: mov w9, #']'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #80                 // msg STR
    bl je_capture_out_to_arena

    // 2. Build context {"errors":[{"field":...,"message":...},...]} -> [sp, #96..111]
    ldr x21, [x20, #CTX_OUT_LEN]
    ADDR x0, je_mv_copen
    mov x1, #je_mv_copen_len
    bl SYM(out_bytes)
    mov x22, #0
    mov x23, #0
21: cmp x22, #4
    b.hs 25f
    mov x9, #1
    lsl x9, x9, x22
    tst x19, x9
    b.eq 24f
    cbz x23, 22f
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
22: mov x23, #1
    mov x0, x22
    bl je_cmt_verr_info
    str x0, [sp, #64]
    stp x1, x2, [sp, #112]
    ADDR x0, je_mv_cf1
    mov x1, #je_mv_cf1_len
    bl SYM(out_bytes)
    ldr x0, [sp, #64]
    bl e_c_len
    mov x1, x0
    ldr x0, [sp, #64]
    bl SYM(out_quoted)
    ADDR x0, je_mv_cf2
    mov x1, #je_mv_cf2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl SYM(out_quoted)
    mov w9, #'}'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
24: add x22, x22, #1
    b 21b
25: ADDR x0, je_mv_cclose
    mov x1, #je_mv_cclose_len
    bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #96                 // ctx STR
    bl je_capture_out_to_arena

    ADDR x0, ec_VALIDATION_FAILED
    add x1, sp, #80
    mov x2, #0
    add x3, sp, #96
    mov x4, #-1
    bl SYM(error_put_retry)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// void fault_keep(int64_t status, uint64_t out_len): the error that was just made, with CTX_OUT_LEN before it, is given out by main.S in place of
// "this port doesn't do that yet" when the command ends with NOT_MINE. For what stops `br` before the command's own work. Both its texts are
// taken away again: the one for standard error, and with --json the one behind out_len.
FN(fault_keep)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #FT_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x19, [x21, #FT_STATUS]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOTE]
    stp x10, x11, [x21, #FT_NOTE]
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, x20
    add x1, x21, #FT_OUT
    bl SYM(out_taken)
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_FAULT]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(fault_keep)

// void out_taken(uint64_t out_len, STR *text): what was put out since CTX_OUT_LEN was out_len becomes a text of its own
FN(out_taken)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldr x0, [x21, #CTX_OUT_LEN]
    cmp x19, x0                     // an error in place of an answer begins at 0 again
    csel x19, xzr, x19, hi
    sub x0, x0, x19
    str x0, [x20, #8]
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [x20]
    ldr x10, [x21, #CTX_OUT_PTR]
    add x10, x10, x19
    ldr x11, [x20, #8]
1:  cbz x11, 2f
    ldrb w12, [x10], #1
    strb w12, [x0], #1
    sub x11, x11, #1
    b 1b
2:  str x19, [x21, #CTX_OUT_LEN]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(out_taken)

// int64_t issue_parses(const uint8_t *p, uint64_t n): does serde take this line for an issue (serde_json::from_str::<Issue>)? 1, 0, or
// NOT_MINE. What br's import says of it afterwards is another matter
FN(issue_parses)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    // [sp, #16..79] = JR, [sp, #80..95] = STR, [sp, #96] = PISS *
    add x2, sp, #80
    bl jr_trim_ascii
    cbnz x0, 8f
    mov x0, #PI_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #16]
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    add x0, sp, #16
    ldr x1, [sp, #96]
    bl jr_parse_issue_line
    tbnz x0, #63, 9f
    cmp x0, #0
    cset x0, eq
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #112
    ret
END(issue_parses)

// jr_parse_opt_u64(x0 = JR*) -> 0 ok, 1 err, NOT_MINE
jr_parse_opt_u64:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl jr_skip_ws
    tbnz x0, #63, 8f
    cmp w0, #'n'
    b.ne 2f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    ADDR x1, je_id_ull
    mov x2, #3
    bl jr_parse_ident
    b 10f
2:  mov x0, x19
    mov x1, #2
    mov x2, #0
    bl jr_parse_int
    b 10f
8:  mov x0, x19
    ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    bl jr_peek_err
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Records that serde reads by a table (typed.h): a line of routes.jsonl, metadata.json, a line of `dep import`

RODATA
TEXT_LIT ty_e_route,     "struct RouteEntry"
TEXT_LIT ty_l_route,     ", expected struct RouteEntry with 2 elements"
TEXT_LIT ty_l_metadata,  ", expected struct Metadata with 4 elements"
TEXT_LIT ty_e_line,      "struct DepImportLine"
TEXT_LIT ty_l_line,      ", expected struct DepImportLine with 5 elements"
TEXT_LIT ty_e_nested,    "struct DepImportNestedDependency"
TEXT_LIT ty_l_nested,    ", expected struct DepImportNestedDependency with 3 elements"
ty_prefix:               .asciz "prefix"
ty_path:                 .asciz "path"
ty_dep_type:             .asciz "dep_type"
ty_dependencies:         .asciz "dependencies"

// A table: what serde calls the record, the end of its message about a list that is too short, how many fields there are, a bit for each that has no
// default, the bytes of what comes out. Then for each field: its name, another name or 0, how it is read (TK_), where it goes
#define TY_WHAT     0
#define TY_SHORT    16
#define TY_FIELDS   32
#define TY_NEEDED   40
#define TY_BYTES    48
#define TY_ROWS     56
#define TR_NAME     0
#define TR_ALIAS    8
#define TR_KIND     16
#define TR_TO       24
#define TR_SIZE     32
#define TK_TEXT     0      // String: a STR
#define TK_MAY_TEXT 1      // Option<String>: a STR, its address 0 for null
#define TK_MAY_U64  2      // Option<u64>: thrown away
#define TK_NESTED   3      // Vec<DepImportNestedDependency>: address and count
RELRO
.p2align 3
ty_tables:
    .quad ty_route, ty_metadata, ty_line
ty_route:
    .quad ty_e_route, ty_e_route_len, ty_l_route, ty_l_route_len, 2, 3, TYR_SIZE
    .quad ty_prefix, 0, TK_TEXT, TYR_PREFIX
    .quad ty_path, 0, TK_TEXT, TYR_PATH
ty_metadata:
    .quad je_e_metadata, je_e_metadata_len, ty_l_metadata, ty_l_metadata_len, 4, 0, TYM_SIZE
    .quad jf_meta_db, 0, TK_TEXT, TYM_DATABASE
    .quad jf_meta_jsonl, 0, TK_TEXT, TYM_JSONL
    .quad jf_meta_backend, 0, TK_MAY_TEXT, TYM_BACKEND
    .quad jf_meta_ret, 0, TK_MAY_U64, 0
ty_line:
    .quad ty_e_line, ty_e_line_len, ty_l_line, ty_l_line_len, 5, 0, TYL_SIZE
    .quad jf_id, 0, TK_MAY_TEXT, TYL_ID
    .quad jf_issue_id, 0, TK_MAY_TEXT, TYL_ISSUE_ID
    .quad jf_depends_on_id, 0, TK_MAY_TEXT, TYL_TARGET
    .quad jf_type, ty_dep_type, TK_MAY_TEXT, TYL_TYPE
    .quad ty_dependencies, 0, TK_NESTED, TYL_NESTED
ty_nested:
    .quad ty_e_nested, ty_e_nested_len, ty_l_nested, ty_l_nested_len, 3, 2, TYN_SIZE
    .quad jf_issue_id, 0, TK_MAY_TEXT, TYN_ISSUE_ID
    .quad jf_depends_on_id, 0, TK_TEXT, TYN_TARGET
    .quad jf_type, ty_dep_type, TK_MAY_TEXT, TYN_TYPE
TEXT

// jr_parse_typed(x0 = JR*, x1 = out, x2 = table) -> 0 ok, 1 err, NOT_MINE. What has a default and isn't there stays as it is in out
//   x19 JR  x20 out  x21 table  x22 a bit for each field that was there  x23 how many of a list are read, or -1  x24 where the key ended  x25 a field's row
//   x26 its number
jr_parse_typed:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = STR, the key
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    mov x23, #-1
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'{'
    b.eq 10f
    cmp w0, #'['
    b.eq 20f
    mov x0, x19
    ldp x1, x2, [x21, #TY_WHAT]
    bl jr_unexpected_type
    b 99f

10: ldr x9, [x19, #JR_POS]          // an object
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #'}'
    b.eq 16f
11: mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #'"'
    b.ne 82f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    mov x1, #1
    add x2, sp, #80
    bl jr_parse_str_body
    cbnz x0, 99f
    ldr x24, [x19, #JR_POS]
    add x25, x21, #TY_ROWS
    mov x26, #0
12: ldr x9, [x21, #TY_FIELDS]
    cmp x26, x9
    b.hs 14f
    ldp x0, x1, [sp, #80]
    ldr x2, [x25, #TR_NAME]
    bl e_str_eq_c
    cbnz x0, 13f
    ldr x2, [x25, #TR_ALIAS]
    cbz x2, 125f
    ldp x0, x1, [sp, #80]
    bl e_str_eq_c
    cbnz x0, 13f
125: add x25, x25, #TR_SIZE
    add x26, x26, #1
    b 12b
13: lsr x9, x22, x26                // it is known: only once
    tbz x9, #0, 14f
    mov x0, x19
    ADDR x1, je_dup_f1
    mov x2, #je_dup_f1_len
    ldr x3, [x25, #TR_NAME]
    mov x4, x24
    bl jr_dup_or_miss
    b 99f
14: mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #':'
    b.ne 83f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    ldr x9, [x21, #TY_FIELDS]
    cmp x26, x9
    b.lo 30f
    mov x0, x19
    bl jr_ignore_value
    cbnz x0, 99f
15: mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 81f
    cmp w0, #','
    b.ne 155f
    ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x0, x19
    bl jr_skip_ws
    tbnz x0, #63, 80f
    cmp w0, #'}'
    b.eq 84f
    b 11b
155: cmp w0, #'}'
    b.ne 85f
16: ldr x9, [x19, #JR_POS]
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    ldr x9, [x21, #TY_NEEDED]       // the first that has no default and wasn't there
    bic x9, x9, x22
    cbz x9, 98f
    add x25, x21, #TY_ROWS
17: tbnz x9, #0, 18f
    lsr x9, x9, #1
    add x25, x25, #TR_SIZE
    b 17b
18: mov x0, x19
    ADDR x1, je_miss_f1
    mov x2, #je_miss_f1_len
    ldr x3, [x25, #TR_NAME]
    mov x4, #-1
    bl jr_dup_or_miss
    b 99f

20: ldr x9, [x19, #JR_POS]          // a list, with the fields in their order
    add x9, x9, #1
    str x9, [x19, #JR_POS]
    mov x23, #0
21: mov x0, x19
    mov x1, x23
    ldr x2, [x21, #TY_FIELDS]
    bl jr_seq_next
    cmp x0, #1
    b.eq 99f
    b.hi 22f
    mov x26, x23
    add x25, x21, #TY_ROWS
    mov x9, #TR_SIZE
    madd x25, x26, x9, x25
    add x23, x23, #1
    b 30f
22: mov x0, x19
    mov x1, x22
    ldr x2, [x21, #TY_NEEDED]
    ldp x3, x4, [x21, #TY_SHORT]
    bl jr_seq_short
    b 99f

30: mov x9, #1                      // the value of field x26
    lsl x9, x9, x26
    orr x22, x22, x9
    ldp x9, x10, [x25, #TR_KIND]
    add x1, x20, x10
    mov x0, x19
    cmp x9, #TK_MAY_TEXT
    b.lo 31f
    b.eq 32f
    cmp x9, #TK_MAY_U64
    b.eq 33f
    mov x3, x1
    add x4, x1, #8
    mov x1, #TYN_SIZE
    ADDR x2, jr_parse_nested
    bl jr_parse_vec_elem
    b 34f
31: bl jr_parse_string
    cbnz x0, 99f
    b 325f
32: str x1, [sp, #80]
    bl jr_skip_ws
    cmp w0, #'n'
    cset x24, eq                    // null
    mov x0, x19
    ldr x1, [sp, #80]
    bl jr_parse_opt_string
    cbnz x0, 99f
    cbnz x24, 35f
325: ldr x9, [x25, #TR_TO]          // an empty text is there, too
    ldr x10, [x20, x9]
    cbnz x10, 35f
    ADDR x10, je_t_bt
    str x10, [x20, x9]
    b 35f
33: bl jr_parse_opt_u64
34: cbnz x0, 99f
35: tbz x23, #63, 21b
    b 15b

80: ADDR x1, je_eof_val
    mov x2, #je_eof_val_len
    b 89f
81: ADDR x1, je_eof_obj
    mov x2, #je_eof_obj_len
    b 89f
82: ADDR x1, je_key_str
    mov x2, #je_key_str_len
    b 89f
83: ADDR x1, je_exp_colon
    mov x2, #je_exp_colon_len
    b 89f
84: ADDR x1, je_trail_c
    mov x2, #je_trail_c_len
    b 89f
85: ADDR x1, je_exp_c_rc
    mov x2, #je_exp_c_rc_len
89: mov x0, x19
    bl jr_peek_err
    b 99f
98: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jr_parse_nested(x0 = JR*, x1 = out): one of the dependencies in a line of `dep import`
jr_parse_nested:
    ADDR x2, ty_nested
    b jr_parse_typed

// int64_t typed_json(const uint8_t *p, uint64_t n, uint64_t which, void *out, STR *error): serde_json::from_str of the record TYPED_..., whose text is
// UTF-8. 0: out has it, zero where nothing was. 1: serde's message, with its place. Or NOT_MINE
//   x19 out  x20 error
#define TJ_JR 48
FN(typed_json)
    sub sp, sp, #(TJ_JR + JR_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x3
    mov x20, x4
    stp x0, x1, [sp, #(TJ_JR + JR_PTR)]
    stp xzr, xzr, [sp, #(TJ_JR + JR_POS)]
    stp xzr, xzr, [sp, #(TJ_JR + JR_ERR_N)]
    stp xzr, xzr, [sp, #(TJ_JR + JR_ERR_CL)]
    ADDR x9, ty_tables
    ldr x21, [x9, x2, lsl #3]
    ldr x9, [x21, #TY_BYTES]
1:  subs x9, x9, #8
    str xzr, [x19, x9]
    b.ne 1b
    add x0, sp, #TJ_JR
    mov x1, x19
    mov x2, x21
    bl jr_parse_typed
    cbnz x0, 2f
    add x0, sp, #TJ_JR
    bl jr_expect_eof
2:  cbz x0, 9f
    tbnz x0, #63, 9f
    add x0, sp, #TJ_JR
    mov x1, x20
    bl jr_format_serde
    mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(TJ_JR + JR_SIZE)
    ret
END(typed_json)

// int64_t error_metadata_json(const uint8_t *p, uint64_t n): br's error for a metadata.json that it can't read. NOT_MINE if it can, or in doubt
FN(error_metadata_json)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, the message  [sp, #48] = TYM_SIZE bytes
    mov x19, x0
    mov x20, x1
    cbz x20, 1f
    bl SYM(k_utf8)
    cbnz x0, 1f
    ADDR x0, je_bad_utf8
    mov x1, #je_bad_utf8_len
    bl SYM(error_io)
    b 9f
1:  mov x0, x19
    mov x1, x20
    mov x2, #TYPED_METADATA
    add x3, sp, #48
    add x4, sp, #32
    bl SYM(typed_json)
    cmp x0, #1
    b.ne 8f
    ldp x0, x1, [sp, #32]
    bl SYM(error_json)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(error_metadata_json)

NOTE_STACK
