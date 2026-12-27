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
#include "page.h"
#include "hold.h"

#define S_IFMT          0170000
#define S_IFDIR         0040000
#define S_IFREG         0100000
#define S_IFLNK         0120000
#define E_NOENT         2

// PRESERV_RPT (128 bytes; matches cmd_doctor.S)
#define PRPT_JSON_P     0
#define PRPT_JSON_N     8
#define PRPT_MK_PTR     16
#define PRPT_MK_LEN     24
#define PRPT_MK_CAP     32
#define PRPT_DW_PTR     40
#define PRPT_DW_LEN     48
#define PRPT_DW_CAP     56
#define PRPT_HW_PTR     64
#define PRPT_HW_LEN     72
#define PRPT_HW_CAP     80
#define PRPT_ART_CNT    88
#define PRPT_NO_DB      96
#define PRPT_OTHER_ERR  104
#define PRPT_SIZE       128

// FP_MISMATCH (48 bytes)
#define FPM_ART_P       0
#define FPM_ART_N       8
#define FPM_FP_P        16
#define FPM_FP_N        24
#define FPM_RSN_P       32
#define FPM_RSN_N       40
#define FPM_SIZE        48

// UNDO_STEP (64 bytes)
#define US_PATH_P       0
#define US_PATH_N       8
#define US_OP_P         16
#define US_OP_N         24
#define US_ST_P         32
#define US_ST_N         40
#define US_BAK_P        48
#define US_BAK_N        56
#define US_SIZE         64

// STORED_ACTION (128 bytes)
#define SA_PATH_P       0
#define SA_PATH_N       8
#define SA_OP_P         16
#define SA_OP_N         24
#define SA_BHASH_P      32
#define SA_BHASH_N      40
#define SA_BPATH_P      48
#define SA_BPATH_N      56
#define SA_RTO_P        64
#define SA_RTO_N        72
#define SA_SNAPS_PTR    80
#define SA_SNAPS_LEN    88
#define SA_SNAPS_CAP    96
#define SA_SHAS_PTR     104
#define SA_SHAS_LEN     112
#define SA_SHAS_CAP     120
#define SA_SIZE         128

// Index spec Takes enum (for --repair-indexes live REINDEX)
#define TAKES_ALL       0
#define TAKES_KNOWN     1
#define TAKES_SAID      2
#define TAKES_ONE       3
#define TAKES_BLOCKING  4
#define TAKES_ACTIVE    5
#define TAKES_OPEN      6
#define TAKES_TOMBSTONE 7
#define COL_ROWID       255

#define JV_ARRAY        6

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
// SECTION 8: Shared Mutation Prelude, WP1 Refuse Gates & `doctor --repair/--fix`
// ============================================================================

// dw_ends_with_c(x0=p, x1=n, x2=suf_cstr) -> 1 or 0
dw_ends_with_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl dw_c_len
    cmp x20, x0
    b.lo 9f
    sub x9, x20, x0
    add x1, x19, x9
    mov x2, x0
    mov x0, x1
    mov x1, x21
    bl SYM(k_equal)
    b 99f
9:  mov x0, #0
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_starts_with(x0=p, x1=n, x2=pfx_p, x3=pfx_n) -> 1 or 0
dw_starts_with:
    cmp x1, x3
    b.lo 9f
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// dw_stat_is_dir(x0=cpath) -> 1 if stat succeeds and S_ISDIR, else 0
dw_stat_is_dir:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    cset x0, eq
    b 99f
9:  mov x0, #0
99: ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// dw_lstat(x0=cpath, x1=stat_buf) -> 0 or -errno
dw_lstat:
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    b SYM(sys_statat)

// dw_parent_dir(x0=const STR* path, x1=STR* out) -> 1 if has parent, 0 if none (sets out to path or "")
// Arena NUL-terminated parent directory (matches Path::parent).
dw_parent_dir:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0]
    mov x21, x1
    // Strip trailing '/' (unless path is "/")
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.ne 2f
    mov x20, x9
    b 1b
2:  // Find last '/'
    mov x9, x20
3:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.ne 3b
    // Parent len = x9 (or 1 if x9 == 0 meaning root "/")
    cmp x9, #0
    mov x10, #1
    csel x20, x10, x9, eq
    add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
    mov x1, x19
    mov x2, x20
    bl dw_memcpy
    mov x0, #1
    b 99f
9:  stp xzr, xzr, [x21]
    mov x0, #0
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_file_name(x0=const STR* path, x1=STR* out) -> 1 if has basename, 0 else
dw_file_name:
    ldp x9, x10, [x0]
1:  cbz x10, 9f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #'/'
    b.ne 2f
    mov x10, x11
    b 1b
2:  mov x11, x10
3:  cbz x11, 4f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    cmp w13, #'/'
    b.eq 4f
    mov x11, x12
    b 3b
4:  add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [x1]
    mov x0, #1
    ret
9:  stp xzr, xzr, [x1]
    mov x0, #0
    ret

// dw_list_dir(x0=dir_cpath, x1=DVEC* out_strs) -> 0 on success, or -errno
// Appends arena NUL-terminated STR entry names (excluding "." and "..") to out_strs.
dw_list_dir:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1                     // out DVEC*
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0                     // dir_fd
    mov x0, #8192
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
1:  mov x0, x20
    mov x1, x21
    mov x2, #8192
    bl SYM(sys_entries)
    tbnz x0, #63, 8f
    cbz x0, 7f
    mov x22, x21                    // cur
    add x23, x21, x0                // end
