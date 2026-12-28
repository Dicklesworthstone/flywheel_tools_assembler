// read_gate.S (arm64): `br gate list <id>` (SPEC.md S25.2-S25.4, S95, l2-reads.txt, lane 2).
// Exports:
//   int64_t cmd_gate_list(void)
// Handles JSON, TOON (via main.S toon_finish), quiet (-q), plain text, rich TTY upgrade,
// legacy unscoped gate results + stderr warning, and policy workflow.gates evaluation.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

// ID_RES offsets (ids.S)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48

// Policy struct offsets (api.h / policy.S)
#define PGS_NAME        0
#define PGS_IS_MIN_REV  16
#define PGS_MIN_REV     24
#define PGS_SIZE        32

#define PGT_FROM        0
#define PGT_TO          16
#define PGT_SPECS       32
#define PGT_NSPECS      40
#define PGT_SIZE        48

#define PGV_GATE        0
#define PGV_PROV        16
#define PGV_PASSED      32
#define PGV_SIZE        40

#define PMC_FROM        16
#define PMC_LABELS      144
#define PMC_NLABELS     152
#define PMC_PRIO        160
#define PMC_SIZE        192

// GateRecord in memory (144 bytes)
#define GH_ID           0       // u64
#define GH_REV          8       // u64
#define GH_FROM         16      // STR
#define GH_TO           32      // STR
#define GH_GATE         48      // STR
#define GH_PROV         64      // STR
#define GH_NOTE         80      // STR
#define GH_RECBY        96      // STR
#define GH_RECAT        112     // STR
#define GH_PASSED       128     // u32 (0/1)
#define GH_HAS_NOTE     132     // u32 (0/1)
#define GH_HAS_RECBY    136     // u32 (0/1)
#define GH_SIZE         144

// LegacyGate in memory (64 bytes)
#define GL_GATE         0       // STR
#define GL_PROV         16      // STR
#define GL_NOTE         32      // STR
#define GL_PASSED       48      // u32 (0/1)
#define GL_HAS_NOTE     52      // u32 (0/1)
#define GL_SIZE         64

// GL_CTX: command state in arena (zeroed, 656 bytes; small fields first so all ldp/stp offsets <= 504)
#define GC_POL          0       // POLICY *
#define GC_ISSUE        8       // const ISSUE *
#define GC_ISS_ID       16      // STR canonical issue id
#define GC_ISS_STATUS   32      // STR issue status
#define GC_HIST_P       48      // GH *
#define GC_HIST_N       56      // u64
#define GC_HIST_CAP     64      // u64
#define GC_LEG_P        72      // GL *
#define GC_LEG_N        80      // u64
#define GC_LEG_CAP      88      // u64
#define GC_REV          96      // u64 status_revision
#define GC_ROOT_GHIST   104     // u32
#define GC_ROOT_GR      108     // u32
#define GC_TRANS_P      112     // POLICY_GATE_TRANS *
#define GC_TRANS_N      120     // u64
#define GC_IS_JSON      128     // u32
#define GC_IS_QUIET     132     // u32
#define GC_IS_NO_DB     136     // u32
#define GC_HAS_PFX      140     // u32
#define GC_PFX          144     // STR
#define GC_RAW_ID       160     // STR
#define GC_SETUP        176     // SETUP (128)
#define GC_SET          304     // SET (64)
#define GC_LINE         368     // LINE (32)
#define GC_DB           400     // DB (256)
#define GC_SIZE         656

RODATA
gl_env_tmpdir:      .asciz "TMPDIR="
gl_s_table:         .ascii "table"
gl_s_ghist:         .ascii "gate_result_history"
gl_s_gr:            .ascii "gate_results"
gl_s_st_chg:        .ascii "status_changed"
gl_s_pfx_key:       .ascii "issue_prefix"
gl_mk_wit:          .ascii "runtime_schema_witness_v1"
.equ gl_mk_wit_len, . - gl_mk_wit
gl_mv_wit61:        .ascii "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-61"
.equ gl_mv_wit61_len, . - gl_mv_wit61
gl_leftovers:
    .asciz "/beads.db-wal"
    .asciz "/beads.db-journal"
    .asciz "/beads.db-shm"
    .asciz "/beads.db-wal-cert"
    .asciz "/beads.db-wal-cert-head"
    .asciz "/beads.db-fsqlite-ns-gate"
    .asciz "/beads.db-fsqlite-ns-use"
    .asciz "/beads.db.fsqlite-migration-state"
    .asciz "/.br_recovery"
    .asciz "/.fsqlite-migration-state"
    .byte 0

TEXT_LIT gl_j_open,         "{\"issue_id\":"
TEXT_LIT gl_j_cur_st,       ",\"current_status\":"
TEXT_LIT gl_j_hist,         ",\"history\":["
TEXT_LIT gl_j_leg,          "],\"legacy_results\":["
TEXT_LIT gl_j_trans,        "],\"gated_transitions\":["
TEXT_LIT gl_j_end,          "]}\n"
TEXT_LIT gl_j_comma,        ","
TEXT_LIT gl_j_rcb,          "}"
TEXT_LIT gl_j_rbr,          "]"

TEXT_LIT gl_jh_id,          "{\"id\":"
TEXT_LIT gl_jh_iid,         ",\"issue_id\":"
TEXT_LIT gl_jh_from,        ",\"from_status\":"
TEXT_LIT gl_jh_to,          ",\"to_status\":"
TEXT_LIT gl_jh_rev,         ",\"status_revision\":"
TEXT_LIT gl_jh_gate,        ",\"gate\":"
TEXT_LIT gl_jh_prov,        ",\"provider\":"
TEXT_LIT gl_jh_pass_t,      ",\"passed\":true"
TEXT_LIT gl_jh_pass_f,      ",\"passed\":false"
TEXT_LIT gl_jh_note,        ",\"note\":"
TEXT_LIT gl_jh_recby,       ",\"recorded_by\":"
TEXT_LIT gl_jh_recat,       ",\"recorded_at\":"

TEXT_LIT gl_jl_gate,        "{\"gate\":"

TEXT_LIT gl_jt_from,        "{\"from\":"
TEXT_LIT gl_jt_to,          ",\"to\":"
TEXT_LIT gl_jt_gates,       ",\"gates\":["
TEXT_LIT gl_jt_sat_t,       ",\"satisfied\":true}"
TEXT_LIT gl_jt_sat_f,       ",\"satisfied\":false}"
TEXT_LIT gl_jt_gsat_t,      "],\"satisfied\":true}"
TEXT_LIT gl_jt_gsat_f,      "],\"satisfied\":false}"

