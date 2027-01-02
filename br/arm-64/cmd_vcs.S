// cmd_vcs.S (arm64): `br vcs-status` (cli/commands/vcs.rs): what git knows of issues.jsonl, or which of the tracker's own files it has in its
// index. Nothing here writes, opens the database or takes a lock. A git that isn't there, or is too slow, is an answer (`reason`), not an error.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"

#define VC_BEGAN 0         // u64[2]: when it began, by the clock
#define VC_LIMIT 16        // u64: --timeout-ms
#define VC_TOOK 24         // u64: milliseconds, for the answer
#define VC_WHERE 32        // STR: the folder that the file is in, or the tracker's folder. Without links, if it is there
#define VC_PATH 48         // STR: the file
#define VC_NAME 64         // STR: its name in there
#define VC_LABEL 80        // STR: how the answer calls it
#define VC_BEADS 96        // STR: the tracker's folder without links
#define VC_REASON 112      // STR: why there is no answer
#define VC_FILE 128        // STR: what is in the file. Address 0: it isn't there. There is room for a blob's head before it
#define VC_SAID 144        // STR: what git said
#define VC_BLOB 160        // STR: git's name for this content
#define VC_HASH 176        // STR: its SHA-256
#define VC_WHY 192         // STR: why it can't be compared
#define VC_DB 208          // STR: the database, from the tracker's folder on. Address 0: it is somewhere else
#define VC_BELOW 224       // STR: the tracker's folder, from the repository's on, with a slash behind it
#define VC_TMP 240         // STR[4]
#define VC_STATUS 304      // u64: how git ended. 256: by a signal
#define VC_AT 312          // C string: where git runs
#define VC_ENV 320         // its variables, and those for a question about settings. 0: not made yet
#define VC_TEMP 336        // u64: 1 if files can be made in the folder for them, 2 if they can't, 0: not tried yet
#define VC_EXTERNAL 344    // u64: 1 if the file isn't in the tracker's folder
#define VC_HERE 352        // u64: 1 if its folder is there
#define VC_LATE 360        // u64: 1 if the time was over before the file was read
#define VC_OID 368         // u64: how many digits an object's name has, 40 or 64
#define VC_HEAD 376        // ID *, or 0
#define VC_INDEX 384       // ID *, or 0
#define VC_STAGES 392      // ID[3], for a file that isn't merged
#define VC_NSTAGES 400
#define VC_STATE 408       // u64: VS_*
#define VC_CLEAN 416       // u64: 1 no, 2 yes, 0 not known
#define VC_FILES 424       // STR[]: the paths found in the index
#define VC_NFILES 432
#define VC_BAD 440         // u64: 1 if the settings can't be read
#define VC_LINE 448
#define VC_SETUP (VC_LINE + L_SIZE)
#define VC_RUN (VC_SETUP + SU_SIZE)
#define VC_STAT (VC_RUN + RUN_SIZE)        // of the file as it was read
#define VC_STAT_NOW (VC_STAT + STAT_STRUCT)
#define VC_SIZE (VC_STAT_NOW + STAT_STRUCT)

// What git has for a path
#define ID_MODE 0          // STR
#define ID_TYPE 16         // STR
#define ID_NAME 32         // STR
#define ID_STAGE 48        // u64
#define ID_SIZE 64

#define VS_CLEAN 0
#define VS_MODIFIED 1
#define VS_DELETED 2
#define VS_UNTRACKED 3
#define VS_IGNORED 4
#define VS_UNMERGED 5
#define VS_UNKNOWN 6
#define VS_ABSENT 7

#define VK_DATABASE 1
#define VK_NAMESPACE 6
#define VK_MIGRATION 7
#define VK_RECOVERY 8
#define VK_HISTORY 9
#define VK_WRITER 10

#define SAYS_MOST 32768    // more from git isn't read
#define ROOM_BEFORE 64     // for "blob SIZE" and a 0
#define LIMIT_LEAST 25
#define LIMIT_MOST 30000
#define LIMIT_USUAL 2000