2:  cmp x22, x23
    b.hs 1b
    ldrh w24, [x22, #DE_LENGTH]
    cbz w24, 1b
    add x25, x22, #DE_NAME          // cstr name
    ldrb w9, [x25]
    cmp w9, #'.'
    b.ne 3f
    ldrb w10, [x25, #1]
    cbz w10, 4f
    cmp w10, #'.'
    b.ne 3f
    ldrb w10, [x25, #2]
    cbz w10, 4f
3:  mov x0, x25
    bl dw_c_len
    mov x26, x0                     // name_len
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x1, x25
    mov x2, x26
    stp x0, x26, [sp, #-16]!
    bl dw_memcpy
    mov x0, x19
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp], #16
    stp x9, x10, [x0]
4:  add x22, x22, x24
    b 2b
7:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 9f
8:  mov x25, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x25
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_has_path_traversal(x0=p, x1=n) -> cstr ("absolute", "path_traversal", or 0)
dw_has_path_traversal:
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.ne 1f
    ADDR x0, dw_s_absolute
    ret
1:  mov x9, #0                      // seg start
    mov x10, #0                     // i
2:  cmp x10, x1
    b.hs 3f
    ldrb w11, [x0, x10]
    cmp w11, #'/'
    b.eq 3f
    add x10, x10, #1
    b 2b
3:  sub x12, x10, x9
    cmp x12, #2
    b.ne 4f
    ldrb w13, [x0, x9]
    cmp w13, #'.'
    b.ne 4f
    add x14, x9, #1
    ldrb w13, [x0, x14]
    cmp w13, #'.'
    b.ne 4f
    ADDR x0, dw_s_path_trav
    ret
4:  cmp x10, x1
    b.hs 9f
    add x10, x10, #1
    mov x9, x10
    b 2b
9:  mov x0, #0
    ret

// dw_path_starts_with(x0=p, x1=n, x2=pfx_p, x3=pfx_n) -> 1 if Path(p).starts_with(Path(pfx)), else 0
dw_path_starts_with:
    // Strip trailing '/' from pfx (except "/")
1:  cmp x3, #1
    b.ls 2f
    sub x9, x3, #1
    ldrb w10, [x2, x9]
    cmp w10, #'/'
    b.ne 2f
    mov x3, x9
    b 1b
2:  cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    // Compare first x3 bytes
    mov x9, #0
3:  cmp x9, x3
    b.hs 4f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 9f
    add x9, x9, #1
    b 3b
4:  cmp x1, x3
    b.eq 8f
    // If pfx ended with '/' (i.e. "/"), ok; else p[x3] must be '/'
    sub x9, x3, #1
    ldrb w10, [x2, x9]
    cmp w10, #'/'
    b.eq 8f
    ldrb w10, [x0, x3]
    cmp w10, #'/'
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// dw_recovery_dir_for_db(x0=const STR* beads_dir, x1=const STR* db_path, x2=STR* out)
// If db_path's parent is beads_dir (or standard), returns beads_dir/.br_recovery, else parent(db_path)/.br_recovery.
dw_recovery_dir_for_db:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] parent STR
    mov x19, x0                     // beads_dir
    mov x20, x2                     // out
    mov x0, x1                      // db_path
    add x1, sp, #32
    bl dw_parent_dir
    cbz x0, 1f
    add x0, sp, #32
    ADDR x1, dw_s_br_recovery
    mov x2, x20
    bl dw_join_c
    b 9f
1:  mov x0, x19
    ADDR x1, dw_s_br_recovery
    mov x2, x20
    bl dw_join_c
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_yaml_scan_err(x0=p, x1=n, x2=STR* err_out) -> 1 if diagnostic produced, 0 else
// Exact port of beads_rattle jsonlerr.rt YAML flow/mapping scanner.
dw_yaml_scan_err:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] SBUF
    mov x19, x2                     // err_out
    stp xzr, xzr, [x19]
    mov x9, #0                      // i
    mov x10, #1                     // line
    mov x11, #1                     // col
    mov w12, #0                     // in_comment
    mov w13, #0                     // in_single
    mov w14, #0                     // in_double
    mov x15, #0                     // flow_depth
    mov w20, #0                     // saw_colon_on_line
    mov w21, #1                     // prev_ws
1:  cmp x9, x1
    b.hs 50f
    ldrb w22, [x0, x9]
    cbz w12, 2f
    // in_comment
    cmp w22, #10
    b.ne 11f
    mov w12, #0
    add x10, x10, #1
    mov x11, #1
    mov w20, #0
    mov w21, #1
    add x9, x9, #1
    b 1b
11: add x11, x11, #1
    add x9, x9, #1
    b 1b
2:  cbz w13, 3f
    // in_single
    cmp w22, #'\''
    b.ne 21f
    mov w13, #0
21: cmp w22, #10
    b.ne 22f
    add x10, x10, #1
    mov x11, #1
    mov w20, #0
    mov w21, #1
    add x9, x9, #1
    b 1b
22: add x11, x11, #1
    mov w21, #0
    add x9, x9, #1
    b 1b
3:  cbz w14, 4f
    // in_double
    cmp w22, #'\\'
    b.ne 32f
    add x3, x9, #1
    cmp x3, x1
    b.hs 32f
    ldrb w4, [x0, x3]
    cmp w4, #10
    b.ne 31f
    add x10, x10, #1
    mov x11, #1
    b 315f
31: add x11, x11, #2
315: add x9, x9, #2
    b 1b
32: cmp w22, #'"'
    b.ne 33f
    mov w14, #0
33: cmp w22, #10
    b.ne 34f
    add x10, x10, #1
    mov x11, #1
    mov w20, #0
    mov w21, #1
    add x9, x9, #1
    b 1b
34: add x11, x11, #1
    mov w21, #0
    add x9, x9, #1
    b 1b

4:  cmp w22, #10
    b.ne 5f
    add x10, x10, #1
    mov x11, #1
    mov w20, #0
    mov w21, #1
    add x9, x9, #1
    b 1b
5:  cmp w22, #'#'
    b.ne 6f
    cbz w21, 6f
    mov w12, #1
    add x11, x11, #1
    add x9, x9, #1
    b 1b
6:  cmp w22, #'\''
    b.ne 7f
    mov w13, #1
    mov w21, #0
    add x11, x11, #1
    add x9, x9, #1
    b 1b
7:  cmp w22, #'"'
    b.ne 8f
    mov w14, #1
    mov w21, #0
    add x11, x11, #1
    add x9, x9, #1
    b 1b
8:  cmp w22, #'['
    b.eq 81f
    cmp w22, #'{'
    b.ne 9f
81: add x15, x15, #1
    mov w21, #0
    add x11, x11, #1
    add x9, x9, #1
    b 1b
9:  cmp w22, #']'
    b.eq 91f
    cmp w22, #'}'
    b.ne 10f
91: cbz x15, 92f
    sub x15, x15, #1
92: mov w21, #0
    add x11, x11, #1
    add x9, x9, #1
    b 1b
10: cmp w22, #':'
    b.ne 15f
    cbnz x15, 15f
    add x3, x9, #1
    cmp x3, x1
    b.hs 101f
    ldrb w4, [x0, x3]
    cmp w4, #32
    b.eq 101f
    cmp w4, #9
    b.eq 101f
    cmp w4, #13
    b.eq 101f
    cmp w4, #10
    b.ne 105f
101:
    cbnz w20, 60f                   // duplicate colon -> mapping values error!
    mov w20, #1
105:
    mov w21, #0
    add x11, x11, #1
    add x9, x9, #1
    b 1b
15: mov w21, #0
    cmp w22, #32
    b.eq 151f
    cmp w22, #9
    b.eq 151f
    cmp w22, #13
    b.ne 152f
151: mov w21, #1
152: add x11, x11, #1
    add x9, x9, #1
    b 1b

50: cbz x15, 90f
    // flow_depth > 0 -> "did not find expected node content at line L column C, while parsing a flow node"
    mov x20, x10
    mov x21, x11
    add x0, sp, #48
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_yaml_flow1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_column
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_yaml_flow2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x19
    bl dw_sb_to_str
    mov x0, #1
    b 99f

60: // duplicate colon -> "mapping values are not allowed in this context at line L column C"
    mov x20, x10
    mov x21, x11
    add x0, sp, #48
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_yaml_map1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_column
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    mov x1, x19
    bl dw_sb_to_str
    mov x0, #1
    b 99f

90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_emit_bad_cfg_or_meta(x0=STR* beads_dir, x1=is_json, x2=STR* cfg_err_or_0, x3=STR* meta_err_or_0)
// Emits br's exact 3-check resolve_paths-failed JSON report (exit 1, zero locks touched), or NOT_MINE.
dw_emit_bad_cfg_or_meta:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   cfg_path STR
    // [sp, #80..95]   meta_path STR
    // [sp, #96..111]  cfg_bytes STR
    // [sp, #112..135] SBUF
    // [sp, #136..151] tmp STR
    mov x19, x0                     // beads_dir
    mov x20, x2                     // cfg_err_or_0
    mov x21, x3                     // meta_err_or_0
    cbz x1, 97f                     // only JSON mode

    mov x0, x19
    ADDR x1, dw_s_config_yaml
    add x2, sp, #64
    bl dw_join_c
    mov x0, x19
    ADDR x1, dw_s_metadata_json
    add x2, sp, #80
    bl dw_join_c

    // If cfg_err == 0: check config.yaml exists and map its byte count
    mov x22, #0                     // cfg_present
    mov x23, #0                     // cfg_nbytes
    cbnz x20, 1f
    ldr x0, [sp, #64]
    bl dw_stat_exists
    cbz x0, 1f
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 97f
    mov x22, #1
    ldr x23, [sp, #104]

1:  // If meta_err == 0: metadata.json must be absent (else NOT_MINE to avoid guessing drift)
    cbnz x21, 2f
    ldr x0, [sp, #80]
    bl dw_stat_exists
    cbnz x0, 97f

2:  add x0, sp, #112
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_open
    bl SYM(doc_sb_put_c)

    // Check 1: config.yaml
    cbz x20, 10f
    // Malformed config.yaml
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad1
    bl SYM(doc_sb_put_c)
    // message = "config.yaml is malformed YAML: <err>. Operator must fix manually; doctor never auto-rewrites config."
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_m1
    bl SYM(doc_sb_put_c)
    // Use doc_sb_jstr on full constructed message? Easier: build message in temporary? Or escape inside string!
    // Wait: cfg_err has only ASCII/alnum/spaces/commas, no quotes/backslashes, still quote properly!
    // Build full message in arena via small second SBUF? Let's write cleanly using out_quoted? No, use stack SBUF at [sp,#160..183]!
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_cfg_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_cfg_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    add x1, sp, #136
    bl dw_sb_to_str
    // Oops: undo the dw_s_bcm_cfg_m1 we put into [sp,#112] above -> don't put it there!
    b 12f
10: cbz x22, 11f
    // Clean config.yaml (x23 bytes)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_ok2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_ok3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_ok4
    bl SYM(doc_sb_put_c)
    b 20f
11: add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_abs
    bl SYM(doc_sb_put_c)
    b 20f
12: // Rebuild [sp,#112] from scratch cleanly for cfg_err != 0
    add x0, sp, #112
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad4
    bl SYM(doc_sb_put_c)
    // recommended_fix = "Open <cfg_path> in an editor and fix the YAML; see the parse_error field for the precise location."
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_open_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_cfg_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    add x1, sp, #136
    bl dw_sb_to_str
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_ok4
    bl SYM(doc_sb_put_c)

20: // Check 2: metadata.json
    cbnz x21, 21f
    add x0, sp, #112
    ADDR x1, dw_s_bcm_meta_abs
    bl SYM(doc_sb_put_c)
    b 30f
21: // Malformed metadata.json
    add x0, sp, #112
    ADDR x1, dw_s_bcm_meta_bad1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_meta_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    add x1, sp, #136
    bl dw_sb_to_str
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_meta_bad2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_meta_bad3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_cfg_bad4
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_open_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    ADDR x1, dw_s_bcm_meta_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    add x1, sp, #136
    bl dw_sb_to_str
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_meta_tail
    bl SYM(doc_sb_put_c)

30: // Check 3: metadata error
    add x0, sp, #112
    ADDR x1, dw_s_bcm_chk3_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    cbz x20, 31f
    ADDR x1, dw_s_bcm_err_yaml
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    b 32f
31: ADDR x1, dw_s_bcm_err_json
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
32: add x0, sp, #160
    add x1, sp, #136
    bl dw_sb_to_str
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_bcm_chk3_2
    bl SYM(doc_sb_put_c)

    ldp x0, x1, [sp, #(112 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #1
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// dw_emit_concurrency_lost(x0=STR* beads_dir, x1=op_cstr, x2=STR* detail, x3=is_json) -> 5
dw_emit_concurrency_lost:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   lock_path STR
    // [sp, #64..79]   msg STR
    // [sp, #80..103]  SBUF
    mov x19, x1                     // op_cstr
    mov x20, x2                     // detail STR*
    mov x21, x3                     // is_json
    ADDR x1, dw_s_write_lock
    add x2, sp, #48
    bl dw_join_c

    // msg = "Refusing <op>: workspace write lock at <lock_path> is held by another process"
    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_refusing_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x19
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ADDR x1, dw_s_cl_mid1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    ADDR x1, dw_s_cl_mid2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #64
    bl dw_sb_to_str

    cbz x21, 10f
    // Pretty JSON on stdout
    add x0, sp, #80
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_cl_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_cl_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_cl_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_nl_rbrace_nl
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #5
    b 99f

10: // Text on stderr via out_as_note
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ADDR x0, dw_s_cl_txt_mid
    mov x1, #dw_s_cl_txt_mid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    ADDR x0, dw_s_nl_one
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_as_note)
    mov x0, #5
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// dw_prepare_doctor_mutation(x0=op_cstr, x1=is_json, x2=is_quiet, x3=cli_db_or_0, x4=DW_PREP* out)
// Read-only workspace discovery, config/meta check, startup lock precheck (touches NOTHING on disk!).
// Returns 0 on success (out filled), NOT_MINE (-1) if unhandled, or exit status >=1 after emitting output.
dw_prepare_doctor_mutation:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..127]  DOC_WS (64B)
    // [sp, #128..191] META_INFO (64B)
    // [sp, #192..207] tmp STR
    // [sp, #208..223] detail/err STR
    // [sp, #224..231] existed u64
    // [sp, #232..247] mapped STR
    // [sp, #248..271] JSONV (24B)
    // [sp, #272..303] JSONV_ERR (32B)
    mov x19, x0                     // op_cstr
    mov x20, x1                     // is_json
    mov x21, x2                     // is_quiet
    mov x22, x3                     // cli_db_or_0
    mov x23, x4                     // DW_PREP *out

    mov x0, x23
    mov x1, #DWP_SIZE
    bl dw_memzero

    cbnz x22, 1f
    ADDR x0, dw_env_bd_db
    bl dw_env_nonempty
    cbnz x0, 97f
    ADDR x0, dw_env_bd_database
    bl dw_env_nonempty
    cbnz x0, 97f
    ADDR x0, dw_env_beads_db
    bl dw_env_nonempty
    cbnz x0, 97f

1:  mov x0, x22
    mov x1, #1
    add x2, sp, #64
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

    ldr x9, [sp, #(64 + DWS_FOUND)]
    cbnz x9, 2f
    // No workspace -> doc_render_no_workspace(is_json, is_quiet) -> exit 66
    mov x0, x20
    mov x1, x21
    bl SYM(doc_render_no_workspace)
    b 99f

2:  // Copy beads_dir -> DWP_SU + SU_DIR
    ldp x9, x10, [sp, #(64 + DWS_BD_P)]
    stp x9, x10, [x23, #(DWP_SU + SU_DIR)]
    // Reject redirect
    add x0, x23, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_redirect
    add x2, sp, #192
    bl dw_join_c
    ldr x0, [sp, #192]
    bl dw_stat_exists
    cbnz x0, 97f

    // Validate config.yaml
    add x0, x23, #(DWP_SU + SU_DIR)
    mov x1, #0
    cmp x22, #0
    cset x2, ne
    add x3, sp, #312
    bl SYM(doc_config_says_no_db)
    tbnz x0, #63, 21f
    b 3f
21: // config.yaml parse failed -> diagnose YAML error and emit 3-check JSON if is_json
    add x0, x23, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_config_yaml
    add x2, sp, #192
    bl dw_join_c
    ldr x0, [sp, #192]
    add x1, sp, #232
    bl SYM(file_map)
    cbnz x0, 97f
    ldp x0, x1, [sp, #232]
    add x2, sp, #208
    bl dw_yaml_scan_err
    cbz x0, 97f
    add x0, x23, #(DWP_SU + SU_DIR)
    mov x1, x20
    add x2, sp, #208
    mov x3, #0
    bl dw_emit_bad_cfg_or_meta
    b 99f

3:  // Validate metadata.json
    add x0, x23, #(DWP_SU + SU_DIR)
    add x1, sp, #128
    bl SYM(doc_read_metadata_json)
    cbz x0, 4f
    // metadata.json failed -> check JSON syntax error
    add x0, x23, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_metadata_json
    add x2, sp, #192
    bl dw_join_c
    ldr x0, [sp, #192]
    add x1, sp, #232
    bl SYM(file_map)
    cbnz x0, 97f
    ldp x0, x1, [sp, #232]
    add x2, sp, #248
    add x3, sp, #272
    bl SYM(jsonv_parse)
    cbz x0, 97f
    add x0, x23, #(DWP_SU + SU_DIR)
    mov x1, x20
    mov x2, #0
    add x3, sp, #(272 + JVE_MSG)
    bl dw_emit_bad_cfg_or_meta
    b 99f

4:  // Resolve db_name & db_path
    cbz x22, 5f
    ldr x9, [sp, #(64 + DWS_IS_STD)]
    cbz x9, 97f
    ldp x9, x10, [sp, #(64 + DWS_DB_P)]
    stp x9, x10, [x23, #(DWP_SU + SU_DB)]
    add x0, x23, #(DWP_SU + SU_DB)
    add x1, x23, #DWP_DBNAME
    bl dw_file_name
    cbnz x0, 6f
    ADDR x9, dw_s_beads_db
    mov x10, #8
    stp x9, x10, [x23, #DWP_DBNAME]
    b 6f
5:  ldp x9, x10, [sp, #(128 + MI_DB_P)]
    cbnz x9, 51f
    ADDR x9, dw_s_beads_db
    mov x10, #8
51: stp x9, x10, [x23, #DWP_DBNAME]
    ldp x0, x1, [x23, #(DWP_SU + SU_DIR)]
    mov x2, x9
    mov x3, x10
    add x4, x23, #(DWP_SU + SU_DB)
    bl dw_join_path

6:  // Resolve jsonl_path
    ldp x9, x10, [sp, #(128 + MI_JL_P)]
    cbnz x9, 61f
    ADDR x9, dw_s_issues_jsonl
    mov x10, #12
61: ldp x0, x1, [x23, #(DWP_SU + SU_DIR)]
    mov x2, x9
    mov x3, x10
    add x4, x23, #(DWP_SU + SU_JSONL)
    bl dw_join_path

    ldr x0, [x23, #(DWP_SU + SU_DB)]
    bl dw_stat_exists
    str x0, [x23, #DWP_DB_EXISTS]
    ldr x0, [x23, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    str w0, [x23, #(DWP_SU + SU_HAS_DB)]
    ldr x0, [x23, #(DWP_SU + SU_JSONL)]
    bl dw_stat_is_reg
    str w0, [x23, #(DWP_SU + SU_HAS_JSONL)]

    // Precheck startup locks (read-only!)
    add x0, x23, #(DWP_SU + SU_DIR)
    add x1, sp, #224
    add x2, sp, #208
    bl SYM(doc_precheck_startup_locks)
    cmn x0, #1
    b.eq 97f
    cbz x0, 80f
    // Startup lock refused -> emit concurrency_lost (exit 5, zero files created!)
    add x0, x23, #(DWP_SU + SU_DIR)
    mov x1, x19
    add x2, sp, #208
    mov x3, x20
    bl dw_emit_concurrency_lost
    b 99f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// dw_emit_refuse_envelope(x0=STR* message, x1=gate_cstr, x2=STR* evidence_inner) -> 4
dw_emit_refuse_envelope:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] SBUF, [sp, #72..87] action STR
    mov x19, x0                     // message
    mov x20, x1                     // gate_cstr
    mov x21, x2                     // evidence_inner

    add x0, sp, #48
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    bl dw_c_len
    mov x2, x0
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j4
    bl SYM(doc_sb_put_c)
    // "gate:<gate>" (plain ASCII)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j5
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, dw_s_ref_j6
    bl SYM(doc_sb_put_c)

    ldp x0, x1, [sp, #(48 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #4
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_emit_refuse_text(x0=op_cstr, x1=STR* reason, x2=gate_cstr) -> 4 (writes stderr via out_as_note)
dw_emit_refuse_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // op_cstr
    mov x20, x1                     // reason STR*
    mov x21, x2                     // gate_cstr
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, dw_s_err_refusing
    mov x1, #dw_s_err_refusing_len
    bl SYM(out_bytes)
    mov x0, x19
    bl dw_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(out_bytes)
    ADDR x0, dw_s_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    ADDR x0, dw_s_gate_eq
    mov x1, #dw_s_gate_eq_len
    bl SYM(out_bytes)
    mov x0, x21
    bl dw_c_len
    mov x1, x0
    mov x0, x21
    bl SYM(out_bytes)
    ADDR x0, dw_s_rparen_nl
    mov x1, #2
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_as_note)
    mov x0, #4
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_scan_fingerprints_dir(x0=STR* dir, x1=DVEC* out_mismatches) -> 0 ok, -1 error (NOT_MINE)
dw_scan_fingerprints_dir:
    sub sp, sp, #(336 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  entries DVEC
    // [sp, #104..119] child STR
    // [sp, #120..135] fp_bytes STR
    // [sp, #136..159] JSONV root (24B)
    // [sp, #160..191] JSONV_ERR (32B)
    // [sp, #192..207] target STR
    // [sp, #208..223] art_bytes STR
    // [sp, #224..247] SBUF
    // [sp, #248..263] tmp STR (reason / os_err)
    // [sp, #264..279] target_rel STR
    // [sp, #280..295] expected_sha STR
    // [sp, #336..]    stat buf
    mov x19, x0                     // dir STR*
    mov x20, x1                     // out DVEC*
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]

    ldr x0, [x19]
    add x1, sp, #80
    bl dw_list_dir
    cmn x0, #E_NOENT
    b.eq 80f
    tbnz x0, #63, 97f

    // Sort entry names deterministically
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    cmp x1, #2
    b.lo 1f
    bl SYM(strs_sort)

1:  ldp x21, x22, [sp, #(80 + WV_PTR)]
2:  cbz x22, 80f
    // child = join(dir, name)
    ldp x0, x1, [x19]
    ldp x2, x3, [x21]
    add x4, sp, #104
    bl dw_join_path

    // If child is a directory, recurse
    ldr x0, [sp, #104]
    bl dw_stat_is_dir
    cbz x0, 3f
    add x0, sp, #104
    mov x1, x20
    bl dw_scan_fingerprints_dir
    tbnz x0, #63, 97f
    b 39f

3:  // Check name ends with ".fingerprint.json"
    ldp x0, x1, [x21]
    ADDR x2, dw_s_fp_suf
    bl dw_ends_with_c
    cbz x0, 39f

    // Map & parse fingerprint JSON
    ldr x0, [sp, #104]
    add x1, sp, #120
    bl SYM(file_map)
    cbnz x0, 97f
    ldp x0, x1, [sp, #120]
    add x2, sp, #136
    add x3, sp, #160
    bl SYM(jsonv_parse)
    cbnz x0, 97f
    ldr x9, [sp, #(136 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 97f

    // artifact field
    add x0, sp, #136
    ADDR x1, dw_s_k_artifact
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 39f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 39f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [sp, #264]

    // Check path traversal on artifact
    mov x0, x9
    mov x1, x10
    bl dw_has_path_traversal
    cbz x0, 4f
    mov x0, x20
    mov x1, #FPM_SIZE
    bl dw_vec_push
    mov x23, x0
    ldp x9, x10, [sp, #264]
    stp x9, x10, [x23, #FPM_ART_P]
    ldp x9, x10, [sp, #104]
    stp x9, x10, [x23, #FPM_FP_P]
    ADDR x9, dw_s_fp_trav_rsn
    mov x10, #dw_s_fp_trav_rsn_len
    stp x9, x10, [x23, #FPM_RSN_P]
    b 39f

4:  // sha256 field (empty -> skip)
    add x0, sp, #136
    ADDR x1, dw_s_k_sha256
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 39f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 39f
    ldp x9, x10, [x0, #JV_A]
    cbz x10, 39f
    stp x9, x10, [sp, #280]

    // target = join(dir, target_rel)
    ldp x0, x1, [x19]
    ldp x2, x3, [sp, #264]
    add x4, sp, #192
    bl dw_join_path

    // lstat(target)
    ldr x0, [sp, #192]
    add x1, sp, #336
    bl dw_lstat
    tbz x0, #63, 5f
    // Could not inspect artifact
    add x1, sp, #248
    bl SYM(error_os)
    cbnz x0, 97f
    add x0, sp, #224
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_fp_insp_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #248]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #248
    bl dw_sb_to_str
    b 35f

5:  add x9, sp, #336
    DW_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 6f
    // Not a regular file (symlink, dir, etc.)
    ADDR x9, dw_s_fp_reg_rsn
    mov x10, #dw_s_fp_reg_rsn_len
    stp x9, x10, [sp, #248]
    b 35f

6:  // Read & hash target
    ldr x0, [sp, #192]
    add x1, sp, #208
    bl SYM(file_map)
    cbz x0, 7f
    add x1, sp, #248
    bl SYM(error_os)
    cbnz x0, 97f
    add x0, sp, #224
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_fp_read_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #248]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #248
    bl dw_sb_to_str
    b 35f

7:  ldp x0, x1, [sp, #208]
    bl dw_sha256_hex
    mov x24, x0                     // actual 64 hex chars
    ldp x2, x3, [sp, #280]          // expected_sha
    mov x0, x24
    mov x1, #64
    bl dw_str_eq
    cbnz x0, 39f                    // match!

    // sha256 mismatch
    add x0, sp, #224
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_fp_sha_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #280]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    ADDR x1, dw_s_fp_sha_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x24
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #224
    mov w1, #')'
    bl SYM(doc_sb_byte)
    add x0, sp, #224
    add x1, sp, #248
    bl dw_sb_to_str

35: mov x0, x20
    mov x1, #FPM_SIZE
    bl dw_vec_push
    mov x23, x0
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x23, #FPM_ART_P]
    ldp x9, x10, [sp, #104]
    stp x9, x10, [x23, #FPM_FP_P]
    ldp x9, x10, [sp, #248]
    stp x9, x10, [x23, #FPM_RSN_P]

39: add x21, x21, #16
    sub x22, x22, #1
    b 2b

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(336 + STAT_STRUCT)
    ret

// dw_mutation_merge_pending(x0=STR* db_path, x1=STR* reason_out, x2=STR* ev_out) -> 1 if refused, 0 if ok
// Exact port of doctor_writes.rt::mutation_merge_pending_refusal.
dw_mutation_merge_pending:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103]  ddb_ptr
    // [sp, #104..111] hdr_ok / hdr_ver (u32 + u32)
    // [sp, #112..135] SBUF1
    // [sp, #136..159] SBUF2
    // [sp, #160..175] err_s STR
    // [sp, #176..191] remed STR
    // [sp, #192..207] hint_j STR
    // [sp, #208..223] diag STR
    // [sp, #224..239] v1_first STR
    // [sp, #240..255] v2_first STR
    // [sp, #256..263] v1_cnt, [sp, #264..271] v2_cnt
    // [sp, #272..279] v1_is_text, [sp, #280..287] v2_is_text
    mov x19, x0                     // db_path STR*
    mov x20, x1                     // reason_out
    mov x21, x2                     // ev_out

    ldr x0, [x19]
    bl dw_stat_exists
    cbz x0, 80f

    // Open DB via ddb_open_walk
    ldr x0, [x19]
    add x1, sp, #96
    bl SYM(ddb_open_walk)
    ldr x22, [sp, #96]              // DDB*
    cbnz x22, 10f

    // Unreadable DB
    ADDR x9, dw_s_mp_unopen
    mov x10, #dw_s_mp_unopen_len
    stp x9, x10, [sp, #160]
    ADDR x9, dw_s_mp_rem_ro
    mov x10, #dw_s_mp_rem_ro_len
    stp x9, x10, [sp, #176]
    ADDR x9, dw_s_mp_hint_indet
    mov x10, #dw_s_mp_hint_indet_len
    stp x9, x10, [sp, #192]
    mov x23, #0                     // is_specific = 0
    b 25f

10: // Check eff_ver == 19
    ldr w24, [x22, #DDB_EFF_UVER]
    cmp w24, #19
    b.eq 40f

    // Schema mismatch: err_s = "Schema version mismatch: expected 19, found <v>"
    add x0, sp, #112
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_sch_mm
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w24
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str

    // Read header user_version
    ldr x0, [x19]
    add x1, sp, #104
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 20f                    // unreadable hdr -> indeterminate
    ldr w25, [sp, #104]             // hdr ver h
    cbz w25, 20f
    cmp w25, #13
    b.lo 15f
    cmp w25, #18
    b.hi 16f
    // 13..18 -> migration_unfinished
    add x0, sp, #112
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_13_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_13_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #176
    bl dw_sb_to_str

    add x0, sp, #112
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_unfin
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #192
    bl dw_sb_to_str
    mov x23, #1
    b 25f

15: // 1..12 -> older_than_reviewed_range
    add x0, sp, #112
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_old_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_old_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #176
    bl dw_sb_to_str

    add x0, sp, #112
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_old
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #192
    bl dw_sb_to_str
    mov x23, #1
    b 25f

16: cmp w25, #19
    b.ls 20f
    // >19 -> newer_than_binary
    add x0, sp, #112
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_new_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_new_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #176
    bl dw_sb_to_str

    add x0, sp, #112
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w25
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_hu_new
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #192
    bl dw_sb_to_str
    mov x23, #1
    b 25f

20: ADDR x9, dw_s_mp_rem_ro
    mov x10, #dw_s_mp_rem_ro_len
    stp x9, x10, [sp, #176]
    ADDR x9, dw_s_mp_hint_indet
    mov x10, #dw_s_mp_hint_indet_len
    stp x9, x10, [sp, #192]
    mov x23, #0

25: // Build unknown-pending reason & evidence
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_unk_r1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, dw_s_mp_unk_r2
    ADDR x2, dw_s_mp_unk_r2_sp
    cmp x23, #0
    csel x1, x2, x1, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x20
    bl dw_sb_to_str

    add x0, sp, #136
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_unk1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_unk2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_unk3
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    mov w1, #','
    bl SYM(doc_sb_byte)
    add x0, sp, #136
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    mov x1, x21
    bl dw_sb_to_str
    mov x0, #1
    b 99f

40: // eff_ver == 19: scan metadata table for sync_merge_pending_v1 & sync_merge_pending_v2
    mov x0, x22
    ADDR x1, dw_ct_16               // "metadata"
    mov x2, #8
    bl dw_find_ddb_table
    cbz x0, 80f
    ldp x23, x24, [x0, #DTBL_ROWS]  // rows, nrows
    stp xzr, xzr, [sp, #256]        // v1_cnt=0, v2_cnt=0
    stp xzr, xzr, [sp, #272]        // v1_is_text=0, v2_is_text=0
    stp xzr, xzr, [sp, #224]
    stp xzr, xzr, [sp, #240]
41: cbz x24, 45f
    ldr x25, [x23, #DROW_VALS]
    ldr x26, [x23, #DROW_NCOLS]
    cmp x26, #2
    b.lo 44f
    ldr x9, [x25, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 44f
    ldp x0, x1, [x25, #DV_PTR]
    ADDR x2, dw_s_k_smp_v1
    bl dw_str_eq_c
    cbz x0, 42f
    ldr x9, [sp, #256]
    cbnz x9, 415f
    ldr x10, [x25, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 415f
    mov x11, #1
    str x11, [sp, #272]
    ldp x10, x11, [x25, #(DV_SIZE + DV_PTR)]
    stp x10, x11, [sp, #224]
415: add x9, x9, #1
    str x9, [sp, #256]
    b 44f
42: ldp x0, x1, [x25, #DV_PTR]
    ADDR x2, dw_s_k_smp_v2
    bl dw_str_eq_c
    cbz x0, 44f
    ldr x9, [sp, #264]
    cbnz x9, 425f
    ldr x10, [x25, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 425f
    mov x11, #1
    str x11, [sp, #280]
    ldp x10, x11, [x25, #(DV_SIZE + DV_PTR)]
    stp x10, x11, [sp, #240]
425: add x9, x9, #1
    str x9, [sp, #264]
44: add x23, x23, #DROW_SIZE
    sub x24, x24, #1
    b 41b

45: ldp x23, x24, [sp, #256]        // v1_cnt, v2_cnt
    orr x9, x23, x24
    cbz x9, 80f                     // clean!

    // Classify (x25=cond_cstr, x26=meta_key_cstr, [sp,#208]=diag STR)
    cbz x23, 55f
    cbz x24, 50f
    // Both v1 and v2 present!
    ADDR x25, dw_s_cond_malf
    ADDR x26, dw_s_k_smp_both
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_both1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_both2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_both3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #208
    bl dw_sb_to_str
    b 70f

50: // Legacy only (v1_cnt > 0, v2_cnt == 0)
    ADDR x26, dw_s_k_smp_v1
    cmp x23, #1
    b.ls 51f
    ADDR x25, dw_s_cond_malf
    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_dup1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_dupl2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #208
    bl dw_sb_to_str
    b 70f
51: ldr x9, [sp, #272]              // v1_is_text
    cbz x9, 52f
    add x0, sp, #224
    bl SYM(text_trim)
    ldr x9, [sp, #232]
    cbz x9, 52f
    ADDR x25, dw_s_cond_leg
    ADDR x9, dw_s_mp_leg_ok
    mov x10, #dw_s_mp_leg_ok_len
    stp x9, x10, [sp, #208]
    b 70f
52: ADDR x25, dw_s_cond_malf
    ADDR x9, dw_s_mp_leg_empty
    mov x10, #dw_s_mp_leg_empty_len
    stp x9, x10, [sp, #208]
    b 70f

55: // Current only (v2_cnt > 0, v1_cnt == 0)
    ADDR x25, dw_s_cond_malf
    ADDR x26, dw_s_k_smp_v2
    cmp x24, #1
    b.ls 56f
    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_mp_dup1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_mp_dupc2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #208
    bl dw_sb_to_str
    b 70f
56: ldr x9, [sp, #280]              // v2_is_text
    cbz x9, 58f
    add x0, sp, #240
    bl SYM(text_trim)
    ldp x0, x1, [sp, #240]
    cbz x1, 58f
    ADDR x2, dw_s_empty_obj
    bl dw_str_eq_c
    cbz x0, 57f
    ADDR x9, dw_s_mp_cur_eobj
    mov x10, #dw_s_mp_cur_eobj_len
    stp x9, x10, [sp, #208]
    b 70f
57: ADDR x9, dw_s_mp_cur_other
    mov x10, #dw_s_mp_cur_other_len
    stp x9, x10, [sp, #208]
    b 70f
58: ADDR x9, dw_s_mp_cur_empty
    mov x10, #dw_s_mp_cur_empty_len
    stp x9, x10, [sp, #208]

70: // Build pending reason & evidence
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, dw_s_mp_pend_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x20
    bl dw_sb_to_str

    add x0, sp, #136
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_p1
    bl SYM(doc_sb_put_c)
    mov x0, x25
    bl dw_c_len
    mov x2, x0
    add x0, sp, #136
    mov x1, x25
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_p2
    bl SYM(doc_sb_put_c)
    mov x0, x26
    bl dw_c_len
    mov x2, x0
    add x0, sp, #136
    mov x1, x26
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_p3
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_p4
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_mp_ev_p5
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov x1, x21
    bl dw_sb_to_str
    mov x0, #1
    b 99f

80: mov x0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// dw_check_refuse_gates(x0=DW_PREP* prep, x1=op_cstr, x2=dry_run, x3=is_json) -> 0 pass, 4 refused, NOT_MINE
dw_check_refuse_gates:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..67]   u32 on_disk
    // [sp, #72..87]   rec_dir STR
    // [sp, #88..111]  mismatches DVEC (FP_MISMATCH)
    // [sp, #112..135] SBUF1
    // [sp, #136..159] SBUF2
    // [sp, #160..175] reason STR
    // [sp, #176..191] ev_inner STR
    mov x19, x0                     // prep
    mov x20, x1                     // op_cstr
    mov x21, x2                     // dry_run
    mov x22, x3                     // is_json

    // Gate 1: schema_version_downgrade (both live and --dry-run)
    ldr x0, [x19, #(DWP_SU + SU_DB)]
    add x1, sp, #64
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 10f
    ldr w23, [sp, #64]
    cmp w23, #19
    b.ls 10f

    // Refused by Gate 1 -> touch HOLD_TWO then emit!
    add x0, x19, #DWP_SU
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_sd_r1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_sd_r2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str

    cbz x22, 5f
    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, dw_s_sd_ev1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x19, #(DWP_SU + SU_DB)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_sd_ev2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov w1, w23
    bl SYM(doc_sb_u64)
    add x0, sp, #136
    ADDR x1, dw_s_sd_ev3
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #176
    bl dw_sb_to_str
    add x0, sp, #160
    ADDR x1, dw_s_gate_sd
    add x2, sp, #176
    bl dw_emit_refuse_envelope
    b 99f
5:  mov x0, x20
    add x1, sp, #160
    ADDR x2, dw_s_gate_sd
    bl dw_emit_refuse_text
    b 99f

10: // Gate 2: recovery_fingerprint_integrity (both live and --dry-run)
    add x0, x19, #(DWP_SU + SU_DIR)
    add x1, x19, #(DWP_SU + SU_DB)
    add x2, sp, #72
    bl dw_recovery_dir_for_db
    ldr x0, [sp, #72]
    bl dw_stat_exists
    cbz x0, 20f
    stp xzr, xzr, [sp, #88]
    str xzr, [sp, #104]
    add x0, sp, #72
    add x1, sp, #88
    bl dw_scan_fingerprints_dir
    tbnz x0, #63, 97f
    ldr x23, [sp, #(88 + WV_LEN)]
    cbz x23, 20f

    // Refused by Gate 2 -> touch HOLD_TWO then emit!
    add x0, x19, #DWP_SU
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_fp_r1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, dw_s_fp_r2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str

    cbz x22, 15f
    add x0, sp, #136
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, dw_s_fp_ev1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_fp_ev2
    bl SYM(doc_sb_put_c)
    ldr x24, [sp, #(88 + WV_PTR)]
    mov x9, #0
11: cbz x23, 14f
    cbz x9, 12f
    add x0, sp, #136
    mov w1, #','
    bl SYM(doc_sb_byte)
12: add x0, sp, #136
    ADDR x1, dw_s_fp_it1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x24, #FPM_ART_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_fp_it2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x24, #FPM_FP_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, dw_s_fp_it3
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x24, #FPM_RSN_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x24, x24, #FPM_SIZE
    sub x23, x23, #1
    mov x9, #1
    b 11b
14: add x0, sp, #136
    mov w1, #']'
    bl SYM(doc_sb_byte)
    add x0, sp, #136
    add x1, sp, #176
    bl dw_sb_to_str
    add x0, sp, #160
    ADDR x1, dw_s_gate_fp
    add x2, sp, #176
    bl dw_emit_refuse_envelope
    b 99f
15: mov x0, x20
    add x1, sp, #160
    ADDR x2, dw_s_gate_fp
    bl dw_emit_refuse_text
    b 99f

20: // Gate 3: sync.merge_pending (live only!)
    cbnz x21, 80f
    add x0, x19, #(DWP_SU + SU_DB)
    add x1, sp, #160
    add x2, sp, #176
    bl dw_mutation_merge_pending
    cbz x0, 80f

    // Refused by Gate 3 -> touch HOLD_TWO then emit!
    add x0, x19, #DWP_SU
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    cbz x22, 25f
    add x0, sp, #160
    ADDR x1, dw_s_gate_mp
    add x2, sp, #176
    bl dw_emit_refuse_envelope
    b 99f
25: mov x0, x20
    add x1, sp, #160
    ADDR x2, dw_s_gate_mp
    bl dw_emit_refuse_text
    b 99f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// dw_has_preservation_marker(x0=STR* beads_dir, x1=STR* db_path) -> 1 or 0
dw_has_preservation_marker:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]   rec_dir STR
    // [sp, #48..63]   fname STR
    // [sp, #64..79]   mpfx STR
    // [sp, #80..103]  SBUF
    // [sp, #104..127] entries DVEC
    mov x19, x1                     // db_path
    add x2, sp, #32
    bl dw_recovery_dir_for_db
    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]
    ldr x0, [sp, #32]
    add x1, sp, #104
    bl dw_list_dir
    tbnz x0, #63, 9f
    ldr x9, [sp, #(104 + WV_LEN)]
    cbz x9, 9f

    mov x0, x19
    add x1, sp, #48
    bl dw_file_name
    cbnz x0, 1f
    ADDR x9, dw_s_beads_db
    mov x10, #8
    stp x9, x10, [sp, #48]
1:  add x0, sp, #80
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #80
    add x1, sp, #64
    bl dw_sb_to_str

    ldp x19, x20, [sp, #(104 + WV_PTR)]
2:  cbz x20, 9f
    ldp x0, x1, [x19]
    ldp x2, x3, [sp, #64]
    bl dw_starts_with
    cbz x0, 3f
    ldp x0, x1, [x19]
    ADDR x2, dw_s_ver_fail_suf
    bl dw_ends_with_c
    cbnz x0, 8f
3:  add x19, x19, #16
    sub x20, x20, #1
    b 2b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dw_runs_root_blocked(x0=STR* runs_root) -> cstr ("File exists (os error 17)" or "Not a directory (os error 20)" or 0)
dw_runs_root_blocked:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] cur STR, [sp, #48..63] next STR, [sp, #80..] stat
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #32]

    ldr x0, [sp, #32]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    add x9, sp, #80
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 9f
    ADDR x0, dw_s_eexist_17
    b 99f

1:  add x0, sp, #32
    add x1, sp, #48
    bl dw_parent_dir
    cbz x0, 9f
    ldp x9, x10, [sp, #48]
    cbz x10, 9f
    stp x9, x10, [sp, #32]
    ldr x0, [sp, #32]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 1b
    add x9, sp, #80
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 1b
    ADDR x0, dw_s_enotdir_20
    b 99f

9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// dw_ensure_doctor_in_gitignore(x0=STR* repo_root) -> 1 ok, 0 err
dw_ensure_doctor_in_gitignore:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   gi STR
    // [sp, #64..79]   orig STR
    // [sp, #80..95]   line STR
    // [sp, #96..119]  SBUF
    ADDR x1, dw_s_dot_gitignore
    add x2, sp, #48
    bl dw_join_c

    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 20f

    // Scan lines for .doctor / .doctor/ / /.doctor / /.doctor/
    ldp x19, x20, [sp, #64]         // p, n
    mov x21, #0                     // i
1:  cmp x21, x20
    b.hs 10f
    mov x22, x21                    // line start
2:  cmp x21, x20
    b.hs 3f
    ldrb w9, [x19, x21]
    cmp w9, #10
    b.eq 3f
    add x21, x21, #1
    b 2b
3:  sub x10, x21, x22
    add x9, x19, x22
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_trim)
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_dot_doctor
    bl dw_str_eq_c
    cbnz x0, 80f
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_dot_doctor_sl
    bl dw_str_eq_c
    cbnz x0, 80f
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_sl_dot_doctor
    bl dw_str_eq_c
    cbnz x0, 80f
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_sl_dot_doctor_sl
    bl dw_str_eq_c
    cbnz x0, 80f
    cmp x21, x20
    b.hs 10f
    add x21, x21, #1
    b 1b

10: // Append "\n# br doctor per-run artifacts\n.doctor/\n" (ensuring leading \n if non-empty & no trailing \n)
    add x0, sp, #96
    add x1, x20, #64
    bl SYM(doc_sb_init)
    add x0, sp, #96
    mov x1, x19
    mov x2, x20
    bl SYM(doc_sb_put)
    cbz x20, 11f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #10
    b.eq 11f
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
11: add x0, sp, #96
    ADDR x1, dw_s_gi_append
    bl SYM(doc_sb_put_c)
    ldr x0, [sp, #48]
    NUMBER w1, (O_WRONLY | O_TRUNC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 90f
    mov x21, x0
    ldp x1, x2, [sp, #(96 + WV_PTR)]
    bl SYM(write_all)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cmp x22, #0
    cset x0, eq
    b 99f

20: // Create new .gitignore mode 0600
    ldr x0, [sp, #48]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL)
    mov x2, #0600
    bl SYM(sys_open)
    tbnz x0, #63, 90f
    mov x21, x0
    ADDR x1, dw_s_gi_new
    mov x2, #dw_s_gi_new_len
    bl SYM(write_all)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cmp x22, #0
    cset x0, eq
    b 99f

80: mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// FN(doc_run_repair)(x0=flags, x1=cli_db_or_0)
// flags: bit0=is_json, bit1=is_quiet, bit2=dry_run, bit3=no_db, bit4=allow_repeated_repair.
// Returns exit status >=0, NOT_MINE (-1), or -2 (text-mode preservation marker fallthrough).
FN(doc_run_repair)
    sub sp, sp, #496
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..239]  DW_PREP (160B)
    // [sp, #240..367] PRESERV_RPT (128B)
    // [sp, #368..383] repo_root STR
    // [sp, #384..399] path_tmp STR
    // [sp, #400..423] SBUF1
    // [sp, #424..447] SBUF2
    // [sp, #448..463] reason STR
    mov x19, x0                     // flags
    mov x20, x1                     // cli_db_or_0
    and x21, x19, #1                // is_json
    ubfx x22, x19, #1, #1           // is_quiet
    ubfx x23, x19, #2, #1           // dry_run
    ubfx x24, x19, #3, #1           // no_db
    ubfx x25, x19, #4, #1           // allow_repeated_repair

    ADDR x0, dw_s_op_repair
    mov x1, x21
    mov x2, x22
    mov x3, x20
    add x4, sp, #80
    bl dw_prepare_doctor_mutation
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    add x0, sp, #80
    ADDR x1, dw_s_op_repair
    mov x2, x23
    mov x3, x21
    bl dw_check_refuse_gates
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Gate 4: preservation failure marker
    add x0, sp, #(80 + DWP_SU + SU_DIR)
    add x1, sp, #(80 + DWP_SU + SU_DB)
    bl dw_has_preservation_marker
    cbz x0, 40f

    // Preservation marker present!
    cbnz x21, 20f
    // Text mode -> fall through to doc_run_flat with DFB_REPAIR_TEXT
    mov x0, #-2
    b 99f

20: // JSON mode -> build preservation report
    mov x0, x24
    mov x1, x20
    add x2, sp, #240
    bl SYM(doc_build_repair_preservation_report)
    cbnz x0, 97f
    ldr x9, [sp, #(240 + PRPT_MK_LEN)]
    cbz x9, 97f

    ldr x10, [sp, #(240 + PRPT_NO_DB)]
    cbnz x10, 22f
    cbz x25, 22f
    // !no_db && allow_repeated_repair:
    ldr x11, [sp, #(240 + PRPT_OTHER_ERR)]
    cbnz x11, 97f                   // other errors -> live repair -> NOT_MINE!

    // fix_partial (exit 2, database_verified: true, phase: doctor.local_repair)
    add x0, sp, #(80 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #400
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #400
    ADDR x1, dw_s_pres_fp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #400
    ADDR x1, dw_s_pres_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #400
    ADDR x1, dw_s_pres_fp2
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_DW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_hw
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_HW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_fp3
    bl SYM(doc_sb_put_c)
    // recovery_failure_marker = first marker
    ldr x9, [sp, #(240 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #400
    bl SYM(doc_sb_jstr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_fp4
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(400 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #2
    b 99f

22: // refused_unsafe (exit 4: no_db || !allow_repeated_repair)
    add x0, sp, #(80 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    // Build reason string in [sp, #448]
    ldr x10, [sp, #(240 + PRPT_NO_DB)]
    cbz x10, 23f
    ADDR x9, dw_s_pres_nodb_rsn
    mov x10, #dw_s_pres_nodb_rsn_len
    stp x9, x10, [sp, #448]
    b 24f
23: add x0, sp, #424
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #424
    ADDR x1, dw_s_pres_ref1
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #(240 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #424
    bl SYM(doc_sb_put)
    add x0, sp, #424
    ADDR x1, dw_s_pres_ref2
    bl SYM(doc_sb_put_c)
    add x0, sp, #424
    ldr x1, [sp, #(240 + PRPT_ART_CNT)]
    bl SYM(doc_sb_u64)
    add x0, sp, #424
    ADDR x1, dw_s_pres_ref3
    bl SYM(doc_sb_put_c)
    add x0, sp, #424
    add x1, sp, #448
    bl dw_sb_to_str

24: add x0, sp, #400
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #400
    ADDR x1, dw_s_pres_ru1
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #400
    ADDR x1, dw_s_pres_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #400
    ADDR x1, dw_s_pres_ru2
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_DW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_hw
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #(240 + PRPT_HW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_ru3
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #448]
    bl SYM(doc_sb_jstr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_ru4
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #(240 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #400
    bl SYM(doc_sb_jstr)
    add x0, sp, #400
    ADDR x1, dw_s_pres_ru5
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ldp x1, x2, [sp, #448]
    bl SYM(doc_sb_jstr)
    add x0, sp, #400
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(400 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #4
    b 99f

40: // Gate 5: unwritable .doctor / blocked BR_DOCTOR_RUNS_DIR/runs
    add x0, sp, #(80 + DWP_SU + SU_DIR)
    add x1, sp, #368
    bl dw_parent_dir
    cbnz x0, 41f
    ldp x9, x10, [sp, #(80 + DWP_SU + SU_DIR)]
    stp x9, x10, [sp, #368]

41: ADDR x0, dw_env_runs_dir
    bl SYM(env_find)
    cbnz x0, 45f

    // BR_DOCTOR_RUNS_DIR unset: check <repo_root>/.doctor exists && !is_dir
    add x0, sp, #368
    ADDR x1, dw_s_dot_doctor
    add x2, sp, #384
    bl dw_join_c
    ldr x0, [sp, #384]
    bl dw_stat_exists
    cbz x0, 97f
    ldr x0, [sp, #384]
    bl dw_stat_is_dir
    cbnz x0, 97f

    // Blocked! Touch HOLD_TWO, ensure .gitignore has .doctor/, emit CONFIG_ERROR
    add x0, sp, #(80 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #368
    bl dw_ensure_doctor_in_gitignore
    ADDR x0, dw_s_rundir_enotdir
    mov x1, #dw_s_rundir_enotdir_len
    bl SYM(error_config)
    b 99f

45: // BR_DOCTOR_RUNS_DIR set: check <val>/runs blocked (do NOT touch .gitignore)
    mov x26, x0
    bl dw_c_len
    stp x26, x0, [sp, #384]
    add x0, sp, #384
    ADDR x1, dw_s_runs
    add x2, sp, #448
    bl dw_join_c
    add x0, sp, #448
    bl dw_runs_root_blocked
    cbz x0, 97f
    mov x26, x0                     // io_err cstr
    add x0, sp, #(80 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #400
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #400
    ADDR x1, dw_s_rundir_p1
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    mov x1, x26
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    ADDR x1, dw_s_rundir_p2
    bl SYM(doc_sb_put_c)
    add x0, sp, #400
    add x1, sp, #448
    bl dw_sb_to_str
    ldp x0, x1, [sp, #448]
    bl SYM(error_config)
    b 99f

97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #496
    ret
END(doc_run_repair)

// ============================================================================
// SECTION 9: `doctor --repair-indexes` (dry-run + transactional 55-index REINDEX)
// ============================================================================

// dw_get_varint(x0=p, x1=end) -> (x0=val, x1=next or 0)
dw_get_varint:
    mov x5, x0
    mov x6, x1
    mov x0, #0
    mov w3, #0
1:  cmp x5, x6
    b.hs 9f
    ldrb w4, [x5], #1
    cmp w3, #8
    b.eq 2f
    lsl x0, x0, #7
    and w7, w4, #0x7f
    orr x0, x0, x7
    tbz w4, #7, 3f
    add w3, w3, #1
    b 1b
2:  lsl x0, x0, #8
    orr x0, x0, x4
3:  mov x1, x5
    ret
9:  mov x1, #0
    ret

// dw_st_byte_len(x0=serial_type) -> byte length in record body
dw_st_byte_len:
    cmp x0, #0
    b.eq 0f
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    cmp x0, #5
    b.eq 5f
    cmp x0, #6
    b.eq 6f
    cmp x0, #7
    b.eq 6f
    cmp x0, #8
    b.eq 0f
    cmp x0, #9
    b.eq 0f
    cmp x0, #12
    b.lo 0f
    sub x0, x0, #12
    lsr x0, x0, #1
    ret
0:  mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret
3:  mov x0, #3
    ret
4:  mov x0, #4
    ret
5:  mov x0, #6
    ret
6:  mov x0, #8
    ret

// dw_pager_find_root(x0=PAGER* pager, x1=name_p, x2=name_n) -> w0=rootpage (or 0 if not found)
// Walks sqlite_master (root = 1) inside an in-memory PAGER to find the rootpage of table/index `name`.
dw_pager_find_root:
    sub sp, sp, #672
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  locals (page_end, rec_start, local_end, hdr_end, st0, st1, st2, st3)
    // [sp, #160..671] DFS stack (64 * 8: u32 pgno, u32 idx)
    mov x19, x0                     // pager
    mov x20, x1                     // name_p
    mov x21, x2                     // name_n
    add x22, sp, #160
    mov w9, #1
    str w9, [x22, #0]
    str wzr, [x22, #4]
    mov x23, #1                     // depth = 1

1:  cbz x23, 90f
    sub x5, x23, #1
    add x24, x22, x5, lsl #3
    ldr w25, [x24, #0]              // pgno
    ldr w26, [x24, #4]              // idx
    mov x0, x19
    mov w1, w25
    bl SYM(pager_read)
    cbz x0, 90f
    mov x27, x0                     // page
    cmp w25, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x6, x27, x4                 // btree hdr
    ldrb w28, [x6, #0]              // kind
    ldrh w9, [x6, #3]
    rev16 w9, w9
    uxth w9, w9                     // ncells
    cmp w28, #0x05
    b.eq 20f
    cmp w28, #0x0d
    b.ne 90f

    // Leaf (0x0d)
    cmp w26, w9
    b.hs 19f
    add w10, w26, #1
    str w10, [x24, #4]
    add x11, x6, #8
    ldrh w12, [x11, x26, lsl #1]
    rev16 w12, w12
    uxth w12, w12                   // cell_off
    ldr x13, [x19, #PG_USABLE]
    add x14, x27, x13               // page_end
    str x14, [sp, #96]
    add x0, x27, x12
    mov x1, x14
    bl dw_get_varint                // plen
    cbz x1, 1b
    str x0, [sp, #104]              // plen
    mov x0, x1
    ldr x1, [sp, #96]
    bl dw_get_varint                // rowid
    cbz x1, 1b
    ldr x14, [sp, #96]
    ldr x15, [sp, #104]
    mov x25, x1                     // rec_start
    sub x2, x14, x1
    cmp x15, x2
    csel x3, x15, x2, ls
    add x26, x1, x3                 // local_end
    str x26, [sp, #112]
    // Decode hdr_sz, st0, st1, st2, st3
    mov x0, x25
    mov x1, x26
    bl dw_get_varint
    cbz x1, 1b
    add x28, x25, x0                // data_start
    cmp x28, x26
    b.hi 1b
    str x28, [sp, #120]
    mov x0, x1
    mov x1, x28
    bl dw_get_varint                // st0 (type)
    cbz x1, 1b
    str x0, [sp, #128]
    mov x0, x1
    ldr x1, [sp, #120]
    bl dw_get_varint                // st1 (name)
    cbz x1, 1b
    str x0, [sp, #136]
    mov x0, x1
    ldr x1, [sp, #120]
    bl dw_get_varint                // st2 (tbl_name)
    cbz x1, 1b
    str x0, [sp, #144]
    mov x0, x1
    ldr x1, [sp, #120]
    bl dw_get_varint                // st3 (rootpage)
    cbz x1, 1b
    str x0, [sp, #152]

    // Check st1 is TEXT of length == name_n
    ldr x9, [sp, #136]
    cmp x9, #13
    b.lo 1b
    tbz x9, #0, 1b
    sub x9, x9, #13
    lsr x9, x9, #1                  // name_col_len
    cmp x9, x21
    b.ne 1b

    // Advance data_ptr past col 0
    ldr x0, [sp, #128]
    bl dw_st_byte_len
    ldr x28, [sp, #120]
    add x28, x28, x0                // &col1 (name)
    add x9, x28, x21
    ldr x26, [sp, #112]
    cmp x9, x26
    b.hi 1b
    mov x0, x28
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbz x0, 1b

    // Matched! Advance past col1 and col2 to read col3 (rootpage)
    add x28, x28, x21
    ldr x0, [sp, #144]
    bl dw_st_byte_len
    add x28, x28, x0                // &col3 (rootpage)
    ldr x9, [sp, #152]              // st3
    cmp x9, #8
    b.eq 90f                        // 0
    cmp x9, #9
    b.ne 11f
    mov w0, #1
    b 99f
11: cmp x9, #1
    b.lo 90f
    cmp x9, #4
    b.hi 90f
    ldr x26, [sp, #112]
    add x10, x28, x9
    cmp x10, x26
    b.hi 90f
    mov w0, #0
    mov x11, #0
12: cmp x11, x9
    b.hs 99f
    ldrb w12, [x28, x11]
    lsl w0, w0, #8
    orr w0, w0, w12
    add x11, x11, #1
    b 12b

20: // Interior (0x05)
    cmp w26, w9
    b.hi 19f
    add w10, w26, #1
    str w10, [x24, #4]
    cmp w26, w9
    b.eq 21f
    add x11, x6, #12
    ldrh w12, [x11, x26, lsl #1]
    rev16 w12, w12
    uxth w12, w12
    ldr w13, [x27, x12]
    rev w13, w13
    b 22f
21: ldr w13, [x6, #8]
    rev w13, w13
22: cmp x23, #64
    b.hs 90f
    add x6, x22, x23, lsl #3
    str w13, [x6, #0]
    str wzr, [x6, #4]
    add x23, x23, #1
    b 1b

19: sub x23, x23, #1
    b 1b
90: mov w0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #672
    ret

// dw_val_is_num(x0=DB_VAL* vals, x1=ncols, x2=col, x3=want_i64) -> 1 or 0
dw_val_is_num:
    cmp x2, x1
    b.hs 9f
    mov x9, #DV_SIZE
    madd x9, x2, x9, x0
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 9f
    ldr x11, [x9, #DV_INT]
    cmp x11, x3
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// dw_val_text(x0=DB_VAL* vals, x1=ncols, x2=col, x3=STR* out) -> 1 if TEXT else 0
dw_val_text:
    cmp x2, x1
    b.hs 9f
    mov x9, #DV_SIZE
    madd x9, x2, x9, x0
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    ldp x10, x11, [x9, #DV_PTR]
    stp x10, x11, [x3]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_takes_pred(x0=takes, x1=DB_VAL* vals, x2=ncols, x3=first_col) -> 1 if row enters index, 0 else
dw_takes_pred:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] tmp STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cbz x19, 8f                     // TAKES_ALL
    cmp x19, #TAKES_KNOWN
    b.eq 1f
    cmp x19, #TAKES_SAID
    b.eq 2f
    cmp x19, #TAKES_ONE
    b.eq 3f
    cmp x19, #TAKES_BLOCKING
    b.eq 4f
    cmp x19, #TAKES_ACTIVE
    b.eq 5f
    cmp x19, #TAKES_OPEN
    b.eq 6f
    cmp x19, #TAKES_TOMBSTONE
    b.eq 7f
    b 9f
1:  // TAKES_KNOWN: !is_null(first_col)
    cmp x22, x21
    b.hs 9f
    mov x9, #DV_SIZE
    madd x9, x22, x9, x20
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_NULL
    cset x0, ne
    b 10f
2:  // TAKES_SAID: !is_null && !(TEXT && len==0)
    cmp x22, x21
    b.hs 9f
    mov x9, #DV_SIZE
    madd x9, x22, x9, x20
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_NULL
    b.eq 9f
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldr x10, [x9, #DV_LEN]
    cmp x10, #0
    cset x0, ne
    b 10f
3:  // TAKES_ONE: is_num(first_col, 1)
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, #1
    bl dw_val_is_num
    b 10f
4:  // TAKES_BLOCKING: col 2 in {"blocks","parent-child","conditional-blocks","waits-for"}
    mov x0, x20
    mov x1, x21
    mov x2, #2
    add x3, sp, #48
    bl dw_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_blocks
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_parent_child
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_cond_blocks
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_waits_for
    bl dw_str_eq_c
    b 10f
5:  // TAKES_ACTIVE: is_template(35)==0 && status(7) not in {"closed","tombstone"}
    mov x0, x20
    mov x1, x21
    mov x2, #35
    mov x3, #0
    bl dw_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl dw_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_closed
    bl dw_str_eq_c
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_tombstone
    bl dw_str_eq_c
    eor x0, x0, #1
    b 10f
6:  // TAKES_OPEN: status(7)=="open" && eph(33)==0 && pinned(34)==0 && template(35)==0
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl dw_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_open
    bl dw_str_eq_c
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #33
    mov x3, #0
    bl dw_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #34
    mov x3, #0
    bl dw_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #35
    mov x3, #0
    bl dw_val_is_num
    b 10f
7:  // TAKES_TOMBSTONE: status(7) == "tombstone"
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl dw_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, dw_s_tombstone
    bl dw_str_eq_c
    b 10f
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_reindex_build_db(x0=DDB* old_ddb, x1=PAGER* pager_out, x2=DB* db_out, w3=old_fcc) -> 0 ok, NOT_MINE err
// Builds a pristine schema-19 SQLite DB in memory containing every row of every table in old_ddb
// and freshly rebuilding all 55 canonical indexes from scratch!
dw_reindex_build_db:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..263]  DB_VAL key_vals[7] (168B)
    // [sp, #264..279] STR rec
    // [sp, #280..287] old_fcc (u64)
    // [sp, #288..295] tbl_cnt / idx_root scratch
    // [sp, #296..303] tbl_ptr scratch
    mov x19, x0                     // old_ddb
    mov x20, x1                     // pager_out
    mov x21, x2                     // db_out
    str x3, [sp, #280]              // old_fcc

    mov x0, x20
    mov x1, x21
    bl SYM(newdb_empty)
    cbnz x0, 97f

    // Clear newdb_empty's bootstrap metadata rowid 1 and reset idx_metadata_key to empty 0x0a leaf
    mov x0, x20
    ldr w1, [x21, #DB_ROOT_METADATA]
    mov x2, #1
    bl SYM(table_drop)
    tbnz x0, #63, 97f
    mov x0, x20
    ldr w1, [x21, #DB_ROOT_IDX_METADATA_KEY]
    bl SYM(pager_write)
    cbz x0, 97f
    mov w9, #0x0a
    strb w9, [x0, #0]
    strh wzr, [x0, #1]
    strh wzr, [x0, #3]
    ldr x10, [x20, #PG_USABLE]
    and w10, w10, #0xffff
    rev16 w10, w10
    strh w10, [x0, #5]
    strb wzr, [x0, #7]

    // 1) Copy every row of every table in old_ddb into new_db preserving exact rowids & values
    ldr x22, [x19, #DDB_TABLES]
    ldr x23, [x19, #DDB_NTABLES]
1:  cbz x23, 20f
    ldp x24, x25, [x22, #DTBL_ROWS] // rows, nrows
    cbz x25, 19f
    mov x0, x20
    ldp x1, x2, [x22, #DTBL_NAME_P]
    bl dw_pager_find_root
    cbz w0, 97f                     // non-empty unknown table -> NOT_MINE!
    mov w26, w0                     // tbl_root
2:  cbz x25, 19f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    add x2, sp, #264
    bl SYM(record_make)
    mov x0, x20
    mov w1, w26
    ldr x2, [x24, #DROW_ROWID]
    add x3, sp, #264
    bl SYM(table_put)
    tbnz x0, #63, 97f
    add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 2b
19: add x22, x22, #DTBL_SIZE
    sub x23, x23, #1
    b 1b

20: // 2) Populate all 55 canonical indexes cleanly from old_ddb tables
    ADDR x22, dw_indexes_tbl
21: ldr x23, [x22, #0]              // idx_name cstr
    cbz x23, 40f
    mov x0, x23
    bl dw_c_len
    mov x2, x0
    mov x0, x20
    mov x1, x23
    bl dw_pager_find_root
    cbz w0, 97f
    str x0, [sp, #288]              // idx_root (w0)

    // Find table in old_ddb
    ldr x0, [x22, #8]               // tbl_name cstr
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    ldr x1, [x22, #8]
    bl dw_find_ddb_table
    cbz x0, 39f
    ldp x24, x25, [x0, #DTBL_ROWS]  // rows, nrows
22: cbz x25, 39f
    ldrb w0, [x22, #17]             // takes
    ldr x1, [x24, #DROW_VALS]
    ldr x2, [x24, #DROW_NCOLS]
    ldrb w3, [x22, #18]             // first_col
    bl dw_takes_pred
    cbz x0, 38f

    // Build index key record: key_vals[0..spec_ncols-1] + rowid
    ldrb w26, [x22, #16]            // spec_ncols (1..5)
    ldr x27, [x24, #DROW_VALS]
    ldr x28, [x24, #DROW_NCOLS]
    mov x9, #0                      // j
25: cmp x9, x26
    b.hs 28f
    add x10, x22, #18
    ldrb w11, [x10, x9]             // col_idx
    add x10, sp, #96
    mov x12, #DV_SIZE
    madd x12, x9, x12, x10          // &key_vals[j]
    cmp w11, #COL_ROWID
    b.ne 26f
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x24, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]
    b 27f
26: cmp x11, x28
    b.lo 265f
    stp xzr, xzr, [x12, #DV_TYPE]
    str xzr, [x12, #DV_LEN]
    b 27f
265: mov x13, #DV_SIZE
    madd x13, x11, x13, x27
    ldp x14, x15, [x13, #0]
    stp x14, x15, [x12, #0]
    ldr x14, [x13, #16]
    str x14, [x12, #16]
27: add x9, x9, #1
    b 25b

28: // Append rowid at key_vals[spec_ncols]
    add x10, sp, #96
    mov x12, #DV_SIZE
    madd x12, x26, x12, x10
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x24, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]

    add x0, sp, #96
    add x1, x26, #1
    add x2, sp, #264
    bl SYM(record_make)
    mov x0, x20
    ldr w1, [sp, #288]              // idx_root
    add x2, sp, #264
    bl SYM(index_put)
    tbnz x0, #63, 97f

38: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 22b
39: add x22, x22, #32               // IDX_SPEC_SIZE = 32
    b 21b

40: // Set page 1 file_change_counter = old_fcc and clear PGF_NO_COUNTER so pager_commit bumps it +1
    mov x0, x20
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 97f
    ldr w9, [sp, #280]
    rev w9, w9
    str w9, [x0, #24]
    str w9, [x0, #92]
    ldr w10, [x20, #PG_FLAGS]
    bic w10, w10, #(PGF_NO_COUNTER | PGF_MODIFIED)
    str w10, [x20, #PG_FLAGS]

    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// FN(doc_run_repair_indexes)(x0=flags, x1=cli_db_or_0)
// flags: bit0=is_json, bit1=is_quiet, bit2=dry_run.
FN(doc_run_repair_indexes)
    sub sp, sp, #(1392 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..255]    DW_PREP (160B)
    // [sp, #256..271]   snap_path STR
    // [sp, #272..287]   orig_bytes STR
    // [sp, #288..295]   DDB* old_ddb
    // [sp, #296..303]   retry_cnt (u64)
    // [sp, #304..431]   HOLD (128B)
    // [sp, #432..559]   PAGER (128B)
    // [sp, #560..815]   DB (256B)
    // [sp, #816..1103]  look_before (288B = LOOK_SIZE)
    // [sp, #1104..1391] look_now (288B = LOOK_SIZE)
    // [sp, #1392..]     stat buf
    mov x19, x0                     // flags
    mov x20, x1                     // cli_db_or_0
    and x21, x19, #1                // is_json
    ubfx x22, x19, #1, #1           // is_quiet
    ubfx x23, x19, #2, #1           // dry_run

    ADDR x0, dw_s_op_repidx
    mov x1, x21
    mov x2, x22
    mov x3, x20
    add x4, sp, #96
    bl dw_prepare_doctor_mutation
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    add x0, sp, #96
    ADDR x1, dw_s_op_repidx
    mov x2, x23
    mov x3, x21
    bl dw_check_refuse_gates
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // quiet_out = is_json || is_quiet || BR_OUTPUT_FORMAT || TOON_DEFAULT_FORMAT
    orr x24, x21, x22
    cbnz x24, 1f
    ADDR x0, dw_env_br_out_fmt
    bl dw_env_nonempty
    orr x24, x24, x0
    ADDR x0, dw_env_toon_def
    bl dw_env_nonempty
    orr x24, x24, x0

1:  // Build snap_path = <db_path>.pre-repair-indexes
    add x0, sp, #(96 + DWP_SU + SU_DB)
    ADDR x1, dw_s_pre_repidx
    add x2, sp, #256
    bl dw_join_cat_c

    cbz x23, 10f
    // --dry-run
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    cbnz x24, 80f
    ADDR x0, dw_s_ri_dry1
    mov x1, #dw_s_ri_dry1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(out_bytes)
    ADDR x0, dw_s_ri_dry2
    mov x1, #dw_s_ri_dry2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #256]
    bl SYM(out_bytes)
    ADDR x0, dw_s_ri_dry3
    mov x1, #dw_s_ri_dry3_len
    bl SYM(out_bytes)
    b 80f

10: // Live transactional REINDEX:
    // Pre-check db_path exists & regular, snap_path not symlink/dir
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    cbz x0, 97f
    ldr x0, [sp, #256]
    add x1, sp, #1392
    bl dw_lstat
    tbnz x0, #63, 11f
    add x9, sp, #1392
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 97f

11: // Retry loop (up to 16 attempts if tracker changes before locks)
    mov x9, #16
    str x9, [sp, #296]

12: // Step 1: snapshot tracker state (store_look) before building new DB
    add x0, sp, #(96 + DWP_SU)
    add x1, sp, #816
    bl SYM(store_look)

    // Step 2: open & verify canonical schema-19 clean DB
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #288
    bl SYM(ddb_open_walk)
    ldr x25, [sp, #288]
    cbz x25, 97f
    ldr w9, [x25, #DDB_EFF_UVER]
    cmp w9, #19
    b.ne 97f
    ldr w9, [x25, #DDB_FLAGS]
    tst w9, #DDB_F_CLEAN
    b.eq 97f
    tst w9, #DDB_F_CANON_V19
    b.eq 97f

    // Read old file_change_counter from db_path header
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 97f
    ldp x9, x10, [sp, #272]
    cmp x10, #100
    b.lo 97f
    ldr w3, [x9, #24]
    rev w3, w3                      // old_fcc

    // Step 3: build fresh schema-19 DB with all 55 indexes rebuilt in memory
    mov x0, x25
    add x1, sp, #432                // PAGER*
    add x2, sp, #560                // DB*
    bl dw_reindex_build_db
    cbnz x0, 97f

    // Step 4: take HOLD_TWO | HOLD_OPENERS_EX locks (no JSONL lock: --repair-indexes only touches DB)
    add x0, sp, #(96 + DWP_SU)
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #304
    bl SYM(hold_take)
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Step 5: re-verify under locks that nothing changed since step 1!
    add x0, sp, #(96 + DWP_SU)
    add x1, sp, #1104
    bl SYM(store_look)
    add x0, sp, #816
    add x1, sp, #1104
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    cbnz x0, 15f
    add x0, sp, #304
    bl SYM(hold_drop)
    ldr x9, [sp, #296]
    subs x9, x9, #1
    str x9, [sp, #296]
    b.ne 12b
    b 97f

15: // Step 6: write & fsync full original db_path bytes to <db_path>.pre-repair-indexes
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 18f
    ldr x0, [sp, #256]
    NUMBER w1, (O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW)
    mov x2, #0644
    bl SYM(sys_open)
    tbnz x0, #63, 18f
    mov x26, x0
    ldp x1, x2, [sp, #272]
    bl SYM(write_all)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_fsync)
    mov x28, x0
    mov x0, x26
    bl SYM(sys_close)
    cbnz x27, 18f
    cbnz x28, 18f
    // Fsync parent dir
    ldr x0, [sp, #(96 + DWP_SU + SU_DIR)]
    NUMBER w1, (O_RDONLY | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 16f
    mov x26, x0
    bl SYM(sys_fsync)
    mov x0, x26
    bl SYM(sys_close)

16: // Step 7: commit rebuilt DB atomically via pager_commit (g_keep = 0 -> no .br_recovery backup)
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #432                // PAGER*
    add x1, sp, #(96 + DWP_SU)      // SETUP*
    add x2, sp, #304                // HOLD*
    bl SYM(pager_commit)
    mov x26, x0
    add x0, sp, #304
    bl SYM(hold_drop)
    cbnz x26, 97f

    // Step 8: render output
    cbnz x24, 80f
    ADDR x0, dw_s_ri_live1
    mov x1, #dw_s_ri_live1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #256]
    bl SYM(out_bytes)
    ADDR x0, dw_s_rparen_nl
    mov x1, #2
    bl SYM(out_bytes)
    b 80f

18: add x0, sp, #304
    bl SYM(hold_drop)
    b 97f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(1392 + STAT_STRUCT)
    ret
END(doc_run_repair_indexes)

// dw_join_cat_c(x0=STR* base, x1=suf_cstr, x2=STR* out): direct concat without '/' (NUL-terminated)
dw_join_cat_c:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0]
    mov x21, x1
    mov x22, x2
    mov x0, x21
    bl dw_c_len
    mov x23, x0
    add x0, x20, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x1, x20, x23
    stp x0, x1, [x22]
    mov x1, x19
    mov x2, x20
    bl dw_memcpy
    ldr x0, [x22]
    add x0, x0, x20
    mov x1, x21
    mov x2, x23
    bl dw_memcpy
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 10: `doctor undo <RUN_ID|latest>` (dry-run + live refuse gates)
// ============================================================================

// dw_valid_run_id(x0=p, x1=n) -> 1 if non-empty and all [0-9A-Za-z_-], else 0
dw_valid_run_id:
    cbz x1, 9f
    mov x9, #0
1:  cmp x9, x1
    b.hs 8f
    ldrb w10, [x0, x9]
    sub w11, w10, #'0'
    cmp w11, #9
    b.ls 2f
    sub w11, w10, #'A'
    cmp w11, #25
    b.ls 2f
    sub w11, w10, #'a'
    cmp w11, #25
    b.ls 2f
    cmp w10, #'_'
    b.eq 2f
    cmp w10, #'-'
    b.ne 9f
2:  add x9, x9, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_find_latest_run(x0=STR* runs_root, x1=STR* out_id) -> 1 found, 0 none
// Checks symlink <parent>/latest (canonicalized inside runs_root, valid_run_id) AND max lex dir in runs_root.
dw_find_latest_run:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   parent STR
    // [sp, #80..95]   latest_link STR
    // [sp, #96..111]  link_target STR
    // [sp, #112..127] target STR
    // [sp, #128..143] canon_target STR
    // [sp, #144..159] canon_root STR
    // [sp, #160..175] cand_name STR
    // [sp, #176..191] best STR
    // [sp, #192..215] entries DVEC
    // [sp, #216..231] child STR
    mov x19, x0                     // runs_root
    mov x20, x1                     // out_id
    stp xzr, xzr, [sp, #176]        // best = None

    ldr x0, [x19]
    bl dw_stat_is_dir
    cbz x0, 90f

    // 1) Try symlink <parent(runs_root)>/latest
    mov x0, x19
    add x1, sp, #64
    bl dw_parent_dir
    cbnz x0, 1f
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #64]
1:  add x0, sp, #64
    ADDR x1, dw_s_latest
    add x2, sp, #80
    bl dw_join_c

    mov x0, #1024
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x0, [sp, #80]
    mov x1, x21
    mov x2, #1023
    bl SYM(sys_readlink)
    tbnz x0, #63, 10f
    cbz x0, 10f
    strb wzr, [x21, x0]
    stp x21, x0, [sp, #96]
    ldrb w9, [x21]
    cmp w9, #'/'
    b.ne 2f
    stp x21, x0, [sp, #112]
    b 3f
2:  ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #96]
    add x4, sp, #112
    bl dw_join_path
3:  ldr x0, [sp, #112]
    add x1, sp, #128
    bl SYM(path_real)
    cbnz x0, 10f
    ldr x0, [x19]
    add x1, sp, #144
    bl SYM(path_real)
    cbnz x0, 10f
    ldr x0, [sp, #128]
    bl dw_stat_is_dir
    cbz x0, 10f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #144]
    bl dw_path_starts_with
    cbz x0, 10f
    add x0, sp, #128
    add x1, sp, #160
    bl dw_file_name
    cbz x0, 10f
    ldp x0, x1, [sp, #160]
    bl dw_valid_run_id
    cbz x0, 10f
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #176]         // best = symlink target basename

10: // 2) Scan runs_root entries for max lex valid_run_id dir
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    ldr x0, [x19]
    add x1, sp, #192
    bl dw_list_dir
    tbnz x0, #63, 30f
    ldp x21, x22, [sp, #(192 + WV_PTR)]
11: cbz x22, 30f
    ldp x0, x1, [x21]
    bl dw_valid_run_id
    cbz x0, 19f
    ldp x0, x1, [x19]
    ldp x2, x3, [x21]
    add x4, sp, #216
    bl dw_join_path
    ldr x0, [sp, #216]
    bl dw_stat_is_dir
    cbz x0, 19f
    ldr x9, [sp, #176]
    cbz x9, 15f
    mov x0, x21
    add x1, sp, #176
    bl SYM(k_compare)
    cmp x0, #0
    b.le 19f
15: ldp x9, x10, [x21]
    stp x9, x10, [sp, #176]
19: add x21, x21, #16
    sub x22, x22, #1
    b 11b

30: ldp x9, x10, [sp, #176]
    cbz x9, 90f
    stp x9, x10, [x20]
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// dw_canon_existing_or_parent(x0=STR* path, x1=STR* out) -> 1 ok, 0 err
dw_canon_existing_or_parent:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   cur STR
    // [sp, #64..79]   parent STR
    // [sp, #80..95]   fname STR
    // [sp, #96..119]  tail DVEC (STR[])
    // [sp, #120..135] canon STR
    // [sp, #136..151] next STR
    mov x19, x1                     // out
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #48]

    ldr x0, [sp, #48]
    bl dw_stat_exists
    cbz x0, 1f
    ldr x0, [sp, #48]
    mov x1, x19
    bl SYM(path_real)
    cmp x0, #0
    cset x0, eq
    b 99f

1:  stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
2:  add x0, sp, #48
    add x1, sp, #80
    bl dw_file_name
    cbz x0, 3f
    add x0, sp, #96
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0]
3:  add x0, sp, #48
    add x1, sp, #64
    bl dw_parent_dir
    cbz x0, 5f
    ldr x9, [sp, #72]
    cbz x9, 5f
    ldr x0, [sp, #64]
    bl dw_stat_exists
    cbz x0, 4f
    ldr x0, [sp, #64]
    add x1, sp, #120
    bl SYM(path_real)
    cbnz x0, 90f
    b 10f
4:  ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #48]
    b 2b
5:  ADDR x0, dw_s_dot
    add x1, sp, #120
    bl SYM(file_canon_dir)
    cbnz x0, 90f

10: // Re-append tail segments in reverse
    ldp x21, x22, [sp, #(96 + WV_PTR)]
11: cbz x22, 20f
    sub x22, x22, #1
    add x9, x21, x22, lsl #4
    ldp x0, x1, [sp, #120]
    ldp x2, x3, [x9]
    add x4, sp, #136
    bl dw_join_path
    ldp x9, x10, [sp, #136]
    stp x9, x10, [sp, #120]
    b 11b

20: ldp x9, x10, [sp, #120]
    stp x9, x10, [x19]
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// dw_sha256_prefixed(x0=p, x1=n, x2=STR* out): formats "sha256:<64hex>" in arena
dw_sha256_prefixed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    bl dw_sha256_hex
    mov x20, x0
    mov x0, #80
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, #71
    stp x9, x10, [x19]
    ADDR x1, dw_s_sha256_pfx
    mov x2, #7
    bl dw_memcpy
    ldr x0, [x19]
    add x0, x0, #7
    mov x1, x20
    mov x2, #64
    bl dw_memcpy
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_parse_jv_str_arr(x0=const JSONV* root, x1=key_cstr, x2=DVEC* out) -> 1 ok (missing -> empty), 0 bad type
dw_parse_jv_str_arr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // root
    mov x20, x1                     // key_cstr
    mov x21, x2                     // out DVEC*
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x0, x20
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl SYM(jsonv_get)
    cbz x0, 8f                      // missing -> empty array ok!
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 9f
    ldp x19, x20, [x0, #JV_A]       // elems, count
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    mov x9, #JV_SIZE
    madd x10, x22, x9, x19
    ldr x11, [x10, #JV_KIND]
    cmp x11, #JV_STR
    b.ne 9f
    mov x0, x21
    mov x1, #16
    bl dw_vec_push
    mov x9, #JV_SIZE
    madd x10, x22, x9, x19
    ldp x11, x12, [x10, #JV_A]
    stp x11, x12, [x0]
    add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_parse_stored_action(x0=line_p, x1=line_n, x2=STORED_ACTION* out) -> 1 ok, 0 err
dw_parse_stored_action:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] JSONV root (24B)
    // [sp, #56..87] JSONV_ERR (32B)
    mov x19, x2                     // out
    mov x20, x0
    stp x0, x1, [sp, #96]
    mov x0, x19
    mov x1, #SA_SIZE
    bl dw_memzero
    ldp x0, x1, [sp, #96]
    add x2, sp, #32
    add x3, sp, #56
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 9f

    // Required strings: path, op, before_hash
    add x0, sp, #32
    ADDR x1, dw_s_k_path
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_PATH_P]

    add x0, sp, #32
    ADDR x1, dw_s_k_op
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_OP_P]

    add x0, sp, #32
    ADDR x1, dw_s_k_bhash
    mov x2, #11
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_BHASH_P]

    // Optional strings: backup_path, rename_to
    add x0, sp, #32
    ADDR x1, dw_s_k_bpath
    mov x2, #11
    bl SYM(jsonv_get)
    cbz x0, 1f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 1f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_BPATH_P]
1:  add x0, sp, #32
    ADDR x1, dw_s_k_rto
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 2f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 2f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_RTO_P]

2:  // Arrays: db_snapshots, db_snapshot_sha256
    add x0, sp, #32
    ADDR x1, dw_s_k_dbsnaps
    add x2, x19, #SA_SNAPS_PTR
    bl dw_parse_jv_str_arr
    cbz x0, 9f
    add x0, sp, #32
    ADDR x1, dw_s_k_dbshas
    add x2, x19, #SA_SHAS_PTR
    bl dw_parse_jv_str_arr
    cbz x0, 9f
    mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// dw_make_undo_step_c(x0=STORED_ACTION* rec, x1=status_cstr, x2=STR* bak_or_0, x3=UNDO_STEP* out)
dw_make_undo_step_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x9, x10, [x19, #SA_PATH_P]
    stp x9, x10, [x22, #US_PATH_P]
    ldp x9, x10, [x19, #SA_OP_P]
    stp x9, x10, [x22, #US_OP_P]
    mov x0, x20
    bl dw_c_len
    stp x20, x0, [x22, #US_ST_P]
    cbz x21, 1f
    ldp x9, x10, [x21]
    stp x9, x10, [x22, #US_BAK_P]
    b 2f
1:  stp xzr, xzr, [x22, #US_BAK_P]
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_read_verified_backup(x0=STORED_ACTION* rec, x1=STR* backup, x2=STR* bytes_out, x3=UNDO_STEP* err_step) -> 1 ok, 0 err
dw_read_verified_backup:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]  tmp STR
    // [sp, #64..79]  sha STR
    // [sp, #80..103] SBUF
    mov x19, x0                     // rec
    mov x20, x1                     // backup STR*
    mov x21, x2                     // bytes_out
    mov x22, x3                     // err_step

    ldr x0, [x20]
    bl dw_stat_exists
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, dw_s_us_nobak
    mov x2, #0
    mov x3, x22
    bl dw_make_undo_step_c
    mov x0, #0
    b 99f

1:  ldr x0, [x20]
    mov x1, x21
    bl SYM(file_map)
    cbz x0, 2f
    add x1, sp, #48
    bl SYM(error_os)
    add x0, sp, #80
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_us_rdbak
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    add x1, sp, #48
    bl dw_sb_to_str
    ldp x9, x10, [x19, #SA_PATH_P]
    stp x9, x10, [x22, #US_PATH_P]
    ldp x9, x10, [x19, #SA_OP_P]
    stp x9, x10, [x22, #US_OP_P]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x22, #US_ST_P]
    ldp x9, x10, [x20]
    stp x9, x10, [x22, #US_BAK_P]
    mov x0, #0
    b 99f

2:  ldr x9, [x19, #SA_BHASH_N]
    cbz x9, 8f
    ldp x0, x1, [x21]
    add x2, sp, #64
    bl dw_sha256_prefixed
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x19, #SA_BHASH_P]
    bl dw_str_eq
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, dw_s_us_hshmis
    mov x2, x20
    mov x3, x22
    bl dw_make_undo_step_c
    mov x0, #0
    b 99f

8:  mov x0, #1
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_undo_plan_one(x0=STR* repo_root, x1=STR* run_dir, x2=STR* backups_dir, x3=STORED_ACTION* rec, x4=UNDO_STEP* out)
dw_undo_plan_one:
    sub sp, sp, #(368 + STAT_STRUCT + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   target STR
    // [sp, #96..111]  backup STR
    // [sp, #112..127] bak_bytes STR
    // [sp, #128..143] live_bytes STR
    // [sp, #144..159] cand STR
    // [sp, #160..175] canon_cand STR
    // [sp, #176..191] canon_run STR
    // [sp, #192..207] joined STR / snap_path STR
    // [sp, #208..223] tmp STR / sha STR
    // [sp, #224..247] SBUF
    // [sp, #248..255] bak_mode (u64, -1 if none)
    // [sp, #256..263] snap_idx
    // [sp, #264..279] rel_bak STR
    // [sp, #368..]    stat1, [sp, #(368+STAT_STRUCT)..] stat2
    mov x19, x0                     // repo_root
    mov x20, x1                     // run_dir
    mov x21, x2                     // backups_dir
    mov x22, x3                     // rec
    mov x23, x4                     // out UNDO_STEP*

    // 1. Validate rec.path
    ldp x0, x1, [x22, #SA_PATH_P]
    bl dw_has_path_traversal
    cbz x0, 1f
    mov x24, x0
    add x0, sp, #224
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_inv_act
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    stp xzr, xzr, [x23, #US_BAK_P]
    b 99f

1:  ldp x0, x1, [x19]
    ldp x2, x3, [x22, #SA_PATH_P]
    add x4, sp, #80                 // target
    bl dw_join_path

    // rel_backup = backup_path or path
    ldp x9, x10, [x22, #SA_BPATH_P]
    cbnz x9, 2f
    ldp x9, x10, [x22, #SA_PATH_P]
2:  stp x9, x10, [sp, #264]
    mov x0, x9
    mov x1, x10
    bl dw_has_path_traversal
    cbz x0, 3f
    mov x24, x0
    add x0, sp, #224
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_inv_bak
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    stp xzr, xzr, [x23, #US_BAK_P]
    b 99f

3:  ldp x0, x1, [x21]
    ldp x2, x3, [sp, #264]
    add x4, sp, #96                 // backup
    bl dw_join_path

    // 2. op == "rename" && rename_to != None
    ldp x0, x1, [x22, #SA_OP_P]
    ADDR x2, dw_s_op_rename
    bl dw_str_eq_c
    cbz x0, 30f
    ldr x9, [x22, #SA_RTO_P]
    cbz x9, 30f

    mov x0, x22
    add x1, sp, #96
    add x2, sp, #112
    mov x3, x23
    bl dw_read_verified_backup
    cbz x0, 99f

    // candidate = (rt.is_abs || rt.starts_with(run_dir)) ? rt : repo_root/rt
    ldp x24, x25, [x22, #SA_RTO_P]
    cbz x25, 11f
    ldrb w9, [x24]
    cmp w9, #'/'
    b.eq 10f
    mov x0, x24
    mov x1, x25
    ldp x2, x3, [x20]
    bl dw_path_starts_with
    cbnz x0, 10f
11: ldp x0, x1, [x19]
    mov x2, x24
    mov x3, x25
    add x4, sp, #144
    bl dw_join_path
    b 12f
10: // Copy NUL-terminated rt into cand
    add x0, x25, #1
    bl SYM(arena_alloc)
    stp x0, x25, [sp, #144]
    mov x1, x24
    mov x2, x25
    bl dw_memcpy

12: // Containment check: canon_cand starts_with canon_run
    add x0, sp, #144
    add x1, sp, #160
    bl dw_canon_existing_or_parent
    cbz x0, 13f
    ldr x0, [x20]
    add x1, sp, #176
    bl SYM(path_real)
    cbnz x0, 13f
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #176]
    bl dw_path_starts_with
    cbnz x0, 14f

13: // Outside run_dir!
    add x0, sp, #224
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_rto_out
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    ldp x9, x10, [x22, #SA_RTO_P]
    stp x9, x10, [x23, #US_BAK_P]
    b 99f

14: // If candidate exists -> verify sha256 against before_hash
    ldr x0, [sp, #144]
    bl dw_stat_exists
    cbz x0, 16f
    ldr x0, [sp, #144]
    add x1, sp, #128
    bl SYM(file_map)
    cbz x0, 15f
    add x1, sp, #208
    bl SYM(error_os)
    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_rto_rd
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    ldp x9, x10, [x22, #SA_RTO_P]
    stp x9, x10, [x23, #US_BAK_P]
    b 99f

15: ldr x9, [x22, #SA_BHASH_N]
    cbz x9, 155f
    ldp x0, x1, [sp, #128]
    add x2, sp, #208
    bl dw_sha256_prefixed
    ldp x0, x1, [sp, #208]
    ldp x2, x3, [x22, #SA_BHASH_P]
    bl dw_str_eq
    cbnz x0, 155f
    mov x0, x22
    ADDR x1, dw_s_us_rto_hsh
    add x2, x22, #SA_RTO_P
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f
155: mov x0, x22
    ADDR x1, dw_s_us_would
    add x2, x22, #SA_RTO_P
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

16: // Candidate missing -> fallback to backup vs live target
    ldr x0, [sp, #80]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 17f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #112]
    bl dw_str_eq
    cbz x0, 17f
    mov x0, x22
    ADDR x1, dw_s_us_idemp
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f
17: mov x0, x22
    ADDR x1, dw_s_us_would
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

30: // 3. op == "db_exec"
    ldp x0, x1, [x22, #SA_OP_P]
    ADDR x2, dw_s_op_dbexec
    bl dw_str_eq_c
    cbz x0, 50f

    ldp x24, x25, [x22, #SA_SNAPS_PTR]
    cbnz x25, 31f
    mov x0, x22
    ADDR x1, dw_s_us_nosnaps
    mov x2, #0
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

31: // Join db_snapshots with ","
    add x0, sp, #224
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x26, #0
32: cmp x26, x25
    b.hs 33f
    cbz x26, 325f
    add x0, sp, #224
    mov w1, #','
    bl SYM(doc_sb_byte)
325: add x9, x24, x26, lsl #4
    add x0, sp, #224
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x26, x26, #1
    b 32b
33: add x0, sp, #224
    add x1, sp, #192                // joined STR
    bl dw_sb_to_str

    // Check sha count mismatch
    ldr x9, [x22, #SA_SHAS_LEN]
    cbz x9, 34f
    cmp x9, x25
    b.eq 34f
    mov x0, x22
    ADDR x1, dw_s_us_shacnt
    add x2, sp, #192
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

34: // Verify each snapshot
    mov x26, #0
35: cmp x26, x25
    b.hs 39f
    add x9, x24, x26, lsl #4        // &snaps[idx]
    ldp x0, x1, [x9]
    bl dw_has_path_traversal
    cbz x0, 36f
    mov x20, x0
    add x0, sp, #224
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_inv_snap
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x20
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    add x9, x24, x26, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x23, #US_BAK_P]
    b 99f

36: add x9, x24, x26, lsl #4
    ldp x0, x1, [x19]
    ldp x2, x3, [x9]
    add x4, sp, #144                // snap_path
    bl dw_join_path
    ldr x0, [sp, #144]
    bl dw_stat_exists
    cbnz x0, 37f
    mov x0, x22
    ADDR x1, dw_s_us_nosnap
    add x2, sp, #144
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

37: ldr x9, [x22, #SA_SHAS_LEN]
    cmp x26, x9
    b.hs 38f
    ldr x0, [sp, #144]
    add x1, sp, #128
    bl SYM(file_map)
    cbz x0, 375f
    add x1, sp, #208
    bl SYM(error_os)
    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_rdsnap
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x23, #US_BAK_P]
    b 99f

375: ldp x0, x1, [sp, #128]
    add x2, sp, #208
    bl dw_sha256_prefixed
    ldr x9, [x22, #SA_SHAS_PTR]
    add x9, x9, x26, lsl #4
    ldp x0, x1, [sp, #208]
    ldp x2, x3, [x9]
    bl dw_str_eq
    cbnz x0, 38f
    // failed_snapshot_sha_mismatch:<rel_snap>
    add x0, sp, #224
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_shamis
    bl SYM(doc_sb_put_c)
    add x9, x24, x26, lsl #4
    add x0, sp, #224
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    add x1, sp, #208
    bl dw_sb_to_str
    ldp x9, x10, [x22, #SA_PATH_P]
    stp x9, x10, [x23, #US_PATH_P]
    ldp x9, x10, [x22, #SA_OP_P]
    stp x9, x10, [x23, #US_OP_P]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x23, #US_ST_P]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x23, #US_BAK_P]
    b 99f

38: add x26, x26, #1
    b 35b

39: mov x0, x22
    ADDR x1, dw_s_us_would
    add x2, sp, #192
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

50: // 4. Default file/chmod restore
    mov x0, x22
    add x1, sp, #96
    add x2, sp, #112
    mov x3, x23
    bl dw_read_verified_backup
    cbz x0, 99f

    // Read backup mode (stat)
    mov x9, #-1
    str x9, [sp, #248]
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, 51f
    add x9, sp, #368
    DW_LOAD_MODE w10, x9
    and w10, w10, #07777
    str x10, [sp, #248]

51: // Check live target matches backup_bytes AND mode
    ldr x0, [sp, #80]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 55f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #112]
    bl dw_str_eq
    cbz x0, 55f
    ldr x24, [sp, #248]
    tbnz x24, #63, 54f              // no backup mode -> match
    ldr x0, [sp, #80]
    add x1, sp, #(368 + STAT_STRUCT)
    bl SYM(sys_stat)
    tbnz x0, #63, 55f
    add x9, sp, #(368 + STAT_STRUCT)
    DW_LOAD_MODE w10, x9
    and w10, w10, #07777
    cmp x10, x24
    b.ne 55f
54: mov x0, x22
    ADDR x1, dw_s_us_idemp
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f
55: mov x0, x22
    ADDR x1, dw_s_us_would
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c

99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT + STAT_STRUCT)
    ret

// dw_undo_step_kind(x0=p, x1=n) -> 0 restored, 1 skipped, 2 failed
dw_undo_step_kind:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, dw_s_us_restored
    bl dw_str_eq_c
    cbnz x0, 0f
    mov x0, x19
    mov x1, x20
    ADDR x2, dw_s_us_would
    bl dw_str_eq_c
    cbnz x0, 0f
    mov x0, x19
    mov x1, x20
    ADDR x2, dw_s_us_idemp
    bl dw_str_eq_c
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, dw_s_us_noop
    bl dw_str_eq_c
    cbnz x0, 1f
    mov x0, #2
    b 9f
0:  mov x0, #0
    b 9f
1:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_try_ws_for_undo(x0=cli_db_or_0, x1=DW_PREP* out) -> 1 found, 0 no_ws, -1 NOT_MINE
dw_try_ws_for_undo:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..95]   DOC_WS (64B)
    // [sp, #96..159]  META_INFO (64B)
    // [sp, #160..175] tmp STR
    mov x19, x0                     // cli_db_or_0
    mov x20, x1                     // out DW_PREP*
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
    mov x1, #0                      // report_err = 0
    add x2, sp, #32
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #2
    b.ne 97f
    ldr x9, [sp, #(32 + DWS_FOUND)]
    cbz x9, 90f                     // no workspace!

    ldp x9, x10, [sp, #(32 + DWS_BD_P)]
    stp x9, x10, [x20, #(DWP_SU + SU_DIR)]
    add x0, x20, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_redirect
    add x2, sp, #160
    bl dw_join_c
    ldr x0, [sp, #160]
    bl dw_stat_exists
    cbnz x0, 97f

    add x0, x20, #(DWP_SU + SU_DIR)
    mov x1, #0
    cmp x19, #0
    cset x2, ne
    add x3, sp, #184
    bl SYM(doc_config_says_no_db)
    tbnz x0, #63, 97f

    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, sp, #96
    bl SYM(doc_read_metadata_json)
    cbnz x0, 97f

    cbz x19, 2f
    ldr x9, [sp, #(32 + DWS_IS_STD)]
    cbz x9, 97f
    ldp x9, x10, [sp, #(32 + DWS_DB_P)]
    stp x9, x10, [x20, #(DWP_SU + SU_DB)]
    add x0, x20, #(DWP_SU + SU_DB)
    add x1, x20, #DWP_DBNAME
    bl dw_file_name
    cbnz x0, 3f
    ADDR x9, dw_s_beads_db
    mov x10, #8
    stp x9, x10, [x20, #DWP_DBNAME]
    b 3f
2:  ldp x9, x10, [sp, #(96 + MI_DB_P)]
    cbnz x9, 21f
    ADDR x9, dw_s_beads_db
    mov x10, #8
21: stp x9, x10, [x20, #DWP_DBNAME]
    ldp x0, x1, [x20, #(DWP_SU + SU_DIR)]
    mov x2, x9
    mov x3, x10
    add x4, x20, #(DWP_SU + SU_DB)
    bl dw_join_path
3:  mov x0, #1
    b 99f
90: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// FN(doc_run_undo)(x0=LINE* line, x1=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_undo)
    sub sp, sp, #576
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..255]  DW_PREP (160B)
    // [sp, #256..271] req_id STR
    // [sp, #272..287] repo_root STR
    // [sp, #288..303] runs_root STR
    // [sp, #304..319] run_id STR
    // [sp, #320..335] run_dir STR
    // [sp, #336..351] backups_dir / actions_path STR
    // [sp, #352..367] actions_bytes / reason STR
    // [sp, #368..383] ev_inner / line STR
    // [sp, #384..407] actions DVEC (STORED_ACTION)
    // [sp, #408..431] steps DVEC (UNDO_STEP)
    // [sp, #432..455] SBUF
    // [sp, #456..463] has_ws
    // [sp, #464..471] is_json
    // [sp, #472..479] dry_run
    // [sp, #480..487] restored_cnt
    // [sp, #488..495] skipped_cnt
    // [sp, #496..503] failed_cnt
    mov x19, x0                     // line
    mov x20, x1                     // cli_db_or_0

    ldr w9, [x19, #L_NWORDS]
    cmp w9, #1
    b.ne 97f
    ldr x9, [x19, #L_WORDS]
    ldr x21, [x9]
    mov x0, x21
    bl dw_c_len
    stp x21, x0, [sp, #256]         // req_id

    // Parse flags: dry_run, is_json
    mov x0, x19
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #472]

    mov x0, x19
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x21, x0
    mov x0, x19
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x21, x21, x0
    cbnz x21, 1f
    bl SYM(doc_env_is_json)
    mov x21, x0
1:  cmp x21, #0
    cset x21, ne
    str x21, [sp, #464]

    // Discover workspace (optional for doctor undo!)
    mov x0, x20
    add x1, sp, #96
    bl dw_try_ws_for_undo
    cmn x0, #1
    b.eq 97f
    str x0, [sp, #456]              // has_ws (0 or 1)
    cbz x0, 5f

    // Workspace found: live undo checks Gate 3 sync.merge_pending FIRST!
    ldr x9, [sp, #472]              // dry_run
    cbnz x9, 3f
    add x0, sp, #(96 + DWP_SU + SU_DB)
    add x1, sp, #352
    add x2, sp, #368
    bl dw_mutation_merge_pending
    cbz x0, 3f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldr x9, [sp, #464]
    cbz x9, 2f
    add x0, sp, #352
    ADDR x1, dw_s_gate_mp
    add x2, sp, #368
    bl dw_emit_refuse_envelope
    b 99f
2:  ADDR x0, dw_s_op_undo
    add x1, sp, #352
    ADDR x2, dw_s_gate_mp
    bl dw_emit_refuse_text
    b 99f

3:  // repo_root = parent(beads_dir)
    add x0, sp, #(96 + DWP_SU + SU_DIR)
    add x1, sp, #272
    bl dw_parent_dir
    cbnz x0, 6f
    ldp x9, x10, [sp, #(96 + DWP_SU + SU_DIR)]
    stp x9, x10, [sp, #272]
    b 6f

5:  // No workspace: repo_root = getcwd()
    ADDR x0, dw_s_dot
    add x1, sp, #272
    bl SYM(file_canon_dir)
    cbnz x0, 97f

6:  // runs_root = $BR_DOCTOR_RUNS_DIR/runs if non-empty, else <repo_root>/.doctor/runs
    ADDR x0, dw_env_runs_dir
    bl SYM(env_find)
    cbz x0, 7f
    ldrb w9, [x0]
    cbz w9, 7f
    mov x21, x0
    bl dw_c_len
    stp x21, x0, [sp, #336]
    add x0, sp, #336
    ADDR x1, dw_s_runs
    add x2, sp, #288
    bl dw_join_c
    b 8f
7:  add x0, sp, #272
    ADDR x1, dw_s_dot_doctor_runs
    add x2, sp, #288
    bl dw_join_c

8:  // Resolve run_id
    ldp x0, x1, [sp, #256]
    ADDR x2, dw_s_latest
    bl dw_str_eq_c
    cbz x0, 10f
    add x0, sp, #288
    add x1, sp, #304
    bl dw_find_latest_run
    cbnz x0, 12f
    // No runs found!
    ldr x9, [sp, #456]
    cbz x9, 9f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
9:  ADDR x0, dw_s_undo_noruns
    mov x1, #dw_s_undo_noruns_len
    bl SYM(error_internal)
    b 99f

10: ldp x0, x1, [sp, #256]
    bl dw_valid_run_id
    cbnz x0, 11f
    ldr x9, [sp, #456]
    cbz x9, 105f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
105: ADDR x0, dw_s_fld_run_id
    ADDR x1, dw_s_undo_badid
    mov x2, #dw_s_undo_badid_len
    bl SYM(error_validation)
    b 99f
11: ldp x9, x10, [sp, #256]
    stp x9, x10, [sp, #304]

12: // run_dir = runs_root / run_id
    ldp x0, x1, [sp, #288]
    ldp x2, x3, [sp, #304]
    add x4, sp, #320
    bl dw_join_path
    ldr x0, [sp, #320]
    bl dw_stat_is_dir
    cbnz x0, 15f
    // run-id not found!
    ldr x9, [sp, #456]
    cbz x9, 13f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
13: add x0, sp, #432
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_undo_nf1
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_put)
    add x0, sp, #432
    ADDR x1, dw_s_undo_nf2
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_put)
    add x0, sp, #432
    add x1, sp, #352
    bl dw_sb_to_str
    ldp x0, x1, [sp, #352]
    bl SYM(error_internal)
    b 99f

15: // Live undo creates a PID-stamped undo run dir -> NOT_MINE before touching anything!
    ldr x9, [sp, #472]
    cbz x9, 97f

    // Dry-run: read actions.jsonl (empty if ENOENT)
    stp xzr, xzr, [sp, #384]
    str xzr, [sp, #400]             // actions DVEC
    stp xzr, xzr, [sp, #408]
    str xzr, [sp, #424]             // steps DVEC

    add x0, sp, #320
    ADDR x1, dw_s_actions_jsonl
    add x2, sp, #336
    bl dw_join_c
    ldr x0, [sp, #336]
    add x1, sp, #352
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 25f
    cbnz x0, 97f

    // Split non-empty lines and parse each STORED_ACTION
    ldp x21, x22, [sp, #352]        // p, n
    mov x23, #0                     // i
20: cmp x23, x22
    b.hs 25f
    mov x24, x23
21: cmp x23, x22
    b.hs 22f
    ldrb w9, [x21, x23]
    cmp w9, #10
    b.eq 22f
    add x23, x23, #1
    b 21b
22: sub x10, x23, x24
    add x9, x21, x24
    stp x9, x10, [sp, #368]
    add x0, sp, #368
    bl SYM(text_trim)
    ldr x9, [sp, #376]
    cbz x9, 23f
    add x0, sp, #384
    mov x1, #SA_SIZE
    bl dw_vec_push
    mov x25, x0
    ldp x0, x1, [sp, #368]
    mov x2, x25
    bl dw_parse_stored_action
    cbz x0, 97f
23: cmp x23, x22
    b.hs 25f
    add x23, x23, #1
    b 20b

25: // Plan each action in REVERSE order
    add x0, sp, #320
    ADDR x1, dw_s_backups
    add x2, sp, #336                // backups_dir
    bl dw_join_c

    ldp x21, x22, [sp, #(384 + WV_PTR)]
26: cbz x22, 30f
    sub x22, x22, #1
    add x0, sp, #408
    mov x1, #US_SIZE
    bl dw_vec_push
    mov x23, x0                     // UNDO_STEP*
    mov x9, #SA_SIZE
    madd x3, x22, x9, x21           // &actions[i]
    add x0, sp, #272                // repo_root
    add x1, sp, #320                // run_dir
    add x2, sp, #336                // backups_dir
    mov x4, x23
    bl dw_undo_plan_one
    b 26b

30: // Dry-run planning succeeded! Touch HOLD_TWO if workspace exists, tally & render
    ldr x9, [sp, #456]
    cbz x9, 31f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

31: stp xzr, xzr, [sp, #480]        // restored=0, skipped=0
    str xzr, [sp, #496]             // failed=0
    ldp x21, x22, [sp, #(408 + WV_PTR)]
32: cbz x22, 35f
    ldp x0, x1, [x21, #US_ST_P]
    bl dw_undo_step_kind
    add x9, sp, #480
    ldr x10, [x9, x0, lsl #3]
    add x10, x10, #1
    str x10, [x9, x0, lsl #3]
    add x21, x21, #US_SIZE
    sub x22, x22, #1
    b 32b

35: ldr x9, [sp, #464]              // is_json
    cbz x9, 45f

    // JSON br.doctor.undo.v1
    add x0, sp, #432
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_uj_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_3
    bl SYM(doc_sb_put_c)
    ldp x21, x22, [sp, #(408 + WV_PTR)]
    cbnz x22, 36f
    add x0, sp, #432
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 40f
36: add x0, sp, #432
    ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x23, #0
37: cbz x22, 39f
    cbz x23, 375f
    add x0, sp, #432
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
375: add x0, sp, #432
    ADDR x1, dw_s_uj_s1
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [x21, #US_PATH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_s2
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [x21, #US_OP_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_s3
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [x21, #US_ST_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_s4
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x21, #US_BAK_P]
    cbnz x1, 38f
    add x0, sp, #432
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 385f
38: add x0, sp, #432
    bl SYM(doc_sb_jstr)
385: add x0, sp, #432
    ADDR x1, dw_s_uj_s5
    bl SYM(doc_sb_put_c)
    add x21, x21, #US_SIZE
    sub x22, x22, #1
    mov x23, #1
    b 37b
39: add x0, sp, #432
    ADDR x1, dw_s_nl_ind2_rb
    bl SYM(doc_sb_put_c)

40: add x0, sp, #432
    ADDR x1, dw_s_uj_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [sp, #480]
    bl SYM(doc_sb_u64)
    add x0, sp, #432
    ADDR x1, dw_s_uj_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [sp, #488]
    bl SYM(doc_sb_u64)
    add x0, sp, #432
    ADDR x1, dw_s_uj_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [sp, #496]
    bl SYM(doc_sb_u64)
    add x0, sp, #432
    ADDR x1, dw_s_nl_rbrace_nl
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(432 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

45: // Text: "doctor undo <run_id>: restored=R skipped=S failed=F\n"
    ADDR x0, dw_s_ut_1
    mov x1, #dw_s_ut_1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #304]
    bl SYM(out_bytes)
    ADDR x0, dw_s_ut_2
    mov x1, #dw_s_ut_2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #480]
    bl SYM(out_u64)
    ADDR x0, dw_s_ut_3
    mov x1, #dw_s_ut_3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #488]
    bl SYM(out_u64)
    ADDR x0, dw_s_ut_4
    mov x1, #dw_s_ut_4_len
    bl SYM(out_bytes)
    ldr x0, [sp, #496]
    bl SYM(out_u64)
    ADDR x0, dw_s_nl_one
    mov x1, #1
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
    add sp, sp, #576
    ret
END(doc_run_undo)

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

RODATA
// Section 8-10 RODATA strings
dw_env_runs_dir:            .asciz "BR_DOCTOR_RUNS_DIR="
dw_env_br_out_fmt:          .asciz "BR_OUTPUT_FORMAT="
dw_env_toon_def:            .asciz "TOON_DEFAULT_FORMAT="
dw_s_dot:                   .asciz "."
dw_s_nl_one:                .asciz "\n"
dw_s_colon_sp:              .asciz ": "
dw_s_rbrace_nl:             .asciz "}\n"
dw_s_empty_obj:             .asciz "{}"
dw_s_config_yaml:           .asciz "config.yaml"
dw_s_metadata_json:         .asciz "metadata.json"
dw_s_write_lock:            .asciz ".write.lock"
dw_s_dot_gitignore:         .asciz ".gitignore"
dw_s_dot_doctor:            .asciz ".doctor"
dw_s_dot_doctor_sl:         .asciz ".doctor/"
dw_s_sl_dot_doctor:         .asciz "/.doctor"
dw_s_sl_dot_doctor_sl:      .asciz "/.doctor/"
dw_s_dot_doctor_runs:       .asciz ".doctor/runs"
dw_s_runs:                  .asciz "runs"
dw_s_latest:                .asciz "latest"
dw_s_backups:               .asciz "backups"
dw_s_actions_jsonl:         .asciz "actions.jsonl"
dw_s_ver_fail_suf:          .asciz ".verification-failed.json"
dw_s_fp_suf:                .asciz ".fingerprint.json"
dw_s_pre_repidx:            .asciz ".pre-repair-indexes"
dw_s_absolute:              .asciz "absolute"
dw_s_path_trav:             .asciz "path_traversal"
dw_s_op_repair:             .asciz "--repair"
dw_s_op_repidx:             .asciz "--repair-indexes"
dw_s_op_undo:               .asciz "doctor undo"
dw_s_op_rename:             .asciz "rename"
dw_s_op_dbexec:             .asciz "db_exec"
dw_s_sha256_pfx:            .asciz "sha256:"

// YAML scan errors
dw_s_yaml_flow1:            .asciz "did not find expected node content at line "
dw_s_yaml_flow2:            .asciz ", while parsing a flow node"
dw_s_yaml_map1:             .asciz "mapping values are not allowed in this context at line "

// Bad config/metadata JSON report strings
dw_s_bcm_open:              .asciz "{\"ok\":false,\"checks\":["
dw_s_bcm_cfg_bad1:          .asciz "{\"name\":\"config.yaml\",\"status\":\"warn\",\"message\":"
dw_s_bcm_cfg_m1:            .asciz "config.yaml is malformed YAML: "
dw_s_bcm_cfg_m2:            .asciz ". Operator must fix manually; doctor never auto-rewrites config."
dw_s_bcm_cfg_bad2:          .asciz ",\"details\":{\"path\":"
dw_s_bcm_cfg_bad3:          .asciz ",\"parse_error\":"
dw_s_bcm_cfg_bad4:          .asciz ",\"recommended_fix\":"
dw_s_bcm_open_pfx:          .asciz "Open "
dw_s_bcm_cfg_fix:           .asciz " in an editor and fix the YAML; see the parse_error field for the precise location."
dw_s_bcm_cfg_ok1:           .asciz "{\"name\":\"config.yaml\",\"status\":\"ok\",\"message\":\"config.yaml parses cleanly ("
dw_s_bcm_cfg_ok2:           .asciz " bytes)\",\"details\":{\"path\":"
dw_s_bcm_cfg_ok3:           .asciz ",\"bytes\":"
dw_s_bcm_cfg_ok4:           .asciz ",\"finding_id\":\"fm-configs-yaml-malformed\"}},"
dw_s_bcm_cfg_abs:           .asciz "{\"name\":\"config.yaml\",\"status\":\"ok\",\"message\":\"No .beads/config.yaml present (project config is optional)\",\"details\":{\"finding_id\":\"fm-configs-yaml-malformed\"}},"
dw_s_bcm_meta_abs:          .asciz "{\"name\":\"metadata.json\",\"status\":\"ok\",\"message\":\"No .beads/metadata.json present (br uses defaults: beads.db + issues.jsonl)\",\"details\":{\"finding_id\":\"fm-configs-metadata-json-stale\"}},"
dw_s_bcm_meta_bad1:         .asciz "{\"name\":\"metadata.json\",\"status\":\"warn\",\"message\":"
dw_s_bcm_meta_m1:           .asciz "metadata.json is malformed JSON: "
dw_s_bcm_meta_bad2:         .asciz ",\"details\":{\"path\":"
dw_s_bcm_meta_bad3:         .asciz ",\"reason\":\"parse_error\",\"parse_error\":"
dw_s_bcm_meta_fix:          .asciz " in an editor and fix the JSON; see parse_error for the precise location."
dw_s_bcm_meta_tail:         .asciz ",\"finding_id\":\"fm-configs-metadata-json-stale\"}},"
dw_s_bcm_chk3_1:            .asciz "{\"name\":\"metadata\",\"status\":\"error\",\"message\":"
dw_s_bcm_err_yaml:          .asciz "Failed to read metadata.json: YAML error: "
dw_s_bcm_err_json:          .asciz "Failed to read metadata.json: JSON error: "
dw_s_bcm_chk3_2:            .asciz ",\"details\":{\"finding_id\":\"fm-configs-metadata-json-stale\"}}]}\n"

// Concurrency lost startup strings
dw_s_refusing_sp:           .asciz "Refusing "
dw_s_cl_mid1:               .asciz ": workspace write lock at "
dw_s_cl_mid2:               .asciz " is held by another process"
dw_s_cl_j1:                 .asciz "{\n  \"ok\": false,\n  \"exit_code\": 5,\n  \"code\": \"concurrency_lost\",\n  \"message\": "
dw_s_cl_j2:                 .asciz ",\n  \"detail\": "
dw_s_cl_j3:                 .asciz ",\n  \"lock_path\": "
TEXT_LIT dw_s_cl_txt_mid,   ". Wait for the other br invocation to finish or pass --lock-timeout to wait longer. Underlying error: "

// Shared refuse envelope & text strings
dw_s_ref_j1:                .asciz "{\"ok\":false,\"exit_code\":4,\"code\":\"refused_unsafe\",\"message\":"
dw_s_ref_j2:                .asciz ",\"gate\":"
dw_s_ref_j3:                .asciz ",\"evidence\":{"
dw_s_ref_j4:                .asciz "},\"recovery_audit\":{\"phase\":\"doctor.refuse_gate\",\"action\":\"gate:"
dw_s_ref_j5:                .asciz "\",\"outcome\":\"refused\",\"reason\":"
dw_s_ref_j6:                .asciz "}}\n"
TEXT_LIT dw_s_err_refusing, "Error: Refusing "
TEXT_LIT dw_s_gate_eq,      " (gate="
dw_s_gate_sd:               .asciz "schema_version_downgrade"
dw_s_gate_fp:               .asciz "recovery_fingerprint_integrity"
dw_s_gate_mp:               .asciz "sync.merge_pending"

// Gate 1: schema_version_downgrade
dw_s_sd_r1:                 .asciz "doctor: database schema_version="
dw_s_sd_r2:                 .asciz " > binary schema_version=19 (running an older br against a newer db is unsafe; upgrade br first)"
dw_s_sd_ev1:                .asciz "\"gate\":\"schema_version_downgrade\",\"db_path\":"
dw_s_sd_ev2:                .asciz ",\"db_schema_version\":"
dw_s_sd_ev3:                .asciz ",\"binary_schema_version\":19"

// Gate 2: recovery_fingerprint_integrity
dw_s_k_artifact:            .asciz "artifact"
dw_s_k_sha256:              .asciz "sha256"
TEXT_LIT dw_s_fp_trav_rsn,  "fingerprint artifact path must stay inside the recovery directory"
TEXT_LIT dw_s_fp_reg_rsn,   "fingerprint artifact with sha256 must be a regular file"
dw_s_fp_insp_pfx:           .asciz "could not inspect artifact: "
dw_s_fp_read_pfx:           .asciz "could not read artifact: "
dw_s_fp_sha_m1:             .asciz "sha256 mismatch (expected "
dw_s_fp_sha_m2:             .asciz ", found "
dw_s_fp_r1:                 .asciz "doctor: "
dw_s_fp_r2:                 .asciz " recovery backup(s) diverged from recorded fingerprints; refusing --repair"
dw_s_fp_ev1:                .asciz "\"gate\":\"recovery_fingerprint_integrity\",\"recovery_dir\":"
dw_s_fp_ev2:                .asciz ",\"mismatched_artifacts\":["
dw_s_fp_it1:                .asciz "{\"artifact\":"
dw_s_fp_it2:                .asciz ",\"fingerprint\":"
dw_s_fp_it3:                .asciz ",\"reason\":"

// Gate 3: sync.merge_pending
TEXT_LIT dw_s_mp_unopen,    "Database error: could not open database"
TEXT_LIT dw_s_mp_rem_ro,    "Restore read-only access to the database family and rerun `br doctor` before attempting repair."
TEXT_LIT dw_s_mp_hint_indet,"\"schema_user_version\":null,\"schema_expected\":19,\"schema_state\":\"indeterminate\""
dw_s_mp_sch_mm:             .asciz "Schema version mismatch: expected 19, found "
dw_s_mp_13_1:               .asciz "The checkpointed database header is still at schema "
dw_s_mp_13_2:               .asciz " while this binary expects 19, so a schema migration is unfinished \342\200\224 read access is not the problem. Run `br doctor migrate-schema plan`, then `br doctor migrate-schema apply --plan-token <token>` using the token that plan prints; `plan` re-reads the effective version and says so if no migration is actually needed. Do not run generic `br doctor --repair` first: it rebuilds from JSONL and cannot finish a migration."
dw_s_mp_old_1:              .asciz "The database header is at schema "
dw_s_mp_old_2:              .asciz ", which predates the reviewed migration range (13, 14, 15, 16, 17, 18), so `br doctor migrate-schema` will refuse it. Recreate the workspace from its JSONL export instead: `br init` in a fresh directory, then `br import`."
dw_s_mp_new_1:              .asciz "The database header is at schema "
dw_s_mp_new_2:              .asciz ", newer than the 19 this binary supports, so it was written by a newer `br`. Upgrade with `br upgrade` rather than repairing \342\200\224 an older binary must not migrate a newer database."
dw_s_mp_hu_pfx:             .asciz "\"schema_user_version\":"
dw_s_mp_hu_unfin:           .asciz ",\"schema_expected\":19,\"schema_state\":\"migration_unfinished\""
dw_s_mp_hu_old:             .asciz ",\"schema_expected\":19,\"schema_state\":\"older_than_reviewed_range\""
dw_s_mp_hu_new:             .asciz ",\"schema_expected\":19,\"schema_state\":\"newer_than_binary\""
dw_s_mp_unk_r1:             .asciz "could not prove that no sync merge is pending ("
dw_s_mp_unk_r2:             .asciz "); doctor mutation fails closed"
dw_s_mp_unk_r2_sp:          .asciz "); doctor mutation fails closed, and this database's schema version says repair is not the command that clears it"
dw_s_mp_ev_unk1:            .asciz "\"gate\":\"sync.merge_pending\",\"finding\":\"sync.merge_pending\",\"pending\":\"unknown\",\"database_path\":"
dw_s_mp_ev_unk2:            .asciz ",\"inspection_error\":"
dw_s_mp_ev_unk3:            .asciz ",\"remediation\":"
dw_s_k_smp_v1:              .asciz "sync_merge_pending_v1"
dw_s_k_smp_v2:              .asciz "sync_merge_pending_v2"
dw_s_k_smp_both:            .asciz "sync_merge_pending_v1,sync_merge_pending_v2"
dw_s_cond_malf:             .asciz "malformed"
dw_s_cond_leg:              .asciz "legacy"
dw_s_mp_both1:              .asciz "Found both legacy ("
dw_s_mp_both2:              .asciz ") and current ("
dw_s_mp_both3:              .asciz ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
dw_s_mp_dup1:               .asciz "Found "
dw_s_mp_dupl2:              .asciz " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
dw_s_mp_dupc2:              .asciz " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT dw_s_mp_leg_empty, "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT dw_s_mp_leg_ok,    "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
TEXT_LIT dw_s_mp_cur_empty, "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT dw_s_mp_cur_eobj,  "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"
TEXT_LIT dw_s_mp_cur_other, "Current pending sync-merge receipt requires explicit `br sync --merge` reconciliation"
dw_s_mp_pend_tail:          .asciz "; only `br sync --merge` may reconcile this state before generic doctor mutation"
dw_s_mp_ev_p1:              .asciz "\"gate\":\"sync.merge_pending\",\"finding\":\"sync.merge_pending\",\"pending\":true,\"state\":{\"condition\":"
dw_s_mp_ev_p2:              .asciz ",\"metadata_key\":"
dw_s_mp_ev_p3:              .asciz ",\"diagnostic\":"
dw_s_mp_ev_p4:              .asciz "},\"database_path\":"
dw_s_mp_ev_p5:              .asciz ",\"remediation\":\"Run `br sync --merge`, verify that it clears the pending receipt, then rerun the requested doctor operation.\""

// Gate 4 & 5 (--repair preservation & .doctor/.gitignore)
dw_s_pres_fp1:              .asciz "{\"ok\":false,\"exit_code\":2,\"code\":\"fix_partial\",\"report\":"
dw_s_pres_ru1:              .asciz "{\"ok\":false,\"exit_code\":4,\"code\":\"refused_unsafe\",\"report\":"
dw_s_pres_post:             .asciz ",\"post_repair\":"
dw_s_pres_fp2:              .asciz ",\"repaired\":false,\"database_verified\":true,\"preservation_verified\":false,\"verified\":false,\"dirty_preservation_warnings\":"
dw_s_pres_ru2:              .asciz ",\"repaired\":false,\"database_verified\":false,\"preservation_verified\":false,\"verified\":false,\"dirty_preservation_warnings\":"
dw_s_pres_hw:               .asciz ",\"history_preservation_warnings\":"
dw_s_pres_fp3:              .asciz ",\"recovery_audit\":{\"phase\":\"doctor.local_repair\",\"action\":\"local_repair\",\"outcome\":\"verification_failed\",\"reason\":\"Prior local-state preservation remains unverified; inspect the retained recovery files. --allow-repeated-repair does not recover or verify the missing state. No repair writes were applied.\"},\"recovery_failure_marker\":"
dw_s_pres_fp4:              .asciz ",\"message\":\"Prior local-state preservation remains unverified; inspect the retained recovery files. --allow-repeated-repair does not recover or verify the missing state. No repair writes were applied.\"}\n"
dw_s_pres_ru3:              .asciz ",\"recovery_audit\":{\"phase\":\"doctor.jsonl_rebuild\",\"action\":\"jsonl_rebuild\",\"outcome\":\"refused\",\"reason\":"
dw_s_pres_ru4:              .asciz "},\"recovery_failure_marker\":"
dw_s_pres_ru5:              .asciz ",\"message\":"
TEXT_LIT dw_s_pres_nodb_rsn,"Cannot verify previous repair preservation in --no-db (JSONL-only) mode. Database-mode verification is required after reviewing the retained recovery evidence; --allow-repeated-repair cannot waive this requirement."
dw_s_pres_ref1:             .asciz "Cannot repair: previous JSONL rebuild verification failed: prior failed recovery evidence remains at '"
dw_s_pres_ref2:             .asciz "' among "
dw_s_pres_ref3:             .asciz " preserved database-family artifact(s). Inspect and preserve the recovery evidence before rerunning with --allow-repeated-repair."

dw_s_eexist_17:             .asciz "File exists (os error 17)"
dw_s_enotdir_20:            .asciz "Not a directory (os error 20)"
dw_s_gi_append:             .asciz "\n# br doctor per-run artifacts\n.doctor/\n"
TEXT_LIT dw_s_gi_new,       "# br doctor per-run artifacts\n.doctor/\n"
TEXT_LIT dw_s_rundir_enotdir, "Cannot run doctor --repair without a reversible repair session: failed to create doctor run directory (I/O error: Not a directory (os error 20)). No repair writes were applied. Set BR_DOCTOR_RUNS_DIR to a writable directory if the workspace is read-only."
dw_s_rundir_p1:             .asciz "Cannot run doctor --repair without a reversible repair session: failed to create doctor run directory (I/O error: "
dw_s_rundir_p2:             .asciz "). No repair writes were applied. Set BR_DOCTOR_RUNS_DIR to a writable directory if the workspace is read-only."

// Section 9: --repair-indexes strings + 55 index names
TEXT_LIT dw_s_ri_dry1,      "[dry-run] Would snapshot "
TEXT_LIT dw_s_ri_dry2,      " -> "
TEXT_LIT dw_s_ri_dry3,      " and REINDEX every user index on the issues family\n"
TEXT_LIT dw_s_ri_live1,     "\342\234\223 doctor --repair-indexes: REINDEX completed on 44 user indexes (pre-snapshot retained at "
dw_s_blocks:                .asciz "blocks"
dw_s_parent_child:          .asciz "parent-child"
dw_s_cond_blocks:           .asciz "conditional-blocks"
dw_s_waits_for:             .asciz "waits-for"
dw_s_closed:                .asciz "closed"
dw_s_tombstone:             .asciz "tombstone"
dw_s_open:                  .asciz "open"

dw_in_01: .asciz "idx_blocked_cache_blocked_at"
dw_in_02: .asciz "sqlite_autoindex_blocked_issues_cache_1"
dw_in_03: .asciz "idx_capacity_exemption_history_issue"
dw_in_04: .asciz "idx_capacity_exemptions_capacity"
dw_in_05: .asciz "sqlite_autoindex_capacity_exemptions_1"
dw_in_06: .asciz "idx_capacity_occupancy_actor"
dw_in_07: .asciz "idx_capacity_occupancy_harness"
dw_in_08: .asciz "idx_capacity_occupancy_session"
dw_in_09: .asciz "sqlite_autoindex_capacity_occupancy_1"
dw_in_10: .asciz "sqlite_autoindex_child_counters_1"
dw_in_11: .asciz "idx_close_metadata_bypassed"
dw_in_12: .asciz "idx_close_metadata_recorded_at"
dw_in_13: .asciz "sqlite_autoindex_close_metadata_1"
dw_in_14: .asciz "idx_comments_created_at"
dw_in_15: .asciz "idx_comments_issue"
dw_in_16: .asciz "idx_config_key"
dw_in_17: .asciz "idx_dependencies_blocking"
dw_in_18: .asciz "idx_dependencies_depends_on"
dw_in_19: .asciz "idx_dependencies_depends_on_type"
dw_in_20: .asciz "idx_dependencies_issue"
dw_in_21: .asciz "idx_dependencies_thread"
dw_in_22: .asciz "idx_dependencies_type"
dw_in_23: .asciz "sqlite_autoindex_dependencies_1"
dw_in_24: .asciz "idx_dirty_issues_marked_at"
dw_in_25: .asciz "sqlite_autoindex_dirty_issues_1"
dw_in_26: .asciz "idx_events_actor"
dw_in_27: .asciz "idx_events_created_at"
dw_in_28: .asciz "idx_events_issue"
dw_in_29: .asciz "idx_events_type"
dw_in_30: .asciz "sqlite_autoindex_export_hashes_1"
dw_in_31: .asciz "idx_gate_result_history_issue"
dw_in_32: .asciz "idx_gate_result_history_scope"
dw_in_33: .asciz "idx_gate_results_issue"
dw_in_34: .asciz "sqlite_autoindex_gate_results_1"
dw_in_35: .asciz "idx_issues_assignee"
dw_in_36: .asciz "idx_issues_content_hash"
dw_in_37: .asciz "idx_issues_created_at"
dw_in_38: .asciz "idx_issues_defer_until"
dw_in_39: .asciz "idx_issues_due_at"
dw_in_40: .asciz "idx_issues_ephemeral"
dw_in_41: .asciz "idx_issues_external_ref_unique"
dw_in_42: .asciz "idx_issues_issue_type"
dw_in_43: .asciz "idx_issues_list_active_order"
dw_in_44: .asciz "idx_issues_pinned"
dw_in_45: .asciz "idx_issues_priority"
dw_in_46: .asciz "idx_issues_ready"
dw_in_47: .asciz "idx_issues_status"
dw_in_48: .asciz "idx_issues_status_priority_created"
dw_in_49: .asciz "idx_issues_tombstone"
dw_in_50: .asciz "idx_issues_updated_at"
dw_in_51: .asciz "sqlite_autoindex_issues_1"
dw_in_52: .asciz "idx_labels_issue"
dw_in_53: .asciz "idx_labels_label"
dw_in_54: .asciz "sqlite_autoindex_labels_1"
dw_in_55: .asciz "idx_metadata_key"

// Section 10: doctor undo strings
dw_s_k_path:                .asciz "path"
dw_s_k_op:                  .asciz "op"
dw_s_k_bhash:               .asciz "before_hash"
dw_s_k_bpath:               .asciz "backup_path"
dw_s_k_rto:                 .asciz "rename_to"
dw_s_k_dbsnaps:             .asciz "db_snapshots"
dw_s_k_dbshas:              .asciz "db_snapshot_sha256"
dw_s_fld_run_id:            .asciz "run_id"
TEXT_LIT dw_s_undo_noruns,  "doctor: no runs found in .doctor/runs/"
TEXT_LIT dw_s_undo_badid,   "must be a single doctor run identifier; path separators and absolute paths are refused"
dw_s_undo_nf1:              .asciz "doctor: run-id `"
dw_s_undo_nf2:              .asciz "` not found at "
dw_s_us_restored:           .asciz "restored"
dw_s_us_would:              .asciz "would_restore"
dw_s_us_idemp:              .asciz "skipped_idempotent"
dw_s_us_noop:               .asciz "skipped_no_op"
dw_s_us_nobak:              .asciz "failed_no_backup"
dw_s_us_rdbak:              .asciz "failed_read_backup:"
dw_s_us_hshmis:             .asciz "failed_hash_mismatch"
dw_s_us_inv_act:            .asciz "failed_invalid_action_path:"
dw_s_us_inv_bak:            .asciz "failed_invalid_backup_path:"
dw_s_us_rto_out:            .asciz "failed_invalid_rename_to:outside_run_dir:"
dw_s_us_rto_rd:             .asciz "failed_read_rename_to:"
dw_s_us_rto_hsh:            .asciz "failed_hash_mismatch_rename_to"
dw_s_us_nosnaps:            .asciz "skipped_no_snapshots"
dw_s_us_shacnt:             .asciz "failed_snapshot_sha_count_mismatch"
dw_s_us_inv_snap:           .asciz "failed_invalid_snapshot_path:"
dw_s_us_nosnap:             .asciz "failed_no_snapshot"
dw_s_us_rdsnap:             .asciz "failed_read_snapshot:"
dw_s_us_shamis:             .asciz "failed_snapshot_sha_mismatch:"
dw_s_uj_1:                  .asciz "{\n  \"schema_version\": \"br.doctor.undo.v1\",\n  \"run_id\": "
dw_s_uj_2:                  .asciz ",\n  \"run_dir\": "
dw_s_uj_3:                  .asciz ",\n  \"undo_run_id\": null,\n  \"dry_run\": true,\n  \"steps\": "
dw_s_uj_s1:                 .asciz "    {\n      \"path\": "
dw_s_uj_s2:                 .asciz ",\n      \"op\": "
dw_s_uj_s3:                 .asciz ",\n      \"status\": "
dw_s_uj_s4:                 .asciz ",\n      \"backup_used\": "
dw_s_uj_s5:                 .asciz "\n    }"
dw_s_uj_4:                  .asciz ",\n  \"restored\": "
dw_s_uj_5:                  .asciz ",\n  \"skipped\": "
dw_s_uj_6:                  .asciz ",\n  \"failed\": "
TEXT_LIT dw_s_ut_1,         "doctor undo "
TEXT_LIT dw_s_ut_2,         ": restored="
TEXT_LIT dw_s_ut_3,         " skipped="
TEXT_LIT dw_s_ut_4,         " failed="

RELRO
.macro DW_IDX_SPEC name, tbl, ncols, takes, c0=0, c1=0, c2=0, c3=0, c4=0, c5=0
    .quad \name
    .quad \tbl
    .byte \ncols, \takes, \c0, \c1, \c2, \c3, \c4, \c5
    .quad 0
.endm

.p2align 3
dw_indexes_tbl:
    DW_IDX_SPEC dw_in_01, dw_ct_00, 1, TAKES_ALL,       2
    DW_IDX_SPEC dw_in_02, dw_ct_00, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_03, dw_ct_01, 2, TAKES_ALL,       1, COL_ROWID
    DW_IDX_SPEC dw_in_04, dw_ct_02, 2, TAKES_ALL,       1, 2
    DW_IDX_SPEC dw_in_05, dw_ct_02, 3, TAKES_ALL,       0, 1, 2
    DW_IDX_SPEC dw_in_06, dw_ct_03, 1, TAKES_KNOWN,     1
    DW_IDX_SPEC dw_in_07, dw_ct_03, 1, TAKES_KNOWN,     3
    DW_IDX_SPEC dw_in_08, dw_ct_03, 1, TAKES_KNOWN,     4
    DW_IDX_SPEC dw_in_09, dw_ct_03, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_10, dw_ct_04, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_11, dw_ct_05, 1, TAKES_ONE,       4
    DW_IDX_SPEC dw_in_12, dw_ct_05, 1, TAKES_ALL,       7
    DW_IDX_SPEC dw_in_13, dw_ct_05, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_14, dw_ct_06, 1, TAKES_ALL,       4
    DW_IDX_SPEC dw_in_15, dw_ct_06, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_16, dw_ct_07, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_17, dw_ct_08, 2, TAKES_BLOCKING,  1, 0
    DW_IDX_SPEC dw_in_18, dw_ct_08, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_19, dw_ct_08, 2, TAKES_ALL,       1, 2
    DW_IDX_SPEC dw_in_20, dw_ct_08, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_21, dw_ct_08, 1, TAKES_SAID,      6
    DW_IDX_SPEC dw_in_22, dw_ct_08, 1, TAKES_ALL,       2
    DW_IDX_SPEC dw_in_23, dw_ct_08, 3, TAKES_ALL,       0, 1, 2
    DW_IDX_SPEC dw_in_24, dw_ct_09, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_25, dw_ct_09, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_26, dw_ct_10, 1, TAKES_SAID,      3
    DW_IDX_SPEC dw_in_27, dw_ct_10, 1, TAKES_ALL,       7
    DW_IDX_SPEC dw_in_28, dw_ct_10, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_29, dw_ct_10, 1, TAKES_ALL,       2
    DW_IDX_SPEC dw_in_30, dw_ct_11, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_31, dw_ct_12, 2, TAKES_ALL,       1, COL_ROWID
    DW_IDX_SPEC dw_in_32, dw_ct_12, 5, TAKES_ALL,       1, 2, 3, 4, COL_ROWID
    DW_IDX_SPEC dw_in_33, dw_ct_13, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_34, dw_ct_13, 3, TAKES_ALL,       0, 1, 2
    DW_IDX_SPEC dw_in_35, dw_ct_14, 1, TAKES_KNOWN,     10
    DW_IDX_SPEC dw_in_36, dw_ct_14, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_37, dw_ct_14, 1, TAKES_ALL,       13
    DW_IDX_SPEC dw_in_38, dw_ct_14, 1, TAKES_KNOWN,     20
    DW_IDX_SPEC dw_in_39, dw_ct_14, 1, TAKES_KNOWN,     19
    DW_IDX_SPEC dw_in_40, dw_ct_14, 1, TAKES_ONE,       33
    DW_IDX_SPEC dw_in_41, dw_ct_14, 1, TAKES_KNOWN,     21
    DW_IDX_SPEC dw_in_42, dw_ct_14, 1, TAKES_ALL,       9
    DW_IDX_SPEC dw_in_43, dw_ct_14, 2, TAKES_ACTIVE,    8, 13
    DW_IDX_SPEC dw_in_44, dw_ct_14, 1, TAKES_ONE,       34
    DW_IDX_SPEC dw_in_45, dw_ct_14, 1, TAKES_ALL,       8
    DW_IDX_SPEC dw_in_46, dw_ct_14, 3, TAKES_OPEN,      7, 8, 13
    DW_IDX_SPEC dw_in_47, dw_ct_14, 1, TAKES_ALL,       7
    DW_IDX_SPEC dw_in_48, dw_ct_14, 3, TAKES_ALL,       7, 8, 13
    DW_IDX_SPEC dw_in_49, dw_ct_14, 1, TAKES_TOMBSTONE, 7
    DW_IDX_SPEC dw_in_50, dw_ct_14, 1, TAKES_ALL,       15
    DW_IDX_SPEC dw_in_51, dw_ct_14, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_52, dw_ct_15, 1, TAKES_ALL,       0
    DW_IDX_SPEC dw_in_53, dw_ct_15, 1, TAKES_ALL,       1
    DW_IDX_SPEC dw_in_54, dw_ct_15, 2, TAKES_ALL,       0, 1
    DW_IDX_SPEC dw_in_55, dw_ct_16, 1, TAKES_ALL,       0
    .quad 0, 0, 0, 0

NOTE_STACK
