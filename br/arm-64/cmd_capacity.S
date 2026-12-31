// cmd_capacity.S (arm64): `br capacity exempt`, `br capacity renew`, `br capacity revoke`. cmd_exempts.S has `br capacity exemptions`.
// Rules: S30.8, S42.5, S95.5, S99.2, DISC-055, DISC-068; beads_rust v0.7.6 src/cli/commands/capacity.rs & src/storage/sqlite.rs.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"

#define S_IFMT  0170000
#define S_IFREG 0100000
#define S_IFDIR 0040000

// CHANGE & WRITE_CTX offsets (matching write.S)
#define CH_PAGER        0
#define CH_DB           8
#define CH_SETUP        16
#define CH_ACTOR        24
#define CH_NOW          40
#define CH_SIZE         64

#define WC_SET          0
#define WC_CHANGE       8
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88
#define WC_NCHANGED     96
#define WC_TOUCHED      104
#define WC_NO_FLUSH     120

// ID_RES offsets (matching ids.S)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48

// POLICY_CAP_RULE (56B) & POLICY_CAP_INFO (88B) offsets (matching api.h & policy.S)
#define PCR_NAME        0
#define PCR_IS_GROUP    16
#define PCR_STATUSES    24
#define PCR_NSTATUSES   32
#define PCR_SOFT        40
#define PCR_HARD        48
#define PCR_SIZE        56

#define PCI_RULES       0
#define PCI_NRULES      8
#define PCI_PROVS       16
#define PCI_NPROVS      24
#define PCI_MODE        32
#define PCI_ACTIVE      48
#define PCI_HAS_ACTING  56
#define PCI_HAS_OTHER   64
#define PCI_REQ_EXP     72
#define PCI_MAX_TTL     80
#define PCI_SIZE        88

// YAML_NODE (32B) & YAML_ENTRY (64B) offsets (matching api.h & policy.S)
#define YAML_NULL       0
#define YAML_BOOL       1
#define YAML_SCALAR     2
#define YAML_SEQ        3
#define YAML_MAP        4
#define YN_KIND         0
#define YN_DATA         8
#define YN_LEN          16
#define YN_FLAGS        24
#define YN_SIZE         32
#define YE_KEY_P        0
#define YE_KEY_N        8
#define YE_IS_STR       16
#define YE_VAL          32
#define YE_SIZE         64

// DATE_ERR_* (matching api.h & dates.S)
#define DATE_OK         0

// Capacity table/index rootpages collected from sqlite_master (32B)
#define RT_CE           0       // capacity_exemptions
#define RT_IDX_CE_PK    4       // sqlite_autoindex_capacity_exemptions_1
#define RT_IDX_CE_CAP   8       // idx_capacity_exemptions_capacity
#define RT_CEH          12      // capacity_exemption_history
#define RT_IDX_CEH_ISS  16      // idx_capacity_exemption_history_issue
#define RT_SIZE         32

// Existing exemption row decoded from capacity_exemptions (208B)
#define EX_FOUND        0       // u64: 1 if found
#define EX_ROWID        8       // i64
#define EX_PROVIDER     16      // STR (16)
#define EX_REASON       32      // STR (16)
#define EX_GRANTED_BY   48      // STR (16)
#define EX_GRANTED_AT   64      // STR (16)
#define EX_EXPIRES_AT   80      // STR (16; p==0 if NULL)
#define EX_ENDED_AT     96      // STR (16; p==0 if NULL)
#define EX_ENDED_ACT    112     // STR (16; p==0 if NULL)
#define EX_ENDED_BY     128     // STR (16; p==0 if NULL)
#define EX_WANT_IID     144     // STR (16) search key
#define EX_WANT_KIND    160     // STR (16) search key
#define EX_WANT_NAME    176     // STR (16) search key
#define EX_SIZE         192

// CAP_CTX: command state allocated in arena (zeroed)
#define CC_ACTION       0       // u64: 0=exempt, 1=renew, 2=revoke
#define CC_RAW_ID       8       // STR (16)
#define CC_RAW_STATUS   24      // STR (16)
#define CC_RAW_GROUP    40      // STR (16)
#define CC_RAW_PROV     56      // STR (16)
#define CC_RAW_REASON   72      // STR (16)
#define CC_RAW_EXPIRES  88      // STR (16)
#define CC_HAS_STATUS   104     // u32
#define CC_HAS_GROUP    108     // u32
#define CC_HAS_REASON   112     // u32
#define CC_HAS_EXPIRES  116     // u32
#define CC_IS_JSON      120     // u32
#define CC_IS_QUIET     124     // u32
#define CC_TTY_COLOR    128     // u32
#define CC_HAS_EXP_DATE 132     // u32
#define CC_EXP_DATE     136     // DATE (16)
// Output CapacityExemptionRecord fields filled by cap_apply
#define CC_OUT_IID      152     // STR (16)
#define CC_OUT_KIND     168     // STR (16)
#define CC_OUT_NAME     184     // STR (16)
#define CC_OUT_PROV     200     // STR (16)
#define CC_OUT_REASON   216     // STR (16)
#define CC_OUT_GBY      232     // STR (16)
#define CC_OUT_GAT      248     // STR (16)
#define CC_OUT_EXP      264     // STR (16; p==0 if None)
#define CC_OUT_END_AT   280     // STR (16; p==0 if None)
#define CC_OUT_END_ACT  296     // STR (16; p==0 if None)
#define CC_OUT_END_BY   312     // STR (16; p==0 if None)
#define CC_OUT_STATE    328     // STR (16)
#define CC_POLICY_READ  344     // u64: 1 once policy.yaml was read in front of the command's own words
#define CC_LINE         352     // LINE (32)
#define CC_SETUP        384     // SETUP (128)
#define CC_SIZE         512

RODATA
cp_env_rust_log:  .asciz "RUST_LOG="
cp_env_no_color:  .asciz "NO_COLOR="
cp_env_term:      .asciz "TERM="
cp_env_beads_dir: .asciz "BEADS_DIR="
cp_env_bd_db:     .asciz "BD_DB="
cp_env_bd_db2:    .asciz "BD_DATABASE_PATH="
cp_env_beads_db:  .asciz "BEADS_DB="

cp_s_dot:         .asciz "."
cp_s_beads:       .ascii ".beads"
cp_s_ubeads:      .ascii "_beads"
cp_s_git:         .ascii ".git"
cp_s_policy_yaml: .ascii "policy.yaml"
cp_s_dumb:        .ascii "dumb"
cp_s_unknown:     .ascii "unknown"
cp_s_status:      .ascii "status"
cp_s_group:       .ascii "group"
cp_s_active:      .ascii "active"
cp_s_expired:     .ascii "expired"
cp_s_revoked:     .ascii "revoked"
cp_s_grant:       .ascii "grant"
cp_s_renew:       .ascii "renew"
cp_s_revoke:      .ascii "revoke"
cp_s_workflow:    .ascii "workflow"
cp_s_capacity:    .ascii "capacity"
cp_s_admission:   .ascii "admission"
cp_s_req_below:   .ascii "require_below"
cp_s_statuses:    .ascii "statuses"
cp_s_scopes:      .ascii "scopes"
cp_s_groups:      .ascii "groups"

// SQLite master object names
cp_t_ce:          .ascii "capacity_exemptions"
cp_t_ce_pk:       .ascii "sqlite_autoindex_capacity_exemptions_1"
cp_t_ce_cap:      .ascii "idx_capacity_exemptions_capacity"
cp_t_ceh:         .ascii "capacity_exemption_history"
cp_t_ceh_iss:     .ascii "idx_capacity_exemption_history_issue"

// Validation field names
cp_f_capacity:    .asciz "capacity"
cp_f_expires:     .asciz "expires"
cp_f_reason:      .asciz "reason"
cp_f_exemptions:  .asciz "workflow.capacity.exemptions"
cp_f_provider:    .asciz "provider"

// Exact br validation messages
TEXT_LIT cp_m_cap_flag,    "pass exactly one of --status <name> or --group <name> to identify the capacity"
TEXT_LIT cp_m_need_reason, "a capacity exemption requires a non-empty --reason"
TEXT_LIT cp_m_disabled,    "capacity exemptions are not enabled: list authorized providers under workflow.capacity.exemptions.providers in .beads/policy.yaml"
TEXT_LIT cp_m_prov_1,      "provider '"
TEXT_LIT cp_m_prov_2,      "' is not authorized to manage capacity exemptions; authorized providers: "
TEXT_LIT cp_m_comma_sp,    ", "
TEXT_LIT cp_m_cap_empty,   "capacity name must not be empty"
TEXT_LIT cp_m_st_1,        "status '"
TEXT_LIT cp_m_st_2,        "' has no configured capacity limit and is not observed by any admission rule; an exemption from it would have no effect"
TEXT_LIT cp_m_gr_1,        "capacity group '"
TEXT_LIT cp_m_gr_2,        "' is not configured in workflow.capacity.groups"
TEXT_LIT cp_m_req_exp,     "policy requires every capacity exemption to carry an expiration (workflow.capacity.exemptions.require_expiry)"
TEXT_LIT cp_m_exp_past,    "capacity exemption expiry must be in the future"
TEXT_LIT cp_m_ttl_1,       "capacity exemption expiry exceeds the policy maximum of "
TEXT_LIT cp_m_ttl_2,       " seconds from now (workflow.capacity.exemptions.max_ttl_seconds)"
TEXT_LIT cp_m_noex_1,      "no capacity exemption exists for "
TEXT_LIT cp_m_on,          " on "
TEXT_LIT cp_m_sq,          " '"
TEXT_LIT cp_m_q_grant,     "'; grant one first"
TEXT_LIT cp_m_q,           "'"
TEXT_LIT cp_m_is_1,        "capacity exemption for "
TEXT_LIT cp_m_is_2,        "' is "
TEXT_LIT cp_m_renew_end,   "; grant a new exemption instead of renewing"
TEXT_LIT cp_m_already,     "' is already "

