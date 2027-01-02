// cmd_info.S (arm64): `br info` (cli/commands/info.rs): the tracker's files, what the engine has left beside the database, and what is in it.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "line.h"
#include "panel.h"
#include "engine.h"

#define SAMPLES 3
#define IN_SETUP 0
#define IN_LINE (IN_SETUP + SU_SIZE)
#define IN_SAYS (IN_LINE + L_SIZE)     // STR[5], as where_places gives them
#define IN_DIR IN_SAYS
#define IN_DB (IN_SAYS + 48)
#define IN_JSONL (IN_SAYS + 64)
#define IN_ENGINE (IN_SAYS + 80)
#define IN_PREFIX (IN_ENGINE + ENG_SIZE)    // STR: the one that counts
#define IN_FOUND (IN_PREFIX + 16)      // STR: the database's own
#define IN_DB_SIZE (IN_FOUND + 16)     // i64, -1 if there is none
#define IN_JSONL_SIZE (IN_DB_SIZE + 8)
#define IN_COUNT (IN_JSONL_SIZE + 8)   // i64: issues, -1 without a database
#define IN_NIDS (IN_COUNT + 8)
#define IN_IDS (IN_NIDS + 8)           // STR[SAMPLES]: the first ids
#define IN_CONFIG (IN_IDS + 16 * SAMPLES)   // the first CF, and the last
#define IN_CONFIG_LAST (IN_CONFIG + 8)
#define IN_LEASE (IN_CONFIG_LAST + 8)  // STR: the lease that `br` would have made
#define IN_RENEW (IN_LEASE + 16)       // u64: 1 if the engine's record has to be written anew
#define IN_DATABASE (IN_RENEW + 16)
#define IN_HAS_PROJ (IN_DATABASE + DB_SIZE)
#define IN_BC_STATE (IN_HAS_PROJ + 8)       // STR: blocked_cache_state
#define IN_PROJ_FLAGS (IN_BC_STATE + 16)    // bit 0: stale, bit 1: blocked mismatch, bit 2: ready mismatch, bit 3: no cache, bit 4: no child_counters
#define IN_PROJ_DEPS (IN_PROJ_FLAGS + 8)
#define IN_PROJ_CBLK (IN_PROJ_DEPS + 8)
#define IN_PROJ_CHILD (IN_PROJ_CBLK + 8)
#define IN_PROJ_OUT (IN_PROJ_CHILD + 8)     // uint64_t[8] from projection_counts
#define IN_UNREAD (IN_PROJ_OUT + 64)       // u64: 1 if br reads nothing in the database, and has said why. 2 if it had the lease before it found out
#define IN_TABLES (IN_UNREAD + 8)          // the first TN: the names of the tables, in their order
#define IN_TABLES_TEXT (IN_TABLES + 8)     // STR: the same for a person
#define IN_SQL_ISSUES (IN_TABLES_TEXT + 16)   // STR: how this table was made, and the next two
#define IN_SQL_DEPS (IN_SQL_ISSUES + 16)
#define IN_SQL_CACHE (IN_SQL_DEPS + 16)
#define IN_HAVE (IN_SQL_CACHE + 16)        // which of the numbers of --projections br gets: PH_*
#define IN_SIZE (((IN_HAVE + 8) + 15) & ~15)
#define TN_NAME 0                          // STR
#define TN_NEXT 16
#define TN_SIZE 24
#define PH_DEPS 0
#define PH_CACHED 1
#define PH_DIRECT 2
#define PH_COMPARED 3                      // cached and direct
#define PH_READY 4
#define PH_READY_DIRECT 5
#define PH_READY_COMPARED 6
#define PH_CHILDREN 7

