// cmd_audit.S (arm64): `br audit record`, `br audit coordination`, `br audit label`,
// plus shared `.beads/interactions.jsonl` reader `audit_interactions_read` / `audit_interactions_path`.
// Rules: S30.11, S30.12, S30.13; beads_rust v0.7.6 src/cli/commands/audit.rs.
// `audit log` and `audit summary` are in cmd_events.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "line.h"

#ifdef OS_MAC
#define AU_O_APPEND 0x8
#else
#define AU_O_APPEND 0x400
#endif

#define S_IFMT  0170000
#define S_IFREG 0100000
#define S_IFDIR 0040000
#define S_IFLNK 0120000

// JSONV kinds & struct offsets (matching api.h & jsonv.S)
#define JV_NULL   0
#define JV_BOOL   1
#define JV_U64    2
#define JV_I64    3
#define JV_F64    4
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7
#define JV_KIND   0
#define JV_A      8
#define JV_B      16
#define JV_SIZE   24

#define JVKV_KEY 0
#define JVKV_VAL 16
#define JVKV_SIZE 40

#define JERR_MSG  0
#define JERR_LINE 16
#define JERR_COL  24
#define JERR_SIZE 32

// AUDIT_ENTRY struct offsets (256 bytes, shared with panels via audit_interactions_read)
#define AE_ID         0       // STR (16)
#define AE_KIND       16      // STR (16)
#define AE_CREATED_AT 32      // STR (16, raw string)
#define AE_ACTOR      48      // STR (16)
#define AE_ISSUE_ID   64      // STR (16)
#define AE_MODEL      80      // STR (16)
#define AE_PROMPT     96      // STR (16)
#define AE_RESPONSE   112     // STR (16)
#define AE_ERROR      128     // STR (16)
#define AE_TOOL_NAME  144     // STR (16)
#define AE_PARENT_ID  160     // STR (16)
#define AE_LABEL      176     // STR (16)
#define AE_REASON     192     // STR (16)
#define AE_EXTRA      208     // const JSONV* (JV_OBJECT or 0)
#define AE_EXIT_CODE  216     // int64_t (valid if AE_FLAGS & AEF_HAS_EXIT_CODE)
#define AE_FLAGS      224     // uint64_t
#define AE_DATE       232     // DATE (16: sec, ns; valid if AE_FLAGS & AEF_HAS_DATE)
#define AE_LINE       248     // uint64_t (1-based line number)
#define AE_SIZE       256

#define AEF_HAS_EXIT_CODE 1
#define AEF_HAS_DATE      2
#define AEF_HAS_ID        4

// Coordination incident (64 bytes)
#define CI_ISSUE_ID 0         // STR (16)
#define CI_CLASS    16        // STR (16)
#define CI_EVIDENCE 32        // STR (16)
#define CI_ACTION   48        // STR (16)
#define CI_SIZE     64

// Dynamic vector header (24 bytes): ptr, len, cap
#define VEC_PTR 0
#define VEC_LEN 8
#define VEC_CAP 16
#define VEC_SIZE 24

#define MAX_AUDIT_STDIN_BYTES 10485760
#define MAX_COORD_EVIDENCE_CHARS 512
#define MAX_COORD_COMMAND_CHARS  256

// Per-command work context (arena allocated)
#define AU_LINE  0            // LINE (32)
#define AU_SETUP 32           // SETUP (128)
#define AU_HOLD  160          // HOLD (128)
#define AU_ACTOR 288          // STR (16)
#define AU_PATH  304          // STR (16): interactions.jsonl path (NUL-terminated)
#define AU_FLAGS 320          // u64: bit0=is_json, bit1=is_quiet, bit2=has_hold
#define AU_SIZE  336

BSS_SYM(au_id_counter, 8, 3)

RODATA
au_env_rust_log:  .asciz "RUST_LOG="
au_env_beads_dir: .asciz "BEADS_DIR="
au_env_bd_db:     .asciz "BD_DB="
au_env_bd_db2:    .asciz "BD_DATABASE_PATH="
au_env_beads_db:  .asciz "BEADS_DB="

au_s_dot:         .asciz "."
au_s_beads:       .ascii ".beads"
au_s_ubeads:      .ascii "_beads"
au_s_git:         .ascii ".git"
au_s_inter:       .ascii "interactions.jsonl"
au_s_int_pfx:     .ascii "int-"
au_s_dots:        .ascii "..."
au_s_coord_kind:  .ascii "coordination_incident"
au_s_label_kind:  .ascii "label"
au_s_def_cmd:     .ascii "br coordination status"

au_f_kind:        .asciz "kind"
au_f_stdin:       .asciz "stdin"
au_f_label:       .asciz "label"
au_f_entry_id:    .asciz "entry_id"
au_f_claims:      .asciz "claims"
au_f_coord_snap:  .asciz "coordination_snapshot"
au_f_issue_id:    .asciz "issue.id"
au_f_assess_cls:  .asciz "assessment.classification"
au_f_assess_act:  .asciz "assessment.recommended_action"
au_f_evidence:    .asciz "evidence_summary"

// AuditEntry field names
au_k_id:          .ascii "id"
au_k_kind:        .ascii "kind"
au_k_created_at:  .ascii "created_at"
au_k_actor:       .ascii "actor"
au_k_issue_id:    .ascii "issue_id"
au_k_model:       .ascii "model"
au_k_prompt:      .ascii "prompt"
au_k_response:    .ascii "response"
au_k_error:       .ascii "error"
au_k_tool_name:   .ascii "tool_name"
au_k_exit_code:   .ascii "exit_code"
au_k_parent_id:   .ascii "parent_id"
au_k_label:       .ascii "label"
au_k_reason:      .ascii "reason"
au_k_extra:       .ascii "extra"

// Coordination JSON keys
au_k_claims:      .ascii "claims"
au_k_issue:       .ascii "issue"
au_k_assessment:  .ascii "assessment"
au_k_classif:     .ascii "classification"
au_k_rec_act:     .ascii "recommended_action"
au_k_evidence:    .ascii "evidence_summary"
au_k_command:     .ascii "command"
au_k_snap_hash:   .ascii "snapshot_hash"
au_k_sugg_act:    .ascii "suggested_action"

// Messages
TEXT_LIT au_m_required,       "required"
TEXT_LIT au_m_stdin_empty,    "expected JSON input but stdin was empty"
TEXT_LIT au_m_stdin_max,      "stdin input exceeds maximum size of 10485760 bytes"
TEXT_LIT au_m_stdin_utf8,     "stdin input must be valid UTF-8: invalid utf-8 sequence"
TEXT_LIT au_m_coord_need_in,  "audit coordination requires --stdin"
TEXT_LIT au_m_coord_empty,    "expected coordination status JSON but stdin was empty"
TEXT_LIT au_m_coord_bad_js,   "invalid coordination JSON: "
TEXT_LIT au_m_coord_line,     "line "
TEXT_LIT au_m_coord_line_mid, " is not valid coordination JSON: "
TEXT_LIT au_m_claims_arr,     "coordination status claims must be an array"
TEXT_LIT au_m_coord_shape,    "expected coordination status object with claims[] or a coordination claim row"
TEXT_LIT au_m_claim_req,      "required coordination claim field"
TEXT_LIT au_m_entry_pre,      "Audit entry '"
TEXT_LIT au_m_entry_suf,      "' not found"
TEXT_LIT au_m_path_pre,       "Path '"
TEXT_LIT au_m_path_reg,       "' must be a regular file"
TEXT_LIT au_m_sym_pre,        "Symlink '"
TEXT_LIT au_m_sym_mid,        "' points outside beads directory to '"
TEXT_LIT au_m_sym_end,        "'"
TEXT_LIT au_m_neg0_pre,       "invalid type: floating point `-0.0`, expected i32 at line "
TEXT_LIT au_m_int_pre,        "invalid value: integer `"
TEXT_LIT au_m_int_mid,        "`, expected i32 at line "
TEXT_LIT au_m_col,            " column "
TEXT_LIT au_m_coord_zero,     "recorded 0 coordination audit entries\n"

// JSON fragments for serialization
TEXT_LIT au_j_id,             "{\"id\":"
TEXT_LIT au_j_kind,           ",\"kind\":"
TEXT_LIT au_j_created,        ",\"created_at\":"
TEXT_LIT au_j_actor,          ",\"actor\":"
TEXT_LIT au_j_issue_id,       ",\"issue_id\":"
TEXT_LIT au_j_model,          ",\"model\":"
TEXT_LIT au_j_prompt,         ",\"prompt\":"
TEXT_LIT au_j_response,       ",\"response\":"
TEXT_LIT au_j_error,          ",\"error\":"
TEXT_LIT au_j_tool_name,      ",\"tool_name\":"
TEXT_LIT au_j_exit_code,      ",\"exit_code\":"
TEXT_LIT au_j_parent_id,      ",\"parent_id\":"
TEXT_LIT au_j_label,          ",\"label\":"
TEXT_LIT au_j_reason,         ",\"reason\":"
TEXT_LIT au_j_extra,          ",\"extra\":"
TEXT_LIT au_j_extra_cmd,      ",\"extra\":{\"command\":"
TEXT_LIT au_j_extra_iid,      ",\"issue_id\":"
TEXT_LIT au_j_extra_cls,      ",\"classification\":"
TEXT_LIT au_j_extra_ev,       ",\"evidence_summary\":"
TEXT_LIT au_j_extra_hash,     ",\"snapshot_hash\":"
TEXT_LIT au_j_extra_act,      ",\"suggested_action\":"
TEXT_LIT au_j_extra_end,      "}}\n"
TEXT_LIT au_j_end_nl,         "}\n"
TEXT_LIT au_j_rec_cnt,        "{\"recorded\":"
TEXT_LIT au_j_rec_hash,       ",\"snapshot_hash\":"
TEXT_LIT au_j_rec_ids,        ",\"ids\":["
TEXT_LIT au_j_rec_end,        "]}\n"

RELRO
.p2align 3
// Known AuditEntry field keys (ptr, len), null-terminated
au_known_keys:
    .quad au_k_id, 2
    .quad au_k_kind, 4
    .quad au_k_created_at, 10
    .quad au_k_actor, 5
    .quad au_k_issue_id, 8
    .quad au_k_model, 5
    .quad au_k_prompt, 6
    .quad au_k_response, 8
    .quad au_k_error, 5
    .quad au_k_tool_name, 9
    .quad au_k_exit_code, 9
    .quad au_k_parent_id, 9
    .quad au_k_label, 5
    .quad au_k_reason, 6
    .quad au_k_extra, 5
    .quad 0, 0

TEXT

// ============================================================================
// Basic byte/string/vector helpers
// ============================================================================

// au_c_len(x0 = C string) -> x0 = length. Clobbers x1, w2.
.p2align 2
au_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// au_copy(x0 = dst, x1 = src, x2 = n) -> x0 = dst + n. Leaf.
.p2align 2
au_copy:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  add x0, x0, x2
    ret

// au_put_dec(x0 = dst, x1 = u64 val) -> x0 = dst + digits. Leaf.
.p2align 2
au_put_dec:
    mov x2, x0
    cbnz x1, 1f
    mov w3, #'0'
    strb w3, [x0], #1
    ret
1:  mov x4, #10
2:  cbz x1, 3f
    udiv x5, x1, x4
    msub x6, x5, x4, x1
    add w6, w6, #'0'
    strb w6, [x0], #1
    mov x1, x5
    b 2b
3:  sub x3, x0, #1
4:  cmp x2, x3
    b.hs 5f
    ldrb w4, [x2]
    ldrb w5, [x3]
    strb w5, [x2], #1
    strb w4, [x3], #-1
    b 4b
