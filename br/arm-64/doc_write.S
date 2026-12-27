// doc_write.S (arm64): mutating and schema-migration `br doctor` subcommands (fta-fyk.6.5).
// Part 3a: `doctor migrate-schema` (plan, heal, apply, recover, undo).
// Translated to x86-64 by br/tools/a2x.py.
// Transaction invariant: check everything first -> take locks -> verify under locks -> backup -> change.
// Never writes, creates, renames, or locks anything before returning NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"

#define S_IFMT          0170000
#define S_IFDIR         0040000
#define S_IFREG         0100000
#define S_IFLNK         0120000
#define E_NOENT         2

// Shared DVEC / SBUF (24 bytes; matches cmd_doctor.S & doctordb.S; named WV_* to avoid db.h DV_*)
#define WV_PTR          0
#define WV_LEN          8
#define WV_CAP          16
#define WV_SIZE         24

// DOC_WS (64 bytes; matches doc_sub.S)
#define DWS_BD_P        0
#define DWS_BD_N        8
#define DWS_DB_P        16
#define DWS_DB_N        24
#define DWS_JL_P        32
#define DWS_JL_N        40
#define DWS_FOUND       48
#define DWS_IS_STD      56
#define DWS_SIZE        64

// META_INFO (64 bytes; matches cmd_doctor.S)
#define MI_PRESENT      0
#define MI_EMPTY        8
#define MI_WRONG_SHAPE  16
#define MI_BYTES        24
#define MI_DB_P         32
#define MI_DB_N         40
#define MI_JL_P         48
#define MI_JL_N         56
#define MI_SIZE         64

// DOCTOR_DB (320 bytes; matches doctordb.S)
#define DDB_HDR_UVER    256
#define DDB_EFF_UVER    260
#define DDB_FLAGS       268
#define DDB_SCHEMAS     272
#define DDB_NSCHEMAS    280
#define DDB_TABLES      288
#define DDB_NTABLES     296
#define DDB_F_CANON_V19 1
#define DDB_F_CLEAN     2

#define DS_TYPE_P       0
#define DS_TYPE_N       8
#define DS_NAME_P       16
#define DS_NAME_N       24
#define DS_TBL_P        32
#define DS_TBL_N        40
#define DS_SQL_P        48
#define DS_SQL_N        56
#define DS_SIZE         80

#define DTBL_NAME_P     0
#define DTBL_NAME_N     8
#define DTBL_ROWS       16
#define DTBL_NROWS      24
#define DTBL_SIZE       32

#define DROW_ROWID      0
#define DROW_VALS       8
#define DROW_NCOLS      16
#define DROW_SIZE       24

// HEAL_INFO (256 bytes; matches heal.S::heal_doctor_audit)
#define HI_CTX          0
#define HI_HDR_VER      8
#define HI_EFF_VER      16
#define HI_PROBE_RC     24
#define HI_AUDIT_RC     32
#define HI_DB_ISS_CNT   40
#define HI_JL_ISS_CNT   48
#define HI_ORPH_LBL     56
#define HI_ORPH_DEP     64
#define HI_ORPH_CMT     72
#define HI_V13_18_REF   80
#define HI_REF_TBL      88
#define HI_UNPROVABLE   104
#define HI_AUDIT_ERR    120
#define HI_MAL_IDX      136
#define HI_MAL_TBL      152
#define HI_DB_ONLY_P    168
#define HI_DB_ONLY_N    176
#define HI_ISS_P        184
#define HI_ISS_N        192
#define HI_JSONL_RAW    200
#define HI_HAS_JSONL    216
#define HI_LOOSE_NS     224
#define HI_SIZE         256

#define HDO_ID          0
#define HDO_REASON      16
#define HDO_REST        24
#define HDO_SIZE        32

#define HLI_ID          0
#define HLI_ISS         16
#define HLI_SIZE        32

#define DBR_ABSENT      0
#define DBR_UNFLUSHED   1
#define DBR_NEWER       2
#define DBR_UNREADABLE  3

// JSONV (matches api.h & jsonv.S)
#define JV_OBJECT       7
#define JV_STR          5
#define JV_KIND         0
#define JV_A            8
#define JV_B            16
#define JV_SIZE         24
#define JVE_MSG         0
#define JVE_LINE        16
#define JVE_COL         24
#define JVE_SIZE        32

// DW_PREP (256 bytes): prepared workspace & SETUP for migrate-schema commands
#define DWP_SU          0       // SETUP (128 bytes: 0..127)
#define DWP_DBNAME      128     // STR (16)
#define DWP_DB_EXISTS   144     // u64
#define DWP_SIZE        160

// RAW_COMP (48 bytes): one raw component witness in migrate-schema plan
#define RC_SUF          0       // STR (16)
#define RC_PRESENT      16      // u64
#define RC_LEN          24      // u64
#define RC_MODE         32      // u64
#define RC_SHA_P        40      // const uint8_t * (64 hex chars, or 0)
#define RC_SIZE         48

// TABLE_WIT (40 bytes): one table logical witness in migrate-schema plan
#define TW_NAME         0       // STR (16)
#define TW_COUNT        16      // u64
#define TW_SHA_P        24      // const uint8_t * (64 hex chars)
#define TW_SIZE         32