// A row of `config`
#define CF_KEY 0
#define CF_VALUE 16
#define CF_NEXT 32
#define CF_SIZE 48

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm
// a STR of x19, as a JSON text, or as clean text
.macro QUOTE at
    ldp x0, x1, [x19, #(\at)]
    bl SYM(out_quoted)
.endm
.macro CLEAN at
    ldp x0, x1, [x19, #(\at)]
    mov x2, #0
    bl SYM(out_clean)
.endm
// a piece of the panel's text, x20
.macro PIECE style, label
    mov x0, x20
    mov x1, #\style
    ADDR x2, \label
    mov x3, #\label\()_len
    bl SYM(txt_add)
.endm

// a number of --projections, where br gets one
.macro NUMBER_IF have, label, at
    ldr x9, [x19, #IN_HAVE]
    tbz x9, #\have, 99f
    SAY \label
    ldr x0, [x19, #\at]
    bl SYM(out_u64)
99:
.endm
.macro PANEL_IF have, label, at, tail
    ldr x9, [x19, #IN_HAVE]
    tbz x9, #\have, 99f
    PIECE ST_DIM, \label
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #\at]
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, \tail
    mov x2, #\tail\()_len
    bl SYM(txt_put)
99:
.endm

RODATA
TEXT_LIT in_news, "No whats-new data available for br."
TEXT_LIT in_thanks, "Thanks for using br. See README for project acknowledgements."
TEXT_LIT in_j_news, "{\"whats_new\":"
TEXT_LIT in_j_thanks, "{\"thanks\":"
TEXT_LIT in_j_end, "}\n"
TEXT_LIT in_new_line, "\n"
TEXT_LIT in_comma, ","
TEXT_LIT in_list, ", "

TEXT_LIT in_j_db, "{\"database_path\":"
TEXT_LIT in_j_dir, ",\"beads_dir\":"
TEXT_LIT in_j_engine, ",\"engine\":{\"name\":\"frankensqlite\",\"crate\":\"fsqlite\",\"version\":\"0.4.10\",\"database\":"
TEXT_LIT in_j_sidecars, ",\"sidecars\":["
TEXT_LIT in_j_no_lease, "],\"sole_opener_lease\":null"
TEXT_LIT in_j_lease, "],\"sole_opener_lease\":{\"file\":"
TEXT_LIT in_j_held_null, ",\"held\":null}"
TEXT_LIT in_j_held_no, ",\"held\":false}"
TEXT_LIT in_j_held_yes, ",\"held\":true}"
TEXT_LIT in_j_artifacts, ",\"recovery_artifacts\":["
TEXT_LIT in_j_whole, "],\"recovery_artifacts_truncated\":false}"
TEXT_LIT in_j_cut, "],\"recovery_artifacts_truncated\":true}"
TEXT_LIT in_j_mode, ",\"mode\":\"direct\",\"daemon_connected\":false,\"daemon_fallback_reason\":\"no-daemon\",\"daemon_detail\":\"br runs in direct mode only\""
TEXT_LIT in_j_count, ",\"issue_count\":"
TEXT_LIT in_j_config, ",\"config\":{"
TEXT_LIT in_j_colon, ":"
TEXT_LIT in_j_close, "}"
TEXT_LIT in_j_db_size, ",\"db_size\":"
TEXT_LIT in_j_jsonl, ",\"jsonl_path\":"
TEXT_LIT in_j_jsonl_size, ",\"jsonl_size\":"
TEXT_LIT in_j_file, "{\"file\":"
TEXT_LIT in_j_bytes, ",\"bytes\":"
TEXT_LIT in_j_age, ",\"age_s\":"
TEXT_LIT in_j_null, "null"
TEXT_LIT in_j_schema, ",\"schema\":{\"tables\":["
TEXT_LIT in_j_version, "],\"schema_version\":\""
TEXT_LIT in_j_quote, "\""
TEXT_LIT in_j_samples, ",\"sample_issue_ids\":["
TEXT_LIT in_j_bracket, "]"
TEXT_LIT in_j_found, ",\"detected_prefix\":"
TEXT_LIT in_j_proj, ",\"projections\":{\"schema_version\":\"br.graph-projections.v1\",\"blocked_cache_state\":"
TEXT_LIT in_j_p_stale, ",\"blocked_cache_stale\":"
TEXT_LIT in_j_p_parity, ",\"parity_status\":"
TEXT_LIT in_j_p_rparity, ",\"ready_parity_status\":"
TEXT_LIT in_j_p_rebuild, ",\"rebuild_needed\":"
TEXT_LIT in_j_p_reasons, ",\"rebuild_reasons\":["
TEXT_LIT in_j_p_issues, ",\"issue_rows\":"
TEXT_LIT in_j_p_deps, ",\"dependency_rows\":"
TEXT_LIT in_j_p_cblk, ",\"cached_blocked_rows\":"
TEXT_LIT in_j_p_dblk, ",\"direct_blocked_rows\":"
TEXT_LIT in_j_p_cmiss, ",\"cached_missing_rows\":"
TEXT_LIT in_j_p_cextra, ",\"cached_extra_rows\":"
TEXT_LIT in_j_p_cmism, ",\"cached_mismatched_rows\":"
TEXT_LIT in_j_p_crdy, ",\"cached_ready_rows\":"
TEXT_LIT in_j_p_drdy, ",\"direct_ready_rows\":"
TEXT_LIT in_j_p_rmiss, ",\"cached_ready_missing_rows\":"
TEXT_LIT in_j_p_rextra, ",\"cached_ready_extra_rows\":"
TEXT_LIT in_j_p_child, ",\"child_counter_rows\":"
TEXT_LIT in_j_true, "true"
TEXT_LIT in_j_false, "false"
TEXT_LIT in_j_matches, "\"matches\""
TEXT_LIT in_j_mismatch, "\"mismatch\""
TEXT_LIT in_j_r_stale, "\"blocked_cache_marked_stale\""
TEXT_LIT in_j_r_bmism, "\"blocked_cache_content_mismatch\""
TEXT_LIT in_j_r_rmism, "\"ready_projection_content_mismatch\""

TEXT_LIT in_l_dir, "Beads Database Information\nBeads dir: "
TEXT_LIT in_l_db, "\nDatabase: "
TEXT_LIT in_l_db_size, "\nDatabase size: "
TEXT_LIT in_l_jsonl, "\nJSONL: "
TEXT_LIT in_l_jsonl_size, "\nJSONL size: "
TEXT_LIT in_l_engine, "\nMode: direct\nEngine: frankensqlite 0.4.10 (fsqlite); sidecars: "
TEXT_LIT in_l_none, "none"
TEXT_LIT in_l_no_lease, "; no lease file"
TEXT_LIT in_l_lease, "; lease present"
TEXT_LIT in_l_free, "; lease free"
TEXT_LIT in_l_held, "; lease held"
TEXT_LIT in_l_artifacts, "; recovery artifacts: "
TEXT_LIT in_l_more, "+"
TEXT_LIT in_l_daemon, "\nDaemon: not connected (no-daemon)\n  br runs in direct mode only\n"
TEXT_LIT in_l_count, "Issue count: "
TEXT_LIT in_l_prefix, "Issue prefix: "
TEXT_LIT in_l_schema, "\nSchema:\n  Version: "
TEXT_LIT in_l_tables, "\n  Tables: "
TEXT_LIT in_w_table, "table"
TEXT_LIT in_w_issues, "issues"
TEXT_LIT in_w_deps, "dependencies"
TEXT_LIT in_w_cache, "blocked_issues_cache"
TEXT_LIT in_w_sqlite, "sqlite"
TEXT_LIT in_w_prerequisites, "prerequisites"
TEXT_LIT in_w_unavailable, "unavailable"
TEXT_LIT in_j_unavailable, "\"unavailable\""
TEXT_LIT in_pp_unavail_nl, "unavailable\n"
TEXT_LIT in_pp_unavail_par, "unavailable parity\n"
TEXT_LIT in_w_r_nocache, "blocked_issues_cache_missing"
TEXT_LIT in_w_r_nochild, "child_counters_missing"
TEXT_LIT in_j_r_nocache, "\"blocked_issues_cache_missing\""
TEXT_LIT in_j_r_nochild, "\"child_counters_missing\""
in_cols_issues: .asciz "id,content_hash,title,description,design,acceptance_criteria,notes,status,priority,issue_type,assignee,owner,estimated_minutes,created_at,created_by,updated_at,closed_at,close_reason,closed_by_session,due_at,defer_until,external_ref,source_system,source_repo,deleted_at,deleted_by,delete_reason,original_type,compaction_level,compacted_at,compacted_at_commit,original_size,sender,ephemeral,pinned,is_template"
in_cols_deps: .asciz "issue_id,depends_on_id,type"
in_cols_cache: .asciz "issue_id,blocked_by"
TEXT_LIT in_l_found, "\n  Detected prefix: "
TEXT_LIT in_l_samples, "\n  Sample IDs: "
TEXT_LIT in_l_proj, "\nGraph projections:\n  Blocked cache: "
TEXT_LIT in_l_p_reb, "\n  Rebuild needed: "
TEXT_LIT in_l_p_cp, "\n  Cache parity: "
TEXT_LIT in_l_p_rp, "\n  Ready parity: "
TEXT_LIT in_l_p_cblk, "\n  Cached blocked rows: "
TEXT_LIT in_l_p_dblk, "\n  Direct blocked rows: "
TEXT_LIT in_l_p_cmiss, "\n  Missing cache rows: "
TEXT_LIT in_l_p_cextra, "\n  Extra cache rows: "
TEXT_LIT in_l_p_cmism, "\n  Mismatched cache rows: "
TEXT_LIT in_l_p_crdy, "\n  Cached ready rows: "
TEXT_LIT in_l_p_drdy, "\n  Direct ready rows: "
TEXT_LIT in_l_p_rmiss, "\n  Missing ready rows: "
TEXT_LIT in_l_p_rextra, "\n  Extra ready rows: "
TEXT_LIT in_l_p_child, "\n  Child counter rows: "
TEXT_LIT in_l_p_reasons, "\n  Rebuild reasons: "
TEXT_LIT in_w_yes, "yes"
TEXT_LIT in_w_no, "no"
TEXT_LIT in_w_matches, "matches"
TEXT_LIT in_w_mismatch, "mismatch"
TEXT_LIT in_w_r_stale, "blocked_cache_marked_stale"
TEXT_LIT in_w_r_bmism, "blocked_cache_content_mismatch"
TEXT_LIT in_w_r_rmism, "ready_projection_content_mismatch"
TEXT_LIT in_w_bc_key, "blocked_cache_state"
TEXT_LIT in_w_fresh, "fresh"
TEXT_LIT in_w_stale, "stale"

TEXT_LIT in_p_title, "Project Information"
TEXT_LIT in_p_dir, "Location    "
TEXT_LIT in_p_prefix, "Prefix      "
TEXT_LIT in_p_database, "Database\n"
TEXT_LIT in_p_path, "  Path      "
TEXT_LIT in_p_size, "  Size      "
TEXT_LIT in_p_issues, "  Issues    "
TEXT_LIT in_p_total, " total\n"
TEXT_LIT in_p_jsonl, "JSONL\n"
TEXT_LIT in_p_mode, "Mode        "
TEXT_LIT in_p_direct, "direct"
TEXT_LIT in_p_no_daemon, " (no daemon)"
TEXT_LIT in_p_schema, "Schema\n"
TEXT_LIT in_p_version, "  Version   "
TEXT_LIT in_p_nineteen, "19\n"
TEXT_LIT in_p_tables, "  Tables    "
TEXT_LIT in_p_found, "  Prefix    "
TEXT_LIT in_p_samples, "  Samples   "
TEXT_LIT in_pp_head, "Graph projections\n"
TEXT_LIT in_pp_blocked, "  Blocked  "
TEXT_LIT in_pp_rebuild, "  Rebuild  "
TEXT_LIT in_pp_parity, "  Parity   "
TEXT_LIT in_pp_ready, "  Ready    "
TEXT_LIT in_pp_cached, "  Cached   "
TEXT_LIT in_pp_direct, "  Direct   "
TEXT_LIT in_pp_children, "  Children "
TEXT_LIT in_pp_needed, "needed\n"
TEXT_LIT in_pp_not_needed, "not needed\n"
TEXT_LIT in_pp_matches_nl, "matches\n"
TEXT_LIT in_pp_mismatch_nl, "mismatch\n"
TEXT_LIT in_pp_matches_par, "matches parity\n"
TEXT_LIT in_pp_mismatch_par, "mismatch parity\n"
TEXT_LIT in_pp_blk_rows, " blocked rows\n"
TEXT_LIT in_pp_c_rows, " cached rows\n"
TEXT_LIT in_pp_r_rows, " ready rows\n"
TEXT_LIT in_pp_ch_rows, " counter rows\n"

TEXT_LIT in_status, "status"
TEXT_LIT in_tombstone, "tombstone"
TEXT_LIT in_id, "id"
TEXT_LIT in_db_name, "beads.db"
TEXT_LIT in_key_line, "issue_prefix"
TEXT_LIT in_key_dash, "issue-prefix"
TEXT_LIT in_key_short, "prefix"
in_key: .asciz "issue_prefix"
in_short: .asciz "prefix"
in_units: .ascii " KB MB GB"

TEXT

// in_may_not_look(IN*) -> NOT_MINE if beads.db's folder may not be entered, which br asks before everything else (not with --no-db), otherwise 0.
// The fault of the opener has the same words
in_may_not_look:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 8f
    ldp x9, x10, [x0, #(IN_SETUP + SU_DIR)]
    cbz x9, 8f
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x0, x9
    mov x1, x10
    ADDR x2, in_db_name
    mov x3, #in_db_name_len
    add x4, sp, #16
    bl SYM(path_join)
    mov x9, #0
    cbz x0, 1f
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #32
    bl SYM(sys_statat)
    mov x9, #0
    cmn x0, #E_ACCES
    b.ne 1f
    mov x9, #NOT_MINE
1:  mov x0, x9
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
8:  mov x0, #0
    ret

// int64_t cmd_info(void)
//   x19 IN  x20 1 for a message, then CTX_FLAGS  x21 CTX_FLAGS as they were
FN(cmd_info)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x0, #IN_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_INFO
    add x1, x19, #IN_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    add x0, x19, #IN_LINE
    mov w1, #OPT_WHATS_NEW
    bl SYM(line_flag)
    mov x20, x0
    add x0, x19, #IN_LINE
    mov w1, #OPT_THANKS
    bl SYM(line_flag)
    orr x20, x20, x0
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    add x0, x19, #IN_SETUP
    bl SYM(setup_open)
    cbz x0, 1f
    add x0, x19, #IN_SETUP
    bl SYM(file_look_refused)
    cmn x0, #1
    b.ne 9f
    cbz x20, 9f                     // --whats-new and --thanks don't need a tracker, and nobody hears why there is none
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, 9f
    ldr x11, [x19, #(IN_SETUP + SU_DB)]     // 0: no tracker, or a redirect that leads nowhere
    cbnz x11, 9f
    mov x0, x19
    bl in_may_not_look
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    str x21, [x9, #CTX_FLAGS]       // an error is never TOON
    b 2f
1:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 11f
    add x0, x19, #IN_SETUP
    bl SYM(file_db_passed)
    str x0, [x19, #IN_UNREAD]
    tbnz x0, #63, 9f
    cbnz x0, 12f
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbz w9, 11f
    add x0, x19, #IN_SETUP
    bl SYM(look_unread)
    str x0, [x19, #IN_UNREAD]
    tbnz x0, #63, 9f
    cbnz x0, 12f
11: add x0, x19, #IN_SETUP
    bl SYM(heal_mute)
    lsl x0, x0, #1
    str x0, [x19, #IN_UNREAD]
    add x0, x19, #IN_SETUP
    bl SYM(read_watch)
12: mov x0, x19
    bl in_files
    cbnz x0, 9f
    mov x0, x19
    bl in_open
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl in_engine
    cbnz x0, 9f
    cbz x20, 3f
2:  mov x0, x19
    bl in_message
    cbnz x0, 9f
    b 6f
3:  ADDR x9, SYM(g_rc_mended)       // br's recovery leaves files that this command counts and names, and this port's doesn't
    ldr x9, [x9]
    mov x0, #NOT_MINE
    cbnz x9, 9f
    mov x0, x19
    bl in_rows
    cbnz x0, 9f
    mov x0, x19
    bl in_prefix
    cbnz x0, 9f
    add x2, x19, #IN_DIR
    ldp x0, x1, [x2]
    bl SYM(text_lossy)
    add x2, x19, #IN_DB
    ldp x0, x1, [x2]
    bl SYM(text_lossy)
    add x2, x19, #IN_JSONL
    ldp x0, x1, [x2]
    bl SYM(text_lossy)
    add x2, x19, #(IN_ENGINE + ENG_DB_P)
    ldp x0, x1, [x2]
    bl SYM(text_lossy)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    tst x20, #F_JSON
    b.ne 4f
    tst x20, #F_QUIET
    b.ne 6f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbnz x0, 5f
    mov x0, x19
    bl in_plain
    b 6f
4:  mov x0, x19
    bl in_json
    b 6f
5:  mov x0, x19
    bl in_panel
    cbnz x0, 9f
6:  mov x0, x19                     // nothing can go wrong any more
    bl in_leave
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_info)


// in_message(IN) -> 0 or NOT_MINE: --whats-new, or --thanks
//   x19, x20 the text  x21, x22 how it begins in JSON
.p2align 2
in_message:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    add x0, x0, #IN_LINE
    mov w1, #OPT_WHATS_NEW
    bl SYM(line_flag)
    ADDR x19, in_news
    mov x20, #in_news_len
    ADDR x21, in_j_news
    mov x22, #in_j_news_len
    cbnz x0, 1f
    ADDR x19, in_thanks
    mov x20, #in_thanks_len
    ADDR x21, in_j_thanks
    mov x22, #in_j_thanks_len
1:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 3f
    tst x9, #F_QUIET
    b.ne 8f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    SAY in_new_line
    b 8f
2:  mov x0, #ST_MUTED
    mov x1, x19
    mov x2, x20
    bl SYM(txt_styled)
    bl SYM(txt_print)
    b 8f
3:  mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    SAY in_j_end
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_size_of(path) -> how large that file is, -1 if there is none
.p2align 2
in_size_of:
    stp x29, x30, [sp, #-(16 + STAT_STRUCT)]!
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    mov x9, #-1
    tbnz x0, #63, 1f
    ldr x9, [sp, #(16 + STAT_SIZE_OFF)]
1:  mov x0, x9
    ldp x29, x30, [sp], #(16 + STAT_STRUCT)
    ret

// in_files(IN): the paths, and how large the two files are. 0 or NOT_MINE
.p2align 2
in_files:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #IN_SETUP
    add x1, x19, #IN_SAYS
    bl SYM(where_places)
    cbnz x0, 9f
    ldr x0, [x19, #(IN_SETUP + SU_DB)]
    bl in_size_of
    str x0, [x19, #IN_DB_SIZE]
    ldr x0, [x19, #(IN_SETUP + SU_JSONL)]
    bl in_size_of
    str x0, [x19, #IN_JSONL_SIZE]
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]      // what isn't a file has a size, too, but no rows
    ldr x10, [x19, #IN_DB_SIZE]
    cmn x10, #1
    cset w10, ne
    cmp w9, #0
    cset w9, ne
    cmp w9, w10
    b.eq 7f
    cbnz w9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB                // br doesn't ask for its rows then
    b.eq 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_open(IN): the database, if there is one and `br` opens it for this. 0 or NOT_MINE
.p2align 2
in_open:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    mov x9, #-1
    str x9, [x19, #IN_COUNT]
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbz w9, 1f
    ldr x9, [x19, #IN_UNREAD]
    cbnz x9, 1f
    add x0, x19, #IN_SETUP
    add x1, x19, #IN_DATABASE
    bl SYM(heal_look_open)
    cbz x0, 9f
    ldr x0, [x19, #(IN_SETUP + SU_DB)]
    add x1, x19, #IN_DATABASE
    bl SYM(db_open)
    cbz x0, 10f
    ldr x0, [x19, #(IN_SETUP + SU_DB)]  // one of a newer schema: br has warned, and reads in it what it can
    add x1, x19, #IN_DATABASE
    bl SYM(heal_open_any_schema)
    cbnz x0, 9f
    ldr w9, [x19, #(IN_DATABASE + DB_USER_VERSION)]
    cmp w9, #19
    b.hi 2f
    ADDR x9, SYM(g_ctx)             // with --no-db br doesn't make it anew, and reads in it what it can
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 21f
    add x0, x19, #IN_SETUP
    add x1, sp, #32
    bl SYM(heal_engine_says)
    cbz x0, 2f
21: mov x0, #NOT_MINE
    b 9f
10: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 3f
    add x0, x19, #IN_DATABASE       // `br` warns of a merge that is half done, and then goes on
    bl SYM(db_unmerged)
    cbnz x0, 9f
    ldr w1, [x19, #(IN_DATABASE + DB_ROOT_IDX_ISSUES_ID)]
    cbz w1, 2f
    add x0, x19, #IN_DATABASE       // and leaves the count out without this one
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
2:
    add x0, x19, #IN_DATABASE
    add x1, x19, #IN_SETUP
    bl SYM(config_sure)
    b 9f
3:  add x0, x19, #IN_DATABASE       // with --no-db it asks no more than it needs: without the first of these it opens nothing, and the other one is what it counts by
    ldr w1, [x19, #(IN_DATABASE + DB_ROOT_SEQUENCE)]
    cbz w1, 4f
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
4:  add x0, x19, #IN_DATABASE
    ldr w1, [x19, #(IN_DATABASE + DB_ROOT_IDX_ISSUES_ID)]
    cbz w1, 1f
    mov w2, #1
    bl SYM(root_check)
    b 9f
1:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_rows(IN): what the database says. 0 or NOT_MINE
.p2align 2
in_rows:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbz w9, 8f
    ldr x9, [x19, #IN_UNREAD]
    cbnz x9, 8f
    str xzr, [x19, #IN_COUNT]
    mov x0, x19
    bl in_schema
    cbnz x0, 7f
    add x0, x19, #IN_DATABASE
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, in_issue_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 7f
    add x0, x19, #IN_DATABASE
    ldr w1, [x0, #DB_ROOT_CONFIG]
    cbz w1, 1f
    ADDR x2, in_config_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 7f
1:  add x0, x19, #IN_LINE
    mov w1, #OPT_PROJECTIONS
    bl SYM(line_flag)
    cbz x0, 8f
    mov x0, x19
    bl in_proj_load
    cbnz x0, 7f
    b 8f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_schema(IN): which tables the database has (--schema, --projections). 0 or NOT_MINE
//   x19 IN  x20 TN  x21 CTX_OUT_LEN of before
.p2align 2
in_schema:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    add x0, x19, #IN_LINE
    mov w1, #OPT_SCHEMA
    bl SYM(line_flag)
    cbnz x0, 1f
    add x0, x19, #IN_LINE
    mov w1, #OPT_PROJECTIONS
    bl SYM(line_flag)
    cbz x0, 9f
1:  add x0, x19, #IN_DATABASE
    mov w1, #1
    ADDR x2, in_schema_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldr x20, [x19, #IN_TABLES]
2:  cbz x20, 3f
    ldp x9, x10, [x20, #TN_NAME]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl SYM(text_clean)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ldr x20, [x20, #TN_NEXT]
    cbz x20, 3f
    SAY in_list
    b 2b
3:  mov x0, x21
    add x1, x19, #IN_TABLES_TEXT
    bl SYM(out_taken)
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// in_schema_row(row of sqlite_master, IN): keeps the name of a table in its place, and how three of them were made. 0 or NOT_MINE
//   x19 IN  x20 row, then TN
.p2align 2
in_schema_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR name  [sp, #48] = STR  [sp, #64] = where the next one's address stands
    mov x20, x0
    mov x19, x1
    mov x1, #0                      // type
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 8f
    ldp x0, x1, [sp, #48]
    cbz x0, 7f
    mov x9, #in_w_table_len
    cmp x1, x9
    b.ne 7f
    ADDR x2, in_w_table
    bl in_same
    cbz x0, 7f
    mov x0, x20
    mov x1, #1                      // name
    add x2, sp, #32
    bl SYM(row_text)
    tbnz x0, #63, 8f
    ldp x0, x1, [sp, #32]
    cbz x0, 8f
    mov x3, #in_w_sqlite_len        // NOT LIKE 'sqlite_%': the low line is any character, and the case doesn't matter
    cmp x1, x3
    b.ls 1f
    ADDR x2, in_w_sqlite
    bl in_begins
    cbnz x0, 7f
1:  mov x0, x20
    mov x1, #4                      // sql
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, #TN_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20, #TN_NAME]
    ldp x0, x1, [sp, #32]
    mov x9, #in_w_issues_len
    cmp x1, x9
    b.ne 2f
    ADDR x2, in_w_issues
    bl in_same
    cbz x0, 2f
    add x9, x19, #IN_SQL_ISSUES
    b 4f
2:  ldp x0, x1, [sp, #32]
    mov x9, #in_w_deps_len
    cmp x1, x9
    b.ne 3f
    ADDR x2, in_w_deps
    bl in_same
    cbz x0, 3f
    add x9, x19, #IN_SQL_DEPS
    b 4f
3:  ldp x0, x1, [sp, #32]
    mov x9, #in_w_cache_len
    cmp x1, x9
    b.ne 5f
    ADDR x2, in_w_cache
    bl in_same
    cbz x0, 5f
    add x9, x19, #IN_SQL_CACHE
4:  ldp x10, x11, [sp, #48]
    stp x10, x11, [x9]
5:  add x9, x19, #IN_TABLES
6:  str x9, [sp, #64]
    ldr x1, [x9]
    cbz x1, 61f
    mov x0, x20
    bl SYM(k_compare)
    tbnz x0, #63, 61f
    ldr x9, [sp, #64]
    ldr x9, [x9]
    add x9, x9, #TN_NEXT
    b 6b
61: ldr x9, [sp, #64]
    ldr x10, [x9]
    str x10, [x20, #TN_NEXT]
    str x20, [x9]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// in_same(p, n, q) -> 1 if they are the same bytes. Leaf
.p2align 2
in_same:
1:  cbz x1, 2f
    sub x1, x1, #1
    ldrb w9, [x0, x1]
    ldrb w10, [x2, x1]
    cmp w9, w10
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// in_begins(p, n, small letters q, m) -> 1 if p begins with q in any case; n is no less than m. Leaf
.p2align 2
in_begins:
1:  cbz x3, 2f
    sub x3, x3, #1
    ldrb w9, [x0, x3]
    ldrb w10, [x2, x3]
    orr w9, w9, #32
    cmp w9, w10
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// in_columns(STR *sql, names with commas, a name or 0, its length) -> -1 if the table's first columns aren't these, else 1 if it has the other one too, or 0
//   x19 STR *columns  x20 how many  x21 names  x22 which  x23 name  x24 its length
.p2align 2
in_columns:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = three numbers
    mov x21, x1
    mov x23, x2
    mov x24, x3
    ldp x0, x1, [x0]
    cbz x0, 8f
    add x2, sp, #64
    bl SYM(ddl_columns)
    cbnz x0, 8f
    ldp x19, x20, [sp, #64]
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    mov x9, #24
    mul x9, x22, x9
    add x9, x19, x9
    ldp x0, x1, [x9]
    ldr x10, [x9, #16]
    cmp x10, x22
    b.ne 8f
    mov x11, #0                     // how long the name is that it has to have
2:  ldrb w12, [x21, x11]
    cbz w12, 3f
    cmp w12, #','
    b.eq 3f
    add x11, x11, #1
    b 2b
3:  cmp x11, x1
    b.ne 8f
    mov x2, x21
    add x21, x21, x11
    bl in_same
    cbz x0, 8f
    add x22, x22, #1
    ldrb w12, [x21]
    cbz w12, 4f
    add x21, x21, #1
    b 1b
4:  cbz x23, 7f
5:  cmp x22, x20
    b.hs 7f
    mov x9, #24
    mul x9, x22, x9
    add x9, x19, x9
    ldp x0, x1, [x9]
    add x22, x22, #1
    cmp x1, x24
    b.ne 5b
    mov x2, x23
    bl in_same
    cbz x0, 5b
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// in_issue_row(row, IN): counts, and keeps the first ids
//   x19 IN  x20 where the id goes
.p2align 2
in_issue_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = DB_VAL
    mov x19, x1
    ldr x9, [x19, #IN_COUNT]
    add x9, x9, #1
    str x9, [x19, #IN_COUNT]
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f                         // no database of `br` has one
    ldr x20, [x19, #IN_NIDS]
    cmp x20, #SAMPLES
    b.lo 1f
    add x0, sp, #(32 + DV_PTR)
    add x1, x19, #(IN_IDS + 16 * (SAMPLES - 1))
    bl SYM(k_compare)
    tbz x0, #63, 7f
    sub x20, x20, #1
    b 2f
1:  add x9, x20, #1
    str x9, [x19, #IN_NIDS]
2:  cbz x20, 3f                     // up to where it belongs
    add x9, x19, #(IN_IDS - 16)
    add x1, x9, x20, lsl #4
    add x0, sp, #(32 + DV_PTR)
    bl SYM(k_compare)
    tbz x0, #63, 3f
    add x9, x19, #IN_IDS
    add x9, x9, x20, lsl #4
    ldp x10, x11, [x9, #-16]
    stp x10, x11, [x9]
    sub x20, x20, #1
    b 2b
3:  add x9, x19, #IN_IDS
    add x9, x9, x20, lsl #4
    ldp x10, x11, [sp, #(32 + DV_PTR)]
    stp x10, x11, [x9]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// in_config_row(row, IN): keeps it, if both are texts
//   x19 IN  x20 row
.p2align 2
in_config_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32], [sp, #56] = DB_VAL
    mov x20, x0
    mov x19, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    mov x0, x20
    mov x1, #1
    add x2, sp, #56
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldr x9, [sp, #56]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    mov x0, #CF_SIZE
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    stp x9, x10, [x0, #CF_KEY]
    ldp x9, x10, [sp, #(56 + DV_PTR)]
    stp x9, x10, [x0, #CF_VALUE]
    ldr x9, [x19, #IN_CONFIG_LAST]
    str x0, [x19, #IN_CONFIG_LAST]
    cbz x9, 1f
    str x0, [x9, #CF_NEXT]
    b 7f
1:  str x0, [x19, #IN_CONFIG]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// in_count_row(row, u64 *count) -> 0
.p2align 2
in_count_row:
    ldr x9, [x1]
    add x9, x9, #1
    str x9, [x1]
    mov x0, #0
    ret

// in_meta_bc_row(row, IN): records the latest rowid value of metadata key "blocked_cache_state"
.p2align 2
in_meta_bc_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32], [sp, #56] = DB_VAL
    mov x20, x0
    mov x19, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldr x10, [sp, #(32 + DV_LEN)]
    mov x11, #in_w_bc_key_len
    cmp x10, x11
    b.ne 7f
    ldr x0, [sp, #(32 + DV_PTR)]
    ADDR x1, in_w_bc_key
    mov x2, #in_w_bc_key_len
    bl SYM(k_equal)
    cbz x0, 7f
    mov x0, x20
    mov x1, #1
    add x2, sp, #56
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #56]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [sp, #(56 + DV_PTR)]
    cbz x10, 1f
    str x9, [x19, #IN_BC_STATE]
    str x10, [x19, #(IN_BC_STATE + 8)]
    b 7f
1:  str xzr, [x19, #IN_BC_STATE]
    str xzr, [x19, #(IN_BC_STATE + 8)]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// in_proj_load(IN) -> 0 or NOT_MINE: gathers graph projection health (--projections)
.p2align 2
in_proj_load:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #0                     // IN_HAVE
    add x0, x19, #IN_SQL_ISSUES     // the numbers are counted by where the columns stand
    ADDR x1, in_cols_issues
    ADDR x2, in_w_prerequisites
    mov x3, #in_w_prerequisites_len
    bl in_columns
    tbnz x0, #63, 8f
    cbz x0, 1f                      // without this one br's question for the ready ones fails
    mov x20, #((1 << PH_READY) | (1 << PH_READY_DIRECT) | (1 << PH_READY_COMPARED))
1:  add x0, x19, #IN_SQL_DEPS
    ADDR x1, in_cols_deps
    mov x2, #0
    mov x3, #0
    bl in_columns
    tbnz x0, #63, 8f
    ldr w1, [x19, #(IN_DATABASE + DB_ROOT_METADATA)]
    cbz w1, 2f
    add x0, x19, #IN_DATABASE
    ADDR x2, in_meta_bc_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
2:  ldr x9, [x19, #(IN_BC_STATE + 8)]
    cbnz x9, 3f
    ADDR x9, in_w_fresh
    mov x10, #in_w_fresh_len
    str x9, [x19, #IN_BC_STATE]
    str x10, [x19, #(IN_BC_STATE + 8)]
3:  ldr w1, [x19, #(IN_DATABASE + DB_ROOT_DEPS)]
    cbz w1, 8f
    add x0, x19, #IN_DATABASE
    ADDR x2, in_count_row
    add x3, x19, #IN_PROJ_DEPS
    bl SYM(tree_walk)
    cbnz x0, 8f
    mov x9, #((1 << PH_DEPS) | (1 << PH_DIRECT))
    orr x20, x20, x9
    ldr w1, [x19, #(IN_DATABASE + DB_ROOT_BLOCKED)]
    cbz w1, 4f
    add x0, x19, #IN_DATABASE
    ADDR x2, in_count_row
    add x3, x19, #IN_PROJ_CBLK
    bl SYM(tree_walk)
    cbnz x0, 8f
    add x0, x19, #IN_SQL_CACHE
    ADDR x1, in_cols_cache
    mov x2, #0
    mov x3, #0
    bl in_columns
    tbnz x0, #63, 8f
    mov x9, #((1 << PH_CACHED) | (1 << PH_COMPARED))
    orr x20, x20, x9
    b 5f
4:  mov x9, #((1 << PH_READY) | (1 << PH_READY_COMPARED))
    bic x20, x20, x9
5:  ldr w1, [x19, #(IN_DATABASE + DB_ROOT_CHILD_COUNTERS)]
    cbz w1, 6f
    add x0, x19, #IN_DATABASE
    ADDR x2, in_count_row
    add x3, x19, #IN_PROJ_CHILD
    bl SYM(tree_walk)
    cbnz x0, 8f
    mov x9, #(1 << PH_CHILDREN)
    orr x20, x20, x9
6:  str x20, [x19, #IN_HAVE]
    ldr x0, [x19, #(IN_SETUP + SU_DB)]
    add x1, x19, #IN_PROJ_OUT
    bl SYM(projection_counts)
    cbnz x0, 8f
    mov x9, #0                      // IN_PROJ_FLAGS
    ldr x0, [x19, #IN_BC_STATE]
    ldr x10, [x19, #(IN_BC_STATE + 8)]
    mov x11, #in_w_stale_len
    cmp x10, x11
    b.ne 61f
    ADDR x1, in_w_stale
    mov x2, #in_w_stale_len
    bl SYM(k_equal)
    mov x9, x0
61: add x10, x19, #IN_PROJ_OUT
    tbz x20, #PH_COMPARED, 62f
    ldr x11, [x10, #8]
    ldr x12, [x10, #16]
    ldr x13, [x10, #24]
    orr x11, x11, x12
    orr x11, x11, x13
    cbz x11, 62f
    orr x9, x9, #2
62: tbz x20, #PH_READY_COMPARED, 63f
    ldr x11, [x10, #48]
    ldr x12, [x10, #56]
    orr x11, x11, x12
    cbz x11, 63f
    orr x9, x9, #4
63: tbnz x20, #PH_CACHED, 64f
    orr x9, x9, #8
64: tbnz x20, #PH_CHILDREN, 65f
    orr x9, x9, #16
65: str x9, [x19, #IN_PROJ_FLAGS]
    mov x9, #1
    str x9, [x19, #IN_HAS_PROJ]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_config_get(IN, key, n) -> 1 if `config` has more than blanks under this name, and that, trimmed, in IN_FOUND
//   x19 IN  x20 CF  x21 key  x22 n
.p2align 2
in_config_get:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x21, x1
    mov x22, x2
    ldr x20, [x19, #IN_CONFIG]
1:  cbz x20, 8f
    ldp x0, x9, [x20, #CF_KEY]
    cmp x9, x22
    b.ne 2f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 3f
2:  ldr x20, [x20, #CF_NEXT]
    b 1b
3:  ldp x9, x10, [x20, #CF_VALUE]
    stp x9, x10, [x19, #IN_FOUND]
    add x0, x19, #IN_FOUND
    bl SYM(text_trim)
    ldr x9, [x19, #(IN_FOUND + 8)]
    cbz x9, 8f
    mov x0, #1
    b 9f
8:  stp xzr, xzr, [x19, #IN_FOUND]
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_prefix(IN): the database's own prefix, and the one that counts: that of the settings, or that one, or that of the file. 0 or NOT_MINE
.p2align 2
in_prefix:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, in_key_line
    mov x2, #in_key_line_len
    bl in_config_get
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, in_key_dash
    mov x2, #in_key_dash_len
    bl in_config_get
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, in_key_short
    mov x2, #in_key_short_len
    bl in_config_get
    cbnz x0, 1f
    ldr x9, [x19, #IN_NIDS]
    cbz x9, 1f
    ldp x0, x1, [x19, #IN_IDS]
    bl SYM(id_prefix)
    cbz x0, 1f
    ldr x9, [x19, #IN_IDS]
    stp x9, x0, [x19, #IN_FOUND]
1:  ADDR x0, in_key
    add x1, x19, #IN_PREFIX
    bl SYM(where_setting)
    cbnz x0, 8f
    ADDR x0, in_short
    add x1, x19, #IN_PREFIX
    bl SYM(where_setting)
    cbnz x0, 8f
    ldp x9, x10, [x19, #IN_FOUND]
    stp x9, x10, [x19, #IN_PREFIX]
    cbnz x10, 8f
    ldr w9, [x19, #(IN_SETUP + SU_HAS_JSONL)]
    cbz w9, 8f
    mov x0, x19
    bl in_file_prefix
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_file_prefix(IN): what stands before the last - of the first id in the file, if there is something on both sides (config/mod.rs,
// first_prefix_from_jsonl). Lines that are no JSON and tombstones don't count; at one that is no UTF-8 `br` gives up. 0 or NOT_MINE
//   x19 IN  x20 where  x21 the end
.p2align 2
in_file_prefix:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR, [sp, #64] = JSONV, [sp, #96] = JSONV_ERR
    mov x19, x0
    ldr x0, [x19, #(IN_SETUP + SU_JSONL)]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 7f
    ldp x20, x21, [sp, #48]
    add x21, x20, x21
1:  cmp x20, x21
    b.hs 8f
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    stp x20, x0, [sp, #48]
    add x20, x20, x0
    add x20, x20, #1
    ldp x0, x1, [sp, #48]
    bl SYM(k_utf8)
    cbz x0, 8f
    add x0, sp, #48
    bl SYM(text_trim)
    ldp x0, x1, [sp, #48]
    cbz x1, 1b
    add x2, sp, #64
    add x3, sp, #96
    bl SYM(jsonv_parse)
    cbnz x0, 1b
    ldr x9, [sp, #64]
    cmp x9, #7                      // JV_OBJECT
    b.ne 1b
    add x0, sp, #64
    ADDR x1, in_status
    mov x2, #in_status_len
    bl SYM(jsonv_get)
    cbz x0, 2f
    ldr x9, [x0]
    cmp x9, #5                      // JV_STR
    b.ne 2f
    ldp x9, x2, [x0, #8]
    mov x10, #in_tombstone_len
    cmp x2, x10
    b.ne 2f
    mov x0, x9
    ADDR x1, in_tombstone
    bl SYM(k_equal)
    cbnz x0, 1b
2:  add x0, sp, #64
    ADDR x1, in_id
    mov x2, #in_id_len
    bl SYM(jsonv_get)
    cbz x0, 1b
    ldr x9, [x0]
    cmp x9, #5
    b.ne 1b
    ldp x9, x10, [x0, #8]
    mov x11, x10
3:  cbz x11, 1b                     // the last -
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    cmp w12, #'-'
    b.ne 3b
    cbz x11, 1b
    add x12, x11, #1
    cmp x12, x10
    b.eq 1b
    stp x9, x11, [x19, #IN_PREFIX]
    b 8f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// in_engine(IN, 1 for a message): the engine's files. Without --no-db `br` has made its lease by then, so that one counts as there. 0 or NOT_MINE
//   x19 IN  x20 1 for a message
.p2align 2
in_engine:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR, the database as the engine is told of it. [sp, #48]: STR, its folder
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #IN_DB]
    stp x9, x10, [sp, #32]
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbz w9, 2f
    ldr x0, [x19, #(IN_SETUP + SU_DB)]          // `br` names the files by the path without the last link, if it is one
    bl in_is_link
    cbnz x0, 8f
    ldr x9, [x19, #IN_UNREAD]
    cmp x9, #1
    b.eq 2f                         // br has made no lease then
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 1f
    cbnz x20, 2f                    // then nobody opens it
1:  add x0, x19, #IN_DB
    bl SYM(engine_is_own)
    tbnz x0, #63, 8f
    eor x0, x0, #1
    str x0, [x19, #IN_RENEW]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 2f
    add x0, x19, #IN_DB
    add x1, x19, #IN_LEASE
    bl SYM(lease_path)
    cbnz x0, 8f
    add x0, x19, #IN_SETUP          // where nobody may have the lease, its file may be missing: else br has made it by now
    add x1, sp, #48
    bl SYM(file_lease_refused)
    cmp x0, #1
    b.ne 2f
    ldr x0, [x19, #IN_LEASE]
    sub sp, sp, #STAT_STRUCT
    mov x1, sp
    bl SYM(sys_stat)
    add sp, sp, #STAT_STRUCT
    cbz x0, 2f
    stp xzr, xzr, [x19, #IN_LEASE]
2:  ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbnz w9, 6f
    ldr x0, [x19, #(IN_SETUP + SU_DB)]          // with --no-db a link may stand there. The engine's files are named after the link, not after what it leads to
    cbz x0, 6f
    bl in_is_link
    cbz x0, 6f
    ldp x9, x10, [x19, #(IN_SETUP + SU_DB)]
    mov x11, x10
3:  cbz x11, 8f
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    CMP_SEP w12
    b.ne 3b
    cbz x11, 8f
    add x12, x11, #1
    add x13, x9, x12
    sub x10, x10, x12
    stp x13, x10, [sp, #32]                     // its name
    stp x9, x11, [sp, #48]
    add x0, x11, #1
    bl SYM(arena_alloc)
    ldp x9, x11, [sp, #48]
    mov x10, #0
4:  ldrb w12, [x9, x10]
    strb w12, [x0, x10]
    add x10, x10, #1
    cmp x10, x11
    b.lo 4b
    strb wzr, [x0, x10]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [sp, #32]
    add x4, sp, #32
    bl SYM(path_join)
6:  add x0, x19, #IN_DIR
    add x1, sp, #32
    add x2, x19, #IN_LEASE
    add x3, x19, #IN_ENGINE
    ldr x4, [x19, #IN_RENEW]
    eor x4, x4, #1
    bl SYM(engine_look)
    ldr w9, [x19, #(IN_SETUP + SU_HAS_DB)]
    cbz w9, 7f
    // A log without its index: `br` makes the index again before it looks
    ldr x9, [x19, #(IN_ENGINE + ENG_SIDECARS)]
    ldr x10, [x19, #(IN_ENGINE + ENG_SIDECARS + 8)]
    cbz x10, 7f
    ldp x11, x12, [x9, #EF_FILE_P]
    add x11, x11, x12
    ldrb w11, [x11, #-1]
    ldr x13, [x19, #(IN_DB + 8)]
    add x13, x13, #4
    cmp x12, x13
    b.ne 7f
    cmp w11, #'l'                   // -wal
    b.ne 7f
    ldr x11, [x9, #EF_BYTES]
    cbz x11, 7f
    cmp x10, #1
    b.eq 8f
    ldp x11, x12, [x9, #(EF_SIZE + EF_FILE_P)]
    cmp x12, x13
    b.ne 8f
    add x11, x11, x12
    ldrb w11, [x11, #-1]
    cmp w11, #'m'                   // -shm
    b.ne 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// in_is_link(path) -> 1 if it is one
.p2align 2
in_is_link:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    mov x2, #8
    bl SYM(sys_readlink)
    cmp x0, #0
    cset x0, ge
    ldp x29, x30, [sp], #32
    ret

// in_leave(IN) -> 0 or NOT_MINE: the answer names the lease, and says how old the engine's record is, so they have to be there, as behind `br`
.p2align 2
in_leave:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #IN_RENEW]
    cbz x9, 2f
    add x0, x19, #IN_DB
    bl SYM(engine_own)
    cbnz x0, 9f
2:  ldr x0, [x19, #IN_LEASE]
    cbz x0, 1f
    NUMBER w1, (O_RDWR | O_CREAT)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 1f
    bl SYM(sys_close)
1:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_amount(IN, at) -> x0, x1: how many bytes that number there says, as text. "17 B", "1.5 KB": one place, and from the middle to the even one, as {:.1}
//   x9 the number  x10 how far to shift  x12 where the text goes
.p2align 2
in_amount:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, x1]
    str x9, [sp, #16]
    mov x0, #48
    bl SYM(arena_alloc)
    add x12, x0, #48                // from its end
    ldr x9, [sp, #16]
    mov x14, #10
    mov x10, #0
    ADDR x11, in_units
    lsr x13, x9, #10
    cbz x13, 4f
    mov x10, #10
    lsr x13, x9, #20
    cbz x13, 1f
    mov x10, #20
    add x11, x11, #3
    lsr x13, x9, #30
    cbz x13, 1f
    mov x10, #30
    add x11, x11, #3
1:  ldrb w13, [x11, #2]
    strb w13, [x12, #-1]!
    ldrb w13, [x11, #1]
    strb w13, [x12, #-1]!
    ldrb w13, [x11]
    strb w13, [x12, #-1]!
    mul x9, x9, x14                 // tenths
    mov x13, #1
    lsl x13, x13, x10
    sub x15, x13, #1
    and x15, x9, x15                // what is left
    lsr x9, x9, x10
    lsl x15, x15, #1
    cmp x15, x13
    b.lo 3f
    b.hi 2f
    tbz x9, #0, 3f
2:  add x9, x9, #1
3:  udiv x13, x9, x14
    msub x15, x13, x14, x9
    add w15, w15, #'0'
    strb w15, [x12, #-1]!
    mov w15, #'.'
    strb w15, [x12, #-1]!
    mov x9, x13
    b 5f
4:  mov w13, #'B'
    strb w13, [x12, #-1]!
    mov w13, #' '
    strb w13, [x12, #-1]!
5:  udiv x13, x9, x14
    msub x15, x13, x14, x9
    add w15, w15, #'0'
    strb w15, [x12, #-1]!
    mov x9, x13
    cbnz x9, 5b
    add x1, x0, #48
    sub x1, x1, x12
    mov x0, x12
    ldp x29, x30, [sp], #32
    ret

// ---- JSON

// in_age(age): a number, or null
.p2align 2
in_age:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    SAY in_j_age
    tbnz x19, #63, 1f
    mov x0, x19
    bl SYM(out_u64)
    b 2f
1:  SAY in_j_null
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_path(p, n): a path as a JSON text, with what is no UTF-8 as Path::display shows it
.p2align 2
in_path:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x2, sp, #16
    bl SYM(text_lossy)
    ldp x0, x1, [sp, #16]
    bl SYM(out_quoted)
    ldp x29, x30, [sp], #32
    ret

// in_file_list(EF *, count)
.p2align 2
in_file_list:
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
    SAY in_comma
2:  SAY in_j_file
    ldp x0, x1, [x19, #EF_FILE_P]
    bl in_path
    SAY in_j_bytes
    ldr x0, [x19, #EF_BYTES]
    bl SYM(out_u64)
    ldr x0, [x19, #EF_AGE_S]
    bl in_age
    SAY in_j_close
    add x19, x19, #EF_SIZE
    add x21, x21, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_config_json(IN): the rows of `config`, if there are any. `br` has them in a HashMap, so in no order
//   x20 CF
.p2align 2
in_config_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    ldr x20, [x0, #IN_CONFIG]
    cbz x20, 9f
    SAY in_j_config
1:  ldp x0, x1, [x20, #CF_KEY]
    bl SYM(out_quoted)
    SAY in_j_colon
    ldp x0, x1, [x20, #CF_VALUE]
    bl SYM(out_quoted)
    ldr x20, [x20, #CF_NEXT]
    cbz x20, 2f
    SAY in_comma
    b 1b
2:  SAY in_j_close
9:  ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_json(IN)
//   x19 IN  x20 counts ids
.p2align 2
in_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY in_j_db
    QUOTE IN_DB
    SAY in_j_dir
    QUOTE IN_DIR
    SAY in_j_engine
    QUOTE (IN_ENGINE + ENG_DB_P)
    SAY in_j_sidecars
    ldp x0, x1, [x19, #(IN_ENGINE + ENG_SIDECARS)]
    bl in_file_list
    ldr x9, [x19, #(IN_ENGINE + ENG_HAS_LEASE)]
    cbnz x9, 1f
    SAY in_j_no_lease
    b 4f
1:  SAY in_j_lease
    ldp x0, x1, [x19, #(IN_ENGINE + ENG_LEASE + OL_FILE_P)]
    bl in_path
    ldr x0, [x19, #(IN_ENGINE + ENG_LEASE + OL_AGE_S)]
    bl in_age
    ldr x9, [x19, #(IN_ENGINE + ENG_LEASE + OL_HELD)]
    cmp x9, #1
    b.hi 2f
    b.eq 3f
    SAY in_j_held_null
    b 4f
2:  SAY in_j_held_yes
    b 4f
3:  SAY in_j_held_no
4:  SAY in_j_artifacts
    ldp x0, x1, [x19, #(IN_ENGINE + ENG_RECOVERY)]
    bl in_file_list
    ldr x9, [x19, #(IN_ENGINE + ENG_TRUNCATED)]
    cbnz x9, 5f
    SAY in_j_whole
    b 6f
5:  SAY in_j_cut
6:  SAY in_j_mode
    ldr x9, [x19, #IN_COUNT]
    tbnz x9, #63, 7f
    SAY in_j_count
    ldr x0, [x19, #IN_COUNT]
    bl SYM(out_u64)
    mov x0, x19
    bl in_config_json
    add x0, x19, #IN_LINE
    mov w1, #OPT_SCHEMA
    bl SYM(line_flag)
    cbz x0, 65f
    SAY in_j_schema
    ldr x20, [x19, #IN_TABLES]
60: cbz x20, 601f
    ldp x0, x1, [x20, #TN_NAME]
    bl SYM(out_quoted)
    ldr x20, [x20, #TN_NEXT]
    cbz x20, 601f
    SAY in_comma
    b 60b
601: SAY in_j_version
    ldr w0, [x19, #(IN_DATABASE + DB_USER_VERSION)]
    bl SYM(out_u64)
    SAY in_j_quote
    mov x0, x19
    bl in_config_json
    ldr x9, [x19, #IN_NIDS]
    cbz x9, 62f
    SAY in_j_samples
    mov x20, #0
61: add x9, x19, #IN_IDS
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x20, x20, #1
    ldr x9, [x19, #IN_NIDS]
    cmp x20, x9
    b.hs 611f
    SAY in_comma
    b 61b
611:
    SAY in_j_bracket
62: ldr x9, [x19, #(IN_FOUND + 8)]
    cbz x9, 63f
    SAY in_j_found
    QUOTE IN_FOUND
63: SAY in_j_close
65: ldr x9, [x19, #IN_HAS_PROJ]
    cbz x9, 7f
    mov x0, x19
    bl in_proj_json
7:  ldr x9, [x19, #IN_DB_SIZE]
    tbnz x9, #63, 71f
    SAY in_j_db_size
    ldr x0, [x19, #IN_DB_SIZE]
    bl SYM(out_u64)
71: SAY in_j_jsonl
    QUOTE IN_JSONL
    ldr x9, [x19, #IN_JSONL_SIZE]
    tbnz x9, #63, 72f
    SAY in_j_jsonl_size
    ldr x0, [x19, #IN_JSONL_SIZE]
    bl SYM(out_u64)
72: SAY in_j_end
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// in_proj_json(IN): emits ,"projections":{...}
.p2align 2
in_proj_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #IN_PROJ_FLAGS]
    SAY in_j_proj
    ldr x0, [x19, #IN_BC_STATE]
    ldr x1, [x19, #(IN_BC_STATE + 8)]
    bl SYM(out_quoted)
    SAY in_j_p_stale
    tbz x20, #0, 1f
    SAY in_j_true
    b 2f
1:  SAY in_j_false
2:  SAY in_j_p_parity
    tst x20, #6
    b.ne 3f
    ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_COMPARED, 31f
    tbz x9, #PH_READY_COMPARED, 31f
    SAY in_j_matches
    b 4f
31: SAY in_j_unavailable
    b 4f
3:  SAY in_j_mismatch
4:  SAY in_j_p_rparity
    tbz x20, #2, 5f
    SAY in_j_mismatch
    b 6f
5:  ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_READY_COMPARED, 51f
    SAY in_j_matches
    b 6f
51: SAY in_j_unavailable
6:
    SAY in_j_p_rebuild
    cbnz x20, 7f
    SAY in_j_false
    b 12f
7:  SAY in_j_true
    SAY in_j_p_reasons
    mov x21, #0
20: tbz x20, #0, 22f
    cbz x21, 21f
    SAY in_comma
21: SAY in_j_r_stale
    mov x21, #1
22: tbz x20, #1, 24f
    cbz x21, 23f
    SAY in_comma
23: SAY in_j_r_bmism
    mov x21, #1
24: tbz x20, #2, 26f
    cbz x21, 25f
    SAY in_comma
25: SAY in_j_r_rmism
    mov x21, #1
26: tbz x20, #3, 28f
    cbz x21, 27f
    SAY in_comma
27: SAY in_j_r_nocache
    mov x21, #1
28: tbz x20, #4, 30f
    cbz x21, 29f
    SAY in_comma
29: SAY in_j_r_nochild
    mov x21, #1
30:
    SAY in_j_bracket
12: SAY in_j_p_issues
    ldr x0, [x19, #IN_COUNT]
    bl SYM(out_u64)
    NUMBER_IF PH_DEPS, in_j_p_deps, IN_PROJ_DEPS
    NUMBER_IF PH_CACHED, in_j_p_cblk, IN_PROJ_CBLK
    NUMBER_IF PH_DIRECT, in_j_p_dblk, (IN_PROJ_OUT + 0)
    NUMBER_IF PH_COMPARED, in_j_p_cmiss, (IN_PROJ_OUT + 8)
    NUMBER_IF PH_COMPARED, in_j_p_cextra, (IN_PROJ_OUT + 16)
    NUMBER_IF PH_COMPARED, in_j_p_cmism, (IN_PROJ_OUT + 24)
    NUMBER_IF PH_READY, in_j_p_crdy, (IN_PROJ_OUT + 32)
    NUMBER_IF PH_READY_DIRECT, in_j_p_drdy, (IN_PROJ_OUT + 40)
    NUMBER_IF PH_READY_COMPARED, in_j_p_rmiss, (IN_PROJ_OUT + 48)
    NUMBER_IF PH_READY_COMPARED, in_j_p_rextra, (IN_PROJ_OUT + 56)
    NUMBER_IF PH_CHILDREN, in_j_p_child, IN_PROJ_CHILD
    SAY in_j_close
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- Text

// in_ids_text(IN, STR *out): the first ids, clean, with commas between them
//   x19 IN  x20 out  x21 which  x22 what the texts need, then where the next one goes
.p2align 2
in_ids_text:
    stp x29, x30, [sp, #-(48 + 16 * SAMPLES)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR[SAMPLES]
    mov x19, x0
    mov x20, x1
    mov x21, #0
    mov x22, #16
1:  ldr x9, [x19, #IN_NIDS]
    cmp x21, x9
    b.hs 2f
    add x9, x19, #IN_IDS
    add x9, x9, x21, lsl #4
    ldp x10, x11, [x9]
    add x0, sp, #48
    add x0, x0, x21, lsl #4
    stp x10, x11, [x0]
    bl SYM(text_clean)
    add x9, sp, #48
    add x9, x9, x21, lsl #4
    ldr x9, [x9, #8]
    add x22, x22, x9
    add x22, x22, #2
    add x21, x21, #1
    b 1b
2:  mov x0, x22
    bl SYM(arena_alloc)
    str x0, [x20]
    mov x22, x0
    mov x9, #0
3:  ldr x10, [x19, #IN_NIDS]
    cmp x9, x10
    b.hs 6f
    cbz x9, 4f
    mov w11, #','
    strb w11, [x22], #1
    mov w11, #' '
    strb w11, [x22], #1
4:  add x10, sp, #48
    add x10, x10, x9, lsl #4
    ldp x11, x12, [x10]
5:  cbz x12, 51f
    ldrb w13, [x11], #1
    strb w13, [x22], #1
    sub x12, x12, #1
    b 5b
51: add x9, x9, #1
    b 3b
6:  ldr x9, [x20]
    sub x9, x22, x9
    str x9, [x20, #8]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + 16 * SAMPLES)
    ret

// in_plain(IN)
//   x19 IN  x20 EF  x21 how many are left
.p2align 2
in_plain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    SAY in_l_dir
    CLEAN IN_DIR
    SAY in_l_db
    CLEAN IN_DB
    ldr x9, [x19, #IN_DB_SIZE]
    tbnz x9, #63, 1f
    SAY in_l_db_size
    mov x0, x19
    mov x1, #IN_DB_SIZE
    bl in_amount
    bl SYM(out_bytes)
1:  SAY in_l_jsonl
    CLEAN IN_JSONL
    ldr x9, [x19, #IN_JSONL_SIZE]
    tbnz x9, #63, 2f
    SAY in_l_jsonl_size
    mov x0, x19
    mov x1, #IN_JSONL_SIZE
    bl in_amount
    bl SYM(out_bytes)
2:  SAY in_l_engine
    ldp x20, x21, [x19, #(IN_ENGINE + ENG_SIDECARS)]
    cbnz x21, 3f
    SAY in_l_none
    b 4f
3:  ldp x0, x1, [x20, #EF_FILE_P]   // their names
    mov x9, x1
31: cbz x9, 32f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    CMP_SEP w10
    b.ne 31b
    add x9, x9, #1
32: add x0, x0, x9
    sub x1, x1, x9
    add x2, sp, #48
    bl SYM(text_lossy)
    ldp x0, x1, [sp, #48]
    mov x2, #0
    bl SYM(out_clean)
    add x20, x20, #EF_SIZE
    subs x21, x21, #1
    b.eq 4f
    SAY in_list
    b 3b
4:  ldr x9, [x19, #(IN_ENGINE + ENG_HAS_LEASE)]
    cbnz x9, 41f
    SAY in_l_no_lease
    b 5f
41: ldr x9, [x19, #(IN_ENGINE + ENG_LEASE + OL_HELD)]
    cmp x9, #1
    b.hi 42f
    b.eq 43f
    SAY in_l_lease
    b 5f
42: SAY in_l_held
    b 5f
43: SAY in_l_free
5:  SAY in_l_artifacts
    ldr x0, [x19, #(IN_ENGINE + ENG_RECOVERY + 8)]
    bl SYM(out_u64)
    ldr x9, [x19, #(IN_ENGINE + ENG_TRUNCATED)]
    cbz x9, 51f
    SAY in_l_more
51: SAY in_l_daemon
    ldr x9, [x19, #IN_COUNT]
    tbnz x9, #63, 6f
    SAY in_l_count
    ldr x0, [x19, #IN_COUNT]
    bl SYM(out_u64)
    SAY in_new_line
6:  ldr x9, [x19, #(IN_PREFIX + 8)]
    cbz x9, 7f
    SAY in_l_prefix
    CLEAN IN_PREFIX
    SAY in_new_line
7:  ldr x9, [x19, #IN_COUNT]
    tbnz x9, #63, 9f
    add x0, x19, #IN_LINE
    mov w1, #OPT_SCHEMA
    bl SYM(line_flag)
    cbz x0, 8f
    SAY in_l_schema
    ldr w0, [x19, #(IN_DATABASE + DB_USER_VERSION)]
    bl SYM(out_u64)
    SAY in_l_tables
    ldr x0, [x19, #IN_TABLES_TEXT]
    ldr x1, [x19, #(IN_TABLES_TEXT + 8)]
    bl SYM(out_bytes)
    ldr x9, [x19, #(IN_FOUND + 8)]
    cbz x9, 71f
    SAY in_l_found
    CLEAN IN_FOUND
71: ldr x9, [x19, #IN_NIDS]
    cbz x9, 72f
    SAY in_l_samples
    mov x0, x19
    add x1, sp, #48
    bl in_ids_text
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
72: SAY in_new_line
8:  ldr x9, [x19, #IN_HAS_PROJ]
    cbz x9, 9f
    mov x0, x19
    bl in_proj_plain
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// in_proj_plain(IN): plain text Graph projections section
.p2align 2
in_proj_plain:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #IN_PROJ_FLAGS]
    SAY in_l_proj
    ldr x0, [x19, #IN_BC_STATE]
    ldr x1, [x19, #(IN_BC_STATE + 8)]
    mov x2, #0
    bl SYM(out_clean)
    SAY in_l_p_reb
    cbnz x20, 1f
    SAY in_w_no
    b 2f
1:  SAY in_w_yes
2:  SAY in_l_p_cp
    tst x20, #6
    b.ne 3f
    ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_COMPARED, 31f
    tbz x9, #PH_READY_COMPARED, 31f
    SAY in_w_matches
    b 4f
31: SAY in_w_unavailable
    b 4f
3:  SAY in_w_mismatch
4:  SAY in_l_p_rp
    tbz x20, #2, 5f
    SAY in_w_mismatch
    b 6f
5:  ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_READY_COMPARED, 51f
    SAY in_w_matches
    b 6f
51: SAY in_w_unavailable
6:
    NUMBER_IF PH_CACHED, in_l_p_cblk, IN_PROJ_CBLK
    NUMBER_IF PH_DIRECT, in_l_p_dblk, (IN_PROJ_OUT + 0)
    NUMBER_IF PH_COMPARED, in_l_p_cmiss, (IN_PROJ_OUT + 8)
    NUMBER_IF PH_COMPARED, in_l_p_cextra, (IN_PROJ_OUT + 16)
    NUMBER_IF PH_COMPARED, in_l_p_cmism, (IN_PROJ_OUT + 24)
    NUMBER_IF PH_READY, in_l_p_crdy, (IN_PROJ_OUT + 32)
    NUMBER_IF PH_READY_DIRECT, in_l_p_drdy, (IN_PROJ_OUT + 40)
    NUMBER_IF PH_READY_COMPARED, in_l_p_rmiss, (IN_PROJ_OUT + 48)
    NUMBER_IF PH_READY_COMPARED, in_l_p_rextra, (IN_PROJ_OUT + 56)
    NUMBER_IF PH_CHILDREN, in_l_p_child, IN_PROJ_CHILD
    cbz x20, 10f
    SAY in_l_p_reasons
    mov x21, #0
20: tbz x20, #0, 22f
    cbz x21, 21f
    SAY in_list
21: SAY in_w_r_stale
    mov x21, #1
22: tbz x20, #1, 24f
    cbz x21, 23f
    SAY in_list
23: SAY in_w_r_bmism
    mov x21, #1
24: tbz x20, #2, 26f
    cbz x21, 25f
    SAY in_list
25: SAY in_w_r_rmism
    mov x21, #1
26: tbz x20, #3, 28f
    cbz x21, 27f
    SAY in_list
27: SAY in_w_r_nocache
    mov x21, #1
28: tbz x20, #4, 30f
    cbz x21, 29f
    SAY in_list
29: SAY in_w_r_nochild
    mov x21, #1
30:
10: SAY in_new_line
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_piece(TXT, style, STR *): the text made clean, and a new line without a style
.p2align 2
in_piece:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x2]
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    bl SYM(text_clean)
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [sp, #32]
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, in_new_line
    mov x3, #in_new_line_len
    bl SYM(txt_add)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_panel(IN) -> 0 or NOT_MINE
//   x19 IN  x20 TXT
.p2align 2
in_panel:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0
    PIECE ST_DIM, in_p_dir
    mov x0, x20
    mov x1, #ST_ACCENT
    add x2, x19, #IN_DIR
    bl in_piece
    ldr x9, [x19, #(IN_PREFIX + 8)]
    cbz x9, 1f
    PIECE ST_DIM, in_p_prefix
    mov x0, x20
    mov x1, #ST_SECTION
    add x2, x19, #IN_PREFIX
    bl in_piece
1:  PIECE PC_PLAIN, in_new_line
    PIECE ST_SECTION, in_p_database
    PIECE ST_DIM, in_p_path
    mov x0, x20
    mov x1, #ST_ACCENT
    add x2, x19, #IN_DB
    bl in_piece
    ldr x9, [x19, #IN_DB_SIZE]
    tbnz x9, #63, 2f
    PIECE ST_DIM, in_p_size
    mov x0, x19
    mov x1, #IN_DB_SIZE
    bl in_amount
    stp x0, x1, [sp, #32]
    mov x0, x20
    mov x1, #PC_PLAIN
    add x2, sp, #32
    bl in_piece
2:  ldr x9, [x19, #IN_COUNT]
    tbnz x9, #63, 3f
    PIECE ST_DIM, in_p_issues
    mov x0, x20
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x19, #IN_COUNT]
    bl SYM(txt_number)
    PIECE ST_DIM, in_p_total
3:  PIECE PC_PLAIN, in_new_line
    PIECE ST_SECTION, in_p_jsonl
    PIECE ST_DIM, in_p_path
    mov x0, x20
    mov x1, #ST_ACCENT
    add x2, x19, #IN_JSONL
    bl in_piece
    ldr x9, [x19, #IN_JSONL_SIZE]
    tbnz x9, #63, 4f
    PIECE ST_DIM, in_p_size
    mov x0, x19
    mov x1, #IN_JSONL_SIZE
    bl in_amount
    stp x0, x1, [sp, #32]
    mov x0, x20
    mov x1, #PC_PLAIN
    add x2, sp, #32
    bl in_piece
4:  PIECE PC_PLAIN, in_new_line
    PIECE ST_DIM, in_p_mode
    PIECE PC_PLAIN, in_p_direct
    PIECE ST_MUTED, in_p_no_daemon
    PIECE PC_PLAIN, in_new_line
    ldr x9, [x19, #IN_COUNT]
    tbnz x9, #63, 6f
    add x0, x19, #IN_LINE
    mov w1, #OPT_SCHEMA
    bl SYM(line_flag)
    cbz x0, 55f
    PIECE PC_PLAIN, in_new_line
    PIECE ST_SECTION, in_p_schema
    PIECE ST_DIM, in_p_version
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    ldr w1, [x19, #(IN_DATABASE + DB_USER_VERSION)]
    bl SYM(txt_number)
    PIECE PC_PLAIN, in_new_line
    PIECE ST_DIM, in_p_tables
    mov x0, x20
    mov x1, #PC_PLAIN
    ldr x2, [x19, #IN_TABLES_TEXT]
    ldr x3, [x19, #(IN_TABLES_TEXT + 8)]
    bl SYM(txt_add)
    PIECE PC_PLAIN, in_new_line
    ldr x9, [x19, #(IN_FOUND + 8)]
    cbz x9, 5f
    PIECE ST_DIM, in_p_found
    mov x0, x20
    mov x1, #ST_SECTION
    add x2, x19, #IN_FOUND
    bl in_piece
5:  ldr x9, [x19, #IN_NIDS]
    cbz x9, 55f
    PIECE ST_DIM, in_p_samples
    mov x0, x19
    add x1, sp, #32
    bl in_ids_text
    mov x0, x20
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #32]
    bl SYM(txt_add)
    PIECE PC_PLAIN, in_new_line
55: ldr x9, [x19, #IN_HAS_PROJ]
    cbz x9, 6f
    mov x0, x19
    mov x1, x20
    bl in_proj_panel
6:  mov x0, #ST_BOLD
    ADDR x1, in_p_title
    mov x2, #in_p_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// in_proj_panel(IN, TXT): rich panel Graph projections section
.p2align 2
in_proj_panel:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #IN_PROJ_FLAGS]
    PIECE PC_PLAIN, in_new_line
    PIECE ST_SECTION, in_pp_head
    PIECE ST_DIM, in_pp_blocked
    mov x0, x20
    mov x1, #PC_PLAIN
    add x2, x19, #IN_BC_STATE
    bl in_piece
    PIECE ST_DIM, in_pp_rebuild
    cbnz x21, 1f
    PIECE PC_PLAIN, in_pp_not_needed
    b 2f
1:  PIECE PC_PLAIN, in_pp_needed
2:  PIECE ST_DIM, in_pp_parity
    tst x21, #6
    b.ne 3f
    ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_COMPARED, 31f
    tbz x9, #PH_READY_COMPARED, 31f
    PIECE PC_PLAIN, in_pp_matches_nl
    b 4f
31: PIECE PC_PLAIN, in_pp_unavail_nl
    b 4f
3:  PIECE PC_PLAIN, in_pp_mismatch_nl
4:  PIECE ST_DIM, in_pp_ready
    tbz x21, #2, 5f
    PIECE PC_PLAIN, in_pp_mismatch_par
    b 6f
5:  ldr x9, [x19, #IN_HAVE]
    tbz x9, #PH_READY_COMPARED, 51f
    PIECE PC_PLAIN, in_pp_matches_par
    b 6f
51: PIECE PC_PLAIN, in_pp_unavail_par
6:
    PANEL_IF PH_CACHED, in_pp_cached, IN_PROJ_CBLK, in_pp_blk_rows
    PANEL_IF PH_DIRECT, in_pp_direct, (IN_PROJ_OUT + 0), in_pp_blk_rows
    PANEL_IF PH_READY, in_pp_ready, (IN_PROJ_OUT + 32), in_pp_c_rows
    PANEL_IF PH_READY_DIRECT, in_pp_direct, (IN_PROJ_OUT + 40), in_pp_r_rows
    PANEL_IF PH_CHILDREN, in_pp_children, IN_PROJ_CHILD, in_pp_ch_rows
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

NOTE_STACK