// JSON output fragments
TEXT_LIT cp_j_iid,         "{\"issue_id\":"
TEXT_LIT cp_j_kind,        ",\"capacity_kind\":"
TEXT_LIT cp_j_name,        ",\"capacity_name\":"
TEXT_LIT cp_j_prov,        ",\"provider\":"
TEXT_LIT cp_j_reason,      ",\"reason\":"
TEXT_LIT cp_j_gby,         ",\"granted_by\":"
TEXT_LIT cp_j_gat,         ",\"granted_at\":"
TEXT_LIT cp_j_exp,         ",\"expires_at\":"
TEXT_LIT cp_j_end_at,      ",\"ended_at\":"
TEXT_LIT cp_j_end_act,     ",\"ended_action\":"
TEXT_LIT cp_j_end_by,      ",\"ended_by\":"
TEXT_LIT cp_j_state,       ",\"state\":"
TEXT_LIT cp_j_end,         "}\n"

// Human output fragments
TEXT_LIT cp_t_ok_plain,    "\xe2\x9c\x93 "
TEXT_LIT cp_t_ok_color,    "\x1b[1;32m\xe2\x9c\x93\x1b[0m "
TEXT_LIT cp_t_granted,     "Granted"
TEXT_LIT cp_t_renewed,     "Renewed"
TEXT_LIT cp_t_revoked,     "Revoked"
TEXT_LIT cp_t_mid1,        " capacity exemption for "
TEXT_LIT cp_t_mid2,        "' (provider "
TEXT_LIT cp_t_no_exp,      ", no expiry)\n"
TEXT_LIT cp_t_exp_pre,     ", expires "
TEXT_LIT cp_t_end_par,     ")\n"

TEXT

// ============================================================================
// Basic helpers
// ============================================================================

.p2align 2
cp_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
cp_copy:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  add x0, x0, x2
    ret

.p2align 2
cp_put_dec:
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

// cp_eq_ascii_ci(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if ASCII case-insensitive equal, else 0. Leaf.
.p2align 2
cp_eq_ascii_ci:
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
    sub w7, w6, #'A'
    cmp w7, #25
    b.hi 3f
    add w6, w6, #32
3:  cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cp_str_eq_lit(x0 = const STR *s, x1 = lit_p, x2 = lit_n) -> 1 if exact byte equal, else 0.
.p2align 2
cp_str_eq_lit:
    ldp x3, x4, [x0]
    cmp x4, x2
    b.ne 9f
    mov x0, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// cp_str_eq(x0 = const STR *a, x1 = const STR *b) -> 1 if exact byte equal, else 0.
.p2align 2
cp_str_eq:
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x3, x5
    b.ne 9f
    mov x0, x2
    mov x1, x4
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// cp_dup_str(x0 = p, x1 = n, x2 = STR *out): copies bytes into arena (NUL-terminated).
.p2align 2
cp_dup_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl cp_copy
    strb wzr, [x0]
    stp x9, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.p2align 2