.macro DW_LOAD_MODE wdst, base
#ifdef OS_MAC
    ldrh \wdst, [\base, #STAT_MODE_OFF]
#else
    ldr \wdst, [\base, #STAT_MODE_OFF]
#endif
.endm

// ============================================================================
// SECTION 1: Local Utilities
// ============================================================================
TEXT

dw_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

dw_memcpy:
    cbz x2, 4f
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

dw_memzero:
    cbz x1, 4f
    subs x1, x1, #16
    b.lo 2f
1:  stp xzr, xzr, [x0], #16
    subs x1, x1, #16
    b.hs 1b
2:  adds x1, x1, #16
    b.eq 4f
3:  strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 3b
4:  ret

// dw_str_eq(x0=ap, x1=an, x2=bp, x3=bn) -> 1/0
dw_str_eq:
    cmp x1, x3
    b.ne 9f
    mov x3, x2
    mov x2, x1
    mov x1, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// dw_str_eq_c(x0=p, x1=n, x2=cstr) -> 1/0
dw_str_eq_c:
    mov x3, #0
1:  ldrb w4, [x2, x3]
    cbz w4, 2f
    cmp x3, x1
    b.hs 9f
    ldrb w5, [x0, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
2:  cmp x3, x1
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// dw_starts_with_c(x0=p, x1=n, x2=cstr) -> 1/0
dw_starts_with_c:
    mov x3, #0
1:  ldrb w4, [x2, x3]
    cbz w4, 8f
    cmp x3, x1
    b.hs 9f
    ldrb w5, [x0, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_contains_c(x0=hp, x1=hn, x2=ndl_cstr) -> 1/0
dw_contains_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x2
    bl dw_c_len
    mov x22, x0
    cbz x22, 8f
    cmp x20, x22
    b.lo 9f
    sub x20, x20, x22
    add x20, x20, #1
1:  cbz x20, 9f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 8f
    add x19, x19, #1
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_vec_push(x0=DVEC*, x1=elem_sz) -> zeroed slot ptr
dw_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #WV_LEN]
    ldr x22, [x19, #WV_CAP]
    cmp x21, x22
    b.lo 2f
    mov x9, #8
    lsl x10, x22, #1
    cmp x22, #0
    csel x23, x9, x10, eq
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x19, #WV_PTR]
    cbz x21, 1f
    mul x2, x21, x20
    bl dw_memcpy
1:  str x22, [x19, #WV_PTR]
    str x23, [x19, #WV_CAP]
2:  ldr x9, [x19, #WV_PTR]
    madd x0, x21, x20, x9
    add x21, x21, #1
    str x21, [x19, #WV_LEN]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_sb_to_str(x0=DVEC* sb, x1=STR* out) -> copies NUL-terminated STR into *out
dw_sb_to_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #WV_LEN]
    add x0, x21, #1
    bl SYM(arena_alloc)
    stp x0, x21, [x20]
    cbz x21, 1f
    ldr x1, [x19, #WV_PTR]
    mov x2, x21
    bl dw_memcpy
1:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_sb_u64_le(x0=DVEC* sb, x1=uint64_t val): appends 8 little-endian bytes
dw_sb_u64_le:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x1, [sp, #16]
    add x1, sp, #16
    mov x2, #8
    bl SYM(doc_sb_put)
    ldp x29, x30, [sp], #32
    ret

// dw_sb_sized(x0=DVEC* sb, x1=p, x2=n): appends 8-byte LE len + raw bytes
dw_sb_sized:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x1, x21
    bl dw_sb_u64_le
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_sha256_hex(x0=p, x1=n) -> x0 = arena ptr to 64 hex bytes (+NUL)
dw_sha256_hex:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..63]: 32-byte digest
    add x2, sp, #32
    bl SYM(sha256)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x19, x0
    add x0, sp, #32
    mov x1, x19
    bl SYM(hex32)
    mov x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_join_c(x0=STR* dir, x1=cstr leaf, x2=STR* out) -> NUL-terminated path
dw_join_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x20
    bl dw_c_len
    mov x3, x0
    ldp x0, x1, [x19]
    mov x2, x20
    mov x4, x21
    bl SYM(path_join)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_join_path(x0=dp, x1=dn, x2=lp, x3=ln, x4=STR* out): if leaf starts with '/', dup leaf, else path_join
dw_join_path:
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
    cbz x22, 1f
    ldrb w9, [x21]
    cmp w9, #'/'
    b.ne 1f
    add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x23]
    mov x1, x21
    mov x2, x22
    bl dw_memcpy
    b 2f
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl SYM(path_join)
2:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_env_nonempty(x0="NAME=") -> 1 if set & non-empty after trim, else 0
dw_env_nonempty:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(env_find)
    cbz x0, 9f
1:  ldrb w9, [x0], #1
    cbz w9, 9f
    cmp w9, #' '
    b.eq 1b
    cmp w9, #9
    b.eq 1b
    cmp w9, #10
    b.eq 1b
    cmp w9, #13
    b.eq 1b
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #16
    ret

// dw_stat_is_reg(x0=cstr path) -> 1 if regular file (follows symlinks like Path::is_file), 0 else
dw_stat_is_reg:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #16
    bl SYM(sys_stat)
    cbnz x0, 9f
    add x9, sp, #16
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dw_stat_exists(x0=cstr path) -> 1 if lstat succeeds, 0 else
dw_stat_exists:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #16
    bl SYM(sys_statat)
    cmp x0, #0
    cset x0, eq
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dw_touch_locks(x0=SETUP *su, x1=uint64_t hold_kind) -> 0 ok, -1 err
// Called ONLY after we are 100% certain of answering (never before NOT_MINE).
dw_touch_locks:
    sub sp, sp, #(32 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE)
    ret

// dw_prepare_migrate_plan(x0=cli_db_or_0, x1=DW_PREP *out) -> 0 ok, >0 emitted error status, NOT_MINE
// Read-only preparation matching examining.rt::prepare_for_migrate_plan. Acquires NO locks.
dw_prepare_migrate_plan:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..111]:  DOC_WS (64B)
    // [sp, #112..175]: META_INFO (64B)
    // [sp, #176..191]: STR tmp
    // [sp, #192]:      u64 dummy_no_db
    mov x19, x0                     // cli_db_or_0
    mov x20, x1                     // DW_PREP*

    mov x0, x20
    mov x1, #DWP_SIZE
    bl dw_memzero

    cbnz x19, 1f
    ADDR x0, dw_env_bd_db
    bl dw_env_nonempty
    cbnz x0, 97f
    ADDR x0, dw_env_bd_database
    bl dw_env_nonempty
    cbnz x0, 97f
    ADDR x0, dw_env_beads_db
    bl dw_env_nonempty
    cbnz x0, 97f

1:  mov x0, x19
    mov x1, #1                      // report_err = 1
    add x2, sp, #48                 // DOC_WS*
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f                        // emitted db error status
    ldr x9, [sp, #(48 + DWS_FOUND)]
    cbnz x9, 2f
    // No workspace found -> error_not_initialized
    bl SYM(error_not_initialized)
    b 99f

2:  // Copy SU_DIR
    ldp x9, x10, [sp, #(48 + DWS_BD_P)]
    stp x9, x10, [x20, #(DWP_SU + SU_DIR)]

    // Refuse if .beads/redirect exists
    add x0, x20, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_redirect
    add x2, sp, #176
    bl dw_join_c
    ldr x0, [sp, #176]
    bl dw_stat_exists
    cbnz x0, 97f

    // config_says_no_db
    add x0, x20, #(DWP_SU + SU_DIR)
    mov x1, #0
    cmp x19, #0
    cset x2, ne
    add x3, sp, #192
    bl SYM(doc_config_says_no_db)
    cbnz x0, 97f

    // read_metadata_json
    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, sp, #112
    bl SYM(doc_read_metadata_json)
    cbnz x0, 97f

    // Resolve db_name and db_path
    ldr x9, [sp, #(48 + DWS_DB_P)]
    cbz x9, 4f
    ldr x10, [sp, #(48 + DWS_IS_STD)]
    cbz x10, 97f
    ldp x9, x10, [sp, #(48 + DWS_DB_P)]
    stp x9, x10, [x20, #(DWP_SU + SU_DB)]
    // db_name = basename(db_path)
    mov x11, x10
3:  cbz x11, 35f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    cmp w13, #'/'
    b.eq 35f
    mov x11, x12
    b 3b
35: add x12, x9, x11
    sub x13, x10, x11
    stp x12, x13, [x20, #DWP_DBNAME]
    b 6f

4:  ldp x9, x10, [sp, #(112 + MI_DB_P)]
    cbnz x9, 5f
    ADDR x9, dw_s_beads_db
    mov x10, #8
5:  stp x9, x10, [x20, #DWP_DBNAME]
    ldp x0, x1, [x20, #(DWP_SU + SU_DIR)]
    mov x2, x9
    mov x3, x10
    add x4, x20, #(DWP_SU + SU_DB)
    bl dw_join_path

6:  // jsonl_path = beads_dir/issues.jsonl
    add x0, x20, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_issues_jsonl
    add x2, x20, #(DWP_SU + SU_JSONL)
    bl dw_join_c

    // Populate SU_HAS_DB, DWP_DB_EXISTS, SU_HAS_JSONL
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    str x0, [x20, #DWP_DB_EXISTS]
    str w0, [x20, #(DWP_SU + SU_HAS_DB)]
    ldr x0, [x20, #(DWP_SU + SU_JSONL)]
    bl dw_stat_is_reg
    str w0, [x20, #(DWP_SU + SU_HAS_JSONL)]

    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// dw_report_migration_refusal(x0=msg_p, x1=msg_n) -> exit status
// Strips "Configuration error: " -> error_config, "Internal error: " -> error_internal, else error_config.
dw_report_migration_refusal:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, dw_s_cfg_pre
    bl dw_starts_with_c
    cbz x0, 1f
    add x0, x19, #21
    sub x1, x20, #21
    bl SYM(error_config)
    b 9f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, dw_s_int_pre
    bl dw_starts_with_c
    cbz x0, 2f
    add x0, x19, #16
    sub x1, x20, #16
    bl SYM(error_internal)
    b 9f
2:  mov x0, x19
    mov x1, x20
    bl SYM(error_config)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_unsupported_mig_ver_err(x0=uint64_t v) -> exit status
dw_unsupported_mig_ver_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..55]: DVEC sb (24B), [sp, #56..71]: STR msg
    mov x19, x0
    add x0, sp, #32
    mov x1, #320
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, dw_s_unsup_ver1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    mov x1, x19
    bl SYM(doc_sb_u64)
    add x0, sp, #32
    ADDR x1, dw_s_unsup_ver2
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    add x1, sp, #56
    bl dw_sb_to_str
    ldp x0, x1, [sp, #56]
    bl SYM(error_internal)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_find_ddb_table(x0=DOCTOR_DB*, x1=name_p, x2=name_n) -> DDB_TABLE* or 0
dw_find_ddb_table:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldr x19, [x0, #DDB_TABLES]
    ldr x20, [x0, #DDB_NTABLES]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    add x9, x19, x23, lsl #5        // DTBL_SIZE = 32
    ldp x0, x1, [x9, #DTBL_NAME_P]
    mov x2, x21
    mov x3, x22
    bl dw_str_eq
    cbnz x0, 8f
    add x23, x23, #1
    b 1b
8:  add x0, x19, x23, lsl #5
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_build_v13_18_missing_msg(x0=ver, x1=tbl_p, x2=tbl_n, x3=STR* out)
dw_build_v13_18_missing_msg:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]: DVEC sb (24B)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x0, sp, #48
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_v13_req1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x19
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_v13_req2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, dw_s_v13_req3
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x22
    bl dw_sb_to_str
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_check_v13_18_refusal(x0=DOCTOR_DB*, x1=STR* reason_out) -> 1 if refused, 0 if eligible
dw_check_v13_18_refusal:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // ddb
    mov x20, x1                     // reason_out

    // 1. Check required tables: issues, dirty_issues, export_hashes
    ADDR x21, dw_req_tbls
1:  ldr x22, [x21], #8
    cbz x22, 2f
    mov x0, x22
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x22
    bl dw_find_ddb_table
    cbnz x0, 1b
    // Missing table x22!
    mov x0, x22
    bl dw_c_len
    mov x2, x0
    ldr w0, [x19, #DDB_EFF_UVER]
    mov x1, x22
    mov x3, x20
    bl dw_build_v13_18_missing_msg
    mov x0, #1
    b 10f

2:  // 2. Walk DDB_SCHEMAS for dependencies 2-col PK and 6 non-autoindex indexes
    ldr x21, [x19, #DDB_SCHEMAS]
    ldr x22, [x19, #DDB_NSCHEMAS]
    mov x23, #0                     // i
    mov x24, #0                     // dep_sql_ok
    mov x25, #0                     // dep_idx_cnt
3:  cmp x23, x22
    b.hs 4f
    mov x9, #DS_SIZE
    madd x26, x23, x9, x21
    ldp x0, x1, [x26, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbz x0, 35f
    ldp x0, x1, [x26, #DS_NAME_P]
    ADDR x2, dw_s_dependencies
    bl dw_str_eq_c
    cbz x0, 39f
    ldp x0, x1, [x26, #DS_SQL_P]
    cbz x0, 39f
    ADDR x2, dw_s_pk2
    bl dw_contains_c
    cbz x0, 39f
    ldp x0, x1, [x26, #DS_SQL_P]
    ADDR x2, dw_s_pk3
    bl dw_contains_c
    cbnz x0, 39f
    mov x24, #1
    b 39f
35: ldp x0, x1, [x26, #DS_TYPE_P]
    ADDR x2, dw_s_index
    bl dw_str_eq_c
    cbz x0, 39f
    ldp x0, x1, [x26, #DS_TBL_P]
    ADDR x2, dw_s_dependencies
    bl dw_str_eq_c
    cbz x0, 39f
    ldp x0, x1, [x26, #DS_NAME_P]
    ADDR x2, dw_s_auto_pfx
    bl dw_starts_with_c
    cbnz x0, 39f
    add x25, x25, #1
39: add x23, x23, #1
    b 3b

4:  cbz x24, 5f
    cmp x25, #6
    b.ne 5f
    mov x0, #0
    b 10f
5:  ADDR x0, dw_s_v13_bad_deps
    bl dw_c_len
    ADDR x9, dw_s_v13_bad_deps
    stp x9, x0, [x20]
    mov x0, #1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 2: `doctor migrate-schema plan` (S43.5)
// ============================================================================

// dw_ddl_emit_tok(x0=DVEC* out, x1=tok_p, x2=tok_n)
dw_ddl_emit_tok:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #WV_LEN]
    cbz x9, 1f
    mov w1, #' '
    bl SYM(doc_sb_byte)
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_ddl_normal_step(x0=DVEC* out, x1=DVEC* word, w2=byte) -> next_st (0,1,2,6)
dw_ddl_normal_step:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // out
    mov x20, x1                     // word
    and w21, w2, #0xFF              // b

    cmp w21, #'-'
    b.eq 1f
    cmp w21, #'/'
    b.eq 2f
    cmp w21, #'\''
    b.eq 3f
    // is_ddl_space_or_delim?
    cmp w21, #32
    b.eq 4f
    cmp w21, #9
    b.eq 4f
    cmp w21, #10
    b.eq 4f
    cmp w21, #13
    b.eq 4f
    cmp w21, #11
    b.eq 4f
    cmp w21, #12
    b.eq 4f
    cmp w21, #34
    b.eq 4f
    cmp w21, #96
    b.eq 4f
    cmp w21, #91
    b.eq 4f
    cmp w21, #93
    b.eq 4f
    cmp w21, #40
    b.eq 4f
    cmp w21, #41
    b.eq 4f
    cmp w21, #59
    b.eq 4f
    // is_ddl_word_byte? 0..9, A..Z, a..z, '_', '$', '.'
    sub w9, w21, #'0'
    cmp w9, #10
    b.lo 5f
    sub w9, w21, #'A'
    cmp w9, #26
    b.lo 51f
    sub w9, w21, #'a'
    cmp w9, #26
    b.lo 5f
    cmp w21, #'_'
    b.eq 5f
    cmp w21, #'$'
    b.eq 5f
    cmp w21, #'.'
    b.eq 5f
    // Punctuation token: emit(word), emit(one byte), clear word, st=0
    mov x0, x19
    ldp x1, x2, [x20, #WV_PTR]
    bl dw_ddl_emit_tok
    str xzr, [x20, #WV_LEN]
    strb w21, [sp, #48]
    mov x0, x19
    add x1, sp, #48
    mov x2, #1
    bl dw_ddl_emit_tok
    mov x0, #0
    b 9f

51: add w21, w21, #32               // lowercase A..Z
5:  mov x0, x20
    mov w1, w21
    bl SYM(doc_sb_byte)
    mov x0, #0
    b 9f

4:  mov x0, x19
    ldp x1, x2, [x20, #WV_PTR]
    bl dw_ddl_emit_tok
    str xzr, [x20, #WV_LEN]
    mov x0, #0
    b 9f

1:  mov x0, x19
    ldp x1, x2, [x20, #WV_PTR]
    bl dw_ddl_emit_tok
    str xzr, [x20, #WV_LEN]
    mov x0, #1
    b 9f

2:  mov x0, x19
    ldp x1, x2, [x20, #WV_PTR]
    bl dw_ddl_emit_tok
    str xzr, [x20, #WV_LEN]
    mov x0, #2
    b 9f

3:  mov x0, x19
    ldp x1, x2, [x20, #WV_PTR]
    bl dw_ddl_emit_tok
    str xzr, [x20, #WV_LEN]
    mov x0, x20
    mov w1, #'\''
    bl SYM(doc_sb_byte)
    mov x0, #6

9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_ddl_token_fingerprint(x0=sql_p, x1=sql_n, x2=STR* out)
// Exact 8-state FSM from beads_rattle/src/doctordb.rt::ddl_token_fingerprint.
dw_ddl_token_fingerprint:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:  DVEC out (24B)
    // [sp, #88..111]: DVEC word (24B)
    // [sp, #112]:     u8 one_ch
    mov x19, x0                     // sql_p
    mov x20, x1                     // sql_n
    mov x21, x2                     // out STR*
    add x0, sp, #64
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #88
    mov x1, #64
    bl SYM(doc_sb_init)

    mov x22, #0                     // i
    mov x23, #0                     // st
1:  cmp x22, x20
    b.hs 8f
    ldrb w24, [x19, x22]
    add x22, x22, #1

    cbnz x23, 10f
    // st == 0
    add x0, sp, #64
    add x1, sp, #88
    mov w2, w24
    bl dw_ddl_normal_step
    mov x23, x0
    b 1b

10: cmp x23, #1
    b.ne 20f
    cmp w24, #'-'
    b.ne 11f
    mov x23, #3
    str xzr, [sp, #(88 + WV_LEN)]
    b 1b
11: mov w9, #'-'
    strb w9, [sp, #112]
    add x0, sp, #64
    add x1, sp, #112
    mov x2, #1
    bl dw_ddl_emit_tok
    str xzr, [sp, #(88 + WV_LEN)]
    add x0, sp, #64
    add x1, sp, #88
    mov w2, w24
    bl dw_ddl_normal_step
    mov x23, x0
    b 1b

20: cmp x23, #2
    b.ne 30f
    cmp w24, #'*'
    b.ne 21f
    mov x23, #4
    str xzr, [sp, #(88 + WV_LEN)]
    b 1b
21: mov w9, #'/'
    strb w9, [sp, #112]
    add x0, sp, #64
    add x1, sp, #112
    mov x2, #1
    bl dw_ddl_emit_tok
    str xzr, [sp, #(88 + WV_LEN)]
    add x0, sp, #64
    add x1, sp, #88
    mov w2, w24
    bl dw_ddl_normal_step
    mov x23, x0
    b 1b

30: cmp x23, #3
    b.ne 40f
    cmp w24, #10
    mov x9, #0
    mov x10, #3
    csel x23, x9, x10, eq
    str xzr, [sp, #(88 + WV_LEN)]
    b 1b

40: cmp x23, #4
    b.ne 50f
    cmp w24, #'*'
    mov x9, #5
    mov x10, #4
    csel x23, x9, x10, eq
    str xzr, [sp, #(88 + WV_LEN)]
    b 1b

50: cmp x23, #5
    b.ne 60f
    cmp w24, #'/'
    b.ne 51f
    mov x23, #0
    b 52f
51: cmp w24, #'*'
    mov x9, #5
    mov x10, #4
    csel x23, x9, x10, eq
52: str xzr, [sp, #(88 + WV_LEN)]
    b 1b

60: cmp x23, #6
    b.ne 70f
    cmp w24, #'\''
    mov x9, #7
    mov x10, #6
    csel x23, x9, x10, eq
    add x0, sp, #88
    mov w1, w24
    bl SYM(doc_sb_byte)
    b 1b

70: // st == 7
    cmp w24, #'\''
    b.ne 71f
    mov x23, #6
    add x0, sp, #88
    mov w1, #'\''
    bl SYM(doc_sb_byte)
    b 1b
71: add x0, sp, #64
    ldp x1, x2, [sp, #(88 + WV_PTR)]
    bl dw_ddl_emit_tok
    str xzr, [sp, #(88 + WV_LEN)]
    add x0, sp, #64
    add x1, sp, #88
    mov w2, w24
    bl dw_ddl_normal_step
    mov x23, x0
    b 1b

8:  // ddl_finish(st, word, out)
    cbnz x23, 81f
    add x0, sp, #64
    ldp x1, x2, [sp, #(88 + WV_PTR)]
    bl dw_ddl_emit_tok
    b 89f
81: cmp x23, #1
    b.ne 82f
    mov w9, #'-'
    strb w9, [sp, #112]
    add x0, sp, #64
    add x1, sp, #112
    mov x2, #1
    bl dw_ddl_emit_tok
    b 89f
82: cmp x23, #2
    b.ne 83f
    mov w9, #'/'
    strb w9, [sp, #112]
    add x0, sp, #64
    add x1, sp, #112
    mov x2, #1
    bl dw_ddl_emit_tok
    b 89f
83: cmp x23, #6
    b.ne 84f
    add x0, sp, #88
    mov w1, #'\''
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    ldp x1, x2, [sp, #(88 + WV_PTR)]
    bl dw_ddl_emit_tok
    b 89f
84: cmp x23, #7
    b.ne 89f
    add x0, sp, #64
    ldp x1, x2, [sp, #(88 + WV_PTR)]
    bl dw_ddl_emit_tok

89: add x0, sp, #64
    mov x1, x21
    bl dw_sb_to_str
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// dw_encode_raw_val(x0=DVEC* sb, x1=const DB_VAL *v)
dw_encode_raw_val:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #DV_TYPE]
    cbnz x9, 1f
    mov w1, #0
    bl SYM(doc_sb_byte)
    b 9f
1:  cmp x9, #DB_VAL_INT
    b.ne 2f
    mov w1, #1
    bl SYM(doc_sb_byte)
    mov x0, x19
    ldr x1, [x20, #DV_INT]
    bl dw_sb_u64_le
    b 9f
2:  cmp x9, #DB_VAL_FLOAT
    b.ne 3f
    mov w1, #2
    bl SYM(doc_sb_byte)
    mov x0, x19
    ldr x1, [x20, #DV_INT]
    bl dw_sb_u64_le
    b 9f
3:  cmp x9, #DB_VAL_TEXT
    b.ne 4f
    mov w1, #3
    bl SYM(doc_sb_byte)
    mov x0, x19
    ldp x1, x2, [x20, #DV_PTR]
    bl dw_sb_sized
    b 9f
4:  mov w1, #4
    bl SYM(doc_sb_byte)
    mov x0, x19
    ldp x1, x2, [x20, #DV_PTR]
    bl dw_sb_sized
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_schema_row_cmp(x0=DDB_SCHEMA* a, x1=DDB_SCHEMA* b) -> <0, 0, >0 by (type, name, tbl, sql)
dw_schema_row_cmp:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #DS_TYPE_P
    add x1, x20, #DS_TYPE_P
    bl SYM(k_compare)
    cbnz x0, 9f
    add x0, x19, #DS_NAME_P
    add x1, x20, #DS_NAME_P
    bl SYM(k_compare)
    cbnz x0, 9f
    add x0, x19, #DS_TBL_P
    add x1, x20, #DS_TBL_P
    bl SYM(k_compare)
    cbnz x0, 9f
    add x0, x19, #DS_SQL_P
    add x1, x20, #DS_SQL_P
    bl SYM(k_compare)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_canon_table_info(x0=name_p, x1=name_n, x2=u64 *cols_out, x3=u64 *intpk_out) -> 1 if found, 0 else
dw_canon_table_info:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x23, dw_canon_tbls
1:  ldr x2, [x23, #0]
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl dw_str_eq_c
    cbnz x0, 2f
    add x23, x23, #24
    b 1b
2:  ldp x9, x10, [x23, #8]
    str x9, [x21]
    str x10, [x22]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_raw_comp_witness_ok(x0=STR* db_path, x1=cstr suffix, x2=RAW_COMP* out) -> 0 ok, -1 err
dw_raw_comp_witness_ok:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]:   STR path
    // [sp, #64..79]:   STR mapped
    // [sp, #80..223]:  stat buf (144B)
    mov x21, x0                     // db_path STR*
    mov x19, x1                     // suffix cstr
    mov x20, x2                     // RAW_COMP*

    mov x0, x20
    mov x1, #RC_SIZE
    bl dw_memzero
    mov x0, x19
    bl dw_c_len
    stp x19, x0, [x20, #RC_SUF]

    mov x0, x21
    mov x1, x19
    add x2, sp, #48
    bl SYM(doc_sidecar_path)

    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #80
    bl SYM(sys_statat)
    cbz x0, 1f
    // Missing -> present = 0, return 0
    mov x0, #0
    b 10f

1:  add x9, sp, #80
    DW_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 9f                         // symlink or non-regular -> err!
    uxtw x10, w10
    str x10, [x20, #RC_MODE]
    mov x9, #1
    str x9, [x20, #RC_PRESENT]

    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    str x1, [x20, #RC_LEN]
    bl dw_sha256_hex
    str x0, [x20, #RC_SHA_P]
    mov x0, #0
    b 10f

9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// FN(doc_run_migrate_plan)(x0=is_json, x1=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_plan)
    sub sp, sp, #832
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..255]:  DW_PREP (160B)
    // [sp, #256]:      DOCTOR_DB* ddb
    // [sp, #264..279]: STR reason / fp_tmp
    // [sp, #280..303]: DVEC schema_buf (24B)
    // [sp, #304..327]: DVEC contents_buf (24B)
    // [sp, #328..351]: DVEC tmp_sb (24B)
    // [sp, #352..375]: DVEC tbl_buf (24B)
    // [sp, #376..399]: DVEC row_encs (24B of STR)
    // [sp, #400..423]: DVEC tw_vec (24B of TW_SIZE)
    // [sp, #424..447]: DB_VAL tmp_val (24B)
    // [sp, #448..455]: u64 col_count
    // [sp, #456..463]: u64 int_pk_col0
    // [sp, #464..471]: const uint8_t *schema_sha_p
    // [sp, #472..479]: const uint8_t *contents_sha_p
    // [sp, #480..671]: RAW_COMP comps[4] (192B)
    // [sp, #672..695]: DVEC out_sb (24B)
    // [sp, #696..711]: STR sorted_tnames (p, n)
    mov x19, x0                     // is_json
    mov x20, x1                     // cli_db_or_0

    mov x0, x20
    add x1, sp, #96
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f                    // emitted error status

    // Check db_exists
    ldr x9, [sp, #(96 + DWP_DB_EXISTS)]
    cbnz x9, 1f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(error_database_not_found)
    b 99f

1:  // Open and walk DB
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #256
    bl SYM(ddb_open_walk)
    cbnz x0, 97f
    ldr x21, [sp, #256]             // DOCTOR_DB *ddb
    cbz x21, 97f

    ldr w22, [x21, #DDB_EFF_UVER]
    cmp w22, #13
    b.lo 2f
    cmp w22, #19
    b.hi 2f
    cmp w22, #19
    b.eq 4f

    // 13 <= v < 19: check refusal
    mov x0, x21
    add x1, sp, #264
    bl dw_check_v13_18_refusal
    cbz x0, 97f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #264]
    bl dw_report_migration_refusal
    b 99f

2:  // v < 13 || v > 19
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    mov x0, x22
    bl dw_unsupported_mig_ver_err
    b 99f

4:  // v == 19: must be canonical v19 & integrity clean
    ldr w9, [x21, #DDB_FLAGS]
    and w9, w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    cmp w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    b.ne 97f

    // Compute raw_witness for "", "-wal", "-shm", "-journal"
    ADDR x23, dw_raw_sfxs
    mov x24, #0
5:  cmp x24, #4
    b.hs 6f
    add x0, sp, #(96 + DWP_SU + SU_DB)
    ldr x1, [x23, x24, lsl #3]
    mov x9, #RC_SIZE
    add x10, sp, #480
    madd x2, x24, x9, x10
    bl dw_raw_comp_witness_ok
    cbnz x0, 97f
    add x24, x24, #1
    b 5b

6:  // If !is_json: skip logical_witness hash work? NO — compute logical_witness to prove canonical_table_info succeeds!
    // 1) schema_sha256: sort pointers to DDB_SCHEMA rows by (type, name, tbl, sql)
    ldr x23, [x21, #DDB_NSCHEMAS]
    lsl x0, x23, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x24, x0                     // DDB_SCHEMA* ptrs[n]
    ldr x25, [x21, #DDB_SCHEMAS]
    mov x26, #0
61: cmp x26, x23
    b.hs 62f
    mov x9, #DS_SIZE
    madd x10, x26, x9, x25
    str x10, [x24, x26, lsl #3]
    add x26, x26, #1
    b 61b
62: // Insertion sort ptrs[0..x23)
    mov x26, #1
63: cmp x26, x23
    b.hs 66f
    ldr x27, [x24, x26, lsl #3]     // key
    sub x28, x26, #1
64: tbnz x28, #63, 65f
    ldr x0, [x24, x28, lsl #3]
    mov x1, x27
    bl dw_schema_row_cmp
    cmp x0, #0
    b.le 65f
    ldr x9, [x24, x28, lsl #3]
    add x10, x28, #1
    str x9, [x24, x10, lsl #3]
    sub x28, x28, #1
    b 64b
65: add x10, x28, #1
    str x27, [x24, x10, lsl #3]
    add x26, x26, #1
    b 63b

66: // Encode sorted schema rows into schema_buf
    add x0, sp, #280
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #328
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x26, #0
67: cmp x26, x23
    b.hs 69f
    ldr x25, [x24, x26, lsl #3]     // DDB_SCHEMA*
    // Encode type, name, tbl_name as push_sized(encode_raw_val(Text(field)))
    mov x27, #0
68: cmp x27, #3
    b.hs 685f
    str xzr, [sp, #(328 + WV_LEN)]
    add x10, x25, x27, lsl #4       // DS_TYPE_P(0), DS_NAME_P(16), DS_TBL_P(32)
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(424 + DV_TYPE)]
    ldp x9, x11, [x10]
    stp x9, x11, [sp, #(424 + DV_PTR)]
    add x0, sp, #328
    add x1, sp, #424
    bl dw_encode_raw_val
    add x0, sp, #280
    ldp x1, x2, [sp, #(328 + WV_PTR)]
    bl dw_sb_sized
    add x27, x27, #1
    b 68b
685: ldp x0, x1, [x25, #DS_SQL_P]
    add x2, sp, #264
    bl dw_ddl_token_fingerprint
    add x0, sp, #280
    ldp x1, x2, [sp, #264]
    bl dw_sb_sized
    add x26, x26, #1
    b 67b

69: ldp x0, x1, [sp, #(280 + WV_PTR)]
    bl dw_sha256_hex
    str x0, [sp, #464]              // schema_sha256

    // 2) Collect all type == "table" names, sort them, compute rows_sha256 & contents_sha256
    add x0, sp, #304
    mov x1, #4096
    bl SYM(doc_sb_init)
    stp xzr, xzr, [sp, #400]
    str xzr, [sp, #416]             // tw_vec

    // Collect table names into arena STR array (max DDB_NSCHEMAS)
    ldr x23, [x21, #DDB_NSCHEMAS]
    lsl x0, x23, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x24, x0                     // STR tnames[]
    mov x25, #0                     // nt
    ldr x26, [x21, #DDB_SCHEMAS]
    mov x27, #0
70: cmp x27, x23
    b.hs 71f
    mov x9, #DS_SIZE
    madd x28, x27, x9, x26
    ldp x0, x1, [x28, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbz x0, 705f
    ldp x9, x10, [x28, #DS_NAME_P]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
705: add x27, x27, #1
    b 70b
71: mov x0, x24
    mov x1, x25
    bl SYM(doc_sort_strs)
    add x11, sp, #696
    stp x24, x25, [x11]

    // Loop over each sorted table name
    mov x23, #0                     // ti
72: add x11, sp, #696
    ldp x24, x25, [x11]
    cmp x23, x25
    b.hs 80f
    add x26, x24, x23, lsl #4       // STR* tname
    ldp x0, x1, [x26]
    add x2, sp, #448
    add x3, sp, #456
    bl dw_canon_table_info
    cbz x0, 97f
    mov x0, x21
    ldp x1, x2, [x26]
    bl dw_find_ddb_table
    cbz x0, 97f
    mov x27, x0                     // DDB_TABLE*

    // Encode each row of table x27 into row_encs DVEC (of STR)
    stp xzr, xzr, [sp, #376]
    str xzr, [sp, #392]
    mov x28, #0                     // ri
73: ldr x9, [x27, #DTBL_NROWS]
    cmp x28, x9
    b.hs 76f
    str xzr, [sp, #(328 + WV_LEN)]
    ldr x9, [x27, #DTBL_ROWS]
    mov x10, #DROW_SIZE
    madd x22, x28, x10, x9          // DDB_ROW* (x22 free here!)
    mov x25, #0                     // ci (reloaded at loop head)
74: ldr x9, [sp, #448]              // col_count
    cmp x25, x9
    b.hs 75f
    // Check ci == 0 && int_pk_col0 && (ci >= ncols || vals[0].type == NULL)
    cbnz x25, 742f
    ldr x9, [sp, #456]              // int_pk_col0
    cbz x9, 742f
    ldr x9, [x22, #DROW_NCOLS]
    cbz x9, 741f
    ldr x10, [x22, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cbnz x11, 742f
741: mov x9, #DB_VAL_INT
    str x9, [sp, #(424 + DV_TYPE)]
    ldr x9, [x22, #DROW_ROWID]
    str x9, [sp, #(424 + DV_INT)]
    add x0, sp, #328
    add x1, sp, #424
    bl dw_encode_raw_val
    b 749f

742: ldr x9, [x22, #DROW_NCOLS]
    cmp x25, x9
    b.lo 745f
    // Missing column: if tname == "issues" && ci == 38 -> Text("") else Null
    cmp x25, #38
    b.ne 743f
    ldp x0, x1, [x26]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbz x0, 743f
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(424 + DV_TYPE)]
    stp xzr, xzr, [sp, #(424 + DV_PTR)]
    add x0, sp, #328
    add x1, sp, #424
    bl dw_encode_raw_val
    b 749f
743: str xzr, [sp, #(424 + DV_TYPE)]
    add x0, sp, #328
    add x1, sp, #424
    bl dw_encode_raw_val
    b 749f

745: ldr x10, [x22, #DROW_VALS]
    mov x11, #DV_SIZE
    madd x1, x25, x11, x10
    add x0, sp, #328
    bl dw_encode_raw_val

749: add x25, x25, #1
    b 74b

75: // Copy encoded row bytes into row_encs
    add x0, sp, #376
    mov x1, #16
    bl dw_vec_push
    mov x1, x0
    add x0, sp, #328
    bl dw_sb_to_str
    add x28, x28, #1
    b 73b

76: // Sort encoded rows lexicographically
    ldp x0, x1, [sp, #(376 + WV_PTR)]
    bl SYM(doc_sort_strs)

    // Build table_buf & append to contents_buf
    add x0, sp, #352
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #352
    ldp x1, x2, [x26]
    bl dw_sb_sized
    ldp x24, x25, [sp, #(376 + WV_PTR)]
    mov x28, #0
77: cmp x28, x25
    b.hs 78f
    add x22, x24, x28, lsl #4       // STR* enc
    add x0, sp, #352
    ldp x1, x2, [x22]
    bl dw_sb_sized
    add x0, sp, #304
    ldp x1, x2, [x26]
    bl dw_sb_sized
    add x0, sp, #304
    ldp x1, x2, [x22]
    bl dw_sb_sized
    add x28, x28, #1
    b 77b

78: ldp x0, x1, [sp, #(352 + WV_PTR)]
    bl dw_sha256_hex
    mov x28, x0
    add x0, sp, #400
    mov x1, #TW_SIZE
    bl dw_vec_push
    ldp x9, x10, [x26]
    stp x9, x10, [x0, #TW_NAME]
    str x25, [x0, #TW_COUNT]
    str x28, [x0, #TW_SHA_P]

    add x23, x23, #1
    b 72b

80: ldp x0, x1, [sp, #(304 + WV_PTR)]
    bl dw_sha256_hex
    str x0, [sp, #472]              // contents_sha256

    // ALL CHECKS SUCCEEDED -> touch HOLD_TWO and emit plan_report!
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    cbnz x19, 85f
    // Text mode: note + '\n'
    ADDR x0, dw_s_plan_note_nl
    mov x1, #dw_s_plan_note_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

85: // JSON mode: pretty-printed br.doctor.schema_migration.plan.v1
    add x0, sp, #672
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #672
    ADDR x1, dw_s_plan_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldp x1, x2, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_j2
    bl SYM(doc_sb_put_c)

    // 4 raw components
    mov x23, #0
86: cmp x23, #4
    b.hs 87f
    cbz x23, 861f
    add x0, sp, #672
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
861: mov x9, #RC_SIZE
    add x10, sp, #480
    madd x24, x23, x9, x10          // RAW_COMP*
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc1
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldp x1, x2, [x24, #RC_SUF]
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc2
    bl SYM(doc_sb_put_c)
    ldr x9, [x24, #RC_PRESENT]
    cbnz x9, 862f
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc_abs
    bl SYM(doc_sb_put_c)
    b 865f
862: add x0, sp, #672
    ADDR x1, dw_s_plan_rc_len
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [x24, #RC_LEN]
    bl SYM(doc_sb_u64)
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc_sha
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [x24, #RC_SHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc_mode
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [x24, #RC_MODE]
    bl SYM(doc_sb_u64)
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc_end
    bl SYM(doc_sb_put_c)
865: add x23, x23, #1
    b 86b

87: add x0, sp, #672
    ADDR x1, dw_s_plan_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [sp, #464]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_j4
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [sp, #472]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_j5
    bl SYM(doc_sb_put_c)

    // Table witnesses
    ldp x24, x25, [sp, #(400 + WV_PTR)]
    mov x23, #0
88: cmp x23, x25
    b.hs 89f
    cbz x23, 881f
    add x0, sp, #672
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
881: add x26, x24, x23, lsl #5      // TW_SIZE = 32
    add x0, sp, #672
    ADDR x1, dw_s_plan_tw1
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldp x1, x2, [x26, #TW_NAME]
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_tw2
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [x26, #TW_COUNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #672
    ADDR x1, dw_s_plan_tw3
    bl SYM(doc_sb_put_c)
    add x0, sp, #672
    ldr x1, [x26, #TW_SHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #672
    ADDR x1, dw_s_plan_rc_end
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 88b

89: add x0, sp, #672
    ADDR x1, dw_s_plan_j6
    bl SYM(doc_sb_put_c)
    add x11, sp, #672
    ldp x0, x1, [x11, #WV_PTR]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #832
    ret
END(doc_run_migrate_plan)

// ============================================================================
// SECTION 3: `doctor migrate-schema heal` (S58.3)
// Uses heal.S::heal_doctor_audit and heal.S::heal_doctor_rebuild.
// ============================================================================

// dw_heal_not_needed(x0=is_json) -> 0
dw_heal_not_needed:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, 1f
    ADDR x0, dw_s_heal_nn_json
    mov x1, #dw_s_heal_nn_json_len
    bl SYM(out_bytes)
    b 2f
1:  ADDR x0, dw_s_heal_nn_text
    mov x1, #dw_s_heal_nn_text_len
    bl SYM(out_bytes)
2:  mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// dw_heal_has_unreadable(x0=HEAL_INFO*) -> 1 or 0
dw_heal_has_unreadable:
    ldp x9, x10, [x0, #HI_DB_ONLY_P]
    mov x11, #0
1:  cmp x11, x10
    b.hs 9f
    add x12, x9, x11, lsl #5
    ldr x13, [x12, #HDO_REASON]
    cmp x13, #DBR_UNREADABLE
    b.eq 8f
    add x11, x11, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_heal_has_orphans(x0=HEAL_INFO*) -> 1 or 0
dw_heal_has_orphans:
    ldr x9, [x0, #HI_ORPH_LBL]
    ldr x10, [x0, #HI_ORPH_DEP]
    ldr x11, [x0, #HI_ORPH_CMT]
    orr x9, x9, x10
    orr x9, x9, x11
    cmp x9, #0
    cset x0, ne
    ret

// dw_heal_put_orph_summary(x0=DVEC* sb, x1=HEAL_INFO*)
dw_heal_put_orph_summary:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // printed_any

    ldr x1, [x20, #HI_ORPH_LBL]
    cbz x1, 1f
    mov x0, x19
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_orph_lbl
    bl SYM(doc_sb_put_c)
    mov x21, #1

1:  ldr x1, [x20, #HI_ORPH_DEP]
    cbz x1, 2f
    cbz x21, 15f
    mov x0, x19
    ADDR x1, dw_s_comma_sp
    bl SYM(doc_sb_put_c)
15: mov x0, x19
    ldr x1, [x20, #HI_ORPH_DEP]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_orph_dep
    bl SYM(doc_sb_put_c)
    mov x21, #1

2:  ldr x1, [x20, #HI_ORPH_CMT]
    cbz x1, 9f
    cbz x21, 25f
    mov x0, x19
    ADDR x1, dw_s_comma_sp
    bl SYM(doc_sb_put_c)
25: mov x0, x19
    ldr x1, [x20, #HI_ORPH_CMT]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_orph_cmt
    bl SYM(doc_sb_put_c)

9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_heal_put_rest_notice(x0=DVEC* sb, x1=STR* sorted_rest, x2=n_rest)
dw_heal_put_rest_notice:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x21, 1f
    ADDR x1, dw_s_h_rest_none
    bl SYM(doc_sb_put_c)
    b 9f
1:  mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_h_rest_1
    bl SYM(doc_sb_put_c)
    mov x22, #0
2:  cmp x22, x21
    b.hs 4f
    cmp x22, #10
    b.hs 3f
    cbz x22, 21f
    mov x0, x19
    ADDR x1, dw_s_comma_sp
    bl SYM(doc_sb_put_c)
21: mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x22, x22, #1
    b 2b
3:  mov x0, x19
    ADDR x1, dw_s_c_and_m
    bl SYM(doc_sb_put_c)
    mov x0, x19
    sub x1, x21, #10
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_more
    bl SYM(doc_sb_put_c)
4:  mov x0, x19
    ADDR x1, dw_s_h_rest_2
    bl SYM(doc_sb_put_c)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_heal_put_dbonly_summary(x0=DVEC* sb, x1=HEAL_INFO*)
dw_heal_put_dbonly_summary:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1, #HI_DB_ONLY_P]
    mov x22, #0
1:  cmp x22, x21
    b.hs 4f
    cmp x22, #10
    b.hs 3f
    cbz x22, 2f
    mov x0, x19
    ADDR x1, dw_s_comma_sp
    bl SYM(doc_sb_put_c)
2:  add x9, x20, x22, lsl #5
    mov x0, x19
    ldp x1, x2, [x9, #HDO_ID]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, dw_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x9, x20, x22, lsl #5
    ldr x10, [x9, #HDO_REASON]
    ADDR x11, dw_dbr_descs
    ldr x1, [x11, x10, lsl #3]
    mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov w1, #')'
    bl SYM(doc_sb_byte)
    add x22, x22, #1
    b 1b
3:  mov x0, x19
    ADDR x1, dw_s_c_and_m
    bl SYM(doc_sb_put_c)
    mov x0, x19
    sub x1, x21, #10
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_more
    bl SYM(doc_sb_put_c)
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_heal_refuse_reason(x0=HEAL_INFO*, x1=discard_db_only, x2=STR* sorted_rest, x3=n_rest, x4=STR* out) -> 1 refused, 0 ok
dw_heal_refuse_reason:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87]: DVEC sb (24B)
    mov x19, x0                     // hi
    mov x20, x1                     // discard
    mov x21, x2                     // sorted_rest
    mov x22, x3                     // n_rest
    mov x23, x4                     // out STR*

    ldp x9, x10, [x19, #HI_UNPROVABLE]
    cbz x10, 1f
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_h_unp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19, #HI_UNPROVABLE]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, dw_s_h_unp2
    bl SYM(doc_sb_put_c)
    b 8f

1:  cbnz x20, 9f
    mov x0, x19
    bl dw_heal_has_unreadable
    cbz x0, 2f
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_h_unr1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x19
    bl dw_heal_put_dbonly_summary
    add x0, sp, #64
    ADDR x1, dw_s_h_unr2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    mov x2, x22
    bl dw_heal_put_rest_notice
    b 8f

2:  mov x0, x19
    bl dw_heal_has_orphans
    cbz x0, 9f
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_h_orp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x19
    bl dw_heal_put_orph_summary
    add x0, sp, #64
    ADDR x1, dw_s_h_orp2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    mov x2, x22
    bl dw_heal_put_rest_notice

8:  add x0, sp, #64
    mov x1, x23
    bl dw_sb_to_str
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_heal_put_orphan_json(x0=DVEC* sb, x1=HEAL_INFO*, x2=cstr item_ind, x3=cstr close_ind)
dw_heal_put_orphan_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2                     // item_ind
    mov x22, x3                     // close_ind

    mov x0, x20
    bl dw_heal_has_orphans
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 9f

1:  mov x0, x19
    ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x23, #0                     // printed_any

    // 3 tables: labels, dependencies, comments
    ldr x9, [x20, #HI_ORPH_LBL]
    cbz x9, 2f
    mov x0, x19
    mov x1, x21
    ADDR x2, dw_s_labels
    mov x3, x9
    bl dw_heal_put_one_orph_json
    mov x23, #1

2:  ldr x9, [x20, #HI_ORPH_DEP]
    cbz x9, 3f
    cbz x23, 21f
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
21: mov x0, x19
    mov x1, x21
    ADDR x2, dw_s_dependencies
    ldr x3, [x20, #HI_ORPH_DEP]
    bl dw_heal_put_one_orph_json
    mov x23, #1

3:  ldr x9, [x20, #HI_ORPH_CMT]
    cbz x9, 4f
    cbz x23, 31f
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
31: mov x0, x19
    mov x1, x21
    ADDR x2, dw_s_comments
    ldr x3, [x20, #HI_ORPH_CMT]
    bl dw_heal_put_one_orph_json

4:  mov x0, x19
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov w1, #']'
    bl SYM(doc_sb_byte)

9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_heal_put_one_orph_json(x0=DVEC* sb, x1=cstr ind, x2=cstr tbl, x3=u64 rows)
dw_heal_put_one_orph_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x1, x20
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_s_obj_open_nl
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_s_hj_tbl
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x21
    bl SYM(doc_sb_jstr_c)
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_s_hj_rows
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_u64)
    mov x0, x19
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_heal_put_pretty_str_arr(x0=DVEC* sb, x1=STR* items, x2=n)
dw_heal_put_pretty_str_arr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x21, 1f
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 9f
1:  ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x22, #0
2:  cmp x22, x21
    b.hs 3f
    cbz x22, 21f
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
21: mov x0, x19
    ADDR x1, dw_s_ind4
    bl SYM(doc_sb_put_c)
    mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_jstr)
    add x22, x22, #1
    b 2b
3:  mov x0, x19
    ADDR x1, dw_s_nl_ind2_rb
    bl SYM(doc_sb_put_c)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_heal_render_dry_audit_err(x0=is_json, x1=from_ver, x2=err_p, x3=err_n) -> 0
dw_heal_render_dry_audit_err:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]:  DVEC action_sb
    // [sp, #72..95]:  DVEC out_sb
    mov x19, x0                     // is_json
    mov x20, x1                     // from_ver
    mov x21, x2                     // err_p
    mov x22, x3                     // err_n

    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_h_rev1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_h_rev2
    bl SYM(doc_sb_put_c)

    add x0, sp, #72
    mov x1, #512
    bl SYM(doc_sb_init)
    cbz x19, 1f
    // JSON
    add x0, sp, #72
    ADDR x1, dw_s_hdae_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    mov x1, x21
    mov x2, x22
    bl SYM(doc_sb_jstr)
    add x0, sp, #72
    ADDR x1, dw_s_hdae_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #72
    ADDR x1, dw_s_hdae_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [sp, #(48 + WV_PTR)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #72
    ADDR x1, dw_s_hdae_j4
    bl SYM(doc_sb_put_c)
    b 2f
1:  // Text
    add x0, sp, #72
    ADDR x1, dw_s_hdae_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    mov x1, x21
    mov x2, x22
    bl SYM(doc_sb_put)
    add x0, sp, #72
    ADDR x1, dw_s_hdae_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [sp, #(48 + WV_PTR)]
    bl SYM(doc_sb_put)
    add x0, sp, #72
    ADDR x1, dw_s_hdae_t3
    bl SYM(doc_sb_put_c)

2:  ldp x0, x1, [sp, #(72 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dw_heal_render_dry(x0=is_json, x1=HEAL_INFO*, x2=discard, x3=STR* sorted_rest, x4=n_rest) -> 0
dw_heal_render_dry:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]:  DVEC act_sb
    // [sp, #104..127]: DVEC out_sb
    // [sp, #128..143]: STR refuse_tmp
    mov x19, x0                     // is_json
    mov x20, x1                     // hi
    mov x21, x2                     // discard
    mov x22, x3                     // sorted_rest
    mov x23, x4                     // n_rest

    // Build planned_action in act_sb
    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    ldr x24, [x20, #HI_EFF_VER]     // from_ver
    cmp x24, #13
    b.lo 1f
    cmp x24, #18
    b.hi 1f
    // Reviewed 13..18
    add x0, sp, #80
    ADDR x1, dw_s_h_rev1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_h_rev2
    bl SYM(doc_sb_put_c)
    b 5f

1:  mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x23
    add x4, sp, #128
    bl dw_heal_refuse_reason
    cbz x0, 2f
    add x0, sp, #80
    ADDR x1, dw_s_h_ref_act
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #128]
    bl SYM(doc_sb_put)
    b 5f

2:  add x0, sp, #80
    ADDR x1, dw_s_h_reb_act1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_act2
    bl SYM(doc_sb_put_c)
    // Tail if db_only non-empty
    ldr x25, [x20, #HI_DB_ONLY_N]
    cbz x25, 3f
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x23                     // restorable count == n_rest
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_t2
    bl SYM(doc_sb_put_c)
    cmp x23, x25
    b.hs 3f
    add x0, sp, #80
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    sub x1, x25, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_t3
    bl SYM(doc_sb_put_c)
3:  mov x0, x20
    bl dw_heal_has_orphans
    cbz x0, 5f
    add x0, sp, #80
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x20
    bl dw_heal_put_orph_summary
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_t4
    bl SYM(doc_sb_put_c)

5:  // auto_rebuild_allowed (x25) and auto_heal_allowed (x26)
    mov x0, x20
    bl dw_heal_has_orphans
    ldr x9, [x20, #(HI_UNPROVABLE + 8)]
    ldr x10, [x20, #HI_DB_ONLY_N]
    orr x9, x9, x10
    orr x9, x9, x0
    cmp x9, #0
    cset x25, eq                    // auto_rebuild_allowed
    cmp x24, #13
    b.lo 51f
    cmp x24, #18
    b.hi 51f
    mov x26, #1
    b 52f
51: mov x26, x25                    // auto_heal_allowed

52: add x0, sp, #104
    mov x1, #1024
    bl SYM(doc_sb_init)
    cbz x19, 30f

    // ---- JSON dry-run ----
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x20, #HI_DB_ISS_CNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x20, #HI_JL_ISS_CNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j4
    bl SYM(doc_sb_put_c)

    // db_only block
    ldp x21, x22, [x20, #HI_DB_ONLY_P]
    cbnz x22, 10f
    add x0, sp, #104
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 15f
10: add x0, sp, #104
    ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x23, #0
11: cmp x23, x22
    b.hs 14f
    cbz x23, 12f
    add x0, sp, #104
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
12: add x24, x21, x23, lsl #5       // HDO*
    add x0, sp, #104
    ADDR x1, dw_s_hdry_do1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [x24, #HDO_ID]
    bl SYM(doc_sb_jstr)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_do2
    bl SYM(doc_sb_put_c)
    ldr x9, [x24, #HDO_REASON]
    ADDR x10, dw_dbr_keys
    ldr x1, [x10, x9, lsl #3]
    add x0, sp, #104
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_do3
    bl SYM(doc_sb_put_c)
    ldr x9, [x24, #HDO_REST]
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x9, #0
    csel x1, x1, x10, ne
    add x0, sp, #104
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ADDR x1, dw_s_plan_rc_end
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 11b
14: add x0, sp, #104
    ADDR x1, dw_s_nl_ind4_rb
    bl SYM(doc_sb_put_c)

15: add x0, sp, #104
    ADDR x1, dw_s_hdry_j5
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x20
    ADDR x2, dw_s_ind6
    ADDR x3, dw_s_ind4
    bl dw_heal_put_orphan_json

    add x0, sp, #104
    ADDR x1, dw_s_hdry_j6
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x20, #HI_UNPROVABLE]
    cbnz x2, 16f
    add x0, sp, #104
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 17f
16: add x0, sp, #104
    bl SYM(doc_sb_jstr)

17: add x0, sp, #104
    ADDR x1, dw_s_hdry_j7
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x26, #0
    csel x1, x1, x10, ne
    add x0, sp, #104
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j8
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x25, #0
    csel x1, x1, x10, ne
    add x0, sp, #104
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_j9
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #(80 + WV_PTR)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #104
    ADDR x1, dw_s_nl_rbrace_nl
    bl SYM(doc_sb_put_c)
    b 90f

30: // ---- Text dry-run ----
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x20, #HI_DB_ISS_CNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t3
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x20, #HI_JL_ISS_CNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t4
    bl SYM(doc_sb_put_c)

    ldp x1, x2, [x20, #HI_UNPROVABLE]
    cbz x2, 31f
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t_unp
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [x20, #HI_UNPROVABLE]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, dw_s_dot_nl
    bl SYM(doc_sb_put_c)
    b 36f

31: ldp x21, x22, [x20, #HI_DB_ONLY_P]
    cbnz x22, 33f
    mov x0, x20
    bl dw_heal_has_orphans
    cbz x0, 32f
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t_orp
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x20
    bl dw_heal_put_orph_summary
    add x0, sp, #104
    ADDR x1, dw_s_dot_nl
    bl SYM(doc_sb_put_c)
32: add x0, sp, #104
    ADDR x1, dw_s_hdry_t_clean
    ADDR x10, dw_s_hdry_t_noiss_orp
    cmp x26, #0
    csel x1, x1, x10, ne
    bl SYM(doc_sb_put_c)
    b 36f

33: add x0, sp, #104
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t_dbonly
    bl SYM(doc_sb_put_c)
    mov x23, #0
34: cmp x23, x22
    b.hs 35f
    add x25, x21, x23, lsl #5
    add x0, sp, #104
    ADDR x1, dw_s_ind2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [x25, #HDO_ID]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, dw_s_sp_lparen
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #HDO_REASON]
    ADDR x10, dw_dbr_descs
    ldr x1, [x10, x9, lsl #3]
    add x0, sp, #104
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ADDR x1, dw_s_rparen_nl
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 34b
35: mov x0, x20
    bl dw_heal_has_orphans
    cbz x0, 36f
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t_orp
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x20
    bl dw_heal_put_orph_summary
    add x0, sp, #104
    ADDR x1, dw_s_dot_nl
    bl SYM(doc_sb_put_c)

36: add x0, sp, #104
    ADDR x1, dw_s_hdry_t_act
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #(80 + WV_PTR)]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, dw_s_dot_nl
    bl SYM(doc_sb_put_c)
    cmp x24, #13
    b.lo 90f
    cmp x24, #18
    b.hi 90f
    add x0, sp, #104
    ADDR x1, dw_s_hdry_t_revnote
    bl SYM(doc_sb_put_c)

90: ldp x0, x1, [sp, #(104 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// dw_prepare_issue_for_export(x0=ISSUE *iss):
// Populates I_CREATED_AT, I_UPDATED_AT, D_CREATED_AT, C_CREATED_AT via date_format_chrono so export_line succeeds.
dw_prepare_issue_for_export:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: DATE tmp
    mov x19, x0

    ldr x9, [x19, #(I_CREATED_AT + 8)]
    cbnz x9, 1f
    ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x19, #I_CREATED_AT
    bl SYM(date_format_chrono)

1:  ldr x9, [x19, #(I_UPDATED_AT + 8)]
    cbnz x9, 2f
    ldr x9, [x19, #I_UPDATED_SEC]
    ldr w10, [x19, #I_UPDATED_NS]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x19, #I_UPDATED_AT
    bl SYM(date_format_chrono)

2:  // Dependencies
    ldr x20, [x19, #I_DEPS]
    ldr w21, [x19, #I_NDEPS]
    mov x22, #0
21: cmp x22, x21
    b.hs 3f
    add x11, x20, x22, lsl #7       // DEP_SIZE = 128
    ldr x9, [x11, #(D_CREATED_AT + 8)]
    cbnz x9, 22f
    ldr x9, [x11, #D_CREATED_SEC]
    ldr w10, [x11, #D_CREATED_NS]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x11, #D_CREATED_AT
    bl SYM(date_format_chrono)
22: add x22, x22, #1
    b 21b

3:  // Comments
    ldr x20, [x19, #I_COMMENTS]
    ldr w21, [x19, #I_NCOMMENTS]
    mov x22, #0
31: cmp x22, x21
    b.hs 9f
    mov x9, #COMMENT_SIZE
    madd x11, x22, x9, x20
    ldr x9, [x11, #(C_CREATED_AT + 8)]
    cbnz x9, 32f
    ldr x9, [x11, #C_ORDER]
    ldr w10, [x11, #(C_ORDER + 8)]
    str x9, [sp, #48]
    str w10, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, x11, #C_CREATED_AT
    bl SYM(date_format_chrono)
32: add x22, x22, #1
    b 31b

9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_heal_build_combined_jsonl(x0=HEAL_INFO*, x1=STR* dirty_ids, x2=n_dirty, x3=STR* combined_out) -> 0 ok, NOT_MINE err
// Overlays restorable DB-only issues (encoded via export_line) onto hi->HI_JSONL_RAW, preserving line order.
dw_heal_build_combined_jsonl:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC out_sb (24B)
    // [sp, #120..135]: STR line_id_tmp
    // [sp, #136..143]: STR* lines_arr (n_dirty)
    // [sp, #144..151]: u8* replaced (n_dirty)
    // [sp, #152..159]: STR* combined_out
    mov x19, x0                     // hi
    mov x20, x1                     // dirty_ids
    mov x21, x2                     // n_dirty
    str x3, [sp, #152]

    // 1. Export each dirty_id's ISSUE via export_line into lines_arr[n_dirty]
    lsl x0, x21, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #136]
    add x0, x21, #8
    bl SYM(arena_alloc)
    str x0, [sp, #144]

    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    // Find dirty_ids[x22] in hi->HI_ISS_P[0..HI_ISS_N)
    ldp x23, x24, [x19, #HI_ISS_P]
    mov x25, #0
11: cmp x25, x24
    b.hs 97f
    add x26, x23, x25, lsl #5       // HLI*
    ldp x0, x1, [x26, #HLI_ID]
    add x9, x20, x22, lsl #4
    ldp x2, x3, [x9]
    bl dw_str_eq
    cbnz x0, 12f
    add x25, x25, #1
    b 11b
12: ldr x27, [x26, #HLI_ISS]
    cbz x27, 97f
    mov x0, x27
    bl dw_prepare_issue_for_export
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    mov x0, x27
    bl SYM(export_line)
    cbnz x0, 97f
    mov x0, x28
    ldr x1, [sp, #136]
    add x1, x1, x22, lsl #4
    bl SYM(out_taken)
    add x22, x22, #1
    b 1b

2:  // 2. Walk original JSONL lines; replace matching dirty_ids, keep others
    add x0, sp, #96
    ldr x1, [x19, #(HI_JSONL_RAW + 8)]
    add x1, x1, #1024
    bl SYM(doc_sb_init)

    ldp x23, x24, [x19, #HI_JSONL_RAW]
    add x24, x23, x24               // end
21: cmp x23, x24
    b.hs 3f
    mov x25, x23                    // line_start
22: cmp x23, x24
    b.hs 23f
    ldrb w9, [x23]
    cmp w9, #10
    b.eq 23f
    add x23, x23, #1
    b 22b
23: mov x26, x23                    // line_end
    cmp x23, x24
    b.hs 24f
    add x23, x23, #1
24: // Trim leading/trailing ASCII whitespace
241: cmp x25, x26
    b.hs 21b
    ldrb w9, [x25]
    cmp w9, #' '
    b.hi 242f
    add x25, x25, #1
    b 241b
242: sub x10, x26, #1
    ldrb w9, [x10]
    cmp w9, #' '
    b.hi 243f
    mov x26, x10
    cmp x25, x26
    b.lo 242b
    b 21b

243: // Check line_id(trimmed) against dirty_ids
    mov x0, x25
    sub x1, x26, x25
    add x2, sp, #120
    bl SYM(line_id)
    cbnz x0, 26f
    mov x27, #0
25: cmp x27, x21
    b.hs 26f
    ldp x0, x1, [sp, #120]
    add x9, x20, x27, lsl #4
    ldp x2, x3, [x9]
    bl dw_str_eq
    cbz x0, 255f
    // Overlay with lines_arr[x27]!
    ldr x9, [sp, #144]
    mov w10, #1
    strb w10, [x9, x27]
    ldr x9, [sp, #136]
    add x9, x9, x27, lsl #4
    add x0, sp, #96
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 21b
255: add x27, x27, #1
    b 25b

26: // Copy original trimmed line + '\n'
    add x0, sp, #96
    mov x1, x25
    sub x2, x26, x25
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 21b

3:  // 3. Append any dirty_ids not present in original JSONL
    mov x22, #0
31: cmp x22, x21
    b.hs 4f
    ldr x9, [sp, #144]
    ldrb w10, [x9, x22]
    cbnz w10, 32f
    ldr x9, [sp, #136]
    add x9, x9, x22, lsl #4
    add x0, sp, #96
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
32: add x22, x22, #1
    b 31b

4:  add x0, sp, #96
    ldr x1, [sp, #152]
    bl dw_sb_to_str
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dw_heal_render_live(x0=is_json, x1=HEAL_INFO*, x2=STR* backup_dir, x3=STR* fallback_or_0) -> 0
dw_heal_render_live:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]:  DVEC out_sb
    // [sp, #104..127]: DVEC rest_ids (of STR)
    // [sp, #128..151]: DVEC bak_ids (of STR)
    mov x19, x0                     // is_json
    mov x20, x1                     // hi
    mov x21, x2                     // backup_dir STR*
    mov x22, x3                     // fallback STR* (len==0 if none)

    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]

    // Partition db_only into rest_ids and bak_ids (preserving order)
    ldp x23, x24, [x20, #HI_DB_ONLY_P]
    mov x25, #0
1:  cmp x25, x24
    b.hs 2f
    add x26, x23, x25, lsl #5
    ldr x9, [x26, #HDO_REST]
    cbz x9, 11f
    add x0, sp, #104
    b 12f
11: add x0, sp, #128
12: mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [x26, #HDO_ID]
    stp x9, x10, [x0]
    add x25, x25, #1
    b 1b

2:  add x0, sp, #80
    mov x1, #512
    bl SYM(doc_sb_init)
    cbz x19, 20f

    // ---- JSON live ----
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x1, [x20, #HI_EFF_VER]
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #(104 + WV_PTR)]
    bl dw_heal_put_pretty_str_arr
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j4
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #(128 + WV_PTR)]
    bl dw_heal_put_pretty_str_arr

    mov x0, x20
    bl dw_heal_has_orphans
    cbz x0, 10f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j_orp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x20
    ADDR x2, dw_s_ind4
    ADDR x3, dw_s_ind2
    bl dw_heal_put_orphan_json

10: cbz x22, 11f
    ldr x9, [x22, #8]
    cbz x9, 11f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_j_fb
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x22]
    bl SYM(doc_sb_jstr)
11: add x0, sp, #80
    ADDR x1, dw_s_nl_rbrace_nl
    bl SYM(doc_sb_put_c)
    b 90f

20: // ---- Text live ----
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x1, [x20, #HI_EFF_VER]
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)

    ldr x1, [sp, #(104 + WV_LEN)]
    cbz x1, 21f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_readded
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x1, [sp, #(104 + WV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_h_reb_t2
    bl SYM(doc_sb_put_c)

21: ldr x1, [sp, #(128 + WV_LEN)]
    cbz x1, 22f
    add x0, sp, #80
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x1, [sp, #(128 + WV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_bak
    bl SYM(doc_sb_put_c)

22: ldr x9, [x20, #HI_ORPH_LBL]
    ldr x10, [x20, #HI_ORPH_DEP]
    ldr x11, [x20, #HI_ORPH_CMT]
    add x9, x9, x10
    add x9, x9, x11
    cbz x9, 23f
    add x0, sp, #80
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x9, [x20, #HI_ORPH_LBL]
    ldr x10, [x20, #HI_ORPH_DEP]
    ldr x11, [x20, #HI_ORPH_CMT]
    add x1, x9, x10
    add x1, x1, x11
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_orp
    bl SYM(doc_sb_put_c)

23: add x0, sp, #80
    mov w1, #10
    bl SYM(doc_sb_byte)

    // Optional fallback line
    cbz x22, 24f
    ldr x9, [x22, #8]
    cbz x9, 24f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_fb1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x22]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    ADDR x1, dw_s_rparen_nl
    bl SYM(doc_sb_put_c)

24: // Prefixed re-added lines
    ldp x23, x24, [sp, #(104 + WV_PTR)]
    mov x25, #0
241: cmp x25, x24
    b.hs 25f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_readd
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x9, x23, x25, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x25, x25, #1
    b 241b

25: // Prefixed kept-only-in-backup lines
    ldp x23, x24, [sp, #(128 + WV_PTR)]
    mov x25, #0
251: cmp x25, x24
    b.hs 26f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_kept
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x9, x23, x25, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x25, x25, #1
    b 251b

26: ldr x9, [sp, #(104 + WV_LEN)]
    cbz x9, 90f
    add x0, sp, #80
    ADDR x1, dw_s_hliv_t_foot
    bl SYM(doc_sb_put_c)

90: ldp x0, x1, [sp, #(80 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// FN(doc_run_migrate_heal)(x0=is_json, x1=dry_run, x2=discard_db_only, x3=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_heal)
    sub sp, sp, #720
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..255]:  DW_PREP (160B)
    // [sp, #256..511]: HEAL_INFO (256B)
    // [sp, #512..527]: STR fallback_reason
    // [sp, #528..543]: STR tmp_msg
    // [sp, #544..567]: DVEC sb_tmp
    // [sp, #568..591]: DVEC rest_orig (order of db_only, for dirty_ids)
    // [sp, #592..615]: DVEC rest_sorted (sorted, for notices)
    // [sp, #616..631]: STR combined_jsonl
    // [sp, #632..647]: STR backup_dir
    // [sp, #648]:      u64 tries
    mov x19, x0                     // is_json
    mov x20, x1                     // dry_run
    mov x21, x2                     // discard_db_only
    mov x22, x3                     // cli_db_or_0

    mov x0, x22
    add x1, sp, #96
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Missing DB or header >= 19 -> not_needed!
    ldr x9, [sp, #(96 + DWP_DB_EXISTS)]
    cbz x9, 1f
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #656
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 1f
    ldr w9, [sp, #656]
    cmp w9, #19
    b.hs 1f
    b 2f

1:  add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    mov x0, x19
    bl dw_heal_not_needed
    b 99f

2:  str xzr, [sp, #648]             // tries = 0
.Lhm_try:
    // Refresh SU_HAS_JSONL before audit
    ldr x0, [sp, #(96 + DWP_SU + SU_JSONL)]
    bl dw_stat_is_reg
    str w0, [sp, #(96 + DWP_SU + SU_HAS_JSONL)]

    add x0, sp, #(96 + DWP_SU)
    add x1, sp, #256
    bl SYM(heal_doctor_audit)
    cbnz x0, 97f

    // Check hdr_ver >= 19 || eff_ver >= 19 -> not_needed!
    ldr x9, [sp, #(256 + HI_HDR_VER)]
    cmp x9, #19
    b.hs 1b
    ldr x23, [sp, #(256 + HI_EFF_VER)]
    cmp x23, #19
    b.hs 1b

    // Check malformed schema (audit_rc == 3) -> DATABASE_ERROR!
    ldr x24, [sp, #(256 + HI_AUDIT_RC)]
    cmp x24, #3
    b.ne 3f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #544
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #544
    ADDR x1, dw_s_mal_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    ldp x1, x2, [sp, #(256 + HI_MAL_IDX)]
    bl SYM(doc_sb_put)
    add x0, sp, #544
    ADDR x1, dw_s_mal_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    ldp x1, x2, [sp, #(256 + HI_MAL_TBL)]
    bl SYM(doc_sb_put)
    add x0, sp, #544
    mov w1, #'`'
    bl SYM(doc_sb_byte)
    add x0, sp, #544
    add x1, sp, #528
    bl dw_sb_to_str
    add x11, sp, #528
    ldp x0, x1, [x11]
    bl SYM(error_database)
    b 99f

3:  // For live heal on 13..=18, check v13_18_refused
    add x11, sp, #512
    stp xzr, xzr, [x11]             // fallback_reason = empty
    cbnz x20, 4f                    // dry_run
    cmp x23, #13
    b.lo 4f
    cmp x23, #18
    b.hi 4f
    ldr x9, [sp, #(256 + HI_V13_18_REF)]
    cbz x9, 97f                     // genuine reviewed v13..18 live heal -> NOT_MINE (PID in run_id)
    cmp x9, #1
    b.ne 35f
    mov x0, x23
    ldp x1, x2, [sp, #(256 + HI_REF_TBL)]
    add x3, sp, #512
    bl dw_build_v13_18_missing_msg
    b 4f
35: ADDR x0, dw_s_v13_bad_deps
    bl dw_c_len
    ADDR x9, dw_s_v13_bad_deps
    add x11, sp, #512
    stp x9, x0, [x11]

4:  // Handle audit_rc == 2 (fatal audit error)
    cmp x24, #2
    b.ne 5f
    // Touch HOLD_THREE if has_jsonl else HOLD_TWO
    ldr x9, [sp, #(256 + HI_HAS_JSONL)]
    mov x1, #HOLD_TWO
    mov x10, #HOLD_THREE
    cmp x9, #0
    csel x1, x10, x1, ne
    add x0, sp, #(96 + DWP_SU)
    bl dw_touch_locks

    cbz x20, 45f
    cmp x23, #13
    b.lo 45f
    cmp x23, #18
    b.hi 45f
    // Dry-run on v13..18 with audit_err: prepend "Configuration error: " to HI_AUDIT_ERR!
    add x0, sp, #544
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #544
    ADDR x1, dw_s_cfg_pre
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    ldp x1, x2, [sp, #(256 + HI_AUDIT_ERR)]
    bl SYM(doc_sb_put)
    add x0, sp, #544
    add x1, sp, #528
    bl dw_sb_to_str
    mov x0, x19
    mov x1, x23
    add x11, sp, #528
    ldp x2, x3, [x11]
    bl dw_heal_render_dry_audit_err
    b 99f
45: ldp x0, x1, [sp, #(256 + HI_AUDIT_ERR)]
    bl dw_report_migration_refusal
    b 99f

5:  // Collect restorable IDs into rest_orig and rest_sorted
    add x11, sp, #568
    stp xzr, xzr, [x11]
    str xzr, [sp, #584]
    add x11, sp, #592
    stp xzr, xzr, [x11]
    str xzr, [sp, #608]
    ldp x25, x26, [sp, #(256 + HI_DB_ONLY_P)]
    mov x27, #0
51: cmp x27, x26
    b.hs 52f
    add x28, x25, x27, lsl #5
    ldr x9, [x28, #HDO_REST]
    cbz x9, 515f
    add x0, sp, #568
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [x28, #HDO_ID]
    stp x9, x10, [x0]
    add x0, sp, #592
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [x28, #HDO_ID]
    stp x9, x10, [x0]
515: add x27, x27, #1
    b 51b
52: add x11, sp, #592
    ldp x0, x1, [x11, #WV_PTR]
    bl SYM(doc_sort_strs)

    // Dry-run path
    cbz x20, 6f
    ldr x9, [sp, #(256 + HI_HAS_JSONL)]
    mov x1, #HOLD_TWO
    mov x10, #HOLD_THREE
    cmp x9, #0
    csel x1, x10, x1, ne
    add x0, sp, #(96 + DWP_SU)
    bl dw_touch_locks

    mov x0, x19
    add x1, sp, #256
    mov x2, x21
    add x11, sp, #592
    ldp x3, x4, [x11, #WV_PTR]
    bl dw_heal_render_dry
    b 99f

6:  // Live path: check missing JSONL first!
    ldr x9, [sp, #(256 + HI_HAS_JSONL)]
    cbnz x9, 7f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #544
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #544
    ADDR x1, dw_s_h_nojl1
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #544
    ADDR x1, dw_s_h_nojl2
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #520]              // fallback_reason.n
    cbz x9, 61f
    add x0, sp, #544
    ADDR x1, dw_s_h_nojl_fb
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    add x11, sp, #512
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #544
    mov w1, #')'
    bl SYM(doc_sb_byte)
    b 62f
61: add x0, sp, #544
    ADDR x1, dw_s_h_nojl_norev
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    mov x1, x23
    bl SYM(doc_sb_u64)
62: add x0, sp, #544
    ADDR x1, dw_s_h_nojl3
    bl SYM(doc_sb_put_c)
    add x0, sp, #544
    add x1, sp, #528
    bl dw_sb_to_str
    add x11, sp, #528
    ldp x0, x1, [x11]
    bl SYM(error_config)
    b 99f

7:  // Check rebuild refusal reasons (unprovable / unreadable / orphans without --discard-db-only)
    add x0, sp, #256
    mov x1, x21
    add x11, sp, #592
    ldp x2, x3, [x11, #WV_PTR]
    add x4, sp, #528
    bl dw_heal_refuse_reason
    cbz x0, 8f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_THREE
    bl dw_touch_locks
    add x11, sp, #528
    ldp x0, x1, [x11]
    bl dw_report_migration_refusal
    b 99f

8:  // Build combined JSONL if rest_orig non-empty
    mov x25, #0                     // combined_or_0
    ldr x9, [sp, #(568 + WV_LEN)]
    cbz x9, 85f
    add x0, sp, #256
    add x11, sp, #568
    ldp x1, x2, [x11, #WV_PTR]
    add x3, sp, #616
    bl dw_heal_build_combined_jsonl
    cbnz x0, 97f
    add x25, sp, #616

85: // Crash-safe transactional rebuild via heal.S::heal_doctor_rebuild!
    ldr x0, [sp, #(256 + HI_CTX)]
    mov x1, x25
    add x11, sp, #568
    ldp x2, x3, [x11, #WV_PTR]
    mov x4, #0
    bl SYM(heal_doctor_rebuild)
    tbnz x0, #63, 97f
    cbz x0, 9f
    // Retry (tracker changed between audit and locks!)
    ldr x9, [sp, #648]
    add x9, x9, #1
    str x9, [sp, #648]
    cmp x9, #16
    b.lo .Lhm_try
    b 97f

9:  // Compute backup_dir = dirname(db_path)/.br_recovery (or beads_dir/.br_recovery)
    ldp x9, x10, [sp, #(96 + DWP_SU + SU_DB)]
91: cbz x10, 92f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    cmp w11, #'/'
    b.ne 91b
    cbz x10, 92f
    add x11, sp, #528
    stp x9, x10, [x11]
    add x0, sp, #528
    ADDR x1, dw_s_br_recovery
    add x2, sp, #632
    bl dw_join_c
    b 93f
92: add x0, sp, #(96 + DWP_SU + SU_DIR)
    ADDR x1, dw_s_br_recovery
    add x2, sp, #632
    bl dw_join_c

93: mov x0, x19
    add x1, sp, #256
    add x2, sp, #632
    add x3, sp, #512
    bl dw_heal_render_live
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #720
    ret
END(doc_run_migrate_heal)

// ============================================================================
// SECTION 4: `doctor migrate-schema apply` (S58.4)
// ============================================================================

// FN(doc_run_migrate_apply)(x0=LINE* line, x1=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_apply)
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..207]:  DW_PREP (160B)
    // [sp, #208]:      DOCTOR_DB* ddb
    // [sp, #216..231]: STR reason
    mov x19, x0                     // line
    mov x20, x1                     // cli_db_or_0

    mov x0, x20
    add x1, sp, #48
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Check --plan-token non-blank
    mov x0, x19
    mov w1, #OPT_PLAN_TOKEN
    bl SYM(line_value)
    cbz x0, 1f
10: ldrb w9, [x0], #1
    cbz w9, 1f
    cmp w9, #' '
    b.eq 10b
    cmp w9, #9
    b.eq 10b
    cmp w9, #10
    b.eq 10b
    cmp w9, #13
    b.eq 10b
    b 2f

1:  add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ADDR x0, dw_s_apply_notok
    mov x1, #dw_s_apply_notok_len
    bl SYM(error_internal)
    b 99f

2:  ldr x9, [sp, #(48 + DWP_DB_EXISTS)]
    cbz x9, 97f
    ldr x0, [sp, #(48 + DWP_SU + SU_DB)]
    add x1, sp, #208
    bl SYM(ddb_open_walk)
    cbnz x0, 97f
    ldr x21, [sp, #208]
    cbz x21, 97f

    ldr w22, [x21, #DDB_EFF_UVER]
    cmp w22, #19
    b.ne 3f
    ldr w9, [x21, #DDB_FLAGS]
    and w9, w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    cmp w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    b.ne 97f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ADDR x0, dw_s_apply_v19
    mov x1, #dw_s_apply_v19_len
    bl SYM(error_internal)
    b 99f

3:  cmp w22, #13
    b.lo 4f
    cmp w22, #19
    b.hi 4f
    mov x0, x21
    add x1, sp, #216
    bl dw_check_v13_18_refusal
    cbz x0, 97f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #216]
    bl dw_report_migration_refusal
    b 99f

4:  add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    mov x0, x22
    bl dw_unsupported_mig_ver_err
    b 99f

97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret
END(doc_run_migrate_apply)

// ============================================================================
// SECTION 5: `doctor migrate-schema recover` (S58.5)
// ============================================================================

// dw_wal_has_frames(x0=p, x1=n) -> 1 or 0
dw_wal_has_frames:
    cmp x1, #32
    b.lo 9f
    ldr w9, [x0, #0]
    rev w9, w9
    movz w10, #0x0682
    movk w10, #0x377F, lsl #16
    cmp w9, w10
    b.eq 1f
    add w10, w10, #1
    cmp w9, w10
    b.ne 9f
1:  ldr w9, [x0, #8]
    rev w9, w9                      // psize
    cmp w9, #512
    b.lo 9f
    mov w10, #65536
    cmp w9, w10
    b.hi 9f
    sub w11, w9, #1
    tst w9, w11
    b.ne 9f
    uxtw x9, w9
    add x9, x9, #56                 // 32 + psize + 24
    cmp x1, x9
    cset x0, hs
    ret
9:  mov x0, #0
    ret

// dw_read_hdr_journal_is_wal(x0=cstr db_path) -> 1 or 0
dw_read_hdr_journal_is_wal:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16..115]: 100-byte buf
    add x1, sp, #16
    mov x2, #100
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    add x0, sp, #16
    ADDR x1, dw_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 9f
    ldrb w9, [sp, #(16 + 18)]
    cmp w9, #2
    b.eq 8f
    ldrb w9, [sp, #(16 + 19)]
    cmp w9, #2
    b.eq 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_format_recovery_before_dir(x0=STR* db_path, x1=STR* beads_dir, x2=STR* out)
// Formats "<parent>/.br_recovery/schema-migrations/<YYYYMMDDTHHMMSS.uuuuuuZ>-<pid>-0/recovery-before".
dw_format_recovery_before_dir:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]:   DATE now
    // [sp, #80..95]:   STR rfc_str
    // [sp, #96..119]:  DVEC sb
    // [sp, #120..135]: char usec[8]
    mov x19, x0                     // db_path
    mov x20, x1                     // beads_dir
    mov x21, x2                     // out

    // Clock -> DATE now
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 1f
    add x0, sp, #64
    bl SYM(sys_clock)
    b 2f
1:  str x10, [sp, #64]
    str w11, [sp, #72]
    str wzr, [sp, #76]

2:  // Format YYYY-MM-DDTHH:MM:SS... via date_format_chrono
    add x0, sp, #64
    add x1, sp, #80
    bl SYM(date_format_chrono)

    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)

    // Parent dir of db_path (fallback beads_dir)
    ldp x9, x10, [x19]
21: cbz x10, 22f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    cmp w11, #'/'
    b.ne 21b
    cbz x10, 22f
    add x0, sp, #96
    mov x1, x9
    mov x2, x10
    bl SYM(doc_sb_put)
    b 23f
22: add x0, sp, #96
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)

23: add x0, sp, #96
    ADDR x1, dw_s_rec_sm_mid
    bl SYM(doc_sb_put_c)

    // Strip '-' and ':' from first 19 bytes of rfc_str -> YYYYMMDDTHHMMSS
    ldp x22, x9, [sp, #80]
    cmp x9, #19
    b.lo 3f
    mov x23, #0
24: cmp x23, #19
    b.hs 3f
    ldrb w1, [x22, x23]
    add x23, x23, #1
    cmp w1, #'-'
    b.eq 24b
    cmp w1, #':'
    b.eq 24b
    add x0, sp, #96
    bl SYM(doc_sb_byte)
    b 24b

3:  // "." + 6-digit zero-padded microseconds (ns / 1000) + "Z-" + pid + "-0/recovery-before"
    add x0, sp, #96
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    ldr w9, [sp, #72]               // ns
    mov w10, #1000
    udiv w9, w9, w10                // usec
    mov w10, #10
    mov x11, #6
31: sub x11, x11, #1
    udiv w12, w9, w10
    msub w13, w12, w10, w9
    add w13, w13, #'0'
    add x14, sp, #120
    strb w13, [x14, x11]
    mov w9, w12
    cbnz x11, 31b
    add x0, sp, #96
    add x1, sp, #120
    mov x2, #6
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, dw_s_z_dash
    bl SYM(doc_sb_put_c)
    bl SYM(sys_getpid)
    mov x1, x0
    add x0, sp, #96
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, dw_s_rec_before_tail
    bl SYM(doc_sb_put_c)

    add x0, sp, #96
    mov x1, x21
    bl dw_sb_to_str

    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// FN(doc_run_migrate_recover)(x0=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_recover)
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..191]:  DW_PREP (160B)
    // [sp, #192..207]: STR wal_path
    // [sp, #208..223]: STR wal_map
    // [sp, #224..239]: STR before_dir
    // [sp, #240..263]: DVEC wrap_sb
    // [sp, #264..279]: STR wrapper_str
    // [sp, #280..327]: STR parts[3] (48B)
    // [sp, #328..359]: STR jvals[2] (32B)
    // [sp, #360..375]: const char* keys[2] (16B)
    // [sp, #376..391]: STR ctx_obj
    mov x19, x0                     // cli_db_or_0

    add x1, sp, #32
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    ldr x9, [sp, #(32 + DWP_DB_EXISTS)]
    cbnz x9, 1f
    add x0, sp, #(32 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #(32 + DWP_SU + SU_DB)]
    bl SYM(error_database_not_found)
    b 99f

1:  // Check -wal sidecar
    add x0, sp, #(32 + DWP_SU + SU_DB)
    ADDR x1, dw_suf_wal
    add x2, sp, #192
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #192]
    add x1, sp, #208
    bl SYM(file_map)
    cbnz x0, 2f
    // WAL readable -> check frames
    ldp x0, x1, [sp, #208]
    bl dw_wal_has_frames
    cbz x0, 97f
    add x0, sp, #(32 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ADDR x0, dw_s_rec_wal_frames
    mov x1, #dw_s_rec_wal_frames_len
    bl SYM(error_sync_conflict)
    b 99f

2:  // No readable -wal: check if DB header says WAL journal mode (byte 18 or 19 == 2)
    ldr x0, [sp, #(32 + DWP_SU + SU_DB)]
    bl dw_read_hdr_journal_is_wal
    cbz x0, 97f

    add x0, sp, #(32 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #(32 + DWP_SU + SU_DB)
    add x1, sp, #(32 + DWP_SU + SU_DIR)
    add x2, sp, #224
    bl dw_format_recovery_before_dir

    add x0, sp, #240
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #240
    ADDR x1, dw_s_rec_wrap
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    add x1, sp, #264
    bl dw_sb_to_str

    // Build context = {"message": inner, "wrapper_context": wrapper_str}
    ADDR x0, dw_s_rec_inner
    mov x1, #dw_s_rec_inner_len
    add x2, sp, #328
    bl SYM(err_jtext)
    ldp x0, x1, [sp, #264]
    add x2, sp, #344
    bl SYM(err_jtext)
    ADDR x9, dw_ek_message
    ADDR x10, dw_ek_wrapper_ctx
    stp x9, x10, [sp, #360]
    add x0, sp, #360
    add x1, sp, #328
    mov x2, #2
    add x3, sp, #376
    bl SYM(err_ctx_object)

    // parts[3] = wrapper_str, ": Internal error: ", inner
    ldp x9, x10, [sp, #264]
    stp x9, x10, [sp, #280]
    ADDR x9, dw_s_colon_int
    mov x10, #dw_s_colon_int_len
    stp x9, x10, [sp, #296]
    ADDR x9, dw_s_rec_inner
    mov x10, #dw_s_rec_inner_len
    stp x9, x10, [sp, #312]

    ADDR x0, dw_ec_internal
    add x1, sp, #280
    mov x2, #3
    mov x3, #0
    add x4, sp, #376
    bl SYM(error_put)
    b 99f

97: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret
END(doc_run_migrate_recover)

// ============================================================================
// SECTION 6: `doctor migrate-schema undo RUN_ID` (S58.6)
// ============================================================================

// dw_valid_mig_run_id(x0=p, x1=n) -> 1 or 0
dw_valid_mig_run_id:
    cbz x1, 9f
    cmp x1, #1
    b.ne 1f
    ldrb w9, [x0]
    cmp w9, #'.'
    b.eq 9f
1:  cmp x1, #2
    b.ne 2f
    ldrb w9, [x0]
    cmp w9, #'.'
    b.ne 2f
    ldrb w9, [x0, #1]
    cmp w9, #'.'
    b.eq 9f
2:  mov x9, #0
3:  cmp x9, x1
    b.hs 8f
    ldrb w10, [x0, x9]
    cbz w10, 9f
    cmp w10, #'/'
    b.eq 9f
    cmp w10, #'\\'
    b.eq 9f
    add x9, x9, #1
    b 3b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_last_non_ws_pos(x0=p, x1=n, x2=u64 *line_out, x3=u64 *col_out)
dw_last_non_ws_pos:
    mov x9, x1
1:  cbz x9, 2f
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    cmp w11, #' '
    b.eq 11f
    cmp w11, #9
    b.eq 11f
    cmp w11, #10
    b.eq 11f
    cmp w11, #13
    b.eq 11f
    b 2f
11: mov x9, x10
    b 1b
2:  mov x10, #1                     // line
    mov x11, #0                     // col
    mov x12, #0                     // i
3:  cmp x12, x9
    b.hs 4f
    ldrb w13, [x0, x12]
    cmp w13, #10
    b.ne 31f
    add x10, x10, #1
    mov x11, #0
    b 39f
31: and w14, w13, #0xC0
    cmp w14, #0x80
    b.eq 39f
    add x11, x11, #1
39: add x12, x12, #1
    b 3b
4:  str x10, [x2]
    str x11, [x3]
    ret

// dw_emit_jsonv_err(x0=JSONV_ERR* je) -> exit status
// Note: jsonv_parse already includes " at line L column C" inside JVE_MSG.
dw_emit_jsonv_err:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldp x0, x1, [x0, #JVE_MSG]
    bl SYM(error_json)
    ldp x29, x30, [sp], #16
    ret

// FN(doc_run_migrate_undo)(x0=LINE* line, x1=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_undo)
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..207]:  DW_PREP (160B)
    // [sp, #208..223]: STR run_id
    // [sp, #224..239]: STR path_tmp1
    // [sp, #240..255]: STR path_tmp2
    // [sp, #256..271]: STR mapped
    // [sp, #272..295]: JSONV root (24B)
    // [sp, #296..327]: JSONV_ERR jerr (32B)
    // [sp, #328..351]: DVEC sb (24B)
    // [sp, #352..367]: STR msg
    // [sp, #368..375]: u64 line
    // [sp, #376..383]: u64 col
    mov x19, x0                     // line
    mov x20, x1                     // cli_db_or_0

    ldr w9, [x19, #L_NWORDS]
    cmp w9, #1
    b.ne 97f
    ldr x9, [x19, #L_WORDS]
    ldr x21, [x9]                   // run_id cstr
    mov x0, x21
    bl dw_c_len
    stp x21, x0, [sp, #208]

    mov x0, x20
    add x1, sp, #48
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Validate run_id
    ldp x0, x1, [sp, #208]
    bl dw_valid_mig_run_id
    cbnz x0, 1f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #208]
    add x2, sp, #224
    bl SYM(err_debug_quote)
    add x0, sp, #328
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #328
    ADDR x1, dw_s_msu_badid
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_put)
    add x0, sp, #328
    add x1, sp, #352
    bl dw_sb_to_str
    ldp x0, x1, [sp, #352]
    bl SYM(error_internal)
    b 99f

1:  // Build run_dir = beads_dir/.br_recovery/schema-migrations/<run_id>
    add x0, sp, #(48 + DWP_SU + SU_DIR)
    ADDR x1, dw_s_rec_sm_rel
    add x2, sp, #224
    bl dw_join_c
    ldp x0, x1, [sp, #224]
    ldp x2, x3, [sp, #208]
    add x4, sp, #240                // run_dir
    bl SYM(path_join)

    // Check undone.json
    add x0, sp, #240
    ADDR x1, dw_s_undone_json
    add x2, sp, #224
    bl dw_join_c
    ldr x0, [sp, #224]
    bl dw_stat_exists
    cbz x0, 2f
    ldr x0, [sp, #224]
    add x1, sp, #256
    bl SYM(file_map)
    cbnz x0, 97f
    ldp x0, x1, [sp, #256]
    add x2, sp, #272
    add x3, sp, #296
    bl SYM(jsonv_parse)
    cbz x0, 97f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #296
    bl dw_emit_jsonv_err
    b 99f

2:  // Check applied.json
    add x0, sp, #240
    ADDR x1, dw_s_applied_json
    add x2, sp, #224
    bl dw_join_c
    ldr x0, [sp, #224]
    add x1, sp, #256
    bl SYM(file_map)
    cbz x0, 3f
    mov x21, x0                     // -errno
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    cmn x21, #E_NOENT
    b.ne 25f
    add x0, sp, #328
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #328
    ADDR x1, dw_s_msu_noart
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_put)
    add x0, sp, #328
    add x1, sp, #352
    bl dw_sb_to_str
    ldp x0, x1, [sp, #352]
    bl SYM(error_internal)
    b 99f
25: mov x0, x21
    add x1, sp, #352
    bl SYM(error_os)
    cbnz x0, 97f
    ldp x0, x1, [sp, #352]
    bl SYM(error_io)
    b 99f

3:  // Parse applied.json strictly
    ldp x0, x1, [sp, #256]
    add x2, sp, #272
    add x3, sp, #296
    bl SYM(jsonv_parse)
    cbz x0, 4f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #296
    bl dw_emit_jsonv_err
    b 99f

4:  ldr x9, [sp, #(272 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 97f
    // Check all 13 required keys
    ADDR x21, dw_msu_req_fields
41: ldr x22, [x21], #8
    cbz x22, 97f                    // all present -> succeeding undo embeds PID -> NOT_MINE!
    mov x0, x22
    bl dw_c_len
    mov x2, x0
    add x0, sp, #272
    mov x1, x22
    bl SYM(jsonv_get)
    cbnz x0, 41b

    // Missing field x22!
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #256]
    add x2, sp, #368
    add x3, sp, #376
    bl dw_last_non_ws_pos
    add x0, sp, #328
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #328
    ADDR x1, dw_s_miss_fld1
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    mov x1, x22
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    ADDR x1, dw_s_miss_fld2
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    ldr x1, [sp, #368]
    bl SYM(doc_sb_u64)
    add x0, sp, #328
    ADDR x1, dw_s_column
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    ldr x1, [sp, #376]
    bl SYM(doc_sb_u64)
    add x0, sp, #328
    add x1, sp, #352
    bl dw_sb_to_str
    ldp x0, x1, [sp, #352]
    bl SYM(error_json)
    b 99f

97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret
END(doc_run_migrate_undo)

// ============================================================================
// SECTION 7: RODATA & RELRO Tables
// ============================================================================
RODATA
dw_sqlite_magic:            .ascii "SQLite format 3\0"
dw_env_bd_db:               .asciz "BD_DB="
dw_env_bd_database:         .asciz "BD_DATABASE="
dw_env_beads_db:            .asciz "BEADS_DB="
dw_s_redirect:              .asciz "redirect"
dw_s_beads_db:              .asciz "beads.db"
dw_s_issues_jsonl:          .asciz "issues.jsonl"
dw_s_br_recovery:           .asciz ".br_recovery"
dw_s_cfg_pre:               .asciz "Configuration error: "
dw_s_int_pre:               .asciz "Internal error: "
dw_s_table:                 .asciz "table"
dw_s_index:                 .asciz "index"
dw_s_issues:                .asciz "issues"
dw_s_labels:                .asciz "labels"
dw_s_dependencies:          .asciz "dependencies"
dw_s_comments:              .asciz "comments"
dw_s_dirty_issues:          .asciz "dirty_issues"
dw_s_export_hashes:         .asciz "export_hashes"
dw_s_auto_pfx:              .asciz "sqlite_autoindex_"
dw_s_pk2:                   .asciz "PRIMARY KEY (issue_id, depends_on_id)"
dw_s_pk3:                   .asciz "PRIMARY KEY (issue_id, depends_on_id, type)"
dw_s_true:                  .asciz "true"
dw_s_false:                 .asciz "false"
dw_s_null:                  .asciz "null"
dw_s_empty:                 .asciz ""
dw_s_empty_arr:             .asciz "[]"
dw_s_arr_open_nl:           .asciz "[\n"
dw_s_obj_open_nl:           .asciz "{\n"
dw_s_comma_sp:              .asciz ", "
dw_s_comma_nl:              .asciz ",\n"
dw_s_semi_sp:               .asciz "; "
dw_s_sp_lparen:             .asciz " ("
dw_s_rparen_nl:             .asciz ")\n"
dw_s_dot_nl:                .asciz ".\n"
dw_s_ind2:                  .asciz "  "
dw_s_ind4:                  .asciz "    "
dw_s_ind6:                  .asciz "      "
dw_s_nl_ind2_rb:            .asciz "\n  ]"
dw_s_nl_ind4_rb:            .asciz "\n    ]"
dw_s_nl_rbrace_nl:          .asciz "\n}\n"
dw_s_c_and_m:               .asciz ", and "
dw_s_more:                  .asciz " more"

dw_suf_empty:               .asciz ""
dw_suf_wal:                 .asciz "-wal"
dw_suf_shm:                 .asciz "-shm"
dw_suf_journal:             .asciz "-journal"

// Canonical 18 table names
dw_ct_00: .asciz "blocked_issues_cache"
dw_ct_01: .asciz "capacity_exemption_history"
dw_ct_02: .asciz "capacity_exemptions"
dw_ct_03: .asciz "capacity_occupancy"
dw_ct_04: .asciz "child_counters"
dw_ct_05: .asciz "close_metadata"
dw_ct_06: .asciz "comments"
dw_ct_07: .asciz "config"
dw_ct_08: .asciz "dependencies"
dw_ct_09: .asciz "dirty_issues"
dw_ct_10: .asciz "events"
dw_ct_11: .asciz "export_hashes"
dw_ct_12: .asciz "gate_result_history"
dw_ct_13: .asciz "gate_results"
dw_ct_14: .asciz "issues"
dw_ct_15: .asciz "labels"
dw_ct_16: .asciz "metadata"
dw_ct_17: .asciz "sqlite_sequence"

// Migrate-schema plan strings
TEXT_LIT dw_s_plan_note_nl, "database already has the current canonical schema; no migration is needed\n"
dw_s_plan_j1:               .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.plan.v1\",\n  \"eligible\": false,\n  \"database_path\": "
dw_s_plan_j2:               .asciz ",\n  \"from_version\": 19,\n  \"to_version\": 19,\n  \"raw_witness\": {\n    \"components\": [\n"
dw_s_plan_rc1:              .asciz "      {\n        \"suffix\": "
dw_s_plan_rc2:              .asciz ",\n        \"present\": "
dw_s_plan_rc_abs:           .asciz "false,\n        \"length\": null,\n        \"sha256\": null,\n        \"unix_mode\": null\n      }"
dw_s_plan_rc_len:           .asciz "true,\n        \"length\": "
dw_s_plan_rc_sha:           .asciz ",\n        \"sha256\": "
dw_s_plan_rc_mode:          .asciz ",\n        \"unix_mode\": "
dw_s_plan_rc_end:           .asciz "\n      }"
dw_s_plan_j3:               .asciz "\n    ]\n  },\n  \"logical_witness\": {\n    \"user_version\": 19,\n    \"integrity_check\": \"ok\",\n    \"schema_sha256\": "
dw_s_plan_j4:               .asciz ",\n    \"contents_sha256\": "
dw_s_plan_j5:               .asciz ",\n    \"tables\": [\n"
dw_s_plan_tw1:              .asciz "      {\n        \"name\": "
dw_s_plan_tw2:              .asciz ",\n        \"row_count\": "
dw_s_plan_tw3:              .asciz ",\n        \"rows_sha256\": "
dw_s_plan_j6:               .asciz "\n    ]\n  },\n  \"forecast\": null,\n  \"plan_token\": null,\n  \"apply_command\": null,\n  \"note\": \"database already has the current canonical schema; no migration is needed\"\n}\n"

dw_s_unsup_ver1:            .asciz "reviewed schema migration is available only from source schemas 13, 14, 15, 16, 17, and 18 to 19; observed unsupported source version "
dw_s_unsup_ver2:            .asciz ". Run `br doctor migrate-schema heal` instead: it rebuilds this database from issues.jsonl, keeps database-only issues, and retains the old database as a backup"
dw_s_v13_req1:              .asciz "Internal error: reviewed "
dw_s_v13_req2:              .asciz "->19 migration requires table "
dw_s_v13_req3:              .asciz ", but it is absent"
dw_s_v13_bad_deps:          .asciz "Configuration error: reviewed schema migration refused: unsupported historical shape for core table dependencies; its columns, constraints, or operator indexes require an explicit data/schema decision. Preserve the source database and resolve that table before planning again; no migration token was issued"

// Heal strings
TEXT_LIT dw_s_heal_nn_json, "{\n  \"heal_needed\": false,\n  \"schema_version\": 19\n}\n"
TEXT_LIT dw_s_heal_nn_text, "Database is not on an older schema; nothing to heal.\n"
dw_s_mal_1:                 .asciz "database disk image is malformed: index `"
dw_s_mal_2:                 .asciz "` refers to missing ordinary table `"
dw_s_orph_lbl:              .asciz " labels row(s)"
dw_s_orph_dep:              .asciz " dependencies row(s)"
dw_s_orph_cmt:              .asciz " comments row(s)"
dw_s_h_rest_none:           .asciz "No recoverable database-only issues were found to re-add"
dw_s_h_rest_1:              .asciz " recoverable database-only issue(s) ("
dw_s_h_rest_2:              .asciz ") will still be re-added as unflushed changes, including with --discard-db-only"
dw_s_h_unp1:                .asciz "Configuration error: cannot certify a schema-heal rebuild: "
dw_s_h_unp2:                .asciz "; the rebuild was not started"
dw_s_h_unr1:                .asciz "Configuration error: schema-heal rebuild refused: unreadable database-only payloads cannot be restored ("
dw_s_h_unr2:                .asciz "). The rebuild was not started. Repair the original payloads first; `br doctor migrate-schema heal --discard-db-only` is an explicit choice to keep unreadable payloads and orphan relations only in the retained backup, not in the rebuilt tracker. "
dw_s_h_orp1:                .asciz "Configuration error: schema-heal rebuild refused: the database holds relation rows without an owning issue ("
dw_s_h_orp2:                .asciz "), which a rebuild from issues.jsonl cannot carry. The rebuild was not started. `br doctor migrate-schema heal --discard-db-only` is an explicit choice to keep them only in the retained backup, not in the rebuilt tracker. "
dw_s_h_rev1:                .asciz "reviewed in-place migration "
dw_s_h_rev2:                .asciz " -> 19 (subject to the reviewed migration's schema, integrity and raw-row preservation checks; recovery bundle and undo command retained)"
dw_s_h_ref_act:             .asciz "refuse rebuild: "
dw_s_h_reb_act1:            .asciz "rebuild schema "
dw_s_h_reb_act2:            .asciz " -> 19 from issues.jsonl, old database family moved to .beads/.br_recovery"
dw_s_h_reb_t1:              .asciz "; re-add "
dw_s_h_reb_t2:              .asciz " database-only issue(s) as unflushed changes"
dw_s_h_reb_t3:              .asciz " unreadable or superseded database-only issue(s) kept only in the backup"
dw_s_h_reb_t4:              .asciz " without an owning issue kept only in the backup"
dw_s_hj_tbl:                .asciz "  \"table\": "
dw_s_hj_rows:               .asciz "  \"rows\": "

dw_s_hdae_j1:               .asciz "{\n  \"dry_run\": true,\n  \"audit\": null,\n  \"audit_error\": "
dw_s_hdae_j2:               .asciz ",\n  \"from_version\": "
dw_s_hdae_j3:               .asciz ",\n  \"to_version\": 19,\n  \"automatic_heal_allowed\": true,\n  \"automatic_rebuild_allowed\": false,\n  \"planned_action\": "
dw_s_hdae_j4:               .asciz ",\n  \"note\": \"No migration was run. The JSONL rebuild audit failed; a reviewed migration can still be attempted without it. Rebuilding remains refused until a fresh audit proves it safe. Use `br doctor migrate-schema plan` to inspect the migration's own checks.\"\n}\n"
dw_s_hdae_t1:               .asciz "JSONL rebuild audit failed: "
dw_s_hdae_t2:               .asciz "\nHeal would attempt: "
dw_s_hdae_t3:               .asciz ".\nNo migration was run. The JSONL rebuild audit failed; a reviewed migration can still be attempted without it. Rebuilding remains refused until a fresh audit proves it safe. Use `br doctor migrate-schema plan` to inspect the migration's own checks.\n"

dw_s_hdry_j1:               .asciz "{\n  \"dry_run\": true,\n  \"audit\": {\n    \"from_version\": "
dw_s_hdry_j2:               .asciz ",\n    \"to_version\": 19,\n    \"db_issue_count\": "
dw_s_hdry_j3:               .asciz ",\n    \"jsonl_issue_count\": "
dw_s_hdry_j4:               .asciz ",\n    \"db_only\": "
dw_s_hdry_do1:              .asciz "      {\n        \"id\": "
dw_s_hdry_do2:              .asciz ",\n        \"reason\": "
dw_s_hdry_do3:              .asciz ",\n        \"restorable\": "
dw_s_hdry_j5:               .asciz ",\n    \"orphan_relations\": "
dw_s_hdry_j6:               .asciz ",\n    \"unprovable\": "
dw_s_hdry_j7:               .asciz "\n  },\n  \"automatic_heal_allowed\": "
dw_s_hdry_j8:               .asciz ",\n  \"automatic_rebuild_allowed\": "
dw_s_hdry_j9:               .asciz ",\n  \"planned_action\": "

dw_s_hdry_t1:               .asciz "Database schema "
dw_s_hdry_t2:               .asciz " (this br uses 19); "
dw_s_hdry_t3:               .asciz " issue(s) in the database, "
dw_s_hdry_t4:               .asciz " in the JSONL.\n"
dw_s_hdry_t_unp:            .asciz "Audit incomplete: "
dw_s_hdry_t_orp:            .asciz "Relation rows without an owning issue: "
dw_s_hdry_t_clean:          .asciz "Nothing exists only in the database; ordinary commands heal it automatically.\n"
dw_s_hdry_t_noiss_orp:      .asciz "No issue exists only in the database, but a rebuild would drop those relation rows, so ordinary commands refuse.\n"
dw_s_hdry_t_dbonly:         .asciz " issue(s) exist only in the database:\n"
dw_s_hdry_t_act:            .asciz "Heal would: "
dw_s_hdry_t_revnote:        .asciz "The reviewed migration is attempted before this JSONL audit. If it fails, automatic rebuilding is allowed only when that audit is clean and no orphan relations would be lost.\n"

dw_s_h_nojl1:               .asciz "cannot heal the schema-"
dw_s_h_nojl2:               .asciz " database: there is no issues.jsonl to rebuild from and "
dw_s_h_nojl_fb:             .asciz "the reviewed migration did not complete ("
dw_s_h_nojl_norev:          .asciz "no reviewed migration exists for schema "
dw_s_h_nojl3:               .asciz ". Export it with the br release that wrote it (`br sync --flush-only`), then rerun `br doctor migrate-schema heal`"

dw_s_hliv_j1:               .asciz "{\n  \"from_version\": "
dw_s_hliv_j2:               .asciz ",\n  \"to_version\": 19,\n  \"action\": \"rebuilt\",\n  \"backup\": "
dw_s_hliv_j3:               .asciz ",\n  \"restored_db_only\": "
dw_s_hliv_j4:               .asciz ",\n  \"backup_only_db_only\": "
dw_s_hliv_j_orp:            .asciz ",\n  \"backup_only_orphan_relations\": "
dw_s_hliv_j_fb:             .asciz ",\n  \"migration_fallback_reason\": "
dw_s_hliv_t1:               .asciz "tracker database was on schema "
dw_s_hliv_t2:               .asciz " (this br uses 19); rebuilt it from the JSONL \342\200\224 backup at "
dw_s_hliv_t_readded:        .asciz "; re-added "
dw_s_hliv_t_bak:            .asciz " database-only issue(s) not restored; kept only in the backup"
dw_s_hliv_t_orp:            .asciz " relation row(s) without an owning issue kept only in the backup"
dw_s_hliv_t_fb1:            .asciz "(reviewed migration was not possible: "
dw_s_hliv_t_readd:          .asciz "  re-added "
dw_s_hliv_t_kept:           .asciz "  kept only in backup: "
dw_s_hliv_t_foot:           .asciz "Run `br sync --flush-only` to export the re-added issues.\n"

dw_dbr_k0: .asciz "absent_from_jsonl"
dw_dbr_k1: .asciz "unflushed_edit"
dw_dbr_k2: .asciz "newer_than_jsonl"
dw_dbr_k3: .asciz "unreadable"
dw_dbr_d0: .asciz "absent from JSONL"
dw_dbr_d1: .asciz "unflushed edit"
dw_dbr_d2: .asciz "newer than JSONL"
dw_dbr_d3: .asciz "unreadable row"

// Apply & Recover & Undo strings
TEXT_LIT dw_s_apply_notok,  "schema migration apply requires a non-empty --plan-token"
TEXT_LIT dw_s_apply_v19,    "schema migration apply refused because no migration is currently eligible"
TEXT_LIT dw_s_rec_wal_frames, "engine recovery refused before opening: WAL contains frames that may hold committed, uncheckpointed changes; close other database readers/writers and have the owning SQLite engine complete a truncating checkpoint before retrying; do not delete or replace the WAL or rebuild this database from JSONL"
dw_s_rec_sm_mid:            .asciz "/.br_recovery/schema-migrations/"
dw_s_z_dash:                .asciz "Z-"
dw_s_rec_before_tail:       .asciz "-0/recovery-before"
dw_s_rec_wrap:              .asciz "engine recovery failed at private-recovery; complete pre-state retained at "
TEXT_LIT dw_s_colon_int,    ": Internal error: "
TEXT_LIT dw_s_rec_inner,    "engine admission recovery changed protected database component \"-wal\"; retained the complete pre-state and recovery evidence"
dw_ec_internal:             .asciz "INTERNAL_ERROR"
dw_ek_message:              .asciz "message"
dw_ek_wrapper_ctx:          .asciz "wrapper_context"

dw_s_rec_sm_rel:            .asciz ".br_recovery/schema-migrations"
dw_s_undone_json:           .asciz "undone.json"
dw_s_applied_json:          .asciz "applied.json"
dw_s_msu_badid:             .asciz "invalid schema migration run id "
dw_s_msu_noart:             .asciz "schema migration artifact does not exist: "
dw_s_at_line:               .asciz " at line "
dw_s_column:                .asciz " column "
dw_s_miss_fld1:             .asciz "missing field `"
dw_s_miss_fld2:             .asciz "` at line "

dw_mf_00: .asciz "schema_version"
dw_mf_01: .asciz "run_id"
dw_mf_02: .asciz "database_path"
dw_mf_03: .asciz "plan_token"
dw_mf_04: .asciz "prepared_receipt_sha256"
dw_mf_05: .asciz "marked_at"
dw_mf_06: .asciz "forecast"
dw_mf_07: .asciz "effects"
dw_mf_08: .asciz "raw_before"
dw_mf_09: .asciz "logical_before"
dw_mf_10: .asciz "attested"
dw_mf_11: .asciz "attestation_errors"
dw_mf_12: .asciz "undo_command"

RELRO
.p2align 3
dw_req_tbls:
    .quad dw_s_issues, dw_s_dirty_issues, dw_s_export_hashes, 0

dw_raw_sfxs:
    .quad dw_suf_empty, dw_suf_wal, dw_suf_shm, dw_suf_journal

dw_canon_tbls:
    .quad dw_ct_00, 3,  0
    .quad dw_ct_01, 10, 1
    .quad dw_ct_02, 11, 0
    .quad dw_ct_03, 6,  0
    .quad dw_ct_04, 2,  0
    .quad dw_ct_05, 8,  0
    .quad dw_ct_06, 5,  1
    .quad dw_ct_07, 2,  0
    .quad dw_ct_08, 7,  0
    .quad dw_ct_09, 2,  0
    .quad dw_ct_10, 11, 1
    .quad dw_ct_11, 3,  0
    .quad dw_ct_12, 11, 1
    .quad dw_ct_13, 7,  0
    .quad dw_ct_14, 39, 0
    .quad dw_ct_15, 2,  0
    .quad dw_ct_16, 2,  0
    .quad dw_ct_17, 2,  0
    .quad 0, 0, 0

dw_dbr_keys:
    .quad dw_dbr_k0, dw_dbr_k1, dw_dbr_k2, dw_dbr_k3

dw_dbr_descs:
    .quad dw_dbr_d0, dw_dbr_d1, dw_dbr_d2, dw_dbr_d3

dw_msu_req_fields:
    .quad dw_mf_00, dw_mf_01, dw_mf_02, dw_mf_03, dw_mf_04, dw_mf_05, dw_mf_06
    .quad dw_mf_07, dw_mf_08, dw_mf_09, dw_mf_10, dw_mf_11, dw_mf_12, 0

NOTE_STACK