TEXT_LIT gl_w_legacy,       "Warning: Legacy unscoped gate results follow; they are audit-only and cannot satisfy a transition.\n"
TEXT_LIT gl_t_info_col,     "\x1b[34m\xe2\x84\xb9\x1b[0m "
TEXT_LIT gl_t_info_raw,     "\xe2\x84\xb9 "
TEXT_LIT gl_t_none1,        "No gate results recorded for "
TEXT_LIT gl_t_dot_nl,       ".\n"
TEXT_LIT gl_t_hdr1,         "Scoped gate history for "
TEXT_LIT gl_t_col_nl,       ":\n"
TEXT_LIT gl_t_sp2,          "  "
TEXT_LIT gl_t_sp4,          "    "
TEXT_LIT gl_t_lbr,          " ["
TEXT_LIT gl_t_rbr_col,      "]: "
TEXT_LIT gl_t_pass,         "pass"
TEXT_LIT gl_t_fail,         "fail"
TEXT_LIT gl_t_lparen,       " ("
TEXT_LIT gl_t_arrow,        " -> "
TEXT_LIT gl_t_rev,          ", revision "
TEXT_LIT gl_t_rparen,       ")"
TEXT_LIT gl_t_dash,         " \xe2\x80\x94 "
TEXT_LIT gl_t_leg_tag,      " (legacy, unscoped)\n"
TEXT_LIT gl_t_nl,           "\n"
TEXT_LIT gl_t_req_hdr,      "\nRequired gates for next transitions:\n"
TEXT_LIT gl_t_ok_nl,        " [OK]\n"
TEXT_LIT gl_t_blk_nl,       " [BLOCKED]\n"
TEXT_LIT gl_t_sat_nl,       ": satisfied\n"
TEXT_LIT gl_t_miss_nl,      ": missing\n"

TEXT

// ============================================================================
// Small helpers
// ============================================================================

// gl_c_len(x0=cstr) -> len
.p2align 2
gl_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// gl_memcpy(x0=dst, x1=src, x2=n)
.p2align 2
gl_memcpy:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  ret

// gl_str_eq_lit(x0=STR *, x1=lit_p, x2=lit_n) -> 1 or 0
.p2align 2
gl_str_eq_lit:
    ldp x3, x4, [x0]
    cmp x4, x2
    b.ne 9f
    mov x0, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// gl_str_eq(x0=STR *a, x1=STR *b) -> 1 or 0
.p2align 2
gl_str_eq:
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

// gl_ascii_ci_eq(x0=p1, x1=n1, x2=p2, x3=n2) -> 1 if ASCII case-insensitive equal, else 0. Leaf.
.p2align 2
gl_ascii_ci_eq:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w7, w5, #'A'
    cmp w7, #25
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

// gl_leg_cmp(x0=GL *a, x1=GL *b) -> <0, 0, >0 by (gate, provider)
.p2align 2
gl_leg_cmp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl SYM(k_compare)               // GL_GATE is at offset 0
    cbnz x0, 9f
    add x0, x19, #GL_PROV
    add x1, x20, #GL_PROV
    bl SYM(k_compare)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gl_seed_nodb_if_unset_tmpdir(x0=SETUP *su):
// On --no-db with TMPDIR unset (macOS), seeds SU_CACHE from issues.jsonl (or empty SET if absent).
.p2align 2
gl_seed_nodb_if_unset_tmpdir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR mapped
    mov x19, x0
    ldr x9, [x19, #SU_CACHE]
    cbnz x9, 9f
    ADDR x0, gl_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 1f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SU_CACHE]
    b 9f
1:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    add x0, sp, #32
    mov x1, x20
    bl SYM(jsonl_read)
    cbnz x0, 9f
    str x20, [x19, #SU_CACHE]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gl_db_cfg_cb(x0=const DB_ROW *, x1=GL_CTX *gc): reads issue_prefix from DB config table.
.p2align 2
gl_db_cfg_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48B), [sp, #80]: ncols
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ADDR x1, gl_s_pfx_key
    mov x2, #12
    bl gl_str_eq_lit
    cbz x0, 8f
    ldp x9, x10, [sp, #(32 + DV_SIZE + DV_PTR)]
    cbz x10, 8f
    stp x9, x10, [x19, #GC_PFX]
    mov w11, #1
    str w11, [x19, #GC_HAS_PFX]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gl_resolve_prefix(x0=GL_CTX *gc): sets GC_HAS_PFX / GC_PFX (setup_prefix -> DB config -> id_first_prefix).
.p2align 2
gl_resolve_prefix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    // 1. Configured prefix (SU_PREFIX from config.yaml / env)?
    ldp x9, x10, [x19, #(GC_SETUP + SU_PREFIX)]
    cbz x10, 1f
    stp x9, x10, [x19, #GC_PFX]
    mov w11, #1
    str w11, [x19, #GC_HAS_PFX]
    b 9f
1:  ldr w9, [x19, #GC_IS_NO_DB]
    cbnz w9, 2f
    ldr w9, [x19, #(GC_SETUP + SU_HAS_DB)]
    cbz w9, 2f
    ldr x0, [x19, #(GC_SETUP + SU_DB)]
    add x1, x19, #GC_DB
    bl SYM(db_open)
    cbnz x0, 2f
    ldr w1, [x19, #(GC_DB + DB_ROOT_CONFIG)]
    cbz w1, 2f
    add x0, x19, #GC_DB
    ADDR x2, gl_db_cfg_cb
    mov x3, x19
    bl SYM(tree_walk)
    ldr w9, [x19, #GC_HAS_PFX]
    cbnz w9, 9f
2:  add x0, x19, #GC_SET
    add x1, x19, #GC_PFX
    bl SYM(id_first_prefix)
    cbz x0, 9f
    mov w9, #1
    str w9, [x19, #GC_HAS_PFX]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// SQLite table walk callbacks for gate_result_history, gate_results, events
// ============================================================================

// gl_master_cb(x0=const DB_ROW *, x1=GL_CTX *gc) -> 0 or NOT_MINE
.p2align 2
gl_master_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]: DB_VAL[5] (120B), [sp, #160]: ncols
    mov x19, x1
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #4
    b.lo 8f
    // col 0 == "table", col 1 = name, col 3 = rootpage
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, gl_s_table
    mov x2, #5
    bl gl_str_eq_lit
    cbz x0, 8f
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
    ADDR x1, gl_s_ghist
    mov x2, #19
    bl gl_str_eq_lit
    cbz x0, 1f
    str w20, [x19, #GC_ROOT_GHIST]
    b 8f
1:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gl_s_gr
    mov x2, #12
    bl gl_str_eq_lit
    cbz x0, 8f
    str w20, [x19, #GC_ROOT_GR]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// gl_hist_push(x0=GL_CTX *gc) -> x0 = GH *slot
.p2align 2
gl_hist_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #GC_HIST_N]
    ldr x21, [x19, #GC_HIST_CAP]
    cmp x20, x21
    b.lo 1f
    mov x9, #16
    lsl x10, x21, #1
    cmp x21, #0
    csel x21, x9, x10, eq
    mov x9, #GH_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x9, x0
    ldr x1, [x19, #GC_HIST_P]
    cbz x20, 15f
    mov x10, #GH_SIZE
    mul x2, x20, x10
    mov x0, x9
    stp x9, xzr, [sp, #-16]!
    bl gl_memcpy
    ldp x9, xzr, [sp], #16
15: str x9, [x19, #GC_HIST_P]
    str x21, [x19, #GC_HIST_CAP]
1:  ldr x9, [x19, #GC_HIST_P]
    mov x10, #GH_SIZE
    madd x0, x20, x10, x9
    add x20, x20, #1
    str x20, [x19, #GC_HIST_N]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gl_leg_push(x0=GL_CTX *gc) -> x0 = GL *slot
.p2align 2
gl_leg_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #GC_LEG_N]
    ldr x21, [x19, #GC_LEG_CAP]
    cmp x20, x21
    b.lo 1f
    mov x9, #16
    lsl x10, x21, #1
    cmp x21, #0
    csel x21, x9, x10, eq
    lsl x0, x21, #6                 // * GL_SIZE (64)
    bl SYM(arena_alloc)
    mov x9, x0
    ldr x1, [x19, #GC_LEG_P]
    cbz x20, 15f
    lsl x2, x20, #6
    mov x0, x9
    stp x9, xzr, [sp, #-16]!
    bl gl_memcpy
    ldp x9, xzr, [sp], #16
15: str x9, [x19, #GC_LEG_P]
    str x21, [x19, #GC_LEG_CAP]
1:  ldr x9, [x19, #GC_LEG_P]
    add x0, x9, x20, lsl #6
    add x20, x20, #1
    str x20, [x19, #GC_LEG_N]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gl_hist_cb(x0=const DB_ROW *, x1=GL_CTX *gc) -> 0 or NOT_MINE
// Validates every row of gate_result_history (matching store.rt::gate_rows) and collects those matching GC_ISS_ID.
.p2align 2
gl_hist_cb:
    sub sp, sp, #336
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..311]: DB_VAL[11] (264B)
    // [sp, #312]:     ncols
    mov x19, x0                     // row
    mov x20, x1                     // gc
    add x1, sp, #48
    mov x2, #11
    add x3, sp, #312
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #312]
    cmp x9, #11
    b.lo 9f
    // rowid must be >= 0
    ldr x21, [x19, #DR_ROWID]
    tbnz x21, #63, 9f
    // col 0: NULL or INT == rowid
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cbz x9, 1f                      // DB_VAL_NULL == 0
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #(48 + 0 * DV_SIZE + DV_INT)]
    cmp x10, x21
    b.ne 9f
1:  // col 1,2,3,5,6,10 must be TEXT
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // col 4: status_revision INT >= 0
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #(48 + 4 * DV_SIZE + DV_INT)]
    tbnz x10, #63, 9f
    ldr x9, [sp, #(48 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // col 7: passed INT
    ldr x9, [sp, #(48 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    // col 8: note NULL or TEXT
    ldr x9, [sp, #(48 + 8 * DV_SIZE + DV_TYPE)]
    cbz x9, 2f
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
2:  // col 9: recorded_by NULL or TEXT
    ldr x9, [sp, #(48 + 9 * DV_SIZE + DV_TYPE)]
    cbz x9, 3f
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
3:  // col 10: recorded_at TEXT
    ldr x9, [sp, #(48 + 10 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f

    // Filter: col 1 == GC_ISS_ID
    add x0, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #GC_ISS_ID
    bl gl_str_eq
    cbz x0, 8f

    // Append to GC_HIST
    mov x0, x20
    bl gl_hist_push
    mov x22, x0
    str x21, [x22, #GH_ID]
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_INT)]
    str x9, [x22, #GH_REV]
    ldp x9, x10, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_FROM]
    ldp x9, x10, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_TO]
    ldp x9, x10, [sp, #(48 + 5 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_GATE]
    ldp x9, x10, [sp, #(48 + 6 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_PROV]
    ldr x9, [sp, #(48 + 7 * DV_SIZE + DV_INT)]
    cmp x9, #0
    cset w10, ne
    str w10, [x22, #GH_PASSED]
    ldr x9, [sp, #(48 + 8 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    cset w10, eq
    str w10, [x22, #GH_HAS_NOTE]
    cbz w10, 4f
    ldp x9, x10, [sp, #(48 + 8 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_NOTE]
4:  ldr x9, [sp, #(48 + 9 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    cset w10, eq
    str w10, [x22, #GH_HAS_RECBY]
    cbz w10, 5f
    ldp x9, x10, [sp, #(48 + 9 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_RECBY]
5:  ldp x9, x10, [sp, #(48 + 10 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #GH_RECAT]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #336
    ret

// gl_hist_has_pair(x0=GL_CTX *gc, x1=STR *gate, x2=STR *prov) -> 1 if exact (gate, prov) exists in GC_HIST
.p2align 2
gl_hist_has_pair:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #GC_HIST_P]  // p, n
    mov x21, x1                     // gate
    mov x22, x2                     // prov
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    mov x9, #GH_SIZE
    madd x24, x23, x9, x19
    add x0, x24, #GH_GATE
    mov x1, x21
    bl gl_str_eq
    cbz x0, 2f
    add x0, x24, #GH_PROV
    mov x1, x22
    bl gl_str_eq
    cbnz x0, 7f
2:  add x23, x23, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gl_leg_cb(x0=const DB_ROW *, x1=GL_CTX *gc) -> 0 or NOT_MINE
// Validates every row of gate_results and collects rows matching GC_ISS_ID whose (gate, provider) is not in history.
.p2align 2
gl_leg_cb:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..167]: DB_VAL[5] (120B), [sp, #176]: ncols
    mov x19, x1                     // gc
    add x1, sp, #48
    mov x2, #5
    add x3, sp, #176
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #176]
    cmp x9, #4
    b.lo 9f
    // col 0,1,2 TEXT; col 3 INT; col 4 optional NULL/TEXT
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
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #176]
    cmp x10, #5
    b.lo 1f
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cbz x9, 1f
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
1:  // Filter: col 0 == GC_ISS_ID
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    add x1, x19, #GC_ISS_ID
    bl gl_str_eq
    cbz x0, 8f
    // Exclude if (gate, provider) already in history
    mov x0, x19
    add x1, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    add x2, sp, #(48 + 2 * DV_SIZE + DV_PTR)
    bl gl_hist_has_pair
    cbnz x0, 8f

    mov x0, x19
    bl gl_leg_push
    mov x20, x0
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #GL_GATE]
    ldp x9, x10, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #GL_PROV]
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_INT)]
    cmp x9, #0
    cset w10, ne
    str w10, [x20, #GL_PASSED]
    ldr x10, [sp, #176]
    cmp x10, #5
    b.lo 8f
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov w10, #1
    str w10, [x20, #GL_HAS_NOTE]
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #GL_NOTE]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// gl_sort_legacy(x0=GL_CTX *gc): bottom-up stable mergesort on GC_LEG by (gate, provider).
.p2align 2
gl_sort_legacy:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    ldp x19, x20, [x0, #GC_LEG_P]   // arr, n
    cmp x20, #1
    b.ls 9f
    lsl x0, x20, #6                 // n * 64
    bl SYM(arena_alloc)
    mov x21, x0                     // tmp
    mov x22, #1                     // width
1:  cmp x22, x20
    b.hs 9f
    mov x23, #0                     // left
2:  cmp x23, x20
    b.hs 8f
    add x24, x23, x22               // mid = min(left+width, n)
    cmp x24, x20
    csel x24, x24, x20, lo
    add x25, x24, x22               // right = min(mid+width, n)
    cmp x25, x20
    csel x25, x25, x20, lo
    mov x26, x23                    // i = left
    mov x27, x24                    // j = mid
    mov x14, x23                    // out = left
3:  cmp x26, x24
    b.hs 5f
    cmp x27, x25
    b.hs 4f
    stp x14, xzr, [sp, #-16]!
    add x0, x19, x26, lsl #6
    add x1, x19, x27, lsl #6
    bl gl_leg_cmp
    ldp x14, xzr, [sp], #16
    cmp x0, #0
    b.gt 35f
    add x0, x21, x14, lsl #6
    add x1, x19, x26, lsl #6
    mov x2, #GL_SIZE
    bl gl_memcpy
    add x26, x26, #1
    add x14, x14, #1
    b 3b
35: add x0, x21, x14, lsl #6
    add x1, x19, x27, lsl #6
    mov x2, #GL_SIZE
    bl gl_memcpy
    add x27, x27, #1
    add x14, x14, #1
    b 3b
4:  cmp x26, x24
    b.hs 6f
    add x0, x21, x14, lsl #6
    add x1, x19, x26, lsl #6
    mov x2, #GL_SIZE
    bl gl_memcpy
    add x26, x26, #1
    add x14, x14, #1
    b 4b
5:  cmp x27, x25
    b.hs 6f
    add x0, x21, x14, lsl #6
    add x1, x19, x27, lsl #6
    mov x2, #GL_SIZE
    bl gl_memcpy
    add x27, x27, #1
    add x14, x14, #1
    b 5b
6:  add x0, x19, x23, lsl #6
    add x1, x21, x23, lsl #6
    sub x2, x25, x23
    lsl x2, x2, #6
    bl gl_memcpy
    mov x23, x25
    b 2b
8:  lsl x22, x22, #1
    b 1b
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// gl_rev_cb(x0=const DB_ROW *, x1=GL_CTX *gc) -> 0 or NOT_MINE
// Computes max events.id where issue_id == GC_ISS_ID and event_type == "status_changed".
.p2align 2
gl_rev_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..103]: DB_VAL[3] (72B), [sp, #112]: ncols
    mov x19, x0                     // row
    mov x20, x1                     // gc
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #112
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #112]
    cmp x9, #3
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #GC_ISS_ID
    bl gl_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    ADDR x1, gl_s_st_chg
    mov x2, #14
    bl gl_str_eq_lit
    cbz x0, 8f
    // id = col 0 if INT >= 0 else DR_ROWID
    ldr x9, [x19, #DR_ROWID]
    ldr x10, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_INT
    b.ne 1f
    ldr x11, [sp, #(32 + 0 * DV_SIZE + DV_INT)]
    tbnz x11, #63, 1f
    mov x9, x11
1:  tbnz x9, #63, 8f
    ldr x10, [x20, #GC_REV]
    cmp x9, x10
    b.ls 8f
    str x9, [x20, #GC_REV]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// gl_load_db_gates(x0=GL_CTX *gc) -> 0 ok, NOT_MINE err
.p2align 2
gl_load_db_gates:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #GC_IS_NO_DB]
    cbnz w9, 8f
    ldr w9, [x19, #(GC_SETUP + SU_HAS_DB)]
    cbz w9, 8f
    ldr x0, [x19, #(GC_SETUP + SU_DB)]
    add x1, x19, #GC_DB
    bl SYM(db_open)
    cbnz x0, 9f
    // Find gate_result_history and gate_results table rootpages in sqlite_master
    add x0, x19, #GC_DB
    mov w1, #1
    ADDR x2, gl_master_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w20, [x19, #GC_ROOT_GHIST]
    cbz w20, 9f
    ldr w9, [x19, #GC_ROOT_GR]
    cbz w9, 9f
    // Scan gate_result_history (ascending rowid == ascending id)
    add x0, x19, #GC_DB
    mov w1, w20
    ADDR x2, gl_hist_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Scan gate_results (legacy unscoped)
    add x0, x19, #GC_DB
    ldr w1, [x19, #GC_ROOT_GR]
    ADDR x2, gl_leg_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x19
    bl gl_sort_legacy
    // Scan events for status_revision
    ldr w1, [x19, #(GC_DB + DB_ROOT_EVENTS)]
    cbz w1, 8f
    add x0, x19, #GC_DB
    ADDR x2, gl_rev_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// Effective verdicts for a transition (S95)
// ============================================================================

// gl_effective_verdicts(x0=GL_CTX *gc, x1=STR *from_s, x2=STR *to_s, x3=PGV **out_p) -> x0 = nverdicts
// Computes effective latest verdicts for (from_s, to_s, GC_REV) by walking sorted GC_HIST and upserting
// on ASCII-ci (gate, provider).
.p2align 2
gl_effective_verdicts:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str x3, [sp, #96]               // out_p
    mov x19, x0                     // gc
    mov x20, x1                     // from_s
    mov x21, x2                     // to_s
    ldr x22, [x19, #GC_HIST_N]
    cbz x22, 8f
    mov x9, #PGV_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // PGV *verdicts
    mov x24, #0                     // nverdicts
    ldr x25, [x19, #GC_HIST_P]
    mov x26, #0                     // i = 0..nhist-1
1:  cmp x26, x22
    b.hs 7f
    mov x9, #GH_SIZE
    madd x27, x26, x9, x25          // GH *h
    // Check status_revision == GC_REV
    ldr x9, [x27, #GH_REV]
    ldr x10, [x19, #GC_REV]
    cmp x9, x10
    b.ne 6f
    // Check from_status (ASCII ci)
    ldp x0, x1, [x27, #GH_FROM]
    ldp x2, x3, [x20]
    bl gl_ascii_ci_eq
    cbz x0, 6f
    // Check to_status (ASCII ci)
    ldp x0, x1, [x27, #GH_TO]
    ldp x2, x3, [x21]
    bl gl_ascii_ci_eq
    cbz x0, 6f
    // Upsert into verdicts[0..x24)
    mov x28, #0                     // j
2:  cmp x28, x24
    b.hs 4f
    mov x9, #PGV_SIZE
    madd x10, x28, x9, x23          // &verdicts[j]
    stp x10, xzr, [sp, #-16]!
    ldp x0, x1, [x10, #PGV_GATE]
    ldp x2, x3, [x27, #GH_GATE]
    bl gl_ascii_ci_eq
    ldp x10, xzr, [sp], #16
    cbz x0, 3f
    stp x10, xzr, [sp, #-16]!
    ldp x0, x1, [x10, #PGV_PROV]
    ldp x2, x3, [x27, #GH_PROV]
    bl gl_ascii_ci_eq
    ldp x10, xzr, [sp], #16
    cbnz x0, 5f
3:  add x28, x28, #1
    b 2b
4:  // Append new verdict
    mov x9, #PGV_SIZE
    madd x10, x24, x9, x23
    add x24, x24, #1
5:  // Store (gate, prov, passed) into [x10]
    ldp x9, x11, [x27, #GH_GATE]
    stp x9, x11, [x10, #PGV_GATE]
    ldp x9, x11, [x27, #GH_PROV]
    stp x9, x11, [x10, #PGV_PROV]
    ldr w9, [x27, #GH_PASSED]
    str x9, [x10, #PGV_PASSED]
6:  add x26, x26, #1
    b 1b
7:  ldr x9, [sp, #96]
    str x23, [x9]
    mov x0, x24
    b 9f
8:  ldr x9, [sp, #96]
    str xzr, [x9]
    mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gl_all_specs_sat(x0=PGS *specs, x1=nspecs, x2=PGV *verdicts, x3=nverdicts) -> 1 or 0
.p2align 2
gl_all_specs_sat:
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
1:  cmp x23, x20
    b.hs 7f
    lsl x9, x23, #5                 // * PGS_SIZE (32)
    add x0, x19, x9
    mov x1, x21
    mov x2, x22
    bl SYM(policy_gate_spec_satisfied)
    cbz x0, 8f
    add x23, x23, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Output formatters: JSON (also TOON via main.S) and Text / Rich TTY
// ============================================================================

// gl_emit_json(x0=GL_CTX *gc)
.p2align 2
gl_emit_json:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: PGV *verdicts, [sp, #104]: all_sat
    mov x19, x0

    ADDR x0, gl_j_open
    mov x1, #gl_j_open_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_ID]
    bl SYM(out_quoted)
    ADDR x0, gl_j_cur_st
    mov x1, #gl_j_cur_st_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_STATUS]
    bl SYM(out_quoted)
    ADDR x0, gl_j_hist
    mov x1, #gl_j_hist_len
    bl SYM(out_bytes)

    // history[]
    ldp x20, x21, [x19, #GC_HIST_P]
    mov x22, #0
10: cmp x22, x21
    b.hs 20f
    cbz x22, 11f
    ADDR x0, gl_j_comma
    mov x1, #1
    bl SYM(out_bytes)
11: mov x9, #GH_SIZE
    madd x23, x22, x9, x20
    ADDR x0, gl_jh_id
    mov x1, #gl_jh_id_len
    bl SYM(out_bytes)
    ldr x0, [x23, #GH_ID]
    bl SYM(out_u64)
    ADDR x0, gl_jh_iid
    mov x1, #gl_jh_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_ID]
    bl SYM(out_quoted)
    ADDR x0, gl_jh_from
    mov x1, #gl_jh_from_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_FROM]
    bl SYM(out_quoted)
    ADDR x0, gl_jh_to
    mov x1, #gl_jh_to_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_TO]
    bl SYM(out_quoted)
    ADDR x0, gl_jh_rev
    mov x1, #gl_jh_rev_len
    bl SYM(out_bytes)
    ldr x0, [x23, #GH_REV]
    bl SYM(out_u64)
    ADDR x0, gl_jh_gate
    mov x1, #gl_jh_gate_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_GATE]
    bl SYM(out_quoted)
    ADDR x0, gl_jh_prov
    mov x1, #gl_jh_prov_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_PROV]
    bl SYM(out_quoted)
    ldr w9, [x23, #GH_PASSED]
    cbz w9, 12f
    ADDR x0, gl_jh_pass_t
    mov x1, #gl_jh_pass_t_len
    b 13f
12: ADDR x0, gl_jh_pass_f
    mov x1, #gl_jh_pass_f_len
13: bl SYM(out_bytes)
    ldr w9, [x23, #GH_HAS_NOTE]
    cbz w9, 14f
    ADDR x0, gl_jh_note
    mov x1, #gl_jh_note_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_NOTE]
    bl SYM(out_quoted)
14: ldr w9, [x23, #GH_HAS_RECBY]
    cbz w9, 15f
    ADDR x0, gl_jh_recby
    mov x1, #gl_jh_recby_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_RECBY]
    bl SYM(out_quoted)
15: ADDR x0, gl_jh_recat
    mov x1, #gl_jh_recat_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GH_RECAT]
    bl SYM(out_quoted)
    ADDR x0, gl_j_rcb
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 10b

20: // legacy_results[]
    ADDR x0, gl_j_leg
    mov x1, #gl_j_leg_len
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #GC_LEG_P]
    mov x22, #0
21: cmp x22, x21
    b.hs 30f
    cbz x22, 22f
    ADDR x0, gl_j_comma
    mov x1, #1
    bl SYM(out_bytes)
22: add x23, x20, x22, lsl #6
    ADDR x0, gl_jl_gate
    mov x1, #gl_jl_gate_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GL_GATE]
    bl SYM(out_quoted)
    ADDR x0, gl_jh_prov
    mov x1, #gl_jh_prov_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GL_PROV]
    bl SYM(out_quoted)
    ldr w9, [x23, #GL_PASSED]
    cbz w9, 23f
    ADDR x0, gl_jh_pass_t
    mov x1, #gl_jh_pass_t_len
    b 24f
23: ADDR x0, gl_jh_pass_f
    mov x1, #gl_jh_pass_f_len
24: bl SYM(out_bytes)
    ldr w9, [x23, #GL_HAS_NOTE]
    cbz w9, 25f
    ADDR x0, gl_jh_note
    mov x1, #gl_jh_note_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #GL_NOTE]
    bl SYM(out_quoted)
25: ADDR x0, gl_j_rcb
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 21b

30: // gated_transitions[]
    ADDR x0, gl_j_trans
    mov x1, #gl_j_trans_len
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #GC_TRANS_P]
    mov x22, #0
31: cmp x22, x21
    b.hs 40f
    cbz x22, 32f
    ADDR x0, gl_j_comma
    mov x1, #1
    bl SYM(out_bytes)
32: mov x9, #PGT_SIZE
    madd x23, x22, x9, x20          // POLICY_GATE_TRANS *t
    mov x0, x19
    add x1, x19, #GC_ISS_STATUS
    add x2, x23, #PGT_TO
    add x3, sp, #96
    bl gl_effective_verdicts
    mov x24, x0                     // nverdicts
    ldr x25, [sp, #96]              // verdicts*
    ADDR x0, gl_jt_from
    mov x1, #gl_jt_from_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_STATUS]
    bl SYM(out_quoted)
    ADDR x0, gl_jt_to
    mov x1, #gl_jt_to_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PGT_TO]
    bl SYM(out_quoted)
    ADDR x0, gl_jt_gates
    mov x1, #gl_jt_gates_len
    bl SYM(out_bytes)
    ldp x26, x27, [x23, #PGT_SPECS] // specs*, nspecs
    mov x28, #0
    mov x9, #1
    str x9, [sp, #104]              // all_sat = 1
33: cmp x28, x27
    b.hs 36f
    cbz x28, 34f
    ADDR x0, gl_j_comma
    mov x1, #1
    bl SYM(out_bytes)
34: ADDR x0, gl_jl_gate
    mov x1, #gl_jl_gate_len
    bl SYM(out_bytes)
    lsl x9, x28, #5                 // * PGS_SIZE (32)
    add x9, x26, x9
    ldp x0, x1, [x9, #PGS_NAME]
    bl SYM(out_quoted)
    lsl x9, x28, #5
    add x0, x26, x9
    mov x1, x25
    mov x2, x24
    bl SYM(policy_gate_spec_satisfied)
    cbz x0, 35f
    ADDR x0, gl_jt_sat_t
    mov x1, #gl_jt_sat_t_len
    b 355f
35: str xzr, [sp, #104]             // all_sat = 0
    ADDR x0, gl_jt_sat_f
    mov x1, #gl_jt_sat_f_len
355: bl SYM(out_bytes)
    add x28, x28, #1
    b 33b
36: ldr x9, [sp, #104]
    cbz x9, 37f
    ADDR x0, gl_jt_gsat_t
    mov x1, #gl_jt_gsat_t_len
    b 38f
37: ADDR x0, gl_jt_gsat_f
    mov x1, #gl_jt_gsat_f_len
38: bl SYM(out_bytes)
    add x22, x22, #1
    b 31b

40: ADDR x0, gl_j_end
    mov x1, #gl_j_end_len
    bl SYM(out_bytes)
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gl_emit_text(x0=GL_CTX *gc, x1=rich_mode_val (0 plain, 1 rich-nocolor, 2 rich-color))
.p2align 2
gl_emit_text:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: PGV *verdicts, [sp, #104]: rich_mode
    mov x19, x0
    str x1, [sp, #104]

    // the warning about legacy results, behind what is in the note already: out_as_note keeps that
    ldr x9, [x19, #GC_LEG_N]
    cbz x9, 1f
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    ADDR x0, gl_w_legacy
    mov x1, #gl_w_legacy_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_as_note)

1:  ldr x20, [x19, #GC_HIST_N]
    ldr x21, [x19, #GC_LEG_N]
    orr x9, x20, x21
    cbnz x9, 10f

    // Empty history & legacy
    ldr x9, [sp, #104]
    cbz x9, 2f
    cmp x9, #2
    b.eq 15f
    ADDR x0, gl_t_info_raw
    mov x1, #gl_t_info_raw_len
    b 16f
15: ADDR x0, gl_t_info_col
    mov x1, #gl_t_info_col_len
16: bl SYM(out_bytes)
2:  ADDR x0, gl_t_none1
    mov x1, #gl_t_none1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_dot_nl
    mov x1, #gl_t_dot_nl_len
    bl SYM(out_bytes)
    b 30f

10: // Non-empty history or legacy
    ADDR x0, gl_t_hdr1
    mov x1, #gl_t_hdr1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_col_nl
    mov x1, #gl_t_col_nl_len
    bl SYM(out_bytes)

    // History rows
    ldr x22, [x19, #GC_HIST_P]
    mov x23, #0
11: cmp x23, x20
    b.hs 20f
    mov x9, #GH_SIZE
    madd x24, x23, x9, x22
    ADDR x0, gl_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GH_GATE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_lbr
    mov x1, #gl_t_lbr_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GH_PROV]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_rbr_col
    mov x1, #gl_t_rbr_col_len
    bl SYM(out_bytes)
    ldr w9, [x24, #GH_PASSED]
    cbz w9, 12f
    ADDR x0, gl_t_pass
    mov x1, #gl_t_pass_len
    b 13f
12: ADDR x0, gl_t_fail
    mov x1, #gl_t_fail_len
13: bl SYM(out_bytes)
    ADDR x0, gl_t_lparen
    mov x1, #gl_t_lparen_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GH_FROM]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_arrow
    mov x1, #gl_t_arrow_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GH_TO]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_rev
    mov x1, #gl_t_rev_len
    bl SYM(out_bytes)
    ldr x0, [x24, #GH_REV]
    bl SYM(out_u64)
    ADDR x0, gl_t_rparen
    mov x1, #1
    bl SYM(out_bytes)
    ldr w9, [x24, #GH_HAS_NOTE]
    cbz w9, 14f
    ADDR x0, gl_t_dash
    mov x1, #gl_t_dash_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GH_NOTE]
    mov x2, #0
    bl SYM(out_clean)
14: ADDR x0, gl_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x23, x23, #1
    b 11b

20: // Legacy rows
    ldr x22, [x19, #GC_LEG_P]
    mov x23, #0
21: cmp x23, x21
    b.hs 30f
    add x24, x22, x23, lsl #6
    ADDR x0, gl_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GL_GATE]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_lbr
    mov x1, #gl_t_lbr_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #GL_PROV]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_rbr_col
    mov x1, #gl_t_rbr_col_len
    bl SYM(out_bytes)
    ldr w9, [x24, #GL_PASSED]
    cbz w9, 22f
    ADDR x0, gl_t_pass
    mov x1, #gl_t_pass_len
    b 23f
22: ADDR x0, gl_t_fail
    mov x1, #gl_t_fail_len
23: bl SYM(out_bytes)
    ADDR x0, gl_t_leg_tag
    mov x1, #gl_t_leg_tag_len
    bl SYM(out_bytes)
    add x23, x23, #1
    b 21b

30: // Required gates for next transitions
    ldp x20, x21, [x19, #GC_TRANS_P]
    cbz x21, 90f
    ADDR x0, gl_t_req_hdr
    mov x1, #gl_t_req_hdr_len
    bl SYM(out_bytes)
    mov x22, #0
31: cmp x22, x21
    b.hs 90f
    mov x9, #PGT_SIZE
    madd x23, x22, x9, x20          // POLICY_GATE_TRANS *t
    mov x0, x19
    add x1, x19, #GC_ISS_STATUS
    add x2, x23, #PGT_TO
    add x3, sp, #96
    bl gl_effective_verdicts
    mov x24, x0                     // nverdicts
    ldr x25, [sp, #96]              // verdicts*
    ldp x26, x27, [x23, #PGT_SPECS] // specs*, nspecs

    ADDR x0, gl_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GC_ISS_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gl_t_arrow
    mov x1, #gl_t_arrow_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #PGT_TO]
    mov x2, #0
    bl SYM(out_clean)

    mov x0, x26
    mov x1, x27
    mov x2, x25
    mov x3, x24
    bl gl_all_specs_sat
    cbz x0, 32f
    ADDR x0, gl_t_ok_nl
    mov x1, #gl_t_ok_nl_len
    b 33f
32: ADDR x0, gl_t_blk_nl
    mov x1, #gl_t_blk_nl_len
33: bl SYM(out_bytes)

    mov x28, #0
34: cmp x28, x27
    b.hs 39f
    ADDR x0, gl_t_sp4
    mov x1, #4
    bl SYM(out_bytes)
    lsl x9, x28, #5
    add x9, x26, x9
    ldp x0, x1, [x9, #PGS_NAME]
    mov x2, #0
    bl SYM(out_clean)
    lsl x9, x28, #5
    add x0, x26, x9
    mov x1, x25
    mov x2, x24
    bl SYM(policy_gate_spec_satisfied)
    cbz x0, 35f
    ADDR x0, gl_t_sat_nl
    mov x1, #gl_t_sat_nl_len
    b 36f
35: ADDR x0, gl_t_miss_nl
    mov x1, #gl_t_miss_nl_len
36: bl SYM(out_bytes)
    add x28, x28, #1
    b 34b
39: add x22, x22, #1
    b 31b

90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gl_make_empty_db(x0 = SETUP *su) -> 0 ok (DB created, SU_HAS_DB=1), >0 emitted err, or NOT_MINE.
// When .beads/ exists with neither beads.db nor issues.jsonl, br gate list initializes an empty
// schema-19 cookie-61 beads.db under HOLD_TWO | HOLD_OPENERS_EX before resolving the issue ID.
.p2align 2
gl_make_empty_db:
    sub sp, sp, #(112 + H_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: PAGER *
    // [sp, #72]: DB *
    // [sp, #80]: hold active (0/1)
    // [sp, #96]: HOLD (H_SIZE)
    // [sp, #(96 + H_SIZE)]: stat buf (STAT_STRUCT)
    mov x19, x0
    str xzr, [sp, #80]

    bl SYM(setup_db_place)
    cbnz x0, .Lgme_nm

    // Verify no leftover DB sidecars or recovery state in .beads/ before taking locks
    ldp x20, x21, [x19, #SU_DIR]
    add x0, x21, #64
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x23, gl_leftovers
3:  ldrb w10, [x23]
    cbz w10, 5f
    add x11, x22, x21
4:  ldrb w10, [x23], #1
    strb w10, [x11], #1
    cbnz w10, 4b
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #(96 + H_SIZE)
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 3b
    b .Lgme_nm

5:  // Build empty schema-19 cookie-61 DB in memory before taking locks
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #72]
    ldr x0, [sp, #64]
    ldr x1, [sp, #72]
    bl SYM(newdb_fresh)
    cbnz x0, .Lgme_nm

    // Acquire HOLD_TWO | HOLD_OPENERS_EX and re-verify both beads.db & issues.jsonl are still absent
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #96
    bl SYM(hold_take)
    cbnz x0, .Lgme_ret
    mov x9, #1
    str x9, [sp, #80]

    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #(96 + H_SIZE)
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne .Lgme_nm

    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    add x2, sp, #(96 + H_SIZE)
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne .Lgme_nm

    // Commit empty DB
    ldr x0, [sp, #64]
    mov x1, x19
    add x2, sp, #96
    bl SYM(pager_commit)
    cbnz x0, .Lgme_nm

    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #80]
    mov w9, #1
    str w9, [x19, #SU_HAS_DB]
    str xzr, [x19, #SU_CACHE]
    str xzr, [x19, #SU_OPENED]
    mov x0, #0
    b .Lgme_ret

.Lgme_nm:
    ldr x9, [sp, #80]
    cbz x9, 9f
    add x0, sp, #96
    bl SYM(hold_drop)
9:  mov x0, #NOT_MINE
.Lgme_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + H_SIZE + STAT_STRUCT)
    ret

// ============================================================================
// Public entry point: cmd_gate_list (`br gate list <id>`)
// ============================================================================
FN(cmd_gate_list)
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]:   ID_RES (48B)
    // [sp, #96..287]:  POLICY_MOVE_CTX (192B)
    // [sp, #288..295]: ROUTES *
    // [sp, #296..311]: STR target_dir
    // [sp, #312..319]: is_local

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #GC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_GATE_LIST
    add x1, x19, #GC_LINE
    bl SYM(line_command)
    cbnz x0, .Lcgl_nm

    // Reject unported globals & require exactly 1 positional ID
    add x22, x19, #GC_LINE
    mov x0, x22
    mov w1, #OPT_VERBOSE
    bl SYM(line_value)
    cbnz x0, .Lcgl_nm
    mov x0, x22
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcgl_nm

    ldr w9, [x22, #L_NWORDS]
    cmp w9, #1
    b.ne .Lcgl_nm
    ldr x9, [x22, #L_WORDS]
    ldr x22, [x9]
    mov x0, x22
    bl gl_c_len
    stp x22, x0, [x19, #GC_RAW_ID]
    mov x1, x0
    mov x0, x22
    bl SYM(k_utf8)
    cbz x0, .Lcgl_nm

    // Open tracker: try setup_open first; if policy_setup_compat refused non-empty policy/routes,
    // fall back to setup_open_base + explicit policy_load_quiet/policy_load + routes_load.
    add x0, x19, #GC_SETUP
    bl SYM(setup_open)
    cbz x0, 10f
    add x0, x19, #GC_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lcgl_nm               // preserves kept fault from setup_open (e.g. NOT_INITIALIZED)

    add x0, x19, #GC_SETUP
    add x1, x19, #GC_POL
    bl SYM(policy_load)             // loads policy, warns on unknown keys, or emits exact invalid policy.yaml error
    cbz x0, 12f
    b .Lcgl_ret

10: // setup_open has loaded the policy, and has warned of what is odd in it. Here it only is read
    add x0, x19, #GC_SETUP
    add x1, x19, #GC_POL
    bl SYM(policy_load_quiet)
    cbnz x0, .Lcgl_ret

12: // Read resolved output flags AFTER setup
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #GC_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #GC_IS_QUIET]
    tst x9, #F_NO_DB
    cset w10, ne
    str w10, [x19, #GC_IS_NO_DB]

    // With --no-db and unset TMPDIR (macOS), seed SU_CACHE directly
    cbz w10, 14f
    add x0, x19, #GC_SETUP
    bl gl_seed_nodb_if_unset_tmpdir
    b 15f

14: // Empty .beads/ (no beads.db and no issues.jsonl): initialize empty schema-19 cookie-61 DB
    ldr w9, [x19, #(GC_SETUP + SU_HAS_DB)]
    cbnz w9, 15f
    ldr w9, [x19, #(GC_SETUP + SU_HAS_JSONL)]
    cbnz w9, 15f
    add x0, x19, #GC_SETUP
    bl gl_make_empty_db
    cmn x0, #1
    b.eq .Lcgl_nm
    cbnz x0, .Lcgl_ret

15: // Load issues (triggers any needed auto-import into pending DB)
    add x0, x19, #GC_SETUP
    add x1, x19, #GC_SET
    bl SYM(issue_all)
    cbz x0, 20f
    add x0, x19, #GC_SETUP
    bl SYM(read_failed)
    b .Lcgl_ret

20: // Resolve prefix and issue ID. What is odd in the policy has been said by now, by setup_open or by policy_load
    mov x0, x19
    bl gl_resolve_prefix
    add x0, x19, #GC_SET
    ldr w9, [x19, #GC_HAS_PFX]
    add x1, x19, #GC_PFX
    cmp w9, #0
    csel x1, xzr, x1, eq
    ldp x2, x3, [x19, #GC_RAW_ID]
    add x4, sp, #48                 // ID_RES *
    bl SYM(id_resolve)
    cbz x0, 25f
    add x1, sp, #48
    bl SYM(id_emit_error)
    b .Lcgl_ret

25: // Fetch resolved ISSUE * and its canonical id & status
    ldr x9, [sp, #(48 + IDR_INDEX)]
    tbnz x9, #63, .Lcgl_nm
    ldr x10, [x19, #(GC_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x22, x9, x11, x10          // const ISSUE *
    str x22, [x19, #GC_ISSUE]
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x19, #GC_ISS_ID]
    mov x0, x22
    mov x1, #I_STATUS
    add x2, x19, #GC_ISS_STATUS
    bl SYM(issue_text)
    cbnz x0, .Lcgl_nm

    // Load gate_result_history, gate_results, and events status_revision from DB
    mov x0, x19
    bl gl_load_db_gates
    cbnz x0, .Lcgl_nm

    // Compute policy gated_transitions for this issue's status/labels/priority
    ldr x0, [x19, #GC_POL]
    cbz x0, 30f
    // Zero POLICY_MOVE_CTX at [sp, #96..287]
    add x9, sp, #96
    mov x10, #PMC_SIZE
26: cbz x10, 27f
    stp xzr, xzr, [x9], #16
    sub x10, x10, #16
    b 26b
27: add x9, sp, #96
    ldp x10, x11, [x19, #GC_ISS_STATUS]
    stp x10, x11, [x9, #PMC_FROM]
    ldr x10, [x22, #I_LABELS]
    ldr w11, [x22, #I_NLABELS]
    str x10, [x9, #PMC_LABELS]
    str x11, [x9, #PMC_NLABELS]
    ldr w10, [x22, #I_PRIORITY]
    str x10, [x9, #PMC_PRIO]
    ldr x0, [x19, #GC_POL]
    mov x1, x9
    add x2, x19, #GC_TRANS_P
    bl SYM(policy_gate_rules_for_status)
    str x0, [x19, #GC_TRANS_N]

30: // Emit output
    ldr w9, [x19, #GC_IS_JSON]
    cbz w9, 40f
    mov x0, x19
    bl gl_emit_json
    b .Lcgl_ok

40: ldr w9, [x19, #GC_IS_QUIET]
    cbnz w9, .Lcgl_ok
    bl SYM(rich_mode)
    tbnz x0, #63, .Lcgl_nm
    mov x1, x0
    mov x0, x19
    bl gl_emit_text

.Lcgl_ok:
    mov x0, #0
    b .Lcgl_ret

.Lcgl_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE

.Lcgl_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret
END(cmd_gate_list)

NOTE_STACK