5:  ret

// au_memeq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if equal, else 0.
.p2align 2
au_memeq:
    cmp x1, x3
    b.ne 9f
    mov x3, x1
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// au_clear_toon(void): clears F_TOON in g_ctx so error responses are never TOON-converted.
.p2align 2
au_clear_toon:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ret

// au_stat_mode(x0 = stat_buf) -> w0 = st_mode. Leaf.
.p2align 2
au_stat_mode:
#ifdef OS_MAC
    ldrh w0, [x0, #STAT_MODE_OFF]
#else
    ldr w0, [x0, #STAT_MODE_OFF]
#endif
    ret

// au_path_join(x0 = dir_p, x1 = dir_n, x2 = name_p, x3 = name_n, x4 = STR *out)
// Builds NUL-terminated "<dir>/<name>" (avoiding "//" when dir == "/") in arena.
.p2align 2
au_path_join:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // dir_p
    mov x20, x1                     // dir_n
    mov x21, x2                     // name_p
    mov x22, x3                     // name_n
    mov x23, x4                     // out
    add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x9, x0                      // start
    mov x1, x19
    mov x2, x20
    bl au_copy
    cbz x20, 1f
    sub x10, x20, #1
    ldrb w11, [x19, x10]
    cmp w11, #'/'
    b.eq 1f
    mov w11, #'/'
    strb w11, [x0], #1
1:  mov x1, x21
    mov x2, x22
    bl au_copy
    strb wzr, [x0]
    sub x10, x0, x9
    stp x9, x10, [x23]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_vec_push(x0 = VEC *, x1 = elem_size) -> x0 = pointer to newly appended zeroed slot.
.p2align 2
au_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // vec
    mov x20, x1                     // elem_size
    ldp x21, x22, [x19, #VEC_LEN]   // len, cap
    cmp x21, x22
    b.lo 2f
    lsl x23, x22, #1
    mov x9, #16
    cmp x23, x9
    csel x23, x23, x9, hs
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x22, x0                     // new_ptr
    ldr x1, [x19, #VEC_PTR]
    mul x2, x21, x20
    cbz x2, 1f
    bl au_copy
1:  str x22, [x19, #VEC_PTR]
    str x23, [x19, #VEC_CAP]
2:  ldr x9, [x19, #VEC_PTR]
    mul x10, x21, x20
    add x0, x9, x10
    add x21, x21, #1
    str x21, [x19, #VEC_LEN]
    ldp x23, xzr, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_parse_i32(x0 = const char *s, x1 = int64_t *out) -> 1 ok, 0 invalid.
.p2align 2
au_parse_i32:
    mov x2, #0                      // neg
    ldrb w3, [x0]
    cmp w3, #'-'
    b.ne 1f
    mov x2, #1
    add x0, x0, #1
    b 2f
1:  cmp w3, #'+'
    b.ne 2f
    add x0, x0, #1
2:  ldrb w3, [x0]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    mov x5, #0                      // acc
    mov x6, #10
    movz x7, #0x0000
    movk x7, #0x8000, lsl #16       // 2147483648 = 0x80000000
3:  ldrb w3, [x0], #1
    cbz w3, 4f
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    mul x5, x5, x6
    add x5, x5, x4
    cmp x5, x7
    b.hi 9f
    b 3b
4:  cbnz x2, 5f
    cmp x5, x7
    b.hs 9f                         // positive must be <= 2147483647
    str x5, [x1]
    mov x0, #1
    ret
5:  neg x5, x5
    str x5, [x1]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// au_detect_no_tracker() -> x0 = 1 if definitely NO .beads/_beads/.git worktree or env override, else 0.
.p2align 2
au_detect_no_tracker:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = cwd STR
    // [sp, #48..63] = cand STR
    // [sp, #80..]   = STAT_STRUCT
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .adnt_no
    ADDR x0, au_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .adnt_no
1:  ADDR x0, au_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .adnt_no
2:  ADDR x0, au_env_bd_db2
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .adnt_no
3:  ADDR x0, au_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .adnt_no
4:  ADDR x0, au_s_dot
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, .adnt_no
    ldp x19, x20, [sp, #32]
.adnt_loop:
    mov x0, x19
    mov x1, x20
    ADDR x2, au_s_beads
    mov x3, #6
    add x4, sp, #48
    bl au_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 5f
    add x0, sp, #80
    bl au_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .adnt_no
5:  mov x0, x19
    mov x1, x20
    ADDR x2, au_s_ubeads
    mov x3, #6
    add x4, sp, #48
    bl au_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x0, sp, #80
    bl au_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .adnt_no
6:  mov x0, x19
    mov x1, x20
    ADDR x2, au_s_git
    mov x3, #4
    add x4, sp, #48
    bl au_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #80
    bl au_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.eq .adnt_no
7:  cmp x20, #1
    b.ls .adnt_yes
    sub x9, x20, #1
71: cbz x9, 72f
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.eq 73f
    sub x9, x9, #1
    b 71b
72: mov x20, #1
    b .adnt_loop
73: cmp x9, #0
    mov x10, #1
    csel x20, x10, x9, eq
    b .adnt_loop
.adnt_yes:
    mov x0, #1
    b .adnt_ret
.adnt_no:
    mov x0, #0
.adnt_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// au_db_precheck(x0 = SETUP *): if beads.db exists, verify db_open + store_ready + write_ready so pending
// sync-merge or corrupt DB returns NOT_MINE before taking locks.
.p2align 2
au_db_precheck:
    sub sp, sp, #(32 + DB_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #32
    bl SYM(db_open)
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    bl SYM(store_ready)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #32
    bl SYM(write_ready)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + DB_SIZE)
    ret

// ============================================================================
// Shared interactions.jsonl path validator and reader (for cmd_audit + panels)
// ============================================================================

// int64_t audit_interactions_path(const SETUP *setup, STR *out_path)
// Validates <SU_DIR>/interactions.jsonl per br's require_valid_sync_path:
//   - absent or S_IFREG: writes NUL-terminated path into *out_path, returns 0.
//   - symlink pointing outside canonical beads dir: emits CONFIG_ERROR, returns status 7.
//   - symlink inside beads dir or non-regular file (dir/fifo/etc.): emits CONFIG_ERROR, returns status 7.
//   - unexpected error (dangling symlink, stat failure): returns NOT_MINE.
FN(audit_interactions_path)
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]  = canon_dir STR
    // [sp, #64..79]  = abs_path STR
    // [sp, #80..95]  = canon_target STR
    // [sp, #96..111] = scratch
    // [sp, #112..]   = STAT_STRUCT
    mov x19, x0                     // setup
    mov x20, x1                     // out_path

    // Build <SU_DIR>/interactions.jsonl
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, au_s_inter
    mov x3, #18
    mov x4, x20
    bl au_path_join

    // lstat without following symlink
    mov x0, #AT_FDCWD
    ldr x1, [x20]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .aip_ok
    tbnz x0, #63, .aip_not_mine

    add x0, sp, #112
    bl au_stat_mode
    and w21, w0, #S_IFMT
    cmp w21, #S_IFREG
    b.eq .aip_ok

    // Build canonical dir + "/interactions.jsonl" for br's error message
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbnz x0, #63, .aip_not_mine
    ldp x0, x1, [sp, #48]
    ADDR x2, au_s_inter
    mov x3, #18
    add x4, sp, #64                 // abs_path
    bl au_path_join

    cmp w21, #S_IFLNK
    b.ne .aip_nonreg

    // Symlink: resolve target via policy_canonical_path to distinguish escape vs internal symlink
    ldr x0, [x20]
    add x1, sp, #80                 // canon_target
    bl SYM(policy_canonical_path)
    cbnz x0, .aip_not_mine          // dangling symlink -> conservative NOT_MINE

    // Check if canon_target is inside canon_dir (equals canon_dir or starts with canon_dir + '/')
    ldp x9, x10, [sp, #48]          // canon_dir
    ldp x11, x12, [sp, #80]         // canon_target
    cmp x12, x10
    b.lo .aip_escape
    mov x0, x9
    mov x1, x11
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, .aip_escape
    ldp x9, x10, [sp, #48]
    ldp x11, x12, [sp, #80]
    cmp x12, x10
    b.eq .aip_nonreg
    ldrb w13, [x11, x10]
    cmp w13, #'/'
    b.eq .aip_nonreg

.aip_escape:
    // "Symlink '<abs_path>' points outside beads directory to '<canon_target>'"
    ldr x9, [sp, #72]               // abs_path.n
    ldr x10, [sp, #88]              // canon_target.n
    add x0, x9, x10
    add x0, x0, #(au_m_sym_pre_len + au_m_sym_mid_len + au_m_sym_end_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, au_m_sym_pre
    mov x2, #au_m_sym_pre_len
    bl au_copy
    ldp x1, x2, [sp, #64]
    bl au_copy
    ADDR x1, au_m_sym_mid
    mov x2, #au_m_sym_mid_len
    bl au_copy
    ldp x1, x2, [sp, #80]
    bl au_copy
    ADDR x1, au_m_sym_end
    mov x2, #au_m_sym_end_len
    bl au_copy
    sub x1, x0, x22
    mov x0, x22
    bl au_clear_toon
    bl SYM(error_config)
    b .aip_ret

.aip_nonreg:
    // "Path '<abs_path>' must be a regular file"
    ldr x9, [sp, #72]
    add x0, x9, #(au_m_path_pre_len + au_m_path_reg_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, au_m_path_pre
    mov x2, #au_m_path_pre_len
    bl au_copy
    ldp x1, x2, [sp, #64]
    bl au_copy
    ADDR x1, au_m_path_reg
    mov x2, #au_m_path_reg_len
    bl au_copy
    sub x1, x0, x22
    mov x0, x22
    bl au_clear_toon
    bl SYM(error_config)
    b .aip_ret

.aip_ok:
    mov x0, #0
    b .aip_ret
.aip_not_mine:
    mov x0, #NOT_MINE
.aip_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret
END(audit_interactions_path)

// au_json_skip_ws(x0 = p, x1 = n, x2 = pos) -> x0 = new_pos. Leaf.
.p2align 2
au_json_skip_ws:
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    cmp w3, #' '
    b.eq 15f
    cmp w3, #'\t'
    b.eq 15f
    cmp w3, #'\n'
    b.eq 15f
    cmp w3, #'\r'
    b.ne 2f
15: add x2, x2, #1
    b 1b
2:  mov x0, x2
    ret

// au_json_str_end(x0 = p, x1 = n, x2 = pos_at_quote) -> x0 = pos_after_quote, or -1 if invalid. Leaf.
.p2align 2
au_json_str_end:
    add x2, x2, #1
1:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #'\\'
    b.ne 2f
    add x2, x2, #2
    b 1b
2:  cmp w3, #'"'
    b.eq 8f
    add x2, x2, #1
    b 1b
8:  add x0, x2, #1
    ret
9:  mov x0, #-1
    ret

// au_json_val_end(x0 = p, x1 = n, x2 = pos) -> x0 = pos_after_val, or -1 if invalid.
.p2align 2
au_json_val_end:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'"'
    b.ne 1f
    bl au_json_str_end
    b 10f
1:  cmp w9, #'{'
    b.eq 2f
    cmp w9, #'['
    b.ne 5f
2:  mov x22, #0                     // depth
3:  cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'"'
    b.ne 31f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl au_json_str_end
    tbnz x0, #63, 9f
    mov x21, x0
    b 3b
31: cmp w9, #'{'
    b.eq 32f
    cmp w9, #'['
    b.ne 33f
32: add x22, x22, #1
    add x21, x21, #1
    b 3b
33: cmp w9, #'}'
    b.eq 34f
    cmp w9, #']'
    b.ne 35f
34: sub x22, x22, #1
    add x21, x21, #1
    cbnz x22, 3b
    mov x0, x21
    b 10f
35: add x21, x21, #1
    b 3b
5:  cmp x21, x20
    b.hs 8f
    ldrb w9, [x19, x21]
    cmp w9, #','
    b.eq 8f
    cmp w9, #'}'
    b.eq 8f
    cmp w9, #']'
    b.eq 8f
    cmp w9, #' '
    b.eq 8f
    cmp w9, #'\t'
    b.eq 8f
    cmp w9, #'\n'
    b.eq 8f
    cmp w9, #'\r'
    b.eq 8f
    add x21, x21, #1
    b 5b
8:  mov x0, x21
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// au_line_has_dup_id(x0 = p, x1 = n) -> 1 if top-level JSON object has duplicate "id" key (or escaped key), else 0.
.p2align 2
au_line_has_dup_id:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x22, #0                     // seen_id count
    mov x2, #0
    bl au_json_skip_ws
    cmp x0, x20
    b.hs 8f
    ldrb w9, [x19, x0]
    cmp w9, #'{'
    b.ne 8f
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x21, x0
1:  cmp x21, x20
    b.hs 8f
    ldrb w9, [x19, x21]
    cmp w9, #'"'
    b.ne 8f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl au_json_str_end
    tbnz x0, #63, 8f
    mov x23, x0                     // key_end
    // Check if unescaped key == "id" (len 2, bytes 'i','d')
    sub x9, x23, x21
    cmp x9, #4                      // "\"id\""
    b.ne 2f
    ldrb w10, [x19, x21]            // '"'
    add x11, x21, #1
    ldrb w10, [x19, x11]
    cmp w10, #'i'
    b.ne 2f
    add x11, x21, #2
    ldrb w10, [x19, x11]
    cmp w10, #'d'
    b.ne 2f
    add x22, x22, #1
    cmp x22, #2
    b.hs 9f
2:  mov x0, x19
    mov x1, x20
    mov x2, x23
    bl au_json_skip_ws
    cmp x0, x20
    b.hs 8f
    ldrb w9, [x19, x0]
    cmp w9, #':'
    b.ne 8f
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl au_json_val_end
    tbnz x0, #63, 8f
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    cmp x0, x20
    b.hs 8f
    ldrb w9, [x19, x0]
    cmp w9, #','
    b.ne 8f
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x21, x0
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_copy_opt_str_field(x0 = const JSONV *obj, x1 = key_p, x2 = key_n, x3 = STR *dst) -> 0 ok, 1 wrong type (not str/null).
.p2align 2
au_copy_opt_str_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_STR
    b.ne 9f
    ldp x10, x11, [x0, #JV_A]
    stp x10, x11, [x19]
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t audit_interactions_read(const SETUP *setup, AUDIT_ENTRY **out_entries, uint64_t *out_count)
// Shared reader for `.beads/interactions.jsonl`.
// Validates interactions.jsonl path (returns br error status 7 on symlink/non-regular).
// Missing file -> *out_entries = 0, *out_count = 0, returns 0.
// Parses every valid JSON object line into arena-allocated AUDIT_ENTRY[AE_SIZE = 256B]; skips blank & malformed lines.
FN(audit_interactions_read)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = path STR
    // [sp, #112..127] = mapped file STR
    // [sp, #128..151] = VEC (entries)
    // [sp, #152..175] = JSONV val (24B)
    mov x19, x0                     // setup
    mov x20, x1                     // out_entries
    mov x21, x2                     // out_count
    str xzr, [x20]
    str xzr, [x21]
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]

    // Validate interactions.jsonl path
    mov x0, x19
    add x1, sp, #96
    bl SYM(audit_interactions_path)
    cbnz x0, .air_ret

    // Map file
    ldr x0, [sp, #96]
    add x1, sp, #112
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq .air_empty
    tbnz x0, #63, .air_not_mine

    ldp x22, x23, [sp, #112]        // cur, rem_len
    add x23, x22, x23               // end
    mov x24, #0                     // line_no

.air_line:
    cmp x22, x23
    b.hs .air_done
    add x24, x24, #1
    mov x0, x22
    sub x1, x23, x22
    bl SYM(k_line)
    mov x25, x22                    // line_p
    mov x26, x0                     // line_n
    add x22, x22, x0
    cmp x22, x23
    b.hs 1f
    add x22, x22, #1                // skip '\n'
1:  // Strip trailing '\r' (matching BufRead::lines)
    cbz x26, .air_line
    sub x9, x26, #1
    ldrb w10, [x25, x9]
    cmp w10, #'\r'
    b.ne 2f
    sub x26, x26, #1
2:  // Validate UTF-8 on every line (BufReader::lines returns InvalidData on non-UTF8)
    mov x0, x25
    mov x1, x26
    bl SYM(k_utf8)
    cbz x0, .air_not_mine

    // Skip blank line (Unicode White_Space)
    mov x0, x25
    add x1, x25, x26
    bl SYM(skip_white)
    add x9, x25, x26
    cmp x0, x9
    b.hs .air_line

    // Parse JSON line; malformed lines are skipped
    mov x0, x25
    mov x1, x26
    add x2, sp, #152
    mov x3, #0
    bl SYM(jsonv_parse)
    cbnz x0, .air_line
    ldr x9, [sp, #(152 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .air_line

    // Check duplicate "id" key on this line
    mov x0, x25
    mov x1, x26
    bl au_line_has_dup_id
    mov x27, x0                     // dup_id (0 or 1)

    // Append AUDIT_ENTRY
    add x0, sp, #128
    mov x1, #AE_SIZE
    bl au_vec_push
    mov x28, x0                     // AUDIT_ENTRY *e
    str x24, [x28, #AE_LINE]

    // Decode "id": only set AEF_HAS_ID if not dup and value is JV_STR
    cbnz x27, 10f
    add x0, sp, #152
    ADDR x1, au_k_id
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 10f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 10f
    ldp x10, x11, [x0, #JV_A]
    stp x10, x11, [x28, #AE_ID]
    ldr x9, [x28, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_ID
    str x9, [x28, #AE_FLAGS]

10: // Decode remaining string fields (best-effort)
    add x0, sp, #152
    ADDR x1, au_k_kind
    mov x2, #4
    add x3, x28, #AE_KIND
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_created_at
    mov x2, #10
    add x3, x28, #AE_CREATED_AT
    bl au_copy_opt_str_field
    ldr x9, [x28, #(AE_CREATED_AT + 8)]
    cbz x9, 11f
    ldp x0, x1, [x28, #AE_CREATED_AT]
    add x2, x28, #AE_DATE
    bl SYM(date_parse_rfc3339)
    cbnz x0, 11f
    ldr x9, [x28, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_DATE
    str x9, [x28, #AE_FLAGS]
11: add x0, sp, #152
    ADDR x1, au_k_actor
    mov x2, #5
    add x3, x28, #AE_ACTOR
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_issue_id
    mov x2, #8
    add x3, x28, #AE_ISSUE_ID
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_model
    mov x2, #5
    add x3, x28, #AE_MODEL
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_prompt
    mov x2, #6
    add x3, x28, #AE_PROMPT
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_response
    mov x2, #8
    add x3, x28, #AE_RESPONSE
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_error
    mov x2, #5
    add x3, x28, #AE_ERROR
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_tool_name
    mov x2, #9
    add x3, x28, #AE_TOOL_NAME
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_parent_id
    mov x2, #9
    add x3, x28, #AE_PARENT_ID
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_label
    mov x2, #5
    add x3, x28, #AE_LABEL
    bl au_copy_opt_str_field
    add x0, sp, #152
    ADDR x1, au_k_reason
    mov x2, #6
    add x3, x28, #AE_REASON
    bl au_copy_opt_str_field

    // exit_code
    add x0, sp, #152
    ADDR x1, au_k_exit_code
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 13f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_U64
    b.eq 12f
    cmp x9, #JV_I64
    b.ne 13f
12: ldr x10, [x0, #JV_A]
    str x10, [x28, #AE_EXIT_CODE]
    ldr x9, [x28, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_EXIT_CODE
    str x9, [x28, #AE_FLAGS]

13: // extra
    add x0, sp, #152
    ADDR x1, au_k_extra
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, .air_line
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne .air_line
    str x0, [x28, #AE_EXTRA]
    b .air_line

.air_done:
    ldp x9, x10, [sp, #128]
    str x9, [x20]
    str x10, [x21]
.air_empty:
    mov x0, #0
    b .air_ret
.air_not_mine:
    mov x0, #NOT_MINE
.air_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(audit_interactions_read)

// ============================================================================
// PID-hashed audit ID generator, stdin reader, and O_APPEND line writer
// ============================================================================

// au_new_id(x0 = STR *out): generates "int-" + 16 hex chars = sha256(nanos_le16 || counter_le8 || pid_le4)[0..8].
.p2align 2
au_new_id:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..59]  = 28-byte hash input (aligned to 32)
    // [sp, #64..95]  = 32-byte sha256 digest
    // [sp, #96..159] -> need 160B? Let's use 176B frame or store hex64 in arena!
    // Actually: allocate 64B in arena for hex64, or use stack: let's just adjust below.
    mov x19, x0                     // STR *out

    // nanos = g_ctx.now_sec * 1_000_000_000 + g_ctx.now_nsec (128-bit LE)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16      // 1_000_000_000
    mul x13, x10, x12               // lo
    umulh x14, x10, x12             // hi
    add x15, x13, x11
    cmp x15, x13
    cinc x14, x14, lo
    stp x15, x14, [sp, #32]         // nanos.to_le_bytes() [0..15]

    // counter = au_id_counter++
    ADDR x9, SYM(au_id_counter)
    ldr x10, [x9]
    str x10, [sp, #48]              // counter.to_le_bytes() [16..23]
    add x10, x10, #1
    str x10, [x9]

    // pid = sys_getpid() as u32 LE
    bl SYM(sys_getpid)
    str w0, [sp, #56]               // pid.to_le_bytes() [24..27]

    // sha256(buf, 28, digest)
    add x0, sp, #32
    mov x1, #28
    add x2, sp, #64
    bl SYM(sha256)

    // Arena-allocate 24 bytes for "int-" + 16 hex + NUL, plus 64 bytes for hex32
    mov x0, #96
    bl SYM(arena_alloc)
    mov x20, x0                     // dst (24B), dst+32 = hex64
    add x0, sp, #64
    add x1, x20, #32
    bl SYM(hex32)
    ADDR x1, au_s_int_pfx
    mov x0, x20
    mov x2, #4
    bl au_copy
    add x1, x20, #32
    mov x2, #16
    bl au_copy
    strb wzr, [x0]
    mov x9, #20
    stp x20, x9, [x19]

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// au_read_stdin(x0 = STR *out) -> 0 ok, 4 emitted VALIDATION_FAILED (>10MiB or bad UTF-8), or NOT_MINE on IO err.
.p2align 2
au_read_stdin:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // out

    mov x21, #4096                  // cap
    mov x0, x21
    bl SYM(arena_alloc)
    mov x20, x0                     // buf
    mov x22, #0                     // len
    movz x23, #0x0001
    movk x23, #0x00a0, lsl #16      // MAX_AUDIT_STDIN_BYTES + 1 = 10485761

1:  cmp x22, x23
    b.hs 4f                         // already read > MAX_AUDIT_STDIN_BYTES
    cmp x22, x21
    b.lo 2f
    lsl x9, x21, #1
    cmp x9, x23
    csel x9, x23, x9, hi
    mov x21, x9
    mov x0, x21
    bl SYM(arena_alloc)
    mov x1, x20
    mov x2, x22
    mov x20, x0
    bl au_copy
2:  mov x0, #0                      // fd = stdin
    add x1, x20, x22
    sub x2, x21, x22
    sub x9, x23, x22
    cmp x2, x9
    csel x2, x9, x2, hi
    bl SYM(sys_read)
    tbnz x0, #63, .ars_not_mine
    cbz x0, 3f                      // EOF
    add x22, x22, x0
    b 1b

3:  // Size check BEFORE UTF-8 check (matching audit.rs::read_audit_stdin_limited)
    sub x9, x23, #1                 // 10485760
    cmp x22, x9
    b.ls 5f
4:  bl au_clear_toon
    ADDR x0, au_f_stdin
    ADDR x1, au_m_stdin_max
    mov x2, #au_m_stdin_max_len
    bl SYM(error_validation)
    b .ars_ret

5:  mov x0, x20
    mov x1, x22
    bl SYM(k_utf8)
    cbnz x0, 6f
    bl au_clear_toon
    ADDR x0, au_f_stdin
    ADDR x1, au_m_stdin_utf8
    mov x2, #au_m_stdin_utf8_len
    bl SYM(error_validation)
    b .ars_ret

6:  stp x20, x22, [x19]
    mov x0, #0
    b .ars_ret
.ars_not_mine:
    mov x0, #NOT_MINE
.ars_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_open_append(x0 = const SETUP *setup, x1 = STR *path_out, x2 = int64_t *fd_out)
// Validates path (symlink/non-regular -> error_config), opens interactions.jsonl with O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW (0666).
// Returns 0 ok, 1..8 emitted error, or NOT_MINE.
.p2align 2
au_open_append:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1                     // path_out
    mov x20, x2                     // fd_out
    bl SYM(audit_interactions_path)
    cbnz x0, 9f
    ldr x0, [x19]
    NUMBER w1, (O_WRONLY | O_CREAT | AU_O_APPEND | O_NOFOLLOW)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    str x0, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// au_append_line_fd(x0 = fd, x1 = line_p, x2 = line_n) -> 0 ok, NOT_MINE on IO err. Closes fd on both paths.
.p2align 2
au_append_line_fd:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // fd
    bl SYM(write_all)
    mov x20, x0
    cbnz x20, 1f
    mov x0, x19
    bl SYM(sys_fsync)
    mov x20, x0
1:  mov x0, x19
    bl SYM(sys_close)
    cbnz x20, 8f
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// au_out_opt_str(x0 = field_lit_p, x1 = field_lit_n, x2 = const STR *val): if val->n > 0 emits field_lit + quoted(val).
.p2align 2
au_out_opt_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    ldr x9, [x19, #8]
    cbz x9, 9f
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// au_out_opt_str_always_if_set(x0 = field_lit_p, x1 = field_lit_n, x2 = const STR *val): if val->p != 0 emits field_lit + quoted(val).
// Used for --stdin AuditEntry where Option<String> may be Some("").
.p2align 2
au_out_opt_str_ptr:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    ldr x9, [x19, #0]
    cbz x9, 9f
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// au_serialize_entry(x0 = const AUDIT_ENTRY *e, x1 = STR *out_line)
// Serializes AuditEntry into compact JSON + '\n' in arena, leaving CTX_OUT_LEN unchanged.
.p2align 2
au_serialize_entry:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // e
    mov x20, x1                     // out_line
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]    // saved out_len

    // {"id":"...","kind":"...","created_at":"..."
    ADDR x0, au_j_id
    mov x1, #au_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #AE_ID]
    bl SYM(out_quoted)

    ADDR x0, au_j_kind
    mov x1, #au_j_kind_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #AE_KIND]
    bl SYM(out_quoted)

    ADDR x0, au_j_created
    mov x1, #au_j_created_len
    bl SYM(out_bytes)
    // Emit '"' + out_date(&AE_DATE) + '"'
    sub sp, sp, #16
    mov w9, #'"'
    strb w9, [sp]
    mov x0, sp
    mov x1, #1
    bl SYM(out_bytes)
    add x0, x19, #AE_DATE
    bl SYM(out_date)
    mov w9, #'"'
    strb w9, [sp]
    mov x0, sp
    mov x1, #1
    bl SYM(out_bytes)
    add sp, sp, #16

    // Optional fields in exact AuditEntry struct order
    ADDR x0, au_j_actor
    mov x1, #au_j_actor_len
    add x2, x19, #AE_ACTOR
    bl au_out_opt_str_ptr

    ADDR x0, au_j_issue_id
    mov x1, #au_j_issue_id_len
    add x2, x19, #AE_ISSUE_ID
    bl au_out_opt_str_ptr

    ADDR x0, au_j_model
    mov x1, #au_j_model_len
    add x2, x19, #AE_MODEL
    bl au_out_opt_str_ptr

    ADDR x0, au_j_prompt
    mov x1, #au_j_prompt_len
    add x2, x19, #AE_PROMPT
    bl au_out_opt_str_ptr

    ADDR x0, au_j_response
    mov x1, #au_j_response_len
    add x2, x19, #AE_RESPONSE
    bl au_out_opt_str_ptr

    ADDR x0, au_j_error
    mov x1, #au_j_error_len
    add x2, x19, #AE_ERROR
    bl au_out_opt_str_ptr

    ADDR x0, au_j_tool_name
    mov x1, #au_j_tool_name_len
    add x2, x19, #AE_TOOL_NAME
    bl au_out_opt_str_ptr

    ldr x9, [x19, #AE_FLAGS]
    tbz x9, #0, 1f
    ADDR x0, au_j_exit_code
    mov x1, #au_j_exit_code_len
    bl SYM(out_bytes)
    ldr x0, [x19, #AE_EXIT_CODE]
    bl SYM(out_i64)

1:  ADDR x0, au_j_parent_id
    mov x1, #au_j_parent_id_len
    add x2, x19, #AE_PARENT_ID
    bl au_out_opt_str_ptr

    ADDR x0, au_j_label
    mov x1, #au_j_label_len
    add x2, x19, #AE_LABEL
    bl au_out_opt_str_ptr

    ADDR x0, au_j_reason
    mov x1, #au_j_reason_len
    add x2, x19, #AE_REASON
    bl au_out_opt_str_ptr

    ldr x9, [x19, #AE_EXTRA]
    cbz x9, 2f
    ADDR x0, au_j_extra
    mov x1, #au_j_extra_len
    bl SYM(out_bytes)
    ldr x0, [x19, #AE_EXTRA]
    bl SYM(jsonv_write)

2:  ADDR x0, au_j_end_nl
    mov x1, #au_j_end_nl_len
    bl SYM(out_bytes)

    // Copy slice out of g_ctx out buffer into arena and restore CTX_OUT_LEN
    mov x0, x22
    mov x1, x20
    bl SYM(out_taken)

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Common startup for audit record / coordination / label
// ============================================================================

// au_enter(x0 = cmd_id, x1 = AU_CTX *ctx) -> 0 ok (HOLD_TWO held in ctx->AU_HOLD), 1..8 emitted error, or NOT_MINE.
.p2align 2
au_enter:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // ctx

    // Refuse non-empty RUST_LOG
    ADDR x0, au_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .ae_not_mine

1:  mov x0, x19
    add x1, x20, #AU_LINE
    bl SYM(line_command)
    cbnz x0, .ae_not_mine

    // Reject unported globals
    add x21, x20, #AU_LINE
    mov x0, x21
    mov w1, #OPT_VERBOSE
    bl SYM(line_value)
    cbnz x0, .ae_not_mine
    mov x0, x21
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .ae_not_mine

    // Validate clock bounds 0 <= sec <= 253402300799, ns < 1e9
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    tbnz x10, #63, .ae_not_mine
    movz x12, #0x417f
    movk x12, #0xfff4, lsl #16
    movk x12, #0x003a, lsl #32
    cmp x10, x12
    b.hi .ae_not_mine
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16
    cmp x11, x12
    b.hs .ae_not_mine

    // Open tracker (no blanket policy refusal; audit commands don't load policy.yaml)
    add x0, x20, #AU_SETUP
    bl SYM(setup_open_base)
    cbz x0, 2f
    cmp x0, #NOT_MINE
    b.ne .ae_ret
    // Check if definitely no tracker -> emit NOT_INITIALIZED
    bl au_detect_no_tracker
    cbz x0, .ae_not_mine
    bl au_clear_toon
    bl SYM(error_not_initialized)
    b .ae_ret

2:  bl SYM(setup_db_place)
    cbnz x0, .ae_not_mine

    // Record output flags after setup_open_base
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    mov x11, #0
    tst x10, #F_JSON
    b.eq 21f
    orr x11, x11, #1
21: tst x10, #F_QUIET
    b.eq 22f
    orr x11, x11, #2
22: str x11, [x20, #AU_FLAGS]

    // Pre-check DB if present (pending sync merge / corrupt DB -> NOT_MINE before taking locks)
    add x0, x20, #AU_SETUP
    bl au_db_precheck
    cbnz x0, .ae_not_mine

    // Resolve actor
    add x0, x20, #AU_SETUP
    add x1, x20, #AU_LINE
    add x2, x20, #AU_ACTOR
    bl SYM(write_actor)
    cbnz x0, .ae_not_mine

    // Acquire HOLD_TWO (.write.lock + .br-db-write-<hash>.lock), matching br main.rs Phase 1.5
    add x0, x20, #AU_SETUP
    mov x1, #HOLD_TWO
    add x2, x20, #AU_HOLD
    bl SYM(hold_take)
    cbnz x0, .ae_ret
    ldr x9, [x20, #AU_FLAGS]
    orr x9, x9, #4                  // has_hold
    str x9, [x20, #AU_FLAGS]

    mov x0, #0
    b .ae_ret
.ae_not_mine:
    mov x0, #NOT_MINE
.ae_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// au_leave(x0 = AU_CTX *ctx, x1 = rc) -> x0 = rc (drops hold if taken, clears F_TOON if rc > 0).
.p2align 2
au_leave:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #AU_FLAGS]
    tbz x9, #2, 1f
    add x0, x19, #AU_HOLD
    bl SYM(hold_drop)
1:  cmp x20, #0
    b.le 2f
    bl au_clear_toon
2:  mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// `br audit record`
// ============================================================================

// au_check_record_raw(x0 = raw_p, x1 = raw_n) -> 0 ok, 1..8 emitted serde error (exit_code range/-0), or NOT_MINE (dup known key).
// Scans top-level JSON object keys of raw_p[0..raw_n) (already proven valid JSON object by jsonv_parse).
.p2align 2
au_check_record_raw:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = seen_mask (15 bits for au_known_keys[0..14])
    mov x19, x0                     // p
    mov x20, x1                     // n
    str xzr, [sp, #96]

    mov x2, #0
    bl au_json_skip_ws
    cmp x0, x20
    b.hs .acrr_ok
    ldrb w9, [x19, x0]
    cmp w9, #'{'
    b.ne .acrr_ok
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x21, x0

.acrr_loop:
    cmp x21, x20
    b.hs .acrr_ok
    ldrb w9, [x19, x21]
    cmp w9, #'"'
    b.ne .acrr_ok
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl au_json_str_end
    tbnz x0, #63, .acrr_not_mine
    mov x22, x0                     // key_end

    // Reject backslash in top-level key conservatively -> NOT_MINE
    add x23, x19, x21
    add x23, x23, #1                // key_p = raw_p + key_start + 1
    sub x24, x22, x21
    sub x24, x24, #2                // key_n = key_end - key_start - 2
    mov x9, #0
1:  cmp x9, x24
    b.hs 2f
    ldrb w10, [x23, x9]
    cmp w10, #'\\'
    b.eq .acrr_not_mine
    add x9, x9, #1
    b 1b

2:  // Check if key is one of the 15 known AuditEntry fields
    ADDR x25, au_known_keys
    mov x26, #0                     // field index
    mov x27, #-1                    // matched index
21: add x9, x25, x26, lsl #4
    ldp x2, x3, [x9]
    cbz x2, 23f
    mov x0, x23
    mov x1, x24
    bl au_memeq
    cbnz x0, 22f
    add x26, x26, #1
    b 21b
22: mov x27, x26
    // Check duplicate known key
    ldr x9, [sp, #96]
    mov x10, #1
    lsl x10, x10, x27
    tst x9, x10
    b.ne .acrr_not_mine
    orr x9, x9, x10
    str x9, [sp, #96]

23: // Skip ':' and whitespace to value start
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl au_json_skip_ws
    cmp x0, x20
    b.hs .acrr_not_mine
    ldrb w9, [x19, x0]
    cmp w9, #':'
    b.ne .acrr_not_mine
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x25, x0                     // val_start
    mov x2, x25
    mov x0, x19
    mov x1, x20
    bl au_json_val_end
    tbnz x0, #63, .acrr_not_mine
    mov x26, x0                     // val_end

    // If field is exit_code (index 10), check -0 and i32 range
    cmp x27, #10
    b.ne .acrr_next
    sub x28, x26, x25               // val_len
    cbz x28, .acrr_not_mine
    ldrb w9, [x19, x25]
    cmp w9, #'n'                    // null
    b.eq .acrr_next
    cmp w9, #'-'
    b.eq 30f
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi .acrr_not_mine             // non-number -> NOT_MINE
30: // Reject float with '.'/'e'/'E' -> NOT_MINE
    mov x9, #0
31: cmp x9, x28
    b.hs 32f
    add x10, x25, x9
    ldrb w11, [x19, x10]
    cmp w11, #'.'
    b.eq .acrr_not_mine
    cmp w11, #'e'
    b.eq .acrr_not_mine
    cmp w11, #'E'
    b.eq .acrr_not_mine
    add x9, x9, #1
    b 31b

32: // Compute 1-based line (x23) and 1-based column of last byte val_end-1 (x24)
    sub x9, x26, #1                 // last = val_end - 1
    mov x23, #1                     // line_no
    mov x10, #0                     // line_start
    mov x11, #0
33: cmp x11, x9
    b.hs 34f
    ldrb w12, [x19, x11]
    cmp w12, #10
    b.ne 335f
    add x23, x23, #1
    add x10, x11, #1
335:
    add x11, x11, #1
    b 33b
34: sub x24, x9, x10
    add x24, x24, #1                // col

    // Check "-0"
    cmp x28, #2
    b.ne 35f
    ldrb w9, [x19, x25]
    cmp w9, #'-'
    b.ne 35f
    add x10, x25, #1
    ldrb w9, [x19, x10]
    cmp w9, #'0'
    b.ne 35f
    // Emit serde error for -0: "invalid type: floating point `-0.0`, expected i32 at line L column C"
    mov x0, #160
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, au_m_neg0_pre
    mov x2, #au_m_neg0_pre_len
    bl au_copy
    mov x1, x23
    bl au_put_dec
    ADDR x1, au_m_col
    mov x2, #au_m_col_len
    bl au_copy
    mov x1, x24
    bl au_put_dec
    sub x1, x0, x21
    mov x0, x21
    bl au_clear_toon
    bl SYM(error_json)
    b .acrr_ret

35: // Check if integer fits in i32 (and check it fits in u64/i64; else serde treats as f64 -> NOT_MINE)
    add x9, x19, x25                // num_p
    ldrb w10, [x9]
    cmp w10, #'-'
    b.eq 36f
    // Unsigned: parse u64 with overflow check
    mov x11, #0
    mov x12, #0                     // idx
    mov x13, #10
    movz x14, #0x0000
    movk x14, #0x8000, lsl #16      // 2147483648
351:
    cmp x12, x28
    b.hs 355f
    ldrb w15, [x9, x12]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi .acrr_not_mine
    // Check u64 overflow: if x11 > 1844674407370955161 -> overflow
    mov x0, #0xffffffffffffffff
    udiv x0, x0, x13
    cmp x11, x0
    b.hi .acrr_not_mine
    mul x16, x11, x13
    add x17, x16, x15
    cmp x17, x16
    b.lo .acrr_not_mine
    mov x11, x17
    add x12, x12, #1
    b 351b
355:
    cmp x11, x14
    b.lo .acrr_next                 // fits in 0..2147483647
    b 37f                           // fits in u64, outside i32 -> emit error!

36: // Negative: parse magnitude <= 2^63 (i64::MIN)
    mov x11, #0
    mov x12, #1
    mov x13, #10
    movz x14, #0x0000
    movk x14, #0x8000, lsl #16      // 2147483648
    mov x0, #1
    lsl x0, x0, #63                 // 0x8000000000000000
    udiv x1, x0, x13                // max_div10
361:
    cmp x12, x28
    b.hs 365f
    ldrb w15, [x9, x12]
    sub w15, w15, #'0'
    cmp w15, #9
    b.hi .acrr_not_mine
    cmp x11, x1
    b.hi .acrr_not_mine
    mul x16, x11, x13
    add x17, x16, x15
    cmp x17, x0
    b.hi .acrr_not_mine
    mov x11, x17
    add x12, x12, #1
    b 361b
365:
    cmp x11, x14
    b.ls .acrr_next                 // fits in -2147483648..0

37: // Emit "invalid value: integer `<num>`, expected i32 at line L column C"
    add x0, x28, #128
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, au_m_int_pre
    mov x2, #au_m_int_pre_len
    bl au_copy
    add x1, x19, x25
    mov x2, x28
    bl au_copy
    ADDR x1, au_m_int_mid
    mov x2, #au_m_int_mid_len
    bl au_copy
    mov x1, x23
    bl au_put_dec
    ADDR x1, au_m_col
    mov x2, #au_m_col_len
    bl au_copy
    mov x1, x24
    bl au_put_dec
    sub x1, x0, x21
    mov x0, x21
    bl au_clear_toon
    bl SYM(error_json)
    b .acrr_ret

.acrr_next:
    mov x0, x19
    mov x1, x20
    mov x2, x26
    bl au_json_skip_ws
    cmp x0, x20
    b.hs .acrr_ok
    ldrb w9, [x19, x0]
    cmp w9, #','
    b.ne .acrr_ok
    add x2, x0, #1
    mov x0, x19
    mov x1, x20
    bl au_json_skip_ws
    mov x21, x0
    b .acrr_loop

.acrr_ok:
    mov x0, #0
    b .acrr_ret
.acrr_not_mine:
    mov x0, #NOT_MINE
.acrr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// au_opt_cli_clean(x0 = const LINE *, w1 = opt_slot, x2 = STR *dst): sets *dst if option present and trimmed non-empty.
.p2align 2
au_opt_cli_clean:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    stp xzr, xzr, [x19]
    bl SYM(line_value)
    cbz x0, 9f
    mov x20, x0
    bl au_c_len
    stp x20, x0, [x19]
    mov x0, x19
    bl SYM(text_trim)
    ldr x9, [x19, #8]
    cbnz x9, 9f
    stp xzr, xzr, [x19]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cmd_audit_record(void)
FN(cmd_audit_record)
    sub sp, sp, #(176 + AE_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = stdin STR / line_buf STR
    // [sp, #80..95]   = trimmed STR
    // [sp, #96..119]  = JSONV val (24B)
    // [sp, #120..151] = JSONV_ERR (32B)
    // [sp, #152..159] = fd
    // [sp, #160..175] = scratch STR
    // [sp, #176..]    = AUDIT_ENTRY (256B)

    mov x0, #AU_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // AU_CTX *ctx

    mov x0, #CMD_AUDIT_RECORD
    mov x1, x19
    bl au_enter
    cbnz x0, .car_ret

    // Zero AUDIT_ENTRY on stack
    add x20, sp, #176
    mov x9, #0
0:  add x10, x20, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #AE_SIZE
    b.lo 0b

    // Check --stdin
    add x0, x19, #AU_LINE
    mov w1, #OPT_STDIN
    bl SYM(line_flag)
    cbz x0, .car_cli

    // ---- --stdin path ----
    add x0, sp, #64
    bl au_read_stdin
    cbnz x0, .car_done_rc

    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_trim)
    ldr x9, [sp, #88]
    cbnz x9, 10f
    ADDR x0, au_f_stdin
    ADDR x1, au_m_stdin_empty
    mov x2, #au_m_stdin_empty_len
    bl SYM(error_validation)
    b .car_done_rc

10: // Strict JSON parse via jsonv_parse
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    add x3, sp, #120
    bl SYM(jsonv_parse)
    cbz x0, 11f
    ldp x0, x1, [sp, #(120 + JERR_MSG)]
    bl SYM(error_json)
    b .car_done_rc

11: ldr x9, [sp, #(96 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .car_not_mine

    // Check duplicate known keys & exit_code range / -0
    ldp x0, x1, [sp, #80]
    bl au_check_record_raw
    cbnz x0, .car_done_rc

    // Extract required `kind` (must exist and be JV_STR)
    add x0, sp, #96
    ADDR x1, au_k_kind
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, .car_not_mine
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .car_not_mine
    ldp x10, x11, [x0, #JV_A]
    stp x10, x11, [x20, #AE_KIND]

    // Extract optional string fields (must be JV_STR or JV_NULL if present)
    add x0, sp, #96
    ADDR x1, au_k_id
    mov x2, #2
    add x3, x20, #AE_ID
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_actor
    mov x2, #5
    add x3, x20, #AE_ACTOR
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_issue_id
    mov x2, #8
    add x3, x20, #AE_ISSUE_ID
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_model
    mov x2, #5
    add x3, x20, #AE_MODEL
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_prompt
    mov x2, #6
    add x3, x20, #AE_PROMPT
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_response
    mov x2, #8
    add x3, x20, #AE_RESPONSE
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_error
    mov x2, #5
    add x3, x20, #AE_ERROR
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_tool_name
    mov x2, #9
    add x3, x20, #AE_TOOL_NAME
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_parent_id
    mov x2, #9
    add x3, x20, #AE_PARENT_ID
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_label
    mov x2, #5
    add x3, x20, #AE_LABEL
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    add x0, sp, #96
    ADDR x1, au_k_reason
    mov x2, #6
    add x3, x20, #AE_REASON
    bl au_copy_opt_str_field
    cbnz x0, .car_not_mine

    // created_at: optional RFC3339 string or null
    add x0, sp, #96
    ADDR x1, au_k_created_at
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 12f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 12f
    cmp x9, #JV_STR
    b.ne .car_not_mine
    ldp x0, x1, [x0, #JV_A]
    add x2, x20, #AE_DATE
    bl SYM(date_parse_rfc3339)
    cbnz x0, .car_not_mine
    ldr x9, [x20, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_DATE
    str x9, [x20, #AE_FLAGS]

12: // exit_code: optional i32 or null
    add x0, sp, #96
    ADDR x1, au_k_exit_code
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 13f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 13f
    cmp x9, #JV_U64
    b.eq 125f
    cmp x9, #JV_I64
    b.ne .car_not_mine
125:
    ldr x10, [x0, #JV_A]
    str x10, [x20, #AE_EXIT_CODE]
    ldr x9, [x20, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_EXIT_CODE
    str x9, [x20, #AE_FLAGS]

13: // extra: optional JV_OBJECT or null
    add x0, sp, #96
    ADDR x1, au_k_extra
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, 14f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 14f
    cmp x9, #JV_OBJECT
    b.ne .car_not_mine
    str x0, [x20, #AE_EXTRA]

14: // Override actor with resolved CLI/config/env actor (always non-empty after write_actor)
    ldp x9, x10, [x19, #AU_ACTOR]
    cbz x10, 15f
    stp x9, x10, [x20, #AE_ACTOR]

15: // Open/create interactions.jsonl FIRST (matches br: append_entry calls ensure_interactions_file before blank-kind check!)
    add x0, x19, #AU_SETUP
    add x1, x19, #AU_PATH
    add x2, sp, #152
    bl au_open_append
    cbnz x0, .car_done_rc

    // Now trim kind; if empty, close fd and emit validation("kind", "required")
    add x0, x20, #AE_KIND
    bl SYM(text_trim)
    ldr x9, [x20, #(AE_KIND + 8)]
    cbnz x9, 16f
    ldr x0, [sp, #152]
    bl SYM(sys_close)
    ADDR x0, au_f_kind
    ADDR x1, au_m_required
    mov x2, #au_m_required_len
    bl SYM(error_validation)
    b .car_done_rc

16: // If id absent or blank, mint PID-hashed id; else preserve entry.id verbatim
    ldp x9, x10, [x20, #AE_ID]
    cbz x9, 165f
    stp x9, x10, [sp, #160]
    add x0, sp, #160
    bl SYM(text_trim)
    ldr x9, [sp, #168]
    cbnz x9, 17f
165:
    add x0, x20, #AE_ID
    bl au_new_id

17: // If created_at absent, use g_ctx now
    ldr x9, [x20, #AE_FLAGS]
    tbnz x9, #1, .car_write
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [x20, #AE_DATE]
    str w11, [x20, #(AE_DATE + 8)]
    str wzr, [x20, #(AE_DATE + 12)]
    b .car_write

    // ---- CLI flags path (no --stdin) ----
.car_cli:
    add x21, x19, #AU_LINE
    mov x0, x21
    mov w1, #OPT_KIND
    add x2, x20, #AE_KIND
    bl au_opt_cli_clean
    ldr x9, [x20, #(AE_KIND + 8)]
    cbnz x9, 20f
    ADDR x0, au_f_kind
    ADDR x1, au_m_required
    mov x2, #au_m_required_len
    bl SYM(error_validation)
    b .car_done_rc

20: // Validate UTF-8 of all CLI strings before touching interactions.jsonl
    mov x0, x21
    mov w1, #OPT_ISSUE_ID
    add x2, x20, #AE_ISSUE_ID
    bl au_opt_cli_clean
    mov x0, x21
    mov w1, #OPT_MODEL
    add x2, x20, #AE_MODEL
    bl au_opt_cli_clean
    mov x0, x21
    mov w1, #OPT_PROMPT
    add x2, x20, #AE_PROMPT
    bl au_opt_cli_clean
    mov x0, x21
    mov w1, #OPT_RESPONSE
    add x2, x20, #AE_RESPONSE
    bl au_opt_cli_clean
    mov x0, x21
    mov w1, #OPT_ERROR
    add x2, x20, #AE_ERROR
    bl au_opt_cli_clean
    mov x0, x21
    mov w1, #OPT_TOOL_NAME
    add x2, x20, #AE_TOOL_NAME
    bl au_opt_cli_clean

    // --exit-code (already validated as i32 by line.S)
    mov x0, x21
    mov w1, #OPT_EXIT_CODE
    bl SYM(line_value)
    cbz x0, 21f
    add x1, x20, #AE_EXIT_CODE
    bl au_parse_i32
    cbz x0, .car_not_mine
    ldr x9, [x20, #AE_FLAGS]
    orr x9, x9, #AEF_HAS_EXIT_CODE
    str x9, [x20, #AE_FLAGS]

21: // Actor
    ldp x9, x10, [x19, #AU_ACTOR]
    stp x9, x10, [x20, #AE_ACTOR]

    // Open/create interactions.jsonl
    add x0, x19, #AU_SETUP
    add x1, x19, #AU_PATH
    add x2, sp, #152
    bl au_open_append
    cbnz x0, .car_done_rc

    // Mint id and set created_at = now
    add x0, x20, #AE_ID
    bl au_new_id
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [x20, #AE_DATE]
    str w11, [x20, #(AE_DATE + 8)]
    str wzr, [x20, #(AE_DATE + 12)]

.car_write:
    mov x0, x20
    add x1, sp, #64
    bl au_serialize_entry
    ldr x0, [sp, #152]
    ldp x1, x2, [sp, #64]
    bl au_append_line_fd
    cbnz x0, .car_done_rc

    // Emit answer
    ldr x9, [x19, #AU_FLAGS]
    tbz x9, #0, 30f
    // JSON (and TOON via main.S::toon_finish): {"id":...,"kind":...}\n
    ADDR x0, au_j_id
    mov x1, #au_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #AE_ID]
    bl SYM(out_quoted)
    ADDR x0, au_j_kind
    mov x1, #au_j_kind_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #AE_KIND]
    bl SYM(out_quoted)
    ADDR x0, au_j_end_nl
    mov x1, #au_j_end_nl_len
    bl SYM(out_bytes)
    b 39f

30: // Plain text (unless -q)
    tbnz x9, #1, 39f
    ldp x0, x1, [x20, #AE_ID]
    bl SYM(out_bytes)
    mov w9, #'\n'
    strb w9, [sp, #160]
    add x0, sp, #160
    mov x1, #1
    bl SYM(out_bytes)

39: mov x0, #0
    b .car_done_rc
.car_not_mine:
    mov x0, #NOT_MINE
.car_done_rc:
    mov x1, x0
    mov x0, x19
    bl au_leave
.car_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + AE_SIZE)
    ret
END(cmd_audit_record)

// ============================================================================
// `br audit coordination`
// ============================================================================

// au_bounded_clean(x0 = const STR *in, x1 = max_chars, x2 = STR *out)
// Equivalent to audit.rs::bounded_clean_text: trim -> sanitize_terminal_inline -> truncate to max_chars Unicode scalars with "...".
.p2align 2
au_bounded_clean:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = tmp STR
    mov x19, x1                     // max_chars
    mov x20, x2                     // out
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl SYM(text_trim)
    add x0, sp, #48
    bl SYM(text_clean)

    // Count UTF-8 codepoints (bytes with (b & 0xc0) != 0x80) and locate byte cut at keep = max_chars - 3
    ldp x21, x22, [sp, #48]         // p, n
    sub x9, x19, #3                 // keep (max_chars >= 256 so >= 3)
    mov x10, #0                     // byte idx
    mov x11, #0                     // char count
    mov x12, #0                     // byte offset after `keep` chars
1:  cmp x10, x22
    b.hs 2f
    ldrb w13, [x21, x10]
    and w14, w13, #0xc0
    cmp w14, #0x80
    b.eq 15f
    cmp x11, x9
    b.ne 12f
    mov x12, x10                    // start of char #keep -> cut before it
12: add x11, x11, #1
15: add x10, x10, #1
    b 1b
2:  cmp x11, x19
    b.hi 3f
    stp x21, x22, [x20]
    b 9f
3:  // Allocate keep_bytes + 3 + 1 (save x12 across arena_alloc in x19)
    mov x19, x12
    add x0, x19, #4
    bl SYM(arena_alloc)
    mov x9, x0                      // dst
    mov x1, x21
    mov x2, x19
    bl au_copy
    ADDR x1, au_s_dots
    mov x2, #3
    bl au_copy
    strb wzr, [x0]
    sub x10, x0, x9
    stp x9, x10, [x20]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_write_norm_jsonv(x0 = const JSONV *v)
// Recursively writes compact JSON with object keys sorted by UTF-8 byte order (stable_snapshot_hash).
.p2align 2
au_write_norm_jsonv:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..71] = 1-byte char scratch
    mov x19, x0
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.eq .awnj_arr
    cmp x9, #JV_OBJECT
    b.eq .awnj_obj
    bl SYM(jsonv_write)
    b .awnj_ret

.awnj_arr:
    mov w9, #'['
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #JV_A]      // items*, count
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    cbz x22, 15f
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
15: mov x9, #JV_SIZE
    madd x0, x22, x9, x20
    bl au_write_norm_jsonv
    add x22, x22, #1
    b 1b
2:  mov w9, #']'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    b .awnj_ret

.awnj_obj:
    mov w9, #'{'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #JV_A]      // JSONV_KV *, count
    cbz x21, 9f
    // Build index array of pointers [0..count) in arena and insertion-sort by key (k_compare)
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // JSONV_KV **ptrs
    mov x9, #0
    mov x10, #JVKV_SIZE
3:  cmp x9, x21
    b.hs 4f
    madd x11, x9, x10, x20
    str x11, [x22, x9, lsl #3]
    add x9, x9, #1
    b 3b
4:  mov x23, #1                     // i = 1
41: cmp x23, x21
    b.hs 5f
    mov x24, x23                    // j = i
42: cbz x24, 44f
    sub x9, x24, #1
    ldr x0, [x22, x9, lsl #3]       // &ptrs[j-1]->key (offset 0)
    ldr x1, [x22, x24, lsl #3]      // &ptrs[j]->key
    bl SYM(k_compare)
    cmp x0, #0
    b.le 44f
    sub x9, x24, #1
    ldr x10, [x22, x9, lsl #3]
    ldr x11, [x22, x24, lsl #3]
    str x11, [x22, x9, lsl #3]
    str x10, [x22, x24, lsl #3]
    sub x24, x24, #1
    b 42b
44: add x23, x23, #1
    b 41b

5:  mov x23, #0
51: cmp x23, x21
    b.hs 9f
    cbz x23, 52f
    mov w9, #','
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
52: ldr x24, [x22, x23, lsl #3]
    ldp x0, x1, [x24, #JVKV_KEY]
    bl SYM(out_quoted)
    mov w9, #':'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    add x0, x24, #JVKV_VAL
    bl au_write_norm_jsonv
    add x23, x23, #1
    b 51b

9:  mov w9, #'}'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
.awnj_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// au_coord_collect_claims(x0 = const JSONV *v, x1 = VEC *claims_vec) -> 0 ok, or 4 emitted validation error.
.p2align 2
au_coord_collect_claims:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // v
    mov x20, x1                     // claims_vec (elems: JSONV, 24B)
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.eq 10f
    cmp x9, #JV_OBJECT
    b.ne 80f

    // Object: check "claims" key first
    mov x0, x19
    ADDR x1, au_k_claims
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 20f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.eq 15f
    ADDR x0, au_f_claims
    ADDR x1, au_m_claims_arr
    mov x2, #au_m_claims_arr_len
    bl SYM(error_validation)
    b .accc_ret

15: // Extend claims_vec with elements of claims array (not recursive; matches audit.rs::coordination_claims_from_value)
    ldp x21, x22, [x0, #JV_A]       // items*, count
    mov x23, #0
16: cmp x23, x22
    b.hs .accc_ok
    mov x0, x20
    mov x1, #JV_SIZE
    bl au_vec_push
    mov x9, #JV_SIZE
    madd x10, x23, x9, x21
    ldp x11, x12, [x10, #0]
    ldr x13, [x10, #16]
    stp x11, x12, [x0, #0]
    str x13, [x0, #16]
    add x23, x23, #1
    b 16b

10: // Array: recursively collect claims from each element
    ldp x21, x22, [x19, #JV_A]
    mov x23, #0
11: cmp x23, x22
    b.hs .accc_ok
    mov x9, #JV_SIZE
    madd x0, x23, x9, x21
    mov x1, x20
    bl au_coord_collect_claims
    cbnz x0, .accc_ret
    add x23, x23, #1
    b 11b

20: // Standalone claim row: must have both "issue" and "assessment" keys
    mov x0, x19
    ADDR x1, au_k_issue
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, 80f
    mov x0, x19
    ADDR x1, au_k_assessment
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 80f
    mov x0, x20
    mov x1, #JV_SIZE
    bl au_vec_push
    ldp x11, x12, [x19, #0]
    ldr x13, [x19, #16]
    stp x11, x12, [x0, #0]
    str x13, [x0, #16]
    b .accc_ok

80: ADDR x0, au_f_coord_snap
    ADDR x1, au_m_coord_shape
    mov x2, #au_m_coord_shape_len
    bl SYM(error_validation)
    b .accc_ret
.accc_ok:
    mov x0, #0
.accc_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// au_req_claim_str(x0 = const JSONV *val_or_0, x1 = const char *field_name, x2 = STR *out) -> 0 ok, or 4 emitted validation error.
.p2align 2
au_req_claim_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // field_name
    mov x20, x2                     // out
    cbz x0, 8f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 8f
    ldp x10, x11, [x0, #JV_A]
    stp x10, x11, [x20]
    mov x0, x20
    bl SYM(text_trim)
    ldr x9, [x20, #8]
    cbz x9, 8f
    mov x0, #0
    b 9f
8:  mov x0, x19
    ADDR x1, au_m_claim_req
    mov x2, #au_m_claim_req_len
    bl SYM(error_validation)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// au_claim_to_incident(x0 = const JSONV *claim, x1 = CI *out) -> 0 ok, or 4 emitted validation error.
.p2align 2
au_claim_to_incident:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = tmp STR
    mov x19, x0                     // claim
    mov x20, x1                     // out

    // /issue/id
    mov x21, #0
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 1f
    mov x0, x19
    ADDR x1, au_k_issue
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, 1f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 1f
    ADDR x1, au_k_id
    mov x2, #2
    bl SYM(jsonv_get)
    mov x21, x0
1:  mov x0, x21
    ADDR x1, au_f_issue_id
    add x2, sp, #48
    bl au_req_claim_str
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #MAX_COORD_COMMAND_CHARS
    add x2, x20, #CI_ISSUE_ID
    bl au_bounded_clean

    // /assessment
    mov x22, #0
    mov x0, x19
    ADDR x1, au_k_assessment
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 2f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 2f
    mov x22, x0

2:  // /assessment/classification
    mov x0, #0
    cbz x22, 25f
    mov x0, x22
    ADDR x1, au_k_classif
    mov x2, #14
    bl SYM(jsonv_get)
25: ADDR x1, au_f_assess_cls
    add x2, sp, #48
    bl au_req_claim_str
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #MAX_COORD_COMMAND_CHARS
    add x2, x20, #CI_CLASS
    bl au_bounded_clean

    // /assessment/recommended_action
    mov x0, #0
    cbz x22, 35f
    mov x0, x22
    ADDR x1, au_k_rec_act
    mov x2, #18
    bl SYM(jsonv_get)
35: ADDR x1, au_f_assess_act
    add x2, sp, #48
    bl au_req_claim_str
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #MAX_COORD_COMMAND_CHARS
    add x2, x20, #CI_ACTION
    bl au_bounded_clean

    // /evidence_summary
    mov x0, x19
    ADDR x1, au_k_evidence
    mov x2, #16
    bl SYM(jsonv_get)
    ADDR x1, au_f_evidence
    add x2, sp, #48
    bl au_req_claim_str
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #MAX_COORD_EVIDENCE_CHARS
    add x2, x20, #CI_EVIDENCE
    bl au_bounded_clean

    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cmd_audit_coordination(void)
FN(cmd_audit_coordination)
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = raw stdin STR
    // [sp, #112..127] = trimmed STR
    // [sp, #128..151] = VEC source_values (JSONV, 24B)
    // [sp, #152..175] = VEC claims (JSONV, 24B)
    // [sp, #176..199] = JSONV tmp (24B)
    // [sp, #200..231] = JSONV_ERR (32B)
    // [sp, #232..247] = command STR (bounded clean)
    // [sp, #248..263] = snapshot_hash STR (64 hex chars)
    // [sp, #264..287] = VEC incidents (CI, 64B)
    // [sp, #288..311] = VEC ids (STR, 16B)
    // [sp, #312..343] = sha256 digest (32B)
    // [sp, #344..351] = fd / scratch

    mov x0, #AU_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // AU_CTX *ctx

    mov x0, #CMD_AUDIT_COORDINATION
    mov x1, x19
    bl au_enter
    cbnz x0, .cac_ret

    // Zero local vectors
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    stp xzr, xzr, [sp, #152]
    str xzr, [sp, #168]
    stp xzr, xzr, [sp, #264]
    str xzr, [sp, #280]
    stp xzr, xzr, [sp, #288]
    str xzr, [sp, #304]

    // Require --stdin
    add x0, x19, #AU_LINE
    mov w1, #OPT_STDIN
    bl SYM(line_flag)
    cbnz x0, 1f
    ADDR x0, au_f_stdin
    ADDR x1, au_m_coord_need_in
    mov x2, #au_m_coord_need_in_len
    bl SYM(error_validation)
    b .cac_done_rc

1:  // Read stdin (limited 10MiB + UTF-8)
    add x0, sp, #96
    bl au_read_stdin
    cbnz x0, .cac_done_rc

    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #112]
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x9, [sp, #120]
    cbnz x9, 2f
    ADDR x0, au_f_stdin
    ADDR x1, au_m_coord_empty
    mov x2, #au_m_coord_empty_len
    bl SYM(error_validation)
    b .cac_done_rc

2:  // Try parsing trimmed stdin as a single JSON value
    ldp x0, x1, [sp, #112]
    add x2, sp, #176
    add x3, sp, #200
    bl SYM(jsonv_parse)
    cbnz x0, 5f

    // Single JSON value parsed: collect claims & push into source_values
    add x0, sp, #176
    add x1, sp, #152
    bl au_coord_collect_claims
    cbnz x0, .cac_done_rc
    add x0, sp, #128
    mov x1, #JV_SIZE
    bl au_vec_push
    ldp x9, x10, [sp, #176]
    ldr x11, [sp, #192]
    stp x9, x10, [x0, #0]
    str x11, [x0, #16]
    b 20f

5:  // Single parse failed: check if trimmed contains '\n'
    ldp x20, x21, [sp, #112]
    mov x0, x20
    mov x1, x21
    bl SYM(k_line)
    cmp x0, x21
    b.lo 6f                         // contains '\n' -> JSONL mode

    // Single-line invalid JSON: "invalid coordination JSON: <err>"
    ldp x20, x21, [sp, #(200 + JERR_MSG)]
    add x0, x21, #(au_m_coord_bad_js_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, au_m_coord_bad_js
    mov x2, #au_m_coord_bad_js_len
    bl au_copy
    mov x1, x20
    mov x2, x21
    bl au_copy
    sub x2, x0, x22
    ADDR x0, au_f_stdin
    mov x1, x22
    bl SYM(error_validation)
    b .cac_done_rc

6:  // Multi-line JSONL mode over raw stdin (matching raw.lines().enumerate())
    ldp x20, x21, [sp, #96]
    add x21, x20, x21               // end
    mov x22, #0                     // 1-based line_no
61: cmp x20, x21
    b.hs 20f
    add x22, x22, #1
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    mov x23, x20                    // line_p
    mov x24, x0                     // line_n
    add x20, x20, x0
    cmp x20, x21
    b.hs 62f
    add x20, x20, #1                // skip '\n'
62: cbz x24, 61b
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #'\r'
    b.ne 63f
    sub x24, x24, #1
63: stp x23, x24, [sp, #112]
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x9, [sp, #120]
    cbz x9, 61b                     // skip blank line

    ldp x0, x1, [sp, #112]
    add x2, sp, #176
    add x3, sp, #200
    bl SYM(jsonv_parse)
    cbz x0, 64f
    // "line <N> is not valid coordination JSON: <err>"
    ldp x25, x26, [sp, #(200 + JERR_MSG)]
    add x0, x26, #(au_m_coord_line_len + au_m_coord_line_mid_len + 32)
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x1, au_m_coord_line
    mov x2, #au_m_coord_line_len
    bl au_copy
    mov x1, x22
    bl au_put_dec
    ADDR x1, au_m_coord_line_mid
    mov x2, #au_m_coord_line_mid_len
    bl au_copy
    mov x1, x25
    mov x2, x26
    bl au_copy
    sub x2, x0, x27
    ADDR x0, au_f_stdin
    mov x1, x27
    bl SYM(error_validation)
    b .cac_done_rc

64: add x0, sp, #176
    add x1, sp, #152
    bl au_coord_collect_claims
    cbnz x0, .cac_done_rc
    add x0, sp, #128
    mov x1, #JV_SIZE
    bl au_vec_push
    ldp x9, x10, [sp, #176]
    ldr x11, [sp, #192]
    stp x9, x10, [x0, #0]
    str x11, [x0, #16]
    b 61b

20: // Compute stable_snapshot_hash(&source_values): wrap as JV_ARRAY, serialize sorted, sha256 + hex32
    mov x9, #JV_ARRAY
    str x9, [sp, #(176 + JV_KIND)]
    ldp x10, x11, [sp, #128]        // source_values ptr, len
    stp x10, x11, [sp, #(176 + JV_A)]

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    add x0, sp, #176
    bl au_write_norm_jsonv
    // Hash bytes directly in out buffer [x21 .. cur_len), then restore CTX_OUT_LEN
    ldr x9, [x20, #CTX_OUT_PTR]
    ldr x10, [x20, #CTX_OUT_LEN]
    add x0, x9, x21
    sub x1, x10, x21
    add x2, sp, #312                // digest[32]
    bl SYM(sha256)
    str x21, [x20, #CTX_OUT_LEN]

    mov x0, #65
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, sp, #312
    mov x1, x22
    bl SYM(hex32)
    strb wzr, [x22, #64]
    mov x9, #64
    stp x22, x9, [sp, #248]         // snapshot_hash STR

    // Extract & bound --command (default "br coordination status")
    add x0, x19, #AU_LINE
    mov w1, #OPT_COMMAND
    bl SYM(line_value)
    cbnz x0, 21f
    ADDR x9, au_s_def_cmd
    mov x10, #22
    b 22f
21: mov x20, x0
    bl au_c_len
    mov x9, x20
    mov x10, x0
22: stp x9, x10, [sp, #112]
    add x0, sp, #112
    mov x1, #MAX_COORD_COMMAND_CHARS
    add x2, sp, #232                // command STR
    bl au_bounded_clean

    // Validate ALL claims -> incidents BEFORE touching interactions.jsonl
    ldp x20, x21, [sp, #152]        // claims*, nclaims
    mov x22, #0
25: cmp x22, x21
    b.hs 30f
    add x0, sp, #264
    mov x1, #CI_SIZE
    bl au_vec_push
    mov x23, x0
    mov x9, #JV_SIZE
    madd x0, x22, x9, x20
    mov x1, x23
    bl au_claim_to_incident
    cbnz x0, .cac_done_rc
    add x22, x22, #1
    b 25b

30: // Append one coordination_incident line per incident (0 incidents -> never touches interactions.jsonl!)
    ldp x20, x21, [sp, #264]        // incidents*, nincidents
    cbz x21, 50f
    mov x22, #0
31: cmp x22, x21
    b.hs 50f
    lsl x9, x22, #6                 // * CI_SIZE (64)
    add x23, x20, x9                // CI *inc

    // Open/validate interactions.jsonl for append
    add x0, x19, #AU_SETUP
    add x1, x19, #AU_PATH
    add x2, sp, #344
    bl au_open_append
    cbnz x0, .cac_done_rc

    // Mint id and push onto ids vec
    add x0, sp, #288
    mov x1, #16
    bl au_vec_push
    mov x24, x0                     // STR *id_slot
    bl au_new_id

    // Build whole JSON line in out buffer, copy via out_taken, write once + fsync
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]    // saved out_len

    ADDR x0, au_j_id
    mov x1, #au_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24]
    bl SYM(out_quoted)

    ADDR x0, au_j_kind
    mov x1, #au_j_kind_len
    bl SYM(out_bytes)
    ADDR x0, au_s_coord_kind
    mov x1, #21
    bl SYM(out_quoted)

    ADDR x0, au_j_created
    mov x1, #au_j_created_len
    bl SYM(out_bytes)
    mov w9, #'"'
    strb w9, [sp, #112]
    add x0, sp, #112
    mov x1, #1
    bl SYM(out_bytes)
    // Format g_ctx now
    ldp x9, x10, [x25, #CTX_NOW_SEC]
    str x9, [sp, #112]
    str w10, [sp, #120]
    str wzr, [sp, #124]
    add x0, sp, #112
    bl SYM(out_date)
    mov w9, #'"'
    strb w9, [sp, #112]
    add x0, sp, #112
    mov x1, #1
    bl SYM(out_bytes)

    ADDR x0, au_j_actor
    mov x1, #au_j_actor_len
    add x2, x19, #AU_ACTOR
    bl au_out_opt_str

    ADDR x0, au_j_issue_id
    mov x1, #au_j_issue_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #CI_ISSUE_ID]
    bl SYM(out_quoted)

    // extra in exact br order: command, issue_id, classification, evidence_summary, snapshot_hash, suggested_action
    ADDR x0, au_j_extra_cmd
    mov x1, #au_j_extra_cmd_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #232]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_iid
    mov x1, #au_j_extra_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #CI_ISSUE_ID]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_cls
    mov x1, #au_j_extra_cls_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #CI_CLASS]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_ev
    mov x1, #au_j_extra_ev_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #CI_EVIDENCE]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_hash
    mov x1, #au_j_extra_hash_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #248]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_act
    mov x1, #au_j_extra_act_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #CI_ACTION]
    bl SYM(out_quoted)

    ADDR x0, au_j_extra_end
    mov x1, #au_j_extra_end_len
    bl SYM(out_bytes)

    mov x0, x26
    add x1, sp, #112
    bl SYM(out_taken)
    ldr x0, [sp, #344]
    ldp x1, x2, [sp, #112]
    bl au_append_line_fd
    cbnz x0, .cac_done_rc

    add x22, x22, #1
    b 31b

50: // Emit output
    ldr x9, [x19, #AU_FLAGS]
    ldp x20, x21, [sp, #288]        // ids*, nids
    tbz x9, #0, 60f

    // JSON / TOON: {"recorded":N,"snapshot_hash":"...","ids":[...]}\n
    ADDR x0, au_j_rec_cnt
    mov x1, #au_j_rec_cnt_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ADDR x0, au_j_rec_hash
    mov x1, #au_j_rec_hash_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #248]
    bl SYM(out_quoted)
    ADDR x0, au_j_rec_ids
    mov x1, #au_j_rec_ids_len
    bl SYM(out_bytes)
    mov x22, #0
51: cmp x22, x21
    b.hs 52f
    cbz x22, 515f
    mov w9, #','
    strb w9, [sp, #112]
    add x0, sp, #112
    mov x1, #1
    bl SYM(out_bytes)
515:
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x22, x22, #1
    b 51b
52: ADDR x0, au_j_rec_end
    mov x1, #au_j_rec_end_len
    bl SYM(out_bytes)
    b 69f

60: // Plain text (unless -q)
    tbnz x9, #1, 69f
    cbnz x21, 61f
    ADDR x0, au_m_coord_zero
    mov x1, #au_m_coord_zero_len
    bl SYM(out_bytes)
    b 69f
61: mov x22, #0
62: cmp x22, x21
    b.hs 69f
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    mov w9, #'\n'
    strb w9, [sp, #112]
    add x0, sp, #112
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 62b

69: mov x0, #0
.cac_done_rc:
    mov x1, x0
    mov x0, x19
    bl au_leave
.cac_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret
END(cmd_audit_coordination)

// ============================================================================
// `br audit label`
// ============================================================================

// cmd_audit_label(void)
FN(cmd_audit_label)
    sub sp, sp, #(128 + AE_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = entries_ptr, entries_count
    // [sp, #80..95]   = line_buf STR
    // [sp, #96..103]  = fd
    // [sp, #104..119] = scratch
    // [sp, #128..]    = AUDIT_ENTRY (256B)

    mov x0, #AU_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // AU_CTX *ctx

    mov x0, #CMD_AUDIT_LABEL
    mov x1, x19
    bl au_enter
    cbnz x0, .cal_ret

    // Zero AUDIT_ENTRY
    add x20, sp, #128
    mov x9, #0
0:  add x10, x20, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #AE_SIZE
    b.lo 0b

    // 1. Validate --label non-empty after trim
    add x21, x19, #AU_LINE
    mov x0, x21
    mov w1, #OPT_LABEL
    add x2, x20, #AE_LABEL
    bl au_opt_cli_clean
    ldr x9, [x20, #(AE_LABEL + 8)]
    cbnz x9, 1f
    ADDR x0, au_f_label
    ADDR x1, au_m_required
    mov x2, #au_m_required_len
    bl SYM(error_validation)
    b .cal_done_rc

1:  // 2. Validate positional entry_id non-empty after trim
    ldr w9, [x21, #L_NWORDS]
    cmp w9, #1
    b.ne .cal_not_mine
    ldr x9, [x21, #L_WORDS]
    ldr x22, [x9]
    mov x0, x22
    bl au_c_len
    stp x22, x0, [x20, #AE_PARENT_ID]
    add x0, x20, #AE_PARENT_ID
    bl SYM(text_trim)
    ldr x9, [x20, #(AE_PARENT_ID + 8)]
    cbnz x9, 2f
    ADDR x0, au_f_entry_id
    ADDR x1, au_m_required
    mov x2, #au_m_required_len
    bl SYM(error_validation)
    b .cal_done_rc

2:  // 3. Check parent_id exists in interactions.jsonl using shared audit_interactions_read
    add x0, x19, #AU_SETUP
    add x1, sp, #64
    add x2, sp, #72
    bl SYM(audit_interactions_read)
    cbnz x0, .cal_done_rc

    ldp x22, x23, [sp, #64]         // entries*, count
    mov x24, #0
3:  cmp x24, x23
    b.hs 4f
    mov x9, #AE_SIZE
    madd x10, x24, x9, x22
    ldr x11, [x10, #AE_FLAGS]
    tbz x11, #2, 35f                // AEF_HAS_ID must be set
    ldp x0, x1, [x10, #AE_ID]
    ldp x2, x3, [x20, #AE_PARENT_ID]
    bl au_memeq
    cbnz x0, 5f                     // found!
35: add x24, x24, #1
    b 3b

4:  // Not found: "Audit entry '<parent_id>' not found"
    ldr x9, [x20, #(AE_PARENT_ID + 8)]
    add x0, x9, #(au_m_entry_pre_len + au_m_entry_suf_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, au_m_entry_pre
    mov x2, #au_m_entry_pre_len
    bl au_copy
    ldp x1, x2, [x20, #AE_PARENT_ID]
    bl au_copy
    ADDR x1, au_m_entry_suf
    mov x2, #au_m_entry_suf_len
    bl au_copy
    sub x2, x0, x22
    ADDR x0, au_f_entry_id
    mov x1, x22
    bl SYM(error_validation)
    b .cal_done_rc

5:  // 4. Optional --reason (trimmed, omitted if empty)
    mov x0, x21
    mov w1, #OPT_REASON
    add x2, x20, #AE_REASON
    bl au_opt_cli_clean

    // Build AuditEntry: id, kind="label", created_at=now, actor, parent_id, label, reason
    add x0, x19, #AU_SETUP
    add x1, x19, #AU_PATH
    add x2, sp, #96
    bl au_open_append
    cbnz x0, .cal_done_rc

    add x0, x20, #AE_ID
    bl au_new_id
    ADDR x9, au_s_label_kind
    mov x10, #5
    stp x9, x10, [x20, #AE_KIND]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [x20, #AE_DATE]
    str w11, [x20, #(AE_DATE + 8)]
    str wzr, [x20, #(AE_DATE + 12)]
    ldp x9, x10, [x19, #AU_ACTOR]
    stp x9, x10, [x20, #AE_ACTOR]

    mov x0, x20
    add x1, sp, #80
    bl au_serialize_entry
    ldr x0, [sp, #96]
    ldp x1, x2, [sp, #80]
    bl au_append_line_fd
    cbnz x0, .cal_done_rc

    // Emit answer
    ldr x9, [x19, #AU_FLAGS]
    tbz x9, #0, 60f
    // JSON / TOON: {"id":...,"parent_id":...,"label":...}\n
    ADDR x0, au_j_id
    mov x1, #au_j_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #AE_ID]
    bl SYM(out_quoted)
    ADDR x0, au_j_parent_id
    mov x1, #au_j_parent_id_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #AE_PARENT_ID]
    bl SYM(out_quoted)
    ADDR x0, au_j_label
    mov x1, #au_j_label_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20, #AE_LABEL]
    bl SYM(out_quoted)
    ADDR x0, au_j_end_nl
    mov x1, #au_j_end_nl_len
    bl SYM(out_bytes)
    b 69f

60: // Plain text (unless -q)
    tbnz x9, #1, 69f
    ldp x0, x1, [x20, #AE_ID]
    bl SYM(out_bytes)
    mov w9, #'\n'
    strb w9, [sp, #104]
    add x0, sp, #104
    mov x1, #1
    bl SYM(out_bytes)

69: mov x0, #0
    b .cal_done_rc
.cal_not_mine:
    mov x0, #NOT_MINE
.cal_done_rc:
    mov x1, x0
    mov x0, x19
    bl au_leave
.cal_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + AE_SIZE)
    ret
END(cmd_audit_label)

// ============================================================================
// Top-level dispatcher: cmd_audit
// ============================================================================

// int64_t cmd_audit(void): dispatches record, coordination, label; returns NOT_MINE for log/summary (owned by panels).
FN(cmd_audit)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_AUDIT_RECORD
    b.eq 1f
    cmp x0, #CMD_AUDIT_COORDINATION
    b.eq 2f
    cmp x0, #CMD_AUDIT_LABEL
    b.eq 3f
    cmp x0, #CMD_AUDIT_LOG
    b.eq 4f
    cmp x0, #CMD_AUDIT_SUMMARY
    b.eq 5f
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
1:  ldp x29, x30, [sp], #16
    b SYM(cmd_audit_record)
2:  ldp x29, x30, [sp], #16
    b SYM(cmd_audit_coordination)
3:  ldp x29, x30, [sp], #16
    b SYM(cmd_audit_label)
4:  ldp x29, x30, [sp], #16
    b SYM(cmd_audit_log)
5:  ldp x29, x30, [sp], #16
    b SYM(cmd_audit_summary)
END(cmd_audit)

NOTE_STACK