#define V_IFMT  0xF000
#define V_IFDIR 0x4000
#define V_IFREG 0x8000
#ifdef OS_MAC
#define V_LOOP 62
#else
#define V_LOOP 40
#define V_NOTSUP 95
#define V_ISDIR 21
#define V_TMPFILE (0x400000 | O_DIRECTORY)
#endif

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm
// Puts a text into a STR of VC
#ifdef OS_WIN
#define V_ROOT 3           /* how long the shortest whole path is: X:\ */
#define V_ROOT_SLASH 2     /* and where its separator is */
#else
#define V_ROOT 1
#define V_ROOT_SLASH 0
#endif
.macro KEEP at, label
    ADDR x9, \label
    mov x10, #\label\()_len
    stp x9, x10, [x19, #\at]
.endm
.macro MODE to, base
#ifdef OS_MAC
    ldrh \to, [\base, #STAT_MODE_OFF]
#else
    ldr \to, [\base, #STAT_MODE_OFF]
#endif
.endm

RODATA
vc_timeout_field: .asciz "timeout_ms"
vc_jsonl_field: .asciz "jsonl"
vc_runtime_field: .asciz "runtime_files"
TEXT_LIT ve_timeout, "must be between 25 and 30000 milliseconds"
TEXT_LIT ve_inside, "VCS diagnostics refuse targets inside Git metadata"
TEXT_LIT ve_extension, "the diagnostic target must have a .jsonl extension"
TEXT_LIT ve_folder, "the diagnostic target directory is not accessible"
TEXT_LIT ve_external, "external JSONL diagnostics require --allow-external-jsonl"
TEXT_LIT ve_runtime, "runtime-file diagnostics cannot select an external or alternate JSONL"
TEXT_LIT ve_selected, "the selected metadata directory is not accessible"
TEXT_LIT ve_metadata, "VCS diagnostics refuse directories inside Git metadata"
TEXT_LIT ve_leaf, "JSONL source leaf for "
TEXT_LIT ve_leaf_end, " must not be a symlink"
TEXT_LIT ve_walk, "Could not securely traverse JSONL source "
TEXT_LIT ve_walk_end, ": "
TEXT_LIT ve_kind, "Opened fd for "
TEXT_LIT ve_kind_end, " is not a regular file (possible TOCTOU swap after path validation)"
TEXT_LIT vc_external_path, "<external-path sha256="
TEXT_LIT vc_external_jsonl, "<external-jsonl sha256="
TEXT_LIT vc_workspace_jsonl, "<workspace-jsonl sha256="
TEXT_LIT vc_workspace_meta, "<workspace-metadata sha256="

TEXT_LIT vr_timed_out, "probe_timed_out"
TEXT_LIT vr_failed, "probe_failed"
TEXT_LIT vr_no_git, "git_unavailable"
TEXT_LIT vr_limit, "probe_output_limit"
TEXT_LIT vr_no_path, "path_unavailable"
TEXT_LIT vr_no_repository, "not_git_repository"
TEXT_LIT vr_config, "configuration_unavailable"
TEXT_LIT vr_database, "configured_database_scope_unavailable"
TEXT_LIT vr_encoding, "unsupported_path_encoding"
TEXT_LIT vr_crosses, "scope_crosses_tracked_non_directory"
TEXT_LIT vw_unmerged, "git_unmerged_index"
TEXT_LIT vw_flags, "git_index_flags_unsupported"
TEXT_LIT vw_transform, "git_content_transform_required"
TEXT_LIT vw_mode, "git_index_mode_unsupported"
TEXT_LIT vw_metadata, "git_worktree_metadata_unavailable"
TEXT_LIT vw_changed, "git_worktree_identity_changed"
#ifdef OS_WIN
TEXT_LIT vw_no_mode, "git_worktree_mode_unsupported"
#endif

vc_dot: .asciz "."
TEXT_LIT vc_dot_git, ".git"
TEXT_LIT vc_jsonl_end, ".jsonl"
vc_env_cache: .asciz "BEADS_CACHE_DIR="
vc_env_jsonl: .asciz "BEADS_JSONL="
TEXT_LIT vc_issues, "issues.jsonl"
TEXT_LIT vc_beads, "beads.jsonl"
// Names in metadata.json that `br` passes over
vc_excluded:
    .byte 15
    .ascii "deletions.jsonl"
    .byte 18
    .ascii "interactions.jsonl"
    .byte 16
    .ascii "beads.base.jsonl"
    .byte 16
    .ascii "beads.left.jsonl"
    .byte 17
    .ascii "beads.right.jsonl"
    .byte 15
    .ascii "sync_base.jsonl"
    .byte 0
#ifdef OS_WIN
vc_env_tmp: .asciz "TMP="
vc_env_temp: .asciz "TEMP="
vc_env_profile: .asciz "USERPROFILE="
#else
vc_env_tmpdir: .asciz "TMPDIR="
vc_slash_tmp: .asciz "/tmp"
#endif
TEXT_LIT vc_temp_name, ".tmp"
vc_letters: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef"

// git's words
vg_git: .asciz "git"
vg_no_locks: .asciz "--no-optional-locks"
vg_c: .asciz "-c"
vg_fsmonitor: .asciz "core.fsmonitor=false"
vg_untracked: .asciz "core.untrackedCache=false"
#ifdef OS_WIN
vg_hooks: .asciz "core.hooksPath=NUL"
vg_attributes: .asciz "core.attributesFile=NUL"
#else
vg_hooks: .asciz "core.hooksPath=/dev/null"
vg_attributes: .asciz "core.attributesFile=/dev/null"
#endif
vg_rev_parse: .asciz "rev-parse"
vg_inside: .asciz "--is-inside-work-tree"
vg_show_format: .asciz "--show-object-format"
vg_verify: .asciz "--verify"
vg_quiet: .asciz "--quiet"
vg_head: .asciz "HEAD"
vg_symbolic: .asciz "symbolic-ref"
vg_q: .asciz "-q"
vg_ls_tree: .asciz "ls-tree"
vg_z: .asciz "-z"
vg_end: .asciz "--"
vg_ls_files: .asciz "ls-files"
vg_stage: .asciz "--stage"
vg_others: .asciz "--others"
vg_ignored: .asciz "--ignored"
vg_exclude: .asciz "--exclude-standard"
vg_v: .asciz "-v"
vg_config: .asciz "config"
vg_get: .asciz "--get"
vg_key_attributes: .asciz "core.attributesFile"
vg_key_autocrlf: .asciz "core.autocrlf"
vg_key_filemode: .asciz "core.filemode"
vg_check_attr: .asciz "check-attr"
vg_filter: .asciz "filter"
vg_text: .asciz "text"
vg_eol: .asciz "eol"
vg_encoding: .asciz "working-tree-encoding"
vg_ident: .asciz "ident"
vg_crlf: .asciz "crlf"
vg_prefix: .asciz "--show-prefix"
vg_cached: .asciz "--cached"

// Variables that every git of ours has
vv_locks: .asciz "GIT_OPTIONAL_LOCKS=0"
vv_prompt: .asciz "GIT_TERMINAL_PROMPT=0"
vv_literal: .asciz "GIT_LITERAL_PATHSPECS=1"
vv_lazy: .asciz "GIT_NO_LAZY_FETCH=1"
vv_attributes: .asciz "GIT_ATTR_NOSYSTEM=1"
vv_git_pager: .asciz "GIT_PAGER="
vv_pager: .asciz "PAGER="
vv_gcm: .asciz "GCM_INTERACTIVE=Never"
vv_language: .asciz "LC_ALL=C"
vv_no_system: .asciz "GIT_CONFIG_NOSYSTEM=1"
#ifdef OS_WIN
vv_global: .asciz "GIT_CONFIG_GLOBAL=NUL"
#else
vv_global: .asciz "GIT_CONFIG_GLOBAL=/dev/null"
#endif
// Names that git doesn't get from us, whichever letters are large: length, name. And those that are set above
vc_removed:
    .byte 11
    .ascii "SSH_ASKPASS"
    .byte 19
    .ascii "SSH_ASKPASS_REQUIRE"
    .byte 15
    .ascii "GCM_INTERACTIVE"
    .byte 0
vc_replaced:
    .byte 5
    .ascii "PAGER"
    .byte 6
    .ascii "LC_ALL"
    .byte 0
// The three that a question about settings gets
vc_scopes:
    .byte 17
    .ascii "GIT_CONFIG_SYSTEM"
    .byte 17
    .ascii "GIT_CONFIG_GLOBAL"
    .byte 19
    .ascii "GIT_CONFIG_NOSYSTEM"
    .byte 0
TEXT_LIT vc_git_begin, "GIT_"

TEXT_LIT vt_true, "true"
TEXT_LIT vt_false, "false"
TEXT_LIT vt_sha1, "sha1"
TEXT_LIT vt_sha256, "sha256"
TEXT_LIT vt_heads, "refs/heads/"
TEXT_LIT vt_blob, "blob"
TEXT_LIT vt_tree, "tree"
TEXT_LIT vt_commit, "commit"
TEXT_LIT vt_blob_head, "blob "
TEXT_LIT vt_unspecified, "unspecified"
TEXT_LIT vt_unset, "unset"
vc_modes: .ascii "100644100755120000160000"
// What core.autocrlf and core.filemode say, by git's words: length, text. First no, then yes
vc_no:
    .byte 5
    .ascii "false"
    .byte 2
    .ascii "no"
    .byte 3
    .ascii "off"
    .byte 1
    .ascii "0"
    .byte 0
vc_yes:
    .byte 4
    .ascii "true"
    .byte 3
    .ascii "yes"
    .byte 2
    .ascii "on"
    .byte 1
    .ascii "1"
    .byte 0

// Files that stand beside a database: what they are (VK_*), length, how they end
vc_sidecars:
    .byte 2, 4
    .ascii "-wal"
    .byte 3, 4
    .ascii "-shm"
    .byte 4, 8
    .ascii "-journal"
    .byte 5, 9
    .ascii "-wal-cert"
    .byte 5, 14
    .ascii "-wal-cert-head"
    .byte VK_NAMESPACE, 16
    .ascii "-fsqlite-ns-gate"
    .byte VK_NAMESPACE, 15
    .ascii "-fsqlite-ns-use"
    .byte VK_MIGRATION, 24
    .ascii ".fsqlite-migration-state"
    .byte 0, 0
TEXT_LIT vn_recovery, ".br_recovery"
TEXT_LIT vn_wal_index, ".br-wal-index-"
TEXT_LIT vn_history, ".br_history"
TEXT_LIT vn_waiters, ".write-waiters.lock"
TEXT_LIT vn_lock, ".lock"
TEXT_LIT vn_vacuum, ".vacuum"
TEXT_LIT vn_stale, ".stale_"
TEXT_LIT vn_rebuild, ".rebuild_"
TEXT_LIT vn_bad, ".bad"
TEXT_LIT vn_corrupt, ".corrupt"

// The export, as JSON
TEXT_LIT vj_begin, "{\"schema\":\"br.vcs-export-status.v2\",\"requested\":true,\"available\":"
TEXT_LIT vj_scope, ",\"vcs\":\"git\",\"observation_atomic\":false,\"path_scope\":\""
TEXT_LIT vj_path, "\",\"path\":"
TEXT_LIT vj_timeout, ",\"timeout_ms\":"
TEXT_LIT vj_took, ",\"duration_ms\":"
TEXT_LIT vj_reason, ",\"reason\":\""
TEXT_LIT vj_format, ",\"object_format\":\""
TEXT_LIT vj_tracked, "\",\"tracked\":"
TEXT_LIT vj_head, ",\"head\":{"
TEXT_LIT vj_index, ",\"index\":{"
TEXT_LIT vj_stages, ",\"unmerged_index_stages\":["
TEXT_LIT vj_stage, "{\"stage\":"
TEXT_LIT vj_comma, ","
TEXT_LIT vj_mode, "\"mode\":\""
TEXT_LIT vj_type, "\",\"object_type\":\""
TEXT_LIT vj_oid, "\",\"object_id\":\""
TEXT_LIT vj_id_end, "\"}"
TEXT_LIT vj_list_end, "]"
TEXT_LIT vj_index_clean, ",\"index_clean\":"
TEXT_LIT vj_state, ",\"worktree_state\":\""
TEXT_LIT vj_quote, "\""
TEXT_LIT vj_clean, ",\"worktree_clean\":"
TEXT_LIT vj_why, ",\"worktree_comparison_reason\":\""
TEXT_LIT vj_blob, ",\"worktree_raw_git_blob_hash\":\""
TEXT_LIT vj_hash, ",\"worktree_raw_sha256\":\""
TEXT_LIT vj_end, "}\n"
// The tracker's own files, as JSON
TEXT_LIT vj_r_begin, "{\"schema\":\"br.vcs-runtime-status.v1\",\"requested\":true,\"available\":"
TEXT_LIT vj_r_scope, ",\"vcs\":\"git\",\"observation_atomic\":false,\"path_scope\":\"workspace_metadata\",\"metadata_path\":"
TEXT_LIT vj_r_only, ",\"index_only\":true,\"automatic_remediation_available\":false"
TEXT_LIT vj_r_count, ",\"tracked_count\":"
TEXT_LIT vj_r_files, ",\"files\":["
TEXT_LIT vj_r_path, "{\"path\":"
TEXT_LIT vj_r_kind, ",\"kind\":\""

// The same as text
TEXT_LIT vp_begin, "Git export status\n  JSONL: "
TEXT_LIT vp_scope, "\n  Path scope: "
TEXT_LIT vp_atomic, "\n  Atomic observation: no (sequential evidence)\n"
TEXT_LIT vp_not, "  Available: no\n  Reason: "
TEXT_LIT vp_retry, "\n  Retry: br vcs-status --json\n"
TEXT_LIT vp_format, "  Available: yes\n  Object format: "
TEXT_LIT vp_tracked, "\n  Tracked: "
TEXT_LIT vp_head, "\n  HEAD path: "
TEXT_LIT vp_index, "\n  Index path: "
TEXT_LIT vp_index_clean, "\n  Index clean: "
TEXT_LIT vp_state, "\n  Worktree state: "
TEXT_LIT vp_clean, "\n  Worktree clean: "
TEXT_LIT vp_why, "\n  Worktree comparison: unavailable ("
TEXT_LIT vp_why_end, ")"
TEXT_LIT vp_blob, "\n  Worktree raw Git blob: "
TEXT_LIT vp_hash, "\n  Worktree raw SHA-256: "
TEXT_LIT vp_line, "\n"
TEXT_LIT vp_blank, " "
TEXT_LIT vp_no_path, "not present"
TEXT_LIT vp_yes, "yes"
TEXT_LIT vp_no, "no"
TEXT_LIT vp_unknown, "unavailable"
TEXT_LIT vp_r_begin, "Git runtime-file status\n  Metadata directory: "
TEXT_LIT vp_r_scope, "\n  Scope: current index only; HEAD, worktree bytes, and other clones are not inspected\n  Atomic observation: no (sequential evidence)\n  Automatic remediation: unavailable\n"
TEXT_LIT vp_r_retry, "\n  Retry: br vcs-status --runtime-files --json\n"
TEXT_LIT vp_r_count, "  Available: yes\n  Tracked runtime paths: "
TEXT_LIT vp_r_path, "    "
TEXT_LIT vp_r_kind, " ("
TEXT_LIT vp_r_kind_end, ")\n"
TEXT_LIT vp_r_end, "  Git checkout operations can replace or remove these local database and evidence paths.\n  Coordinate preservation on every clone before publishing or pulling their removal.\n  This diagnostic does not untrack files or establish a safe migration.\n"

TEXT_LIT vs_workspace, "workspace"
TEXT_LIT vs_external, "external"
TEXT_LIT vs_clean, "clean"
TEXT_LIT vs_modified, "modified"
TEXT_LIT vs_deleted, "deleted"
TEXT_LIT vs_untracked, "untracked"
TEXT_LIT vs_ignored, "ignored"
TEXT_LIT vs_unmerged, "unmerged"
TEXT_LIT vs_unknown_json, "comparison_unavailable"
TEXT_LIT vs_unknown, "comparison unavailable"
TEXT_LIT vs_absent, "absent"
TEXT_LIT vk_1, "database"
TEXT_LIT vk_2, "wal"
TEXT_LIT vk_3, "shared_memory"
TEXT_LIT vk_4, "journal"
TEXT_LIT vk_5, "wal_certificate"
TEXT_LIT vk_6, "namespace_state"
TEXT_LIT vk_7, "migration_state"
TEXT_LIT vk_8, "recovery_evidence"
TEXT_LIT vk_9, "history"
TEXT_LIT vk_10, "writer_coordination"
TEXT_LIT vl_2, "WAL"
TEXT_LIT vl_3, "shared memory"
TEXT_LIT vl_5, "WAL certificate"
TEXT_LIT vl_6, "namespace state"
TEXT_LIT vl_7, "migration state"
TEXT_LIT vl_8, "recovery evidence"
TEXT_LIT vl_10, "writer coordination"

RELRO
.p2align 3
vc_base: .quad vg_git, vg_no_locks, vg_c, vg_fsmonitor, vg_c, vg_untracked, vg_c, vg_hooks, vg_c, vg_attributes
#define BASE_WORDS 10
#define BASE_SETTINGS 8    // so many of them for a question about settings
#define WORDS_MOST 16
vq_inside: .quad vg_rev_parse, vg_inside, 0
vq_format: .quad vg_rev_parse, vg_show_format, 0
vq_head: .quad vg_rev_parse, vg_verify, vg_quiet, vg_head, 0
vq_symbolic: .quad vg_symbolic, vg_q, vg_head, 0
vq_tree: .quad vg_ls_tree, vg_z, vg_head, vg_end, 0
vq_index: .quad vg_ls_files, vg_stage, vg_z, vg_end, 0
vq_ignored: .quad vg_ls_files, vg_others, vg_ignored, vg_exclude, vg_z, vg_end, 0
vq_flags: .quad vg_ls_files, vg_v, vg_z, vg_end, 0
vq_key_attributes: .quad vg_config, vg_get, vg_key_attributes, 0
vq_key_autocrlf: .quad vg_config, vg_get, vg_key_autocrlf, 0
vq_key_filemode: .quad vg_config, vg_get, vg_key_filemode, 0
vq_attributes: .quad vg_check_attr, vg_z, vg_filter, vg_text, vg_eol, vg_encoding, vg_ident, vg_crlf, vg_end, 0
vq_prefix: .quad vg_rev_parse, vg_prefix, 0
vq_cached: .quad vg_ls_files, vg_cached, vg_z, vg_end, 0
vc_set: .quad vv_locks, vv_prompt, vv_literal, vv_lazy, vv_attributes, vv_git_pager, vv_pager, vv_gcm, vv_language
#define SET_ALWAYS 9
    .quad vv_no_system, vv_global
#define SET_MOST 11
// Text and its length: in JSON, and in plain text
vc_states:
    .quad vs_clean, vs_clean_len, vs_clean, vs_clean_len
    .quad vs_modified, vs_modified_len, vs_modified, vs_modified_len
    .quad vs_deleted, vs_deleted_len, vs_deleted, vs_deleted_len
    .quad vs_untracked, vs_untracked_len, vs_untracked, vs_untracked_len
    .quad vs_ignored, vs_ignored_len, vs_ignored, vs_ignored_len
    .quad vs_unmerged, vs_unmerged_len, vs_unmerged, vs_unmerged_len
    .quad vs_unknown_json, vs_unknown_json_len, vs_unknown, vs_unknown_len
    .quad vs_absent, vs_absent_len, vs_absent, vs_absent_len
vc_kinds:
    .quad vk_1, vk_1_len, vk_1, vk_1_len
    .quad vk_2, vk_2_len, vl_2, vl_2_len
    .quad vk_3, vk_3_len, vl_3, vl_3_len
    .quad vk_4, vk_4_len, vk_4, vk_4_len
    .quad vk_5, vk_5_len, vl_5, vl_5_len
    .quad vk_6, vk_6_len, vl_6, vl_6_len
    .quad vk_7, vk_7_len, vl_7, vl_7_len
    .quad vk_8, vk_8_len, vl_8, vl_8_len
    .quad vk_9, vk_9_len, vk_9, vk_9_len
    .quad vk_10, vk_10_len, vl_10, vl_10_len

TEXT

// int64_t cmd_vcs_status(void)
//   x19 VC
FN(cmd_vcs_status)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x0, #VC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_VCS_STATUS
    add x1, x19, #VC_LINE
    bl SYM(line_command)
    cbnz x0, 9f
    add x0, x19, #VC_LINE
    mov w1, #OPT_TIMEOUT_MS
    bl SYM(line_value)
    mov x9, #LIMIT_USUAL
    cbz x0, 3f
    mov x9, #0                      // line_read has seen that it is a u64
    ldrb w10, [x0]
    cmp w10, #'+'
    cinc x0, x0, eq
    mov x11, #10
1:  ldrb w10, [x0], #1
    cbz w10, 3f
    sub w10, w10, #'0'
    mul x9, x9, x11
    add x9, x9, x10
    mov x12, #LIMIT_MOST
    cmp x9, x12
    b.ls 1b
    b 4f
3:  cmp x9, #LIMIT_LEAST
    b.lo 4f
    mov x12, #LIMIT_MOST
    cmp x9, x12
    b.ls 5f
4:  ADDR x0, vc_timeout_field
    ADDR x1, ve_timeout
    mov x2, #ve_timeout_len
    bl SYM(error_validation)
    b 9f
5:  str x9, [x19, #VC_LIMIT]
    add x0, x19, #VC_BEGAN
    bl SYM(sys_clock)
    add x0, x19, #VC_LINE
    mov w1, #OPT_RUNTIME_FILES
    bl SYM(line_flag)
    cbnz x0, 6f
    mov x0, x19
    bl vc_export
    b 9f
6:  mov x0, x19
    bl vc_runtime
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(cmd_vcs_status)

// ---- The time

// vc_took(VC) -> milliseconds since it began
vc_took:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, sp, #32
    bl SYM(sys_clock)
    ldp x9, x10, [sp, #32]
    ldp x11, x12, [x19, #VC_BEGAN]
    sub x9, x9, x11
    NUMBER w13, 1000000000
    mul x9, x9, x13
    add x9, x9, x10
    sub x9, x9, x12
    cmp x9, #0                      // the clock was set back
    csel x9, x9, xzr, gt
    NUMBER w13, 1000000
    udiv x0, x9, x13
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_left(VC) -> how many milliseconds are left of --timeout-ms, or 0
vc_left:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl vc_took
    ldr x9, [x19, #VC_LIMIT]
    subs x9, x9, x0
    csel x0, x9, xzr, hi
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Texts

// vc_same(p, n, q, m) -> 1 if they are the same, else 0: leaf
vc_same:
    cmp x1, x3
    b.ne 8f
// vc_begins(p, n, q, m) -> 1 if p begins with q, else 0: leaf
vc_begins:
    cmp x1, x3
    b.lo 8f
    mov x9, #0
1:  cmp x9, x3
    b.hs 2f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    cmp w10, w11
    b.eq 1b
8:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// vc_ends(p, n, q, m) -> 1 if p ends with q, else 0: leaf
vc_ends:
    cmp x1, x3
    b.lo 8b
    sub x9, x1, x3
    add x0, x0, x9
    mov x1, x3
    b vc_begins

// vc_alike(p, n, q, m) -> 1 if they are the same but for large letters in p. q has none: leaf
vc_alike:
    cmp x1, x3
    b.ne 8f
    mov x9, #0
1:  cmp x9, x3
    b.hs 2f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    sub w12, w10, #'A'
    add w13, w10, #32
    cmp w12, #26
    csel w10, w13, w10, lo
    cmp w10, w11
    b.eq 1b
8:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// vc_listed(p, n, table) -> 1 if this is one of the texts in the table (length, text, .., 0), else 0: leaf
vc_listed:
1:  ldrb w9, [x2], #1
    cbz w9, 8f
    cmp x9, x1
    b.ne 3f
    mov x10, #0
2:  ldrb w11, [x0, x10]
    ldrb w12, [x2, x10]
    cmp w11, w12
    b.ne 3f
    add x10, x10, #1
    cmp x10, x9
    b.lo 2b
    mov x0, #1
    ret
3:  add x2, x2, x9
    b 1b
8:  mov x0, #0
    ret

// vc_trim(p, n) -> x0, x1: without white space at both ends, as trim_ascii: leaf
vc_trim:
1:  cbz x1, 4f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 2f
    cmp w9, #11
    b.eq 3f
    sub w9, w9, #9
    cmp w9, #4
    b.hi 3f
2:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
3:  sub x10, x1, #1
    ldrb w9, [x0, x10]
    cmp w9, #' '
    b.eq 5f
    cmp w9, #11
    b.eq 4f
    sub w9, w9, #9
    cmp w9, #4
    b.hi 4f
5:  mov x1, x10
    b 3b                            // the first byte is none, so it stops there
4:  ret

#ifdef OS_WIN
// vc_slashes(p, n, STR *out): a copy as git writes it, with "/", and a NUL behind it
vc_slashes:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl vc_dup
    ldp x9, x10, [x19]
    mov w12, #'/'
1:  cbz x10, 2f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    cmp w11, #92
    b.ne 1b
    strb w12, [x9, x10]
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
#endif

// vc_dup(p, n, STR *out): a copy with a NUL behind it
vc_dup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x1, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_hex(p, n, STR *out): its SHA-256 in hex
vc_hex:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x2, sp, #32
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [x19]
    mov x1, x0
    add x0, sp, #32
    bl SYM(hex32)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_hashed(p, n, what, m, STR *out): what, the SHA-256 of p in hex, and ">"
vc_hashed:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    mov x20, x3
    mov x21, x4
#ifdef OS_WIN
    stp x0, x1, [sp, #48]
    lsl x0, x1, #1
    add x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #40]
    ldp x1, x2, [sp, #48]
    bl SYM(file_win_utf16le)
    ldr x9, [sp, #40]
    sub x1, x0, x9
    mov x0, x9
#endif
    add x2, sp, #48
    bl vc_hex
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_OUT_LEN]
    str x9, [sp, #40]
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, vc_close
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #40]
    mov x1, x21
    bl SYM(out_taken)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
RODATA
vc_close: .ascii ">"
TEXT

// ---- Paths, by their components as Rust's Path has them

// vc_part(p, end) -> x0 where the next component begins, or 0; x1 how long it is; x2 what is behind it. "" and "." are none: leaf
vc_part:
1:  cmp x0, x1
    b.hs 8f
    ldrb w9, [x0]
    CMP_SEP w9
    b.ne 2f
    add x0, x0, #1
    b 1b
2:  mov x2, x0
3:  add x2, x2, #1
    cmp x2, x1
    b.hs 4f
    ldrb w9, [x2]
    CMP_SEP w9
    b.ne 3b
4:  sub x9, x2, x0
    cmp x9, #1
    b.ne 5f
    ldrb w10, [x0]
    cmp w10, #'.'
    b.ne 5f
    mov x0, x2
    b 1b
5:  mov x1, x9
    ret
8:  mov x0, #0
    ret

// vc_has_git(p, n) -> 1 if one of its components is .git, whichever letters are large, else 0
vc_has_git:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, x0, x1
1:  mov x0, x19
    mov x1, x20
    bl vc_part
    cbz x0, 9f
    mov x19, x2
    ADDR x2, vc_dot_git
    mov x3, #vc_dot_git_len
    bl vc_alike
    cbz x0, 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_below(p, n, q, m) -> x0 1 if p is q or below it, else 0; x1, x2: the rest of p, without a slash before it
//   x19 p  x20 its end  x21 q  x22 its end  x23 the component of p
vc_below:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    add x22, x2, x3
1:  mov x0, x21
    mov x1, x22
    bl vc_part
    cbz x0, 3f
    mov x23, x0
    mov x24, x1
    mov x21, x2
    mov x0, x19
    mov x1, x20
    bl vc_part
    cbz x0, 9f
    mov x19, x2
    mov x2, x23
    mov x3, x24
    bl vc_same
    cbnz x0, 1b
    b 9f
3:  mov x0, x19
    mov x1, x20
    bl vc_part
    cmp x0, #0
    csel x1, x20, x0, eq
    sub x2, x20, x1
    mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_cut(p, n) -> x1: n without what doesn't count at its end, slashes and "/."; p begins with a slash: leaf
vc_cut:
1:  cmp x1, #V_ROOT
    b.ls 9f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    CMP_SEP w10
    b.eq 2f
    cmp w10, #'.'
    b.ne 9f
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    CMP_SEP w11
    b.ne 9f
2:  mov x1, x9
    b 1b
9:  ret

// vc_split(p, n, STR *folder, STR *name): a whole path. -> 1; 0 if it ends with "..", which is no name; 2 if it is "/" and nothing else
//   x19 p  x20 folder  x21 name  x22 the length up to the name
vc_split:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x2
    mov x21, x3
    bl vc_cut
    cmp x1, #V_ROOT
    b.ls 7f
    mov x22, x1
1:  sub x9, x22, #1                 // it begins with a slash
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.eq 2f
    mov x22, x9
    b 1b
2:  add x9, x19, x22
    sub x10, x1, x22
    stp x9, x10, [x21]
    mov x0, x19
    mov x1, x22
    bl vc_cut
    stp x19, x1, [x20]
    ldp x9, x10, [x21]
    mov x0, #1
    cmp x10, #2
    b.ne 9f
    ldrb w11, [x9]
    ldrb w12, [x9, #1]
    cmp w11, #'.'
    b.ne 9f
    cmp w12, #'.'
    cset x0, ne
    b 9f
7:  mov x0, #2
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_whole(p, n, STR *out): from the root on. 0 or NOT_MINE
vc_whole:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
#ifdef OS_WIN
    cmp x1, #V_ROOT
    b.lo 1f
#endif
    cbz x1, 1f
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 1f
    bl vc_dup
    b 7f
1:  ADDR x0, vc_dot
    add x1, sp, #48
    bl SYM(path_real)
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    mov x2, x19
    mov x3, x20
    mov x4, x21
    bl SYM(path_join)
    cbz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- where the two files are

// vc_length(text) -> x0: the same, x1: its length: leaf
vc_length:
    mov x1, #0
1:  ldrb w9, [x0, x1]
    cbz w9, 2f
    add x1, x1, #1
    b 1b
2:  ret

// vc_env("NAME=") -> x0: its text, x1: its length; x0 = 0 if it isn't there, is empty, or isn't UTF-8 (env::var has an error then)
vc_env:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    bl SYM(env_find)
    cbz x0, 9f
    bl vc_length
    cbz x1, 8f
    stp x0, x1, [sp, #16]
    bl SYM(k_utf8)
    mov x9, x0
    ldp x0, x1, [sp, #16]
    cbnz x9, 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// vc_beside(VC, p, n, STR *out): a database's name as the settings have it, from BEADS_CACHE_DIR or the tracker's folder on. 0 or NOT_MINE
vc_beside:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x0, vc_env_cache
    bl vc_env
    cbnz x0, 1f
    add x9, x19, #(VC_SETUP + SU_DIR)
    ldp x0, x1, [x9]
1:  mov x2, x20
    mov x3, x21
    mov x4, x22
    bl SYM(path_join)
    cbz x0, 8f
    ldp x0, x1, [x22]
    mov x2, x22
    bl vc_whole
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_named(VC, STR *out): the database that --db or a setting names, from the root on. 1, 0 if none does, or NOT_MINE
vc_named:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbz x0, 1f
    bl vc_length
    mov x2, x20
    bl vc_whole
    b 2f
1:  mov x0, x20
    bl SYM(setup_db_setting)
    cbz x0, 9f
    ldp x1, x2, [x20]
    mov x0, x19
    mov x3, x20
    bl vc_beside
2:  cbnz x0, 9f
    mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_is_file(p, n, q, m, STR *out) -> 1 if p/q is a file, or a link to one, else 0. out: p/q
vc_is_file:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    str x4, [sp, #16]
    bl SYM(path_join)
    cbz x0, 9f
    ldr x0, [sp, #16]
    ldr x0, [x0]
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #32
    MODE w10, x9
    and w10, w10, #V_IFMT
    cmp w10, #V_IFREG
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// vc_jsonl(VC, STR *out): the JSONL file as `br` finds it (resolve_jsonl_path): BEADS_JSONL, metadata.json, beside the database that is named
// (normalize_db_override_path), in the tracker's folder. 0 or NOT_MINE
//   x19 VC  x20 out
#define VX_NAME 32         /* STR */
#define VX_FOLDER 48       /* STR: where it is looked for */
#define VX_HOME 64         /* STR: the tracker's folder */
vc_jsonl:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x0, vc_env_jsonl
    bl vc_env
    cbz x0, 1f
    stp x0, x1, [x20]
    stp x0, x1, [sp, #VX_NAME]
    add x0, sp, #VX_NAME
    bl SYM(text_trim)
    ldr x9, [sp, #(VX_NAME + 8)]
    cbnz x9, 7f                     // with the blanks around it
1:  add x9, x19, #(VC_SETUP + SU_DIR)
    ldp x0, x1, [x9]
    add x2, sp, #VX_HOME
    bl vc_whole
    cbnz x0, 9f
    // metadata.json
    add x9, x19, #(VC_SETUP + SU_JSONL)
    ldp x9, x10, [x9]
    cbz x9, 2f
    stp x9, x10, [sp, #VX_NAME]
    add x0, sp, #VX_NAME
    bl SYM(text_trim)
    ldr x9, [sp, #(VX_NAME + 8)]
    cbz x9, 2f
    add x9, x19, #(VC_SETUP + SU_JSONL)
    ldp x0, x1, [x9]
    ADDR x2, vc_issues
    mov x3, #vc_issues_len
    bl vc_same
    cbnz x0, 2f
    add x9, x19, #(VC_SETUP + SU_JSONL)
    ldp x2, x3, [x9]
    ldp x0, x1, [sp, #VX_HOME]
    mov x4, x20
    bl SYM(path_join)
    cbz x0, 8f
    ldp x0, x1, [x20]
    add x2, sp, #VX_FOLDER
    add x3, sp, #VX_NAME
    bl vc_split
    cmp x0, #1
    b.ne 7f
    ldp x0, x1, [sp, #VX_NAME]
    ADDR x2, vc_excluded
    bl vc_listed
    cbz x0, 7f
    // Beside the database
2:  mov x0, x19
    mov x1, x20
    bl vc_named
    tbnz x0, #63, 9f
    ldp x9, x10, [sp, #VX_HOME]
    stp x9, x10, [sp, #VX_FOLDER]
    cbz x0, 4f
    ldr x0, [x20]
    add x1, sp, #VX_NAME
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbnz x0, 3f
    ldp x0, x1, [sp, #VX_NAME]
    add x2, sp, #VX_FOLDER
    add x3, sp, #VX_NAME
    bl vc_split
    cmp x0, #2
    b.ne 4f
    ldp x9, x10, [sp, #VX_HOME]     // "/" has no folder: not looked for then
    stp x9, x10, [sp, #VX_FOLDER]
    b 5f
3:  ldp x0, x1, [x20]               // it isn't there: its folder may be
    add x2, sp, #VX_FOLDER
    add x3, sp, #VX_NAME
    bl vc_split
    cmp x0, #1
    b.ne 4f
    ldp x0, x1, [sp, #VX_FOLDER]
    add x2, sp, #VX_FOLDER
    bl vc_dup
    ldr x0, [sp, #VX_FOLDER]
    add x1, sp, #VX_NAME
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbnz x0, 4f
    ldp x9, x10, [sp, #VX_NAME]
    stp x9, x10, [sp, #VX_FOLDER]
4:  ldp x0, x1, [sp, #VX_FOLDER]
    ADDR x2, vc_issues
    mov x3, #vc_issues_len
    mov x4, x20
    bl vc_is_file
    cbnz x0, 7f
    ldp x0, x1, [sp, #VX_FOLDER]
    ADDR x2, vc_beads
    mov x3, #vc_beads_len
    mov x4, x20
    bl vc_is_file
    cbnz x0, 7f
5:  ldp x0, x1, [sp, #VX_FOLDER]
    ADDR x2, vc_issues
    mov x3, #vc_issues_len
    mov x4, x20
    bl SYM(path_join)
    cbz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// vc_is_folder(path) -> 1 if it is one, or a link to one, else 0
vc_is_folder:
    stp x29, x30, [sp, #-(16 + STAT_STRUCT)]!
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #16
    MODE w10, x9
    and w10, w10, #V_IFMT
    cmp w10, #V_IFDIR
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #(16 + STAT_STRUCT)
    ret

// ---- git

// vc_makes(folder) -> 1 if a file can be made there, else 0. It is gone at once, as the ones that `br` has there for what git says
//   x19 folder  x20 how often another name is tried  x21 the path
#define VM_RANDOM 40       /* u64 */
#define VM_NAME 48         /* .tmp and six letters */
#define VM_PATH 64         /* STR */
vc_makes:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldrb w9, [x0]                   // "" is the folder that we are in
    ADDR x10, vc_dot
    cmp w9, #0
    csel x19, x10, x0, eq
    mov x20, #8
#if !defined(OS_MAC) && !defined(OS_WIN)
    mov x0, x19
    NUMBER w1, (O_RDWR | O_CLOEXEC | V_TMPFILE)
    mov x2, #0600
    bl SYM(sys_open)
    tbz x0, #63, 6f
    cmn x0, #V_NOTSUP
    b.eq 1f
    cmn x0, #V_ISDIR
    b.eq 1f
    cmn x0, #E_NOENT
    b.ne 8f
#endif
1:  add x0, sp, #VM_RANDOM
    mov x1, #8
    bl SYM(sys_random)
    cbnz x0, 8f
    ADDR x9, vc_temp_name
    ldr w9, [x9]
    str w9, [sp, #VM_NAME]
    ldr x9, [sp, #VM_RANDOM]
    ADDR x10, vc_letters
    add x11, sp, #(VM_NAME + 4)
    mov x12, #6
2:  and x13, x9, #31
    ldrb w13, [x10, x13]
    strb w13, [x11], #1
    lsr x9, x9, #5
    subs x12, x12, #1
    b.ne 2b
    mov x0, x19
    mov x1, #0
3:  ldrb w9, [x19, x1]
    cbz w9, 4f
    add x1, x1, #1
    b 3b
4:  add x2, sp, #VM_NAME
    mov x3, #10
    add x4, sp, #VM_PATH
    bl SYM(path_join)
    cbz x0, 8f
    ldr x21, [sp, #VM_PATH]
    mov x0, x21
    NUMBER w1, (O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC)
    mov x2, #0600
    bl SYM(sys_open)
    tbz x0, #63, 5f
    cmn x0, #E_EXIST
    b.ne 8f
    subs x20, x20, #1
    b.ne 1b
    b 8f
5:  mov x20, x0
    mov x0, x21
    bl SYM(sys_unlink)
    mov x0, x20
6:  bl SYM(sys_close)
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// vc_temp(VC) -> 1 if there can be files for what git says, else 0
vc_temp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #VC_TEMP]
    cbnz x9, 3f
#ifdef OS_WIN
    ADDR x0, vc_env_tmp
    bl SYM(env_find)
    cbnz x0, 1f
    ADDR x0, vc_env_temp
    bl SYM(env_find)
    cbnz x0, 1f
    ADDR x0, vc_env_profile
    bl SYM(env_find)
    cbz x0, 2f
#else
    ADDR x0, vc_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 1f
#endif
#if defined(OS_WIN)
#elif defined(OS_MAC)
    mov x0, #1                      // the system names one, and that is always there
    b 2f
#else
    ADDR x0, vc_slash_tmp
#endif
1:  bl vc_makes
2:  mov x9, #2
    sub x9, x9, x0
    str x9, [x19, #VC_TEMP]
3:  cmp x9, #1
    cset x0, eq
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_vars(VC): git's variables. Ours, but for all that turns it to another place, or makes it ask
//   x19 VC  x20 ours  x21 where the next one goes  x22 for a question about settings: where the next one goes  x23 this one  x24 its name's length
vc_vars:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    bl SYM(log_given)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_ENVP]
    mov x9, #0
1:  ldr x10, [x20, x9, lsl #3]
    add x9, x9, #1
    cbnz x10, 1b
    add x9, x9, #SET_MOST
    lsl x21, x9, #3
    lsl x0, x9, #4
    bl SYM(arena_alloc)
    add x22, x0, x21
    mov x21, x0
    stp x21, x22, [x19, #VC_ENV]
    ADDR x9, vc_set
    mov x10, #0
2:  ldr x11, [x9, x10, lsl #3]
    str x11, [x21], #8
    cmp x10, #SET_ALWAYS
    b.hs 3f
    str x11, [x22], #8
3:  add x10, x10, #1
    cmp x10, #SET_MOST
    b.lo 2b
4:  ldr x23, [x20], #8
    cbz x23, 9f
    ldrb w9, [x23]
    cbz w9, 4b
    mov x24, #0                     // a name may begin with "="
5:  add x24, x24, #1
    ldrb w9, [x23, x24]
    cbz w9, 4b
    cmp w9, #'='
    b.ne 5b
    mov x0, x23
    mov x1, x24
    bl vc_is_gits
    cbnz x0, 6f
    mov x0, x23
    mov x1, x24
    ADDR x2, vc_replaced
    bl vc_listed
    cbnz x0, 4b
    str x23, [x21], #8
    str x23, [x22], #8
    b 4b
6:  mov x0, x23
    mov x1, x24
    ADDR x2, vc_scopes
    bl vc_listed
    cbz x0, 4b
    str x23, [x22], #8
    b 4b
9:  str xzr, [x21]
    str xzr, [x22]
    bl SYM(log_hidden)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_is_gits(p, n) -> 1 if a variable of this name isn't given to git, else 0: GIT_.. and those in vc_removed, whichever letters are large
#define GITS_ROOM 32       /* more than any of the names has */
vc_is_gits:
    stp x29, x30, [sp, #-(16 + GITS_ROOM)]!
    mov x29, sp
    mov x9, #0
    add x10, sp, #16
1:  cmp x9, x1
    b.hs 2f
    cmp x9, #GITS_ROOM
    b.hs 2f
    ldrb w11, [x0, x9]
    sub w12, w11, #'a'
    sub w13, w11, #32
    cmp w12, #26
    csel w11, w13, w11, lo
    strb w11, [x10, x9]
    add x9, x9, #1
    b 1b
2:  str x1, [sp, #(16 + GITS_ROOM - 8)]
    mov x0, x10
    mov x1, x9
    ADDR x2, vc_git_begin
    mov x3, #vc_git_begin_len
    bl vc_begins
    cbnz x0, 9f
    ldr x1, [sp, #(16 + GITS_ROOM - 8)]
    add x0, sp, #16
    ADDR x2, vc_removed
    bl vc_listed
9:  ldp x29, x30, [sp], #(16 + GITS_ROOM)
    ret

// vc_probe(VC, words, name, setting): git with these words, up to a 0, and one more, unless that is 0. setting: 1 if it is asked about one, and
// then it reads the caller's own files. -> 0 it ran: VC_STATUS and VC_SAID; 1 it didn't, and VC_REASON is why; or NOT_MINE
//   x19 VC  x20 words  x21 name  x22 setting  x23 RUN  x24 how long it may take
vc_probe:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x23, x19, #VC_RUN
    bl vc_left
    cbz x0, 5f
    mov x24, x0
    mov x0, x19
    bl vc_temp
    cbz x0, 6f
    ldr x9, [x19, #VC_ENV]
    cbnz x9, 1f
    mov x0, x19
    bl vc_vars
1:  mov x0, #((BASE_WORDS + WORDS_MOST) * 8)
    bl SYM(arena_alloc)
    str x0, [x23, #RUN_ARGV]
    ADDR x9, vc_base
    mov x10, #BASE_WORDS
    mov x11, #BASE_SETTINGS
    cmp x22, #0
    csel x10, x10, x11, eq
2:  ldr x11, [x9], #8
    str x11, [x0], #8
    subs x10, x10, #1
    b.ne 2b
3:  ldr x11, [x20], #8
    cbz x11, 4f
    str x11, [x0], #8
    b 3b
4:  stp x21, xzr, [x0]              // the name, or the end
    ADDR x9, vg_git
    str x9, [x23, #RUN_NAME]
    add x9, x19, #VC_ENV
    ldr x9, [x9, x22, lsl #3]
    str x9, [x23, #RUN_ENVP]
    ldr x9, [x19, #VC_AT]
    str x9, [x23, #RUN_FOLDER]
    mov w9, #RUN_NOTHING
    mov w10, #RUN_READ
    str w9, [x23, #RUN_IN]
    str w10, [x23, #RUN_OUT]
    str w10, [x23, #RUN_ERR]
    str x24, [x23, #RUN_LIMIT]
    mov x0, x23
    bl SYM(run_program)
    tbnz x0, #63, 9f
    cmp x0, #1
    b.hi 5f
    b.eq 7f
    mov x0, x19
    bl vc_left
    cbz x0, 5f
    ldp x9, x10, [x23, #RUN_SAID]
    stp x9, x10, [x19, #VC_SAID]
    ldr x11, [x23, #(RUN_COMPLAINED + 8)]
    mov x12, #SAYS_MOST
    cmp x10, x12
    ccmp x11, x12, #2, ls
    b.hi 8f
    ldr x9, [x23, #RUN_STATUS]
    mov x10, #256
    cmp x9, #0
    csel x9, x10, x9, lt
    str x9, [x19, #VC_STATUS]
    mov x0, #0
    b 9f
5:  KEEP VC_REASON, vr_timed_out
    b 85f
6:  KEEP VC_REASON, vr_failed
    b 85f
7:  ldr x9, [x23, #RUN_WHY]
    cmp x9, #E_NOENT
    b.ne 6b
    KEEP VC_REASON, vr_no_git
    b 85f
8:  KEEP VC_REASON, vr_limit
85: mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_fails(VC) -> 1: a probe that makes no sense
vc_fails:
    ADDR x9, vr_failed
    mov x10, #vr_failed_len
    stp x9, x10, [x0, #VC_REASON]
    mov x0, #1
    ret

// vc_repository(VC): is VC_AT in a checkout? 0, 1 with VC_REASON, or NOT_MINE
//   x19 VC  x20 the length up to which .git is looked for  x21 a copy of the path, with room for the name
vc_repository:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x1, vq_inside
    mov x2, #0
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldp x0, x1, [x19, #VC_SAID]
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 2f
    bl vc_trim
    mov x20, x0
    mov x21, x1
    ADDR x2, vt_true
    mov x3, #vt_true_len
    bl vc_same
    cbz x0, 1f
    mov x0, #0
    b 9f
1:  mov x0, x20
    mov x1, x21
    ADDR x2, vt_false
    mov x3, #vt_false_len
    bl vc_same
    cbnz x0, 7f
    b 8f
    // It said no: is there a .git at all, here or above?
2:  ldr x20, [x19, #(VC_WHERE + 8)]
    add x0, x20, #8
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x19, #VC_WHERE]
    mov x10, #0
3:  ldrb w11, [x9, x10]
    strb w11, [x21, x10]
    add x10, x10, #1
    cmp x10, x20
    b.lo 3b
4:  add x9, x21, x20                // "/.git" behind it, and only ".git" behind "/"
    mov w10, #'/'
    ldrb w11, [x9, #-1]
#ifdef OS_WIN
    CMP_SEP w11
#else
    cmp w11, w10
#endif
    b.eq 5f
    strb w10, [x9], #1
5:  ADDR x10, vc_dot_git
    ldr w10, [x10]
    str w10, [x9]
    strb wzr, [x9, #4]
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 8f
#ifdef OS_WIN
    cmp x20, #V_ROOT_SLASH
#else
    cmp x20, #1
#endif
    b.ls 7f
6:  sub x20, x20, #1                // the folder above
    ldrb w9, [x21, x20]
    CMP_SEP w9
    b.ne 6b
    cmp x20, #0
    cinc x20, x20, eq
    b 4b
7:  KEEP VC_REASON, vr_no_repository
    mov x0, #1
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// vc_object_format(VC): VC_OID. 0, 1 or NOT_MINE
vc_object_format:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x1, vq_format
    mov x2, #0
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 8f
    ldp x0, x1, [x19, #VC_SAID]
    bl vc_trim
    mov x20, x0
    mov x21, x1
    ADDR x2, vt_sha1
    mov x3, #vt_sha1_len
    bl vc_same
    mov x9, #40
    cbnz x0, 1f
    mov x0, x20
    mov x1, x21
    ADDR x2, vt_sha256
    mov x3, #vt_sha256_len
    bl vc_same
    mov x9, #64
    cbz x0, 8f
1:  str x9, [x19, #VC_OID]
    mov x0, #0
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_records(p, n) -> how many texts with a NUL behind them these are; 0 if the last one has none: leaf
vc_records:
    mov x9, #0
    cbz x1, 9f
    add x10, x0, x1
    ldrb w11, [x10, #-1]
    cbnz w11, 9f
1:  ldrb w11, [x0], #1
    cmp w11, #0
    cinc x9, x9, eq
    cmp x0, x10
    b.lo 1b
9:  mov x0, x9
    ret

// vc_until(p, end, byte) -> the length up to this byte, or up to the end: leaf
vc_until:
    mov x9, x0
1:  cmp x9, x1
    b.hs 2f
    ldrb w10, [x9]
    cmp w10, w2
    b.eq 2f
    add x9, x9, #1
    b 1b
2:  sub x0, x9, x0
    ret

// vc_record(VC, p, n, ID *): "MODE TYPE NAME<tab>PATH" with ID_STAGE -1, or else "MODE NAME STAGE<tab>PATH". -> 1, or 0 if it isn't one
//   x19 VC  x20 where this part begins  x21 the tab  x22 ID
vc_record:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x22, x3
    add x21, x1, x2
    mov x0, x1
    mov x1, x21
    mov w2, #9
    bl vc_until
    add x9, x20, x0
    add x10, x9, #1                 // the tab has to be there, and something behind it
    cmp x10, x21
    b.hs 8f
    mov x21, x9
    // The mode
    cmp x0, #6
    b.lo 8f
    mov x9, #0
1:  ldrb w10, [x20, x9]
    sub w10, w10, #'0'
    cmp w10, #7
    b.hi 8f
    add x9, x9, #1
    cmp x9, #6
    b.lo 1b
    stp x20, x9, [x22, #ID_MODE]
    add x20, x20, x9
    cmp x20, x21
    b.hs 8f
    ldrb w9, [x20], #1
    cmp w9, #' '
    b.ne 8f
    ldr x9, [x22, #ID_STAGE]
    tbz x9, #63, 3f
    // The type
    mov x0, x20
    mov x1, x21
    mov w2, #' '
    bl vc_until
    stp x20, x0, [x22, #ID_TYPE]
    add x20, x20, x0
    cmp x20, x21
    b.hs 8f
    add x20, x20, #1
    ldp x0, x1, [x22, #ID_TYPE]
    ADDR x2, vt_blob
    mov x3, #vt_blob_len
    bl vc_same
    cbnz x0, 2f
    ldp x0, x1, [x22, #ID_TYPE]
    ADDR x2, vt_tree
    mov x3, #vt_tree_len
    bl vc_same
    cbnz x0, 2f
    ldp x0, x1, [x22, #ID_TYPE]
    ADDR x2, vt_commit
    mov x3, #vt_commit_len
    bl vc_same
    cbz x0, 9f
2:  mov x0, x20
    sub x1, x21, x20
    ldr x2, [x19, #VC_OID]
    bl vc_name
    cbz x0, 9f
    ldr x9, [x19, #VC_OID]
    stp x20, x9, [x22, #ID_NAME]
    b 9f
    // The type that this mode has
3:  ADDR x9, vc_modes
    mov x10, #0
4:  mov x11, #0
5:  ldrb w12, [x9, x11]
    ldr x13, [x22, #ID_MODE]
    ldrb w13, [x13, x11]
    cmp w12, w13
    b.ne 6f
    add x11, x11, #1
    cmp x11, #6
    b.lo 5b
    ADDR x11, vt_blob
    mov x12, #vt_blob_len
    ADDR x13, vt_commit
    mov x14, #vt_commit_len
    cmp x10, #3
    csel x11, x13, x11, eq
    csel x12, x14, x12, eq
    stp x11, x12, [x22, #ID_TYPE]
    b 7f
6:  add x9, x9, #6
    add x10, x10, #1
    cmp x10, #4
    b.lo 4b
    b 8f
7:  ldr x2, [x19, #VC_OID]
    add x9, x20, x2
    add x10, x9, #2                 // a blank, one digit, and then the tab
    cmp x10, x21
    b.ne 8f
    ldrb w10, [x9]
    cmp w10, #' '
    b.ne 8f
    ldrb w10, [x9, #1]
    sub w10, w10, #'0'
    cmp w10, #3
    b.hi 8f
    str x10, [x22, #ID_STAGE]
    stp x20, x2, [x22, #ID_NAME]
    mov x0, x20
    mov x1, x2
    bl vc_name
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_name(p, n, digits) -> 1 if this is the name of an object, else 0. Its letters become small ones, there: leaf
vc_name:
    cmp x1, x2
    b.ne 8f
    mov x9, #0
1:  ldrb w10, [x0, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.lo 2f
    orr w10, w10, #32
    sub w11, w10, #'a'
    cmp w11, #6
    b.hs 8f
    strb w10, [x0, x9]
2:  add x9, x9, #1
    cmp x9, x1
    b.lo 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// vc_head(VC): VC_HEAD, what the last commit has there. 0, 1 or NOT_MINE
vc_head:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x1, vq_head
    mov x2, #0
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbz x9, 2f
    cmp x9, #1
    b.ne 8f
    // No commit yet: then HEAD has to name a branch
    mov x0, x19
    ADDR x1, vq_symbolic
    mov x2, #0
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 8f
    ldp x0, x1, [x19, #VC_SAID]
    bl vc_trim
    mov x9, #vt_heads_len
    cmp x1, x9
    b.ls 8f
    ADDR x2, vt_heads
    mov x3, #vt_heads_len
    bl vc_begins
    cbz x0, 8f
    mov x0, #0
    b 9f
2:  mov x0, x19
    ADDR x1, vq_tree
    ldr x2, [x19, #VC_NAME]
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 8f
    ldp x0, x1, [x19, #VC_SAID]
    cbnz x1, 3f
    mov x0, #0
    b 9f
3:  bl vc_records
    cmp x0, #1
    b.ne 8f
    mov x0, #ID_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x9, #-1
    str x9, [x20, #ID_STAGE]
    mov x0, x19
    ldp x1, x2, [x19, #VC_SAID]
    sub x2, x2, #1
    mov x3, x20
    bl vc_record
    cbz x0, 8f
    str x20, [x19, #VC_HEAD]
    mov x0, #0
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_index(VC): VC_INDEX, or VC_STAGES. 0, 1 or NOT_MINE
//   x19 VC  x20 this record  x21 behind the last one  x22 ID  x23 ID[4], by their stage
vc_index:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ADDR x1, vq_index
    ldr x2, [x19, #VC_NAME]
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 8f
    ldp x0, x1, [x19, #VC_SAID]
    cbz x1, 7f
    mov x20, x0
    add x21, x0, x1
    bl vc_records
    cbz x0, 8f
    mov x0, #(5 * ID_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x0, #ID_SIZE
1:  mov x0, x20
    mov x1, x21
    mov w2, #0
    bl vc_until
    mov x2, x0
    mov x1, x20
    add x20, x20, x0
    add x20, x20, #1
    str xzr, [x22, #ID_STAGE]
    mov x0, x19
    mov x3, x22
    bl vc_record
    cbz x0, 8f
    ldr x9, [x22, #ID_STAGE]
    ldr x10, [x23, #ID_MODE]        // whole, or in stages, not both, and each once
    cbnz x10, 8f
    ldr x11, [x19, #VC_NSTAGES]
    add x12, x11, #1
    cbz x9, 2f
    str x12, [x19, #VC_NSTAGES]
    b 3f
2:  cbnz x11, 8f
3:  add x10, x23, x9, lsl #6
    ldr x11, [x10, #ID_MODE]
    cbnz x11, 8f
    mov x11, #0
4:  add x14, x22, x11
    ldp x12, x13, [x14]
    add x14, x10, x11
    stp x12, x13, [x14]
    add x11, x11, #16
    cmp x11, #ID_SIZE
    b.lo 4b
    cmp x20, x21
    b.lo 1b
    ldr x9, [x23, #ID_MODE]
    cbz x9, 5f
    str x23, [x19, #VC_INDEX]
    b 7f
5:  add x9, x23, #ID_SIZE           // stages 1 to 3, those that are there
    mov x10, x9
    mov x11, #3
51: ldr x12, [x9, #ID_MODE]
    cbz x12, 53f
    cmp x9, x10
    b.eq 525f
    mov x12, #0
52: add x15, x9, x12
    ldp x13, x14, [x15]
    add x15, x10, x12
    stp x13, x14, [x15]
    add x12, x12, #16
    cmp x12, #ID_SIZE
    b.lo 52b
525: add x10, x10, #ID_SIZE
53: add x9, x9, #ID_SIZE
    subs x11, x11, #1
    b.ne 51b
    add x9, x23, #ID_SIZE
    str x9, [x19, #VC_STAGES]
7:  mov x0, #0
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_setting(VC, words) -> x0 0, x1 1 if it is set, and VC_TMP what it says in small letters; 1 or NOT_MINE as vc_probe
vc_setting:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x2, #0
    mov x3, #1
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    mov x1, #0
    cmp x9, #1
    b.eq 9f
    cbnz x9, 8f
    ldp x0, x1, [x19, #VC_SAID]
    bl vc_trim
    stp x0, x1, [x19, #VC_TMP]
    mov x9, #0
1:  cmp x9, x1
    b.hs 2f
    ldrb w10, [x0, x9]
    sub w11, w10, #'A'
    add w12, w10, #32
    cmp w11, #26
    csel w10, w12, w10, lo
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  mov x0, #0
    mov x1, #1
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_transforms(VC) -> x0 0, and x1 1 if git changes this file on its way in or out; 1 or NOT_MINE
//   x19 VC  x20 the text  x21 behind the last  x22 which of three it is  x23 whether it changes it
vc_transforms:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ADDR x1, vq_key_attributes
    bl vc_setting
    cbnz x0, 9f
    cbz x1, 1f
    ldr x9, [x19, #(VC_TMP + 8)]
    cbnz x9, 7f
1:  mov x0, x19
    ADDR x1, vq_key_autocrlf
    bl vc_setting
    cbnz x0, 9f
    cbz x1, 2f
    ldp x0, x1, [x19, #VC_TMP]
    ADDR x2, vc_no
    bl vc_listed
    cbz x0, 7f
2:  mov x0, x19
    ADDR x1, vq_attributes
    ldr x2, [x19, #VC_NAME]
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 8f
    ldp x20, x21, [x19, #VC_SAID]
    mov x0, x20
    mov x1, x21
    add x21, x20, x21
    bl vc_records
    cbz x0, 8f
    mov x9, #3
    udiv x10, x0, x9
    msub x9, x10, x9, x0
    cbnz x9, 8f
    mov x22, #0
    mov x23, #0
3:  mov x0, x20
    mov x1, x21
    mov w2, #0
    bl vc_until
    mov x1, x0
    mov x0, x20
    add x20, x20, x1
    add x20, x20, #1
    add x22, x22, #1
    cmp x22, #3
    b.eq 4f
    cbz x1, 8f
    b 3b
4:  mov x22, #0
    stp x0, x1, [x19, #VC_TMP]
    ADDR x2, vt_unspecified
    mov x3, #vt_unspecified_len
    bl vc_same
    cbnz x0, 5f
    ldp x0, x1, [x19, #VC_TMP]
    ADDR x2, vt_unset
    mov x3, #vt_unset_len
    bl vc_same
    cbnz x0, 5f
    mov x23, #1
5:  cmp x20, x21
    b.lo 3b
    mov x0, #0
    mov x1, x23
    b 9f
7:  mov x0, #0
    mov x1, #1
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_worktree(VC): VC_STATE, VC_CLEAN and VC_WHY. 0, 1 with VC_REASON, or NOT_MINE
vc_worktree:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #VC_NSTAGES]
    cbz x9, 1f
    mov x20, #VS_UNMERGED
    KEEP VC_WHY, vw_unmerged
    b 75f
1:  ldr x20, [x19, #VC_INDEX]
    ldr x9, [x19, #VC_FILE]
    cbnz x9, 2f
    mov x10, #1
    mov x9, #VS_DELETED
    cbnz x20, 8f
    mov x10, #2
    mov x9, #VS_ABSENT
    b 8f
2:  cbnz x20, 4f
    // Not in the index: is it ignored?
    mov x0, x19
    ADDR x1, vq_ignored
    ldr x2, [x19, #VC_NAME]
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 6f
    ldp x0, x1, [x19, #VC_SAID]
    mov x10, #1
    mov x9, #VS_UNTRACKED
    cbz x1, 8f
    cmp x1, #1                      // one name
    b.eq 6f
    bl vc_records
    cmp x0, #1
    b.ne 6f
    mov x10, #1
    mov x9, #VS_IGNORED
    b 8f
    // In the index: may git's name for it be compared with this content?
4:  mov x0, x19
    ADDR x1, vq_flags
    ldr x2, [x19, #VC_NAME]
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 6f
    ldp x0, x1, [x19, #VC_SAID]
    bl vc_records
    cmp x0, #1
    b.ne 6f
    ldp x0, x1, [x19, #VC_SAID]
    cmp x1, #4
    b.lo 6f
    ldrb w9, [x0, #1]
    cmp w9, #' '
    b.ne 6f
    ldrb w9, [x0]
    cmp w9, #'S'
    b.eq 41f
    sub w9, w9, #'a'
    cmp w9, #26
    b.hs 42f
41: KEEP VC_WHY, vw_flags
    b 7f
42: mov x0, x19
    bl vc_transforms
    cbnz x0, 9f
    cbz x1, 43f
    KEEP VC_WHY, vw_transform
    b 7f
43: ldr x9, [x20, #ID_MODE]         // 100644 or 100755
    ldrb w10, [x9, #3]
    ldrb w11, [x9, #1]
    cmp w11, #'0'
    b.ne 44f
    cmp w10, #'6'
    b.eq 5f
    cmp w10, #'7'
    b.eq 5f
44: KEEP VC_WHY, vw_mode
    b 7f
5:  mov x0, x19
    ADDR x1, vq_key_filemode
    bl vc_setting
    cbnz x0, 9f
    cbz x1, 51f
    ldp x0, x1, [x19, #VC_TMP]
    ADDR x2, vc_yes
    bl vc_listed
    cbnz x0, 51f
    ldp x0, x1, [x19, #VC_TMP]
    ADDR x2, vc_no
    bl vc_listed
    cbz x0, 6f
    mov x10, #1                     // modes don't count here
    b 55f
#ifdef OS_WIN
51: ldr x9, [x20, #ID_MODE]
    ldrb w9, [x9, #3]
    mov x10, #1
    cmp w9, #'6'
    b.eq 55f
    KEEP VC_WHY, vw_no_mode
    b 7f
#else
51: mov x0, #AT_FDCWD
    ldr x1, [x19, #VC_PATH]
    add x2, x19, #VC_STAT_NOW
    bl SYM(sys_statat)
    tbz x0, #63, 52f
    KEEP VC_WHY, vw_metadata
    b 7f
52: add x9, x19, #VC_STAT_NOW
    add x11, x19, #VC_STAT
    MODE w10, x9
    and w12, w10, #V_IFMT
    cmp w12, #V_IFREG
    b.ne 53f
#ifdef OS_MAC
    ldr w12, [x9]
    ldr w13, [x11]
#else
    ldr x12, [x9]
    ldr x13, [x11]
#endif
    cmp x12, x13
    b.ne 53f
    ldr x12, [x9, #STAT_INO_OFF]
    ldr x13, [x11, #STAT_INO_OFF]
    cmp x12, x13
    b.eq 54f
53: KEEP VC_WHY, vw_changed
    b 7f
54: mov w12, #0111
    ands w10, w10, w12
    mov w11, #'6'
    mov w12, #'7'
    csel w11, w11, w12, eq
    ldr x9, [x20, #ID_MODE]
    ldrb w9, [x9, #3]
    cmp w9, w11
    cset x10, eq
#endif
55: cbz x10, 57f
    ldp x0, x1, [x19, #VC_BLOB]
    ldp x2, x3, [x20, #ID_NAME]
    bl vc_same
    cbz x0, 57f
    mov x10, #2
    mov x9, #VS_CLEAN
    b 8f
57: mov x10, #1
    mov x9, #VS_MODIFIED
    b 8f
6:  mov x0, x19
    bl vc_fails
    b 9f
7:  mov x20, #VS_UNKNOWN
75: mov x9, x20
    mov x10, #0
8:  str x9, [x19, #VC_STATE]
    str x10, [x19, #VC_CLEAN]
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- The export

// vc_config_says(VC, before, its length, after, its length): br's error about the file, which it calls by the SHA-256 of its path. -> the status
//   x19 VC  x20 after  x21 its length  x22 where the text began
vc_config_says:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x3
    mov x21, x4
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    mov x0, x1
    mov x1, x2
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #VC_PATH]
    ADDR x2, vc_external_path
    mov x3, #vc_external_path_len
    add x4, sp, #48
    bl vc_hashed
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// vc_walk_failed(VC, -errno): the way to the file, or the file, can't be opened. -> the status, or NOT_MINE
vc_walk_failed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    add x1, sp, #32
    bl SYM(error_os)
    cbnz x0, 8f
    ADDR x0, ve_walk_end            // ": " and what the system says
    mov x1, #ve_walk_end_len
    ldp x2, x3, [sp, #32]
    add x4, sp, #32
    bl vc_both
    ldp x3, x4, [sp, #32]
    mov x0, x19
    ADDR x1, ve_walk
    mov x2, #ve_walk_len
    bl vc_config_says
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_both(p, n, q, m, STR *out): one behind the other
vc_both:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x0, x1, x3
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x9, x20, x22
    stp x0, x9, [x23]
    cbz x20, 2f
1:  ldrb w9, [x19], #1
    strb w9, [x0], #1
    subs x20, x20, #1
    b.ne 1b
2:  cbz x22, 4f
3:  ldrb w9, [x21], #1
    strb w9, [x0], #1
    subs x22, x22, #1
    b.ne 3b
4:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_read(VC): the file, by a way without links, as `br` opens it: VC_FILE, VC_STAT, VC_LATE. 0, a status after br's error, or NOT_MINE
//   x19 VC  x20 the open file  x21 its size  x22 where it goes  x23 how much of it is there
vc_read:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
#ifdef OS_MAC
    // Here it opens each folder on the way to read it. (On Linux it only walks through them, which opening the file does as well.)
    mov x20, #1
1:  ldp x0, x1, [x19, #VC_WHERE]
    cmp x20, x1
    b.hi 3f
2:  cmp x20, x1
    b.eq 25f
    ldrb w9, [x0, x20]
    cmp w9, #'/'
    b.eq 25f
    add x20, x20, #1
    b 2b
25: mov x1, x20
    add x2, x19, #VC_TMP
    bl vc_dup
    ldr x0, [x19, #VC_TMP]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    bl SYM(sys_close)
    add x20, x20, #1
    b 1b
3:
#endif
    ldr x0, [x19, #VC_PATH]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_NOENT
    b.eq 6f
    cmn x0, #V_LOOP
    b.ne 4f
    mov x0, x19
    ADDR x1, ve_leaf
    mov x2, #ve_leaf_len
    ADDR x3, ve_leaf_end
    mov x4, #ve_leaf_end_len
    bl vc_config_says
    b 9f
4:  tbnz x0, #63, 7f
    mov x20, x0
    add x1, x19, #VC_STAT
    bl SYM(sys_fstat)
    cbnz x0, 78f
    add x9, x19, #VC_STAT
    MODE w10, x9
    and w10, w10, #V_IFMT
    cmp w10, #V_IFREG
    b.eq 5f
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x19
    ADDR x1, ve_kind
    mov x2, #ve_kind_len
    ADDR x3, ve_kind_end
    mov x4, #ve_kind_end_len
    bl vc_config_says
    b 9f
5:  // `br` keeps a copy of it, beside it or where all such files go: one of the two has to work
    mov x0, x19
    bl vc_temp
    cbnz x0, 51f
    ldr x0, [x19, #VC_WHERE]
    bl vc_makes
    cbz x0, 78f
51: ldr x21, [x19, #(VC_STAT + STAT_SIZE_OFF)]
    add x0, x21, #(ROOM_BEFORE + 1)
    bl SYM(arena_alloc)
    add x22, x0, #ROOM_BEFORE
    mov x23, #0
52: mov x0, x20
    add x1, x22, x23
    sub x2, x21, x23
    add x2, x2, #1                  // one more than there is: it must not grow now
    bl SYM(sys_read)
    tbnz x0, #63, 78f
    cbz x0, 53f
    add x23, x23, x0
    cmp x23, x21
    b.ls 52b
    b 78f
53: cmp x23, x21
    b.ne 78f
    stp x22, x21, [x19, #VC_FILE]
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x19
    bl vc_left
    cmp x0, #0
    cset x9, eq
    str x9, [x19, #VC_LATE]
6:  mov x0, #0
    b 9f
7:  cmn x0, #V_LOOP
    b.eq 8f
    cmn x0, #E_NOTDIR
    b.eq 8f
    mov x1, x0
    mov x0, x19
    bl vc_walk_failed
    b 9f
78: mov x0, x20
    bl SYM(sys_close)
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_blob(VC): VC_BLOB, git's name for the content: the hash of "blob SIZE", a 0, and the content. And VC_HASH
//   x19 VC  x20 the content  x21 its length  x22 where the head begins
vc_blob:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x19, #VC_FILE]
    mov x0, x20
    mov x1, x21
    add x2, x19, #VC_HASH
    bl vc_hex
    sub x22, x20, #1
    strb wzr, [x22]
    mov x9, x21
    mov x10, #10
1:  udiv x11, x9, x10
    msub x12, x11, x10, x9
    add w12, w12, #'0'
    strb w12, [x22, #-1]!
    mov x9, x11
    cbnz x9, 1b
    mov x12, #vt_blob_head_len
    sub x22, x22, x12
    ADDR x9, vt_blob_head
    mov x10, #0
2:  ldrb w11, [x9, x10]
    strb w11, [x22, x10]
    add x10, x10, #1
    cmp x10, x12
    b.lo 2b
    mov x0, x22
    sub x1, x20, x22
    add x1, x1, x21
    ldr x9, [x19, #VC_OID]
    cmp x9, #40
    b.eq 3f
    add x2, x19, #VC_BLOB
    bl vc_hex
    b 9f
3:  add x2, sp, #48                 // the 20 bytes, and 12 that don't count
    bl SYM(sha1)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #40
    stp x0, x9, [x19, #VC_BLOB]
    mov x1, x0
    add x0, sp, #48
    bl SYM(hex32)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// vc_target(VC): VC_WHERE, VC_PATH, VC_NAME, VC_HERE, VC_EXTERNAL and VC_LABEL. 0, a status after br's error, or NOT_MINE
//   x19 VC  x20 the text of an error
#define VT_WHOLE VC_TMP
#define VT_FOLDER (VC_TMP + 16)
#define VT_REST (VC_TMP + 32)
#define VT_ROOT (VC_TMP + 48)
vc_target:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x0, x19, #VC_LINE
    mov w1, #OPT_JSONL
    bl SYM(line_value)
    cbz x0, 1f
    bl vc_length
    b 2f
1:  mov x0, x19
    add x1, x19, #VT_WHOLE
    bl vc_jsonl
    cbnz x0, 99f
    ldp x0, x1, [x19, #VT_WHOLE]
2:  add x2, x19, #VT_WHOLE
    bl vc_whole
    cbnz x0, 99f
    ldp x0, x1, [x19, #VT_WHOLE]
    bl vc_has_git
    cbnz x0, 81f
    ldp x0, x1, [x19, #VT_WHOLE]
    add x2, x19, #VT_FOLDER
    add x3, x19, #VC_NAME
    bl vc_split
    cmp x0, #1
    b.ne 82f
    ldp x0, x1, [x19, #VC_NAME]
    mov x9, #vc_jsonl_end_len       // .jsonl alone is a name without an extension
    cmp x1, x9
    b.ls 82f
    ADDR x2, vc_jsonl_end
    mov x3, #vc_jsonl_end_len
    bl vc_ends
    cbz x0, 82f
    ldp x0, x1, [x19, #VC_NAME]
    add x2, x19, #VC_NAME
    bl vc_dup
    ldp x0, x1, [x19, #VT_FOLDER]
    add x2, x19, #VC_WHERE
    bl vc_dup
    ldr x0, [x19, #VC_WHERE]
    bl vc_is_folder
    str x0, [x19, #VC_HERE]
    cbz x0, 4f
    ldr x0, [x19, #VC_WHERE]
    add x1, x19, #VC_WHERE
    bl SYM(path_real)
    tbnz x0, #63, 99f
    cbnz x0, 83f
4:  ldr x9, [x19, #VC_WHERE]
    str x9, [x19, #VC_AT]
    ldp x0, x1, [x19, #VC_WHERE]
    ldp x2, x3, [x19, #VC_NAME]
    add x4, x19, #VC_PATH
    bl SYM(path_join)
    cbz x0, 98f
    ldp x0, x1, [x19, #VC_PATH]
    bl vc_has_git
    cbnz x0, 81f
    // Is it in the tracker's folder?
    ldp x0, x1, [x19, #VC_PATH]
    ldp x2, x3, [x19, #VC_BEADS]
    bl vc_below
    cbnz x0, 5f
    mov x9, #1
    str x9, [x19, #VC_EXTERNAL]
    add x0, x19, #VC_LINE
    mov w1, #OPT_ALLOW_EXTERNAL_JSONL
    bl SYM(line_flag)
    cbz x0, 84f
    ldp x0, x1, [x19, #VC_PATH]
    ADDR x2, vc_external_jsonl
    mov x3, #vc_external_jsonl_len
    add x4, x19, #VC_LABEL
    bl vc_hashed
    b 7f
5:  ldp x0, x1, [x19, #VC_BEADS]    // its path from the folder on that the tracker is in
    add x2, x19, #VT_ROOT
    add x3, x19, #VT_REST
    bl vc_split
    cmp x0, #2
    b.eq 98f
    ldp x0, x1, [x19, #VC_PATH]
    ldp x2, x3, [x19, #VT_ROOT]
    bl vc_below
    cbz x0, 98f
    stp x1, x2, [x19, #VC_LABEL]
    mov x0, x1
    mov x1, x2
    bl SYM(k_utf8)
    cbz x0, 6f
#ifndef OS_WIN
    ldr x9, [x19, #VC_HERE]         // a path that isn't there can have "//" and "/." in it
    cbnz x9, 7f
#endif
    mov x0, x19
    bl vc_plain_label
    b 7f
6:  ldp x0, x1, [x19, #VC_LABEL]
    ADDR x2, vc_workspace_jsonl
    mov x3, #vc_workspace_jsonl_len
    add x4, x19, #VC_LABEL
    bl vc_hashed
7:  mov x0, #0
    b 99f
81: ADDR x1, ve_inside
    mov x2, #ve_inside_len
    b 85f
82: ADDR x1, ve_extension
    mov x2, #ve_extension_len
    b 85f
83: ADDR x1, ve_folder
    mov x2, #ve_folder_len
    b 85f
84: ADDR x1, ve_external
    mov x2, #ve_external_len
85: ADDR x0, vc_jsonl_field
    bl SYM(error_validation)
    b 99f
98: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_plain_label(VC): VC_LABEL with one slash between its components, and no "."
//   x19 VC  x20 what is left  x21 its end  x22 the new text  x23 its length
vc_plain_label:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #VC_LABEL]
    add x0, x21, #1
    add x21, x20, x21
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
1:  mov x0, x20
    mov x1, x21
    bl vc_part
    cbz x0, 4f
    mov x20, x2
    cbz x23, 2f
    mov w9, #'/'
    strb w9, [x22, x23]
    add x23, x23, #1
2:  mov x9, #0
3:  ldrb w10, [x0, x9]
    strb w10, [x22, x23]
    add x23, x23, #1
    add x9, x9, #1
    cmp x9, x1
    b.lo 3b
    b 1b
4:  stp x22, x23, [x19, #VC_LABEL]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_is_quiet() -> 1 if nothing is to be said, unless something is wrong
vc_is_quiet:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x10, #(F_JSON | F_QUIET)
    and x9, x9, x10
    cmp x9, #F_QUIET
    cset x0, eq
    ret

// vc_export(VC) -> a status, or NOT_MINE
vc_export:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #VC_SETUP
    bl SYM(setup_settings)
    tbnz x0, #63, 9f
    cbnz x0, 8f                     // its settings can't be read: main.S has br's error
    ldr x0, [x19, #(VC_SETUP + SU_DIR)]
    add x1, x19, #VC_BEADS
    bl SYM(path_real)
    cbnz x0, 8f
    mov x0, x19
    bl vc_target
    cbnz x0, 9f
    ldr x9, [x19, #VC_HERE]
    cbz x9, 1f
    mov x0, x19
    bl vc_read
    cbnz x0, 9f
1:  bl vc_is_quiet
    cbnz x0, 7f
    mov x0, x19
    bl vc_look
    tbnz x0, #63, 9f
    mov x0, x19
    bl vc_took
    str x0, [x19, #VC_TOOK]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x0, x19
    tst x9, #F_JSON
    b.eq 2f
    bl vc_export_json
    b 7f
2:  bl vc_export_text
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_look(VC): all that git is asked about the file. 0, 1 with VC_REASON, or NOT_MINE
vc_look:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #VC_LATE]
    cbnz x9, 7f
    ldr x9, [x19, #VC_HERE]
    cbnz x9, 1f
    KEEP VC_REASON, vr_no_path
    b 8f
1:  bl vc_repository
    cbnz x0, 9f
    mov x0, x19
    bl vc_object_format
    cbnz x0, 9f
    mov x0, x19
    bl vc_head
    cbnz x0, 9f
    mov x0, x19
    bl vc_index
    cbnz x0, 9f
    ldr x9, [x19, #VC_FILE]
    cbz x9, 2f
    mov x0, x19
    bl vc_left
    cbz x0, 7f
    mov x0, x19
    bl vc_blob
    mov x0, x19
    bl vc_left
    cbz x0, 7f
2:  mov x0, x19
    bl vc_worktree
    b 9f
7:  KEEP VC_REASON, vr_timed_out
8:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_index_is_head(VC) -> 1 if the index has what the last commit has, else 0
vc_index_is_head:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x9, [x0, #VC_NSTAGES]
    cbnz x9, 8f
    ldr x19, [x0, #VC_HEAD]
    ldr x20, [x0, #VC_INDEX]
    cmp x19, x20                    // neither
    b.eq 7f
    cbz x19, 8f
    cbz x20, 8f
    ldp x0, x1, [x19, #ID_MODE]
    ldp x2, x3, [x20, #ID_MODE]
    bl vc_same
    cbz x0, 9f
    ldp x0, x1, [x19, #ID_TYPE]
    ldp x2, x3, [x20, #ID_TYPE]
    bl vc_same
    cbz x0, 9f
    ldp x0, x1, [x19, #ID_NAME]
    ldp x2, x3, [x20, #ID_NAME]
    bl vc_same
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_tracked(VC) -> 1 if the index has something there, else 0: leaf
vc_tracked:
    ldr x9, [x0, #VC_INDEX]
    ldr x10, [x0, #VC_NSTAGES]
    orr x9, x9, x10
    cmp x9, #0
    cset x0, ne
    ret

// ---- Output

// vc_choose(which, p, n, q, m): puts out p if which isn't 0, else q
vc_choose:
    cmp x0, #0
    csel x0, x1, x3, ne
    csel x1, x2, x4, ne
    b SYM(out_bytes)

.macro SAY_EITHER yes, no
    ADDR x1, \yes
    mov x2, #\yes\()_len
    ADDR x3, \no
    mov x4, #\no\()_len
    bl vc_choose
.endm

// vc_id_json(ID): what is between its braces, and the last one
vc_id_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    SAY vj_mode
    ldp x0, x1, [x19, #ID_MODE]
    bl SYM(out_bytes)
    SAY vj_type
    ldp x0, x1, [x19, #ID_TYPE]
    bl SYM(out_bytes)
    SAY vj_oid
    ldp x0, x1, [x19, #ID_NAME]
    bl SYM(out_bytes)
    SAY vj_id_end
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_time_json(VC): how long it may take, and how long it took
vc_time_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    SAY vj_timeout
    ldr x0, [x19, #VC_LIMIT]
    bl SYM(out_u64)
    SAY vj_took
    ldr x0, [x19, #VC_TOOK]
    bl SYM(out_u64)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_reason_json(VC): if there is one
vc_reason_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #VC_REASON]
    cbz x9, 9f
    SAY vj_reason
    ldp x0, x1, [x19, #VC_REASON]
    bl SYM(out_bytes)
    SAY vj_quote
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_export_json(VC)
//   x19 VC  x20 a stage  x21 how many are left
vc_export_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    SAY vj_begin
    ldr x9, [x19, #VC_REASON]
    cmp x9, #0
    cset x0, eq
    SAY_EITHER vt_true, vt_false
    SAY vj_scope
    ldr x0, [x19, #VC_EXTERNAL]
    SAY_EITHER vs_external, vs_workspace
    SAY vj_path
    ldp x0, x1, [x19, #VC_LABEL]
    bl SYM(out_quoted)
    mov x0, x19
    bl vc_time_json
    mov x0, x19
    bl vc_reason_json
    ldr x9, [x19, #VC_REASON]
    cbnz x9, 9f
    SAY vj_format
    ldr x9, [x19, #VC_OID]
    cmp x9, #40
    cset x0, eq
    SAY_EITHER vt_sha1, vt_sha256
    SAY vj_tracked
    mov x0, x19
    bl vc_tracked
    SAY_EITHER vt_true, vt_false
    ldr x20, [x19, #VC_HEAD]
    cbz x20, 1f
    SAY vj_head
    mov x0, x20
    bl vc_id_json
1:  ldr x20, [x19, #VC_INDEX]
    cbz x20, 2f
    SAY vj_index
    mov x0, x20
    bl vc_id_json
2:  ldr x21, [x19, #VC_NSTAGES]
    cbz x21, 5f
    ldr x20, [x19, #VC_STAGES]
    SAY vj_stages
3:  SAY vj_stage
    ldr x0, [x20, #ID_STAGE]
    bl SYM(out_u64)
    SAY vj_comma
    mov x0, x20
    bl vc_id_json
    add x20, x20, #ID_SIZE
    subs x21, x21, #1
    b.eq 4f
    SAY vj_comma
    b 3b
4:  SAY vj_list_end
5:  SAY vj_index_clean
    mov x0, x19
    bl vc_index_is_head
    SAY_EITHER vt_true, vt_false
    SAY vj_state
    ldr x9, [x19, #VC_STATE]
    ADDR x10, vc_states
    add x10, x10, x9, lsl #5
    ldp x0, x1, [x10]
    bl SYM(out_bytes)
    SAY vj_quote
    ldr x20, [x19, #VC_CLEAN]
    cbz x20, 6f
    SAY vj_clean
    sub x0, x20, #1
    SAY_EITHER vt_true, vt_false
6:  ldr x9, [x19, #VC_WHY]
    cbz x9, 7f
    SAY vj_why
    ldp x0, x1, [x19, #VC_WHY]
    bl SYM(out_bytes)
    SAY vj_quote
7:  ldr x9, [x19, #VC_FILE]
    cbz x9, 9f
    SAY vj_blob
    ldp x0, x1, [x19, #VC_BLOB]
    bl SYM(out_bytes)
    SAY vj_quote
    SAY vj_hash
    ldp x0, x1, [x19, #VC_HASH]
    bl SYM(out_bytes)
    SAY vj_quote
9:  SAY vj_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_id_text(ID *, or 0)
vc_id_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cbnz x0, 1f
    SAY vp_no_path
    b 9f
1:  ldp x0, x1, [x19, #ID_MODE]
    bl SYM(out_bytes)
    SAY vp_blank
    ldp x0, x1, [x19, #ID_TYPE]
    bl SYM(out_bytes)
    SAY vp_blank
    ldp x0, x1, [x19, #ID_NAME]
    bl SYM(out_bytes)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_export_text(VC)
vc_export_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    SAY vp_begin
    ldp x0, x1, [x19, #VC_LABEL]
    mov x2, #0
    bl SYM(out_clean)
    SAY vp_scope
    ldr x0, [x19, #VC_EXTERNAL]
    SAY_EITHER vs_external, vs_workspace
    SAY vp_atomic
    ldr x9, [x19, #VC_REASON]
    cbz x9, 1f
    SAY vp_not
    ldp x0, x1, [x19, #VC_REASON]
    bl SYM(out_bytes)
    SAY vp_retry
    b 9f
1:  SAY vp_format
    ldr x9, [x19, #VC_OID]
    cmp x9, #40
    cset x0, eq
    SAY_EITHER vt_sha1, vt_sha256
    SAY vp_tracked
    mov x0, x19
    bl vc_tracked
    SAY_EITHER vp_yes, vp_no
    SAY vp_head
    ldr x0, [x19, #VC_HEAD]
    bl vc_id_text
    SAY vp_index
    ldr x0, [x19, #VC_INDEX]
    bl vc_id_text
    SAY vp_index_clean
    mov x0, x19
    bl vc_index_is_head
    SAY_EITHER vp_yes, vp_no
    SAY vp_state
    ldr x9, [x19, #VC_STATE]
    ADDR x10, vc_states
    add x10, x10, x9, lsl #5
    ldp x0, x1, [x10, #16]
    bl SYM(out_bytes)
    SAY vp_clean
    ldr x9, [x19, #VC_CLEAN]
    cbz x9, 2f
    sub x0, x9, #1
    SAY_EITHER vp_yes, vp_no
    b 3f
2:  SAY vp_unknown
3:  ldr x9, [x19, #VC_WHY]
    cbz x9, 4f
    SAY vp_why
    ldp x0, x1, [x19, #VC_WHY]
    bl SYM(out_bytes)
    SAY vp_why_end
4:  SAY vp_blob
    ldr x9, [x19, #VC_FILE]
    cbz x9, 5f
    ldp x0, x1, [x19, #VC_BLOB]
    bl SYM(out_bytes)
    SAY vp_hash
    ldp x0, x1, [x19, #VC_HASH]
    bl SYM(out_bytes)
    b 6f
5:  SAY vp_no_path
    SAY vp_hash
    SAY vp_no_path
6:  SAY vp_line
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- The tracker's own files

// vc_runtime(VC) -> a status, or NOT_MINE
vc_runtime:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #VC_LINE
    mov w1, #OPT_JSONL
    bl SYM(line_value)
    cbnz x0, 81f
    add x0, x19, #VC_LINE
    mov w1, #OPT_ALLOW_EXTERNAL_JSONL
    bl SYM(line_flag)
    cbnz x0, 81f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    str x9, [x19, #VC_TMP]
    add x0, x19, #VC_SETUP
    bl SYM(setup_settings)
    tbnz x0, #63, 9f
    cbz x0, 1f
    str x0, [x19, #VC_BAD]          // the settings can't be read: here that is an answer, and may be one in TOON, which an error never is
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    ldr x10, [x19, #VC_TMP]
    str x10, [x9, #CTX_FLAGS]
1:  ldr x0, [x19, #(VC_SETUP + SU_DIR)]
    add x1, x19, #VC_WHERE
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbnz x0, 82f
    ldr x9, [x19, #VC_WHERE]
    str x9, [x19, #VC_AT]
    add x9, x19, #(VC_SETUP + SU_DIR)
    ldp x0, x1, [x9]
    bl vc_has_git
    cbnz x0, 83f
    ldp x0, x1, [x19, #VC_WHERE]
    bl vc_has_git
    cbnz x0, 83f
    bl vc_is_quiet
    cbnz x0, 7f
    // Its name
    ldp x0, x1, [x19, #VC_WHERE]
    stp x0, x1, [x19, #VC_LABEL]
    add x2, x19, #VC_TMP
    add x3, x19, #VC_LABEL
    bl vc_split
    ldp x0, x1, [x19, #VC_LABEL]
    bl SYM(k_utf8)
    cbnz x0, 2f
    ldp x0, x1, [x19, #VC_LABEL]
    ADDR x2, vc_workspace_meta
    mov x3, #vc_workspace_meta_len
    add x4, x19, #VC_LABEL
    bl vc_hashed
2:  mov x0, x19
    bl vc_inventory
    tbnz x0, #63, 9f
    mov x0, x19
    bl vc_took
    str x0, [x19, #VC_TOOK]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x0, x19
    tst x9, #F_JSON
    b.eq 3f
    bl vc_runtime_json
    b 7f
3:  bl vc_runtime_text
7:  mov x0, #0
    b 9f
81: ADDR x1, ve_runtime
    mov x2, #ve_runtime_len
    b 85f
82: ADDR x1, ve_selected
    mov x2, #ve_selected_len
    b 85f
83: ADDR x1, ve_metadata
    mov x2, #ve_metadata_len
85: ADDR x0, vc_runtime_field
    bl SYM(error_validation)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_inventory(VC): VC_FILES. 0, 1 with VC_REASON, or NOT_MINE
//   x19 VC  x20 the name that git is asked for
vc_inventory:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl vc_repository
    cbnz x0, 9f
    ldr x9, [x19, #VC_BAD]
    cbz x9, 1f
    KEEP VC_REASON, vr_config
    b 8f
1:  mov x0, x19
    bl vc_database
    cbnz x0, 9f
    mov x0, x19
    ADDR x1, vq_prefix
    mov x2, #0
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 7f
    mov x0, x19
    bl vc_scope
    cbnz x0, 9f
    // The first component of the tracker's folder there, or all
    ADDR x20, vc_dot
    ldp x0, x1, [x19, #VC_BELOW]
    cbz x1, 2f
    add x1, x0, x1
    mov w2, #'/'
    bl vc_until
    mov x1, x0
    ldr x0, [x19, #VC_BELOW]
    add x2, x19, #VC_TMP
    bl vc_dup
    ldr x20, [x19, #VC_TMP]
2:  mov x0, x19
    ADDR x1, vq_cached
    mov x2, x20
    mov x3, #0
    bl vc_probe
    cbnz x0, 9f
    ldr x9, [x19, #VC_STATUS]
    cbnz x9, 7f
    mov x0, x19
    bl vc_paths
    cbnz x0, 9f
    mov x0, x19
    bl vc_left
    cbz x0, 3f
    mov x0, #0
    b 9f
3:  KEEP VC_REASON, vr_timed_out
    b 8f
7:  KEEP VC_REASON, vr_failed
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_scope(VC): from what `git rev-parse --show-prefix` said: VC_BELOW, and VC_AT, the repository's folder. 0, or 1 with VC_REASON
//   x19 VC  x20 the text  x21 its length  x22 the length of the repository's path
vc_scope:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x19, #VC_SAID]
    cbz x21, 8f
    sub x21, x21, #1
    ldrb w9, [x20, x21]
    cmp w9, #10
    b.ne 8f
    cbz x21, 7f
    sub x9, x21, #1
    ldrb w10, [x20, x9]
    cmp w10, #13
    csel x21, x9, x21, eq
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbnz x0, 1f
    KEEP VC_REASON, vr_encoding
    mov x0, #1
    b 9f
1:  cbz x21, 7f
    sub x9, x21, #1
    ldrb w10, [x20, x9]
    cmp w10, #'/'
    b.ne 8f
    mov x0, x20
    mov x1, x9
    bl vc_valid
    cbz x0, 8f
    // The tracker's folder has to end with it
    ldp x0, x1, [x19, #VC_WHERE]
    cmp x1, x21                     // a slash, and the text without its own
    b.lo 8f
    sub x22, x1, x21
    ldrb w9, [x0, x22]
    CMP_SEP w9
    b.ne 8f
    add x9, x22, #1
    add x0, x0, x9
    sub x1, x1, x9
#ifdef OS_WIN
    add x2, x19, #VC_TMP
    bl vc_slashes
    ldp x0, x1, [x19, #VC_TMP]
#endif
    mov x2, x20
    sub x3, x21, #1
    bl vc_same
    cbz x0, 8f
    ldr x0, [x19, #VC_WHERE]
    cmp x22, #V_ROOT_SLASH
    cinc x1, x22, eq
    add x2, x19, #VC_TMP
    bl vc_dup
    ldr x9, [x19, #VC_TMP]
    str x9, [x19, #VC_AT]
7:  stp x20, x21, [x19, #VC_BELOW]
    mov x0, #0
    b 9f
8:  mov x0, x19
    bl vc_fails
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_valid(p, n) -> 1 if this can be a path in an index, else 0
//   x19 p  x20 its end  x21 this component's length
vc_valid:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    cbz x1, 8f
    ldrb w9, [x0]
    cmp w9, #'\\'
    b.eq 8f
    cmp x1, #2
    b.lo 1f
    ldrb w10, [x0, #1]
    cmp w10, #':'
    b.ne 1f
    orr w9, w9, #32
    sub w9, w9, #'a'
    cmp w9, #26
    b.lo 8f
1:  mov x0, x19
    mov x1, x20
    mov w2, #'/'
    bl vc_until
    mov x21, x0
    cbz x21, 8f
    ldrb w9, [x19]
    cmp w9, #'.'
    b.ne 3f
    cmp x21, #1
    b.eq 8f
    cmp x21, #2
    b.ne 2f
    ldrb w9, [x19, #1]
    cmp w9, #'.'
    b.eq 8f
2:  mov x0, x19
    mov x1, x21
    ADDR x2, vc_dot_git
    mov x3, #vc_dot_git_len
    bl vc_alike
    cbnz x0, 8f
3:  add x19, x19, x21
    cmp x19, x20
    b.hs 7f
    add x19, x19, #1                // behind a slash there has to be something
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_database(VC): VC_DB, the database's path from the tracker's folder on, as it is spelled at its end. 0, 1 with VC_REASON, or NOT_MINE
//   x19 VC  x20 whether it has a name
#define VD_WHOLE VC_TMP
#define VD_FOLDER (VC_TMP + 16)
#define VD_NAME (VC_TMP + 32)
#define VD_REAL (VC_TMP + 48)
vc_database:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x1, x19, #VD_WHOLE
    bl vc_named
    tbnz x0, #63, 9f
    cbnz x0, 1f
    add x9, x19, #(VC_SETUP + SU_DB)
    ldp x9, x10, [x9]
    stp x9, x10, [x19, #VD_NAME]
    add x0, x19, #VD_NAME
    bl SYM(text_trim)
    ldr x9, [x19, #(VD_NAME + 8)]
    cbz x9, 8f                      // blanks that setup.S doesn't take for some
    mov x0, x19
    add x9, x19, #(VC_SETUP + SU_DB)
    ldp x1, x2, [x9]
    add x3, x19, #VD_WHOLE
    bl vc_beside
    cbnz x0, 9f
1:  ldp x0, x1, [x19, #VD_WHOLE]
    add x2, x19, #VD_FOLDER
    add x3, x19, #VD_NAME
    bl vc_split
    mov x20, x0
    cmp x0, #2
    b.eq 7f
    ldp x0, x1, [x19, #VD_FOLDER]
    add x2, x19, #VD_FOLDER
    bl vc_dup
    ldr x0, [x19, #VD_FOLDER]
    add x1, x19, #VD_REAL
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbnz x0, 7f
    ldp x0, x1, [x19, #VD_REAL]
    ldp x2, x3, [x19, #VC_WHERE]
    bl vc_below
    cbz x0, 9f                      // somewhere else: VC_DB stays empty
    cbz x20, 7f
    mov x0, x1
    mov x1, x2
    ldp x2, x3, [x19, #VD_NAME]
    add x4, x19, #VC_DB
    bl SYM(path_join)
    cbz x0, 8f
#ifdef OS_WIN
    ldp x0, x1, [x19, #VC_DB]
    add x2, x19, #VC_DB
    bl vc_slashes
#endif
    ldp x0, x1, [x19, #VC_DB]
    bl SYM(k_utf8)
    cbnz x0, 6f
    KEEP VC_REASON, vr_encoding
    b 75f
6:  ldp x0, x1, [x19, #VC_DB]
    bl vc_valid
    cbz x0, 7f
    mov x0, #0
    b 9f
7:  KEEP VC_REASON, vr_database
75: mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_above(p, n, q, m) -> 1 if q is below p, by their texts, else 0
vc_above:
    cmp x3, x1
    b.ls 8f
    ldrb w9, [x2, x1]
    cmp w9, #'/'
    b.ne 8f
    mov x9, x0                      // q begins with p
    mov x10, x1
    mov x0, x2
    mov x1, x3
    mov x2, x9
    mov x3, x10
    b vc_begins
8:  mov x0, #0
    ret

// vc_paths(VC): VC_FILES from what git said, sorted, each once. 0, or 1 with VC_REASON
//   x19 VC  x20 this path  x21 its length  x22 the end of all  x23 VC_FILES  x24 how many
vc_paths:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x24, #0
    ldp x0, x1, [x19, #VC_SAID]
    cbz x1, 7f
    mov x20, x0
    add x22, x0, x1
    bl vc_records
    cbz x0, 8f
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0
1:  mov x0, x20
    mov x1, x22
    mov w2, #0
    bl vc_until
    mov x21, x0
    mov x1, x0
    mov x0, x20
    bl SYM(k_utf8)
    cbz x0, 81f
    mov x0, x20
    mov x1, x21
    bl vc_valid
    cbz x0, 8f
    ldp x2, x3, [x19, #VC_BELOW]
    cbz x3, 2f
    sub x3, x3, #1
    mov x0, x20
    mov x1, x21
    bl vc_same
    cbnz x0, 82f
    ldp x2, x3, [x19, #VC_BELOW]
    sub x3, x3, #1
    mov x0, x20
    mov x1, x21
    bl vc_above
    cbnz x0, 82f
    ldp x2, x3, [x19, #VC_BELOW]
    mov x0, x20
    mov x1, x21
    bl vc_begins
    cbz x0, 4f
2:  ldr x9, [x19, #(VC_BELOW + 8)]
    add x0, x20, x9
    sub x1, x21, x9
    add x9, x23, x24, lsl #4
    stp x0, x1, [x9]
    ldp x2, x3, [x19, #VC_DB]
    cbz x2, 3f
    bl vc_above
    cbnz x0, 82f
3:  add x9, x23, x24, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x19, #VC_DB]
    bl vc_kind
    cmp x0, #0
    cinc x24, x24, ne
4:  add x20, x20, x21
    add x20, x20, #1
    cmp x20, x22
    b.lo 1b
    cbz x24, 7f
    mov x0, x23
    mov x1, x24
    bl SYM(strs_sort)
    mov x20, #1                     // the next to look at, and how many are kept
    mov x21, #1
5:  cmp x20, x24
    b.hs 6f
    add x9, x23, x20, lsl #4
    ldp x0, x1, [x9]
    add x9, x23, x21, lsl #4
    stp x0, x1, [x9]
    ldp x2, x3, [x9, #-16]
    bl vc_same
    cmp x0, #0
    cinc x21, x21, eq
    add x20, x20, #1
    b 5b
6:  mov x24, x21
7:  str x23, [x19, #VC_FILES]
    str x24, [x19, #VC_NFILES]
    mov x0, #0
    b 9f
8:  mov x0, x19
    bl vc_fails
    b 9f
81: KEEP VC_REASON, vr_encoding
    b 85f
82: KEEP VC_REASON, vr_crosses
85: mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_kind(p, n, db, m) -> what this path in the tracker's folder is, VK_*, or 0. db: the database there, or address 0
//   x19 p  x20 n  x21 db  x22 m  x23 this component, or a line of vc_sidecars  x24 its length
vc_kind:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x0
1:  mov x0, x23
    add x1, x19, x20
    mov w2, #'/'
    bl vc_until
    mov x24, x0
    mov x1, x0
    mov x0, x23
    ADDR x2, vn_recovery
    mov x3, #vn_recovery_len
    bl vc_same
    cbnz x0, 71f
    mov x9, #vn_wal_index_len
    cmp x24, x9
    b.ls 2f
    mov x0, x23
    mov x1, x24
    ADDR x2, vn_wal_index
    mov x3, #vn_wal_index_len
    bl vc_begins
    cbnz x0, 71f
2:  mov x0, x23
    mov x1, x24
    ADDR x2, vn_history
    mov x3, #vn_history_len
    bl vc_same
    cbnz x0, 72f
    mov x0, x23
    mov x1, x24
    ADDR x2, vn_waiters
    mov x3, #vn_waiters_len
    bl vc_same
    cbnz x0, 73f
    add x23, x23, x24
    add x9, x19, x20
    cmp x23, x9
    b.hs 3f
    add x23, x23, #1
    b 1b
    // The database itself, and what stands beside it
3:  cbz x21, 4f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl vc_begins
    cbz x0, 4f
    add x0, x19, x22
    sub x1, x20, x22
    bl vc_suffix
    cbnz x0, 9f
4:  mov x0, x19
    add x1, x19, x20
    mov w2, #'/'
    bl vc_until
    cmp x0, x20
    b.ne 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, vn_lock
    mov x3, #vn_lock_len
    bl vc_ends
    cbnz x0, 73f
    // Behind the last .db
    subs x9, x20, #3
    b.lo 6f
5:  add x10, x19, x9
    ldrb w11, [x10]
    ldrb w12, [x10, #1]
    ldrb w13, [x10, #2]
    cmp w11, #'.'
    b.ne 51f
    cmp w12, #'d'
    b.ne 51f
    cmp w13, #'b'
    b.eq 55f
51: cbz x9, 6f
    sub x9, x9, #1
    b 5b
55: add x9, x9, #3
    add x0, x19, x9
    sub x1, x20, x9
    bl vc_suffix
    cbnz x0, 9f
    // Files beside a database without that ending
6:  ADDR x23, vc_sidecars
61: ldrb w24, [x23, #1]
    cbz w24, 8f
    cmp x20, x24
    b.ls 62f
    mov x0, x19
    mov x1, x20
    add x2, x23, #2
    mov x3, x24
    bl vc_ends
    cbz x0, 62f
    ldrb w0, [x23]
    cmp w0, #VK_NAMESPACE
    b.eq 9f
    cmp w0, #VK_MIGRATION
    b.eq 9f
    mov x0, x19
    sub x1, x20, x24
    ADDR x2, vn_vacuum
    mov x3, #vn_vacuum_len
    bl vc_ends
    cbz x0, 62f
    ldrb w0, [x23]
    b 9f
62: add x23, x23, x24
    add x23, x23, #2
    b 61b
71: mov x0, #VK_RECOVERY
    b 9f
72: mov x0, #VK_HISTORY
    b 9f
73: mov x0, #VK_WRITER
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vc_suffix(p, n) -> what a file is that has this behind the database's name, VK_*, or 0
//   x19 p  x20 n  x21 the line of vc_sidecars  x22 its length
vc_suffix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #VK_DATABASE
    cbz x1, 9f
    ADDR x21, vc_sidecars
1:  ldrb w22, [x21, #1]
    cbz w22, 3f
    mov x0, x19
    mov x1, x20
    add x2, x21, #2
    mov x3, x22
    bl vc_same
    cbz x0, 2f
    ldrb w0, [x21]
    b 9f
2:  add x21, x21, x22
    add x21, x21, #2
    b 1b
3:  mov x0, x19
    mov x1, x20
    bl vc_old
    cbnz x0, 7f
    ADDR x21, vc_sidecars
4:  ldrb w22, [x21, #1]
    cbz w22, 8f
    mov x0, x19
    mov x1, x20
    add x2, x21, #2
    mov x3, x22
    bl vc_begins
    cbz x0, 5f
    add x0, x19, x22
    sub x1, x20, x22
    bl vc_old
    cbnz x0, 7f
5:  add x21, x21, x22
    add x21, x21, #2
    b 4b
7:  mov x0, #VK_RECOVERY
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_old(p, n) -> 1 if this is behind the name of a file that an older br put aside, else 0
vc_old:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x2, vn_stale
    mov x3, #vn_stale_len
    bl vc_begins
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, vn_rebuild
    mov x3, #vn_rebuild_len
    bl vc_begins
    cbnz x0, 9f
    mov x21, #vn_bad_len
    mov x0, x19
    mov x1, x20
    ADDR x2, vn_bad
    mov x3, #vn_bad_len
    bl vc_begins
    cbnz x0, 1f
    mov x21, #vn_corrupt_len
    mov x0, x19
    mov x1, x20
    ADDR x2, vn_corrupt
    mov x3, #vn_corrupt_len
    bl vc_begins
    cbz x0, 9f
1:  mov x0, #1                      // nothing, or one of _ - . behind it
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'_'
    b.eq 9f
    cmp w9, #'-'
    b.eq 9f
    cmp w9, #'.'
    cset x0, eq
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vc_kind_text(VC, which file, 0 for JSON or 16): puts out what it is
vc_kind_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    ldr x9, [x0, #VC_FILES]
    add x9, x9, x1, lsl #4
    ldr x2, [x0, #VC_DB]
    ldr x3, [x0, #(VC_DB + 8)]
    ldp x0, x1, [x9]
    bl vc_kind
    sub x0, x0, #1
    ADDR x9, vc_kinds
    add x9, x9, x0, lsl #5
    add x9, x9, x19
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_runtime_json(VC)
//   x19 VC  x20 which file
vc_runtime_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY vj_r_begin
    ldr x9, [x19, #VC_REASON]
    cmp x9, #0
    cset x0, eq
    SAY_EITHER vt_true, vt_false
    SAY vj_r_scope
    ldp x0, x1, [x19, #VC_LABEL]
    bl SYM(out_quoted)
    mov x0, x19
    bl vc_time_json
    SAY vj_r_only
    mov x0, x19
    bl vc_reason_json
    ldr x9, [x19, #VC_REASON]
    cbnz x9, 9f
    SAY vj_r_count
    ldr x0, [x19, #VC_NFILES]
    bl SYM(out_u64)
    SAY vj_r_files
    mov x20, #0
1:  ldr x9, [x19, #VC_NFILES]
    cmp x20, x9
    b.hs 3f
    cbz x20, 2f
    SAY vj_comma
2:  SAY vj_r_path
    ldr x9, [x19, #VC_FILES]
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    SAY vj_r_kind
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl vc_kind_text
    SAY vj_id_end
    add x20, x20, #1
    b 1b
3:  SAY vj_list_end
9:  SAY vj_end
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vc_runtime_text(VC)
//   x19 VC  x20 which file
vc_runtime_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY vp_r_begin
    ldp x0, x1, [x19, #VC_LABEL]
    mov x2, #0
    bl SYM(out_clean)
    SAY vp_r_scope
    ldr x9, [x19, #VC_REASON]
    cbz x9, 1f
    SAY vp_not
    ldp x0, x1, [x19, #VC_REASON]
    bl SYM(out_bytes)
    SAY vp_r_retry
    b 9f
1:  SAY vp_r_count
    ldr x0, [x19, #VC_NFILES]
    bl SYM(out_u64)
    SAY vp_line
    mov x20, #0
2:  ldr x9, [x19, #VC_NFILES]
    cmp x20, x9
    b.hs 3f
    SAY vp_r_path
    ldr x9, [x19, #VC_FILES]
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    SAY vp_r_kind
    mov x0, x19
    mov x1, x20
    mov x2, #16
    bl vc_kind_text
    SAY vp_r_kind_end
    add x20, x20, #1
    b 2b
3:  cbz x20, 9f
    SAY vp_r_end
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

NOTE_STACK