cp_stat_mode:
#ifdef OS_MAC
    ldrh w0, [x0, #STAT_MODE_OFF]
#else
    ldr w0, [x0, #STAT_MODE_OFF]
#endif
    ret

.p2align 2
cp_path_join:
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
    add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl cp_copy
    cbz x20, 1f
    sub x10, x20, #1
    ldrb w11, [x19, x10]
    CMP_SEP w11
    b.eq 1f
    mov w11, #SEP
    strb w11, [x0], #1
1:  mov x1, x21
    mov x2, x22
    bl cp_copy
    strb wzr, [x0]
    sub x10, x0, x9
    stp x9, x10, [x23]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cp_detect_no_tracker() -> 1 if definitely no .beads/_beads/.git worktree or env override, else 0.
.p2align 2
cp_detect_no_tracker:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, cp_env_beads_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
1:  ADDR x0, cp_env_bd_db
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
2:  ADDR x0, cp_env_bd_db2
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
3:  ADDR x0, cp_env_beads_db
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbnz w9, .cdnt_no
4:  ADDR x0, cp_s_dot
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, .cdnt_no
    ldp x19, x20, [sp, #32]
.cdnt_loop:
    mov x0, x19
    mov x1, x20
    ADDR x2, cp_s_beads
    mov x3, #6
    add x4, sp, #48
    bl cp_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 5f
    add x0, sp, #80
    bl cp_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .cdnt_no
5:  mov x0, x19
    mov x1, x20
    ADDR x2, cp_s_ubeads
    mov x3, #6
    add x4, sp, #48
    bl cp_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x0, sp, #80
    bl cp_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .cdnt_no
6:  mov x0, x19
    mov x1, x20
    ADDR x2, cp_s_git
    mov x3, #4
    add x4, sp, #48
    bl cp_path_join
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #80
    bl cp_stat_mode
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.eq .cdnt_no
7:  cmp x20, #1
    b.ls .cdnt_yes
    sub x9, x20, #1
71: cbz x9, 72f
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.eq 73f
    sub x9, x9, #1
    b 71b
72: mov x20, #1
    b .cdnt_loop
73: cmp x9, #0
    mov x10, #1
    csel x20, x10, x9, eq
    b .cdnt_loop
.cdnt_yes:
    mov x0, #1
    b .cdnt_ret
.cdnt_no:
    mov x0, #0
.cdnt_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// DB_VAL setters
.p2align 2
cp_dv_null:
    mov x9, #DB_VAL_NULL
    str x9, [x0, #DV_TYPE]
    stp xzr, xzr, [x0, #DV_PTR]
    ret

.p2align 2
cp_dv_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #DV_LEN]
    ret

.p2align 2
cp_dv_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// cp_dv_opt_text(x0 = DB_VAL *, x1 = const STR *s): sets TEXT if s->p != 0, else NULL.
.p2align 2
cp_dv_opt_text:
    ldp x2, x3, [x1]
    cbz x2, cp_dv_null
    mov x1, x2
    mov x2, x3
    b cp_dv_text

// ============================================================================
// Policy extra check: admission & scoped status/group names via policy_tree
// ============================================================================

// cp_yaml_map_get(x0 = const YAML_NODE *map, x1 = key_p, x2 = key_n) -> x0 = const YAML_NODE *val (last match), or 0.
.p2align 2
cp_yaml_map_get:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // key_p
    mov x20, x2                     // key_n
    mov x24, #0                     // last match
    cbz x0, 9f
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x21, x22, [x0, #YN_DATA]    // entries*, count
    mov x23, #0
1:  cmp x23, x22
    b.hs 9f
    lsl x9, x23, #6                 // * YE_SIZE (64)
    add x9, x21, x9
    ldp x10, x11, [x9, #YE_KEY_P]
    cmp x11, x20
    b.ne 2f
    mov x0, x10
    mov x1, x19
    mov x2, x20
    bl SYM(k_equal)
    cbz x0, 2f
    lsl x9, x23, #6
    add x9, x21, x9
    add x24, x9, #YE_VAL
2:  add x23, x23, #1
    b 1b
9:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cp_yaml_map_has_key_ci(x0 = const YAML_NODE *map, x1 = target_p, x2 = target_n) -> 1 if any key matches trimmed ASCII ci.
.p2align 2
cp_yaml_map_has_key_ci:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = tmp STR
    mov x19, x1                     // target_p
    mov x20, x2                     // target_n
    cbz x0, 8f
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 8f
    ldp x21, x22, [x0, #YN_DATA]    // entries*, count
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    lsl x9, x23, #6
    add x9, x21, x9
    ldp x10, x11, [x9, #YE_KEY_P]
    stp x10, x11, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    ldp x0, x1, [sp, #64]
    mov x2, x19
    mov x3, x20
    bl cp_eq_ascii_ci
    cbnz x0, 7f
    add x23, x23, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cp_policy_yaml_has_cap(x0 = const SETUP *setup, x1 = is_group, x2 = name_p, x3 = name_n) -> 1 if named by admission or scopes.
.p2align 2
cp_policy_yaml_has_cap:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = path STR
    // [sp, #80..95]   = file STR
    // [sp, #96..127]  = YAML_NODE doc (32B)
    mov x19, x1                     // is_group
    mov x20, x2                     // name_p
    mov x21, x3                     // name_n

    // Map <SU_DIR>/policy.yaml
    ldp x0, x1, [x0, #SU_DIR]
    ADDR x2, cp_s_policy_yaml
    mov x3, #11
    add x4, sp, #64
    bl cp_path_join
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_map)
    tbnz x0, #63, 8f

    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    add x3, sp, #64
    bl SYM(policy_tree)
    cbnz x0, 8f

    // doc -> workflow -> capacity
    add x0, sp, #96
    ADDR x1, cp_s_workflow
    mov x2, #8
    bl cp_yaml_map_get
    cbz x0, 8f
    ADDR x1, cp_s_capacity
    mov x2, #8
    bl cp_yaml_map_get
    cbz x0, 8f
    mov x22, x0                     // cap_node

    // 1. Check scopes -> <each scope map> -> (groups if is_group else statuses)
    mov x0, x22
    ADDR x1, cp_s_scopes
    mov x2, #6
    bl cp_yaml_map_get
    cbz x0, 20f
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 20f
    ldp x23, x24, [x0, #YN_DATA]    // scope entries*, count
    mov x15, #0
10: cmp x15, x24
    b.hs 20f
    // Save loop counter in x15? NO! x15 is caller-saved across bl! Save on stack [sp, #128]!
    str x15, [sp, #128]
    lsl x9, x15, #6
    add x0, x23, x9
    add x0, x0, #YE_VAL             // scope value YAML_NODE*
    cbz x19, 11f
    ADDR x1, cp_s_groups
    mov x2, #6
    b 12f
11: ADDR x1, cp_s_statuses
    mov x2, #8
12: bl cp_yaml_map_get
    mov x1, x20
    mov x2, x21
    bl cp_yaml_map_has_key_ci
    cbnz x0, 7f
    ldr x15, [sp, #128]
    add x15, x15, #1
    b 10b

20: // 2. For status only: check admission -> [] -> require_below -> statuses
    cbnz x19, 8f
    mov x0, x22
    ADDR x1, cp_s_admission
    mov x2, #9
    bl cp_yaml_map_get
    cbz x0, 8f
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_SEQ
    b.ne 8f
    ldp x23, x24, [x0, #YN_DATA]    // YAML_NODE items*, count
    mov x9, #0
    str x9, [sp, #128]
21: ldr x9, [sp, #128]
    cmp x9, x24
    b.hs 8f
    lsl x10, x9, #5                 // * YN_SIZE (32)
    add x0, x23, x10
    ADDR x1, cp_s_req_below
    mov x2, #13
    bl cp_yaml_map_get
    cbz x0, 22f
    ADDR x1, cp_s_statuses
    mov x2, #8
    bl cp_yaml_map_get
    mov x1, x20
    mov x2, x21
    bl cp_yaml_map_has_key_ci
    cbnz x0, 7f
22: ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    b 21b

7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SQLite table walk callbacks
// ============================================================================

// cp_master_cb(x0 = const DB_ROW *row, x1 = roots[RT_SIZE]) -> 0 or NOT_MINE.
.p2align 2
cp_master_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #4
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    cmp x20, #2
    b.lo 8f

    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, cp_t_ce
    mov x2, #19
    bl cp_str_eq_lit
    cbz x0, 1f
    str w20, [x19, #RT_CE]
    b 8f
1:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, cp_t_ce_pk
    mov x2, #38
    bl cp_str_eq_lit
    cbz x0, 2f
    str w20, [x19, #RT_IDX_CE_PK]
    b 8f
2:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, cp_t_ce_cap
    mov x2, #32
    bl cp_str_eq_lit
    cbz x0, 3f
    str w20, [x19, #RT_IDX_CE_CAP]
    b 8f
3:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, cp_t_ceh
    mov x2, #26
    bl cp_str_eq_lit
    cbz x0, 4f
    str w20, [x19, #RT_CEH]
    b 8f
4:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, cp_t_ceh_iss
    mov x2, #36
    bl cp_str_eq_lit
    cbz x0, 8f
    str w20, [x19, #RT_IDX_CEH_ISS]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// cp_seq_cb(x0 = const DB_ROW *row, x1 = seq_ctx { STR name(0..15); i64 rowid(16); i64 seq(24) })
.p2align 2
cp_seq_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    mov x1, x20
    bl cp_str_eq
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

// cp_find_ex_cb(x0 = const DB_ROW *row, x1 = EX *ex): finds exact (issue_id, kind, name) in capacity_exemptions
// and copies all column strings into arena (so they remain valid even if pager modifies page later).
.p2align 2
cp_find_ex_cb:
    sub sp, sp, #336
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..295]  = DB_VAL vals[11] (264B)
    // [sp, #296..303] = ncols
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #11
    add x3, sp, #296
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #296]
    cmp x9, #11
    b.lo 8f
    // cols 0, 1, 2 must be TEXT and match want_iid, want_kind, want_name
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    add x1, x20, #EX_WANT_IID
    bl cp_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #EX_WANT_KIND
    bl cp_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    add x1, x20, #EX_WANT_NAME
    bl cp_str_eq
    cbz x0, 8f

    // Match! Copy rowid and columns 3..10 into arena
    mov x9, #1
    str x9, [x20, #EX_FOUND]
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #EX_ROWID]

    // col 3 = provider
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + 3 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_PROVIDER
    bl cp_dup_str

    // col 4 = reason
    ldr x9, [sp, #(32 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [sp, #(32 + 4 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_REASON
    bl cp_dup_str

1:  // col 5 = granted_by
    ldr x9, [sp, #(32 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x0, x1, [sp, #(32 + 5 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_GRANTED_BY
    bl cp_dup_str

2:  // col 6 = granted_at
    ldr x9, [sp, #(32 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [sp, #(32 + 6 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_GRANTED_AT
    bl cp_dup_str

3:  // col 7 = expires_at (nullable)
    ldr x9, [sp, #(32 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 4f
    ldp x0, x1, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_EXPIRES_AT
    bl cp_dup_str

4:  // col 8 = ended_at (nullable)
    ldr x9, [sp, #(32 + 8 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 5f
    ldp x0, x1, [sp, #(32 + 8 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_ENDED_AT
    bl cp_dup_str

5:  // col 9 = ended_action (nullable)
    ldr x9, [sp, #(32 + 9 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 6f
    ldp x0, x1, [sp, #(32 + 9 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_ENDED_ACT
    bl cp_dup_str

6:  // col 10 = ended_by (nullable)
    ldr x9, [sp, #(32 + 10 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x1, [sp, #(32 + 10 * DV_SIZE + DV_PTR)]
    add x2, x20, #EX_ENDED_BY
    bl cp_dup_str

7:  mov x0, #1                      // stop tree_walk early
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #336
    ret

// ============================================================================
// Validation error formatters
// ============================================================================

// cp_err_unauth_provider(x0 = const STR *prov, x1 = const STR *provs, x2 = nprovs) -> status 4
.p2align 2
cp_err_unauth_provider:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // prov
    mov x20, x1                     // provs*
    mov x21, x2                     // nprovs
    ldr x22, [x19, #8]
    add x22, x22, #(cp_m_prov_1_len + cp_m_prov_2_len + 1)
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    add x10, x20, x9, lsl #4
    ldr x11, [x10, #8]
    add x22, x22, x11
    add x22, x22, #2
    add x9, x9, #1
    b 1b
2:  mov x0, x22
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, cp_m_prov_1
    mov x2, #cp_m_prov_1_len
    bl cp_copy
    ldp x1, x2, [x19]
    bl cp_copy
    ADDR x1, cp_m_prov_2
    mov x2, #cp_m_prov_2_len
    bl cp_copy
    mov x23, #0
3:  cmp x23, x21
    b.hs 4f
    cbz x23, 35f
    ADDR x1, cp_m_comma_sp
    mov x2, #cp_m_comma_sp_len
    bl cp_copy
35: add x9, x20, x23, lsl #4
    ldp x1, x2, [x9]
    bl cp_copy
    add x23, x23, #1
    b 3b
4:  sub x2, x0, x24
    ADDR x0, cp_f_provider
    mov x1, x24
    bl SYM(error_validation)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cp_err_bad_cap_name(x0 = is_group, x1 = const STR *name) -> status 4
.p2align 2
cp_err_bad_cap_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // is_group
    mov x20, x1                     // name
    ldr x9, [x20, #8]
    add x0, x9, #(cp_m_st_1_len + cp_m_st_2_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    cbnz x19, 1f
    ADDR x1, cp_m_st_1
    mov x2, #cp_m_st_1_len
    bl cp_copy
    ldp x1, x2, [x20]
    bl cp_copy
    ADDR x1, cp_m_st_2
    mov x2, #cp_m_st_2_len
    bl cp_copy
    b 2f
1:  ADDR x1, cp_m_gr_1
    mov x2, #cp_m_gr_1_len
    bl cp_copy
    ldp x1, x2, [x20]
    bl cp_copy
    ADDR x1, cp_m_gr_2
    mov x2, #cp_m_gr_2_len
    bl cp_copy
2:  sub x2, x0, x21
    ADDR x0, cp_f_capacity
    mov x1, x21
    bl SYM(error_validation)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cp_err_ttl(x0 = u64 max_ttl) -> status 4
.p2align 2
cp_err_ttl:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, #(cp_m_ttl_1_len + cp_m_ttl_2_len + 32)
    bl SYM(arena_alloc)
    mov x20, x0
    ADDR x1, cp_m_ttl_1
    mov x2, #cp_m_ttl_1_len
    bl cp_copy
    mov x1, x19
    bl cp_put_dec
    ADDR x1, cp_m_ttl_2
    mov x2, #cp_m_ttl_2_len
    bl cp_copy
    sub x2, x0, x20
    ADDR x0, cp_f_expires
    mov x1, x20
    bl SYM(error_validation)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cp_err_missing_ex(x0 = action [1=renew, 2=revoke], x1 = const STR *iid, x2 = const STR *kind, x3 = const STR *name) -> status 4
.p2align 2
cp_err_missing_ex:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // action
    mov x20, x1                     // iid
    mov x21, x2                     // kind
    mov x22, x3                     // name
    ldr x9, [x20, #8]
    ldr x10, [x21, #8]
    ldr x11, [x22, #8]
    add x0, x9, x10
    add x0, x0, x11
    add x0, x0, #(cp_m_noex_1_len + cp_m_on_len + cp_m_sq_len + cp_m_q_grant_len + 1)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, cp_m_noex_1
    mov x2, #cp_m_noex_1_len
    bl cp_copy
    ldp x1, x2, [x20]
    bl cp_copy
    ADDR x1, cp_m_on
    mov x2, #cp_m_on_len
    bl cp_copy
    ldp x1, x2, [x21]
    bl cp_copy
    ADDR x1, cp_m_sq
    mov x2, #cp_m_sq_len
    bl cp_copy
    ldp x1, x2, [x22]
    bl cp_copy
    cmp x19, #1
    b.ne 1f
    ADDR x1, cp_m_q_grant
    mov x2, #cp_m_q_grant_len
    bl cp_copy
    b 2f
1:  ADDR x1, cp_m_q
    mov x2, #cp_m_q_len
    bl cp_copy
2:  sub x2, x0, x23
    ADDR x0, cp_f_capacity
    mov x1, x23
    bl SYM(error_validation)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cp_err_inactive_ex(x0 = action [1=renew, 2=revoke], x1 = iid, x2 = kind, x3 = name, x4 = state) -> status 4
.p2align 2
cp_err_inactive_ex:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // action
    mov x20, x1                     // iid
    mov x21, x2                     // kind
    mov x22, x3                     // name
    mov x23, x4                     // state
    ldr x9, [x20, #8]
    ldr x10, [x21, #8]
    ldr x11, [x22, #8]
    ldr x12, [x23, #8]
    add x0, x9, x10
    add x0, x0, x11
    add x0, x0, x12
    add x0, x0, #(cp_m_is_1_len + cp_m_on_len + cp_m_sq_len + cp_m_already_len + cp_m_renew_end_len + 1)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, cp_m_is_1
    mov x2, #cp_m_is_1_len
    bl cp_copy
    ldp x1, x2, [x20]
    bl cp_copy
    ADDR x1, cp_m_on
    mov x2, #cp_m_on_len
    bl cp_copy
    ldp x1, x2, [x21]
    bl cp_copy
    ADDR x1, cp_m_sq
    mov x2, #cp_m_sq_len
    bl cp_copy
    ldp x1, x2, [x22]
    bl cp_copy
    cmp x19, #1
    b.ne 1f
    ADDR x1, cp_m_is_2
    mov x2, #cp_m_is_2_len
    bl cp_copy
    ldp x1, x2, [x23]
    bl cp_copy
    ADDR x1, cp_m_renew_end
    mov x2, #cp_m_renew_end_len
    bl cp_copy
    b 2f
1:  ADDR x1, cp_m_already
    mov x2, #cp_m_already_len
    bl cp_copy
    ldp x1, x2, [x23]
    bl cp_copy
2:  sub x2, x0, x24
    ADDR x0, cp_f_capacity
    mov x1, x24
    bl SYM(error_validation)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Core write_run callback: cap_apply(WRITE_CTX *wc, CAP_CTX *ctx)
// ============================================================================
// Frame layout (1200 bytes):
//   [sp, #0..95]     saved x29, x30, x19..x28
//   [sp, #96..103]   POLICY *pol
//   [sp, #104..111]  u64 is_group
//   [sp, #112..127]  STR trimmed_name / tmp
//   [sp, #128..143]  STR canon_name (lowered)
//   [sp, #144..159]  STR kind ("status" / "group")
//   [sp, #160..175]  STR trimmed_prov
//   [sp, #176..191]  STR trimmed_reason
//   [sp, #192..207]  STR now_sql
//   [sp, #208..223]  STR expires_rfc
//   [sp, #224..239]  DATE rounded_date / parse_exp_date
//   [sp, #240..255]  STR derived_state
//   [sp, #256..263]  i64 next_hist_id
//   [sp, #264..271]  i64 new_ce_rowid
//   [sp, #272..303]  roots[RT_SIZE = 32]
//   [sp, #304..391]  POLICY_CAP_INFO info (88B)
//   [sp, #392..439]  ID_RES idr (48B)
//   [sp, #440..471]  seq_ctx (32B)
//   [sp, #472..663]  EX existing (192B)
//   [sp, #664..927]  DB_VAL vals[11] (264B)
//   [sp, #928..943]  STR rec_out (16B)
#define CA_FRAME 960
.p2align 2
cap_apply:
    sub sp, sp, #CA_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    str xzr, [sp, #96]              // pol = 0
    stp xzr, xzr, [sp, #208]        // expires_rfc = {0, 0}

    // 1. In DB mode: load/validate policy.yaml FIRST (matching br main.rs Phase 2 pre-open before capacity::execute).
    // It is the look at issues.jsonl that opens the tracker so early: without that the command's own words come first
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 1f
    bl SYM(setup_no_auto_import)
    cbnz x0, 1f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 1f
    mov x9, #1
    str x9, [x20, #CC_POLICY_READ]
    add x0, x20, #CC_SETUP
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .ca_ret

1:  // 2. Validate mutually exclusive --status / --group (resolve_capacity_flags)
    ldr w9, [x20, #CC_HAS_STATUS]
    ldr w10, [x20, #CC_HAS_GROUP]
    eor w11, w9, w10
    cmp w11, #1
    b.eq 2f
    ADDR x0, cp_f_capacity
    ADDR x1, cp_m_cap_flag
    mov x2, #cp_m_cap_flag_len
    bl SYM(error_validation)
    b .ca_ret

2:  str x10, [sp, #104]             // is_group (0 or 1)
    cbnz w10, 21f
    ADDR x9, cp_s_status
    mov x10, #6
    stp x9, x10, [sp, #144]         // kind = "status"
    ldp x9, x10, [x20, #CC_RAW_STATUS]
    stp x9, x10, [sp, #112]
    b 3f
21: ADDR x9, cp_s_group
    mov x10, #5
    stp x9, x10, [sp, #144]         // kind = "group"
    ldp x9, x10, [x20, #CC_RAW_GROUP]
    stp x9, x10, [sp, #112]

3:  // 3. Parse --expires if present and non-blank (for exempt & renew only)
    ldr x9, [x20, #CC_ACTION]
    cmp x9, #2
    b.eq 4f
    ldr w9, [x20, #CC_HAS_EXPIRES]
    cbz w9, 4f
    ldp x9, x10, [x20, #CC_RAW_EXPIRES]
    stp x9, x10, [sp, #240]         // scratch STR for trim
    add x0, sp, #240
    bl SYM(text_trim)
    ldp x0, x1, [sp, #240]
    cbz x1, 4f                      // blank --expires treated as None
    add x2, x19, #(WC_CHANGE + CH_NOW)
    mov x3, #0                      // auto-load TZ if needed
    add x4, x20, #CC_EXP_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 35f
    ADDR x1, cp_f_expires
    add x2, x20, #CC_EXP_DATE
    bl SYM(date_emit_error)
    b .ca_ret
35: mov w9, #1
    str w9, [x20, #CC_HAS_EXP_DATE]

4:  ldr x9, [x19, #WC_IS_NO_DB]
    ldr x10, [x20, #CC_POLICY_READ]
    orr x9, x9, x10
    cbnz x9, 41f
    add x0, x20, #CC_SETUP
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .ca_ret
41: bl SYM(setup_prefix_unusable)
    cbz x0, 45f
    bl SYM(setup_prefix_error)
    cmp x0, #0
    b.le .ca_not_mine
    b .ca_ret
45: // 4. In --no-db mode: load/validate policy.yaml now (matching br capacity::execute -> mutation_setup)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 5f
    add x0, x20, #CC_SETUP
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .ca_ret

5:  // 5. Resolve issue ID via id_resolve
    ldr x0, [x19, #WC_SET]
    add x1, x20, #(CC_SETUP + SU_PREFIX)
    ldp x2, x3, [x20, #CC_RAW_ID]
    add x4, sp, #392                // &idr
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .ca_not_mine
    cbz x0, 6f
    add x1, sp, #392
    bl SYM(id_emit_error)
    b .ca_ret

6:  // Canonical issue_id -> CC_OUT_IID
    ldr x9, [x19, #WC_SET]
    ldr x10, [x9, #S_ISSUES]
    ldr x11, [sp, #(392 + IDR_INDEX)]
    mov x12, #ISSUE_SIZE
    madd x0, x11, x12, x10
    mov x1, #I_ID
    add x2, x20, #CC_OUT_IID
    bl SYM(issue_text)
    cbnz x0, .ca_not_mine

    // Canonicalize name = lower(trim(raw_name)), provider = trim(raw_provider), reason = trim(raw_reason)
    add x0, sp, #112
    bl SYM(text_trim)
    add x0, sp, #112
    add x1, sp, #128                // canon_name
    bl SYM(text_lower)

    ldp x9, x10, [x20, #CC_RAW_PROV]
    stp x9, x10, [sp, #160]
    add x0, sp, #160
    bl SYM(text_trim)

    stp xzr, xzr, [sp, #176]
    ldr w9, [x20, #CC_HAS_REASON]
    cbz w9, 7f
    ldp x9, x10, [x20, #CC_RAW_REASON]
    stp x9, x10, [sp, #176]
    add x0, sp, #176
    bl SYM(text_trim)
    ldr x9, [sp, #184]
    cbnz x9, 7f
    stp xzr, xzr, [sp, #176]        // blank optional reason -> None (p=0)

7:  // 6. Action-specific policy validation (exempt & renew only; revoke is NOT provider-gated)
    ldr x21, [x20, #CC_ACTION]
    cmp x21, #2
    b.eq .ca_post_val

    // For exempt (action == 0): require non-empty trimmed reason FIRST
    cbnz x21, 8f
    ldr x9, [sp, #184]
    cbnz x9, 8f
    ADDR x0, cp_f_reason
    ADDR x1, cp_m_need_reason
    mov x2, #cp_m_need_reason_len
    bl SYM(error_validation)
    b .ca_ret

8:  // policy_capacity_info(pol, &info)
    ldr x0, [sp, #96]
    add x1, sp, #304                // info
    bl SYM(policy_capacity_info)

    // 6a. exemptions.is_enabled() (nproviders > 0)
    ldr x22, [sp, #(304 + PCI_NPROVS)]
    cbnz x22, 81f
    ADDR x0, cp_f_exemptions
    ADDR x1, cp_m_disabled
    mov x2, #cp_m_disabled_len
    bl SYM(error_validation)
    b .ca_ret

81: // 6b. exemptions.authorizes(provider): non-empty & ASCII ci match against info.providers
    ldr x9, [sp, #168]              // prov.n
    cbz x9, 83f
    ldr x23, [sp, #(304 + PCI_PROVS)]
    mov x24, #0
82: cmp x24, x22
    b.hs 83f
    add x9, x23, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #240]
    add x0, sp, #240
    bl SYM(text_trim)
    ldp x0, x1, [sp, #240]
    ldp x2, x3, [sp, #160]
    bl cp_eq_ascii_ci
    cbnz x0, 84f
    add x24, x24, #1
    b 82b
83: add x0, sp, #160
    ldr x1, [sp, #(304 + PCI_PROVS)]
    mov x2, x22
    bl cp_err_unauth_provider
    b .ca_ret

84: // 6c. capacity name non-empty
    ldr x9, [sp, #136]              // canon_name.n
    cbnz x9, 85f
    ADDR x0, cp_f_capacity
    ADDR x1, cp_m_cap_empty
    mov x2, #cp_m_cap_empty_len
    bl SYM(error_validation)
    b .ca_ret

85: // 6d. Check capacity configured in repo rules (policy_capacity_info.rules)
    ldr x22, [sp, #104]             // is_group
    ldp x23, x24, [sp, #(304 + PCI_RULES)] // rules*, nrules
    mov x25, #0
86: cmp x25, x24
    b.hs 87f
    mov x9, #PCR_SIZE
    madd x10, x25, x9, x23
    ldr x11, [x10, #PCR_IS_GROUP]
    cmp x11, x22
    b.ne 865f
    ldp x11, x12, [x10, #PCR_NAME]
    stp x11, x12, [sp, #240]
    add x0, sp, #240
    bl SYM(text_trim)
    ldp x0, x1, [sp, #240]
    ldp x2, x3, [sp, #128]          // canon_name
    bl cp_eq_ascii_ci
    cbnz x0, 88f                    // matched repo rule!
865:
    add x25, x25, #1
    b 86b

87: // Not in repo rules -> check admission & scopes in policy.yaml via policy_tree
    add x0, x20, #CC_SETUP
    mov x1, x22                     // is_group
    ldp x2, x3, [sp, #128]          // canon_name
    bl cp_policy_yaml_has_cap
    cbnz x0, 88f
    mov x0, x22
    add x1, sp, #128
    bl cp_err_bad_cap_name
    b .ca_ret

88: // 6e. require_expiry & expiry bounds (future, <= now + max_ttl_sec)
    ldr w9, [x20, #CC_HAS_EXP_DATE]
    cbnz w9, 89f
    ldr x10, [sp, #(304 + PCI_REQ_EXP)]
    cbz x10, .ca_post_val
    ADDR x0, cp_f_expires
    ADDR x1, cp_m_req_exp
    mov x2, #cp_m_req_exp_len
    bl SYM(error_validation)
    b .ca_ret

89: // exp_date > now (both sec and ns)
    ldr x9, [x20, #CC_EXP_DATE]               // exp.sec
    ldr w10, [x20, #(CC_EXP_DATE + 8)]        // exp.ns
    ldr x11, [x19, #(WC_CHANGE + CH_NOW)]     // now.sec
    ldr w12, [x19, #(WC_CHANGE + CH_NOW + 8)] // now.ns
    cmp x9, x11
    b.gt 891f
    b.lt 890f
    cmp w10, w12
    b.hi 891f
890:
    ADDR x0, cp_f_expires
    ADDR x1, cp_m_exp_past
    mov x2, #cp_m_exp_past_len
    bl SYM(error_validation)
    b .ca_ret

891: // Check max_ttl_seconds if set (>= 0)
    ldr x13, [sp, #(304 + PCI_MAX_TTL)]
    tbnz x13, #63, 895f             // -1 -> unset
    // Compute signed diff = exp.sec - now.sec (guaranteed >= 0 since exp > now)
    sub x14, x9, x11
    cmp x14, x13
    b.lt 895f
    b.gt 892f
    // exp.sec - now.sec == max_ttl: fail iff exp.ns > now.ns
    cmp w10, w12
    b.ls 895f
892:
    mov x0, x13
    bl cp_err_ttl
    b .ca_ret

895: // Format expires_rfc via date_format_chrono
    add x0, x20, #CC_EXP_DATE
    add x1, sp, #208
    bl SYM(date_format_chrono)

.ca_post_val:
    // 7. Format SQLite CURRENT_TIMESTAMP "YYYY-MM-DD HH:MM:SS"
    add x0, x19, #(WC_CHANGE + CH_NOW)
    add x1, sp, #224
    bl SYM(date_database_second)
    cbnz x0, .ca_not_mine
    str xzr, [sp, #232]             // ns = 0
    add x0, sp, #224
    add x1, sp, #192                // now_sql STR
    bl SYM(write_date_str)
    ldp x9, x10, [sp, #192]
    cmp x10, #20
    b.ne .ca_not_mine
    mov w11, #' '
    strb w11, [x9, #10]
    mov x10, #19
    stp x9, x10, [sp, #192]

    // Initialize existing EX struct (zeroed) with search keys (issue_id, kind, canon_name)
    add x22, sp, #472
    mov x9, #0
90: add x10, x22, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #EX_SIZE
    b.lo 90b
    ldp x9, x10, [x20, #CC_OUT_IID]
    stp x9, x10, [x22, #EX_WANT_IID]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x22, #EX_WANT_KIND]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x22, #EX_WANT_NAME]

    // Branch for --no-db vs DB mode
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, .ca_db_mode

    // ---- --no-db mode (in-memory DB has empty capacity_exemptions) ----
    ldr x21, [x20, #CC_ACTION]
    cbz x21, .ca_nodb_exempt
    // renew or revoke on empty in-memory DB -> missing exemption error
    mov x0, x21
    add x1, x20, #CC_OUT_IID
    add x2, sp, #144
    add x3, sp, #128
    bl cp_err_missing_ex
    b .ca_ret

.ca_nodb_exempt:
    // Populate output record and touch last-touched without modifying DB or JSONL
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x20, #CC_OUT_KIND]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x20, #CC_OUT_NAME]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x20, #CC_OUT_PROV]
    ldp x9, x10, [sp, #176]
    stp x9, x10, [x20, #CC_OUT_REASON]
    ldp x9, x10, [x19, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x20, #CC_OUT_GBY]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x20, #CC_OUT_GAT]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x20, #CC_OUT_EXP]
    ADDR x9, cp_s_active
    mov x10, #6
    stp x9, x10, [x20, #CC_OUT_STATE]

    // Tell write_run: 0 JSONL changes (noop), touch lower(issue_id)
    str xzr, [x19, #WC_NCHANGED]
    add x0, x20, #CC_OUT_IID
    add x1, x19, #WC_TOUCHED
    bl SYM(text_lower)
    mov x0, #0
    b .ca_ret

    // ---- DB mode ----
.ca_db_mode:
    ldr x23, [x19, #(WC_CHANGE + CH_DB)]
    ldr x24, [x19, #(WC_CHANGE + CH_PAGER)]
    cbz x23, .ca_not_mine
    cbz x24, .ca_not_mine

    // 8. Locate all 5 capacity B-tree rootpages from sqlite_master
    add x25, sp, #272               // roots[RT_SIZE]
    stp xzr, xzr, [x25]
    stp xzr, xzr, [x25, #16]
    mov x0, x23
    mov w1, #1
    ADDR x2, cp_master_cb
    mov x3, x25
    bl SYM(tree_walk)
    cbnz x0, .ca_not_mine
    ldr w9, [x25, #RT_CE]
    cbz w9, .ca_not_mine
    ldr w9, [x25, #RT_IDX_CE_PK]
    cbz w9, .ca_not_mine
    ldr w9, [x25, #RT_IDX_CE_CAP]
    cbz w9, .ca_not_mine
    ldr w9, [x25, #RT_CEH]
    cbz w9, .ca_not_mine
    ldr w9, [x25, #RT_IDX_CEH_ISS]
    cbz w9, .ca_not_mine
    ldr w9, [x23, #DB_ROOT_SEQUENCE]
    cbz w9, .ca_not_mine

    // 9. Find existing row in capacity_exemptions for (issue_id, kind, canon_name)
    mov x0, x23
    ldr w1, [x25, #RT_CE]
    ADDR x2, cp_find_ex_cb
    mov x3, x22                     // &existing
    bl SYM(tree_walk)
    tbnz x0, #63, .ca_not_mine

    // 10. For renew (1) / revoke (2): verify existing row is present and currently "active"
    ldr x21, [x20, #CC_ACTION]
    cbz x21, .ca_pre_write
    ldr x9, [x22, #EX_FOUND]
    cbnz x9, 91f
    mov x0, x21
    add x1, x20, #CC_OUT_IID
    add x2, sp, #144
    add x3, sp, #128
    bl cp_err_missing_ex
    b .ca_ret

91: // Derive display state of existing row at now (matching sqlite.rs::capacity_exemption_record_from_row)
    ldp x9, x10, [x22, #EX_ENDED_ACT]
    cbz x9, 92f
    stp x9, x10, [sp, #240]
    b 95f
92: ldp x9, x10, [x22, #EX_EXPIRES_AT]
    cbz x9, 94f                     // no expiry -> active
    mov x0, x9
    mov x1, x10
    add x2, sp, #224
    bl SYM(date_parse_rfc3339)
    cbnz x0, 93f                    // unparseable expires_at -> expired (map_or(true, ...))
    ldr x9, [sp, #224]              // exp.sec
    ldr w10, [sp, #232]             // exp.ns
    ldr x11, [x19, #(WC_CHANGE + CH_NOW)]
    ldr w12, [x19, #(WC_CHANGE + CH_NOW + 8)]
    cmp x9, x11
    b.gt 94f
    b.lt 93f
    cmp w10, w12
    b.hi 94f
93: ADDR x9, cp_s_expired
    mov x10, #7
    stp x9, x10, [sp, #240]
    b 95f
94: ADDR x9, cp_s_active
    mov x10, #6
    stp x9, x10, [sp, #240]

95: // Must be "active"; else error (transaction rolled back in br -> no DB writes!)
    add x0, sp, #240
    ADDR x1, cp_s_active
    mov x2, #6
    bl cp_str_eq_lit
    cbnz x0, .ca_pre_write
    mov x0, x21
    add x1, x20, #CC_OUT_IID
    add x2, sp, #144
    add x3, sp, #128
    add x4, sp, #240
    bl cp_err_inactive_ex
    b .ca_ret

.ca_pre_write:
    // 11. Pre-read table_last and sqlite_sequence BEFORE modifying any page
    mov x0, x24
    ldr w1, [x25, #RT_CEH]
    add x2, sp, #256
    bl SYM(table_last)
    cbnz x0, .ca_not_mine
    ldr x26, [sp, #256]             // last_hist

    ADDR x9, cp_t_ceh
    mov x10, #26
    stp x9, x10, [sp, #440]         // seq_ctx.name
    stp xzr, xzr, [sp, #456]        // seq_rowid = 0, seq_val = 0
    mov x0, x23
    ldr w1, [x23, #DB_ROOT_SEQUENCE]
    ADDR x2, cp_seq_cb
    add x3, sp, #440
    bl SYM(tree_walk)
    cbnz x0, .ca_not_mine
    ldr x9, [sp, #464]              // seq_val
    cmp x9, x26
    csel x26, x9, x26, gt
    tbnz x26, #63, .ca_not_mine
    mov x9, #0x7fffffffffffffff
    cmp x26, x9
    b.hs .ca_not_mine
    add x26, x26, #1                // next_hist_id
    str x26, [sp, #256]

    // For exempt (INSERT OR REPLACE): compute new_ce_rowid BEFORE dropping old row
    cbnz x21, 100f
    mov x0, x24
    ldr w1, [x25, #RT_CE]
    add x2, sp, #264
    bl SYM(table_last)
    cbnz x0, .ca_not_mine
    ldr x27, [sp, #264]
    tbnz x27, #63, .ca_not_mine
    mov x9, #0x7fffffffffffffff
    cmp x27, x9
    b.hs .ca_not_mine
    add x27, x27, #1                // new_ce_rowid
    str x27, [sp, #264]

100: // ---- Apply DB mutations to pager ----
    add x28, sp, #664               // DB_VAL vals[11]

    // Dispatch on action: 0=exempt, 1=renew, 2=revoke
    cbz x21, .ca_mut_exempt
    cmp x21, #1
    b.eq .ca_mut_renew
    b .ca_mut_revoke

    // ---- Action 0: exempt (INSERT OR REPLACE into capacity_exemptions + grant history) ----
.ca_mut_exempt:
    ldr x9, [x22, #EX_FOUND]
    cbz x9, 105f
    // Drop old row + both index entries
    ldr x27, [x22, #EX_ROWID]
    mov x0, x24
    ldr w1, [x25, #RT_CE]
    mov x2, x27
    bl SYM(table_drop)
    cbnz x0, .ca_not_mine

    // Drop old sqlite_autoindex_capacity_exemptions_1: (issue_id, kind, name, old_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    mov x1, x27
    bl cp_dv_int
    mov x0, x28
    mov x1, #4
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_IDX_CE_PK]
    add x2, sp, #928
    bl SYM(index_drop)
    cbnz x0, .ca_not_mine

    // Drop old idx_capacity_exemptions_capacity: (kind, name, old_rowid)
    mov x0, x28
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    mov x1, x27
    bl cp_dv_int
    mov x0, x28
    mov x1, #3
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_IDX_CE_CAP]
    add x2, sp, #928
    bl SYM(index_drop)
    cbnz x0, .ca_not_mine

105: // Insert new capacity_exemptions row at new_ce_rowid
    ldr x27, [sp, #264]
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [sp, #160]          // provider
    bl cp_dv_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [sp, #176]          // reason
    bl cp_dv_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl cp_dv_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [sp, #192]          // now_sql
    bl cp_dv_text
    add x0, x28, #(7 * DV_SIZE)
    add x1, sp, #208                // expires_rfc or NULL
    bl cp_dv_opt_text
    add x0, x28, #(8 * DV_SIZE)
    bl cp_dv_null
    add x0, x28, #(9 * DV_SIZE)
    bl cp_dv_null
    add x0, x28, #(10 * DV_SIZE)
    bl cp_dv_null

    mov x0, x28
    mov x1, #11
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_CE]
    mov x2, x27
    add x3, sp, #928
    bl SYM(table_put)
    cbnz x0, .ca_not_mine

    // Insert new sqlite_autoindex_capacity_exemptions_1: (issue_id, kind, name, new_ce_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    mov x1, x27
    bl cp_dv_int
    mov x0, x28
    mov x1, #4
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_IDX_CE_PK]
    add x2, sp, #928
    bl SYM(index_put)
    cbnz x0, .ca_not_mine

    // Insert new idx_capacity_exemptions_capacity: (kind, name, new_ce_rowid)
    mov x0, x28
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    mov x1, x27
    bl cp_dv_int
    mov x0, x28
    mov x1, #3
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_IDX_CE_CAP]
    add x2, sp, #928
    bl SYM(index_put)
    cbnz x0, .ca_not_mine

    // Populate output record for exempt
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x20, #CC_OUT_KIND]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x20, #CC_OUT_NAME]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x20, #CC_OUT_PROV]
    ldp x9, x10, [sp, #176]
    stp x9, x10, [x20, #CC_OUT_REASON]
    ldp x9, x10, [x19, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x20, #CC_OUT_GBY]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x20, #CC_OUT_GAT]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x20, #CC_OUT_EXP]
    ADDR x9, cp_s_active
    mov x10, #6
    stp x9, x10, [x20, #CC_OUT_STATE]
    b .ca_write_hist

    // ---- Action 1: renew (UPDATE capacity_exemptions SET provider=?, expires_at=? at same rowid) ----
.ca_mut_renew:
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [sp, #160]          // new provider
    bl cp_dv_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x22, #EX_REASON]   // keep old reason
    bl cp_dv_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x22, #EX_GRANTED_BY]
    bl cp_dv_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [x22, #EX_GRANTED_AT]
    bl cp_dv_text
    add x0, x28, #(7 * DV_SIZE)
    add x1, sp, #208                // new expires_rfc or NULL
    bl cp_dv_opt_text
    add x0, x28, #(8 * DV_SIZE)
    bl cp_dv_null
    add x0, x28, #(9 * DV_SIZE)
    bl cp_dv_null
    add x0, x28, #(10 * DV_SIZE)
    bl cp_dv_null

    mov x0, x28
    mov x1, #11
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_CE]
    ldr x2, [x22, #EX_ROWID]        // same rowid
    add x3, sp, #928
    bl SYM(table_put)
    cbnz x0, .ca_not_mine

    // Populate output record for renew
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x20, #CC_OUT_KIND]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x20, #CC_OUT_NAME]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x20, #CC_OUT_PROV]
    ldp x9, x10, [x22, #EX_REASON]
    stp x9, x10, [x20, #CC_OUT_REASON]
    ldp x9, x10, [x22, #EX_GRANTED_BY]
    stp x9, x10, [x20, #CC_OUT_GBY]
    ldp x9, x10, [x22, #EX_GRANTED_AT]
    stp x9, x10, [x20, #CC_OUT_GAT]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x20, #CC_OUT_EXP]
    ADDR x9, cp_s_active
    mov x10, #6
    stp x9, x10, [x20, #CC_OUT_STATE]
    b .ca_write_hist

    // ---- Action 2: revoke (UPDATE capacity_exemptions SET ended_at=?, ended_action='revoked', ended_by=? at same rowid) ----
.ca_mut_revoke:
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [x22, #EX_PROVIDER] // keep existing provider in state row
    bl cp_dv_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x22, #EX_REASON]
    bl cp_dv_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x22, #EX_GRANTED_BY]
    bl cp_dv_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [x22, #EX_GRANTED_AT]
    bl cp_dv_text
    add x0, x28, #(7 * DV_SIZE)
    add x1, x22, #EX_EXPIRES_AT
    bl cp_dv_opt_text
    add x0, x28, #(8 * DV_SIZE)
    ldp x1, x2, [sp, #192]          // ended_at = now_sql
    bl cp_dv_text
    add x0, x28, #(9 * DV_SIZE)
    ADDR x1, cp_s_revoked
    mov x2, #7
    bl cp_dv_text
    add x0, x28, #(10 * DV_SIZE)
    ldp x1, x2, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl cp_dv_text

    mov x0, x28
    mov x1, #11
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_CE]
    ldr x2, [x22, #EX_ROWID]        // same rowid
    add x3, sp, #928
    bl SYM(table_put)
    cbnz x0, .ca_not_mine

    // Populate output record for revoke (note: provider & expires_at come from existing state row!)
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x20, #CC_OUT_KIND]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x20, #CC_OUT_NAME]
    ldp x9, x10, [x22, #EX_PROVIDER]
    stp x9, x10, [x20, #CC_OUT_PROV]
    ldp x9, x10, [x22, #EX_REASON]
    stp x9, x10, [x20, #CC_OUT_REASON]
    ldp x9, x10, [x22, #EX_GRANTED_BY]
    stp x9, x10, [x20, #CC_OUT_GBY]
    ldp x9, x10, [x22, #EX_GRANTED_AT]
    stp x9, x10, [x20, #CC_OUT_GAT]
    ldp x9, x10, [x22, #EX_EXPIRES_AT]
    stp x9, x10, [x20, #CC_OUT_EXP]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x20, #CC_OUT_END_AT]
    ADDR x9, cp_s_revoked
    mov x10, #7
    stp x9, x10, [x20, #CC_OUT_END_ACT]
    stp x9, x10, [x20, #CC_OUT_STATE]
    ldp x9, x10, [x19, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x20, #CC_OUT_END_BY]

    // History expires_at for revoke is existing.expires_at
    ldp x9, x10, [x22, #EX_EXPIRES_AT]
    stp x9, x10, [sp, #208]

    // ---- Append history row + index + sqlite_sequence ----
.ca_write_hist:
    ldr x26, [sp, #256]             // next_hist_id

    // A. Update/insert sqlite_sequence for "capacity_exemption_history"
    ldr x27, [sp, #456]             // seq_rowid
    cbnz x27, 110f
    mov x0, x24
    ldr w1, [x23, #DB_ROOT_SEQUENCE]
    add x2, sp, #264
    bl SYM(table_last)
    cbnz x0, .ca_not_mine
    ldr x27, [sp, #264]
    add x27, x27, #1
110:
    mov x0, x28
    ADDR x1, cp_t_ceh
    mov x2, #26
    bl cp_dv_text
    add x0, x28, #DV_SIZE
    mov x1, x26
    bl cp_dv_int
    mov x0, x28
    mov x1, #2
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x23, #DB_ROOT_SEQUENCE]
    mov x2, x27
    add x3, sp, #928
    bl SYM(table_put)
    cbnz x0, .ca_not_mine

    // B. Insert into capacity_exemption_history (10 cols: NULL, iid, kind, name, action, prov, reason, actor, expires, recorded_at)
    mov x0, x28
    bl cp_dv_null
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [sp, #144]
    bl cp_dv_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [sp, #128]
    bl cp_dv_text
    add x0, x28, #(4 * DV_SIZE)
    cbz x21, 111f
    cmp x21, #1
    b.eq 112f
    ADDR x1, cp_s_revoke
    mov x2, #6
    b 113f
111:
    ADDR x1, cp_s_grant
    mov x2, #5
    b 113f
112:
    ADDR x1, cp_s_renew
    mov x2, #5
113:
    bl cp_dv_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [sp, #160]          // CLI trimmed provider (even for revoke!)
    bl cp_dv_text
    add x0, x28, #(6 * DV_SIZE)
    add x1, sp, #176                // CLI trimmed reason or NULL
    bl cp_dv_opt_text
    add x0, x28, #(7 * DV_SIZE)
    ldp x1, x2, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl cp_dv_text
    add x0, x28, #(8 * DV_SIZE)
    add x1, sp, #208                // expires_rfc or NULL
    bl cp_dv_opt_text
    add x0, x28, #(9 * DV_SIZE)
    ldp x1, x2, [sp, #192]          // now_sql
    bl cp_dv_text

    mov x0, x28
    mov x1, #10
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_CEH]
    mov x2, x26
    add x3, sp, #928
    bl SYM(table_put)
    cbnz x0, .ca_not_mine

    // C. Insert into idx_capacity_exemption_history_issue: (issue_id, id, rowid)
    mov x0, x28
    ldp x1, x2, [x20, #CC_OUT_IID]
    bl cp_dv_text
    add x0, x28, #(1 * DV_SIZE)
    mov x1, x26
    bl cp_dv_int
    add x0, x28, #(2 * DV_SIZE)
    mov x1, x26
    bl cp_dv_int
    mov x0, x28
    mov x1, #3
    add x2, sp, #928
    bl SYM(record_make)
    mov x0, x24
    ldr w1, [x25, #RT_IDX_CEH_ISS]
    add x2, sp, #928
    bl SYM(index_put)
    cbnz x0, .ca_not_mine

    // Tell write_run: DB-only commit (no JSONL flush), touch lower(issue_id)
    mov x9, #1
    str x9, [x19, #WC_NO_FLUSH]
    str x9, [x19, #WC_NCHANGED]
    add x0, x20, #CC_OUT_IID
    add x1, x19, #WC_TOUCHED
    bl SYM(text_lower)
    mov x0, #0
    b .ca_ret

.ca_not_mine:
    mov x0, #NOT_MINE
.ca_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CA_FRAME
    ret

// ============================================================================
// Output emission & entry points
// ============================================================================

// cp_out_opt_json(x0 = key_lit, x1 = key_len, x2 = const STR *val): emits if val->p != 0
.p2align 2
cp_out_opt_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    ldr x9, [x19]
    cbz x9, 9f
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cap_cb(x0 = WRITE_CTX *, x1 = CAP_CTX *): cap_apply, and with WRF_ARGS the command's own words alone
.p2align 2
cap_cb:
    cbnz x0, cap_apply
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    mov x0, x19
    bl cp_words_wrong
    cbz x0, 9f
    mov x1, x0
    mov x0, x19
    bl cp_words_say
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cp_words_wrong(x0 = CAP_CTX *) -> 0 if the command's own words are right; 1: not one of --status and --group; 2: --expires is no time (CC_EXP_DATE has why)
.p2align 2
cp_words_wrong:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR
    mov x19, x0
    ldr w9, [x19, #CC_HAS_STATUS]
    ldr w10, [x19, #CC_HAS_GROUP]
    cmp w9, w10
    b.eq 1f
    ldr x9, [x19, #CC_ACTION]
    cmp x9, #2
    b.eq 8f
    ldr w9, [x19, #CC_HAS_EXPIRES]
    cbz w9, 8f
    ldp x9, x10, [x19, #CC_RAW_EXPIRES]
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x0, x1, [sp, #32]
    cbz x1, 8f
    ADDR x9, SYM(g_ctx)
    add x2, x9, #CTX_NOW_SEC
    mov x3, #0
    add x4, x19, #CC_EXP_DATE
    bl SYM(date_parse_flexible)
    cbz x0, 8f
    mov x0, #2
    b 9f
1:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cp_words_say(x0 = CAP_CTX *, x1 = what cp_words_wrong gave, 1 or 2) -> the status
.p2align 2
cp_words_say:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cmp x1, #1
    b.eq 1f
    ldp x9, x10, [x19, #CC_RAW_EXPIRES]
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x0, x1, [sp, #32]
    ADDR x9, SYM(g_ctx)
    add x2, x9, #CTX_NOW_SEC
    mov x3, #0
    add x4, x19, #CC_EXP_DATE
    bl SYM(date_parse_flexible)
    ADDR x1, cp_f_expires
    add x2, x19, #CC_EXP_DATE
    bl SYM(date_emit_error)
    b 9f
1:  ADDR x0, cp_f_capacity
    ADDR x1, cp_m_cap_flag
    mov x2, #cp_m_cap_flag_len
    bl SYM(error_validation)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cap_run(x0 = action [0=exempt, 1=renew, 2=revoke], x1 = cmd_id)
.p2align 2
cap_run:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x21, x0                     // action
    mov x22, x1                     // cmd_id

    // Refuse non-empty RUST_LOG
    ADDR x0, cp_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cr_not_mine

1:  mov x0, #CC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // CAP_CTX *ctx
    str x21, [x19, #CC_ACTION]

    mov x0, x22
    add x1, x19, #CC_LINE
    bl SYM(line_command)
    cbnz x0, .cr_not_mine

    // Reject unported globals
    add x20, x19, #CC_LINE
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cr_not_mine

    // Must have 1 positional ID
    ldr w9, [x20, #L_NWORDS]
    cmp w9, #1
    b.ne .cr_not_mine
    ldr x9, [x20, #L_WORDS]
    ldr x22, [x9]
    mov x0, x22
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_ID]

    // Extract --status, --group, --provider, --reason, --expires
    mov x0, x20
    mov w1, #OPT_STATUS
    bl SYM(line_value)
    cbz x0, 2f
    mov x22, x0
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_STATUS]
    mov w9, #1
    str w9, [x19, #CC_HAS_STATUS]

2:  mov x0, x20
    mov w1, #OPT_GROUP
    bl SYM(line_value)
    cbz x0, 3f
    mov x22, x0
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_GROUP]
    mov w9, #1
    str w9, [x19, #CC_HAS_GROUP]

3:  mov x0, x20
    mov w1, #OPT_PROVIDER
    bl SYM(line_value)
    cbz x0, .cr_not_mine
    mov x22, x0
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_PROV]

    mov x0, x20
    mov w1, #OPT_REASON
    bl SYM(line_value)
    cbz x0, 4f
    mov x22, x0
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_REASON]
    mov w9, #1
    str w9, [x19, #CC_HAS_REASON]

4:  cmp x21, #2
    b.eq 5f
    mov x0, x20
    mov w1, #OPT_EXPIRES
    bl SYM(line_value)
    cbz x0, 5f
    mov x22, x0
    bl cp_c_len
    stp x22, x0, [x19, #CC_RAW_EXPIRES]
    mov w9, #1
    str w9, [x19, #CC_HAS_EXPIRES]

5:  // Validate UTF-8 of all CLI strings before setup/locks
    ldp x0, x1, [x19, #CC_RAW_ID]
    cbz x1, 51f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine
51: ldp x0, x1, [x19, #CC_RAW_STATUS]
    cbz x1, 52f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine
52: ldp x0, x1, [x19, #CC_RAW_GROUP]
    cbz x1, 53f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine
53: ldp x0, x1, [x19, #CC_RAW_PROV]
    cbz x1, 54f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine
54: ldp x0, x1, [x19, #CC_RAW_REASON]
    cbz x1, 55f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine
55: ldp x0, x1, [x19, #CC_RAW_EXPIRES]
    cbz x1, 56f
    bl SYM(k_utf8)
    cbz x0, .cr_not_mine

56: // Open tracker without blanket policy refusal
    add x0, x19, #CC_SETUP
    bl SYM(setup_open_base)
    cbz x0, 57f
    bl SYM(setup_config_stops)      // where nothing is imported first, the command's own words come before those about the settings
    cbz x0, 565f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 561f               // F_NO_DB
    bl SYM(setup_no_auto_import)
    cbnz x0, 561f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 565f
561: mov x0, x19
    bl cp_words_wrong
    cbz x0, 565f
    mov x22, x0
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x23, x0
    add x0, x19, #CC_SETUP
    mov x1, #HOLD_TWO
    mov x2, x23
    bl SYM(hold_take)
    cbnz x0, .cr_ret
    mov x0, x19
    mov x1, x22
    bl cp_words_say
    mov x22, x0
    mov x0, x23
    bl SYM(hold_drop)
    mov x0, x22
    b .cr_ret
565: add x0, x19, #CC_SETUP
    bl SYM(setup_open_said)
    cbz x0, 57f
    bl cp_detect_no_tracker
    cbz x0, .cr_not_mine
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    bl SYM(error_not_initialized)
    b .cr_ret

57: bl SYM(setup_prefix_unusable)   // beside a database cap_apply says it, behind the command's own words
    cbz x0, 59f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 58f                 // F_NO_DB: those words come first there, too
    mov x0, x19
    bl cp_words_wrong
    cbnz x0, 59f
    b 585f
58: ldr w9, [x19, #(CC_SETUP + SU_HAS_DB)]
    cbnz w9, 59f
585: add x0, x19, #CC_SETUP
    bl SYM(setup_config_said)
    b .cr_not_mine
59:

    // Capture output flags after setup_open_base
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    and w10, w22, #F_JSON
    str w10, [x19, #CC_IS_JSON]
    and w11, w22, #F_QUIET
    str w11, [x19, #CC_IS_QUIET]

    // Detect rich TTY coloring (matches cmd_gate.S & OutputContext)
    cbnz w10, 10f
    cbnz w11, 10f
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 10f
    tbnz x22, #3, 10f               // F_NO_COLOR
    ADDR x0, cp_env_no_color
    bl SYM(env_find)
    cbz x0, 6f
    ldrb w9, [x0]
    cbnz w9, 10f
6:  ADDR x0, cp_env_term
    bl SYM(env_find)
    cbz x0, 7f
    mov x22, x0
    bl cp_c_len
    mov x23, x0
    mov x0, x22
    mov x1, x23
    ADDR x2, cp_s_dumb
    mov x3, #4
    bl cp_eq_ascii_ci
    cbnz x0, 10f
    mov x0, x22
    mov x1, x23
    ADDR x2, cp_s_unknown
    mov x3, #7
    bl cp_eq_ascii_ci
    cbnz x0, 10f
7:  mov w9, #1
    str w9, [x19, #CC_TTY_COLOR]

10: // Execute under write_run(setup, WRF_NO_EXPORT | WRF_EARLY, cap_apply, ctx)
    add x0, x19, #CC_SETUP
    mov x1, #(WRF_NO_EXPORT | WRF_EARLY | WRF_CONFIG | WRF_ARGS)
    ADDR x2, cap_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cr_ret

    // ---- Emit CapacityExemptionRecord ----
    ldr w9, [x19, #CC_IS_JSON]
    cbz w9, 40f

    // JSON (and TOON via main.S::toon_finish when F_TOON is set)
    ADDR x0, cp_j_iid
    mov x1, #cp_j_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_IID]
    bl SYM(out_quoted)

    ADDR x0, cp_j_kind
    mov x1, #cp_j_kind_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_KIND]
    bl SYM(out_quoted)

    ADDR x0, cp_j_name
    mov x1, #cp_j_name_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_NAME]
    bl SYM(out_quoted)

    ADDR x0, cp_j_prov
    mov x1, #cp_j_prov_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_PROV]
    bl SYM(out_quoted)

    ADDR x0, cp_j_reason
    mov x1, #cp_j_reason_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_REASON]
    bl SYM(out_quoted)

    ADDR x0, cp_j_gby
    mov x1, #cp_j_gby_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_GBY]
    bl SYM(out_quoted)

    ADDR x0, cp_j_gat
    mov x1, #cp_j_gat_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_GAT]
    bl SYM(out_quoted)

    ADDR x0, cp_j_exp
    mov x1, #cp_j_exp_len
    add x2, x19, #CC_OUT_EXP
    bl cp_out_opt_json

    ADDR x0, cp_j_end_at
    mov x1, #cp_j_end_at_len
    add x2, x19, #CC_OUT_END_AT
    bl cp_out_opt_json

    ADDR x0, cp_j_end_act
    mov x1, #cp_j_end_act_len
    add x2, x19, #CC_OUT_END_ACT
    bl cp_out_opt_json

    ADDR x0, cp_j_end_by
    mov x1, #cp_j_end_by_len
    add x2, x19, #CC_OUT_END_BY
    bl cp_out_opt_json

    ADDR x0, cp_j_state
    mov x1, #cp_j_state_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_STATE]
    bl SYM(out_quoted)

    ADDR x0, cp_j_end
    mov x1, #cp_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cr_ret

40: // Plain / rich TTY text (unless -q)
    ldr w9, [x19, #CC_IS_QUIET]
    cbnz w9, 49f
    ldr w9, [x19, #CC_TTY_COLOR]
    cbnz w9, 41f
    ADDR x0, cp_t_ok_plain
    mov x1, #cp_t_ok_plain_len
    b 42f
41: ADDR x0, cp_t_ok_color
    mov x1, #cp_t_ok_color_len
42: bl SYM(out_bytes)

    ldr x9, [x19, #CC_ACTION]
    cbz x9, 43f
    cmp x9, #1
    b.eq 44f
    ADDR x0, cp_t_revoked
    mov x1, #cp_t_revoked_len
    b 45f
43: ADDR x0, cp_t_granted
    mov x1, #cp_t_granted_len
    b 45f
44: ADDR x0, cp_t_renewed
    mov x1, #cp_t_renewed_len
45: bl SYM(out_bytes)

    ADDR x0, cp_t_mid1
    mov x1, #cp_t_mid1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_IID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, cp_m_on
    mov x1, #cp_m_on_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_KIND]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, cp_m_sq
    mov x1, #cp_m_sq_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_NAME]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, cp_t_mid2
    mov x1, #cp_t_mid2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_PROV]
    mov x2, #0
    bl SYM(out_clean)

    ldr x9, [x19, #CC_OUT_EXP]
    cbnz x9, 46f
    ADDR x0, cp_t_no_exp
    mov x1, #cp_t_no_exp_len
    bl SYM(out_bytes)
    b 49f
46: ADDR x0, cp_t_exp_pre
    mov x1, #cp_t_exp_pre_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CC_OUT_EXP]
    mov x2, #1                      // ctx.success applies sanitize_terminal_text
    bl SYM(out_clean)
    ADDR x0, cp_t_end_par
    mov x1, #cp_t_end_par_len
    bl SYM(out_bytes)

49: mov x0, #0
    b .cr_ret

.cr_not_mine:
    mov x0, #NOT_MINE
.cr_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t cmd_capacity(void): dispatches to the four commands
FN(cmd_capacity)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_CAPACITY_EXEMPT
    b.eq 1f
    cmp x0, #CMD_CAPACITY_RENEW
    b.eq 2f
    cmp x0, #CMD_CAPACITY_REVOKE
    b.eq 3f
    cmp x0, #CMD_CAPACITY_EXEMPTIONS
    b.eq 4f
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
1:  mov x0, #0
    mov x1, #CMD_CAPACITY_EXEMPT
    ldp x29, x30, [sp], #16
    b cap_run
2:  mov x0, #1
    mov x1, #CMD_CAPACITY_RENEW
    ldp x29, x30, [sp], #16
    b cap_run
3:  mov x0, #2
    mov x1, #CMD_CAPACITY_REVOKE
    ldp x29, x30, [sp], #16
    b cap_run
4:  ldp x29, x30, [sp], #16
    b SYM(cmd_capacity_exemptions)
END(cmd_capacity)

NOTE_STACK
