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
#include "engine.h"
#include "ddb.h"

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
#define SA_ATBL_P       128
#define SA_ATBL_N       136
#define SA_APRED_P      144
#define SA_APRED_N      152
#define SA_SIZE         160

// REPAIR_RPT (144 bytes; matches cmd_doctor.S)
#define RR_CHECKS_PTR   0
#define RR_CHECKS_LEN   8
#define RR_CHECKS_CAP   16
#define RR_ANO_PTR      24
#define RR_ANO_LEN      32
#define RR_ANO_CAP      40
#define RR_TEXT_P       48
#define RR_TEXT_N       56
#define RR_JSON_P       64
#define RR_JSON_N       72
#define RR_SELJL_P      80
#define RR_SELJL_N      88
#define RR_OK           96
#define RR_NO_DB        104
#define RR_HAS_NON_OK   112
#define RR_HAS_ERR      120
#define RR_ENG_PTR      128
#define RR_SIZE         144

// CHECK_ITEM (64 bytes; matches cmd_doctor.S)
#define CHK_NAME_P      0
#define CHK_NAME_N      8
#define CHK_MSG_P       16
#define CHK_MSG_N       24
#define CHK_DET_P       32
#define CHK_DET_N       40
#define CHK_STATUS      48
#define CHK_SIZE        64

// REPAIR_SESS (128 bytes): per-run .doctor/runs/<run-id>/ session
#define RS_REPO_P       0
#define RS_REPO_N       8
#define RS_RUNID_P      16
#define RS_RUNID_N      24
#define RS_RUNDIR_P     32
#define RS_RUNDIR_N     40
#define RS_BAKDIR_P     48
#define RS_BAKDIR_N     56
#define RS_ACT_P        64
#define RS_ACT_N        72
#define RS_FIXER_P      80
#define RS_FIXER_N      88
#define RS_ACT_FD       96
#define RS_DRY_RUN      104
#define RS_START_NS     112
#define RS_HAS_ENV_DIR  120
#define RS_SIZE         128

// Mutate op kinds for dw_mutate_file
#define MUT_WRITE       0
#define MUT_APPEND      1
#define MUT_CHMOD       2
#define MUT_RENAME      3
#define MUT_WRITE_MODE  4

// LEGACY_PRE (96 bytes): pre-state for one path in dw_record_legacy_begin/finish
#define LP_PATH_P       0
#define LP_PATH_N       8
#define LP_BAK_ABS_P    16
#define LP_BAK_ABS_N    24
#define LP_BAK_REL_P    32
#define LP_BAK_REL_N    40
#define LP_BHASH_P      48
#define LP_BHASH_N      56
#define LP_BYTES_P      64
#define LP_BYTES_N      72
#define LP_EXISTED      80
#define LP_MODE         88
#define LP_SIZE         96

// DB_ACT_REC (160 bytes): input to dw_append_db_action
#define DAR_PATH_P      0
#define DAR_PATH_N      8
#define DAR_BHASH_P     16
#define DAR_BHASH_N     24
#define DAR_AHASH_P     32
#define DAR_AHASH_N     40
#define DAR_START_NS    48
#define DAR_END_NS      56
#define DAR_TBL_P       64
#define DAR_TBL_N       72
#define DAR_PRED_P      80
#define DAR_PRED_N      88
#define DAR_SNAP_P      96
#define DAR_SNAP_N      104
#define DAR_SSHA_P      112
#define DAR_SSHA_N      120
#define DAR_SIZE        128

// SNAP_REQ (64 bytes): input to dw_write_db_snapshot
#define SR_TBL_P        0
#define SR_TBL_N        8
#define SR_PRED_P       16
#define SR_PRED_N       24
#define SR_COLS         32      // const char *const * (NULL-terminated)
#define SR_ROWS         40      // const DROW *const *
#define SR_NROWS        48
#define SR_PK_ROWID     56      // 1 if col 0 is INTEGER PRIMARY KEY (NULL -> rowid)
#define SR_SIZE         64

// EARLY_ST (240 bytes): tracks early + local repair outcomes
#define ES_GITIGNORE    0
#define ES_MERGE_ART    8
#define ES_STARTUP_C    16
#define ES_REC_AGED     24
#define ES_EXPORT_HASH  32
#define ES_BASE_SYM     40
#define ES_BASE_STALE   48
#define ES_ORPHAN_TMP   56
#define ES_JL_EOF_NL    64
#define ES_JL_BOM       72
#define ES_JL_CRLF      80
#define ES_JL_WW        88
#define ES_CFG_SECRET   96
#define ES_INNER_GI     104     // 0=none, 1=Created, 2=Appended
#define ES_DIRTY_ORP    112
#define ES_CMT_ORP      120
#define ES_LBL_ORP      128
#define ES_DEP_ORP      136
#define ES_WAL_CHKPT    144
#define ES_NULL_DEF     152
#define ES_DB_VACUUM    160
#define ES_LOC_BLK      168
#define ES_LOC_REIDX    176
#define ES_LOC_VAC      184
#define ES_LOC_Q_PTR    192
#define ES_LOC_Q_LEN    200
#define ES_LOC_Q_CAP    208
#define ES_SIZE         224

// REB_RES (144 bytes): DoctorRepairResult for JSONL rebuild
#define RBR_IMPORTED    0
#define RBR_SKIPPED     8
#define RBR_FK_CLEAN    16
#define RBR_KEPT        24      // IMPORT_KEPT *: what came along of the old database
#define RBR_DIRTY_W_PTR 40      // DVEC of STR (dirty_preservation_warnings)
#define RBR_DIRTY_W_LEN 48
#define RBR_DIRTY_W_CAP 56
#define RBR_HIST_W_PTR  64      // DVEC of STR (history_preservation_warnings)
#define RBR_HIST_W_LEN  72
#define RBR_HIST_W_CAP  80
#define RBR_VBAK_PTR    88      // DVEC of STR (raw JSON objects for verified_backups)
#define RBR_VBAK_LEN    96
#define RBR_VBAK_CAP    104
#define RBR_FAIL_MK_P   112
#define RBR_FAIL_MK_N   120
#define RBR_SIZE        128

#define CH_PAGER        0
#define CH_DB           8
#define CH_SETUP        16
#define CH_ACTOR        24
#define CH_NOW          40
#define CH_WISH         56
#define CH_SIZE         64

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
#define JV_NULL         0
#define JV_BOOL         1
#define JV_U64          2
#define JV_I64          3
#define JV_F64          4
#define JV_STR          5
#define JV_ARRAY        6
#define JV_OBJECT       7
#define JV_KIND         0
#define JV_A            8
#define JV_B            16
#define JV_SIZE         24
#define JVKV_KEY_P      0
#define JVKV_KEY_N      8
#define JVKV_VAL        16
#define JVKV_SIZE       40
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

// LOG_WIT (64 bytes): LogicalDatabaseWitness
#define LW_UVER         0       // u64 user_version
#define LW_SCHEMA_P     8       // const uint8_t * (64 hex)
#define LW_CONT_P       16      // const uint8_t * (64 hex)
#define LW_TBLS_PTR     24      // DVEC of TW_SIZE
#define LW_TBLS_LEN     32
#define LW_TBLS_CAP     40
#define LW_IC_P         48      // STR integrity_check
#define LW_IC_N         56
#define LW_SIZE         64

// MIG_FORECAST (64 bytes): MigrationForecast / Effects
#define MF_FROM         0       // u64
#define MF_TO           8       // u64 (19)
#define MF_CHASH_CNT    16      // u64 content_hash_rows_rebuilt
#define MF_GATE_HIST    24      // u64 gate_result_history_created (0/1)
#define MF_PREREQ_ADD   32      // u64 prerequisites_column_added (0/1)
#define MF_DEP_KEY      40      // u64 dependency_type_key_added (0/1)
#define MF_POST_MAINT   48      // u64 post_migration_maintenance(_completed) (0/1)
#define MF_LEGACY_V15   56      // u64 0 (no legacy_v15_conversion)
#define MF_SIZE         64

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
BSS_SYM(dw_run_id_counter, 8, 3)
BSS_SYM(dw_g_rich, 8, 3)                // 1: a terminal reads the answer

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
    CMP_ABS x21, w9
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
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_dw_nodb)
    ldr x9, [x9]
    cbz x9, 0f
    tst x1, #HOLD_OPENERS_EX
    b.ne 0f
    orr x1, x1, #HOLD_OPENERS_SH    // br has opened it
0:
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    ldr x0, [x19, #SU_DB]
    cbz x0, 1f
    bl SYM(ddb_opened_write)
1:  add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE)
    ret

// dw_settings_said(x0 = const STR *folder): the tracker's settings can't be read: keeps br's error for the end of the command (fault_keep). NOT_MINE
dw_settings_said:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x19, [x0]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x1, x19
    bl SYM(setup_open_abroad)
    mov x0, #NOT_MINE
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

BSS_SYM(g_dw_nodb, 8, 3)            // 1: with --no-db, where br opens the database to see whether a merge waits
    TEXT

// dw_nodb_says(x0 = text, x1 = text): "Refusing no-DB mutation because ..", and these two, the second a STR: br's error for a database that it can't ask about a waiting merge
//   [sp, #16] x0, x1  [sp, #32] SBUF
.p2align 2
dw_nodb_says:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #32
    mov x1, #320
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, dw_s_nodb_shut
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldr x1, [sp, #16]
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldr x9, [sp, #24]
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(32 + WV_PTR)]
    bl SYM(error_sync_conflict)
    ldp x29, x30, [sp], #64
    ret

// dw_db_error(x0 = const STR *) -> status: what the engine says of a database that it can't open
.p2align 2
dw_db_error:
    ADDR x9, SYM(g_dw_nodb)
    ldr x9, [x9]
    cbz x9, 1f
    mov x1, x0
    ADDR x0, dw_s_dbe
    b dw_nodb_says
1:  ldp x0, x1, [x0]
    b SYM(error_database)

// dw_nodb_gate(x0 = SETUP *) -> 0 go on, a status with br's error out, or NOT_MINE: with --no-db br asks the database for a waiting merge before `doctor migrate-schema` begins,
// if the file starts as one
//   x19 setup  x20, x21 the file  [sp, #40] STR, a path  [sp, #56] STR, a file
.p2align 2
dw_nodb_gate:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x0, [x19, #SU_DB]
    add x1, sp, #56
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x20, x21, [sp, #56]
    cmp x21, #16
    b.lo 8f
    mov x0, x20
    bl dw_is_magic
    cbz x0, 8f
    cmp x21, #100
    b.hs 3f
    add x0, x19, #SU_DB             // beside a log: not measured
    ADDR x1, dw_suf_wal
    add x2, sp, #40
    bl dw_join_cat_c
    ldr x0, [sp, #40]
    bl dw_stat_exists
    cbnz x0, 7f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ADDR x9, dw_s_no_schema
    mov x10, #dw_s_no_schema_len
    stp x9, x10, [sp, #56]
    ADDR x0, dw_s_sync_pre
    add x1, sp, #56
    bl dw_nodb_says
    b 9f
3:  ADDR x9, SYM(g_dw_nodb)
    mov x10, #1
    str x10, [x9]
    mov x0, x19
    bl dw_plan_unopened
    cbnz x0, 9f
    mov x0, x19
    bl dw_engine_refuses
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

RODATA
dw_s_sync_pre:      .asciz "Sync conflict: "
TEXT_LIT dw_s_no_schema, "Pending sync-merge state is unknown because the database schema is missing or unreadable"
TEXT
.p2align 2

// dw_engine_refuses(x0 = SETUP *) -> 0, or the status with br's error out: the engine can't open the database
dw_engine_refuses:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR why
    mov x19, x0
    add x1, sp, #32
    bl SYM(heal_engine_says)
    cbz x0, 9f
    mov x20, x0
    cmp x20, #1
    b.ne 0f
    bl dw_nodb_asked                // not measured with --no-db
    cbnz x0, 9f
0:  mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    cmp x20, #1
    b.ne 1f
    bl SYM(error_database_busy_recovery)
    b 9f
1:  add x0, sp, #32
    bl dw_db_error
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_nodb_asked() -> NOT_MINE where br has opened the database for --no-db, else 0
dw_nodb_asked:
    ADDR x9, SYM(g_dw_nodb)
    ldr x9, [x9]
    cmp x9, #0
    csetm x0, ne
    ret

// dw_is_magic(x0 = the first 16 bytes) -> 1 if a database begins with them
dw_is_magic:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldrb w9, [x0, #15]
    cbnz w9, 1f
    mov x1, #15
    ADDR x2, dw_s_magic
    bl dw_str_eq_c
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret

// dw_log_state(x0 = const SETUP *) -> 0 if the engine takes the database to be without a log, 1 if the log has no index, 2 for one with its index and no transaction,
// 3 for any other. Used for a database whose first page isn't whole
dw_log_state:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #64]
    // [sp, #32]: STR path, [sp, #48]: STR content
    mov x19, x0
    add x0, x19, #SU_DB
    ADDR x1, dw_suf_wal
    add x2, sp, #32
    bl dw_join_cat_c
    ldr x0, [sp, #32]
    add x1, sp, #48
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 7f
    cbnz x0, 8f
    ldp x20, x9, [sp, #48]
    cmp x9, #32
    b.lo 7f
    b.hi 8f
    ldr w9, [x20]
    cbz w9, 7f
    ldr x21, [x20, #16]             // its salts
    add x0, x19, #SU_DB
    ADDR x1, dw_suf_shm
    add x2, sp, #32
    bl dw_join_cat_c
    ldr x0, [sp, #32]
    add x1, sp, #48
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 6f
    cbnz x0, 8f
    ldp x20, x9, [sp, #48]
    cmp x9, #32768
    b.ne 8f
    ldr x9, [x20, #32]
    cmp x9, x21
    b.ne 8f
    ldr w9, [x20, #16]              // the last frame of a transaction
    cbnz w9, 8f
    mov x10, #0
1:  ldr x9, [x20, x10]              // it is there twice
    add x11, x20, x10
    ldr x11, [x11, #48]
    cmp x9, x11
    b.ne 8f
    add x10, x10, #8
    cmp x10, #48
    b.lo 1b
    mov x0, #2
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #3
9:  ldr x21, [sp, #64]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_plan_unopened(x0 = const SETUP *) -> 0, or the status with br's error out: the engine opens the database to read it, and the file is empty, too short, or none.
// NOT_MINE where a rollback journal has to do with it
dw_plan_unopened:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR content, [sp, #64]: STR path, [sp, #80]: STR beside, [sp, #96]: SBUF
    mov x19, x0
    ldr x0, [x19, #SU_DB]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x20, x21, [sp, #48]
    cbz x21, 2f
    cmp x21, #100
    b.lo 2f
    mov x0, x20
    bl dw_is_magic
    cbz x0, 1f
    cmp x21, #4096
    b.hs 8f
    mov x0, x19
    ldrb w9, [x20, #16]             // the size of a page: 4096, or it isn't known here
    ldrb w10, [x20, #17]
    orr w9, w10, w9, lsl #8
    cmp w9, #4096
    b.ne 8f
    bl dw_log_state                 // for a page that is too short it counts what the log is
    mov x22, x0
    b 4f
1:
2:  mov x22, #0
4:  add x0, x19, #SU_DB
    ADDR x1, dw_suf_journal
    add x2, sp, #64
    bl dw_join_cat_c
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 5f
    cbnz x0, 7f
    ldr x9, [sp, #88]
    cbnz x9, 7f
5:  cmp x22, #1
    b.ne 50f
    bl dw_nodb_asked
    cbnz x0, 9f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    bl SYM(error_database_busy_recovery)
    b 9f
50: add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    cbnz x21, 51f
    add x0, sp, #96
    ADDR x1, (dw_s_unable1 + 16)    // without "Database error: "
    bl SYM(doc_sb_put_c)
    ldr x0, [x19, #SU_DB]
    add x1, sp, #64
    bl SYM(policy_canonical_path)
    cbnz x0, 7f
    add x0, sp, #96
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov w1, #'\''
    bl SYM(doc_sb_byte)
    b 6f
51: add x0, sp, #96
    ADDR x1, dw_s_malformed
    bl SYM(doc_sb_put_c)
    cmp x21, #100
    b.hs 52f
    add x0, sp, #96
    ADDR x1, dw_s_small1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, dw_s_small2
    bl SYM(doc_sb_put_c)
    b 6f
52: mov x0, x20
    bl dw_is_magic
    cbnz x0, 53f
    add x0, sp, #96
    ADDR x1, dw_s_no_magic
    bl SYM(doc_sb_put_c)
    b 6f
53: cmp x22, #2
    b.hi 7f
    b.eq 54f
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, dw_s_snapshot
    bl SYM(doc_sb_put_c)
    b 6f
54: add x0, sp, #96
    ADDR x1, dw_s_short1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, dw_s_short2
    bl SYM(doc_sb_put_c)
6:  mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #96
    bl dw_db_error
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

RODATA
dw_s_snapshot:      .asciz "database is busy (snapshot conflict on pages: page 1 > snapshot db_size 0 (latest: 0))"
dw_s_magic:         .asciz "SQLite format 3"
dw_s_malformed:     .asciz "database disk image is malformed: "
dw_s_small1:        .asciz "database file too small for header: "
dw_s_small2:        .asciz " bytes (< 100)"
dw_s_no_magic:      .asciz "invalid database header: invalid database header magic"
dw_s_short1:        .asciz "short read fetching committed page 1: got "
dw_s_short2:        .asciz " of 4096"
TEXT
.p2align 2

// dw_jsonl_place(x0 = DW_PREP *, x1 = the name in metadata.json, x2 = its length, or 0, x3 = the DOC_WS with the database behind --db, if there is one): SU_JSONL as br
// finds the file. 0, or NOT_MINE for heal, the only one that reads it, where it may lie elsewhere
dw_jsonl_place:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x0, dw_env_jsonl
    bl dw_env_nonempty
    cbnz x0, 7f
    cbz x20, 3f
    mov x0, x20
    mov x1, x21
    ADDR x2, dw_s_issues_jsonl
    bl dw_str_eq_c
    cbnz x0, 3f
    mov x0, x20
    mov x1, x21
    bl SYM(jsonl_excluded)
    cbnz x0, 3f
    ldrb w9, [x20]
    cmp w9, #'/'
    b.eq 7f
    mov x0, x20
    mov x1, x21
    ADDR x2, dw_s_dotdot
    bl dw_contains_c
    cbnz x0, 7f
    ldp x0, x1, [x19, #(DWP_SU + SU_DIR)]
    mov x2, x20
    mov x3, x21
    add x4, x19, #(DWP_SU + SU_JSONL)
    bl dw_join_path
    b 8f
3:  ldr x9, [x22, #DWS_DB_P]
    cbz x9, 31f
    ldp x9, x10, [x22, #DWS_JL_P]   // beside the database behind --db
    stp x9, x10, [x19, #(DWP_SU + SU_JSONL)]
    b 8f
31: add x0, x19, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_issues_jsonl
    add x2, x19, #(DWP_SU + SU_JSONL)
    bl dw_join_c
    ldr x0, [x19, #(DWP_SU + SU_JSONL)]
    bl dw_stat_is_reg
    cbnz x0, 8f
    add x0, x19, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_beads_jsonl
    add x2, sp, #48
    bl dw_join_c
    ldr x0, [sp, #48]
    bl dw_stat_is_reg
    cbz x0, 8f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x19, #(DWP_SU + SU_JSONL)]
    b 8f
7:  add x0, x19, #(DWP_SU + SU_DIR)
    ADDR x1, dw_s_issues_jsonl
    add x2, x19, #(DWP_SU + SU_JSONL)
    bl dw_join_c
    bl SYM(line_cmd_id)
    cmp x0, #CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    b.ne 8f
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

RODATA
dw_env_jsonl:       .asciz "BEADS_JSONL="
dw_s_beads_jsonl:   .asciz "beads.jsonl"
dw_s_dotdot:        .asciz ".."
TEXT
.p2align 2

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
    cmp x0, #1
    b.eq 94f
    cbnz x0, 97f

    // read_metadata_json
    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, sp, #112
    bl SYM(doc_read_metadata_json)
    cbnz x0, 97f

    // Resolve db_name and db_path
    ldr x9, [sp, #(48 + DWS_DB_P)]
    cbz x9, 4f
    ldp x9, x10, [sp, #(48 + DWS_DB_P)]
    stp x9, x10, [x20, #(DWP_SU + SU_DB)]
    // db_name = basename(db_path)
    mov x11, x10
3:  cbz x11, 35f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    CMP_SEP w13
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

6:  mov x0, x20
    ldp x1, x2, [sp, #(112 + MI_JL_P)]
    add x3, sp, #48
    bl dw_jsonl_place
    cbnz x0, 97f

    // Populate SU_HAS_DB, DWP_DB_EXISTS, SU_HAS_JSONL
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    str x0, [x20, #DWP_DB_EXISTS]
    str w0, [x20, #(DWP_SU + SU_HAS_DB)]
    ldr x0, [x20, #(DWP_SU + SU_JSONL)]
    bl dw_stat_is_reg
    str w0, [x20, #(DWP_SU + SU_HAS_JSONL)]

    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, x20, #(DWP_SU + SU_DB)
    ADDR x9, SYM(g_ctx)
    ldr x2, [x9, #CTX_FLAGS]
    and x2, x2, #F_JSON
    bl SYM(doc_startup_said)
    cbnz x0, 99f
    add x0, sp, #176
    bl SYM(doc_engine_state)
    mov x21, x0
    cbnz x21, 945f
    ldr x9, [x20, #DWP_DB_EXISTS]
    cbz x9, 945f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ubfx x9, x9, #1, #1             // F_NO_DB
    ldr x10, [sp, #192]
    orr x9, x9, x10
    cbz x9, 945f
    add x0, x20, #DWP_SU
    bl dw_nodb_gate
    cbnz x0, 99f
945:
    bl SYM(line_cmd_id)
    cmp x0, #CMD_DOCTOR_MIGRATE_SCHEMA_PLAN
    b.eq 98f
    cmp x0, #CMD_DOCTOR_MIGRATE_SCHEMA_APPLY
    b.eq 98f
    cmp x0, #CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER
    b.ne 95f
    cbnz x21, 97f
    b 95f
94: add x0, x20, #(DWP_SU + SU_DIR)
    bl dw_settings_said
    b 99f
95: ldr x9, [x20, #DWP_DB_EXISTS]   // heal and undo don't open this database
    cbz x9, 955f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ubfx x9, x9, #1, #1             // F_NO_DB: `br` looks for a merge that waits before doctor begins
    ldr x10, [sp, #192]
    orr x9, x9, x10
    cbz x9, 955f
    add x0, x20, #DWP_SU
    bl SYM(nodb_merge_waits)
    cbnz x0, 97f
955: mov x0, #0
    b 99f
98: cmp x21, #2
    b.eq 96f
    add x0, x20, #DWP_SU            // these two set no modes right
    add x1, sp, #176
    bl SYM(file_engine_loose)
    cmp x0, #0
    b.lt 97f
    b.eq 95b
96: ldp x0, x1, [sp, #176]
    bl SYM(error_database)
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

// dw_meta_rows_put(x0 = const DDB *, x1 = PAGER *, x2 = const DROW **, x3 = how many, x4 = const STR[2]: value, key) -> 0 or NOT_MINE:
// these rows of `metadata` get the value. Their key stays, and with it the index
dw_meta_rows_put:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] DB_VAL[2], [sp, #96..111] STR the record, [sp, #112..119] PAGER *
    str x1, [sp, #112]
    mov x20, x2
    mov x21, x3
    ldp x22, x3, [x0, #DDB_SCHEMAS]
    mov w9, #DB_VAL_TEXT
    ldp x10, x11, [x4, #16]
    str x9, [sp, #(48 + DV_TYPE)]
    stp x10, x11, [sp, #(48 + DV_PTR)]
    ldp x10, x11, [x4]
    str x9, [sp, #(48 + DV_SIZE + DV_TYPE)]
    stp x10, x11, [sp, #(48 + DV_SIZE + DV_PTR)]
    mov x19, x3
1:  cbz x19, 9f                     // the table's root
    ldp x0, x1, [x22, #DS_NAME_P]
    ADDR x2, dw_ct_16
    mov x3, #8
    bl dw_str_eq
    cbnz x0, 2f
    add x22, x22, #DS_SIZE
    sub x19, x19, #1
    b 1b
2:  ldr w19, [x22, #DS_ROOT]
    cbz w19, 9f
    add x0, sp, #48
    mov x1, #2
    add x2, sp, #96
    bl SYM(record_make)
3:  cbz x21, 8f
    ldr x9, [x20], #8
    ldr x0, [sp, #112]
    mov w1, w19
    ldr x2, [x9, #DROW_ROWID]
    add x3, sp, #96
    bl SYM(table_put)
    cbnz x0, 9f
    sub x21, x21, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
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

// dw_rules_broken(x0=DOCTOR_DB*, x1=STR *said) -> 0: each row of `issues` keeps the three rules of its table. 1: some don't, and this is what br says. NOT_MINE:
// some don't, and something else is wrong, too. The columns are where all the schemas 13 to 18 have them
//   x19 ddb  x20 said  x21 the row  x22 how many are left  x23 its values  x24 how many it has  x25 how many rows break a rule
dw_rules_broken:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #72]: DVEC sb  [sp, #96]: STR
    mov x19, x0
    mov x20, x1
    mov x25, #0
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 8f
    ldp x21, x22, [x0, #DTBL_ROWS]
1:  cbz x22, 5f
    ldp x23, x24, [x21, #DROW_VALS]
    add x21, x21, #DROW_SIZE
    sub x22, x22, #1
    cmp x24, #9
    b.lo 1b                         // without these it isn't a row of such a table
    // length(title) <= 500
    ldr x9, [x23, #(2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.eq 2f
    cmp x9, #DB_VAL_BLOB
    b.ne 3f
    ldr x9, [x23, #(2 * DV_SIZE + DV_LEN)]
    cmp x9, #500
    b.hi 4f
    b 3f
2:  ldp x9, x10, [x23, #(2 * DV_SIZE + DV_PTR)]
    mov x11, #0                     // its characters
21: cbz x10, 22f
    ldrb w12, [x9]
    add x9, x9, #1
    sub x10, x10, #1
    and w12, w12, #0xC0
    cmp w12, #0x80
    b.eq 21b
    add x11, x11, #1
    b 21b
22: cmp x11, #500
    b.hi 4f
3:  // priority >= 0 AND priority <= 4: a text is more than any number
    ldr x9, [x23, #(8 * DV_SIZE + DV_TYPE)]
    cbz x9, 31f
    cmp x9, #DB_VAL_FLOAT
    b.eq 7f
    cmp x9, #DB_VAL_INT
    b.ne 4f
    ldr x9, [x23, #(8 * DV_SIZE + DV_INT)]
    cmp x9, #4
    b.hi 4f
31: // closed with a date, a tombstone, or neither and without one
    mov x9, #0
    cmp x24, #17
    b.lo 32f
    ldr x9, [x23, #(16 * DV_SIZE + DV_TYPE)]
32: str x9, [sp, #96]
    ldr x9, [x23, #(7 * DV_SIZE + DV_TYPE)]
    cbz x9, 7f
    cmp x9, #DB_VAL_TEXT
    b.ne 33f
    ldp x0, x1, [x23, #(7 * DV_SIZE + DV_PTR)]
    ADDR x2, dw_s_tombstone_w
    mov x3, #9
    bl dw_str_eq
    cbnz x0, 1b
    ldp x0, x1, [x23, #(7 * DV_SIZE + DV_PTR)]
    ADDR x2, dw_s_closed_w
    mov x3, #6
    bl dw_str_eq
    cbz x0, 33f
    ldr x9, [sp, #96]
    cbnz x9, 1b
    b 4f
33: ldr x9, [sp, #96]
    cbz x9, 1b
4:  add x25, x25, #1
    b 1b
5:  cbz x25, 8f
    ldr w9, [x19, #DDB_FLAGS]
    tst w9, #DDB_F_CLEAN
    b.eq 7f
    ldr w1, [x19, #DDB_EFF_UVER]
    mov x0, x19
    add x2, sp, #96
    bl dw_mig_shape
    cbnz x0, 7f
    mov x9, #100                    // the engine says no more than these
    cmp x25, x9
    csel x25, x25, x9, lo
    add x0, sp, #72
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, dw_s_rules_1
    bl SYM(doc_sb_put_c)
6:  add x0, sp, #72
    ADDR x1, dw_s_rules_2
    bl SYM(doc_sb_put_c)
    subs x25, x25, #1
    b.eq 61f
    add x0, sp, #72
    ADDR x1, dw_s_rules_3
    bl SYM(doc_sb_put_c)
    b 6b
61: add x0, sp, #72
    mov w1, #'"'
    bl SYM(doc_sb_byte)
    add x0, sp, #72
    mov x1, x20
    bl dw_sb_to_str
    mov x0, #1
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dw_batch_said(): the engine's own words on standard error, where br's upgrade puts back a dependency whose issue isn't there
dw_batch_said:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_notice)
    ldr x19, [x9, #8]
    mov x9, #dw_s_batch_len
    add x0, x19, x9
    bl SYM(arena_alloc)
    str x0, [sp, #24]
    ADDR x9, SYM(g_notice)
    ldr x1, [x9]
    mov x2, x19
    bl dw_memcpy
    ldr x0, [sp, #24]
    add x0, x0, x19
    ADDR x1, dw_s_batch
    mov x2, #dw_s_batch_len
    bl dw_memcpy
    ldr x0, [sp, #24]
    mov x9, #dw_s_batch_len
    add x1, x19, x9
    ADDR x9, SYM(g_notice)
    stp x0, x1, [x9]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_check_v13_18_refusal(x0=DOCTOR_DB*, x1=STR* reason_out) -> 1 if a row breaks a rule or a table is missing that br asks for first, else 0. Or NOT_MINE
dw_check_v13_18_refusal:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // ddb
    mov x20, x1                     // reason_out
    bl dw_rules_broken
    cbnz x0, 10f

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

2:  mov x0, #0                      // the rest is dw_mig_shape's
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

1:  add x0, sp, #(96 + DWP_SU)
    bl dw_plan_unopened
    tbnz x0, #63, 97f
    cbnz x0, 99f
    add x0, sp, #(96 + DWP_SU)
    bl dw_engine_refuses
    cbnz x0, 99f
    // Open and walk DB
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

    // 13 <= v < 19: check refusal, else emit eligible reviewed plan!
    mov x0, x21
    add x1, sp, #264
    bl dw_check_v13_18_refusal
    cbz x0, 15f
    cmn x0, #1
    b.eq 97f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #264]
    bl dw_report_migration_refusal
    b 99f

15: mov x0, x19                     // is_json
    add x1, sp, #(96 + DWP_SU)      // SU*
    mov x2, x21                     // ddb*
    bl dw_mig_plan_v13_18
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

// dw_heal_rule_broken(x0=HEAL_INFO*, x1=STR *ids, x2=n, x3=ISSUE **out, x4=STR *said) -> 0, NOT_MINE, or 1: a row that is carried over
// breaks a rule of the tables of today, and `said` is the first one that does. out: each one's issue
dw_heal_rule_broken:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str x4, [sp, #96]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x21, 7f
    ldp x23, x24, [x19, #HI_ISS_P]
11: cbz x24, 8f
    ldp x0, x1, [x23, #HLI_ID]
    ldp x2, x3, [x20]
    bl dw_str_eq
    cbnz x0, 12f
    add x23, x23, #HLI_SIZE
    sub x24, x24, #1
    b 11b
12: ldr x23, [x23, #HLI_ISS]
    cbz x23, 8f
    ldp x9, x10, [x23, #I_TITLE]
    mov x11, #0                     // its characters
2:  cbz x10, 3f
    ldrb w12, [x9]
    add x9, x9, #1
    sub x10, x10, #1
    and w12, w12, #0xC0
    cmp w12, #0x80
    b.eq 2b
    add x11, x11, #1
    b 2b
3:  ADDR x25, dw_s_rule_title
    mov x26, #dw_s_rule_title_len
    cmp x11, #500
    b.hi 6f
    ADDR x25, dw_s_rule_priority
    mov x26, #dw_s_rule_priority_len
    ldr w9, [x23, #I_PRIORITY]
    cmp w9, #4
    b.hi 6f
    ldr x24, [x23, #I_CLOSED_AT]
    cmp x24, #0
    cset x24, ne                    // it has a date
    str x23, [x22]
    ldp x0, x1, [x23, #I_STATUS]
    ADDR x2, dw_s_rule_tomb
    mov x3, #dw_s_rule_tomb_len
    bl dw_str_eq
    cbnz x0, 4f
    ldp x0, x1, [x23, #I_STATUS]
    ADDR x2, dw_s_rule_shut
    mov x3, #dw_s_rule_shut_len
    bl dw_str_eq
    ADDR x25, dw_s_rule_closed
    mov x26, #dw_s_rule_closed_len
    cmp x0, x24
    b.ne 6f
4:  add x20, x20, #16
    add x22, x22, #8
    sub x21, x21, #1
    b 1b
6:  ldr x9, [sp, #96]
    stp x25, x26, [x9]
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dw_heal_carry_error(x0=how many rows are carried over, x1=p, x2=n: the rule) -> the exit status
dw_heal_carry_error:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    // [sp, #16]: STR parts[6]  [sp, #112]: STR context  [sp, #128]: STR wrap, quoted  [sp, #144]: a name  [sp, #152]: the number's digits
    stp x1, x2, [sp, #96]
    ADDR x9, dw_s_carry_1
    mov x10, #dw_s_carry_1_len
    stp x9, x10, [sp, #16]
    ADDR x9, dw_s_carry_2
    mov x10, #dw_s_carry_2_len
    stp x9, x10, [sp, #32]
    ADDR x9, dw_s_carry_3
    mov x10, #dw_s_carry_3_len
    stp x9, x10, [sp, #64]
    ADDR x9, dw_s_carry_4
    mov x10, #dw_s_carry_4_len
    stp x9, x10, [sp, #80]
    add x9, sp, #176
    mov x10, #10
    mov x11, x0
1:  udiv x12, x11, x10
    msub x13, x12, x10, x11
    add x13, x13, #'0'
    sub x9, x9, #1
    strb w13, [x9]
    mov x11, x12
    cbnz x11, 1b
    add x10, sp, #176
    sub x10, x10, x9
    stp x9, x10, [sp, #48]
    ADDR x0, dw_s_carry_1
    mov x1, #dw_s_carry_1_len
    add x2, sp, #128
    bl SYM(err_jtext)
    ADDR x9, dw_ek_wrapper_ctx
    str x9, [sp, #144]
    add x0, sp, #144
    add x1, sp, #128
    mov x2, #1
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ADDR x0, dw_ec_database
    add x1, sp, #16
    mov x2, #6
    mov x3, #0
    add x4, sp, #112
    bl SYM(error_put)
    ldp x29, x30, [sp], #176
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

2:  add x0, sp, #(96 + DWP_SU)
    bl dw_engine_refuses
    cbnz x0, 99f
    // For live heal on v13..18, try reviewed in-place migration FIRST (GH #551)!
    add x11, sp, #512
    stp xzr, xzr, [x11]             // fallback_reason = empty
    cbnz x20, 29f                   // dry_run -> go to audit
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #656
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 29f
    ldr w9, [sp, #656]
    cmp w9, #13
    b.lo 29f
    cmp w9, #18
    b.hi 29f
    // Attempt reviewed in-place migration via dw_mig_apply_core(SU*, plan_token=0, ...)
    add x0, sp, #(96 + DWP_SU)
    mov x1, #0                      // no explicit plan_token (plan_and_apply)
    add x2, sp, #632                // before_dir_out
    add x3, sp, #512                // fallback_err_out
    add x4, sp, #664                // from_ver_out (u64)
    bl dw_mig_apply_core_heal
    cmn x0, #1
    b.eq 29f                        // NOT_MINE -> fall through to audit (which checks v13_18_ref)
    cbz x0, 25f                     // 0 -> migrated in place!
    cmp x0, #1
    b.eq 29f                        // 1 -> refused before write, fallback_reason populated -> JSONL fallback!
    // Otherwise error already emitted; x0 holds exit code (encoded as 0x100 + exit_code)
    sub x0, x0, #0x100
    b 99f

25: // Migrated in place! Emit HealOutcome (action: "migrated")
    mov x0, x19                     // is_json
    ldr x1, [sp, #664]              // from_ver
    add x2, sp, #632                // before_dir STR*
    bl dw_heal_render_migrated
    b 99f

29: str xzr, [sp, #648]             // tries = 0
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

    // Check malformed schema (audit_rc == 3, or 4 with br's text ready) -> DATABASE_ERROR!
    ldr x24, [sp, #(256 + HI_AUDIT_RC)]
    cmp x24, #4
    b.ne 25f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #(256 + HI_MAL_IDX)]
    bl SYM(error_database)
    b 99f
25: cmp x24, #3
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

3:  // For live heal on 13..=18, check v13_18_refused (keep fallback_reason if already set above)
    cbnz x20, 4f                    // dry_run
    cmp x23, #13
    b.lo 4f
    cmp x23, #18
    b.hi 4f
    ldr x9, [sp, #520]
    cbnz x9, 4f                     // already have fallback_reason from reviewed migration attempt
    ldr x9, [sp, #(256 + HI_V13_18_REF)]
    cmp x9, #1
    b.eq 31f
    cbnz x21, 97f                   // --discard-db-only: br says why the migration isn't possible, and that isn't known
    ldr x9, [sp, #(256 + HI_ORPH_DEP)]
    cbz x9, 97f
    b 4f                            // it is refused below, whatever that was
31:
    mov x0, x23
    ldp x1, x2, [sp, #(256 + HI_REF_TBL)]
    add x3, sp, #512
    bl dw_build_v13_18_missing_msg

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
    mov x26, #0                     // its issues
    ldr x9, [sp, #(568 + WV_LEN)]
    cbz x9, 85f
    lsl x0, x9, #3
    bl SYM(arena_alloc)
    mov x26, x0
    add x0, sp, #256
    add x11, sp, #568
    ldp x1, x2, [x11, #WV_PTR]
    mov x3, x26
    add x4, sp, #528
    bl dw_heal_rule_broken
    tbnz x0, #63, 97f
    cbz x0, 81f
    ldr x0, [sp, #(256 + HI_CTX)]   // br makes a database of the file first
    bl SYM(heal_file_builds)
    cbnz x0, 97f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_THREE
    bl dw_touch_locks
    ldr x0, [sp, #(568 + WV_LEN)]
    add x11, sp, #528
    ldp x1, x2, [x11]
    bl dw_heal_carry_error
    b 99f
81:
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
    mov x5, x26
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
    CMP_SEP w11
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
    add x0, sp, #(48 + DWP_SU)
    bl dw_plan_unopened
    tbnz x0, #63, 97f
    cbnz x0, 99f
    add x0, sp, #(48 + DWP_SU)
    bl dw_engine_refuses
    cbnz x0, 99f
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
    cbz x0, 35f
    cmn x0, #1
    b.eq 97f
    add x0, sp, #(48 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #216]
    bl dw_report_migration_refusal
    b 99f

35: // Live apply for eligible v13..18!
    mov x0, x19                     // LINE*
    add x1, sp, #(48 + DWP_SU)      // SU*
    bl dw_mig_apply_cmd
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

// FN(doc_run_migrate_recover)(x0=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_migrate_recover)
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #32..191]:  DW_PREP (160B)
    // [sp, #192..207]: STR wal_path
    // [sp, #208..223]: STR wal_map
    add x1, sp, #32
    bl dw_prepare_migrate_plan
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    ldr x9, [sp, #(32 + DWP_DB_EXISTS)]
    cbnz x9, 1f
    add x0, sp, #(32 + DWP_SU)
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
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
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    bl dw_touch_locks
    ADDR x0, dw_s_rec_wal_frames
    mov x1, #dw_s_rec_wal_frames_len
    bl SYM(error_sync_conflict)
    b 99f

2:  // No log: br copies the whole family into .br_recovery, opens another copy, and its error names the first. Not ported
97: mov x0, #NOT_MINE
99: ldp x29, x30, [sp]
    add sp, sp, #224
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
    CMP_SEP w10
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
    cbz x0, 50f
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
    cbz x0, 26f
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

26: mov x0, #0
    bl SYM(doc_engine_state)
    cbnz x0, 97f
    // Parse applied.json strictly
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
    cbz x22, 50f                    // all present -> live/dry-run schema-migration undo!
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

50: // Live / --dry-run / idempotent undone.json schema-migration undo
    mov x0, x19
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x21, x0
    mov x0, x19
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x21, x21, x0                // the line alone, never the environment
    mov x0, x19
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x22, ne
    add x0, sp, #(48 + DWP_SU)      // SU*
    add x1, sp, #208                // run_id STR*
    add x2, sp, #240                // run_dir STR*
    mov x3, x21                     // is_json
    mov x4, x22                     // dry_run
    bl dw_mig_undo_live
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
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  // Find last '/'
    mov x9, x20
3:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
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
    CMP_SEP w12
    b.ne 2f
    mov x10, x11
    b 1b
2:  mov x11, x10
3:  cbz x11, 4f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    CMP_SEP w13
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
    CMP_ABS x0, w9
    b.ne 1f
    ADDR x0, dw_s_absolute
    ret
1:  mov x9, #0                      // seg start
    mov x10, #0                     // i
2:  cmp x10, x1
    b.hs 3f
    ldrb w11, [x0, x10]
    CMP_SEP w11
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
    CMP_SEP w10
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
    CMP_SEP w10
    b.eq 8f
    ldrb w10, [x0, x3]
    CMP_SEP w10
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

    mov x0, x20
    mov x1, x21
    bl dw_rich_look
    cbnz x0, 97f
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
    cbz x0, 3f
21: add x0, x23, #(DWP_SU + SU_DIR)
    mov x1, x20
    mov x2, x21
    bl SYM(doc_startup_failed)
    b 99f

3:  // Validate metadata.json
    add x0, x23, #(DWP_SU + SU_DIR)
    add x1, sp, #128
    bl SYM(doc_read_metadata_json)
    cbz x0, 4f
    b 21b

4:  // Resolve db_name & db_path
    cbz x22, 5f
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
    ldp x0, x1, [sp, #(128 + MI_JL_P)]
    cbz x0, 60f
    ADDR x2, dw_s_issues_jsonl
    bl dw_str_eq_c
    ldp x9, x10, [sp, #(128 + MI_JL_P)]
    cbz x0, 61f
60: cbz x22, 601f
    ldp x9, x10, [sp, #(64 + DWS_JL_P)]
    stp x9, x10, [x23, #(DWP_SU + SU_JSONL)]
    b 62f
601:
    ADDR x9, dw_s_issues_jsonl
    mov x10, #12
61: ldp x0, x1, [x23, #(DWP_SU + SU_DIR)]
    mov x2, x9
    mov x3, x10
    add x4, x23, #(DWP_SU + SU_JSONL)
    bl dw_join_path
62:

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
    add x1, x23, #(DWP_SU + SU_DB)
    add x2, sp, #224
    add x3, sp, #208
    bl SYM(doc_startup_look)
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

// dw_engine_gate(x0=no_db, x1=dry_run, x2=1 if it only looks where nothing is wrong) -> 0 go on, a status with br's error out, or NOT_MINE: for --repair and
// --repair-indexes where a file of the engine is shut. Without --no-db the gate for a pending merge says it
dw_engine_gate:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR, the engine's words. [sp, #64]: SBUF. [sp, #96]: STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, sp, #48
    bl SYM(doc_engine_state)
    cbz x0, 9f
    cbnz x20, 7f
    cmp x0, #2
    b.eq 1f
    and x9, x19, x21
    cbz x9, 7f
    b 8f
1:  cbz x19, 8f
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_nodb_shut
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    bl SYM(doc_engine_sentence)
    cbnz x0, 2f
    add x0, sp, #64
    ADDR x1, dw_s_dbe
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #96]
2:  add x0, sp, #64
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(64 + WV_PTR)]
    bl SYM(error_sync_conflict)
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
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
    mov x1, #3
    bl dw_styled
    cbnz x0, 1f
    mov x0, x22
    bl SYM(out_as_note)
1:  mov x0, #4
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

// dw_log_without_index(x0 = STR *db_path) -> 1 if the database is of today's schema and whole, its log has rows and no index, and the engine's own files beside
// it name another one; else 0
dw_log_without_index:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR a path, [sp, #48] = the version, [sp, #64] = STR the file, behind that a stat
    mov x19, x0
    mov x0, x19
    ADDR x1, dw_suf_wal
    add x2, sp, #32
    bl dw_join_cat_c
    ldr x0, [sp, #32]
    add x1, sp, #112
    bl dw_lstat
    cbnz x0, 8f
    add x9, sp, #112
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.ls 8f
    mov x0, x19
    ADDR x1, dw_suf_shm
    add x2, sp, #32
    bl dw_join_cat_c
    ldr x0, [sp, #32]
    add x1, sp, #112
    bl dw_lstat
    cmn x0, #E_NOENT
    b.ne 8f
    ldp x0, x1, [x19]
    bl SYM(recover_ours)
    cbnz x0, 8f
    ldr x0, [x19]
    add x1, sp, #48
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 8f
    ldr w9, [sp, #48]
    cmp w9, #19
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// dw_mutation_merge_pending(x0=STR* db_path, x1=STR* reason_out, x2=STR* ev_out) -> 1 if refused, 0 if ok, NOT_MINE if the database can't be read here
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

    add x0, sp, #208
    bl SYM(doc_engine_state)
    cmp x0, #2
    b.ne 1f
    add x0, sp, #112                // the engine can't open it, and this is why
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_dbe
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    bl SYM(doc_engine_sentence)
    cbnz x0, 20f
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str
    b 20f
1:
    cbnz x0, 105f
    mov x0, x19
    bl dw_log_without_index
    cbz x0, 105f
    add x0, sp, #112                // the engine can't open it: its log has no index, and its own files name another database
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_unable1
    bl SYM(doc_sb_put_c)
    ldr x0, [x19]
    add x1, sp, #224
    bl SYM(policy_canonical_path)
    cbz x0, 104f
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #224]
104: add x0, sp, #112
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov w1, #'\''
    bl SYM(doc_sb_byte)
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str
    b 20f
105:
    // Open DB via ddb_open_walk
    ADDR x9, SYM(g_ddb_hurt_ok)
    mov x10, #1
    str x10, [x9]
    ldr x0, [x19]
    add x1, sp, #96
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_hurt_ok)
    str xzr, [x9]
    ldr x22, [sp, #96]              // DDB*
    cbnz x22, 10f
97: mov x0, #NOT_MINE               // what br's engine says of it isn't known here
    b 99f

10: // Check eff_ver == 19
    bl SYM(ddb_opened)
    ldr x9, [x22, #DDB_HURT]
    cbz x9, 101f
    add x0, sp, #112
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_dbe
    bl SYM(doc_sb_put_c)
    mov x0, x22
    add x1, sp, #112
    bl SYM(ddb_merge_words)
    cbz x0, 101f
    cmp x0, #2
    b.eq 80f
    add x0, sp, #112
    add x1, sp, #160
    bl dw_sb_to_str
    b 20f
101:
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
    cbnz x0, 401f
    ADDR x9, dw_s_mp_no_meta
    mov x10, #dw_s_mp_no_meta_len
    stp x9, x10, [sp, #160]
    b 20b
401:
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
57: mov x0, #NOT_MINE               // a receipt: `br` says which one it is and how far that merge came, or what is wrong with it
    b 99f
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
    ADDR x9, dw_s_op_repidx         // in a file that isn't a database no merge is pending. Of --repair the rest isn't here yet
    cmp x20, x9
    b.ne 21f
    mov x0, #0
    bl SYM(doc_engine_state)
    cbnz x0, 21f
    add x0, x19, #DWP_SU
    mov x1, #1
    bl SYM(wal_not_database)
    cbnz x0, 80f
21:
    add x0, x19, #(DWP_SU + SU_DB)
    add x1, sp, #160
    add x2, sp, #176
    bl dw_mutation_merge_pending
    tbnz x0, #63, 97f
    cbz x0, 80f
    bl SYM(setup_no_db)             // that is said before doctor begins
    cbz x0, 22f
    add x0, x19, #DWP_SU
    bl SYM(nodb_may_write)
    cbnz x0, 97f
22:
    // Refused by Gate 3: it has looked into the database
    add x0, x19, #DWP_SU
    mov x1, #(HOLD_TWO | HOLD_OPENERS_SH)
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

// dw_has_preservation_marker(x0=STR* beads_dir, x1=STR* db_path) -> 1, 0 or NOT_MINE: an earlier rebuild left word that it couldn't keep what only the database
// had, or word that can't be read. One that says only that the checks behind it didn't pass is no reason to stop (check_recovery_preservation)
dw_has_preservation_marker:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #24..47] artifacts, [sp, #48..71] markers, [sp, #72..95] and [sp, #96..119] their warnings
    mov x19, x1
    stp xzr, xzr, [sp, #24]
    str xzr, [sp, #40]
    add x2, sp, #24
    bl SYM(doc_recovery_artifacts_for_db)
    cbnz x0, 8f                     // a folder that can't be read is the report's to tell
    add x0, sp, #24
    mov x1, x19
    add x2, sp, #48
    add x3, sp, #72
    add x4, sp, #96
    bl SYM(doc_collect_preservation_info)
    ldr x9, [sp, #(48 + WV_LEN)]
    cmp x9, #0
    cset x0, ne
    b 9f
8:  cmn x0, #E_NOENT                // a bare name that isn't there has no folder, and br stops somewhere on its way
    csetm x0, eq
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// dw_failed_before(x0 = const DW_PREP *, x1 = STR *out) -> 1: an earlier rebuild of this database failed, or didn't pass its checks, and out says why br
// doesn't build it anew a second time unasked. 0: none did
dw_failed_before:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] artifacts, [sp, #72..87] a name, [sp, #88..111] SBUF
    mov x19, x1
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    add x1, x0, #(DWP_SU + SU_DB)
    add x0, x0, #(DWP_SU + SU_DIR)
    add x2, sp, #48
    bl SYM(doc_recovery_artifacts_for_db)
    cbnz x0, 8f
    ldp x20, x21, [sp, #(48 + WV_PTR)]
    mov x22, x21
1:  cbz x22, 8f
    mov x0, x20
    add x1, sp, #72
    bl dw_file_name
    cbz x0, 2f
    ldp x0, x1, [sp, #72]
    ADDR x2, dw_s_reb_failed
    bl dw_str_contains_c
    cbnz x0, 3f
    ldp x0, x1, [sp, #72]
    ADDR x2, dw_s_ver_fail_suf
    bl dw_ends_with_c
    cbnz x0, 3f
2:  add x20, x20, #16
    sub x22, x22, #1
    b 1b
3:  add x0, sp, #88
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, dw_s_pres_ref1
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #88
    ADDR x1, dw_s_pres_ref2
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #88
    ADDR x1, dw_s_pres_ref3
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x19
    bl dw_sb_to_str
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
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

// FN(doc_run_repair)(x0=flags, x1=cli_db_or_0, x2=LINE* line)
// flags: bit0=is_json, bit1=is_quiet, bit2=dry_run, bit3=no_db, bit4=allow_repeated_repair.
// Returns exit status >=0, NOT_MINE (-1), or -2 (text-mode preservation marker fallthrough).
FN(doc_run_repair)
    sub sp, sp, #512
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    // [sp, #96..255]  DW_PREP (160B)
    // [sp, #256..383] PRESERV_RPT (128B)
    // [sp, #384..399] repo_root STR
    // [sp, #400..415] path_tmp STR
    // [sp, #416..439] SBUF1
    // [sp, #440..463] SBUF2
    // [sp, #464..479] reason STR
    mov x19, x0                     // flags
    mov x20, x1                     // cli_db_or_0
    mov x27, x2                     // LINE* line
    and x21, x19, #1                // is_json
    ubfx x22, x19, #1, #1           // is_quiet
    ubfx x23, x19, #2, #1           // dry_run
    ubfx x24, x19, #3, #1           // no_db
    ubfx x25, x19, #4, #1           // allow_repeated_repair

    ADDR x0, dw_s_op_repair
    mov x1, x21
    mov x2, x22
    mov x3, x20
    add x4, sp, #96
    bl dw_prepare_doctor_mutation
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f
    mov x0, x24
    mov x1, x23
    mov x2, #1
    bl dw_engine_gate
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    add x0, sp, #96
    ADDR x1, dw_s_op_repair
    mov x2, x23
    mov x3, x21
    bl dw_check_refuse_gates
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f

    // Gate 4: preservation failure marker
    add x0, sp, #(96 + DWP_SU + SU_DIR)
    add x1, sp, #(96 + DWP_SU + SU_DB)
    bl dw_has_preservation_marker
    tbnz x0, #63, 97f
    cbz x0, 40f

    // Preservation marker present!
    cbnz x21, 20f
    // Text mode -> fall through to doc_run_flat with DFB_REPAIR_TEXT
    mov x0, #-2
    b 99f

20: // JSON mode -> build preservation report
    mov x0, x24
    mov x1, x20
    add x2, sp, #256
    bl SYM(doc_build_repair_preservation_report)
    cbnz x0, 97f
    ldr x9, [sp, #(256 + PRPT_MK_LEN)]
    cbz x9, 97f

    ldr x10, [sp, #(256 + PRPT_NO_DB)]
    cbnz x10, 22f
    cbz x25, 22f
    // !no_db && allow_repeated_repair:
    ldr x11, [sp, #(256 + PRPT_OTHER_ERR)]
    cbnz x11, 97f                   // other errors -> live repair -> NOT_MINE!

    // fix_partial (exit 2, database_verified: true, phase: doctor.local_repair)
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #416
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #416
    ADDR x1, dw_s_pres_fp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #416
    ADDR x1, dw_s_pres_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #416
    ADDR x1, dw_s_pres_fp2
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_DW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_hw
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_HW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_fp3
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #(256 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #416
    bl SYM(doc_sb_jstr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_fp4
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(416 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #2
    b 99f

22: // refused_unsafe (exit 4: no_db || !allow_repeated_repair)
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    ldr x10, [sp, #(256 + PRPT_NO_DB)]
    cbz x10, 23f
    ADDR x9, dw_s_pres_nodb_rsn
    mov x10, #dw_s_pres_nodb_rsn_len
    stp x9, x10, [sp, #464]
    b 24f
23: add x0, sp, #440
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #440
    ADDR x1, dw_s_pres_ref1
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #(256 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #440
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_s_pres_ref2
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    ldr x1, [sp, #(256 + PRPT_ART_CNT)]
    bl SYM(doc_sb_u64)
    add x0, sp, #440
    ADDR x1, dw_s_pres_ref3
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #464
    bl dw_sb_to_str

24: add x0, sp, #416
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #416
    ADDR x1, dw_s_pres_ru1
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #416
    ADDR x1, dw_s_pres_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #416
    ADDR x1, dw_s_pres_ru2
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_DW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_hw
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #(256 + PRPT_HW_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_ru3
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #464]
    bl SYM(doc_sb_jstr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_ru4
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #(256 + PRPT_MK_PTR)]
    ldp x1, x2, [x9]
    add x0, sp, #416
    bl SYM(doc_sb_jstr)
    add x0, sp, #416
    ADDR x1, dw_s_pres_ru5
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ldp x1, x2, [sp, #464]
    bl SYM(doc_sb_jstr)
    add x0, sp, #416
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(416 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #4
    b 99f

40: // Gate 5: unwritable .doctor / blocked BR_DOCTOR_RUNS_DIR/runs
    add x0, sp, #(96 + DWP_SU + SU_DIR)
    add x1, sp, #384
    bl dw_parent_dir
    cbnz x0, 41f
    ldp x9, x10, [sp, #(96 + DWP_SU + SU_DIR)]
    stp x9, x10, [sp, #384]

41: ADDR x0, dw_env_runs_dir
    bl SYM(env_find)
    cbnz x0, 45f

    // BR_DOCTOR_RUNS_DIR unset: check <repo_root>/.doctor exists && !is_dir
    add x0, sp, #384
    ADDR x1, dw_s_dot_doctor
    add x2, sp, #400
    bl dw_join_c
    ldr x0, [sp, #400]
    bl dw_stat_exists
    cbz x0, 50f
    ldr x0, [sp, #400]
    bl dw_stat_is_dir
    cbnz x0, 50f

    // Blocked! Touch HOLD_TWO, ensure .gitignore has .doctor/, emit CONFIG_ERROR
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #384
    bl dw_ensure_doctor_in_gitignore
    ADDR x0, dw_s_rundir_enotdir
    mov x1, #dw_s_rundir_enotdir_len
    bl SYM(error_config)
    b 99f

45: // BR_DOCTOR_RUNS_DIR set: check <val>/runs blocked (do NOT touch .gitignore)
    mov x26, x0
    bl dw_c_len
    stp x26, x0, [sp, #400]
    add x0, sp, #400
    ADDR x1, dw_s_runs
    add x2, sp, #464
    bl dw_join_c
    add x0, sp, #464
    bl dw_runs_root_blocked
    cbz x0, 50f
    mov x26, x0                     // io_err cstr
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #416
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #416
    ADDR x1, dw_s_rundir_p1
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    mov x1, x26
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    ADDR x1, dw_s_rundir_p2
    bl SYM(doc_sb_put_c)
    add x0, sp, #416
    add x1, sp, #464
    bl dw_sb_to_str
    ldp x0, x1, [sp, #464]
    bl SYM(error_config)
    b 99f

50: // Live repair & --dry-run!
    mov x0, x19                     // flags
    mov x1, x20                     // cli_db_or_0
    mov x2, x27                     // LINE* line
    add x3, sp, #96                 // DW_PREP* prep
    add x4, sp, #384                // STR* repo_root
    bl dw_run_repair_live
    b 99f

97: mov x0, #NOT_MINE
99: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #512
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
    mov x3, #0
dw_pager_find_root_rowid:
    sub sp, sp, #688
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  locals (page_end, rec_start, local_end, hdr_end, st0, st1, st2, st3)
    // [sp, #160..671] DFS stack (64 * 8: u32 pgno, u32 idx)
    // [sp, #672]:     u64* rowid_out_or_0
    // [sp, #680]:     u64 cur_rowid
    mov x19, x0                     // pager
    mov x20, x1                     // name_p
    mov x21, x2                     // name_n
    str x3, [sp, #672]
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
    str x0, [sp, #680]              // cur_rowid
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

    // Matched! Store rowid if requested, then read col3 (rootpage)
    ldr x9, [sp, #672]
    cbz x9, 105f
    ldr x10, [sp, #680]
    str x10, [x9]
105: add x28, x28, x21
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
    add sp, sp, #688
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

// const void *doc_index_spec(const char *name): the line of dw_indexes_tbl for one of br's own indexes: name, table, u8 how many columns, u8 which rows it takes, u8 each column. 0 if there is none
FN(doc_index_spec)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl dw_c_len
    mov x20, x0
    ADDR x21, dw_indexes_tbl
1:  ldr x2, [x21]
    cbz x2, 8f
    mov x0, x19
    mov x1, x20
    bl dw_str_eq_c
    cbnz x0, 8f
    add x21, x21, #32
    b 1b
8:  ldr x9, [x21]
    cmp x9, #0
    csel x0, x21, xzr, ne
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_index_spec)

// uint64_t doc_index_takes(uint64_t which, const DB_VAL *row, uint64_t columns, uint64_t first): 1 if an index that takes such rows takes this one
FN(doc_index_takes)
    b dw_takes_pred
END(doc_index_takes)

// dw_ddb_has_schema_entry(x0=DDB*, x1=type_cstr, x2=name_p, x3=name_n) -> 1 or 0
dw_ddb_has_schema_entry:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ldr x19, [x0, #DDB_SCHEMAS]
    ldr x20, [x0, #DDB_NSCHEMAS]
    mov x21, x1                     // type_cstr
    mov x22, x2                     // name_p
    mov x23, x3                     // name_n
    mov x24, #0
1:  cmp x24, x20
    b.hs 9f
    mov x9, #DS_SIZE
    madd x25, x24, x9, x19
    ldp x0, x1, [x25, #DS_TYPE_P]
    mov x2, x21
    bl dw_str_eq_c
    cbz x0, 2f
    ldp x0, x1, [x25, #DS_NAME_P]
    mov x2, x22
    mov x3, x23
    bl dw_str_eq
    cbnz x0, 8f
2:  add x24, x24, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_ddb_subset_canon_v19(x0=DDB*) -> user_index_count (0..44) or -1 if there is a table or an index in it that isn't br's
dw_ddb_subset_canon_v19:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: tmp cols/intpk out
    mov x19, x0                     // ddb
    ldr w9, [x19, #DDB_EFF_UVER]
    cmp w9, #19
    b.ne 9f
    ldr w9, [x19, #DDB_FLAGS]
    tst w9, #DDB_F_CLEAN
    b.eq 9f
    // Fast path: full canonical v19 has 44 user indexes
    tst w9, #DDB_F_CANON_V19
    b.eq 1f
    mov x0, #44
    b 10f

1:  // Only tables that are br's; one that is missing stays missing
    ldr x20, [x19, #DDB_NTABLES]
    cmp x20, #18
    b.hi 9f
    ldr x21, [x19, #DDB_TABLES]
    mov x22, #0
2:  cmp x22, x20
    b.hs 3f
    add x23, x21, x22, lsl #5
    ldp x0, x1, [x23, #DTBL_NAME_P]
    add x2, sp, #80
    add x3, sp, #88
    bl dw_canon_table_info
    cbz x0, 9f
    add x22, x22, #1
    b 2b

3:  // Walk schemas: refuse triggers/views; every non-autoindex index must be in dw_indexes_tbl
    ldr x20, [x19, #DDB_SCHEMAS]
    ldr x21, [x19, #DDB_NSCHEMAS]
    mov x22, #0                     // i
    mov x23, #0                     // user_idx_cnt
4:  cmp x22, x21
    b.hs 8f
    mov x9, #DS_SIZE
    madd x24, x22, x9, x20
    ldp x0, x1, [x24, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbnz x0, 49f
    ldp x0, x1, [x24, #DS_TYPE_P]
    ADDR x2, dw_s_index
    bl dw_str_eq_c
    cbz x0, 9f                      // trigger or view -> NOT_MINE
    ldp x0, x1, [x24, #DS_NAME_P]
    ADDR x2, dw_s_auto_pfx
    bl dw_starts_with_c
    cbnz x0, 49f
    ldr x9, [x24, #DS_SQL_N]
    cbz x9, 49f
    // Check index name is in dw_indexes_tbl
    ADDR x25, dw_indexes_tbl
45: ldr x26, [x25, #0]
    cbz x26, 9f                     // unknown custom index -> NOT_MINE
    ldp x0, x1, [x24, #DS_NAME_P]
    mov x2, x26
    bl dw_str_eq_c
    cbnz x0, 46f
    add x25, x25, #32
    b 45b
46: add x23, x23, #1
49: add x22, x22, #1
    b 4b

8:  mov x0, x23
    b 10f
9:  mov x0, #-1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_reindex_build_db(x0=DDB* old_ddb, x1=PAGER* pager_out, x2=DB* db_out, w3=old_fcc, x4=only_existing) -> 0 ok, NOT_MINE err
// Builds a pristine schema-19 SQLite DB in memory containing every row of every table in old_ddb
// and freshly rebuilding canonical indexes from scratch (when only_existing=1, drops any canonical index absent from old_ddb).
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
    // [sp, #288..295] idx_root scratch
    // [sp, #296..303] only_existing (u64)
    // [sp, #304..311] master_rowid scratch
    mov x19, x0                     // old_ddb
    mov x20, x1                     // pager_out
    mov x21, x2                     // db_out
    str x3, [sp, #280]              // old_fcc
    str x4, [sp, #296]              // only_existing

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

20: // 2) Populate canonical indexes cleanly from old_ddb tables (drop absent user indexes if only_existing=1)
    ADDR x22, dw_indexes_tbl
21: ldr x23, [x22, #0]              // idx_name cstr
    cbz x23, 40f
    mov x0, x23
    bl dw_c_len
    mov x24, x0                     // idx_name_len
    mov x0, x20
    mov x1, x23
    mov x2, x24
    add x3, sp, #304                // &master_rowid
    bl dw_pager_find_root_rowid
    cbz w0, 97f
    str x0, [sp, #288]              // idx_root (w0)

    ldr x9, [sp, #296]              // only_existing
    cbz x9, 215f
    mov x0, x23
    mov x1, x24
    ADDR x2, dw_s_auto_pfx
    bl dw_starts_with_c
    cbz x0, 213f
    ldr x0, [x22, #8]               // the engine's own index is there where its table is
    bl dw_c_len
    mov x3, x0
    mov x0, x19
    ADDR x1, dw_s_table
    ldr x2, [x22, #8]
    bl dw_ddb_has_schema_entry
    cbnz x0, 215f
    b 214f
213:
    mov x0, x19
    ADDR x1, dw_s_index
    mov x2, x23
    mov x3, x24
    bl dw_ddb_has_schema_entry
    cbnz x0, 215f
214: // Index absent from old_ddb -> drop from sqlite_master and free its root page!
    mov x0, x20
    mov w1, #1
    ldr x2, [sp, #304]
    bl SYM(table_drop)
    tbnz x0, #63, 97f
    mov x0, x20
    ldr w1, [sp, #288]
    bl SYM(pager_free)
    b 39f

215: // Find table in old_ddb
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

40: // A table that the old database lacks isn't made by who only mends indexes
    ldr x9, [sp, #296]
    cbz x9, 45f
    ADDR x22, dw_canon_tbls
41: ldr x23, [x22, #0]
    cbz x23, 45f
    mov x0, x23
    bl dw_c_len
    mov x24, x0
    mov x0, x19
    ADDR x1, dw_s_table
    mov x2, x23
    mov x3, x24
    bl dw_ddb_has_schema_entry
    cbnz x0, 44f
    mov x0, x20
    mov x1, x23
    mov x2, x24
    add x3, sp, #304
    bl dw_pager_find_root_rowid
    cbz w0, 44f
    str x0, [sp, #288]
    mov x0, x20
    mov w1, #1
    ldr x2, [sp, #304]
    bl SYM(table_drop)
    tbnz x0, #63, 97f
    mov x0, x20
    ldr w1, [sp, #288]
    bl SYM(pager_free)
44: add x22, x22, #24
    b 41b
45: // Set page 1 file_change_counter = old_fcc and clear PGF_NO_COUNTER so pager_commit bumps it +1
    mov x0, x20
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 97f
    ldr w9, [sp, #280]
    rev w9, w9
    str w9, [x0, #24]
    str w9, [x0, #92]
    ldr w9, [x19, #DB_SCHEMA_COOKIE] // the schema's number stays: `metadata` repeats it
    str w9, [x21, #DB_SCHEMA_COOKIE]
    rev w9, w9
    str w9, [x0, #40]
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

// dw_index_copy_path(x0 = const STR *db, x1 = STR *out): the name of the copy that --repair-indexes makes: what stands behind the last dot of the name (not a first one) gives way to
// "db.pre-repair-indexes"
dw_index_copy_path:
    ldp x9, x10, [x0]
    mov x11, x10
1:  cbz x11, 3f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    CMP_SEP w13
    b.eq 3f
    mov x11, x12
    cmp w13, #'.'
    b.ne 1b
    cbz x12, 3f                     // a first one belongs to the name
    sub x14, x12, #1
    ldrb w13, [x9, x14]
    CMP_SEP w13
    b.eq 3f
    mov x10, x12
3:  sub sp, sp, #32
    stp x29, x30, [sp]
    mov x29, sp
    stp x9, x10, [sp, #16]
    mov x2, x1
    add x0, sp, #16
    ADDR x1, dw_s_pre_repidx
    bl dw_join_cat_c
    ldp x29, x30, [sp]
    add sp, sp, #32
    ret

// dw_whole_image(x0 = const DB *, x1 = STR *out): the database as one file, with what is in its log: what br's checkpoint leaves in it
dw_whole_image:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DB_WAL_TABLE]
    cbnz x9, 1f
    ldp x9, x10, [x19, #DB_MAIN]
    stp x9, x10, [x20]
    mov x0, #1
    b 9f
1:  ldr x21, [x19, #DB_PAGE_COUNT]
    ldr x22, [x19, #DB_PAGE_SIZE]
    mul x0, x21, x22
    bl SYM(arena_alloc)
    mul x9, x21, x22
    stp x0, x9, [x20]
    mov x23, #0
2:  cmp x23, x21
    b.hs 3f
    mov x0, x19
    add x1, x23, #1
    bl SYM(db_page)
    cbz x0, 9f
    mov x1, x0
    ldr x0, [x20]
    madd x0, x23, x22, x0
    mov x2, x22
    bl dw_memcpy
    add x23, x23, #1
    b 2b
3:  mov x0, #1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_run_repair_indexes)(x0=flags, x1=cli_db_or_0)
// flags: bit0=is_json, bit1=is_quiet, bit2=dry_run.
FN(doc_run_repair_indexes)
    sub sp, sp, #(1456 + STAT_STRUCT)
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
    // [sp, #1392..1415] SBUF (24B)
    // [sp, #1416..1431] err_msg STR (16B)
    // [sp, #1432..1447] side_snap STR (16B)
    // [sp, #1448..1455] db_mode (u64)
    // [sp, #1456..]     stat buf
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
    bl SYM(setup_no_db)
    mov x1, x23
    mov x2, #0
    bl dw_engine_gate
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

    // quiet_out = is_json || is_quiet || the environment asks for JSON or TOON
    orr x24, x21, x22
    cbnz x24, 1f
    bl SYM(format_env)
    and x24, x0, #F_JSON

1:
    add x0, sp, #(96 + DWP_SU + SU_DB)
    add x1, sp, #256
    bl dw_index_copy_path

    cbz x23, 10f
    // --dry-run
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    cbnz x24, 80f
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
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
    mov x0, x25
    mov x1, #0
    bl dw_styled
    b 80f

10: // Live transactional REINDEX:
    // Pre-check db_path: if ENOENT, br acquires write lock, creates an empty 1-page SQLite DB
    // via Connection::open, and fails verify_database_authority with SYNC_CONFLICT
    // ("Database appeared before its inode authority was bound").
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #1456
    bl dw_lstat
    cmn x0, #E_NOENT
    b.ne 101f
    add x0, sp, #(96 + DWP_SU + SU_DB)   // with what is left of another one beside it the engine doesn't begin: not ported
    ADDR x1, dw_suf_wal
    add x2, sp, #1416
    bl dw_join_cat_c
    ldr x0, [sp, #1416]
    bl dw_stat_exists
    cbnz x0, 97f
    add x0, sp, #(96 + DWP_SU + SU_DB)
    ADDR x1, dw_suf_ns_gate
    add x2, sp, #1416
    bl dw_join_cat_c
    ldr x0, [sp, #1416]
    bl dw_stat_exists
    cbnz x0, 97f
    b 105f
101: tbnz x0, #63, 97f
    add x9, sp, #1456
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 97f
    add x0, sp, #(96 + DWP_SU)      // a file that isn't a database at all, with a log or without: it is opened before anything else
    mov x1, #1
    bl SYM(wal_not_database)
    cbz x0, 102f
    add x0, sp, #(96 + DWP_SU)      // nobody mends the modes of its two files beside such a one, and they are opened first
    add x1, sp, #1416
    bl SYM(file_engine_loose)
    cmp x0, #0
    b.lt 97f
    b.eq 1015f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x11, sp, #1416
    ldp x0, x1, [x11]
    bl SYM(error_database)
    b 99f
1015:
    add x0, sp, #(96 + DWP_SU)
    mov x1, #1
    bl SYM(wal_not_database_says)
    cmn x0, #1
    b.eq 97f
    b 99f
102: // Check snap_path is not a symlink or non-regular file (exact br errors)
    ldr x0, [sp, #256]
    add x1, sp, #1456
    bl dw_lstat
    tbnz x0, #63, 11f
    add x9, sp, #1456
    DW_LOAD_MODE w25, x9
    and w25, w25, #S_IFMT
    cmp w25, #S_IFREG
    b.eq 11f
    add x0, sp, #(96 + DWP_SU)
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #1392
    mov x1, #256
    bl SYM(doc_sb_init)
    cmp w25, #S_IFLNK
    ADDR x1, dw_s_ri_snap_lnk
    ADDR x2, dw_s_ri_snap_nonf
    csel x1, x1, x2, eq
    add x0, sp, #1392
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    ldp x1, x2, [sp, #256]
    bl SYM(doc_sb_put)
    add x0, sp, #1392
    add x1, sp, #1416
    bl dw_sb_to_str
    add x11, sp, #1416
    ldp x0, x1, [x11]
    bl SYM(error_internal)
    b 99f

11: // Retry loop (up to 16 attempts if tracker changes before locks)
    mov x9, #16
    str x9, [sp, #296]

12: // Step 1: snapshot tracker state (store_look) before building new DB
    add x0, sp, #(96 + DWP_SU)
    add x1, sp, #816
    bl SYM(store_look)

    // Step 2: open & verify canonical schema-19 (or subset of canonical indexes) clean DB
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #288
    bl SYM(ddb_open_walk)
    ldr x25, [sp, #288]
    cbz x25, 13f
    mov x0, x25
    bl dw_ddb_subset_canon_v19
    tbnz x0, #63, 97f
    mov x27, x0                     // actual user_index_count (e.g. 44 or 43)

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

    // Step 3: build fresh schema-19 DB with all existing canonical indexes rebuilt in memory
    mov x0, x25
    add x1, sp, #432                // PAGER*
    add x2, sp, #560                // DB*
    mov x4, #1                      // only_existing = 1
    bl dw_reindex_build_db
    cbnz x0, 97f
    b 14f

13: // One tree can't be read: br's REINDEX fails for it, after the snapshot, and then br puts everything back
    ADDR x9, SYM(g_ddb_hurt_ok)
    mov x10, #1
    str x10, [x9]
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #288
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_hurt_ok)
    str xzr, [x9]
    ldr x25, [sp, #288]
    cbz x25, 97f
    ldr x9, [x25, #(DB_WAL + 8)]
    cmp x9, #32
    b.hi 97f                        // it would be written into the database first
    add x0, sp, #1392
    mov x1, #384
    bl SYM(doc_sb_init)
    mov x0, x25
    add x1, sp, #1392
    bl SYM(ddb_reindex_words)
    cbz x0, 97f
    mov x27, #-1

14: // What the copy will hold: the whole database, with the log that br puts into it first
    mov x0, x25
    add x1, sp, #272
    bl dw_whole_image
    cbz x0, 97f
    // Step 4: take HOLD_TWO | HOLD_OPENERS_EX locks (no JSONL lock: --repair-indexes only touches DB)
    add x0, sp, #(96 + DWP_SU)
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_OPENERS_TRY)
    add x2, sp, #304
    bl SYM(hold_take)
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f
    ldr x9, [sp, #(304 + H_HELD)]
    tst x9, #HOLD_OPENERS_EX
    b.ne 141f
    add x0, sp, #304
    bl SYM(hold_drop)
    ADDR x0, dw_s_sole
    mov x1, #dw_s_sole_len
    bl SYM(error_sync_conflict)
    b 99f
141:

    // Step 5: re-verify under locks that nothing changed since step 1!
    // Once hold_take has succeeded, NEVER return NOT_MINE (always emit br's error).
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
    ldp x0, x1, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(error_database_locked)
    b 99f

15: // Step 6: clear stale <snap>-wal / <snap>-shm, then write & fsync the whole database to its copy via file_put_mode (preserves db_path mode, never torn).
    add x0, sp, #256
    ADDR x1, dw_suf_wal
    add x2, sp, #1432
    bl dw_join_cat_c
    ldr x0, [sp, #1432]
    bl SYM(sys_unlink)
    cbz x0, 151f
    cmn x0, #E_NOENT
    b.ne 185f
151: add x0, sp, #256
    ADDR x1, dw_suf_shm
    add x2, sp, #1432
    bl dw_join_cat_c
    ldr x0, [sp, #1432]
    bl SYM(sys_unlink)
    cbz x0, 152f
    cmn x0, #E_NOENT
    b.ne 185f

152: // Preserve db_path permissions (fallback 0600)
    mov x9, #0600
    str x9, [sp, #1448]
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #1456
    bl SYM(sys_stat)
    tbnz x0, #63, 153f
    add x9, sp, #1456
    DW_LOAD_MODE w10, x9
    and w10, w10, #0777
    str x10, [sp, #1448]

153:
    ldr x0, [sp, #256]
    ldp x1, x2, [sp, #272]
    ldr x3, [sp, #1448]
    bl SYM(file_put_mode)
    cbnz x0, 18f

16: tbz x27, #63, 160f
    add x0, sp, #(96 + DWP_SU + SU_DB)   // no transaction is in them, and br takes them away with what its own left there
    ADDR x1, dw_suf_wal
    add x2, sp, #1432
    bl dw_join_cat_c
    ldr x0, [sp, #1432]
    bl SYM(sys_unlink)
    add x0, sp, #(96 + DWP_SU + SU_DB)
    ADDR x1, dw_suf_shm
    add x2, sp, #1432
    bl dw_join_cat_c
    ldr x0, [sp, #1432]
    bl SYM(sys_unlink)
    add x0, sp, #304
    bl SYM(hold_drop)
    add x11, sp, #1392
    ldp x0, x1, [x11]
    bl SYM(error_database)
    b 99f
160: // Step 7: commit rebuilt DB atomically via pager_commit (g_keep = 0 -> no .br_recovery backup)
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #432                // PAGER*
    add x1, sp, #(96 + DWP_SU)      // SETUP*
    add x2, sp, #304                // HOLD*
    bl SYM(pager_commit)
    mov x26, x0
    add x0, sp, #304
    bl SYM(hold_drop)
    cbnz x26, 17f

    // Step 8: render output with actual user index count x27
    cbnz x24, 80f
    add x0, sp, #1392
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_live1a
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    mov x1, x27
    bl SYM(doc_sb_u64)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_live1b
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    ldp x1, x2, [sp, #256]
    bl SYM(doc_sb_put)
    add x0, sp, #1392
    ADDR x1, dw_s_rparen_nl
    bl SYM(doc_sb_put_c)
    add x11, sp, #1392
    ldp x0, x1, [x11, #WV_PTR]
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #1
    bl dw_styled
    b 80f

17: // pager_commit refused/failed AFTER pre-snapshot was written:
    // pager_commit already kept original beads.db intact and cleaned its own temps;
    // <db>.pre-repair-indexes remains retained on disk, matching br's failure state.
    // Never return NOT_MINE here!
    cmn x26, #E_WOULDBLOCK
    b.ne 171f
    ldp x0, x1, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(error_database_locked)
    b 99f
171: mov x0, x26
    add x1, sp, #1416
    bl SYM(error_os)
    cbz x0, 172f
    ADDR x0, dw_s_ri_commit_err
    mov x1, #dw_s_ri_commit_err_len
    bl SYM(error_database)
    b 99f
172: add x11, sp, #1416
    ldp x0, x1, [x11]
    bl SYM(error_database)
    b 99f

18: // Snapshot write failed with -errno in x0 (under locks; never NOT_MINE!)
    mov x26, x0
    add x0, sp, #304
    bl SYM(hold_drop)
    mov x0, x26
    add x1, sp, #1416
    bl SYM(error_os)
    add x0, sp, #1392
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_snap_fail1
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    ldp x1, x2, [sp, #256]
    bl SYM(doc_sb_put)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_snap_fail2
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    add x11, sp, #1416
    ldp x1, x2, [x11]
    cbz x1, 181f
    bl SYM(doc_sb_put)
181: add x0, sp, #1392
    add x1, sp, #1416
    bl dw_sb_to_str
    add x11, sp, #1416
    ldp x0, x1, [x11]
    bl SYM(error_internal)
    b 99f

185: // Failed to clear stale sidecar snapshot <side_snap> with -errno in x0
    mov x26, x0
    add x0, sp, #304
    bl SYM(hold_drop)
    mov x0, x26
    add x1, sp, #1416
    bl SYM(error_os)
    add x0, sp, #1392
    mov x1, #320
    bl SYM(doc_sb_init)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_stale_fail1
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    add x11, sp, #1432
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #1392
    ADDR x1, dw_s_ri_stale_fail2
    bl SYM(doc_sb_put_c)
    add x0, sp, #1392
    add x11, sp, #1416
    ldp x1, x2, [x11]
    cbz x1, 186f
    bl SYM(doc_sb_put)
186: add x0, sp, #1392
    add x1, sp, #1416
    bl dw_sb_to_str
    add x11, sp, #1416
    ldp x0, x1, [x11]
    bl SYM(error_internal)
    b 99f

105: // Missing beads.db: take HOLD_TWO | HOLD_OPENERS_EX, create empty 4096-byte SQLite DB (user_version=0),
    // release locks, and emit br's exact SYNC_CONFLICT ("Database appeared before its inode authority was bound").
    add x0, sp, #(96 + DWP_SU)
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #304
    bl SYM(hold_take)
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f
    // Re-check under lock: if db_path appeared concurrently, abort via database_locked
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    add x1, sp, #1456
    bl dw_lstat
    cmn x0, #E_NOENT
    b.eq 106f
    add x0, sp, #304
    bl SYM(hold_drop)
    ldp x0, x1, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(error_database_locked)
    b 99f
106: mov x0, #4096
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x1, dw_empty_sqlite_hdr
    mov x2, #108
    bl dw_memcpy
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    mov x1, x25
    mov x2, #4096
    mov x3, #0                      // as the umask has it
    bl SYM(file_put_mode)
    cbnz x0, 107f
    ldr x0, [sp, #(96 + DWP_SU + SU_DB + 8)]
    add x0, x0, #32
    bl SYM(arena_alloc)
    mov x25, x0
    ldp x1, x2, [sp, #(96 + DWP_SU + SU_DB)]
    bl dw_memcpy
    mov x0, x25
    ldr x1, [sp, #(96 + DWP_SU + SU_DB + 8)]
    mov x2, #1
    bl SYM(commit_mark_db)
107: add x0, sp, #304
    bl SYM(hold_drop)
    ADDR x0, dw_s_ri_nodbinode
    mov x1, #dw_s_ri_nodbinode_len
    bl SYM(error_sync_conflict)
    b 99f

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(1456 + STAT_STRUCT)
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
    CMP_ABS x21, w9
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

    // Optional strings: backup_path, rename_to, affected_tables, affected_predicate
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
    cbz x0, 11f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 11f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_RTO_P]
11: add x0, sp, #32
    ADDR x1, dw_s_k_atbl
    mov x2, #15
    bl SYM(jsonv_get)
    cbz x0, 12f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 12f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_ATBL_P]
12: add x0, sp, #32
    ADDR x1, dw_s_k_apred
    mov x2, #18
    bl SYM(jsonv_get)
    cbz x0, 2f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 2f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x19, #SA_APRED_P]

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
    CMP_ABS x24, w9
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

// dw_try_ws_for_undo(x0=cli_db_or_0, x1=DW_PREP* out) -> 1 found, 0 no_ws, -1 NOT_MINE, -3 if the settings of the one in SU_DIR can't be read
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
    cmp x0, #1
    b.eq 96f
    cbnz x0, 97f

    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, sp, #96
    bl SYM(doc_read_metadata_json)
    cbnz x0, 97f

    cbz x19, 2f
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
96: mov x0, #-3
    b 99f
97: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// dw_undo_locks(x0 = const SETUP *setup, x1 = a dry run?): leaves br's lock files. One that isn't dry has looked for a pending merge in the database before, as one
// of those who have it open
dw_undo_locks:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #HOLD_TWO
    cbnz x1, 1f
    ldr x0, [x19, #SU_DB]
    bl dw_stat_exists
    cbz x0, 1f
    mov x20, #(HOLD_TWO | HOLD_OPENERS_SH)
1:  mov x0, x19
    mov x1, x20
    bl dw_touch_locks
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// FN(doc_run_undo)(x0=LINE* line, x1=cli_db_or_0) -> exit status or NOT_MINE
FN(doc_run_undo)
    sub sp, sp, #880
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
    // [sp, #512..639] REPAIR_SESS undo_sess (128B)
    // [sp, #640..767] HOLD (128B)
    // [sp, #768..775] hold_active (0/1)
    // [sp, #776..783] sess_active (0/1)
    // [sp, #784..791] line_no (1-based)
    // [sp, #792..807] actions_path_save STR
    // [sp, #808..823] fixer_str STR
    mov x19, x0                     // line
    mov x20, x1                     // cli_db_or_0
    str xzr, [sp, #768]
    str xzr, [sp, #776]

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
    mov x0, x19
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    mov x1, x0
    mov x0, x21
    bl dw_rich_look
    cbnz x0, 97f

    // Discover workspace (optional for doctor undo!)
    mov x0, x20
    add x1, sp, #96
    bl dw_try_ws_for_undo
    cmn x0, #1
    b.eq 97f
    cmn x0, #3
    b.ne 30f
    ldr x9, [sp, #472]              // a dry run goes on without the settings
    cbnz x9, 97f
    add x0, sp, #(96 + DWP_SU + SU_DIR)
    bl dw_settings_said
    b 97f
30: str x0, [sp, #456]              // has_ws (0 or 1)
    cbz x0, 5f
    add x0, sp, #(96 + DWP_SU + SU_DIR)
    add x1, sp, #(96 + DWP_SU + SU_DB)
    ldr x2, [sp, #464]
    bl SYM(doc_startup_said)
    cbnz x0, 99f
    mov x0, #0
    bl SYM(doc_engine_state)
    cbz x0, 31f
    bl SYM(setup_no_db)
    cbnz x0, 97f
31:
    // Workspace found: live undo checks Gate 3 sync.merge_pending FIRST!
    ldr x9, [sp, #472]              // dry_run
    cbnz x9, 3f
    add x0, sp, #(96 + DWP_SU + SU_DB)
    add x1, sp, #352
    add x2, sp, #368
    bl dw_mutation_merge_pending
    tbnz x0, #63, 97f
    cbz x0, 3f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 1f                  // F_NO_DB: that is said before doctor begins
    add x0, sp, #(96 + DWP_SU)
    bl SYM(nodb_may_write)
    cbnz x0, 97f
1:  add x0, sp, #(96 + DWP_SU)
    ldr x1, [sp, #472]
    bl dw_undo_locks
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
    ldr x1, [sp, #472]
    bl dw_undo_locks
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
    ldr x1, [sp, #472]
    bl dw_undo_locks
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
    cbz x0, 125f
    mov x0, #0
    bl SYM(doc_engine_state)
    cbnz x0, 97f
    b 15f
125: // run-id not found!
    ldr x9, [sp, #456]
    cbz x9, 13f
    add x0, sp, #(96 + DWP_SU)
    ldr x1, [sp, #472]
    bl dw_undo_locks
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

15: // Read & parse actions.jsonl (empty if ENOENT; malformed lines become parse_action failure steps!)
    stp xzr, xzr, [sp, #384]
    str xzr, [sp, #400]             // actions DVEC
    stp xzr, xzr, [sp, #408]
    str xzr, [sp, #424]             // steps DVEC

    add x0, sp, #320
    ADDR x1, dw_s_actions_jsonl
    add x2, sp, #792
    bl dw_join_c
    add x11, sp, #792
    ldr x0, [x11]
    add x1, sp, #352
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 24f
    cbz x0, 19f
    add x1, sp, #352
    bl SYM(error_os)
    ldp x0, x1, [sp, #352]
    bl SYM(error_io)
    b 99f

19: ldp x21, x22, [sp, #352]        // p, n
    mov x23, #0                     // i
    mov x9, #0
    str x9, [sp, #784]              // line_no
20: cmp x23, x22
    b.hs 24f
    ldr x9, [sp, #784]
    add x9, x9, #1
    str x9, [sp, #784]
    mov x24, x23
21: cmp x23, x22
    b.hs 22f
    ldrb w9, [x21, x23]
    cmp w9, #10
    b.eq 22f
    add x23, x23, #1
    b 21b
22: sub x10, x23, x24
    cbz x10, 23f
    add x9, x21, x24
    stp x9, x10, [sp, #368]
    add x0, sp, #384
    mov x1, #SA_SIZE
    bl dw_vec_push
    mov x25, x0
    ldp x0, x1, [sp, #368]
    mov x2, x25
    bl dw_parse_stored_action
    cbnz x0, 23f
    // Pop bad entry & push parse_action failure step
    ldr x9, [sp, #(384 + WV_LEN)]
    sub x9, x9, #1
    str x9, [sp, #(384 + WV_LEN)]
    add x0, sp, #408
    mov x1, #US_SIZE
    bl dw_vec_push
    mov x26, x0
    add x0, sp, #432
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_act_line_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [sp, #784]
    bl SYM(doc_sb_u64)
    add x0, sp, #432
    add x1, x26, #US_PATH_P
    bl dw_sb_to_str
    ADDR x9, dw_s_op_parse_act
    mov x10, #dw_s_op_parse_act_len
    stp x9, x10, [x26, #US_OP_P]
    ADDR x9, dw_s_us_parse_err
    mov x10, #dw_s_us_parse_err_len
    stp x9, x10, [x26, #US_ST_P]
    add x11, sp, #792
    ldp x9, x10, [x11]
    stp x9, x10, [x26, #US_BAK_P]
23: cmp x23, x22
    b.hs 24f
    add x23, x23, #1
    b 20b

24: add x0, sp, #320
    ADDR x1, dw_s_backups
    add x2, sp, #336                // backups_dir
    bl dw_join_c

    // Live undo vs Dry-run!
    ldr x9, [sp, #472]              // dry_run
    cbnz x9, 25f

    // ---- LIVE UNDO ----
    // 1. Acquire HOLD_TWO if workspace exists
    ldr x9, [sp, #456]
    cbz x9, 242f
    add x0, sp, #640
    mov x1, #H_SIZE
    bl dw_memzero
    add x0, sp, #(96 + DWP_SU)
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, sp, #640
    bl SYM(hold_take)
    cbnz x0, 99f
    mov x9, #1
    str x9, [sp, #768]              // hold_active = 1
    ldr x0, [sp, #(96 + DWP_SU + SU_DB)]
    bl SYM(ddb_opened_write)

242: // 2. Create fresh undo run-dir so restore writes are audited
    add x0, sp, #272                // repo_root
    mov x1, #0                      // dry_run = 0
    add x2, sp, #512                // undo_sess
    bl dw_session_create
    tbz x0, #63, 243f
    mov x21, x0
    ldr x9, [sp, #768]
    cbz x9, 2425f
    add x0, sp, #640
    bl SYM(hold_drop)
2425: mov x0, x21
    add x1, sp, #352
    bl SYM(error_os)
    ldp x0, x1, [sp, #352]
    bl SYM(error_io)
    b 99f

243: mov x9, #1
    str x9, [sp, #776]              // sess_active = 1
    // fixer_id = "doctor_undo[<run_id>]"
    add x0, sp, #432
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_fx_undo1
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_put)
    add x0, sp, #432
    mov w1, #']'
    bl SYM(doc_sb_byte)
    add x0, sp, #432
    add x1, sp, #808
    bl dw_sb_to_str
    add x11, sp, #808
    ldr x1, [x11]
    add x0, sp, #512
    bl dw_session_set_fixer

    // 3. Restore each action in REVERSE order!
    ldp x21, x22, [sp, #(384 + WV_PTR)]
245: cbz x22, 31f
    sub x22, x22, #1
    add x0, sp, #408
    mov x1, #US_SIZE
    bl dw_vec_push
    mov x23, x0                     // UNDO_STEP*
    mov x9, #SA_SIZE
    madd x3, x22, x9, x21           // &actions[i]
    add x0, sp, #512                // undo_sess
    add x1, sp, #320                // run_dir
    add x2, sp, #336                // backups_dir
    mov x4, x23
    bl dw_undo_restore_one
    b 245b

25: // ---- DRY-RUN PLAN ----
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

30: // Dry-run planning succeeded! Touch HOLD_TWO if workspace exists
    ldr x9, [sp, #456]
    cbz x9, 31f
    add x0, sp, #(96 + DWP_SU)
    ldr x1, [sp, #472]
    bl dw_undo_locks

31: stp xzr, xzr, [sp, #480]        // restored=0, skipped=0
    str xzr, [sp, #496]             // failed=0
    ldp x21, x22, [sp, #(408 + WV_PTR)]
32: cbz x22, 33f
    ldp x0, x1, [x21, #US_ST_P]
    bl dw_undo_step_kind
    add x9, sp, #480
    ldr x10, [x9, x0, lsl #3]
    add x10, x10, #1
    str x10, [x9, x0, lsl #3]
    add x21, x21, #US_SIZE
    sub x22, x22, #1
    b 32b

33: // If live undo && failed == 0 -> mark_report_undone
    ldr x9, [sp, #472]
    cbnz x9, 34f
    ldr x9, [sp, #496]
    cbnz x9, 34f
    add x0, sp, #320                // run_dir
    add x1, sp, #304                // run_id
    bl dw_mark_report_undone

34: // Close undo session & drop HOLD_TWO
    ldr x9, [sp, #776]
    cbz x9, 345f
    add x0, sp, #512
    bl dw_session_close
345: ldr x9, [sp, #768]
    cbz x9, 35f
    add x0, sp, #640
    bl SYM(hold_drop)

35: mov w0, #OPT_JSON               // the line alone: a refusal before this asks the environment, too
    bl SYM(line_global)
    str x0, [sp, #464]
    mov w0, #OPT_ROBOT
    bl SYM(line_global)
    ldr x9, [sp, #464]
    orr x9, x9, x0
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
    ADDR x1, dw_s_uj_3a
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #472]
    cbz x9, 351f
    add x0, sp, #432
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ADDR x1, dw_s_uj_3b_t
    bl SYM(doc_sb_put_c)
    b 352f
351: add x0, sp, #432
    add x11, sp, #(512 + RS_RUNID_P)
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #432
    ADDR x1, dw_s_uj_3b_f
    bl SYM(doc_sb_put_c)
352: ldp x21, x22, [sp, #(408 + WV_PTR)]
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
    add sp, sp, #880
    ret
END(doc_run_undo)

// ============================================================================
// SECTION 11: Run-Dir Session (`.doctor/runs/<run-id>/`) & `mutate()` Chokepoint
// ============================================================================

// dw_now_ns(void) -> uint64_t wall-clock nanoseconds since Unix epoch
dw_now_ns:
    sub sp, sp, #32
    stp x29, x30, [sp]
    mov x29, sp
    add x0, sp, #16
    bl SYM(sys_clock)
    ldp x9, x10, [sp, #16]
    movz x11, #0xca00
    movk x11, #0x3b9a, lsl #16      // 1_000_000_000
    madd x0, x9, x11, x10
    ldp x29, x30, [sp]
    add sp, sp, #32
    ret

// dw_fsync_dir(x0=cstr dir_path) -> 0 (best-effort)
dw_fsync_dir:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 1f
    mov x19, x0
    bl SYM(sys_fsync)
    mov x0, x19
    bl SYM(sys_close)
1:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_mkdir_p(x0=p, x1=n) -> 0 ok or -errno
dw_mkdir_p:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x1, 80f
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x21, x0                     // mutable copy
    mov x1, x19
    mov x2, x20
    bl dw_memcpy
    mov x22, #1                     // index
1:  cmp x22, x20
    b.hi 80f
    cmp x22, x20
    b.eq 2f
    ldrb w9, [x21, x22]
    CMP_SEP w9
    b.ne 9f
2:  ldrb w19, [x21, x22]            // saved byte (NUL or '/')
    strb wzr, [x21, x22]
    mov x0, x21
    mov x1, #0777
    bl SYM(sys_mkdir)
    cbz x0, 8f
    cmn x0, #E_EXIST
    b.ne 90f
    mov x0, x21
    bl dw_stat_is_dir
    cbnz x0, 8f
    // Blocked by non-dir
    cmp x22, x20
    mov x9, #-E_EXIST
    mov x10, #-E_NOTDIR
    csel x0, x9, x10, eq
    b 99f
8:  strb w19, [x21, x22]
9:  add x22, x22, #1
    b 1b
80: mov x0, #0
    b 99f
90: // x0 already -errno
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_rel_path(x0=STR* repo_root, x1=STR* full, x2=STR* rel_out)
// Strips "<repo_root>/" prefix if present, else returns full.
dw_rel_path:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // repo_root
    mov x20, x1                     // full
    mov x21, x2                     // rel_out
    ldp x9, x10, [x19]              // rp, rn
    ldp x11, x12, [x20]             // fp, fn
    cbz x10, 5f
    cmp x12, x10
    b.ls 5f
    ldrb w13, [x11, x10]
    CMP_SEP w13
    b.ne 5f
    mov x0, x9
    mov x1, x11
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, 5f
    ldp x9, x10, [x19]
    ldp x11, x12, [x20]
    add x11, x11, x10
    add x11, x11, #1
    sub x12, x12, x10
    sub x12, x12, #1
    stp x11, x12, [x21]
    b 9f
5:  ldp x11, x12, [x20]
    stp x11, x12, [x21]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_ensure_doctor_in_gitignore_safe(x0=STR* repo_root) -> 0 ok or -errno
// Atomic tmp+rename matching run_dir.rs::ensure_doctor_in_gitignore (respects owner-readonly .gitignore).
dw_ensure_doctor_in_gitignore_safe:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   gi STR
    // [sp, #64..79]   orig STR
    // [sp, #80..95]   line STR
    // [sp, #96..119]  SBUF
    // [sp, #160..]    stat buf
    ADDR x1, dw_s_dot_gitignore
    add x2, sp, #48
    bl dw_join_c

    // lstat(.gitignore)
    ldr x0, [sp, #48]
    add x1, sp, #160
    bl dw_lstat
    tbnz x0, #63, 20f
    add x9, sp, #160
    DW_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.ne 1f
    mov x0, #-E_ISDIR
    b 99f
1:  cmp w11, #S_IFREG
    b.ne 2f
    // SACRED INVARIANT: skip if not owner-writable (mode & 0200 == 0)
    tst w10, #0200
    b.eq 80f
2:  ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 99f

    // Scan lines for .doctor/, .doctor, /.doctor/
    ldp x19, x20, [sp, #64]
    mov x21, #0
3:  cmp x21, x20
    b.hs 10f
    mov x22, x21
4:  cmp x21, x20
    b.hs 5f
    ldrb w9, [x19, x21]
    cmp w9, #10
    b.eq 5f
    add x21, x21, #1
    b 4b
5:  sub x10, x21, x22
    add x9, x19, x22
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_trim)
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_dot_doctor_sl
    bl dw_str_eq_c
    cbnz x0, 80f
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_dot_doctor
    bl dw_str_eq_c
    cbnz x0, 80f
    ldp x0, x1, [sp, #80]
    ADDR x2, dw_s_sl_dot_doctor_sl
    bl dw_str_eq_c
    cbnz x0, 80f
    cmp x21, x20
    b.hs 10f
    add x21, x21, #1
    b 3b

10: add x0, sp, #96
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
    ADDR x1, dw_s_gi_new
    mov x2, #dw_s_gi_new_len
    bl SYM(doc_sb_put)
    ldr x0, [sp, #48]
    ldp x1, x2, [sp, #(96 + WV_PTR)]
    mov x3, #0600
    bl SYM(file_put_mode)
    b 99f

20: cmn x0, #E_NOENT
    b.ne 99f
    ldr x0, [sp, #48]
    ADDR x1, dw_s_gi_new
    mov x2, #dw_s_gi_new_len
    mov x3, #0600
    bl SYM(file_put_mode)
    b 99f

80: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// dw_generate_run_id(x0=STR* repo_root, x1=STR* out_id)
// Generates "<YYYYMMDDTHHMMSSZ>__<6hex>" matching run_dir.rs::generate_run_id.
dw_generate_run_id:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   DATE now (sec, ns)
    // [sp, #64..79]   rfc STR
    // [sp, #80..103]  SBUF (hash input)
    // [sp, #104..127] SBUF (iso 16B)
    // [sp, #128..159] sha256 digest (32B)
    // [sp, #160..175] tmp u64/u32
    mov x19, x0                     // repo_root
    mov x20, x1                     // out_id

    add x0, sp, #48
    bl SYM(sys_clock)
    // date_format_chrono expects DATE { i64 sec, u32 ns, u32 0 }
    ldr x9, [sp, #56]
    str w9, [sp, #56]
    str wzr, [sp, #60]
    add x0, sp, #48
    add x1, sp, #64
    bl SYM(date_format_chrono)

    // Strip '-' and ':' from first 19 bytes -> "YYYYMMDDTHHMMSS" + "Z"
    add x0, sp, #104
    mov x1, #32
    bl SYM(doc_sb_init)
    ldp x21, x9, [sp, #64]
    mov x22, #0
1:  cmp x22, #19
    b.hs 2f
    ldrb w1, [x21, x22]
    add x22, x22, #1
    cmp w1, #'-'
    b.eq 1b
    cmp w1, #':'
    b.eq 1b
    add x0, sp, #104
    bl SYM(doc_sb_byte)
    b 1b
2:  add x0, sp, #104
    mov w1, #'Z'
    bl SYM(doc_sb_byte)

    // Build hash input: repo_root || iso(16) || nanos(le8) || pid(le4) || ordinal(le8)
    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    ldp x1, x2, [sp, #(104 + WV_PTR)]
    bl SYM(doc_sb_put)
    ldr x9, [sp, #48]
    ldr w10, [sp, #56]
    movz x11, #0xca00
    movk x11, #0x3b9a, lsl #16
    madd x1, x9, x11, x10
    add x0, sp, #80
    bl dw_sb_u64_le
    bl SYM(sys_getpid)
    str w0, [sp, #160]
    add x0, sp, #80
    add x1, sp, #160
    mov x2, #4
    bl SYM(doc_sb_put)
    ADDR x9, SYM(dw_run_id_counter)
    ldr x1, [x9]
    add x10, x1, #1
    str x10, [x9]
    add x0, sp, #80
    bl dw_sb_u64_le

    // SHA-256 -> hex32 -> append "__" + first 6 hex chars onto iso SBUF
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    add x2, sp, #128
    bl SYM(sha256)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, sp, #128
    mov x1, x21
    bl SYM(hex32)
    add x0, sp, #104
    ADDR x1, dw_s_dunder
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x21
    mov x2, #6
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov x1, x20
    bl dw_sb_to_str

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// dw_session_set_fixer(x0=REPAIR_SESS* sess, x1=cstr fixer)
dw_session_set_fixer:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl dw_c_len
    stp x20, x0, [x19, #RS_FIXER_P]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_session_close(x0=REPAIR_SESS* sess)
dw_session_close:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #RS_ACT_FD]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
    mov x9, #-1
    str x9, [x19, #RS_ACT_FD]
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_session_create(x0=STR* repo_root, x1=dry_run, x2=REPAIR_SESS* out) -> 0 ok or -errno
dw_session_create:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   runs_root STR
    // [sp, #64..79]   runs_parent STR
    // [sp, #80..95]   latest_link STR
    // [sp, #96..111]  rel_target STR
    // [sp, #112..127] tmp_link STR
    // [sp, #128..143] report_path STR
    // [sp, #144..167] SBUF
    mov x19, x0                     // repo_root
    mov x20, x1                     // dry_run
    mov x21, x2                     // out REPAIR_SESS*

    mov x0, x21
    mov x1, #RS_SIZE
    bl dw_memzero
    mov x9, #-1
    str x9, [x21, #RS_ACT_FD]
    ldp x9, x10, [x19]
    stp x9, x10, [x21, #RS_REPO_P]
    str x20, [x21, #RS_DRY_RUN]
    mov x0, x21
    ADDR x1, dw_s_op_doctor
    bl dw_session_set_fixer

    // Check BR_DOCTOR_RUNS_DIR
    ADDR x0, dw_env_runs_dir
    bl SYM(env_find)
    cbnz x0, 10f

    // Unset: ensure .doctor/ in <repo>/.gitignore BEFORE creating any .doctor/ dirs
    mov x0, x19
    bl dw_ensure_doctor_in_gitignore_safe
    tbnz x0, #63, 99f
    mov x0, x19
    ADDR x1, dw_s_dot_doctor_runs
    add x2, sp, #48
    bl dw_join_c
    b 15f

10: // BR_DOCTOR_RUNS_DIR set
    mov x9, #1
    str x9, [x21, #RS_HAS_ENV_DIR]
    mov x22, x0
    bl dw_c_len
    stp x22, x0, [sp, #64]
    add x0, sp, #64
    ADDR x1, dw_s_runs
    add x2, sp, #48
    bl dw_join_c

15: // Create runs_root
    ldp x0, x1, [sp, #48]
    bl dw_mkdir_p
    tbnz x0, #63, 99f

    // Generate run_id
    mov x0, x19
    add x1, x21, #RS_RUNID_P
    bl dw_generate_run_id

    // run_dir = runs_root / run_id; backups = run_dir / backups
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [x21, #RS_RUNID_P]
    add x4, x21, #RS_RUNDIR_P
    bl dw_join_path
    add x0, x21, #RS_RUNDIR_P
    ADDR x1, dw_s_backups
    add x2, x21, #RS_BAKDIR_P
    bl dw_join_c
    ldp x0, x1, [x21, #RS_BAKDIR_P]
    bl dw_mkdir_p
    tbnz x0, #63, 99f

    // Open actions.jsonl (O_WRONLY|O_CREAT|O_APPEND, 0644)
    add x0, x21, #RS_RUNDIR_P
    ADDR x1, dw_s_actions_jsonl
    add x2, x21, #RS_ACT_P
    bl dw_join_c
    ldr x0, [x21, #RS_ACT_P]
    NUMBER w1, (O_WRONLY | O_CREAT | O_APPEND)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 99f
    str x0, [x21, #RS_ACT_FD]

    // Touch empty report.json placeholder
    add x0, x21, #RS_RUNDIR_P
    ADDR x1, dw_s_report_json
    add x2, sp, #128
    bl dw_join_c
    ldr x0, [sp, #128]
    NUMBER w1, (O_WRONLY | O_CREAT | O_APPEND)
    mov x2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 90f
    bl SYM(sys_close)

    // Atomic latest symlink: <parent(runs_root)>/latest -> runs/<run_id>
    add x0, sp, #48
    add x1, sp, #64
    bl dw_parent_dir
    cbnz x0, 20f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #64]
20: add x0, sp, #64
    ADDR x1, dw_s_latest
    add x2, sp, #80
    bl dw_join_c

    // rel_target = "runs/<run_id>"
    add x0, sp, #144
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, dw_s_runs_sl
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [x21, #RS_RUNID_P]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    add x1, sp, #96
    bl dw_sb_to_str

    // tmp_link = <parent>/.latest.doctor-tmp.<pid>.<nanos>
    add x0, sp, #144
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, dw_s_latest_tmp
    bl SYM(doc_sb_put_c)
    bl SYM(sys_getpid)
    mov x1, x0
    add x0, sp, #144
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    bl dw_now_ns
    mov x1, x0
    add x0, sp, #144
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    add x1, sp, #112
    bl dw_sb_to_str

    ldr x0, [sp, #112]
    bl SYM(sys_unlink)
    ldr x0, [sp, #96]               // target
    ldr x1, [sp, #112]              // tmp_link
    bl SYM(sys_symlink)
    tbnz x0, #63, 90f
    ldr x0, [sp, #112]
    ldr x1, [sp, #80]               // latest_link
    bl SYM(sys_rename)
    tbnz x0, #63, 90f
    ldr x0, [sp, #64]
    bl dw_fsync_dir

    bl dw_now_ns
    str x0, [x21, #RS_START_NS]
    mov x0, #0
    b 99f

90: mov x22, x0
    mov x0, x21
    bl dw_session_close
    mov x0, x22
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// dw_verbatim_backup_path(x0=REPAIR_SESS* sess, x1=STR* rel, x2=STR* bak_abs_out, x3=STR* bak_rel_out)
dw_verbatim_backup_path:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF
    // [sp, #88..103] cand_rel STR
    // [sp, #104..119] cand_abs STR
    mov x19, x0                     // sess
    mov x20, x1                     // rel
    mov x21, x2                     // bak_abs_out
    mov x22, x3                     // bak_rel_out

    ldp x0, x1, [x19, #RS_BAKDIR_P]
    ldp x2, x3, [x20]
    mov x4, x21
    bl dw_join_path
    ldr x0, [x21]
    bl dw_stat_exists
    cbnz x0, 1f
    stp xzr, xzr, [x22]             // primary -> backup_path omitted
    b 99f

1:  bl dw_now_ns
    mov x23, x0                     // stamp
    mov x24, #0                     // collision
2:  add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_dot_versions_sl
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    mov w1, #'-'
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    mov w1, #SEP
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    add x1, sp, #88
    bl dw_sb_to_str

    ldp x0, x1, [x19, #RS_BAKDIR_P]
    ldp x2, x3, [sp, #88]
    add x4, sp, #104
    bl dw_join_path
    ldr x0, [sp, #104]
    bl dw_stat_exists
    cbz x0, 3f
    add x24, x24, #1
    b 2b

3:  ldp x9, x10, [sp, #104]
    stp x9, x10, [x21]
    ldp x9, x10, [sp, #88]
    stp x9, x10, [x22]
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_write_verbatim_backup(x0=STR* src, x1=STR* dst, x2=STR* bytes, x3=mode) -> 0 ok or -errno
dw_write_verbatim_backup:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] parent STR
    // [sp, #64..79] live STR
    mov x19, x0                     // src
    mov x20, x1                     // dst
    mov x21, x2                     // bytes
    mov x22, x3                     // mode

    mov x0, x20
    add x1, sp, #48
    bl dw_parent_dir
    cbz x0, 1f
    ldp x0, x1, [sp, #48]
    bl dw_mkdir_p
    tbnz x0, #63, 99f
1:  ldr x0, [x20]
    ldp x1, x2, [x21]
    and x3, x22, #07777
    bl SYM(file_put_mode)
    tbnz x0, #63, 99f

    // cmp_strict: verify live src still equals bytes
    ldr x0, [x19]
    add x1, sp, #64
    bl SYM(file_map)
    tbnz x0, #63, 99f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x21]
    bl dw_str_eq
    cbnz x0, 80f
    mov x0, #-5                     // -EIO (cmp-strict mismatch)
    b 99f
80: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// dw_append_action_line(x0=REPAIR_SESS* sess, x1=p, x2=n) -> 0 ok or -errno
dw_append_action_line:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #RS_ACT_FD]
    bl SYM(write_all)
    tbnz x0, #63, 99f
    ldr x0, [x19, #RS_ACT_FD]
    bl SYM(sys_fsync)
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_emit_dry_run_stderr(x0=STR* path, x1=op_cstr)
dw_emit_dry_run_stderr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // path STR*
    mov x20, x1                     // op_cstr
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dw_s_dry_mut1
    mov x1, #dw_s_dry_mut1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ADDR x0, dw_s_colon_sp
    mov x1, #2
    bl SYM(out_bytes)
    mov x0, x20
    bl dw_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    ADDR x0, dw_s_nl_one
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(note_here)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// What a repair may change is what lies in the workspace's .beads and .doctor, and its .gitignore (ensure_in_scope in br's doctor_subsystems/mutate.rs)
BSS_SYM(g_dw_refusal, 16, 4)        // STR: br's words for what it doesn't touch
    RELRO
.p2align 3
dw_scopes: .quad dw_rgi_0, dw_s_dot_doctor, dw_s_dot_gitignore, 0
    RODATA
TEXT_LIT dw_s_scope1, "Internal error: doctor: path "
TEXT_LIT dw_s_scope2, " is outside write_scopes (refused for safety)"
    TEXT

// dw_canon(x0 = const STR *path, x1 = STR *out) -> 0 or -1: the path as the system has it. Where it isn't there, the nearest folder above that is, and the rest behind it
//   x19 path  x20 out  x21 how much of it is looked for  [sp, #40] a copy of that, then STR, what the system says
.p2align 2
dw_canon:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #8]
1:  add x0, x21, #1
    bl SYM(arena_alloc)
    str x0, [sp, #40]
    ldr x1, [x19]
    mov x2, x21
    bl dw_memcpy
    ldr x0, [sp, #40]
    add x1, sp, #48
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbz x0, 4f
    ldr x9, [x19]
2:  cbz x21, 9f
    sub x21, x21, #1
    ldrb w10, [x9, x21]
    CMP_SEP w10
    b.ne 2b
    cbnz x21, 1b
    mov x21, #1                     // "/" is always there
    b 1b
4:  ldr x9, [sp, #56]
    ldr x10, [x19, #8]
    sub x10, x10, x21
    add x0, x9, x10
    str x0, [x20, #8]
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [x20]
    ldp x1, x2, [sp, #48]
    bl dw_memcpy
    ldr x0, [x20]
    ldr x9, [sp, #56]
    add x0, x0, x9
    ldp x1, x2, [x19]
    add x1, x1, x21
    sub x2, x2, x21
    bl dw_memcpy
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_under(x0 = const STR *path, x1 = const STR *folder) -> 1 if the path is that one or lies in it
.p2align 2
dw_under:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x3, x5
    b.lo 8f
    b.eq 1f
    ldrb w9, [x2, x5]
    CMP_SEP w9
    b.ne 8f
1:  mov x0, x2
    mov x1, x4
    mov x2, x5
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// dw_refused(x0 = const STR *workspace, x1 = const STR *path) -> 1 if br doesn't change a file there: g_dw_refusal has its words. Else 0
//   x19 workspace  x20 path  x21 where in dw_scopes  [sp, #32] x21's old value  [sp, #40] STR, the path  [sp, #56] STR, a place that is allowed  [sp, #72] SBUF
.p2align 2
dw_refused:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    add x1, sp, #40
    bl dw_canon
    cbnz x0, 3f
    ADDR x21, dw_scopes
1:  ldr x0, [x21]
    cbz x0, 3f
    bl dw_c_len
    mov x3, x0
    ldr x2, [x21], #8
    ldp x0, x1, [x19]
    add x4, sp, #56
    bl dw_join_path
    add x0, sp, #56
    add x1, sp, #56
    bl dw_canon
    cbnz x0, 1b
    add x0, sp, #40
    add x1, sp, #56
    bl dw_under
    cbz x0, 1b
    mov x0, #0
    b 9f
3:  add x0, sp, #72
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, dw_s_scope1
    mov x2, #dw_s_scope1_len
    bl SYM(doc_sb_put)
    add x0, sp, #72
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #72
    ADDR x1, dw_s_scope2
    mov x2, #dw_s_scope2_len
    bl SYM(doc_sb_put)
    add x0, sp, #72
    ADDR x1, SYM(g_dw_refusal)
    bl dw_sb_to_str
    mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_refusal_warn(x0 = text, x1 = text, x2 = text, x3 = flags): "Warning: " and these three with a NUL behind each, and g_dw_refusal
//   x19 flags  [sp, #24] SBUF  [sp, #48] the second and the third text
.p2align 2
dw_refusal_warn:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    stp x1, x2, [sp, #48]
    add x1, sp, #24
    bl dw_sb_begin_c
    add x0, sp, #24
    ldr x1, [sp, #48]
    bl SYM(doc_sb_put_c)
    add x0, sp, #24
    ldr x1, [sp, #56]
    bl SYM(doc_sb_put_c)
    add x0, sp, #24
    ADDR x9, SYM(g_dw_refusal)
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(24 + WV_PTR)]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_warn_str
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_sb_begin_c(x0 = text, x1 = SBUF *): a new buffer with this text, which has a NUL behind it
.p2align 2
dw_sb_begin_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    mov x0, x1
    mov x1, #320
    bl SYM(doc_sb_init)
    ldr x0, [sp, #24]
    ldr x1, [sp, #16]
    bl SYM(doc_sb_put_c)
    ldp x29, x30, [sp], #32
    ret

// dw_outside_warn(x0 = text, x1 = const STR *path, x2 = flags): what br says of an issues.jsonl outside of the workspace, which it doesn't repair
//   x19 flags  [sp, #24] SBUF  [sp, #48] the path
.p2align 2
dw_outside_warn:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    str x1, [sp, #48]
    add x1, sp, #24
    bl dw_sb_begin_c
    add x0, sp, #24
    ADDR x1, dw_s_outside
    bl SYM(doc_sb_put_c)
    add x0, sp, #24
    ldr x9, [sp, #48]
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(24 + WV_PTR)]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_warn_str
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_mutate_file(x0=REPAIR_SESS* sess, x1=STR* path, x2=mut_kind, x3=arg1, x4=arg2) -> 0 ok or -errno
// mut_kind: 0=MUT_WRITE(p,n), 1=MUT_APPEND(p,n), 2=MUT_CHMOD(mode,0), 3=MUT_RENAME(STR* dst,0), 4=MUT_WRITE_MODE(STR* buf,mode)
dw_mutate_file:
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  before_bytes STR
    // [sp, #112..127] before_hash STR
    // [sp, #128..143] after_hash STR
    // [sp, #144..159] rel STR
    // [sp, #160..175] bak_abs STR
    // [sp, #176..191] bak_rel STR
    // [sp, #192..207] parent STR
    // [sp, #208..223] parent2 STR
    // [sp, #224..247] SBUF (JSON record / append buf)
    // [sp, #248..255] existed (0/1)
    // [sp, #256..263] existing_mode
    // [sp, #264..271] started_ns
    // [sp, #272..279] finished_ns
    // [sp, #280..295] after_bytes STR
    // [sp, #368..]    stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // path STR*
    mov x21, x2                     // mut_kind
    mov x22, x3                     // arg1
    mov x23, x4                     // arg2

    // Pick op_name cstr -> x24
    ADDR x24, dw_s_op_write
    cmp x21, #MUT_APPEND
    ADDR x9, dw_s_op_append
    csel x24, x9, x24, eq
    cmp x21, #MUT_CHMOD
    ADDR x9, dw_s_op_chmod
    csel x24, x9, x24, eq
    cmp x21, #MUT_RENAME
    ADDR x9, dw_s_op_rename
    csel x24, x9, x24, eq

    // Step 2: read pre-state bytes & hash
    str xzr, [sp, #248]             // existed = 0
    mov x9, #0644
    str x9, [sp, #256]              // existing_mode = 0644
    stp xzr, xzr, [sp, #96]
    ldr x0, [x20]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 1f
    mov x9, #1
    str x9, [sp, #248]
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl dw_sha256_prefixed
    ldr x0, [x20]
    add x1, sp, #368
    bl SYM(sys_stat)
    cbnz x0, 2f
    add x9, sp, #368
    DW_LOAD_MODE w10, x9
    and w10, w10, #07777
    str x10, [sp, #256]
    b 2f
1:  cmn x0, #E_NOENT
    b.ne 99f
    ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [sp, #112]

2:  // Dry-run check
    ldr x9, [x19, #RS_DRY_RUN]
    cbz x9, 3f
    mov x0, x20
    mov x1, x24
    bl dw_emit_dry_run_stderr
    mov x0, #0
    b 99f

3:  // Compute rel & verbatim backup path
    add x0, x19, #RS_REPO_P
    mov x1, x20
    add x2, sp, #144
    bl dw_rel_path
    mov x0, x19
    add x1, sp, #144
    add x2, sp, #160
    add x3, sp, #176
    bl dw_verbatim_backup_path

    // Step 4: verbatim backup if existed
    ldr x9, [sp, #248]
    cbz x9, 4f
    mov x0, x20
    add x1, sp, #160
    add x2, sp, #96
    ldr x3, [sp, #256]
    bl dw_write_verbatim_backup
    tbnz x0, #63, 99f

4:  // started_at_ns
    bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #264]

    // Step 6: execute atomically
    cmp x21, #MUT_WRITE
    b.eq 10f
    cmp x21, #MUT_WRITE_MODE
    b.eq 11f
    cmp x21, #MUT_APPEND
    b.eq 12f
    cmp x21, #MUT_CHMOD
    b.eq 13f
    cmp x21, #MUT_RENAME
    b.eq 14f
    mov x0, #-E_INVAL
    b 99f

10: // MUT_WRITE(p=x22, n=x23), mode=0644
    mov x0, x20
    add x1, sp, #192
    bl dw_parent_dir
    cbz x0, 101f
    ldp x0, x1, [sp, #192]
    bl dw_mkdir_p
    tbnz x0, #63, 99f
101: ldr x0, [x20]
    mov x1, x22
    mov x2, x23
    ldr x3, [sp, #256]
    and x3, x3, #07777
    bl SYM(file_put_mode)
    tbnz x0, #63, 99f
    b 20f

11: // MUT_WRITE_MODE(STR* buf=x22, mode=x23)
    mov x0, x20
    add x1, sp, #192
    bl dw_parent_dir
    cbz x0, 111f
    ldp x0, x1, [sp, #192]
    bl dw_mkdir_p
    tbnz x0, #63, 99f
111: ldr x0, [x20]
    ldp x1, x2, [x22]
    and x3, x23, #07777
    bl SYM(file_put_mode)
    tbnz x0, #63, 99f
    b 20f

12: // MUT_APPEND(p=x22, n=x23)
    mov x0, x20
    add x1, sp, #192
    bl dw_parent_dir
    cbz x0, 121f
    ldp x0, x1, [sp, #192]
    bl dw_mkdir_p
    tbnz x0, #63, 99f
121: ldp x25, x26, [sp, #96]        // before_bytes
    add x0, x26, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x27, x0                     // merged buf
    cbz x26, 122f
    mov x1, x25
    mov x2, x26
    bl dw_memcpy
122: add x0, x27, x26
    mov x1, x22
    mov x2, x23
    bl dw_memcpy
    ldr x0, [x20]
    mov x1, x27
    add x2, x26, x23
    ldr x3, [sp, #256]
    and x3, x3, #07777
    bl SYM(file_put_mode)
    tbnz x0, #63, 99f
    b 20f

13: // MUT_CHMOD(mode=x22)
    ldr x0, [x20]
    and x1, x22, #07777
    bl SYM(sys_chmod)
    tbnz x0, #63, 99f
    b 20f

14: // MUT_RENAME(STR* dst=x22)
    mov x0, x22
    add x1, sp, #208
    bl dw_parent_dir
    cbz x0, 141f
    ldp x0, x1, [sp, #208]
    bl dw_mkdir_p
    tbnz x0, #63, 99f
141: ldr x0, [x20]
    ldr x1, [x22]
    bl SYM(sys_rename)
    tbnz x0, #63, 99f
    mov x0, x20
    add x1, sp, #192
    bl dw_parent_dir
    cbz x0, 142f
    ldr x0, [sp, #192]
    bl dw_fsync_dir
142: ldr x0, [sp, #208]
    cbz x0, 20f
    bl dw_fsync_dir

20: // Step 7: after_hash & finished_at_ns
    cmp x21, #MUT_RENAME
    b.eq 21f
    ldr x0, [x20]
    add x1, sp, #280
    bl SYM(file_map)
    cbnz x0, 21f
    ldp x0, x1, [sp, #280]
    add x2, sp, #128
    bl dw_sha256_prefixed
    b 22f
21: ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [sp, #128]

22: bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #272]

    // Step 8: format ActionRecord JSON line & append to actions.jsonl
    add x0, sp, #224
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_ar_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #144]          // rel
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, dw_s_ar_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x24                     // op_name
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #224
    ADDR x1, dw_s_ar_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #112]          // before_hash
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, dw_s_ar_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #128]          // after_hash
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, dw_s_ar_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldr x1, [sp, #264]              // started_at_ns
    bl SYM(doc_sb_u64)
    add x0, sp, #224
    ADDR x1, dw_s_ar_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldr x1, [sp, #272]              // finished_at_ns
    bl SYM(doc_sb_u64)
    add x0, sp, #224
    ADDR x1, dw_s_ar_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [x19, #RS_RUNID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, dw_s_ar_8
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [x19, #RS_FIXER_P]
    bl SYM(doc_sb_jstr)
    // Optional backup_path
    ldr x9, [sp, #176]
    cbz x9, 25f
    add x0, sp, #224
    ADDR x1, dw_s_ar_bpath
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_jstr)
25: add x0, sp, #224
    ADDR x1, dw_s_ar_ok_true
    bl SYM(doc_sb_put_c)
    // Optional rename_to
    cmp x21, #MUT_RENAME
    b.ne 26f
    add x0, sp, #224
    ADDR x1, dw_s_ar_rto
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [x22]
    bl SYM(doc_sb_jstr)
26: add x0, sp, #224
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)

    mov x0, x19
    ldp x1, x2, [sp, #(224 + WV_PTR)]
    bl dw_append_action_line

99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret

// dw_sb_u64_zpad(x0=SBUF*, x1=val, x2=width): appends zero-padded decimal u64 of at least `width` digits
dw_sb_u64_zpad:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    add x9, sp, #56
    mov x10, #10
    cbnz x1, 1f
    sub x9, x9, #1
    mov w11, #'0'
    strb w11, [x9]
    b 2f
1:  cbz x1, 2f
    udiv x11, x1, x10
    msub x12, x11, x10, x1
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x1, x11
    b 1b
2:  add x10, sp, #56
    sub x11, x10, x9
3:  cmp x11, x20
    b.hs 4f
    sub x9, x9, #1
    mov w12, #'0'
    strb w12, [x9]
    add x11, x11, #1
    b 3b
4:  mov x0, x19
    mov x1, x9
    mov x2, x11
    bl SYM(doc_sb_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_db_snapshot_write(x0=REPAIR_SESS* sess, x1=table_cstr, x2=pred_cstr_or_0, x3=STR* body, x4=STR out3[3]) -> 0 or -errno
// out3[0]=rel_snap, out3[1]=sha256_prefixed, out3[2]=abs_snap (for scrub on rollback)
dw_db_snapshot_write:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   backups_db STR
    // [sp, #96..111]  cand STR
    // [sp, #112..135] SBUF
    // [sp, #136..143] pred_hex_p
    // [sp, #144..151] stamp (u64)
    mov x19, x0                     // sess
    mov x20, x1                     // table_cstr
    mov x21, x2                     // pred_cstr_or_0
    mov x22, x3                     // body STR*
    mov x23, x4                     // out3 STR[3]

    // Ensure <bak_dir>/db exists
    add x0, x19, #RS_BAKDIR_P
    ADDR x1, dw_s_db_leaf
    add x2, sp, #80
    bl dw_join_c
    ldp x0, x1, [sp, #80]
    bl dw_mkdir_p
    tbnz x0, #63, 99f

    // pred_hash8 = first 8 hex of sha256(trimmed pred or "")
    cbz x21, 1f
    mov x0, x21
    bl dw_c_len
    mov x1, x0
    mov x0, x21
    b 2f
1:  ADDR x0, dw_s_empty
    mov x1, #0
2:  bl dw_sha256_hex
    str x0, [sp, #136]

    // body sha256 prefixed -> out3[1]
    ldp x0, x1, [x22]
    add x2, x23, #16
    bl dw_sha256_prefixed

    // stamp = dw_now_ns()
    bl dw_now_ns
    str x0, [sp, #144]
    mov x24, #0                     // collision 0..999

3:  cmp x24, #1000
    b.hs 90f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov w1, #SEP
    bl SYM(doc_sb_byte)
    add x0, sp, #112
    mov x1, x20
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ADDR x1, dw_s_dunder
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldr x1, [sp, #136]
    mov x2, #8
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, dw_s_dunder
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldr x1, [sp, #144]
    mov x2, #20
    bl dw_sb_u64_zpad
    cbz x24, 4f
    add x0, sp, #112
    ADDR x1, dw_s_dunder
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x24
    mov x2, #3
    bl dw_sb_u64_zpad
4:  add x0, sp, #112
    ADDR x1, dw_s_dot_json
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #96
    bl dw_sb_to_str

    ldr x0, [sp, #96]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL)
    mov x2, #0644
    bl SYM(sys_open)
    cmn x0, #E_EXIST
    b.ne 5f
    add x24, x24, #1
    b 3b

5:  tbnz x0, #63, 99f
    mov x25, x0                     // fd
    ldp x1, x2, [x22]
    bl SYM(write_all)
    mov x26, x0
    mov x0, x25
    bl SYM(sys_fsync)
    mov x24, x0
    mov x0, x25
    bl SYM(sys_close)
    cbnz x26, 85f
    cbnz x24, 86f

    // out3[2] = abs_snap, out3[0] = rel_snap
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x23, #32]
    add x0, x19, #RS_REPO_P
    add x1, sp, #96
    mov x2, x23
    bl dw_rel_path
    mov x0, #0
    b 99f

85: mov x24, x26
86: ldr x0, [sp, #96]
    bl SYM(sys_unlink)
    mov x0, x24
    b 99f
90: mov x0, #-E_EXIST
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// dw_append_db_action(x0=REPAIR_SESS* sess, x1=DB_ACT_REC* rec) -> 0 or -errno
dw_append_db_action:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] SBUF
    // [sp, #56..71] rel STR
    mov x19, x0                     // sess
    mov x20, x1                     // rec

    add x0, x19, #RS_REPO_P
    add x1, x20, #DAR_PATH_P
    add x2, sp, #56
    bl dw_rel_path

    add x0, sp, #32
    mov x1, #768
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, dw_s_ar_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [sp, #56]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_dar_op
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_BHASH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_ar_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_AHASH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_ar_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldr x1, [x20, #DAR_START_NS]
    bl SYM(doc_sb_u64)
    add x0, sp, #32
    ADDR x1, dw_s_ar_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldr x1, [x20, #DAR_END_NS]
    bl SYM(doc_sb_u64)
    add x0, sp, #32
    ADDR x1, dw_s_ar_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x19, #RS_RUNID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_ar_8
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x19, #RS_FIXER_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_dar_atbl
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_TBL_P]
    bl SYM(doc_sb_jstr)
    ldr x9, [x20, #DAR_PRED_P]
    cbz x9, 1f
    add x0, sp, #32
    ADDR x1, dw_s_dar_apred
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_PRED_P]
    bl SYM(doc_sb_jstr)
1:  add x0, sp, #32
    ADDR x1, dw_s_dar_snaps
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_SNAP_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_dar_shas
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #DAR_SSHA_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, dw_s_dar_end
    bl SYM(doc_sb_put_c)

    mov x0, x19
    ldp x1, x2, [sp, #(32 + WV_PTR)]
    bl dw_append_action_line
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// dw_record_legacy_begin(x0=REPAIR_SESS* sess, x1=const STR* paths, x2=npaths, x3=LEGACY_PRE* pre_arr, x4=u64* started_ns_out)
// Returns: 0 ok (proceed), 1 dry_run (stderr emitted; caller skips closure), 2 br doesn't change a file there (g_dw_refusal), or -errno.
dw_record_legacy_begin:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] rel STR
    // [sp, #112..]  stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // paths
    mov x21, x2                     // npaths
    mov x22, x3                     // pre_arr
    mov x23, x4                     // started_ns_out

    mov x24, #0                     // i
1:  cmp x24, x21
    b.hs 10f
    mov x9, #LP_SIZE
    madd x25, x24, x9, x22          // &pre[i]
    mov x0, x25
    mov x1, #LP_SIZE
    bl dw_memzero
    add x26, x20, x24, lsl #4       // &paths[i]
    mov x0, x19
    mov x1, x26
    bl dw_refused
    cbz x0, 13f
    mov x0, #2
    b 99f
13: ldp x9, x10, [x26]
    stp x9, x10, [x25, #LP_PATH_P]
    mov x9, #0644
    str x9, [x25, #LP_MODE]

    ldr x0, [x26]
    add x1, x25, #LP_BYTES_P
    bl SYM(file_map)
    cbnz x0, 2f
    mov x9, #1
    str x9, [x25, #LP_EXISTED]
    ldp x0, x1, [x25, #LP_BYTES_P]
    add x2, x25, #LP_BHASH_P
    bl dw_sha256_prefixed
    ldr x0, [x26]
    add x1, sp, #112
    bl SYM(sys_stat)
    cbnz x0, 3f
    add x9, sp, #112
    DW_LOAD_MODE w10, x9
    and w10, w10, #07777
    str x10, [x25, #LP_MODE]
    b 3f
2:  cmn x0, #E_NOENT
    b.ne 99f
    ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [x25, #LP_BHASH_P]

3:  add x0, x19, #RS_REPO_P
    mov x1, x26
    add x2, sp, #80
    bl dw_rel_path
    mov x0, x19
    add x1, sp, #80
    add x2, x25, #LP_BAK_ABS_P
    add x3, x25, #LP_BAK_REL_P
    bl dw_verbatim_backup_path
    add x24, x24, #1
    b 1b

10: bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    cbz x23, 11f
    str x10, [x23]

11: ldr x9, [x19, #RS_DRY_RUN]
    cbz x9, 20f
    // Dry-run: emit [dry-run] line for each path and return 1!
    mov x24, #0
12: cmp x24, x21
    b.hs 19f
    add x0, x20, x24, lsl #4
    ADDR x1, dw_s_op_legacy
    bl dw_emit_dry_run_stderr
    add x24, x24, #1
    b 12b
19: mov x0, #1
    b 99f

20: // Write verbatim backups for all existing paths
    mov x24, #0
21: cmp x24, x21
    b.hs 80f
    mov x9, #LP_SIZE
    madd x25, x24, x9, x22
    ldr x9, [x25, #LP_EXISTED]
    cbz x9, 22f
    add x0, x25, #LP_PATH_P
    add x1, x25, #LP_BAK_ABS_P
    add x2, x25, #LP_BYTES_P
    ldr x3, [x25, #LP_MODE]
    bl dw_write_verbatim_backup
    tbnz x0, #63, 99f
22: add x24, x24, #1
    b 21b

80: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// dw_record_legacy_finish(x0=REPAIR_SESS* sess, x1=LEGACY_PRE* pre_arr, x2=npaths, x3=started_ns, x4=ok_flag_or_err_str)
// If x4 == 0: ok=true; else x4 is STR* error message (ok=false).
dw_record_legacy_finish:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  SBUF
    // [sp, #104..119] rel STR
    // [sp, #120..135] after_bytes STR
    // [sp, #136..151] after_hash STR
    // [sp, #152..159] finished_ns
    mov x19, x0                     // sess
    mov x20, x1                     // pre_arr
    mov x21, x2                     // npaths
    mov x22, x3                     // started_ns
    mov x23, x4                     // err_str_or_0

    bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #152]

    mov x24, #0
1:  cmp x24, x21
    b.hs 80f
    mov x9, #LP_SIZE
    madd x25, x24, x9, x20          // &pre[i]
    add x0, x19, #RS_REPO_P
    add x1, x25, #LP_PATH_P
    add x2, sp, #104
    bl dw_rel_path

    ldr x0, [x25, #LP_PATH_P]
    add x1, sp, #120
    bl SYM(file_map)
    cbnz x0, 2f
    ldp x0, x1, [sp, #120]
    add x2, sp, #136
    bl dw_sha256_prefixed
    b 3f
2:  ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [sp, #136]

3:  add x0, sp, #80
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_ar_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_ar_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ADDR x1, dw_s_op_legacy
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #80
    ADDR x1, dw_s_ar_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x25, #LP_BHASH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_ar_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_ar_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_ar_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldr x1, [sp, #152]
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, dw_s_ar_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x19, #RS_RUNID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, dw_s_ar_8
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x19, #RS_FIXER_P]
    bl SYM(doc_sb_jstr)
    ldr x9, [x25, #LP_BAK_REL_P]
    cbz x9, 4f
    add x0, sp, #80
    ADDR x1, dw_s_ar_bpath
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x25, #LP_BAK_REL_P]
    bl SYM(doc_sb_jstr)
4:  cbnz x23, 5f
    add x0, sp, #80
    ADDR x1, dw_s_ar_ok_true
    bl SYM(doc_sb_put_c)
    b 6f
5:  add x0, sp, #80
    ADDR x1, dw_s_ar_ok_false
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x23]
    bl SYM(doc_sb_jstr)
6:  ldr x9, [x25, #LP_EXISTED]
    cbnz x9, 7f
    add x0, sp, #80
    ADDR x1, dw_s_ar_existed_f
    bl SYM(doc_sb_put_c)
7:  add x0, sp, #80
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)

    mov x0, x19
    ldp x1, x2, [sp, #(80 + WV_PTR)]
    bl dw_append_action_line
    tbnz x0, #63, 99f
    add x24, x24, #1
    b 1b

80: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// ============================================================================
// SECTION 12: Live `doctor --repair` / `--fix` / `--dry-run`
// ============================================================================

// dw_fill_now(x0=DATE* out)
dw_fill_now:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 1f
    add x0, sp, #32
    bl SYM(sys_clock)
    ldp x10, x11, [sp, #32]
1:  str x10, [x19, #0]
    str w11, [x19, #8]
    str wzr, [x19, #12]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_rich_look(x0=is_json, x1=is_quiet) -> 0, or NOT_MINE: keeps in dw_g_rich whether a terminal reads the answer
.p2align 2
dw_rich_look:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x19, SYM(dw_g_rich)
    str xzr, [x19]
    orr x9, x0, x1
    cbnz x9, 8f
    bl SYM(doc_env_is_toon)
    cbz x0, 1f
    mov x9, #2                      // the report stays text then, but br's notes between its lines are left out
    str x9, [x19]
    b 8f
1:
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbz x0, 8f
    bl SYM(rich_width)
    tbnz x0, #63, 9f
    mov x9, #1
    str x9, [x19]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_styled(x0=CTX_OUT_LEN before the line, x1=kind as for said_rich) -> 1 if a terminal reads the answer and has the line now, else 0
.p2align 2
dw_styled:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(dw_g_rich)
    ldr x9, [x9]
    cbz x9, 8f
    cmp x9, #2
    b.eq 7f
    bl SYM(said_rich)
    mov x0, #1
    b 9f
7:  ADDR x9, SYM(g_ctx)
    str x0, [x9, #CTX_OUT_LEN]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// dw_info_str(x0=p, x1=n, x2=is_json, x3=is_quiet): stdout line unless json/quiet
dw_info_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    orr x9, x2, x3
    cbnz x9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    bl SYM(out_bytes)
    ADDR x0, dw_s_nl_one
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, #0
    bl dw_styled
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_info_c(x0=cstr, x1=is_json, x2=is_quiet)
dw_info_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    orr x9, x1, x2
    cbnz x9, 9f
    mov x19, x0
    bl dw_c_len
    mov x1, x0
    mov x0, x19
    mov x2, #0
    mov x3, #0
    bl dw_info_str
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_warn_str(x0=p, x1=n, x2=is_json, x3=is_quiet): stderr "Warning: <msg>\n" unless json/quiet
dw_warn_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    orr x9, x2, x3
    cbnz x9, 9f
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dw_s_warn_pfx
    mov x1, #dw_s_warn_pfx_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ADDR x0, dw_s_nl_one
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, #2
    bl dw_styled
    cbnz x0, 9f
    mov x0, x21
    bl SYM(note_here)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_sb_i64(x0=SBUF*, x1=int64_t val)
dw_sb_i64:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    tbz x20, #63, 1f
    mov w1, #'-'
    bl SYM(doc_sb_byte)
    neg x20, x20
1:  mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_u64)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_find_check(x0=REPAIR_RPT* rpt, x1=cstr name) -> CHECK_ITEM* or 0
dw_find_check:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0, #RR_CHECKS_PTR]
    mov x21, x1
1:  cbz x20, 9f
    ldp x0, x1, [x19, #CHK_NAME_P]
    mov x2, x21
    bl dw_str_eq_c
    cbnz x0, 8f
    add x19, x19, #CHK_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, x19
    b 99f
9:  mov x0, #0
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_check_is_status(x0=REPAIR_RPT* rpt, x1=cstr name, x2=want_status) -> 1 or 0
dw_check_is_status:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl dw_find_check
    cbz x0, 9f
    ldr x9, [x0, #CHK_STATUS]
    cmp x9, x19
    cset x0, eq
    b 99f
9:  mov x0, #0
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_filter_allows(x0=LINE* line, x1=cstr fm_id) -> 1 or 0
// Honors --only and --skip (multiple values; trims whitespace, ignores empty).
dw_filter_allows:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] arr ptr
    // [sp, #56..71] trimmed STR
    mov x19, x0                     // line
    mov x20, x1                     // fm_id cstr

    // 1. Check --only
    mov x0, x19
    mov w1, #OPT_ONLY
    add x2, sp, #48
    bl SYM(line_values)
    cbz x0, 20f
    mov x21, x0                     // count
    ldr x22, [sp, #48]              // const char **
    mov x12, #0                     // has_nonempty_only = 0 (kept in sp+72)
    str xzr, [sp, #72]
1:  cbz x21, 9f
    ldr x0, [x22]
    str x0, [sp, #56]
    bl dw_c_len
    str x0, [sp, #64]
    add x0, sp, #56
    bl SYM(text_trim)
    ldr x9, [sp, #64]
    cbz x9, 2f
    mov x9, #1
    str x9, [sp, #72]
    ldp x0, x1, [sp, #56]
    mov x2, x20
    bl dw_str_eq_c
    cbnz x0, 20f                    // matched --only!
2:  add x22, x22, #8
    sub x21, x21, #1
    b 1b
9:  ldr x9, [sp, #72]
    cbnz x9, 90f                    // non-empty --only and not matched -> 0

20: // 2. Check --skip
    mov x0, x19
    mov w1, #OPT_SKIP
    add x2, sp, #48
    bl SYM(line_values)
    cbz x0, 80f
    mov x21, x0
    ldr x22, [sp, #48]
21: cbz x21, 80f
    ldr x0, [x22]
    str x0, [sp, #56]
    bl dw_c_len
    str x0, [sp, #64]
    add x0, sp, #56
    bl SYM(text_trim)
    ldr x9, [sp, #64]
    cbz x9, 22f
    ldp x0, x1, [sp, #56]
    mov x2, x20
    bl dw_str_eq_c
    cbnz x0, 90f                    // matched --skip -> 0
22: add x22, x22, #8
    sub x21, x21, #1
    b 21b

80: mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// dw_filter_allows_rebuild(x0=LINE* line) -> 1 or 0
dw_filter_allows_rebuild:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, dw_rebuild_fms
1:  ldr x1, [x20]
    cbz x1, 9f
    mov x0, x19
    bl dw_filter_allows
    cbnz x0, 8f
    add x20, x20, #8
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_str_contains_c(x0=p, x1=n, x2=needle_cstr) -> 1 or 0
dw_str_contains_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // needle
    mov x0, x21
    bl dw_c_len
    mov x22, x0                     // m
    cbz x22, 8f
    cmp x20, x22
    b.lo 9f
    sub x9, x20, x22
    mov x10, #0
1:  cmp x10, x9
    b.hi 9f
    mov x11, #0
2:  cmp x11, x22
    b.hs 8f
    add x12, x10, x11
    ldrb w13, [x19, x12]
    ldrb w14, [x21, x11]
    cmp w13, w14
    b.ne 3f
    add x11, x11, #1
    b 2b
3:  add x10, x10, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_str_contains_ci_c(x0=p, x1=n, x2=needle_lower_cstr) -> 1 or 0
dw_str_contains_ci_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // needle
    mov x0, x21
    bl dw_c_len
    mov x22, x0                     // m
    cbz x22, 8f
    cmp x20, x22
    b.lo 9f
    sub x9, x20, x22                // max start
    mov x10, #0
1:  cmp x10, x9
    b.hi 9f
    mov x11, #0
2:  cmp x11, x22
    b.hs 8f
    add x12, x10, x11
    ldrb w13, [x19, x12]
    sub w14, w13, #'A'
    cmp w14, #25
    b.hi 3f
    add w13, w13, #32
3:  ldrb w14, [x21, x11]
    cmp w13, w14
    b.ne 4f
    add x11, x11, #1
    b 2b
4:  add x10, x10, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_report_has_blocked_cache_rebuild(x0=REPAIR_RPT* rpt) -> 1 or 0
dw_report_has_blocked_cache_rebuild:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x1, dw_chk_rec_anom
    bl dw_find_check
    cbz x0, 9f
    mov x19, x0
    ldr x9, [x19, #CHK_STATUS]
    cbz x9, 9f
    ldp x0, x1, [x19, #CHK_MSG_P]
    cbz x0, 1f
    ADDR x2, dw_s_blk_f1
    bl dw_str_contains_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_MSG_P]
    ADDR x2, dw_s_blk_f2
    bl dw_str_contains_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_MSG_P]
    ADDR x2, dw_s_blk_f3
    bl dw_str_contains_c
    cbnz x0, 8f
1:  ldp x0, x1, [x19, #CHK_DET_P]
    cbz x0, 9f
    ADDR x2, dw_s_blk_f1
    bl dw_str_contains_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_DET_P]
    ADDR x2, dw_s_blk_f2
    bl dw_str_contains_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_DET_P]
    ADDR x2, dw_s_blk_f3
    bl dw_str_contains_c
    cbnz x0, 8f
    b 9f
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_report_has_partial_index_warn(x0=REPAIR_RPT* rpt) -> 1 or 0
dw_report_has_partial_index_warn:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #RR_CHECKS_PTR]
1:  cbz x20, 9f
    ldr x9, [x19, #CHK_STATUS]
    cmp x9, #1
    b.ne 2f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq_int
    bl dw_str_eq_c
    cbnz x0, 15f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq3_int
    bl dw_str_eq_c
    cbz x0, 2f
15: ldp x0, x1, [x19, #CHK_MSG_P]
    cbz x0, 2f
    ADDR x2, dw_s_miss_idx_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
2:  add x19, x19, #CHK_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_report_has_structural_integrity_err(x0=REPAIR_RPT* rpt) -> 1 or 0
dw_report_has_structural_integrity_err:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #RR_CHECKS_PTR]
1:  cbz x20, 9f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq_int
    bl dw_str_eq_c
    cbnz x0, 15f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq3_int
    bl dw_str_eq_c
    cbz x0, 2f
15: ldr x9, [x19, #CHK_STATUS]
    cmp x9, #2
    b.eq 8f
    ldp x0, x1, [x19, #CHK_MSG_P]
    cbz x0, 16f
    ADDR x2, dw_s_miss_idx_lc
    bl dw_str_contains_ci_c
    cbz x0, 16f
    ldp x0, x1, [x19, #CHK_MSG_P]
    ADDR x2, dw_s_auto_iss_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
16: ldp x0, x1, [x19, #CHK_DET_P]
    cbz x0, 2f
    ADDR x2, dw_s_miss_idx_lc
    bl dw_str_contains_ci_c
    cbz x0, 2f
    ldp x0, x1, [x19, #CHK_DET_P]
    ADDR x2, dw_s_auto_iss_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
2:  add x19, x19, #CHK_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

BSS_SYM(g_repair_loose, 8, 3)           // 1: doctor --repair --dry-run. Its report may find that the engine refuses one of its two files
BSS_SYM(g_repair_hurt, 8, 3)            // 1: doctor --repair. Its report may see the damaged root page of one tree
BSS_SYM(g_repair_ddb, 8, 3)             // DDB *: the database that the last report has looked at, or 0

// dw_walk_old(x0 = the database's name, x1 = DDB **) -> ddb_open_walk's. For who takes the rows of the old database over: one damaged tree may be in it
.p2align 2
dw_walk_old:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_repair_hurt)
    ldr x10, [x9]
    ADDR x9, SYM(g_ddb_hurt_ok)
    str x10, [x9]
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_hurt_ok)
    str xzr, [x9]
    ldp x29, x30, [sp], #16
    ret

// dw_meta_row(x0 = const DDB *, x1 = a key) -> DDB_ROW *, the first row of `metadata` with it, or 0
.p2align 2
dw_meta_row:
    mov x2, #0
// dw_meta_row_past(x0, x1, x2 = a row of it): the next one behind that row
//   x19 the row  x20 how many are left  x21 the key  [sp, #40] the row that was given
.p2align 2
dw_meta_row_past:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x2, [sp, #32]
    mov x21, x1
    ADDR x1, dw_pk_metadata
    mov x2, #8
    bl dw_find_ddb_table
    cbz x0, 9f
    ldp x19, x20, [x0, #DTBL_ROWS]
1:  mov x0, #0
    cbz x20, 9f
    ldr x9, [x19, #DROW_NCOLS]
    cmp x9, #2
    b.lo 9f
    ldr x9, [x19, #DROW_VALS]
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 2f
    ldr x0, [x9, #DV_PTR]
    ldr x1, [x9, #DV_LEN]
    mov x2, x21
    bl dw_str_eq_c
    cbz x0, 2f
    ldr x9, [sp, #40]
    cmp x19, x9
    b.hi 8f
2:  add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, x19
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_meta_twice(x0 = const DDB *) -> 1 if one of the rows that `metadata` has to have stands there twice
//   x19 DDB *  x20 the next key
.p2align 2
dw_meta_twice:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, dw_meta_must
1:  ldr x1, [x20], #8
    mov x0, #0
    cbz x1, 9f
    mov x0, x19
    bl dw_meta_row
    cbz x0, 1b
    mov x2, x0
    mov x0, x19
    ldr x1, [x20, #-8]
    bl dw_meta_row_past
    cbz x0, 1b
    mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_witness_row(x0 = const DDB *, x1 = STR *out: its value without the number at the end) -> DDB_ROW *, the row of `metadata` with the schema's number. 0 if there is none, or its number
// isn't the file's
.p2align 2
dw_witness_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, dw_pk_witness
    bl dw_meta_row
    cbz x0, 9f
    ldr x9, [x0, #DROW_VALS]
    ldr x10, [x9, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldr x1, [x9, #(DV_SIZE + DV_PTR)]
    ldr x2, [x9, #(DV_SIZE + DV_LEN)]
    add x11, x1, x2
    mov x12, #0                     // the number that it has
    mov x13, #1
3:  cbz x2, 8f
    ldrb w9, [x11, #-1]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 4f
    madd x12, x9, x13, x12
    mov x10, #10
    mul x13, x13, x10
    sub x11, x11, #1
    sub x2, x2, #1
    b 3b
4:  ldr w9, [x19, #DB_SCHEMA_COOKIE]
    cmp x12, x9
    b.ne 8f
    stp x1, x2, [x20]
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_meta_mends(x0 = const DDB *) -> 1 if br puts a row of `metadata` right as it opens this database to write (mend.S)
//   x19 DDB *  x20 the next key  [sp, #32] STR
.p2align 2
dw_meta_mends:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x1, sp, #32
    bl dw_witness_row
    cbz x0, 8f
    ADDR x20, dw_meta_must
1:  ldr x1, [x20], #8
    cbz x1, 9f
    mov x0, x19
    bl dw_meta_row
    cbnz x0, 1b
8:  mov x1, #1
9:  mov x0, x1
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_packed(x0 = DDB *) -> PAGER *: the same rows in a new file, in memory, and each index made of them. The schema's number is one higher, here and in `metadata`. 0 if that can't be done
//   x19 DDB *  x20 PAGER *  x21 DDB_ROW *, the one with the schema's number  x22 its values as they were  [sp, #48] SBUF  [sp, #72] STR
.p2align 2
dw_packed:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x1, sp, #72
    bl dw_witness_row
    cbz x0, 8f
    mov x21, x0
    add x0, sp, #48                 // its value, with the next number at its end
    mov x1, #160
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ldr w1, [x19, #DB_SCHEMA_COOKIE]
    add x1, x1, #1
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    add x1, sp, #72
    bl dw_sb_to_str
    ldr x22, [x21, #DROW_VALS]
    ldr x0, [x21, #DROW_NCOLS]
    mov x9, #DV_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x22
    ldr x2, [x21, #DROW_NCOLS]
    mov x9, #DV_SIZE
    mul x2, x2, x9
    bl dw_memcpy
    ldp x9, x10, [sp, #72]
    str x9, [x20, #(DV_SIZE + DV_PTR)]
    str x10, [x20, #(DV_SIZE + DV_LEN)]
    str x20, [x21, #DROW_VALS]
    mov x0, #384                    // PAGER and DB
    bl SYM(arena_alloc)
    mov x20, x0
    mov x0, x19
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 5f
    ldr w3, [x0, #24]
    rev w3, w3
    mov x0, x19
    mov x1, x20
    add x2, x20, #128
    mov x4, #0
    bl dw_reindex_build_db
    cmp x0, #0
    csel x0, xzr, x0, ne
    b.ne 5f
    mov x0, x20
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 5f
    ldr w9, [x19, #DB_SCHEMA_COOKIE]
    add w9, w9, #1
    str w9, [x20, #(128 + DB_SCHEMA_COOKIE)]
    rev w9, w9
    str w9, [x0, #40]
    ldr w10, [x20, #PG_FLAGS]
    bic w10, w10, #(PGF_NO_COUNTER | PGF_MODIFIED)
    str w10, [x20, #PG_FLAGS]
    mov x0, x20
5:  str x22, [x21, #DROW_VALS]
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_hurt_shut(x0 = const DDB *) -> 1 if br can't open the database at all for its damaged tree: `metadata` or its index
.p2align 2
dw_hurt_shut:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    ADDR x2, dw_hr_meta_key
    bl dw_str_eq_c
    cbnz x0, 9f
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    ADDR x2, dw_pk_metadata
    bl dw_str_eq_c
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_lost_ids(x0 = const DDB_ROW *, x1 = how many, x2 = the column to sort by, x3 = 1: only deleted issues) -> x0 = {key STR, id STR} *, in order; g_lost_n: how many. Column 0 has the id
//   x19 row  x20 how many are left  x21 column  x22 deleted only  x23 the list  x24 how many are in it
.p2align 2
dw_lost_ids:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x0, x20, #1
    lsl x0, x0, #5
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
1:  cbz x20, 9f
    ldr x10, [x19, #DROW_NCOLS]
    cmp x10, x21
    b.ls 8f
    cbz x22, 2f
    cmp x10, #7
    b.ls 8f
    ldr x9, [x19, #DROW_VALS]
    ldr x10, [x9, #(7 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [x9, #(7 * DV_SIZE + DV_PTR)]
    ADDR x2, dw_s_tombstone_w
    bl dw_str_eq_c
    cbz x0, 8f
2:  ldr x9, [x19, #DROW_VALS]
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    mov x10, #DV_SIZE
    madd x10, x21, x10, x9
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 8f
    ldp x12, x13, [x10, #DV_PTR]    // the key
    add x11, x23, x24, lsl #5       // where it goes
3:  cmp x11, x23
    b.ls 6f
    ldp x14, x15, [x11, #-32]       // is the one in front larger?
    mov x1, #0
4:  cmp x1, x13
    b.hs 45f
    cmp x1, x15
    b.hs 6f
    ldrb w2, [x12, x1]
    ldrb w3, [x14, x1]
    add x1, x1, #1
    cmp w2, w3
    b.eq 4b
    b.hi 6f
    b 5f
45: cmp x13, x15
    b.hs 6f
5:  ldp x14, x15, [x11, #-32]
    stp x14, x15, [x11]
    ldp x14, x15, [x11, #-16]
    stp x14, x15, [x11, #16]
    sub x11, x11, #32
    b 3b
6:  stp x12, x13, [x11]
    ldp x12, x13, [x9, #DV_PTR]
    stp x12, x13, [x11, #16]
    add x24, x24, #1
8:  add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 1b
9:  ADDR x9, SYM(g_lost_n)
    str x24, [x9]
    mov x0, x23
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_lost_has(x0 = const DDB_ROW *, x1 = how many, x2 = const STR *id) -> 1 if a row begins with this id
.p2align 2
dw_lost_has:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x20, 8f
    ldr x9, [x19, #DROW_VALS]
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 2f
    ldr x10, [x9, #DV_LEN]
    ldp x1, x2, [x21]
    cmp x10, x2
    b.ne 2f
    ldr x0, [x9, #DV_PTR]
    bl SYM(k_equal)
    cbnz x0, 9f
2:  add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_lost_say(x0 = VEC of STR, x1 = a text, x2 = const STR * or 0, x3 = a text or 0, x4 = const STR * or 0, x5 = a text or 0): these, one behind the other, are one more warning
//   x19..x24 the six
.p2align 2
dw_lost_say:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x24, x5
    add x0, sp, #64
    mov x1, #640
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov x1, x20
    bl SYM(doc_sb_put_c)
    cbz x21, 1f
    add x0, sp, #64
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
1:  cbz x22, 2f
    add x0, sp, #64
    mov x1, x22
    bl SYM(doc_sb_put_c)
2:  cbz x23, 3f
    add x0, sp, #64
    ldp x1, x2, [x23]
    bl SYM(doc_sb_put)
3:  cbz x24, 4f
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_put_c)
4:  mov x0, x19
    mov x1, #16
    bl dw_vec_push
    mov x1, x0
    add x0, sp, #64
    bl dw_sb_to_str
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_lost_words(x0 = REB_RES *, x1 = const STR *, the database's path): what didn't come along of the old database, because its table can't be read, in br's words (snapshot_unflushed_state in
// its syncmod.rs, snapshot_auxiliary_history_tables in sqlite.rs). The check of the next report has them, too: g_repair_unkept
//   x19 REB_RES *  x20 DDB *  x21 the list  x22 how many are left  x23 issues' rows  x24 how many  x25 the sentence's first part  x26 the deleted ones  x27 how many
.p2align 2
dw_lost_words:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    // [sp, #88] the path, [sp, #96..111] the engine's words, [sp, #112..127] to a look for one row, [sp, #128..151] SBUF, [sp, #152..167] STR
    mov x19, x0
    str x1, [sp, #88]
    ADDR x9, SYM(g_lost_ddb)
    ldr x20, [x9]
    cbz x20, 99f
    ldr x9, [x20, #DDB_HURT]
    cbz x9, 99f
    mov x21, #0
1:  add x0, sp, #128
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, dw_s_dbe
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    mov x1, x20
    mov x2, x21
    bl SYM(ddb_hurt_words)
    add x0, sp, #128
    add x1, sp, #96
    add x1, x1, x21, lsl #4
    bl dw_sb_to_str
    add x21, x21, #1
    cmp x21, #2
    b.lo 1b

    mov x0, x20
    bl dw_hurt_shut
    cbz x0, 2f
    add x0, x19, #RBR_HIST_W_PTR
    ADDR x1, dw_lw_shut_h
    add x2, sp, #96
    mov x3, #0
    mov x4, #0
    mov x5, #0
    bl dw_lost_say
    add x0, x19, #RBR_DIRTY_W_PTR
    ADDR x1, dw_lw_shut_1
    ldr x2, [sp, #88]
    ADDR x3, dw_lw_shut_2
    add x4, sp, #96
    ADDR x5, dw_lw_shut_3
    bl dw_lost_say
    b 90f

2:  ldp x0, x1, [x20, #DDB_HURT_NAME]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbnz x0, 40f
    ldp x0, x1, [x20, #DDB_HURT_NAME]
    ADDR x2, dw_s_dirty_issues
    bl dw_str_eq_c
    cbnz x0, 50f
    ADDR x21, dw_only_tables
3:  ldr x2, [x21], #8
    cbz x2, 4f
    ldp x0, x1, [x20, #DDB_HURT_NAME]
    bl dw_str_eq_c
    cbz x0, 3b
    add x0, x19, #RBR_HIST_W_PTR
    ADDR x1, dw_s_empty
    add x2, x20, #DDB_HURT_NAME
    ADDR x3, dw_lw_hist
    add x4, sp, #96
    ADDR x5, dw_lw_close
    bl dw_lost_say
    b 90f
4:  ADDR x21, dw_lw_relations
5:  ldr x2, [x21], #8
    cbz x2, 99f                     // nobody asks for the others
    ldp x0, x1, [x20, #DDB_HURT_NAME]
    bl dw_str_eq_c
    cbz x0, 5b

    // labels, dependencies, comments: for each deleted issue, then for each unsaved one
    mov x0, x20
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 99f
    ldp x23, x24, [x0, #DTBL_ROWS]
    mov x0, x23
    mov x1, x24
    mov x2, #0
    mov x3, #1
    bl dw_lost_ids
    mov x21, x0
    mov x26, x0
    ADDR x9, SYM(g_lost_n)
    ldr x22, [x9]
    mov x27, x22
    ADDR x25, dw_lw_tomb
6:  cbz x22, 7f
    mov x0, x20
    add x1, x21, #16
    bl SYM(ddb_unread)
    cbz x0, 61f
    add x0, sp, #128                // "labels (..."
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, dw_lw_part_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x20, #DDB_HURT_NAME]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, dw_lw_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #152
    bl dw_sb_to_str
    add x0, x19, #RBR_DIRTY_W_PTR
    mov x1, x25
    add x2, x21, #16
    mov x3, #0
    add x4, sp, #152
    ADDR x5, dw_lw_part_2
    bl dw_lost_say
61: add x21, x21, #32
    sub x22, x22, #1
    b 6b
7:  ADDR x9, dw_lw_dirty
    cmp x25, x9
    b.eq 90f
    mov x25, x9
    mov x0, x20
    ADDR x1, dw_s_dirty_issues
    mov x2, #12
    bl dw_find_ddb_table
    cbz x0, 90f
    ldp x0, x1, [x0, #DTBL_ROWS]
    mov x2, #1
    mov x3, #0
    bl dw_lost_ids
    mov x21, x0
    ADDR x9, SYM(g_lost_n)
    ldr x10, [x9]
    mov x22, #0                     // without those that were named above, and those that have no row
    mov x11, #0
8:  cmp x11, x10
    b.hs 6b
    stp x10, x11, [sp, #168]
    lsl x9, x11, #5
    add x2, x21, x9
    add x2, x2, #16
    str x2, [sp, #184]
    mov x0, x23
    mov x1, x24
    bl dw_lost_has
    cbz x0, 82f
    mov x12, #0
81: cmp x12, x27
    b.hs 83f
    add x9, x26, x12, lsl #5
    add x12, x12, #1
    str x12, [sp, #192]
    ldp x0, x2, [x9, #16]
    ldr x10, [sp, #184]
    ldp x1, x3, [x10]
    cmp x2, x3
    b.ne 81b
    bl SYM(k_equal)
    ldr x12, [sp, #192]
    cbz x0, 81b
    b 82f
83: ldr x9, [sp, #184]
    ldp x9, x10, [x9]
    add x11, x21, x22, lsl #5
    stp x9, x10, [x11, #16]
    add x22, x22, #1
82: ldp x10, x11, [sp, #168]
    add x11, x11, #1
    b 8b

40: add x0, x19, #RBR_DIRTY_W_PTR   // the table of the issues
    ADDR x1, dw_lw_ids_1
    add x2, sp, #96
    ADDR x3, dw_lw_ids_2
    mov x4, #0
    mov x5, #0
    bl dw_lost_say
    mov x0, x20
    ADDR x1, dw_s_dirty_issues
    mov x2, #12
    bl dw_find_ddb_table
    cbz x0, 90f
    ldp x0, x1, [x0, #DTBL_ROWS]
    mov x2, #1
    mov x3, #0
    bl dw_lost_ids
    mov x21, x0
    ADDR x9, SYM(g_lost_n)
    ldr x22, [x9]
    mov x0, x20
    ADDR x1, dw_lw_by_id
    bl SYM(ddb_index_of)
    cbz x0, 90f
    ldp x23, x24, [x0, #DIDX_ROWS]
41: cbz x22, 90f
    mov x0, x23
    mov x1, x24
    add x2, x21, #16
    bl dw_lost_has
    cbz x0, 42f
    add x0, x19, #RBR_DIRTY_W_PTR
    ADDR x1, dw_lw_dirty
    add x2, x21, #16
    ADDR x3, dw_lw_one_1
    add x4, sp, #112
    ADDR x5, dw_lw_one_2
    bl dw_lost_say
42: add x21, x21, #32
    sub x22, x22, #1
    b 41b

50: ldr x9, [x20, #DDB_HURT]        // the list of the unsaved ones: an index that has nothing leads to no page of it
    cmp x9, #2
    b.eq 51f
    mov x0, x20
    ADDR x1, dw_lw_by_date
    bl SYM(ddb_index_of)
    cbz x0, 51f
    ldr x9, [x0, #(DIDX_ROWS + 8)]
    cbz x9, 99f
51: add x0, x19, #RBR_DIRTY_W_PTR
    ADDR x1, dw_lw_marks
    add x2, sp, #96
    ADDR x3, dw_lw_ids_2
    mov x4, #0
    mov x5, #0
    bl dw_lost_say

90: ldr x9, [x19, #RBR_DIRTY_W_LEN]
    ldr x10, [x19, #RBR_HIST_W_LEN]
    orr x9, x9, x10
    cbz x9, 99f
    add x0, sp, #128
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, dw_lw_det_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x19, #RBR_DIRTY_W_PTR]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #128
    ADDR x1, dw_lw_det_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x19, #RBR_HIST_W_PTR]
    bl SYM(doc_sb_jstr_arr)
    ADDR x9, SYM(g_repair_unkept)
    ADDR x10, dw_lw_check
    mov x11, #dw_lw_check_len
    stp x10, x11, [x9]
    add x0, sp, #128
    add x1, x9, #16
    bl dw_sb_to_str
99: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// What a repair couldn't take along: STR, the check's words, STR, its details. The old database as it was taken along. What dw_lost_ids counted
BSS_SYM(g_repair_unkept, 32, 3)
BSS_SYM(g_lost_ddb, 8, 3)
BSS_SYM(g_lost_n, 8, 3)

// dw_lost_text(x0 = const REB_RES *, x1 = 1 if br is quiet): these warnings on standard error
//   x19 STR *  x20 how many are left  x21 quiet  x22 REB_RES *  x23 the words in front
.p2align 2
dw_lost_text:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56..79] SBUF
    mov x21, x1
    mov x22, x0
    ldp x19, x20, [x22, #RBR_HIST_W_PTR]
    ADDR x23, dw_lw_say_h
1:  cbz x20, 2f
    add x0, sp, #56
    mov x1, #640
    bl SYM(doc_sb_init)
    add x0, sp, #56
    mov x1, x23
    bl SYM(doc_sb_put_c)
    add x0, sp, #56
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(56 + WV_PTR)]
    mov x2, #0
    mov x3, x21
    bl dw_warn_str
    add x19, x19, #16
    sub x20, x20, #1
    b 1b
2:  ADDR x9, dw_lw_say_d
    cmp x23, x9
    b.eq 9f
    mov x23, x9
    ldp x19, x20, [x22, #RBR_DIRTY_W_PTR]
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_vacuum_live(x0 = REPAIR_SESS *, x1 = DW_PREP *, x2 = EARLY_ST *): br's VACUUM for a damaged page. If the tree is an index, the file is made anew of its own rows, and the old one goes to
// .br_recovery with its side files. A table that can't be read stops br's, and nothing changes. What is done, and that it was tried, stands in the run's actions
//   x19 sess  x20 prep  x21 es  x22 PAGER *  [sp, #48] DVEC, the files  [sp, #72] when it began  [sp, #80] what was there  [sp, #88] DDB *
.p2align 2
dw_vacuum_live:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    str xzr, [sp, #88]
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #88
    bl dw_walk_old
    cbnz x0, 9f
    ldr x0, [sp, #88]
    cbz x0, 9f
    ldr x9, [x0, #DDB_HURT]
    cbz x9, 9f
    ldr x9, [x0, #DDB_HURT_INDEX]
    cbz x9, 1f
    bl dw_hurt_shut
    cbnz x0, 1f
    ldr x0, [sp, #88]
    bl dw_packed
    cbz x0, 9f
    mov x22, x0
1:  add x0, x20, #(DWP_SU + SU_DB)
    add x1, sp, #48
    bl dw_collect_family_paths
    mov x0, x19
    ADDR x1, dw_fx_vacuum
    bl dw_session_set_fixer
    ldr x0, [sp, #(48 + WV_LEN)]
    mov x9, #LP_SIZE
    mul x0, x0, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #80]
    mov x3, x0
    mov x0, x19
    ldp x1, x2, [sp, #(48 + WV_PTR)]
    add x4, sp, #72
    bl dw_record_legacy_begin
    cbnz x0, 9f                     // nothing is done that can't be undone
    cbz x22, 2f
    ADDR x9, SYM(g_keep)
    mov x10, #KEEP_VACUUM
    stp x10, xzr, [x9]
    mov x0, x22
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 2f
    mov x9, #1
    str x9, [x21, #ES_LOC_VAC]
2:  mov x0, x19
    ldr x1, [sp, #80]
    ldr x2, [sp, #(48 + WV_LEN)]
    ldr x3, [sp, #72]
    mov x4, #0
    bl dw_record_legacy_finish
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_hurt_rebuilds(x0 = REPAIR_RPT *) -> 1: the database has one damaged tree, and a repair makes it anew. 0: no tree is damaged. NOT_MINE: what br does then isn't here.
//   x19 the report  x20 DDB *
.p2align 2
dw_hurt_rebuilds:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_repair_ddb)
    ldr x20, [x9]
    mov x0, #0
    cbz x20, 9f
    ldr x9, [x20, #DDB_HURT]
    cbz x9, 9f
    mov x0, x20
    bl dw_meta_twice
    cbnz x0, 8f
    ldr x9, [x20, #DDB_HURT_UNSURE]
    cbnz x9, 8f
    ldr x9, [x20, #DDB_SAYS]        // sqlite_sequence
    cbnz x9, 8f
    mov x0, x19                     // what would be mended in the damaged file first
    bl dw_report_has_blocked_cache_rebuild
    cbnz x0, 8f
    mov x0, x19
    bl dw_report_has_partial_index_warn
    cbnz x0, 8f
    mov x0, x20
    bl dw_hurt_shut
    cbnz x0, 3f
    mov x0, x20                     // br opens it, and the copy that it keeps has what it mends then
    bl dw_meta_mends
    cbnz x0, 8f
    ldr x9, [x20, #DDB_HURT_INDEX]
    cbz x9, 3f
    mov x0, x20                     // whether it can be done is known before anything begins
    bl dw_packed
    cbz x0, 8f
3:  mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_report_page_corrupt(x0=REPAIR_RPT* rpt) -> 1 if an integrity check ends with an error that br makes the file anew for, by VACUUM, before anything else. Else 0
//   x19, x20 the checks that are left  x21, x22 the words
.p2align 2
dw_report_page_corrupt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #RR_CHECKS_PTR]
1:  cbz x20, 9f
    ldr x9, [x19, #CHK_STATUS]
    cmp x9, #2
    b.ne 3f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq_int
    bl dw_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sq3_int
    bl dw_str_eq_c
    cbz x0, 3f
2:  ldp x21, x22, [x19, #CHK_MSG_P]
    cbz x21, 3f
    mov x0, x21
    mov x1, x22
    ADDR x2, dw_s_free_space_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
    mov x0, x21
    mov x1, x22
    ADDR x2, dw_s_malformed_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
    mov x0, x21
    mov x1, x22
    ADDR x2, dw_s_disk_img_lc
    bl dw_str_contains_ci_c
    cbnz x0, 8f
3:  add x19, x19, #CHK_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_vacuum_dry(x0=REPAIR_SESS* sess, x1=DW_PREP* prep): what br says of its VACUUM with --dry-run: the files that it would change. Nothing else happens
//   x19 sess  [sp, #32] DVEC, the files  [sp, #56] when it began
.p2align 2
dw_vacuum_dry:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x1, #(DWP_SU + SU_DB)
    add x1, sp, #32
    bl dw_collect_family_paths
    mov x0, x19
    ADDR x1, dw_fx_vacuum
    bl dw_session_set_fixer
    ldr x0, [sp, #(32 + WV_LEN)]
    mov x9, #LP_SIZE
    mul x0, x0, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x3, x0
    mov x0, x19
    ldp x1, x2, [sp, #(32 + WV_PTR)]
    add x4, sp, #56
    bl dw_record_legacy_begin
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_report_has_unported_fixer_warn(x0=REPAIR_RPT* rpt, x1=LINE* line, x2=unsafe_auto_fix, x3=dry_run) -> 1 or 0
// Guards before any lock/session creation: returns 1 if an exotic unported fixer would fire.
.p2align 2
dw_report_has_unported_fixer_warn:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x3
    mov x19, x0                     // rpt
    mov x20, x1                     // line
    mov x21, x2                     // unsafe_auto_fix

    // 1. db.recovery_artifacts.aged Warn
    mov x0, x19
    ADDR x1, dw_chk_rec_aged
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 1f
    mov x0, x20
    ADDR x1, dw_fm_rec_aged
    bl dw_filter_allows
    cbnz x0, 8f
1:  // 2. wal_size Warn
    mov x0, x19
    ADDR x1, dw_chk_wal_size
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 2f
    mov x0, x20
    ADDR x1, dw_fm_wal_over
    bl dw_filter_allows
    cbnz x0, 8f
2:  // 3. db.null_defaults Warn
    mov x0, x19
    ADDR x1, dw_chk_null_def
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 3f
    mov x0, x20
    ADDR x1, dw_fm_miss_col
    bl dw_filter_allows
    cbnz x0, 8f
3:  // 4. db_bloat Warn && unsafe_auto_fix
    cbz x21, 4f
    mov x0, x19
    ADDR x1, dw_chk_db_bloat
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 4f
    mov x0, x20
    ADDR x1, dw_fm_db_bloat
    bl dw_filter_allows
    cbnz x0, 8f
4:  // 5. db.sidecars Error
    mov x0, x19
    ADDR x1, dw_chk_sidecars
    mov x2, #2
    bl dw_check_is_status
    cbz x0, 5f
    mov x0, x20
    ADDR x1, dw_fm_sidecar
    bl dw_filter_allows
    cbnz x0, 8f
5:  // 6. sqlite*.integrity_check page anomaly (free space corruption / malformed / disk image / never used)
    mov x0, x19
    ADDR x1, dw_chk_sq_int
    bl dw_find_check
    cbz x0, 9f
    ldr x9, [x0, #CHK_STATUS]
    cbz x9, 9f
    cmp x9, #2
    b.ne 6f
    mov x0, x19
    bl dw_report_page_corrupt
    cbz x0, 9f
    cbnz x22, 9f                    // dw_vacuum_dry says it
    b 7f
6:  ldp x0, x1, [x0, #CHK_MSG_P]
    cbz x0, 9f
    mov x21, x0
    mov x19, x1
    ADDR x2, dw_s_never_used_lc
    bl dw_str_contains_ci_c
    cbnz x0, 7f
    mov x0, x21
    mov x1, x19
    ADDR x2, dw_s_free_space_lc
    bl dw_str_contains_ci_c
    cbnz x0, 7f
    mov x0, x21
    mov x1, x19
    ADDR x2, dw_s_malformed_lc
    bl dw_str_contains_ci_c
    cbnz x0, 7f
    mov x0, x21
    mov x1, x19
    ADDR x2, dw_s_disk_img_lc
    bl dw_str_contains_ci_c
    cbz x0, 9f
7:  mov x0, x20
    ADDR x1, dw_fm_page_mal
    bl dw_filter_allows
    cbnz x0, 8f
9:  mov x0, #0
    b 99f
8:  mov x0, #1
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_collect_family_paths(x0=STR* db_path, x1=DVEC* out_strs)
// Matches br existing_sqlite_family_paths_for_legacy_op: db_path + existing regular non-symlink sidecars.
dw_collect_family_paths:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] cand STR
    // [sp, #80..]   stat buf
    mov x19, x0                     // db_path STR*
    mov x20, x1                     // out DVEC*
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]

    // Always push db_path first
    mov x0, x20
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [x19]
    stp x9, x10, [x0]

    ADDR x21, dw_fam_sidecars
1:  ldr x22, [x21]
    cbz x22, 9f
    mov x0, x19
    mov x1, x22
    add x2, sp, #48
    bl dw_join_cat_c
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl dw_lstat
    tbnz x0, #63, 2f
    add x9, sp, #80
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 2f
    mov x0, x20
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x0]
2:  add x21, x21, #8
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// dw_sb_put_dbval_json(x0=SBUF* sb, x1=const DB_VAL* val, x2=int64_t rowid_or_neg1)
dw_sb_put_dbval_json:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] f64 ASCII buf (32B)
    mov x19, x0                     // sb
    mov x20, x1                     // val
    mov x21, x2                     // rowid_or_neg1

    ldr x9, [x20, #DV_TYPE]
    cmp x9, #DB_VAL_NULL
    b.ne 1f
    tbnz x21, #63, 0f               // rowid < 0 -> emit null
    mov x0, x19
    mov x1, x21
    bl dw_sb_i64
    b 9f
0:  mov x0, x19
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 9f

1:  cmp x9, #DB_VAL_INT
    b.ne 2f
    mov x0, x19
    ldr x1, [x20, #DV_INT]
    bl dw_sb_i64
    b 9f

2:  cmp x9, #DB_VAL_FLOAT
    b.ne 3f
    ldr x0, [x20, #DV_INT]
    add x1, sp, #48
    bl SYM(f64_format)
    cbz x0, 0b
    mov x2, x0
    mov x0, x19
    add x1, sp, #48
    bl SYM(doc_sb_put)
    b 9f

3:  cmp x9, #DB_VAL_TEXT
    b.ne 4f
    mov x0, x19
    ldp x1, x2, [x20, #DV_PTR]
    bl SYM(doc_sb_jstr)
    b 9f

4:  // DB_VAL_BLOB -> {"\n        \"$blob_hex\": \"...\"\n      }
    mov x0, x19
    ADDR x1, dw_s_blob_j1
    bl SYM(doc_sb_put_c)
    ldp x20, x21, [x20, #DV_PTR]
    mov x12, #0
5:  cmp x12, x21
    b.hs 6f
    ldrb w9, [x20, x12]
    lsr w10, w9, #4
    and w11, w9, #15
    ADDR x13, dw_hex_digits
    ldrb w1, [x13, x10]
    stp x12, x11, [sp, #48]
    mov x0, x19
    bl SYM(doc_sb_byte)
    ldp x12, x11, [sp, #48]
    ADDR x13, dw_hex_digits
    ldrb w1, [x13, x11]
    str x12, [sp, #48]
    mov x0, x19
    bl SYM(doc_sb_byte)
    ldr x12, [sp, #48]
    add x12, x12, #1
    b 5b
6:  mov x0, x19
    ADDR x1, dw_s_blob_j2
    bl SYM(doc_sb_put_c)

9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// dw_write_db_snapshot(x0=REPAIR_SESS* sess, x1=SNAP_REQ* req, x2=STR out3[3]) -> 0 or -errno
// Formats exact 2-space pretty br.doctor.db_snapshot.v1 JSON (no trailing newline) and writes via dw_db_snapshot_write.
dw_write_db_snapshot:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  SBUF
    // [sp, #120..135] body STR
    mov x19, x0                     // sess
    mov x20, x1                     // req
    mov x21, x2                     // out3

    add x0, sp, #96
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, dw_s_snap_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x20, #SR_TBL_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, dw_s_snap_j2
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x20, #SR_PRED_P]
    cbnz x1, 1f
    add x0, sp, #96
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 2f
1:  add x0, sp, #96
    bl SYM(doc_sb_jstr)
2:  add x0, sp, #96
    ADDR x1, dw_s_snap_j3
    bl SYM(doc_sb_put_c)

    // columns array
    ldr x22, [x20, #SR_COLS]
    mov x23, #0                     // ncols
3:  ldr x24, [x22, x23, lsl #3]
    cbz x24, 4f
    cbz x23, 35f
    add x0, sp, #96
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
35: add x0, sp, #96
    ADDR x1, dw_s_ind4
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x23, x23, #1
    b 3b
4:  add x0, sp, #96
    ADDR x1, dw_s_snap_j4
    bl SYM(doc_sb_put_c)

    // rows array
    ldp x24, x25, [x20, #SR_ROWS]   // rows**, nrows
    cbnz x25, 5f
    add x0, sp, #96
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 20f

5:  add x0, sp, #96
    ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x26, #0                     // r
6:  cmp x26, x25
    b.hs 19f
    cbz x26, 65f
    add x0, sp, #96
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
65: add x0, sp, #96
    ADDR x1, dw_s_snap_row_o
    bl SYM(doc_sb_put_c)
    ldr x27, [x24, x26, lsl #3]     // DROW*
    mov x28, #0                     // c
7:  cmp x28, x23
    b.hs 18f
    cbz x28, 75f
    add x0, sp, #96
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
75: add x0, sp, #96
    ADDR x1, dw_s_ind6
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [x22, x28, lsl #3]
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #96
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)

    // Value at column x28
    ldr x9, [x27, #DROW_NCOLS]
    cmp x28, x9
    b.hs 8f
    ldr x10, [x27, #DROW_VALS]
    mov x11, #DV_SIZE
    madd x1, x28, x11, x10          // &vals[c]
    mov x2, #-1
    cbnz x28, 78f
    ldr x11, [x20, #SR_PK_ROWID]
    cbz x11, 78f
    ldr x2, [x27, #DROW_ROWID]
78: add x0, sp, #96
    bl dw_sb_put_dbval_json
    b 9f
8:  add x0, sp, #96
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
9:  add x28, x28, #1
    b 7b

18: add x0, sp, #96
    ADDR x1, dw_s_snap_row_c
    bl SYM(doc_sb_put_c)
    add x26, x26, #1
    b 6b

19: add x0, sp, #96
    ADDR x1, dw_s_nl_ind2_rb
    bl SYM(doc_sb_put_c)

20: add x0, sp, #96
    ADDR x1, dw_s_nl_rbrace
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [sp, #(96 + WV_PTR)]
    stp x9, x10, [sp, #120]

    mov x0, x19
    ldr x1, [x20, #SR_TBL_P]
    ldr x2, [x20, #SR_PRED_P]
    add x3, sp, #120
    mov x4, x21
    bl dw_db_snapshot_write

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ---- Early Fixer 1: root .gitignore (gitignore.beads_inner) ----
// dw_is_offending_root_gi(x0=p, x1=n) -> 1 or 0
dw_is_offending_root_gi:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    stp x0, x1, [sp, #48]
    add x0, sp, #48
    bl SYM(text_trim)
    ldp x19, x20, [sp, #48]
    cbz x20, 9f
    ldrb w9, [x19]
    cmp w9, #'#'
    b.eq 9f
    cmp w9, #'!'
    b.eq 9f
    ADDR x21, dw_root_gi_bad
1:  ldr x2, [x21]
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl dw_str_eq_c
    cbnz x0, 8f
    add x21, x21, #8
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_fix_root_gitignore(x0=REPAIR_SESS* sess, x1=STR* beads_dir, x2=REPAIR_RPT* rpt, x3=flags) -> 0/1
dw_fix_root_gitignore:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   gi_path STR
    // [sp, #80..95]   orig STR
    // [sp, #96..119]  SBUF
    // [sp, #120..127] first_line flag
    // [sp, #144..]    stat buf
    mov x19, x0                     // sess
    mov x20, x2                     // rpt
    mov x21, x3                     // flags (bit0=json, bit1=quiet)

    mov x0, x20
    ADDR x1, dw_chk_gi_inner
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    mov x0, x20
    ADDR x1, dw_chk_perm_rgi
    mov x2, #1
    bl dw_check_is_status
    cbnz x0, 90f

    add x0, x19, #RS_REPO_P
    ADDR x1, dw_s_dot_gitignore
    add x2, sp, #64
    bl dw_join_c
    ldr x0, [sp, #64]
    add x1, sp, #144
    bl dw_lstat
    tbnz x0, #63, 90f
    add x9, sp, #144
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 90f

    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 90f

    add x0, sp, #96
    ldr x1, [sp, #88]
    add x1, x1, #16
    bl SYM(doc_sb_init)
    str xzr, [sp, #120]             // wrote_any = 0

    ldp x22, x23, [sp, #80]         // p, n
    mov x24, #0                     // i
1:  cmp x24, x23
    b.hs 5f
    mov x20, x24                    // line start
2:  cmp x24, x23
    b.hs 3f
    ldrb w9, [x22, x24]
    cmp w9, #10
    b.eq 3f
    add x24, x24, #1
    b 2b
3:  sub x10, x24, x20               // len (strip trailing \r if CRLF)
    cbz x10, 31f
    sub x11, x10, #1
    add x12, x22, x20
    ldrb w9, [x12, x11]
    cmp w9, #13
    b.ne 31f
    mov x10, x11
31: add x0, x22, x20
    mov x1, x10
    str x10, [sp, #128]
    bl dw_is_offending_root_gi
    cbnz x0, 4f
    ldr x9, [sp, #120]
    cbz x9, 32f
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
32: mov x9, #1
    str x9, [sp, #120]
    add x0, sp, #96
    add x1, x22, x20
    ldr x2, [sp, #128]
    bl SYM(doc_sb_put)
4:  cmp x24, x23
    b.hs 5f
    add x24, x24, #1
    b 1b

5:  cbz x23, 6f
    sub x9, x23, #1
    ldrb w10, [x22, x9]
    cmp w10, #10
    b.ne 6f
    add x0, sp, #96
    mov w1, #10
    bl SYM(doc_sb_byte)
6:  mov x0, x19
    ADDR x1, dw_fx_gitignore
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #64
    mov x2, #MUT_WRITE
    ldp x3, x4, [sp, #(96 + WV_PTR)]
    bl dw_mutate_file
    tbnz x0, #63, 90f
    ADDR x0, dw_m_root_gi
    and x1, x21, #1
    ubfx x2, x21, #1, #1
    bl dw_info_c
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ---- Early Fixer 2: stuck merge artifacts (jsonl.merge_artifacts) ----
dw_fix_merge_artifacts:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  entries DVEC
    // [sp, #104..119] qdir STR
    // [sp, #120..135] src STR
    // [sp, #136..151] dst STR
    // [sp, #152..175] SBUF
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_merge_art
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x0, [x20]
    add x1, sp, #80
    bl dw_list_dir
    tbnz x0, #63, 90f

    add x0, x19, #RS_RUNDIR_P
    ADDR x1, dw_s_q_beads
    add x2, sp, #104
    bl dw_join_c

    mov x0, x19
    ADDR x1, dw_fx_merge_art
    bl dw_session_set_fixer

    ldp x22, x23, [sp, #(80 + WV_PTR)]
    mov x24, #0                     // quarantined count
1:  cbz x23, 5f
    ldp x0, x1, [x22]
    ADDR x2, dw_s_beads_base_jl
    bl dw_str_eq_c
    cbnz x0, 4f
    ldp x0, x1, [x22]
    ADDR x2, dw_s_dot_base_jl
    bl dw_str_contains_c
    cbnz x0, 2f
    ldp x0, x1, [x22]
    ADDR x2, dw_s_dot_left_jl
    bl dw_str_contains_c
    cbnz x0, 2f
    ldp x0, x1, [x22]
    ADDR x2, dw_s_dot_right_jl
    bl dw_str_contains_c
    cbz x0, 4f
2:  ldp x0, x1, [x20]
    ldp x2, x3, [x22]
    add x4, sp, #120
    bl dw_join_path
    ldp x0, x1, [sp, #104]
    ldp x2, x3, [x22]
    add x4, sp, #136
    bl dw_join_path
    mov x0, x19
    add x1, sp, #120
    mov x2, #MUT_RENAME
    add x3, sp, #136
    mov x4, #0
    bl dw_mutate_file
    tbnz x0, #63, 4f
    add x24, x24, #1
4:  add x22, x22, #16
    sub x23, x23, #1
    b 1b

5:  cbz x24, 90f
    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, dw_s_info_q1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #152
    ADDR x1, dw_s_info_q_merge
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(152 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// ---- Early Fixer 3: export hash cache (db.export_hash_cache) ----
// dw_fix_export_hash_cache(x0=REPAIR_SESS* sess, x1=DW_PREP* prep, x2=REPAIR_RPT* rpt, x3=flags) -> 0/1
dw_fix_export_hash_cache:
    sub sp, sp, #992
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   jl_bytes STR
    // [sp, #96..127]  raw_hash (32B)
    // [sp, #128..199] hex_hash (64B + NUL)
    // [sp, #200..215] computed STR
    // [sp, #216..231] key STR ("jsonl_content_hash")
    // [sp, #232..247] bhash STR
    // [sp, #248..263] ahash STR
    // [sp, #264..279] tmp_bytes STR
    // [sp, #280..327] snap_out3 STR[3] (48B)
    // [sp, #328..391] SNAP_REQ (64B)
    // [sp, #392..519] DB_ACT_REC (128B)
    // [sp, #520..583] CHANGE (64B)
    // [sp, #584..711] PAGER (128B)
    // [sp, #712..967] DB (256B)
    // [sp, #968..975] DDB*
    // [sp, #976..983] started_ns
    mov x19, x0                     // sess
    mov x20, x1                     // prep
    mov x21, x2                     // rpt
    mov x22, x3                     // flags

    mov x0, x21
    ADDR x1, dw_chk_ehc
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    ldr x0, [x21, #RR_SELJL_P]
    cbz x0, 90f
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 90f

    // Compute jsonl_content_hash
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl SYM(jsonl_content_hash)
    add x0, sp, #96
    add x1, sp, #128
    bl SYM(hex32)
    strb wzr, [sp, #192]
    add x9, sp, #128
    mov x10, #64
    stp x9, x10, [sp, #200]         // computed STR

    mov x0, x19
    ADDR x1, dw_fx_ehc
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #(DWP_SU + SU_DB)
    bl dw_refused
    cbz x0, 9f
    ADDR x0, dw_s_no_ehc
    ADDR x1, dw_s_no_empty
    mov x2, x1
    mov x3, x22
    bl dw_refusal_warn
    b 90f
9:

    ldr x9, [x19, #RS_DRY_RUN]
    cbz x9, 10f
    add x0, x20, #(DWP_SU + SU_DB)
    ADDR x1, dw_s_op_dbexec
    bl dw_emit_dry_run_stderr
    b 50f

10: // Live Op::DbExec on metadata.jsonl_content_hash
    bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #976]             // started_ns

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #264
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #264]
    add x2, sp, #232
    bl dw_sha256_prefixed

    // Snapshot matching metadata rows via ddb_open_walk
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #968
    bl dw_walk_old
    ldr x23, [sp, #968]
    cbz x23, 90f

    mov x0, x23
    ADDR x1, dw_ct_16               // "metadata"
    mov x2, #8
    bl dw_find_ddb_table
    cbz x0, 90f
    ldp x24, x25, [x0, #DTBL_ROWS]  // rows, nrows
    // Collect matching DROW* (key == 'jsonl_content_hash')
    add x0, sp, #328
    mov x1, #SR_SIZE
    bl dw_memzero
    // Allocate matching ptrs array (max nrows * 8)
    lsl x0, x25, #3
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x26, x0                     // match_arr
    mov x12, #0                     // nmatch (keep in sp+984)
    str xzr, [sp, #984]
1:  cbz x25, 2f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #264
    bl dw_val_text
    cbz x0, 15f
    ldp x0, x1, [sp, #264]
    ADDR x2, dw_s_k_jl_chash
    bl dw_str_eq_c
    cbz x0, 15f
    ldr x12, [sp, #984]
    str x24, [x26, x12, lsl #3]
    add x12, x12, #1
    str x12, [sp, #984]
15: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 1b

2:  ADDR x9, dw_ct_16
    mov x10, #8
    stp x9, x10, [sp, #(328 + SR_TBL_P)]
    ADDR x9, dw_pred_ehc
    mov x10, #dw_pred_ehc_len
    stp x9, x10, [sp, #(328 + SR_PRED_P)]
    ADDR x9, dw_cols_meta
    str x9, [sp, #(328 + SR_COLS)]
    str x26, [sp, #(328 + SR_ROWS)]
    ldr x12, [sp, #984]
    str x12, [sp, #(328 + SR_NROWS)]
    mov x0, x19
    add x1, sp, #328
    add x2, sp, #280
    bl dw_write_db_snapshot
    tbnz x0, #63, 90f

    // Every such row gets the new value where it stands. No other table is asked for: `br` does it in a damaged database too
    mov x0, x23
    add x1, sp, #584
    bl SYM(pager_open)
    cbnz x0, 88f
    ADDR x9, dw_s_k_jl_chash
    mov x10, #18
    stp x9, x10, [sp, #216]
    mov x0, x23
    add x1, sp, #584
    mov x2, x26
    ldr x3, [sp, #984]
    add x4, sp, #200                // the key is 16 bytes behind the value
    bl dw_meta_rows_put
    cbnz x0, 88f

    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #584
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 88f

    // After hash + DbActionRecord
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #264
    bl SYM(file_map)
    cbnz x0, 3f
    ldp x0, x1, [sp, #264]
    add x2, sp, #248
    bl dw_sha256_prefixed
    b 4f
3:  ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [sp, #248]

4:  add x0, sp, #392
    mov x1, #DAR_SIZE
    bl dw_memzero
    ldp x9, x10, [x20, #(DWP_SU + SU_DB)]
    stp x9, x10, [sp, #(392 + DAR_PATH_P)]
    ldp x9, x10, [sp, #232]
    stp x9, x10, [sp, #(392 + DAR_BHASH_P)]
    ldp x9, x10, [sp, #248]
    stp x9, x10, [sp, #(392 + DAR_AHASH_P)]
    ldr x9, [sp, #976]
    str x9, [sp, #(392 + DAR_START_NS)]
    bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #(392 + DAR_END_NS)]
    ADDR x9, dw_ct_16
    mov x10, #8
    stp x9, x10, [sp, #(392 + DAR_TBL_P)]
    ADDR x9, dw_pred_ehc
    mov x10, #dw_pred_ehc_len
    stp x9, x10, [sp, #(392 + DAR_PRED_P)]
    ldp x9, x10, [sp, #280]         // rel_snap
    stp x9, x10, [sp, #(392 + DAR_SNAP_P)]
    ldp x9, x10, [sp, #296]         // snap_sha
    stp x9, x10, [sp, #(392 + DAR_SSHA_P)]
    mov x0, x19
    add x1, sp, #392
    bl dw_append_db_action
    tbnz x0, #63, 90f

50: // ctx.info("Recomputed metadata.jsonl_content_hash = <16hex>")
    add x0, sp, #328
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #328
    ADDR x1, dw_s_info_ehc
    bl SYM(doc_sb_put_c)
    add x0, sp, #328
    add x1, sp, #128
    mov x2, #16
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(328 + WV_PTR)]
    and x2, x22, #1
    ubfx x3, x22, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f

88: // Scrub orphan snapshot on DB rollback/failure
    ldr x0, [sp, #312]              // out3[2] abs_snap
    cbz x0, 90f
    bl SYM(sys_unlink)
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #992
    ret

// ---- Early Fixer 4: symlinked base_jsonl ----
dw_fix_base_jsonl_symlink:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]  src STR
    // [sp, #64..79]  dst STR
    // [sp, #80..103] SBUF
    // [sp, #144..]   stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_base_jl
    bl dw_find_check
    cbz x0, 90f
    ldr x9, [x0, #CHK_STATUS]
    cmp x9, #1
    b.ne 90f
    ldp x0, x1, [x0, #CHK_DET_P]
    cbz x0, 90f
    ADDR x2, dw_s_kind_sym
    bl dw_str_contains_c
    cbz x0, 90f

    mov x0, x20
    ADDR x1, dw_s_beads_base_jl
    add x2, sp, #48
    bl dw_join_c
    ldr x0, [sp, #48]
    add x1, sp, #144
    bl dw_lstat
    tbnz x0, #63, 90f
    add x9, sp, #144
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 90f

    add x0, x19, #RS_RUNDIR_P
    ADDR x1, dw_s_q_base_jl
    add x2, sp, #64
    bl dw_join_c
    mov x0, x19
    ADDR x1, dw_fx_base_sym
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #48
    mov x2, #MUT_RENAME
    add x3, sp, #64
    mov x4, #0
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_info_bsym
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ---- Early Fixer 5: orphan *.tmp files (tmp_files_orphan) ----
dw_fix_orphan_tmp:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  entries DVEC
    // [sp, #104..119] qdir STR
    // [sp, #120..135] src STR
    // [sp, #136..151] dst STR
    // [sp, #152..175] SBUF
    // [sp, #176..191] now_clock[2]
    // [sp, #224..]    stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_tmp_orp
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x0, [x20]
    add x1, sp, #80
    bl dw_list_dir
    tbnz x0, #63, 90f
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    cmp x1, #2
    b.lo 1f
    bl SYM(strs_sort)
1:  add x0, sp, #176
    bl SYM(sys_clock)
    add x0, x19, #RS_RUNDIR_P
    ADDR x1, dw_s_q_beads
    add x2, sp, #104
    bl dw_join_c
    mov x0, x19
    ADDR x1, dw_fx_orp_tmp
    bl dw_session_set_fixer

    ldp x22, x23, [sp, #(80 + WV_PTR)]
    mov x24, #0                     // count
2:  cbz x23, 5f
    ldp x0, x1, [x22]
    ADDR x2, dw_s_dot_tmp
    bl dw_ends_with_c
    cbz x0, 4f
    ldp x0, x1, [x20]
    ldp x2, x3, [x22]
    add x4, sp, #120
    bl dw_join_path
    ldr x0, [sp, #120]
    add x1, sp, #224
    bl dw_lstat
    tbnz x0, #63, 4f
    add x9, sp, #224
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 4f
    // Check age > 3600s
    ldr x10, [x9, #STAT_MTIME_OFF]
    ldr x11, [sp, #176]
    subs x11, x11, x10
    b.lt 4f
    cmp x11, #3600
    b.le 4f
    ldp x0, x1, [sp, #104]
    ldp x2, x3, [x22]
    add x4, sp, #136
    bl dw_join_path
    mov x0, x19
    add x1, sp, #120
    mov x2, #MUT_RENAME
    add x3, sp, #136
    mov x4, #0
    bl dw_mutate_file
    tbnz x0, #63, 4f
    add x24, x24, #1
4:  add x22, x22, #16
    sub x23, x23, #1
    b 2b

5:  cbz x24, 90f
    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, dw_s_info_q1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #152
    ADDR x1, dw_s_info_q_tmp
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(152 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// dw_path_inside_repo(x0=STR* path, x1=STR* repo_root) -> 1 or 0
dw_path_inside_repo:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19]
    add x1, sp, #32
    bl SYM(path_real)
    cbnz x0, 9f
    ldr x0, [x20]
    add x1, sp, #48
    bl SYM(path_real)
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    ldp x2, x3, [sp, #48]
    bl dw_path_starts_with
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Early Fixer 6: jsonl trailing newline (jsonl_eof_newline) ----
dw_fix_jsonl_trailing_newline:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] bytes STR
    // [sp, #64..87] SBUF
    mov x19, x0                     // sess
    mov x20, x1                     // rpt
    mov x21, x2                     // flags

    mov x0, x20
    ADDR x1, dw_chk_jl_eof
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    ldr x0, [x20, #RR_SELJL_P]
    cbz x0, 90f
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x9, x10, [sp, #48]
    cbz x10, 90f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 90f
    add x0, x20, #RR_SELJL_P
    add x1, x19, #RS_REPO_P
    bl dw_path_inside_repo
    cbz x0, 80f

    mov x0, x19
    ADDR x1, dw_fx_jl_eof
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #RR_SELJL_P
    mov x2, #MUT_APPEND
    ADDR x3, dw_s_nl_one
    mov x4, #1
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_info_eof
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20, #RR_SELJL_P]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(64 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
80: ADDR x0, dw_s_out_eof
    add x1, x20, #RR_SELJL_P
    mov x2, x21
    bl dw_outside_warn
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ---- Early Fixer 7: jsonl UTF-8 BOM (jsonl_bom) ----
dw_fix_jsonl_bom:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] bytes STR
    // [sp, #64..87] SBUF
    mov x19, x0                     // sess
    mov x20, x1                     // rpt
    mov x21, x2                     // flags

    mov x0, x20
    ADDR x1, dw_chk_jl_bom
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    ldr x0, [x20, #RR_SELJL_P]
    cbz x0, 90f
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x9, x10, [sp, #48]
    cmp x10, #3
    b.lo 90f
    ldrb w11, [x9, #0]
    cmp w11, #0xef
    b.ne 90f
    ldrb w11, [x9, #1]
    cmp w11, #0xbb
    b.ne 90f
    ldrb w11, [x9, #2]
    cmp w11, #0xbf
    b.ne 90f
    add x0, x20, #RR_SELJL_P
    add x1, x19, #RS_REPO_P
    bl dw_path_inside_repo
    cbz x0, 80f

    mov x0, x19
    ADDR x1, dw_fx_jl_bom
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #RR_SELJL_P
    mov x2, #MUT_WRITE
    ldp x3, x4, [sp, #48]
    add x3, x3, #3
    sub x4, x4, #3
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_info_bom
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20, #RR_SELJL_P]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(64 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
80: ADDR x0, dw_s_out_bom
    add x1, x20, #RR_SELJL_P
    mov x2, x21
    bl dw_outside_warn
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ---- Early Fixer 8: jsonl CRLF -> LF (jsonl_crlf) ----
dw_fix_jsonl_crlf:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] bytes STR
    // [sp, #80..103] SBUF
    mov x19, x0                     // sess
    mov x20, x1                     // rpt
    mov x21, x2                     // flags

    mov x0, x20
    ADDR x1, dw_chk_jl_crlf
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    ldr x0, [x20, #RR_SELJL_P]
    cbz x0, 90f
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x22, x23, [sp, #64]
    cmp x23, #2
    b.lo 90f

    // Scan for \r\n
    mov x9, #0
    sub x10, x23, #1
1:  cmp x9, x10
    b.hs 90f
    ldrb w11, [x22, x9]
    cmp w11, #13
    b.ne 11f
    add x12, x9, #1
    ldrb w11, [x22, x12]
    cmp w11, #10
    b.eq 2f
11: add x9, x9, #1
    b 1b

2:  add x0, x20, #RR_SELJL_P
    add x1, x19, #RS_REPO_P
    bl dw_path_inside_repo
    cbz x0, 80f

    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // out buf
    mov x9, #0                      // src i
    mov x10, #0                     // dst j
3:  cmp x9, x23
    b.hs 4f
    ldrb w11, [x22, x9]
    cmp w11, #13
    b.ne 31f
    add x12, x9, #1
    cmp x12, x23
    b.hs 31f
    ldrb w13, [x22, x12]
    cmp w13, #10
    b.ne 31f
    mov w11, #10
    strb w11, [x24, x10]
    add x10, x10, #1
    add x9, x9, #2
    b 3b
31: strb w11, [x24, x10]
    add x10, x10, #1
    add x9, x9, #1
    b 3b

4:  mov x23, x10                    // new len
    mov x0, x19
    ADDR x1, dw_fx_jl_crlf
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #RR_SELJL_P
    mov x2, #MUT_WRITE
    mov x3, x24
    mov x4, x23
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_info_crlf
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x20, #RR_SELJL_P]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
80: ADDR x0, dw_s_out_crlf
    add x1, x20, #RR_SELJL_P
    mov x2, x21
    bl dw_outside_warn
90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ---- Early Fixer 9: stale base_jsonl ----
dw_fix_base_jsonl_stale:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   live_path STR
    // [sp, #64..79]   anc_path STR
    // [sp, #80..95]   live_bytes STR
    // [sp, #96..111]  anc_bytes STR
    // [sp, #112..135] SBUF
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_base_jl
    bl dw_find_check
    cbz x0, 90f
    ldr x9, [x0, #CHK_STATUS]
    cmp x9, #1
    b.ne 90f
    ldp x0, x1, [x0, #CHK_DET_P]
    cbz x0, 90f
    ADDR x2, dw_s_kind_stale
    bl dw_str_contains_c
    cbz x0, 90f

    mov x0, x20
    ADDR x1, dw_s_issues_jsonl
    add x2, sp, #48
    bl dw_join_c
    mov x0, x20
    ADDR x1, dw_s_beads_base_jl
    add x2, sp, #64
    bl dw_join_c
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 90f
    ldr x9, [sp, #88]
    cbz x9, 90f
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 1f
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #80]
    bl dw_str_eq
    cbnz x0, 90f

1:  mov x0, x19
    ADDR x1, dw_fx_base_reg
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #64
    mov x2, #MUT_WRITE
    ldp x3, x4, [sp, #80]
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_info_bst1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, dw_s_info_bst2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(112 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ---- Early Fixer 10: permissions.jsonl_world_writable ----
dw_fix_jsonl_world_writable:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87] SBUF
    // [sp, #112..]  stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // rpt
    mov x21, x2                     // flags

    mov x0, x20
    ADDR x1, dw_chk_perm_jl
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f
    ldr x0, [x20, #RR_SELJL_P]
    cbz x0, 90f
    add x1, sp, #112
    bl dw_lstat
    tbnz x0, #63, 90f
    add x9, sp, #112
    DW_LOAD_MODE w22, x9
    and w10, w22, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 90f
    tst w22, #0002
    b.eq 90f
    add x0, x20, #RR_SELJL_P
    add x1, x19, #RS_REPO_P
    bl dw_path_inside_repo
    cbz x0, 80f

    bic w23, w22, #0002
    mov x0, x19
    ADDR x1, dw_fx_jl_ww
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #RR_SELJL_P
    mov x2, #MUT_CHMOD
    mov w3, w23
    mov x4, #0
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_info_jlww
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20, #RR_SELJL_P]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, dw_s_info_mode1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    and w1, w22, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #64
    ADDR x1, dw_s_arrow
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    and w1, w23, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #64
    mov w1, #')'
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #(64 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
80: ADDR x0, dw_s_out_ww
    add x1, x20, #RR_SELJL_P
    mov x2, x21
    bl dw_outside_warn
90: mov x0, #0
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// ---- Early Fixer 11: permissions.config_yaml_secrets ----
dw_fix_config_yaml_secrets:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]  cfg_path STR
    // [sp, #80..103] SBUF
    // [sp, #128..]   stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_perm_cfg
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    mov x0, x20
    ADDR x1, dw_s_config_yaml
    add x2, sp, #64
    bl dw_join_c
    ldr x0, [sp, #64]
    add x1, sp, #128
    bl dw_lstat
    tbnz x0, #63, 90f
    add x9, sp, #128
    DW_LOAD_MODE w22, x9
    and w10, w22, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 90f
    tst w22, #0006
    b.eq 90f

    bic w23, w22, #0006
    mov x0, x19
    ADDR x1, dw_fx_cfg_sec
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #64
    mov x2, #MUT_CHMOD
    mov w3, w23
    mov x4, #0
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, dw_s_info_cfgsec
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    ADDR x1, dw_s_info_mode1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    and w1, w22, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #80
    ADDR x1, dw_s_arrow
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    and w1, w23, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #80
    mov w1, #')'
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #(80 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// dw_io_refusal(x0=-errno): g_dw_refusal = "I/O error: .. (os error N)"
dw_io_refusal:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp xzr, xzr, [sp, #40]
    add x1, sp, #40
    bl SYM(error_os)
    ADDR x0, dw_s_io_err
    add x1, sp, #16
    bl dw_sb_begin_c
    add x0, sp, #16
    ldp x1, x2, [sp, #40]
    bl SYM(doc_sb_put)
    ldp x9, x10, [sp, #(16 + WV_PTR)]
    ADDR x11, SYM(g_dw_refusal)
    stp x9, x10, [x11]
    ldp x29, x30, [sp], #64
    ret

// ---- Early Fixer 12: permissions.db_sidecars ----
dw_fix_db_sidecar_modes:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95]   sc STR
    // [sp, #96..119]  SBUF
    // [sp, #144..]    stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // db_path
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_perm_sc
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    mov x24, #0                     // repaired_any
    mov x25, #0                     // idx 0..1
1:  cmp x25, #2
    b.hs 8f
    mov x0, x20
    cbz x25, 11f
    ADDR x1, dw_suf_ns_use
    b 12f
11: ADDR x1, dw_suf_ns_gate
12: add x2, sp, #80
    bl dw_join_cat_c
    ldr x0, [sp, #80]
    add x1, sp, #144
    bl dw_lstat
    tbnz x0, #63, 7f
    add x9, sp, #144
    DW_LOAD_MODE w22, x9
    and w10, w22, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    and w0, w22, #07777
    ldr w1, [x9, #STAT_GID_OFF]
    ldr x2, [x20]
    bl SYM(ddb_sidecar_mode_admitted)
    cbnz x0, 7f
    bic w23, w22, #0077
    mov x0, x19
    ADDR x1, dw_fx_db_sc_mode
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #80
    bl dw_refused
    cbz x0, 13f
    ADDR x0, dw_s_no_chmod
    ldr x1, [sp, #80]
    ADDR x2, dw_s_colon_sp
    mov x3, x21
    bl dw_refusal_warn
    b 7f
13:
    mov x0, x19
    add x1, sp, #80
    mov x2, #MUT_CHMOD
    mov w3, w23
    mov x4, #0
    bl dw_mutate_file
    tbz x0, #63, 14f
    bl dw_io_refusal
    ADDR x0, dw_s_no_chmod
    ldr x1, [sp, #80]
    ADDR x2, dw_s_colon_sp
    mov x3, x21
    bl dw_refusal_warn
    b 7f
14: // In a dry run nothing has changed, and some file systems keep their own mode: that is no repair
    ldr x0, [sp, #80]
    add x1, sp, #144
    bl dw_lstat
    tbnz x0, #63, 15f
    add x9, sp, #144
    DW_LOAD_MODE w10, x9
    tst w10, #0077
    b.eq 15f
    and w10, w10, #07777
    str x10, [sp, #72]
    ADDR x0, dw_s_still1
    add x1, sp, #96
    bl dw_sb_begin_c
    add x0, sp, #96
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, dw_s_still2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [sp, #72]
    mov x2, #4
    bl SYM(doc_sb_octal)
    add x0, sp, #96
    ADDR x1, dw_s_still3
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(96 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_warn_str
    b 7f
15: mov x24, #1
    add x0, sp, #96
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, dw_s_info_dbsc
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, dw_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    and w1, w22, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #96
    ADDR x1, dw_s_arrow
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    and w1, w23, #0777
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #96
    mov w1, #')'
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #(96 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
7:  add x25, x25, #1
    b 1b
8:  mov x0, x24
    b 99f
90: mov x0, #0
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ---- Early Fixer 13: .beads/.gitignore (gitignore.beads_inner_present) ----
// Returns 0=none, 1=Created, 2=Appended
dw_fix_inner_gitignore:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   path STR
    // [sp, #80..95]   existing STR
    // [sp, #96..119]  missing DVEC (STR[])
    // [sp, #120..143] SBUF1 (content)
    // [sp, #144..167] SBUF2 (info msg)
    // [sp, #192..]    stat buf
    mov x19, x0                     // sess
    mov x20, x1                     // beads_dir
    mov x21, x3                     // flags

    mov x0, x2
    ADDR x1, dw_chk_gi_pres
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    mov x0, x20
    ADDR x1, dw_s_dot_gitignore
    add x2, sp, #64
    bl dw_join_c

    ldr x0, [sp, #64]
    add x1, sp, #192
    bl dw_lstat
    cmn x0, #E_NOENT
    b.eq 10f
    tbnz x0, #63, 90f
    add x9, sp, #192
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 90f

    // Existing file: read & find missing patterns
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 90f
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl SYM(doc_inner_gitignore_missing)
    ldp x22, x23, [sp, #(96 + WV_PTR)]
    cbz x23, 90f

    // Build append buffer
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    ldp x9, x10, [sp, #80]
    cbz x10, 2f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 2f
    add x0, sp, #120
    mov w1, #10
    bl SYM(doc_sb_byte)
2:  mov x24, #0
3:  cmp x24, x23
    b.hs 4f
    add x9, x22, x24, lsl #4
    add x0, sp, #120
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x24, x24, #1
    b 3b
4:  mov x0, x19
    ADDR x1, dw_fx_igi_app
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #64
    mov x2, #MUT_APPEND
    ldp x3, x4, [sp, #(120 + WV_PTR)]
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, dw_s_info_igi_a1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x22
    mov x2, x23
    ADDR x3, dw_s_comma_sp
    bl SYM(doc_sb_join)
    ldp x0, x1, [sp, #(144 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #2                      // Appended
    b 99f

10: // Absent -> create canonical 1346-byte .beads/.gitignore
    mov x0, x19
    ADDR x1, dw_fx_igi_cre
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #64
    mov x2, #MUT_WRITE
    ADDR x3, dw_tpl_gitignore
    mov x4, #dw_tpl_gitignore_len
    bl dw_mutate_file
    tbnz x0, #63, 90f

    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, dw_s_info_igi_c1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, dw_s_info_igi_c2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(144 + WV_PTR)]
    and x2, x21, #1
    ubfx x3, x21, #1, #1
    bl dw_info_str
    mov x0, #1                      // Created
    b 99f

90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// ---- Early Fixer 14: Orphan table pruners (dirty_issues, comments, labels, dependencies) ----
// dw_sorted_has_str(x0=const STR* arr, x1=count, x2=p, x3=n) -> 1 or 0 (binary search)
dw_sorted_has_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x2, x3, [sp, #48]           // needle STR
    mov x19, x0                     // arr
    mov x20, #0                     // lo
    mov x21, x1                     // hi
1:  cmp x20, x21
    b.hs 9f
    add x22, x20, x21
    lsr x22, x22, #1                // mid
    add x0, x19, x22, lsl #4
    add x1, sp, #48
    bl SYM(k_compare)
    cbz x0, 8f
    tbnz x0, #63, 2f
    mov x21, x22
    b 1b
2:  add x20, x22, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_drop_row_and_indexes(x0=PAGER* pager, x1=cstr tbl_name, x2=uint32_t tbl_root, x3=const DROW* row) -> 0 or -1
dw_drop_row_and_indexes:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..247]  DB_VAL key_vals[7] (168B)
    // [sp, #248..263] STR key_rec
    mov x19, x0                     // pager
    mov x20, x1                     // tbl_name cstr
    mov w21, w2                     // tbl_root
    mov x22, x3                     // row DROW*

    mov x0, x19
    mov w1, w21
    ldr x2, [x22, #DROW_ROWID]
    bl SYM(table_drop)
    tbnz x0, #63, 9f

    // Drop entry from every existing index on tbl_name
    ADDR x23, dw_indexes_tbl
1:  ldr x24, [x23, #0]              // idx_name
    cbz x24, 8f
    ldr x0, [x23, #8]               // spec tbl_name
    mov x1, x20
    bl SYM(c_equal)
    cbz x0, 7f

    mov x0, x24
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x24
    bl dw_pager_find_root
    cbz w0, 7f                      // index absent (dropped) -> skip!
    mov w25, w0                     // idx_root

    ldrb w0, [x23, #17]             // takes
    ldr x1, [x22, #DROW_VALS]
    ldr x2, [x22, #DROW_NCOLS]
    ldrb w3, [x23, #18]
    bl dw_takes_pred
    cbz x0, 7f

    ldrb w26, [x23, #16]            // spec_ncols
    ldr x14, [x22, #DROW_VALS]
    ldr x15, [x22, #DROW_NCOLS]
    mov x9, #0
2:  cmp x9, x26
    b.hs 5f
    add x10, x23, #18
    ldrb w11, [x10, x9]
    add x10, sp, #80
    mov x12, #DV_SIZE
    madd x12, x9, x12, x10
    cmp w11, #COL_ROWID
    b.ne 3f
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x22, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]
    b 4f
3:  cmp x11, x15
    b.lo 35f
    stp xzr, xzr, [x12, #DV_TYPE]
    str xzr, [x12, #DV_LEN]
    b 4f
35: mov x13, #DV_SIZE
    madd x13, x11, x13, x14
    ldp x16, x17, [x13, #0]
    stp x16, x17, [x12, #0]
    ldr x16, [x13, #16]
    str x16, [x12, #16]
4:  add x9, x9, #1
    b 2b
5:  add x10, sp, #80
    mov x12, #DV_SIZE
    madd x12, x26, x12, x10
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x22, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]

    add x0, sp, #80
    add x1, x26, #1
    add x2, sp, #248
    bl SYM(record_make)
    mov x0, x19
    mov w1, w25
    add x2, sp, #248
    bl SYM(index_drop)
    // Ignore 1 (not found in index if stale), fail on <0
    tbnz x0, #63, 9f
7:  add x23, x23, #32
    b 1b

8:  mov x0, #0
    b 99f
9:  mov x0, #-1
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// dw_open_for_rows(x0 = path, x1 = DB *, x2 = PAGER *): to take rows out of a table or put them back. br does this with plain SQL, so a table or an index that the schema lacks doesn't matter,
// and isn't made. 0, or something else if it can't be opened
//   x19 DB *  x20 PAGER *
.p2align 2
dw_open_for_rows:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    mov x2, #0
    bl SYM(db_open_image)
    cbz x0, 1f
    ldr w9, [x19, #DB_USER_VERSION] // it was read as far as its schema, and nothing before that was wrong
    cmp w9, #19
    b.ne 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    mov x0, x19
    bl SYM(schema_short)
    cbz x0, 8f
1:  mov x0, x19
    mov x1, x20
    bl SYM(pager_open)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_fix_orphan_table(x0=REPAIR_SESS* sess, x1=DW_PREP* prep, x2=REPAIR_RPT* rpt, x3=flags, x4=kind) -> 0/1
// kind: 0=dirty_issues, 1=comments, 2=labels, 3=dependencies
dw_fix_orphan_table:
    sub sp, sp, #992
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  bhash STR
    // [sp, #112..127] ahash STR
    // [sp, #128..143] tmp STR
    // [sp, #144..191] snap_out3 STR[3] (48B)
    // [sp, #192..255] SNAP_REQ (64B)
    // [sp, #256..383] DB_ACT_REC (128B)
    // [sp, #384..407] issues_ids DVEC (STR[])
    // [sp, #408..431] orph_rows DVEC (DROW*[])
    // [sp, #432..455] SBUF
    // [sp, #456..583] PAGER (128B)
    // [sp, #584..839] DB (256B)
    // [sp, #840..847] DDB*
    // [sp, #848..855] started_ns
    // [sp, #856..863] flags
    // [sp, #864..871] kind (0..3)
    // [sp, #872..879] tbl_root (u64)
    mov x19, x0                     // sess
    mov x20, x1                     // prep
    mov x21, x2                     // rpt
    str x3, [sp, #856]              // flags
    str x4, [sp, #864]              // kind

    // Look up ORP_SPEC entry (48 bytes per kind): chk, fixer, tbl, pred, cols, pk_rowid
    ADDR x22, dw_orp_specs
    mov x9, #48
    madd x22, x4, x9, x22           // spec*

    mov x0, x21
    ldr x1, [x22, #0]               // chk_name
    mov x2, #1
    bl dw_check_is_status
    cbz x0, 90f

    // Block on structural integrity error
    mov x0, x21
    bl dw_report_has_structural_integrity_err
    cbz x0, 1f
    add x0, sp, #432
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_skip_orp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [x22, #16]              // tbl_name
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ADDR x1, dw_s_skip_orp2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(432 + WV_PTR)]
    ldr x9, [sp, #856]
    and x2, x9, #1
    ubfx x3, x9, #1, #1
    bl dw_warn_str
    b 90f

1:  mov x0, x19
    ldr x1, [x22, #8]               // fixer_id
    bl dw_session_set_fixer
    mov x0, x19
    add x1, x20, #(DWP_SU + SU_DB)
    bl dw_refused
    cbz x0, 9f
    ADDR x0, dw_s_no_orp1
    ldr x1, [x22, #16]              // tbl_name
    ADDR x2, dw_s_no_orp2
    ldr x3, [sp, #856]              // flags
    bl dw_refusal_warn
    b 90f
9:

    ldr x9, [x19, #RS_DRY_RUN]
    cbz x9, 10f
    add x0, x20, #(DWP_SU + SU_DB)
    ADDR x1, dw_s_op_dbexec
    bl dw_emit_dry_run_stderr
    b 50f

10: bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #848]             // started_ns

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #128]
    add x2, sp, #96
    bl dw_sha256_prefixed

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #840
    bl SYM(ddb_open_walk)
    ldr x23, [sp, #840]
    cbz x23, 90f

    // Build sorted issues_ids array
    stp xzr, xzr, [sp, #384]
    str xzr, [sp, #400]
    mov x0, x23
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 12f
    ldp x24, x25, [x0, #DTBL_ROWS]
11: cbz x25, 115f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #128
    bl dw_val_text
    cbz x0, 112f
    add x0, sp, #384
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0]
112: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 11b
115: ldp x0, x1, [sp, #(384 + WV_PTR)]
    cmp x1, #2
    b.lo 12f
    bl SYM(strs_sort)

12: // Find target table & collect orphan DROW*
    stp xzr, xzr, [sp, #408]
    str xzr, [sp, #424]
    ldr x0, [x22, #16]              // tbl_name
    bl dw_c_len
    mov x2, x0
    mov x0, x23
    ldr x1, [x22, #16]
    bl dw_find_ddb_table
    cbz x0, 90f
    ldp x24, x25, [x0, #DTBL_ROWS]
    ldp x26, x27, [sp, #(384 + WV_PTR)] // issues_ids, n_issues
    ldr x28, [sp, #864]             // kind (0=dirty,1=comments,2=labels,3=deps)

13: cbz x25, 20f
    // Check orphan predicate
    mov x2, #0                      // col 0 for dirty/labels/deps
    cmp x28, #1
    mov x9, #1
    csel x2, x9, x2, eq             // col 1 for comments
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    add x3, sp, #128
    bl dw_val_text
    cbz x0, 15f                     // non-text -> orphan!
    mov x0, x26
    mov x1, x27
    ldp x2, x3, [sp, #128]
    bl dw_sorted_has_str
    cbz x0, 15f                     // issue_id missing -> orphan!
    cmp x28, #3
    b.ne 16f                        // only dependencies checks depends_on_id too
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #128
    bl dw_val_text
    cbz x0, 15f
    ldp x0, x1, [sp, #128]
    bl SYM(id_like_external)        // br asks with LIKE, which knows no capitals
    cbnz x0, 16f
    mov x0, x26
    mov x1, x27
    ldp x2, x3, [sp, #128]
    bl dw_sorted_has_str
    cbnz x0, 16f
15: add x0, sp, #408
    mov x1, #8
    bl dw_vec_push
    str x24, [x0]
16: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 13b

20: // Write DB snapshot BEFORE deleting
    add x0, sp, #192
    mov x1, #SR_SIZE
    bl dw_memzero
    ldr x0, [x22, #16]
    bl dw_c_len
    ldr x9, [x22, #16]
    stp x9, x0, [sp, #(192 + SR_TBL_P)]
    ldr x0, [x22, #24]
    bl dw_c_len
    ldr x9, [x22, #24]
    stp x9, x0, [sp, #(192 + SR_PRED_P)]
    ldr x9, [x22, #32]
    str x9, [sp, #(192 + SR_COLS)]
    ldp x9, x10, [sp, #(408 + WV_PTR)]
    stp x9, x10, [sp, #(192 + SR_ROWS)]
    ldr x9, [x22, #40]
    str x9, [sp, #(192 + SR_PK_ROWID)]

    mov x0, x19
    add x1, sp, #192
    add x2, sp, #144
    bl dw_write_db_snapshot
    tbnz x0, #63, 90f

    // Open DB + PAGER and delete all orphan rows + their index entries
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #584
    add x2, sp, #456
    bl dw_open_for_rows
    cbnz x0, 88f

    ldr x0, [x22, #16]
    bl dw_c_len
    mov x2, x0
    add x0, sp, #456
    ldr x1, [x22, #16]
    bl dw_pager_find_root
    cbz w0, 88f
    str x0, [sp, #872]

    ldp x24, x25, [sp, #(408 + WV_PTR)]
21: cbz x25, 25f
    add x0, sp, #456
    ldr x1, [x22, #16]
    ldr w2, [sp, #872]
    ldr x3, [x24]
    bl dw_drop_row_and_indexes
    tbnz x0, #63, 88f
    add x24, x24, #8
    sub x25, x25, #1
    b 21b

25: ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #456
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 88f

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 26f
    ldp x0, x1, [sp, #128]
    add x2, sp, #112
    bl dw_sha256_prefixed
    b 27f
26: ADDR x9, dw_s_sha256_empty
    mov x10, #dw_s_sha256_empty_len
    stp x9, x10, [sp, #112]

27: add x0, sp, #256
    mov x1, #DAR_SIZE
    bl dw_memzero
    ldp x9, x10, [x20, #(DWP_SU + SU_DB)]
    stp x9, x10, [sp, #(256 + DAR_PATH_P)]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #(256 + DAR_BHASH_P)]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #(256 + DAR_AHASH_P)]
    ldr x9, [sp, #848]
    str x9, [sp, #(256 + DAR_START_NS)]
    bl dw_now_ns
    ldr x9, [x19, #RS_START_NS]
    subs x10, x0, x9
    csel x10, xzr, x10, lo
    str x10, [sp, #(256 + DAR_END_NS)]
    ldp x9, x10, [sp, #(192 + SR_TBL_P)]
    stp x9, x10, [sp, #(256 + DAR_TBL_P)]
    ldp x9, x10, [sp, #(192 + SR_PRED_P)]
    stp x9, x10, [sp, #(256 + DAR_PRED_P)]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #(256 + DAR_SNAP_P)]
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #(256 + DAR_SSHA_P)]
    mov x0, x19
    add x1, sp, #256
    bl dw_append_db_action
    tbnz x0, #63, 90f

50: add x0, sp, #432
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #432
    ADDR x1, dw_s_info_pruned
    bl SYM(doc_sb_put_c)
    add x0, sp, #432
    ldr x1, [x22, #16]
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(432 + WV_PTR)]
    ldr x9, [sp, #856]
    and x2, x9, #1
    ubfx x3, x9, #1, #1
    bl dw_info_str
    mov x0, #1
    b 99f

88: ldr x0, [sp, #176]              // out3[2] abs_snap
    cbz x0, 90f
    bl SYM(sys_unlink)
90: mov x0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #992
    ret

// dw_cache_built(x0 = DW_PREP *, x1 = a place for a PAGER and behind it a DB) -> the PAGER * that holds the database with blocked_issues_cache made anew, or 0. Nothing is written.
// br opens the database for this as any command does, and makes what its schema lacks
//   x19 prep  x20 the place  x21 the pager  [sp, #32] DB *  [sp, #40] CHANGE  [sp, #104] STR key  [sp, #120] STR value
.p2align 2
dw_cache_built:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #136]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #(DWP_SU + SU_DB)]
    add x1, x20, #PG_SIZE
    mov x2, #0
    bl SYM(db_open_image)
    cbnz x0, 1f
    add x0, x20, #PG_SIZE
    str x0, [sp, #32]
    mov x21, x20
    mov x1, x20
    bl SYM(pager_open)
    cbnz x0, 8f
    b 2f
1:  add x0, x19, #DWP_SU
    add x1, sp, #32
    bl SYM(schema_completed)
    mov x21, x0
    cbz x21, 8f
2:  add x0, sp, #40
    mov x1, #CH_SIZE
    bl dw_memzero
    str x21, [sp, #(40 + CH_PAGER)]
    ldr x9, [sp, #32]
    str x9, [sp, #(40 + CH_DB)]
    add x9, x19, #DWP_SU
    str x9, [sp, #(40 + CH_SETUP)]
    add x0, sp, #(40 + CH_NOW)
    bl dw_fill_now
    ADDR x9, dw_s_k_blk_st
    mov x10, #19
    stp x9, x10, [sp, #104]
    ADDR x9, dw_s_stale
    mov x10, #5
    stp x9, x10, [sp, #120]
    add x0, sp, #40
    add x1, sp, #104
    add x2, sp, #120
    bl SYM(change_metadata)
    cbnz x0, 8f
    add x0, sp, #40
    mov x1, #0                      // no hash of issues.jsonl: it makes blocked_issues_cache anew, and nothing else
    bl SYM(change_done)
    cbnz x0, 8f
    mov x0, x21
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #136]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dw_can_mend(x0 = REPAIR_RPT *, x1 = DW_PREP *, x2 = LINE *) -> 0: what the report asks for in the database where it stands can be done here; NOT_MINE. Nothing is written
//   x19 the report  x20 prep  x21 line  x22 a place for a PAGER and a DB  x23 a line of dw_orp_specs  x24 how many are left
.p2align 2
dw_can_mend:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl dw_report_has_structural_integrity_err
    cbnz x0, 7f
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    cbz x0, 7f
    mov x0, #(PG_SIZE + DB_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x23, dw_orp_specs
    mov x24, #4
1:  mov x0, x19
    ldr x1, [x23]
    mov x2, #1
    bl dw_check_is_status
    cbnz x0, 2f
    add x23, x23, #48
    sub x24, x24, #1
    cbnz x24, 1b
    b 3f
2:  ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, x22, #PG_SIZE
    mov x2, x22
    bl dw_open_for_rows
    cbnz x0, 8f
3:  mov x0, x19
    bl dw_report_has_blocked_cache_rebuild
    cbz x0, 7f
    mov x0, x21
    ADDR x1, dw_fm_blk_st
    bl dw_filter_allows
    cbz x0, 7f
    mov x0, x20
    mov x1, x22
    bl dw_cache_built
    cbz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Local repair: blocked cache rebuild (repair_recoverable_db_state) ----
// dw_repair_blocked_cache(x0=REPAIR_SESS* sess, x1=DW_PREP* prep, x2=EARLY_ST* es)
dw_repair_blocked_cache:
    sub sp, sp, #624
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]   fam DVEC (STR[])
    // [sp, #88..95]   started_ns
    // [sp, #96..111]  k STR ("blocked_cache_state")
    // [sp, #112..127] v STR ("stale")
    // [sp, #128..191] CHANGE (64B)
    // [sp, #192..319] PAGER (128B)
    // [sp, #320..575] DB (256B)
    // [sp, #576..583] pre_arr ptr
    mov x19, x0                     // sess
    mov x20, x1                     // prep
    mov x21, x2                     // es

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    cbz x0, 99f

    add x0, x20, #(DWP_SU + SU_DB)
    add x1, sp, #64
    bl dw_collect_family_paths
    ldp x22, x23, [sp, #(64 + WV_PTR)] // fam_ptr, fam_n
    mov x9, #LP_SIZE
    mul x0, x23, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #576]              // pre_arr

    mov x0, x19
    ADDR x1, dw_fx_rec_db
    bl dw_session_set_fixer
    mov x0, x19
    mov x1, x22
    mov x2, x23
    ldr x3, [sp, #576]
    add x4, sp, #88
    bl dw_record_legacy_begin
    cbnz x0, 99f                    // 1 = dry-run or <0 error -> skip mutation!

    mov x0, x20
    add x1, sp, #192
    bl dw_cache_built
    cbz x0, 50f
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 50f
    mov x9, #1
    str x9, [x21, #ES_LOC_BLK]

50: mov x0, x19
    ldr x1, [sp, #576]
    mov x2, x23
    ldr x3, [sp, #88]
    mov x4, #0
    bl dw_record_legacy_finish

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #624
    ret

// ---- Local repair: partial indexes REINDEX (repair_partial_indexes) ----
dw_repair_partial_indexes:
    sub sp, sp, #576
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]   fam DVEC
    // [sp, #88..95]   started_ns
    // [sp, #96..111]  mapped STR
    // [sp, #112..119] DDB*
    // [sp, #120..127] pre_arr
    // [sp, #128..255] PAGER (128B)
    // [sp, #256..511] DB (256B)
    mov x19, x0                     // sess
    mov x20, x1                     // prep
    mov x21, x2                     // es

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    cbz x0, 99f

    add x0, x20, #(DWP_SU + SU_DB)
    add x1, sp, #64
    bl dw_collect_family_paths
    ldp x22, x23, [sp, #(64 + WV_PTR)]
    mov x9, #LP_SIZE
    mul x0, x23, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #120]

    mov x0, x19
    ADDR x1, dw_fx_reidx
    bl dw_session_set_fixer
    mov x0, x19
    mov x1, x22
    mov x2, x23
    ldr x3, [sp, #120]
    add x4, sp, #88
    bl dw_record_legacy_begin
    cbnz x0, 99f

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #112
    bl SYM(ddb_open_walk)
    ldr x24, [sp, #112]
    cbz x24, 50f
    ldr w9, [x24, #DDB_EFF_UVER]
    cmp w9, #19
    b.ne 50f
    ldr x0, [x20, #(DWP_SU + SU_DB)]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 50f
    ldp x9, x10, [sp, #96]
    cmp x10, #100
    b.lo 50f
    ldr w3, [x9, #24]
    rev w3, w3
    mov x0, x24
    add x1, sp, #128
    add x2, sp, #256
    mov x4, #0                      // all 55 canonical indexes
    bl dw_reindex_build_db
    cbnz x0, 50f
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #128
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 50f
    mov x9, #1
    str x9, [x21, #ES_LOC_REIDX]

50: mov x0, x19
    ldr x1, [sp, #120]
    mov x2, x23
    ldr x3, [sp, #88]
    mov x4, #0
    bl dw_record_legacy_finish

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #576
    ret

// ---- Preflight JSONL authority validator ----
// dw_preflight_jsonl_authority(x0=STR* jsonl_bytes, x1=STR* err_msg_out) -> 0 ok, 1 unsafe (*err_msg_out filled)
dw_preflight_jsonl_authority:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  SBUF1 (full err msg)
    // [sp, #120..143] SBUF2 (preview)
    // [sp, #144..159] line STR
    // [sp, #160..183] JSONV (24B)
    // [sp, #184..215] JSONV_ERR (32B)
    // [sp, #216..239] seen_ids DVEC (STR[])
    // [sp, #240..255] tmp STR
    // [sp, #256..263] err_msg_out
    // [sp, #264..271] count (conflicts or invalid)
    // [sp, #272..279] preview_cnt
    ldp x19, x20, [x0]              // p, n
    str x1, [sp, #256]

    // Pass 1: merge conflict markers (<<<<<<<, =======, >>>>>>>)
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    stp xzr, xzr, [sp, #264]        // count=0, preview_cnt=0
    mov x21, #0                     // i
    mov x22, #1                     // line_no
1:  cmp x21, x20
    b.hs 10f
    mov x23, x21
2:  cmp x21, x20
    b.hs 3f
    ldrb w9, [x19, x21]
    cmp w9, #10
    b.eq 3f
    add x21, x21, #1
    b 2b
3:  sub x24, x21, x23               // len
    add x25, x19, x23               // start
    cmp x24, #7
    b.lo 8f
    mov x0, x25
    ADDR x1, dw_s_cm_start
    mov x2, #7
    bl SYM(k_equal)
    cbnz x0, 4f
    mov x0, x25
    ADDR x1, dw_s_cm_sep
    mov x2, #7
    bl SYM(k_equal)
    cbnz x0, 5f
    mov x0, x25
    ADDR x1, dw_s_cm_end
    mov x2, #7
    bl SYM(k_equal)
    cbz x0, 8f
    ADDR x26, dw_s_cm_t_end
    mov x27, #1
    b 6f
4:  ADDR x26, dw_s_cm_t_start
    mov x27, #1
    b 6f
5:  ADDR x26, dw_s_cm_t_sep
    mov x27, #0
6:  ldr x9, [sp, #264]
    add x9, x9, #1
    str x9, [sp, #264]
    ldr x10, [sp, #272]
    cmp x10, #3
    b.hs 8f
    add x11, x10, #1
    str x11, [sp, #272]
    cbz x10, 61f
    add x0, sp, #120
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
61: add x0, sp, #120
    ADDR x1, dw_s_line_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x26
    bl SYM(doc_sb_put_c)
    cbz x27, 8f
    add x9, x25, #7
    sub x10, x24, #7
    stp x9, x10, [sp, #144]
    add x0, sp, #144
    bl SYM(text_trim)
    add x0, sp, #120
    ADDR x1, dw_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov w1, #')'
    bl SYM(doc_sb_byte)
8:  add x22, x22, #1
    cmp x21, x20
    b.hs 10f
    add x21, x21, #1
    b 1b

10: ldr x9, [sp, #264]
    cbz x9, 20f
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, dw_s_auth_cm1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [sp, #264]
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, dw_s_auth_cm2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #(120 + WV_PTR)]
    bl SYM(doc_sb_put)
    ldr x9, [sp, #264]
    ldr x10, [sp, #272]
    cmp x9, x10
    b.ls 11f
    add x0, sp, #96
    ADDR x1, dw_s_sp_dots
    bl SYM(doc_sb_put_c)
11: add x0, sp, #96
    ADDR x1, dw_s_auth_cm3
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [sp, #256]
    bl dw_sb_to_str
    mov x0, #1
    b 99f

20: // Pass 2: every line, as br's validate_jsonl_snapshot_issue_records looks at it
    mov x0, #SG_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    stp x19, x20, [sp, #144]
    add x0, sp, #144
    mov x1, x25
    mov x2, #JC_RECORDS
    bl SYM(jsonl_check)
    cbz x0, 80f
    cmp x0, #1
    b.eq 21f
    mov x0, #NOT_MINE
    b 99f
21: add x0, sp, #120
    mov x1, #384
    bl SYM(doc_sb_init)
    ldp x24, x23, [x25, #SG_REJECTED]
    str x23, [sp, #264]             // all of them
    mov x9, #10
    cmp x23, x9
    csel x23, x23, x9, ls
    str x23, [sp, #272]             // those that are named
    mov x22, #0
22: cmp x22, x23
    b.hs 40f
    cbz x22, 23f
    add x0, sp, #120
    ADDR x1, dw_s_semi_sp
    bl SYM(doc_sb_put_c)
23: add x0, sp, #120
    ADDR x1, dw_s_line_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldr x1, [x24, #SGR_LINE]
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x24, #SGR_ERROR]
    bl SYM(doc_sb_put)
    add x24, x24, #SGR_SIZE
    add x22, x22, #1
    b 22b

40: ldr x9, [sp, #264]
    cbz x9, 80f
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, dw_s_auth_inv1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [sp, #264]
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, dw_s_auth_inv2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #(120 + WV_PTR)]
    bl SYM(doc_sb_put)
    ldr x9, [sp, #264]
    ldr x10, [sp, #272]
    cmp x9, x10
    b.ls 41f
    add x0, sp, #96
    ADDR x1, dw_s_sp_dots
    bl SYM(doc_sb_put_c)
41: add x0, sp, #96
    ADDR x1, dw_s_auth_inv3
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldr x1, [sp, #256]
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
    add sp, sp, #304
    ret

// ---- Audit & Message builders for EARLY_ST ----
// dw_es_any_early(x0=EARLY_ST* es) -> 1 or 0
dw_es_any_early:
    mov x9, #0
    mov x10, #0
1:  cmp x10, #168
    b.hs 2f
    ldr x11, [x0, x10]
    orr x9, x9, x11
    add x10, x10, #8
    b 1b
2:  cmp x9, #0
    cset x0, ne
    ret

// dw_es_any_local(x0=EARLY_ST* es) -> 1 or 0
dw_es_any_local:
    ldr x9, [x0, #ES_LOC_BLK]
    ldr x10, [x0, #ES_LOC_REIDX]
    orr x9, x9, x10
    ldr x10, [x0, #ES_LOC_VAC]
    orr x9, x9, x10
    ldr x10, [x0, #ES_LOC_Q_LEN]
    orr x9, x9, x10
    cmp x9, #0
    cset x0, ne
    ret

// dw_es_collect_actions(x0=EARLY_ST* es, x1=DVEC* out_strs)
dw_es_collect_actions:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // es
    mov x20, x1                     // out DVEC*
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]

    ADDR x21, dw_es_act_tbl
1:  ldr x9, [x21, #0]               // offset (or -1 sentinel)
    tbnz x9, #63, 9f
    ldr x10, [x19, x9]              // value
    ldr x11, [x21, #8]              // match_val (0 = any nonzero, 1 or 2 = exact)
    cbz x10, 2f
    cbz x11, 15f
    cmp x10, x11
    b.ne 2f
15: ldr x22, [x21, #16]             // cstr
    mov x0, x22
    bl dw_c_len
    mov x23, x0
    mov x0, x20
    mov x1, #16
    bl dw_vec_push
    stp x22, x23, [x0]
2:  add x21, x21, #24
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_es_build_outcome_msg(x0=EARLY_ST* es, x1=include_local, x2=incomplete_cstr_or_0, x3=STR* out)
dw_es_build_outcome_msg:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]   msgs DVEC (STR[])
    // [sp, #88..111]  loc_parts DVEC (STR[])
    // [sp, #112..135] SBUF
    mov x19, x0                     // es
    mov x20, x1                     // include_local
    mov x21, x2                     // incomplete_cstr_or_0
    mov x22, x3                     // out STR*
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]

    // Early messages
    ADDR x23, dw_es_msg_tbl
1:  ldr x9, [x23, #0]
    tbnz x9, #63, 10f
    ldr x10, [x19, x9]
    ldr x11, [x23, #8]
    cbz x10, 2f
    cbz x11, 15f
    cmp x10, x11
    b.ne 2f
15: ldr x24, [x23, #16]
    add x0, sp, #64
    mov x1, #16
    bl dw_vec_push
    str x24, [x0, #0]
    str x0, [sp, #136]
    mov x0, x24
    bl dw_c_len
    ldr x9, [sp, #136]
    str x0, [x9, #8]
2:  add x23, x23, #24
    b 1b

10: cbz x20, 30f
    mov x0, x19
    bl dw_es_any_local
    cbz x0, 20f
    // Build local_repair_message: "Repair complete: <parts joined by '; '>."
    stp xzr, xzr, [sp, #88]
    str xzr, [sp, #104]
    ldr x9, [x19, #ES_LOC_BLK]
    cbz x9, 11f
    add x0, sp, #88
    mov x1, #16
    bl dw_vec_push
    ADDR x9, dw_s_lrm_blk
    mov x10, #dw_s_lrm_blk_len
    stp x9, x10, [x0]
11: ldr x9, [x19, #ES_LOC_REIDX]
    cbz x9, 12f
    add x0, sp, #88
    mov x1, #16
    bl dw_vec_push
    ADDR x9, dw_s_lrm_reidx
    mov x10, #dw_s_lrm_reidx_len
    stp x9, x10, [x0]
12: add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_lrm_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #(88 + WV_PTR)]
    ADDR x3, dw_s_semi_sp
    bl SYM(doc_sb_join)
    add x0, sp, #112
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    mov x1, #16
    bl dw_vec_push
    mov x24, x0
    add x0, sp, #112
    mov x1, x24
    bl dw_sb_to_str
    b 30f

20: cbz x21, 30f
    mov x0, x21
    bl dw_c_len
    mov x24, x0
    add x0, sp, #64
    mov x1, #16
    bl dw_vec_push
    stp x21, x24, [x0]

30: ldp x23, x24, [sp, #(64 + WV_PTR)]
    cbnz x24, 31f
    ADDR x9, dw_s_noop_msg
    mov x10, #dw_s_noop_msg_len
    stp x9, x10, [x22]
    b 99f
31: add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    mov x1, x23
    mov x2, x24
    ADDR x3, dw_s_sp_one
    bl SYM(doc_sb_join)
    add x0, sp, #112
    mov x1, x22
    bl dw_sb_to_str
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_sb_put_local_repair_json(x0=SBUF* sb, x1=EARLY_ST* es)
dw_sb_put_local_repair_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, dw_s_lrj_1
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #ES_LOC_BLK]
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x9, #0
    csel x1, x1, x2, ne
    mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_s_lrj_2
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #ES_LOC_REIDX]
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x9, #0
    csel x1, x1, x2, ne
    mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_s_lrj_3
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #ES_LOC_VAC]
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x9, #0
    csel x1, x1, x2, ne
    mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_sb_put_recovery_audit_json(x0=SBUF* sb, x1=cstr phase, x2=cstr action, x3=cstr outcome, x4=EARLY_ST* es, x5=REB_RES* rbr_or_0, x6=STR* reason_or_0)
// Emits RecoveryAuditRecord JSON matching br's serde field order & skip_serializing_if.
dw_sb_put_recovery_audit_json:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..103] actions DVEC
    mov x19, x0                     // sb
    mov x20, x1                     // phase
    mov x21, x2                     // action
    mov x22, x3                     // outcome
    mov x23, x4                     // es
    mov x24, x5                     // rbr_or_0
    mov x25, x6                     // reason_or_0

    mov x0, x19
    ADDR x1, dw_s_raj_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_jstr_c)
    mov x0, x19
    ADDR x1, dw_s_raj_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x21
    bl SYM(doc_sb_jstr_c)
    mov x0, x19
    ADDR x1, dw_s_raj_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_jstr_c)

    cbz x25, 1f
    ldr x9, [x25]
    cbz x9, 1f
    mov x0, x19
    ADDR x1, dw_s_raj_rsn
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x25]
    bl SYM(doc_sb_jstr)

1:  // Collect early actions (+ local actions if action == "local_repair")
    mov x0, x23
    add x1, sp, #80
    bl dw_es_collect_actions
    mov x0, x21
    ADDR x1, dw_s_act_local
    bl SYM(c_equal)
    cbz x0, 3f
    ldr x9, [x23, #ES_LOC_BLK]
    cbz x9, 2f
    add x0, sp, #80
    mov x1, #16
    bl dw_vec_push
    ADDR x9, dw_s_la_blk
    mov x10, #dw_s_la_blk_len
    stp x9, x10, [x0]
2:  ldr x9, [x23, #ES_LOC_REIDX]
    cbz x9, 3f
    add x0, sp, #80
    mov x1, #16
    bl dw_vec_push
    ADDR x9, dw_s_la_reidx
    mov x10, #dw_s_la_reidx_len
    stp x9, x10, [x0]

3:  ldp x1, x2, [sp, #(80 + WV_PTR)]
    cbz x2, 4f
    mov x0, x19
    ADDR x1, dw_s_raj_acts
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [sp, #(80 + WV_PTR)]
    bl SYM(doc_sb_jstr_arr)

4:  cbz x24, 9f
    ldp x1, x2, [x24, #RBR_VBAK_PTR]
    cbz x2, 5f
    mov x0, x19
    ADDR x1, dw_s_raj_vbak
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x24, #RBR_VBAK_PTR]
    bl SYM(doc_sb_jraw_arr)
5:  mov x0, x19
    ADDR x1, dw_s_raj_imp
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x24, #RBR_IMPORTED]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_raj_skp
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x24, #RBR_SKIPPED]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_raj_fk
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x24, #RBR_FK_CLEAN]
    bl SYM(doc_sb_u64)

9:  mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// dw_check_fails(x0 = const CHECK *, x1 = const IMPORT_KEPT *) -> 1: behind a rebuild this finding counts against it. 0: it is Ok, or one that a rebuild
// always leaves or can't change (is_benign_post_rebuild_finding, is_preserved_dirty_count_divergence)
dw_check_fails:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #CHK_STATUS]
    cbz x9, 8f
    cmp x9, #1
    b.ne 7f                         // an error
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_rec_art
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_rust_log
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_path_dup
    bl dw_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_s_kd_name
    bl dw_str_eq_c
    cbz x0, 4f
    mov x0, x19
    mov x1, x20
    bl dw_only_kept_differ
    cbnz x0, 8f
    b 7f
4:  ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_sync_meta
    bl dw_str_eq_c
    cbz x0, 7f
    ldp x0, x1, [x19, #CHK_DET_P]
    cbz x0, 7f
    ADDR x2, dw_s_pexp_true
    bl dw_str_contains_c
    cbz x0, 7f
    ldp x0, x1, [x19, #CHK_DET_P]
    ADDR x2, dw_s_pimp_false
    bl dw_str_contains_c
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_jsonl_rebuild_db_verified(x0=REPAIR_RPT* post, x1 = const IMPORT_KEPT *) -> 1 or 0
dw_jsonl_rebuild_db_verified:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x1, [sp, #32]
    ldp x19, x20, [x0, #RR_CHECKS_PTR]
    ldr x9, [x0, #RR_OK]
    ADDR x10, SYM(g_repair_unkept)
    ldr x10, [x10, #16]
    orr x9, x9, x10
    cbz x9, 9f
1:  cbz x20, 8f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_lw_name
    bl dw_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [x19, #CHK_NAME_P]
    ADDR x2, dw_chk_nodb
    bl dw_str_eq_c
    cbnz x0, 9f
    mov x0, x19
    ldr x1, [sp, #32]
    bl dw_check_fails
    cbnz x0, 9f
2:  add x19, x19, #CHK_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_failed_marker(x0 = REPAIR_SESS *, x1 = const DW_PREP *, x2 = const REB_RES *, x3 = const REPAIR_RPT *: the report behind the rebuild, x4 = STR *out)
// -> 0: `.br_recovery/NAME.STAMP.verification-failed.json` says what the rebuild did and which checks failed, and out is its name. The next repair looks
// for it, and doesn't build the database anew once more. 1: it couldn't be written, and out is br's sentence for that
#define MK_FRAME 208
dw_failed_marker:
    sub sp, sp, #MK_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #72..87] a date, [sp, #88..103] STR, [sp, #104..127] SBUF, [sp, #128..159] the stamp's 25 bytes, [sp, #160..175] STR: the file's name
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x0, sp, #72
    bl SYM(sys_clock)
    ldr x9, [sp, #80]
    str w9, [sp, #80]
    str wzr, [sp, #84]
    add x0, sp, #72
    add x1, sp, #128
    bl SYM(stamp_text)
    add x0, x20, #(DWP_SU + SU_DIR)
    add x1, x20, #(DWP_SU + SU_DB)
    add x2, sp, #88
    bl dw_recovery_dir_for_db
    add x0, sp, #104
    mov x1, #320
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov w1, #SEP
    bl SYM(doc_sb_byte)
    add x0, sp, #104
    ldp x1, x2, [x20, #DWP_DBNAME]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #104
    add x1, sp, #128
    mov x2, #25
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, dw_s_ver_fail_suf
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    add x1, sp, #160
    bl dw_sb_to_str

    add x0, sp, #104
    mov x1, #4096
    bl SYM(doc_sb_init)
    mov x0, x22
    ldr x1, [x21, #RBR_KEPT]
    bl dw_jsonl_rebuild_db_verified
    mov x24, x0
    mov x0, #1
    mov x1, x21
    bl dw_verified
    ADDR x1, dw_s_mk_1
    ADDR x9, dw_s_mk_1t
    ADDR x10, dw_s_mk_1f
    cmp x24, #0
    csel x9, x9, x10, ne
    cmp x0, #0
    csel x1, x1, x9, ne
    add x0, sp, #104
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    bl SYM(sys_clock)
    ldr x9, [sp, #80]
    str w9, [sp, #80]
    str wzr, [sp, #84]
    add x0, sp, #72
    add x1, sp, #88
    bl SYM(date_format_chrono)
    add x0, sp, #104
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jstr)
    add x0, sp, #104
    ADDR x1, dw_s_mk_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [x20, #(DWP_SU + SU_DB)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #104
    ADDR x1, dw_s_rbj_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x21, #RBR_IMPORTED]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_rbj_8
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x21, #RBR_SKIPPED]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, dw_s_rbj_9
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x21, #RBR_FK_CLEAN]
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    mov x1, x21
    ADDR x2, dw_s_kj_5m
    bl dw_kept_json
    add x0, sp, #104
    ADDR x1, dw_s_mk_3
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [x22, #RR_JSON_P]   // the report's own word
    cbz x0, 1f
    ADDR x2, dw_s_mk_wh
    bl dw_behind
1:  cbnz x0, 2f
    add x0, sp, #104
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 4f
2:  mov x24, x0                     // behind the first quote: a word of small letters
    add x0, sp, #104
    mov w1, #'"'
    bl SYM(doc_sb_byte)
3:  ldrb w25, [x24], #1
    add x0, sp, #104
    mov w1, w25
    bl SYM(doc_sb_byte)
    cmp w25, #'"'
    b.ne 3b
4:  add x0, sp, #104
    ADDR x1, dw_s_mk_4
    bl SYM(doc_sb_put_c)
    ldp x24, x25, [x22, #RR_CHECKS_PTR]
    mov x22, #0                     // how many failed
5:  cbz x25, 7f
    mov x0, x24
    ldr x1, [x21, #RBR_KEPT]
    bl dw_check_fails
    cbz x0, 6f
    cbz x22, 51f
    add x0, sp, #104
    mov w1, #','
    bl SYM(doc_sb_byte)
51: add x22, x22, #1
    add x0, sp, #104
    mov x1, x24
    bl SYM(doc_put_check)
6:  add x24, x24, #CHK_SIZE
    sub x25, x25, #1
    b 5b
7:  add x0, sp, #104
    ADDR x1, dw_s_mk_5
    bl SYM(doc_sb_put_c)
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #(104 + WV_PTR)]
    bl SYM(json_pretty)
    mov x0, x24
    add x1, sp, #88
    bl SYM(out_taken)
    mov x0, x19
    ADDR x1, dw_fx_reb_mark
    bl dw_session_set_fixer
    mov x0, x19
    add x1, sp, #160
    mov x2, #MUT_WRITE
    ldp x3, x4, [sp, #88]
    bl dw_mutate_file
    cbnz x0, 8f
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x23]
    b 9f
8:  add x1, sp, #88
    bl SYM(error_os)
    add x0, sp, #104
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, dw_s_mk_bad1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, dw_s_mk_bad2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x23
    bl dw_sb_to_str
    mov x0, #1
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #MK_FRAME
    ret

// dw_verified(x0 = 1 if the new database passed its checks, x1 = const REB_RES *) -> 1 if it did, and everything came along
.p2align 2
dw_verified:
    ldr x9, [x1, #RBR_DIRTY_W_LEN]
    ldr x10, [x1, #RBR_HIST_W_LEN]
    orr x9, x9, x10
    cmp x9, #0
    csel x0, x0, xzr, eq
    ret

// dw_fail_words(x0 = const STR *: from dw_failed_marker, x1 = 1 if it couldn't be written, x2 = STR *out, x3 = 1 if the database passed, and something didn't come along): why the
// repair doesn't count as done
dw_fail_words:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40..63] SBUF
    mov x19, x0
    mov x20, x1
    mov x21, x2
    str x3, [sp, #64]
    add x0, sp, #40
    mov x1, #512
    bl SYM(doc_sb_init)
    ldr x9, [sp, #64]
    ADDR x1, dw_s_txt_rec_fail
    ADDR x10, dw_s_txt_rec_lost
    ADDR x11, dw_s_txt_rec_both
    ADDR x12, SYM(g_repair_unkept)
    ldr x12, [x12, #16]
    cmp x12, #0
    csel x1, x1, x11, eq
    cmp x9, #0
    csel x1, x1, x10, eq
    add x0, sp, #40
    bl SYM(doc_sb_put_c)
    cbnz x20, 1f
    add x0, sp, #40
    ADDR x1, dw_s_txt_mark1
    bl SYM(doc_sb_put_c)
1:  add x0, sp, #40
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    cbnz x20, 2f
    add x0, sp, #40
    mov w1, #'\''
    bl SYM(doc_sb_byte)
2:  add x0, sp, #40
    mov x1, x21
    bl dw_sb_to_str
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- JSONL rebuild core ----
// dw_only_here(x0 = const DW_PREP *prep) -> 1: the database that a rebuild would replace holds rows that no issues.jsonl has (unsaved changes, deleted issues,
// history), or can't be read; 0: there is none, or nothing of that kind in it
dw_only_here:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] DDB*; [sp, #64..79] a text
    ldr x9, [x0, #DWP_DB_EXISTS]
    cbz x9, 9f
    str xzr, [sp, #48]
    ldr x0, [x0, #(DWP_SU + SU_DB)]
    add x1, sp, #48
    bl dw_walk_old
    cbnz x0, 8f
    ldr x19, [sp, #48]
    cbz x19, 8f
    ldr x9, [x19, #DDB_HURT]
    cbnz x9, 8f
    ADDR x20, dw_only_tables
1:  ldr x21, [x20], #8
    cbz x21, 3f
    mov x0, x21
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x21
    bl dw_find_ddb_table
    cbz x0, 1b
    ldr x9, [x0, #DTBL_NROWS]
    cbz x9, 1b
    b 8f
3:  mov x0, x19
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 9f
    ldp x21, x22, [x0, #DTBL_ROWS]
4:  cbz x22, 9f
    ldr x0, [x21, #DROW_VALS]
    ldr x1, [x21, #DROW_NCOLS]
    mov x2, #7                      // status
    add x3, sp, #64
    bl dw_val_text
    cbz x0, 5f
    ldp x0, x1, [sp, #64]
    ADDR x2, dw_s_tombstone
    bl dw_str_eq_c
    cbnz x0, 8f
5:  add x21, x21, #DROW_SIZE
    sub x22, x22, #1
    b 4b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_build_kept(x0 = const DW_PREP *, x1 = const STR *: the name of issues.jsonl, x2 = const STR *: its bytes, x3 = PAGER *, x4 = DB *) -> IMPORT_KEPT *, or 0: that is
// nothing for this port. The new database, in memory: the file's issues, and what stands only in the old one. Nothing is written
dw_build_kept:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] now, [sp, #80..95] the prefix, [sp, #96..103] DDB *
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x0, #(IMA_SIZE + IK_SIZE)
    bl SYM(arena_alloc)
    mov x24, x0
    mov x0, #SU_SIZE                // the settings as they are now: a repair may have changed config.yaml
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    ldr x1, [x19, #(DWP_SU + SU_DIR)]
    bl SYM(setup_settings_of)
    cbnz x0, 8f
    bl SYM(setup_prefix_unusable)   // `br` stops in the middle of it there
    cbnz x0, 8f
    ldr x0, [sp, #96]
    add x0, x0, #SU_PREFIX
    ldr x1, [x19, #(DWP_SU + SU_DIR)]
    mov x2, x21
    add x3, sp, #80
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, 8f
    add x0, sp, #64
    bl dw_fill_now
    ldr x0, [x19, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    cbz x0, 2f
    str xzr, [sp, #96]
    ldr x0, [x19, #(DWP_SU + SU_DB)]
    add x1, sp, #96
    bl dw_walk_old
    cbnz x0, 8f
    ldr x9, [sp, #96]
    ADDR x10, SYM(g_lost_ddb)
    str x9, [x10]
    cbz x9, 8f
    ldr x10, [x9, #DDB_HURT]
    cbz x10, 1f
    mov x0, x9
    bl dw_hurt_shut
    cbnz x0, 2f                     // br can't open it: only the file's issues
    ldr x9, [sp, #96]
    ADDR x10, SYM(g_unread_ddb)
    str x9, [x10]
    ADDR x10, SYM(g_unread_root)
    ldr x11, [x9, #DDB_HURT_ROOT]
    ldr x12, [x9, #DDB_HURT_INDEX]
    cmp x12, #0
    csel x11, x11, xzr, eq
    str x11, [x10]
1:  ldr x9, [sp, #96]
    str x9, [x24, #IMA_OLD_DB]
    str x21, [x24, #IMA_JSONL]
    str x20, [x24, #IMA_JSONL_PATH]
    add x9, sp, #64
    str x9, [x24, #IMA_NOW]
    add x9, sp, #80
    str x9, [x24, #IMA_PREFIX]
    str x22, [x24, #IMA_PAGER_OUT]
    str x23, [x24, #IMA_DB_OUT]
    add x9, x24, #IMA_SIZE
    str x9, [x24, #IMA_RES_OUT]
    add x9, x19, #DWP_SU
    str x9, [x24, #IMA_SETUP]
    mov x0, x24
    bl SYM(import_build_kept)
    ADDR x10, SYM(g_unread_root)
    str xzr, [x10]
    cbz x0, 9f
    mov x0, x19                     // it is refused for something that isn't read. If nothing is to be kept, that is no matter
    bl dw_only_here
    cbnz x0, 8f
    add x0, x24, #IMA_SIZE
    mov x1, #IK_SIZE
    bl dw_memzero
2:  mov x0, x21
    add x1, sp, #64
    add x2, sp, #80
    mov x3, x20
    mov x4, x22
    mov x5, x23
    add x6, x24, #IMA_SIZE
    bl SYM(import_build_fresh)
    cbz x0, 9f
8:  mov x0, #0
    b 99f
9:  add x0, x24, #IMA_SIZE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// dw_note_backups(x0 = REB_RES *): the files that went to .br_recovery, each as br's report has it
dw_note_backups:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] the bytes, [sp, #64..87] SBUF, [sp, #88..119] sha256, [sp, #120..159] free
    mov x19, x0
    mov x20, #0
1:  mov x0, x20
    bl SYM(commit_kept)
    cbz x0, 2f
    mov x21, x0
    ldr x0, [x21, #KEPT_TO]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 2f
    add x0, sp, #64
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, dw_s_bak_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #KEPT_FROM]
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #64
    ADDR x1, dw_s_bak_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #KEPT_TO]
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #64
    ADDR x1, dw_s_bak_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [sp, #56]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_s_bak_4
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #48]
    add x2, sp, #88
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, sp, #88
    mov x1, x22
    bl SYM(hex32)
    add x0, sp, #64
    mov x1, x22
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, dw_s_bak_5
    bl SYM(doc_sb_put_c)
    add x0, x19, #RBR_VBAK_PTR
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #(64 + WV_PTR)]
    stp x9, x10, [x0]
2:  add x20, x20, #1
    cmp x20, #9
    b.lo 1b
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// dw_kept_json(x0 = SBUF *, x1 = const REB_RES *, x2 = the two empty lists of warnings, in the reader's order): the fields from `preserved_tombstones`
// to `verified_backups`
dw_kept_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x2, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x20, #RBR_KEPT]
    ADDR x1, dw_s_kj_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x21, #IK_TOMBS]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_kj_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x21, #IK_NDIRTY]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_kj_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x21, #IK_DIRTY]
    bl SYM(doc_sb_jstr_arr)
    mov x0, x19
    ADDR x1, dw_s_kj_4
    bl SYM(doc_sb_put_c)
    add x22, x21, #IK_HIST
    ldr x23, [x21, #IK_NHIST]
    cbz x23, 3f
1:  mov x0, x19
    ADDR x1, dw_s_kj_t1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x22, #IKH_NAME]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_kj_t2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x22, #IKH_RESTORED]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_kj_t3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x22, #IKH_SKIPPED]
    bl SYM(doc_sb_u64)
    mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x22, x22, #IKH_SIZE
    sub x23, x23, #1
    cbz x23, 3f
    mov x0, x19
    mov w1, #','
    bl SYM(doc_sb_byte)
    b 1b
3:  mov x0, x19
    ldr x1, [sp, #56]
    bl SYM(doc_sb_put_c)
    add x21, x20, #RBR_HIST_W_PTR   // the reader's order
    add x22, x20, #RBR_DIRTY_W_PTR
    ADDR x23, dw_s_kj_6
    ldr x9, [sp, #56]
    ADDR x10, dw_s_kj_5
    cmp x9, x10
    b.eq 4f
    add x21, x20, #RBR_DIRTY_W_PTR
    add x22, x20, #RBR_HIST_W_PTR
    ADDR x23, dw_s_kj_6m
4:  mov x0, x19
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr_arr)
    mov x0, x19
    mov x1, x23
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x22]
    bl SYM(doc_sb_jstr_arr)
    mov x0, x19
    ADDR x1, dw_s_raj_vbak
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #RBR_VBAK_PTR]
    bl SYM(doc_sb_jraw_arr)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_kept_text(x0 = const REB_RES *, x1 = 1 if br is quiet): the lines behind "Database reconstruction complete"
dw_kept_text:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] SBUF
    ldr x19, [x0, #RBR_KEPT]
    mov x20, x1
    ldr x9, [x19, #IK_NDIRTY]
    cbz x9, 1f
    add x0, sp, #48
    mov x1, #160
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_kt_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldr x1, [x19, #IK_NDIRTY]
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_kt_2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(48 + WV_PTR)]
    mov x2, #0
    mov x3, x20
    bl dw_info_str
1:  ldr x22, [x19, #IK_NHIST]
    cbz x22, 9f
    add x21, x19, #IK_HIST
    add x0, sp, #48
    mov x1, #320
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_kt_3
    bl SYM(doc_sb_put_c)
2:  add x0, sp, #48
    ldr x1, [x21, #IKH_RESTORED]
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    mov w1, #' '
    bl SYM(doc_sb_byte)
    add x0, sp, #48
    ldp x1, x2, [x21, #IKH_NAME]
    bl SYM(doc_sb_put)
    ldr x9, [x21, #IKH_SKIPPED]
    cbz x9, 3f
    add x0, sp, #48
    ADDR x1, dw_s_kt_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldr x1, [x21, #IKH_SKIPPED]
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_s_kt_5
    bl SYM(doc_sb_put_c)
3:  add x21, x21, #IKH_SIZE
    sub x22, x22, #1
    cbz x22, 4f
    add x0, sp, #48
    ADDR x1, dw_s_kt_6
    bl SYM(doc_sb_put_c)
    b 2b
4:  ldp x0, x1, [sp, #(48 + WV_PTR)]
    mov x2, #0
    mov x3, x20
    bl dw_info_str
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_behind(x0 = p, x1 = n, x2 = a text) -> where the first such text ends, or 0
dw_behind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    mov x0, x2
    bl dw_c_len
    mov x22, x0
1:  add x9, x19, x22
    cmp x9, x20
    b.hi 8f
    mov x10, #0
2:  cmp x10, x22
    b.hs 7f
    ldrb w11, [x19, x10]
    ldrb w12, [x21, x10]
    add x10, x10, #1
    cmp w11, w12
    b.eq 2b
    add x19, x19, #1
    b 1b
7:  add x0, x19, x22
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_only_kept_differ(x0 = const CHECK *, x1 = const IMPORT_KEPT *) -> 1: `counts.db_vs_jsonl` names no other issue than unsaved ones that came along
// (is_preserved_dirty_count_divergence in br's doctor.rs)
dw_only_kept_differ:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ldp x19, x20, [x0, #CHK_DET_P]
    mov x21, x1
    cbz x19, 8f
    ldr x9, [x21, #IK_NDIRTY]
    cbz x9, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, dw_s_kd_1
    bl dw_behind
    cbz x0, 8f
    add x20, x19, x20               // the end
    mov x0, x19
    sub x1, x20, x19
    ADDR x2, dw_s_kd_2
    bl dw_behind
    cbz x0, 8f
    mov x22, #0                     // how many the database has alone
1:  cmp x0, x20
    b.hs 8f
    ldrb w9, [x0], #1
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 2f
    mov x10, #10
    mul x22, x22, x10
    add x22, x22, x9
    b 1b
2:  mov x0, x19
    sub x1, x20, x19
    ADDR x2, dw_s_kd_3
    bl dw_behind
    cbz x0, 8f
    mov x23, x0
3:  cmp x23, x20                    // each of them, "ID", with a comma between
    b.hs 8f
    ldrb w9, [x23], #1
    cmp w9, #']'
    b.eq 7f
    cmp w9, #','
    b.eq 3b
    cmp w9, #'"'
    b.ne 8f
    mov x24, x23
4:  cmp x23, x20
    b.hs 8f
    ldrb w9, [x23], #1
    cmp w9, #'\\'
    b.eq 8f
    cmp w9, #'"'
    b.ne 4b
    cbz x22, 8f
    sub x22, x22, #1
    sub x9, x23, x24
    sub x9, x9, #1
    str x9, [sp, #72]
    mov x25, #0
5:  ldp x9, x10, [x21, #IK_DIRTY]
    cmp x25, x10
    b.hs 8f
    add x9, x9, x25, lsl #4
    add x25, x25, #1
    ldp x0, x2, [x9]
    ldr x10, [sp, #72]
    cmp x2, x10
    b.ne 5b
    mov x1, x24
    bl SYM(k_equal)
    cbz x0, 5b
    b 3b
7:  cmp x22, #0                     // the list isn't cut off
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_lock_words(x0 = what hold_take has returned, x1 = STR *out): why the rebuild didn't get the lock of issues.jsonl, out of error_words
//   x19 the status  x20 out  [sp, #32] SBUF  [sp, #56] STR
.p2align 2
dw_lock_words:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, dw_s_reb_lock_err
    mov x10, #dw_s_reb_lock_err_len
    stp x9, x10, [x20]
    tbnz x19, #63, 9f               // it has no words
    add x0, sp, #56
    bl SYM(error_words)
    add x0, sp, #32
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, dw_s_imp_failed
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [sp, #56]
    bl SYM(doc_sb_put)
    ADDR x1, dw_s_src_tail
    ADDR x9, dw_s_lock_tail
    cmp x19, #2                     // it took too long
    csel x1, x9, x1, eq
    add x0, sp, #32
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    mov x1, x20
    bl dw_sb_to_str
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_source_words(x0 = -errno, x1 = const STR *path of the JSONL file, x2 = STR *out): what br says when the rebuild can't open it
//   x19 -errno  x20 out  [sp, #32] SBUF  [sp, #56] STR, the path's description  [sp, #72] STR, the system's words
.p2align 2
dw_source_words:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    ldp x0, x1, [x1]
    add x2, sp, #56
    bl SYM(path_descriptor)
    add x0, sp, #32
    mov x1, #512
    bl SYM(doc_sb_init)
    cmn x19, #E_NOENT
    b.eq 2f
    add x0, sp, #32
    ADDR x1, dw_s_src_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [sp, #56]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)
    mov x0, x19
    add x1, sp, #72
    bl SYM(error_os)
    add x0, sp, #32
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_put)
    b 3f
2:  add x0, sp, #32
    ADDR x1, dw_s_src_gone1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [sp, #56]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    ADDR x1, dw_s_src_gone2
    bl SYM(doc_sb_put_c)
3:  add x0, sp, #32
    ADDR x1, dw_s_src_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    mov x1, x20
    bl dw_sb_to_str
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dw_repair_database_from_jsonl(x0=REPAIR_SESS* sess, x1=DW_PREP* prep, x2=STR* sel_jl, x3=REB_RES* res_out, x4=STR* err_out)
// Returns: 0 ok, 1 preflight/dry-run config error (*err_out), 2 generic rebuild error (*err_out)
dw_repair_database_from_jsonl:
    sub sp, sp, #816
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  jsonl_bytes STR
    // [sp, #112..127] now DATE (16B)
    // [sp, #128..143] prefix STR
    // [sp, #144..159] su_prefix STR (empty)
    // [sp, #160..183] fam DVEC (STR[])
    // [sp, #184..191] started_ns
    // [sp, #192..199] pre_arr
    // [sp, #200..207] existed_before
    // [sp, #208..287] IMPORT_RESULT (80B)
    // [sp, #288..415] PAGER (128B)
    // [sp, #416..671] DB (256B)
    // [sp, #672..799] HOLD jsonl (128B)
    mov x19, x0                     // sess
    mov x20, x1                     // prep
    mov x21, x2                     // sel_jl STR*
    mov x22, x3                     // res_out REB_RES*
    mov x23, x4                     // err_out STR*

    mov x0, x22
    mov x1, #RBR_SIZE
    bl dw_memzero

    add x0, x20, #DWP_SU            // nobody else writes the file from here on, and what this leaves stays with --dry-run, too
    mov x26, x0                     // --lock-timeout, else 30 s: br waits here, though not for the lock before it
    mov x0, #1
    bl SYM(error_quiet)             // the report before it stays
    mov x0, x26
    mov x1, #HOLD_JSONL
    add x2, sp, #672
    bl SYM(hold_take)
    mov x26, x0
    mov x0, #0
    bl SYM(error_quiet)
    cbz x26, 0f
    mov x0, x26
    mov x1, x23
    bl dw_lock_words
    mov x0, #2
    b 98f
0:
    // Read JSONL & run preflight authority check
    ldr x0, [x21]
    add x1, sp, #96
    bl SYM(file_map)
    cbz x0, 1f
    mov x1, x21
    mov x2, x23
    bl dw_source_words
    mov x0, #2
    b 99f

1:  add x0, sp, #96
    mov x1, x23
    bl dw_preflight_jsonl_authority
    cbz x0, 2f
    tbz x0, #63, 15f
    ADDR x9, dw_s_reb_unread        // dw_run_repair_live has asked the same before anything began
    mov x10, #dw_s_reb_unread_len
    stp x9, x10, [x23]
    mov x0, #2
    b 99f
15: mov x0, #1
    b 99f

2:  // Collect family paths & begin legacy_op ("doctor.jsonl_rebuild")
    add x0, x20, #(DWP_SU + SU_DB)
    add x1, sp, #160
    bl dw_collect_family_paths
    ldp x24, x25, [sp, #(160 + WV_PTR)]
    mov x9, #LP_SIZE
    mul x0, x25, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #192]

    mov x0, x19
    ADDR x1, dw_fx_jl_reb
    bl dw_session_set_fixer
    mov x0, x19
    mov x1, x24
    mov x2, x25
    ldr x3, [sp, #192]
    add x4, sp, #184
    bl dw_record_legacy_begin
    cmp x0, #2
    b.eq 91f
    cmp x0, #1
    b.ne 3f
    // Dry-run skipped JSONL rebuild!
    ADDR x9, dw_s_reb_dry_skip
    mov x10, #dw_s_reb_dry_skip_len
    stp x9, x10, [x23]
    mov x0, #1
    b 99f
3:  tbnz x0, #63, 92f

    ldr x0, [x20, #(DWP_SU + SU_DB)]
    bl dw_stat_is_reg
    str x0, [sp, #200]              // existed_before

    mov x0, x20
    mov x1, x21
    add x2, sp, #96                 // jsonl_bytes
    add x3, sp, #288                // PAGER*
    add x4, sp, #416                // DB*
    bl dw_build_kept
    cbnz x0, 41f
    mov w0, #2                      // it could be done before the locks were there: somebody has changed it since
    ADDR x1, dw_s_only_here
    mov x2, #dw_s_only_here_len
    bl SYM(write_all)
    mov w0, #97
    bl SYM(sys_exit)
41: str x0, [x22, #RBR_KEPT]

    // Commit atomically: KEEP_REBUILT if old DB existed, else 0
    ADDR x9, SYM(g_keep)
    ldr x10, [sp, #200]
    mov x11, #KEEP_REBUILT
    cmp x10, #0
    csel x10, x11, xzr, ne
    stp x10, xzr, [x9]

    add x0, sp, #288
    add x1, x20, #DWP_SU
    mov x2, #0
    bl SYM(pager_commit)
    mov x26, x0
    add x0, sp, #672
    bl SYM(hold_drop)
    cbnz x26, 86f

    // Record imported & skipped
    ldr x10, [x22, #RBR_KEPT]
    ldr x9, [x10, #IR_CREATED]
    str x9, [x22, #RBR_IMPORTED]
    ldr x9, [x10, #IR_ORPHANS]
    str x9, [x22, #RBR_FK_CLEAN]
    ldr x9, [x10, #IR_SKIPPED]
    str x9, [x22, #RBR_SKIPPED]
    ldp x0, x9, [x10, #IR_CREATED]
    add x0, x0, x9
    ldp x9, x11, [x10, #IR_SKIPPED]
    add x0, x0, x9
    add x0, x0, x11
    bl SYM(bars_repaired)
    mov x0, x22
    bl dw_note_backups

    mov x0, x19
    ldr x1, [sp, #192]
    mov x2, x25
    ldr x3, [sp, #184]
    mov x4, #0
    bl dw_record_legacy_finish
    mov x0, #0
    b 99f

86: mov x0, x26
    mov x1, x23
    bl SYM(error_os)
    mov x0, x19
    ldr x1, [sp, #192]
    mov x2, x25
    ldr x3, [sp, #184]
    mov x4, x23
    bl dw_record_legacy_finish
    mov x0, #2
    b 99f

91: ADDR x0, dw_s_imp_failed        // nothing there is changed
    add x1, sp, #160
    bl dw_sb_begin_c
    add x0, sp, #160
    ADDR x9, SYM(g_dw_refusal)
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    ADDR x1, dw_s_src_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, x23
    bl dw_sb_to_str
    mov x0, #2
    b 99f
92: mov x1, x23
    bl SYM(error_os)
    mov x0, #2
99: mov x26, x0
    add x0, sp, #672
    bl SYM(hold_drop)               // does nothing where it was dropped
    mov x0, x26
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #816
    ret

// dw_error_config_keep_stdout(x0=p, x1=n, x2=is_json) -> exit status
// The lines put out before the error stay before it (error_put resets CTX_OUT_LEN): also with JSON, where they can be notes on one terminal
dw_error_config_keep_stdout:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] saved_stdout STR
    mov x19, x0
    mov x20, x1
    mov x0, #0
    add x1, sp, #48
    bl SYM(out_taken)
    mov x0, x19
    mov x1, x20
    bl SYM(error_config)
    mov x22, x0
    ldr x9, [sp, #56]
    cbz x9, 2f
    ldp x19, x20, [sp, #48]
    mov x0, #0
    add x1, sp, #48
    bl SYM(out_taken)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    cbz x1, 2f
    bl SYM(out_bytes)
2:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_recollect_rpt(x0=rflags, x1=cli_db_or_0, x2=eng_ptr, x3=REPAIR_RPT* out) -> 0 or NOT_MINE
dw_recollect_rpt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x22
    mov x1, #RR_SIZE
    bl dw_memzero
    str x21, [x22, #RR_ENG_PTR]
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl SYM(doc_collect_repair_report)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_look_again(as dw_recollect_rpt): behind a repair. What can't be inspected then must not look like a tracker without files: nothing more is
// changed, and the program ends. Its locks end with it
dw_look_again:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl dw_recollect_rpt
    cbnz x0, 1f
    ldp x29, x30, [sp], #16
    ret
1:  mov w0, #2
    ADDR x1, dw_s_no_look
    mov x2, #dw_s_no_look_len
    bl SYM(write_all)
    mov w0, #97
    bl SYM(sys_exit)
2:  b 2b

// dw_jsonl_leaf_refused(x0 = DW_PREP *, x1 = STR *out) -> 1 with br's words if the rebuild can't take the JSONL's lock, because no plain file stands there; else 0
//   x19 out  [sp, #32] STR, why  [sp, #48] SBUF
.p2align 2
dw_jsonl_leaf_refused:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x0, x0, #DWP_SU
    add x1, sp, #32
    bl SYM(file_check_jsonl_lock_err)
    cbz x0, 9f
    add x0, sp, #48
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, dw_s_leaf_failed
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, dw_s_leaf_keep
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x19
    bl dw_sb_to_str
    mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_run_repair_live(x0=flags, x1=cli_db_or_0, x2=LINE* line, x3=DW_PREP* prep, x4=STR* repo_root) -> exit status or NOT_MINE
dw_run_repair_live:
    sub sp, sp, #1136
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..239]   initial REPAIR_RPT (144B)
    // [sp, #240..383]  post REPAIR_RPT (144B)
    // [sp, #384..511]  REPAIR_SESS (128B)
    // [sp, #512..639]  HOLD (128B)
    // [sp, #640..863]  EARLY_ST (224B)
    // [sp, #864..991]  REB_RES (128B)
    // [sp, #992..1015] SBUF (24B)
    // [sp, #1016..1039] DVEC tmp (24B)
    // [sp, #1040..1055] msg STR (16B)
    // [sp, #1056..1071] err STR (16B)
    // [sp, #1072..1079] rflags (u64)
    // [sp, #1080..1087] eng_ptr (u64)
    // [sp, #1088..1095] lock_timeout_ms (u64)
    // [sp, #1096..1103] has_blk (u64)
    // [sp, #1104..1111] has_pidx (u64)
    // [sp, #1112..1119] unsafe_auto_fix (u64)
    // [sp, #1120..1127] db_ver / exit_rc (u64)
    // [sp, #1128..1135] the modes of the engine's two files are to be mended
    mov x19, x0                     // flags (bit0=json, bit1=quiet, bit2=dry_run, bit3=no_db, bit4=allow_rep)
    mov x20, x1                     // cli_db_or_0
    mov x21, x2                     // line
    mov x22, x3                     // prep
    mov x23, x4                     // repo_root

    // 1. Compute rflags (bit0=no_db, bit1=git_rf, bit2=is_quiet, bit3=a terminal)
    mov x0, x21
    mov w1, #OPT_GIT_RUNTIME_FILES
    bl SYM(line_flag)
    cmp x0, #0
    cset x24, ne                    // git_rf
    mov x0, x21
    mov w1, #OPT_UNSAFE_AUTO_FIX
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #1112]             // unsafe_auto_fix

    ubfx x9, x19, #3, #1            // no_db
    orr x9, x9, x24, lsl #1         // git_rf
    ubfx x10, x19, #1, #1           // is_quiet
    orr x9, x9, x10, lsl #2
    ADDR x10, SYM(dw_g_rich)
    ldr x10, [x10]
    orr x9, x9, x10, lsl #3
    str x9, [sp, #1072]             // rflags

    // Parse optional --lock-timeout (default 0 for doctor --repair!)
    str xzr, [sp, #1088]
    mov x0, x21
    mov w1, #OPT_LOCK_TIMEOUT
    bl SYM(line_value)
    cbz x0, 2f
    add x1, sp, #1088
    bl SYM(natural_read)
    cbnz x0, 97f

2:  // Initial pre-lock report collection (0 disk side effects!)
    mov x9, #1
    ADDR x10, SYM(g_repair_hurt)
    str x9, [x10]
    str xzr, [sp, #1128]
    ubfx x9, x19, #2, #1            // --dry-run
    ADDR x10, SYM(g_repair_loose)
    str x9, [x10]
    cbnz x9, 200f
    ldr x9, [x22, #DWP_DB_EXISTS]
    cbz x9, 200f
    tbnz x19, #3, 200f              // with --no-db br looks into the database without its locks
    add x0, x22, #(DWP_SU + SU_DB)
    bl SYM(ddb_ns_loose)
    cbz x0, 200f
    add x0, x22, #DWP_SU            // a file that is no database it leaves to its report
    mov x1, #1
    bl SYM(wal_not_database)
    cbnz x0, 200f
    mov x9, #1                      // br mends their modes as soon as it holds the locks, and so they count as mended from here
    str x9, [sp, #1128]
    ADDR x10, SYM(g_ns_mended)
    str x9, [x10]
200:
    ldr x0, [sp, #1072]
    mov x1, x20
    mov x2, #0
    add x3, sp, #96
    bl dw_recollect_rpt
    cbnz x0, 97f
    ldr x9, [sp, #(96 + RR_ENG_PTR)]
    str x9, [sp, #1080]             // cached eng_ptr
    tbz x19, #3, 22f                // with --no-db br has opened the database before it looks who else did
    ldr x10, [x22, #DWP_DB_EXISTS]
    cbz x10, 22f
    ldr x10, [x9, #ENG_HAS_LEASE]
    cbz x10, 97f
22:

    mov x0, x23                     // a tracker's folder named _beads: br refuses every step there, each in its own words
    add x1, x22, #(DWP_SU + SU_DIR)
    bl dw_refused
    cbnz x0, 97f

    // Guard unported exotic fixers BEFORE locking or creating .doctor/runs/
    add x0, sp, #96
    bl dw_hurt_rebuilds
    ubfx x3, x19, #2, #1
    cbnz x3, 221f                   // --dry-run only says what it would do
    tbnz x0, #63, 97f
    mov x3, x0
221:
    str x3, [sp, #1120]
    add x0, sp, #96
    mov x1, x21
    ldr x2, [sp, #1112]
    bl dw_report_has_unported_fixer_warn
    cbnz x0, 97f

    mov x0, #0                      // something to repair, and the engine may only read: not measured
    bl SYM(doc_engine_state)
    cbz x0, 23f
    ldr x9, [sp, #(96 + RR_OK)]
    cbz x9, 97f
23:
    // Can the new database be made with all that the old one has alone? If not, nothing is begun
    ldr x9, [sp, #(96 + RR_OK)]
    cbnz x9, 24f
    ldr x0, [sp, #(96 + RR_SELJL_P)]
    cbz x0, 24f
    mov x0, x21
    bl dw_filter_allows_rebuild
    cbz x0, 24f
    ldr x0, [sp, #(96 + RR_SELJL_P)]
    add x1, sp, #1040
    bl SYM(file_map)
    cbnz x0, 24f
    add x0, sp, #1040
    add x1, sp, #1056
    bl dw_preflight_jsonl_authority
    tbnz x0, #63, 97f
    cbnz x0, 24f                    // br refuses that file itself
    tbnz x19, #2, 24f               // --dry-run
    mov x0, #384                    // PAGER and DB
    bl SYM(arena_alloc)
    mov x3, x0
    add x4, x0, #128
    mov x0, x22
    add x1, sp, #(96 + RR_SELJL_P)
    add x2, sp, #1040
    bl dw_build_kept
    cbz x0, 97f
24:
    tbnz x19, #2, 25f               // --dry-run
    add x0, sp, #96
    mov x1, x22
    mov x2, x21
    bl dw_can_mend
    cbnz x0, 97f
25:
    // 2. Acquire HOLD_TWO (write + db family lock; from here on ZERO NOT_MINE!)
    add x0, sp, #512
    mov x1, #H_SIZE
    bl dw_memzero
    ldr x9, [sp, #1088]
    str x9, [sp, #(512 + H_TIMEOUT_MS)]
    add x0, x22, #DWP_SU
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, sp, #512
    bl SYM(hold_take)
    cbnz x0, 99f
    ldr x9, [sp, #1128]
    cbz x9, 203f
    add x0, x22, #(DWP_SU + SU_DB)
    bl SYM(ddb_ns_mend)
    cbz x0, 203f
    mov x24, x0
    add x0, sp, #512
    bl SYM(hold_drop)
    mov x0, x24
    bl dw_io_refusal
    ADDR x9, SYM(g_dw_refusal)
    ldp x0, x1, [x9]
    bl SYM(error_config)
    b 99f
203:
    ldr x9, [x22, #DWP_DB_EXISTS]
    cbz x9, 205f
    tbz x19, #2, 204f               // with --dry-run it doesn't open one whose record names another file
    bl SYM(ddb_live)
    cbz x0, 205f
204: add x0, x22, #DWP_SU           // br has looked into the database, and the file for that stays
    mov x1, #HOLD_OPENERS_SH
    bl dw_touch_locks
205:

    // 3. Create .doctor/runs/<run-id>/ session
    ldr x0, [x22, #(DWP_SU + SU_DB)]
    bl SYM(ddb_opened_write)
    mov x0, x23                     // repo_root
    ubfx x1, x19, #2, #1            // dry_run
    add x2, sp, #384
    bl dw_session_create
    tbz x0, #63, 10f
    // Failed to create run-dir -> drop lock & emit CONFIG_ERROR
    mov x24, x0
    add x0, sp, #512
    bl SYM(hold_drop)
    mov x0, x24
    add x1, sp, #1056
    bl SYM(error_os)
    add x0, sp, #992
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rundir_p1
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1056
    ldp x1, x2, [x11]
    cbz x1, 9f
    bl SYM(doc_sb_put)
9:  add x0, sp, #992
    ADDR x1, dw_s_rundir_p2
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x1, sp, #1056
    bl dw_sb_to_str
    add x11, sp, #1056
    ldp x0, x1, [x11]
    bl SYM(error_config)
    b 99f

10: // Zero EARLY_ST
    add x0, sp, #640
    mov x1, #ES_SIZE
    bl dw_memzero

    // ---- 4. Run early fixers in exact br_doctor.rs order ----
    // 4.1 root .gitignore
    mov x0, x21
    ADDR x1, dw_fm_gi_leak
    bl dw_filter_allows
    cbz x0, 102f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_root_gitignore
    cbz x0, 102f
    str x0, [sp, #(640 + ES_GITIGNORE)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

102: // 4.2 merge artifacts
    mov x0, x21
    ADDR x1, dw_fm_merge_art
    bl dw_filter_allows
    cbz x0, 103f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_merge_artifacts
    cbz x0, 103f
    str x0, [sp, #(640 + ES_MERGE_ART)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

103: // 4.3 export hash cache
    mov x0, x21
    ADDR x1, dw_fm_ehc
    bl dw_filter_allows
    cbz x0, 104f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_export_hash_cache
    cbz x0, 104f
    str x0, [sp, #(640 + ES_EXPORT_HASH)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

104: // 4.4 base_jsonl symlink
    mov x0, x21
    ADDR x1, dw_fm_base_jl
    bl dw_filter_allows
    cbz x0, 105f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_base_jsonl_symlink
    cbz x0, 105f
    str x0, [sp, #(640 + ES_BASE_SYM)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

105: // 4.5 orphan tmp
    mov x0, x21
    ADDR x1, dw_fm_orp_tmp
    bl dw_filter_allows
    cbz x0, 106f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_orphan_tmp
    cbz x0, 106f
    str x0, [sp, #(640 + ES_ORPHAN_TMP)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

106: // 4.6 jsonl trailing newline
    mov x0, x21
    ADDR x1, dw_fm_jl_eof
    bl dw_filter_allows
    cbz x0, 107f
    add x0, sp, #384
    add x1, sp, #96
    mov x2, x19
    bl dw_fix_jsonl_trailing_newline
    cbz x0, 107f
    str x0, [sp, #(640 + ES_JL_EOF_NL)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

107: // 4.7 jsonl UTF-8 BOM
    mov x0, x21
    ADDR x1, dw_fm_jl_bom
    bl dw_filter_allows
    cbz x0, 108f
    add x0, sp, #384
    add x1, sp, #96
    mov x2, x19
    bl dw_fix_jsonl_bom
    cbz x0, 108f
    str x0, [sp, #(640 + ES_JL_BOM)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

108: // 4.8 jsonl CRLF
    mov x0, x21
    ADDR x1, dw_fm_jl_crlf
    bl dw_filter_allows
    cbz x0, 109f
    add x0, sp, #384
    add x1, sp, #96
    mov x2, x19
    bl dw_fix_jsonl_crlf
    cbz x0, 109f
    str x0, [sp, #(640 + ES_JL_CRLF)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

109: // 4.9 base_jsonl stale
    mov x0, x21
    ADDR x1, dw_fm_base_jl
    bl dw_filter_allows
    cbz x0, 110f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_base_jsonl_stale
    cbz x0, 110f
    str x0, [sp, #(640 + ES_BASE_STALE)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

110: // 4.10 jsonl world-writable
    mov x0, x21
    ADDR x1, dw_fm_jl_ww
    bl dw_filter_allows
    cbz x0, 111f
    add x0, sp, #384
    add x1, sp, #96
    mov x2, x19
    bl dw_fix_jsonl_world_writable
    cbz x0, 111f
    str x0, [sp, #(640 + ES_JL_WW)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

111: // 4.11 config.yaml secret mode
    mov x0, x21
    ADDR x1, dw_fm_cfg_sec
    bl dw_filter_allows
    cbz x0, 112f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_config_yaml_secrets
    cbz x0, 112f
    str x0, [sp, #(640 + ES_CFG_SECRET)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

112: // 4.12 db sidecar modes
    mov x0, x21
    ADDR x1, dw_fm_db_sc
    bl dw_filter_allows
    cbz x0, 113f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DB)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_db_sidecar_modes
    cbz x0, 113f
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

113: // 4.13 .beads/.gitignore
    mov x0, x21
    ADDR x1, dw_fm_gi_leak
    bl dw_filter_allows
    cbz x0, 114f
    add x0, sp, #384
    add x1, x22, #(DWP_SU + SU_DIR)
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_inner_gitignore
    cbz x0, 114f
    str x0, [sp, #(640 + ES_INNER_GI)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

114: // 4.14 dirty_issues orphans
    mov x0, x21
    ADDR x1, dw_fm_dirty_bm
    bl dw_filter_allows
    cbz x0, 115f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    mov x4, #0
    bl dw_fix_orphan_table
    cbz x0, 115f
    str x0, [sp, #(640 + ES_DIRTY_ORP)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

115: // 4.15 comments orphans
    mov x0, x21
    ADDR x1, dw_fm_cmt_orp
    bl dw_filter_allows
    cbz x0, 116f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    mov x4, #1
    bl dw_fix_orphan_table
    cbz x0, 116f
    str x0, [sp, #(640 + ES_CMT_ORP)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

116: // 4.16 labels orphans
    mov x0, x21
    ADDR x1, dw_fm_lbl_orp
    bl dw_filter_allows
    cbz x0, 117f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    mov x4, #2
    bl dw_fix_orphan_table
    cbz x0, 117f
    str x0, [sp, #(640 + ES_LBL_ORP)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

117: // 4.17 dependencies orphans
    mov x0, x21
    ADDR x1, dw_fm_dep_orp
    bl dw_filter_allows
    cbz x0, 118f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    mov x4, #3
    bl dw_fix_orphan_table
    cbz x0, 118f
    str x0, [sp, #(640 + ES_DEP_ORP)]
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

118: // 4.18 Replay-idempotence: if JSONL was mutated, reconcile export_hash_cache
    ldr x9, [sp, #(640 + ES_JL_BOM)]
    ldr x10, [sp, #(640 + ES_JL_CRLF)]
    orr x9, x9, x10
    ldr x10, [sp, #(640 + ES_JL_EOF_NL)]
    orr x9, x9, x10
    ldr x10, [sp, #(640 + ES_JL_WW)]
    orr x9, x9, x10
    cbz x9, 20f
    mov x0, x21
    ADDR x1, dw_fm_ehc
    bl dw_filter_allows
    cbz x0, 20f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #96
    mov x3, x19
    bl dw_fix_export_hash_cache
    cbz x0, 20f
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #96
    bl dw_look_again

20: // ---- 5. Post-early decision tree ----
    ldr x9, [sp, #(96 + RR_OK)]
    cbz x9, 40f                     // !initial.ok -> Branch B/C

    // Branch A: initial.ok == true
    add x0, sp, #96
    bl dw_report_has_blocked_cache_rebuild
    mov x24, x0
    cbz x24, 21f
    mov x0, x21
    ADDR x1, dw_fm_blk_st
    bl dw_filter_allows
    and x24, x24, x0
21: str x24, [sp, #1096]            // has_blk

    add x0, sp, #96
    bl dw_report_has_partial_index_warn
    mov x25, x0
    cbz x25, 22f
    mov x0, x21
    ADDR x1, dw_fm_pidx_st
    bl dw_filter_allows
    and x25, x25, x0
22: str x25, [sp, #1104]            // has_pidx

    orr x9, x24, x25
    cbz x9, 30f                     // Neither -> Early-only / No-op!

    // Warning-level local repair (blocked_cache and/or partial_indexes)
    cbz x24, 23f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #640
    bl dw_repair_blocked_cache
23: ldr x25, [sp, #1104]
    cbz x25, 24f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #640
    bl dw_repair_partial_indexes

24: // Re-collect post_warning_repair
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #240
    bl dw_look_again

    // warning_repair_verified?
    mov x26, #0
    ldr x9, [sp, #(240 + RR_OK)]
    cbz x9, 25f
    ldr x9, [sp, #1096]
    cbz x9, 242f
    add x0, sp, #240
    bl dw_report_has_blocked_cache_rebuild
    cbnz x0, 25f
242: ldr x9, [sp, #1104]
    cbz x9, 244f
    add x0, sp, #240
    bl dw_report_has_partial_index_warn
    cbnz x0, 25f
244: mov x26, #1                    // verified = 1

25: // Build repair_message
    ldr x9, [sp, #1104]
    ADDR x2, dw_s_reidx_inc
    cmp x9, #0
    csel x2, x2, xzr, ne
    add x0, sp, #640
    mov x1, #1
    add x3, sp, #1040
    bl dw_es_build_outcome_msg

    cbz x26, 28f                    // !verified -> fall through to JSONL rebuild!

    // Verified warning repair! Emit JSON or Text and return 0
    tbz x19, #0, 26f
    // JSON
    add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rj_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_rep
    bl SYM(doc_sb_put_c)
    add x0, sp, #640
    bl dw_es_any_early
    mov x27, x0
    add x0, sp, #640
    bl dw_es_any_local
    orr x27, x27, x0
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x27, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rj_loc
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x1, sp, #640
    bl dw_sb_put_local_repair_json
    add x0, sp, #992
    ADDR x1, dw_s_rj_aud
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_ph_warn
    ADDR x2, dw_s_act_local
    ADDR x3, dw_s_oc_verified
    add x4, sp, #640
    mov x5, #0
    mov x6, #0
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rj_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1040
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #992
    ADDR x1, dw_s_rj_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(240 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_ver
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_true
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #0
    b 95f

26: // Text
    ldp x0, x1, [sp, #(96 + RR_TEXT_P)]
    cbz x1, 261f
    bl SYM(out_bytes)
261: add x11, sp, #1040
    ldp x0, x1, [x11]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_info_str
    ADDR x0, dw_s_txt_post_ver
    and x1, x19, #1
    ubfx x2, x19, #1, #1
    bl dw_info_c
    ldp x0, x1, [sp, #(240 + RR_TEXT_P)]
    cbz x1, 262f
    bl SYM(out_bytes)
262: mov x0, #0
    b 95f

28: // Unverified warning repair -> print fallback text & fall through to Branch B (matching br doctor.rs)!
    tbnz x19, #0, 40f
    add x11, sp, #1040
    ldp x0, x1, [x11]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_info_str
    ADDR x0, dw_s_txt_warn_fb
    and x1, x19, #1
    ubfx x2, x19, #1, #1
    bl dw_info_c
    b 40f

30: // ---- Early-only / No-op path! ----
    add x0, sp, #640
    mov x1, #0
    mov x2, #0
    add x3, sp, #1040
    bl dw_es_build_outcome_msg
    tbz x19, #0, 35f

    // JSON
    add x0, sp, #640
    add x1, sp, #1016
    bl dw_es_collect_actions
    add x11, sp, #(1016 + WV_PTR)
    ldp x24, x25, [x11]             // acts_ptr, acts_len
    // phase & outcome
    cbnz x25, 31f
    ADDR x26, dw_s_ph_noop
    ADDR x27, dw_s_oc_nothing
    b 33f
31: ADDR x26, dw_s_ph_early
    cmp x25, #1
    b.ne 32f
    ldr x27, [x24]                  // single action cstr (NUL-terminated from dw_ea_*)
    b 33f
32: ADDR x27, dw_s_oc_applied

33: add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rj_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_rep
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x25, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rj_aud
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    mov x1, x26                     // phase
    ADDR x2, dw_s_act_repair
    mov x3, x27                     // outcome
    add x4, sp, #640
    mov x5, #0
    mov x6, #0
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rj_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1040
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #992
    ADDR x1, dw_s_rj_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_ver
    bl SYM(doc_sb_put_c)
    // verified = initial.ok && !initial.has_non_ok
    ldr x9, [sp, #(96 + RR_OK)]
    ldr x10, [sp, #(96 + RR_HAS_NON_OK)]
    cmp x9, #0
    cset x9, ne
    cmp x10, #0
    cset x10, eq
    and x9, x9, x10
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x9, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #0
    b 95f

35: // Text early-only / no-op
    ldp x0, x1, [sp, #(96 + RR_TEXT_P)]
    cbz x1, 351f
    bl SYM(out_bytes)
351: add x11, sp, #1040
    ldp x0, x1, [x11]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_info_str
    mov x0, #0
    b 95f

40: // ---- Branch B: !initial.ok -> attempt local repair first ----
    add x0, sp, #640
    bl dw_es_any_local
    cbnz x0, 42f
    add x0, sp, #96
    bl dw_report_has_blocked_cache_rebuild
    cbz x0, 42f
    mov x0, x21
    ADDR x1, dw_fm_blk_st
    bl dw_filter_allows
    cbz x0, 42f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #640
    bl dw_repair_blocked_cache

42: ldr x9, [sp, #(640 + ES_LOC_REIDX)]
    cbnz x9, 43f
    add x0, sp, #96
    bl dw_report_has_partial_index_warn
    cbz x0, 43f
    mov x0, x21
    ADDR x1, dw_fm_pidx_st
    bl dw_filter_allows
    cbz x0, 43f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #640
    bl dw_repair_partial_indexes

43: add x0, sp, #96
    bl dw_report_page_corrupt
    cbz x0, 431f
    mov x0, x21
    ADDR x1, dw_fm_page_mal
    bl dw_filter_allows
    cbz x0, 431f
    add x0, sp, #384
    mov x1, x22
    tbnz x19, #2, 430f
    add x2, sp, #640
    bl dw_vacuum_live
    b 431f
430: bl dw_vacuum_dry
431: add x0, sp, #640
    bl dw_es_any_local
    cbz x0, 50f
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #240
    bl dw_look_again
    ldr x9, [sp, #(240 + RR_OK)]
    cbz x9, 50f
    ldr x9, [sp, #(240 + RR_HAS_NON_OK)]
    cbnz x9, 50f
    // Local repair cleared everything!
    add x0, sp, #640
    mov x1, #1
    mov x2, #0
    add x3, sp, #1040
    bl dw_es_build_outcome_msg
    tbz x19, #0, 26b
    add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rj_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_rep
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_true
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rj_loc
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x1, sp, #640
    bl dw_sb_put_local_repair_json
    add x0, sp, #992
    ADDR x1, dw_s_rj_aud
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_ph_local
    ADDR x2, dw_s_act_local
    ADDR x3, dw_s_oc_verified
    add x4, sp, #640
    mov x5, #0
    mov x6, #0
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rj_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1040
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #992
    ADDR x1, dw_s_rj_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(240 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_ver
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_true
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #0
    b 95f

50: // ---- Branch C: JSONL rebuild ----
    mov x0, x21
    bl dw_filter_allows_rebuild
    cbnz x0, 52f
    // Filtered out by --only/--skip -> exit 4 RefusedUnsafe!
    tbz x19, #0, 51f
    add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rf_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_rep
    bl SYM(doc_sb_put_c)
    add x0, sp, #640
    bl dw_es_any_early
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x0, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rj_aud
    bl SYM(doc_sb_put_c)
    ADDR x9, dw_s_rf_rsn
    mov x0, x9
    bl dw_c_len
    ADDR x9, dw_s_rf_rsn
    add x11, sp, #1056
    stp x9, x0, [x11]
    add x0, sp, #992
    ADDR x1, dw_s_ph_reb
    ADDR x2, dw_s_act_reb
    ADDR x3, dw_s_oc_refused
    add x4, sp, #640
    mov x5, #0
    add x6, sp, #1056
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rf_j2
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #4
    b 95f
51: ldp x0, x1, [sp, #(96 + RR_TEXT_P)]
    cbz x1, 511f
    bl SYM(out_bytes)
511: ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, dw_s_rf_txt
    mov x1, #dw_s_rf_txt_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #3
    bl dw_styled
    cbnz x0, 512f
    mov x0, x24
    bl SYM(out_as_note)
512: mov x0, #4
    b 95f

52: // Ensure JSONL path exists
    ldr x9, [sp, #(96 + RR_SELJL_P)]
    cbnz x9, 53f
    add x0, sp, #384
    bl dw_session_close
    add x0, sp, #512
    bl SYM(hold_drop)
    ADDR x0, dw_s_no_jsonl_err
    mov x1, #dw_s_no_jsonl_err_len
    and x2, x19, #1
    bl dw_error_config_keep_stdout
    b 99f

53: tbnz x19, #4, 530f              // --allow-repeated-repair
    mov x0, x22
    add x1, sp, #1056
    bl dw_failed_before
    cbz x0, 530f
    add x0, sp, #640                // refuse_repeated_jsonl_rebuild: with the report behind the local repair, if there was one
    bl dw_es_any_local
    add x24, sp, #96
    add x25, sp, #240
    cmp x0, #0
    csel x24, x25, x24, ne
    tbz x19, #0, 538f
    add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_pres_ru1
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [x24, #RR_JSON_P]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_pres_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [x24, #RR_JSON_P]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rj_rep
    bl SYM(doc_sb_put_c)
    add x0, sp, #640
    bl dw_es_any_early
    mov x25, x0
    add x0, sp, #640
    bl dw_es_any_local
    orr x25, x25, x0
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x25, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rep_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_ph_reb
    ADDR x2, dw_s_act_reb
    ADDR x3, dw_s_oc_refused
    add x4, sp, #640
    mov x5, #0
    add x6, sp, #1056
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rep_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1056
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #992
    ADDR x1, dw_s_rbrace_nl
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #4
    b 95f
538: ldp x0, x1, [x24, #RR_TEXT_P]
    cbz x1, 539f
    bl SYM(out_bytes)
539: ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, dw_s_err_pfx
    mov x1, #dw_s_err_pfx_len
    bl SYM(out_bytes)
    add x11, sp, #1056
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    ADDR x0, dw_s_nl
    mov x1, #dw_s_nl_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #3
    bl dw_styled
    cbnz x0, 5391f
    mov x0, x24
    bl SYM(out_as_note)
5391: mov x0, #4
    b 95f

530: // Text mode prints initial report + "Repairing: rebuilding DB from JSONL..." BEFORE preflight!
    tbnz x19, #0, 54f
    ldp x0, x1, [sp, #(96 + RR_TEXT_P)]
    cbz x1, 531f
    bl SYM(out_bytes)
531: ADDR x0, dw_s_txt_rebuilding
    and x1, x19, #1
    ubfx x2, x19, #1, #1
    bl dw_info_c

54: mov x0, x22
    add x1, sp, #1056
    bl dw_jsonl_leaf_refused
    cbnz x0, 541f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #(96 + RR_SELJL_P)
    add x3, sp, #864
    add x4, sp, #1056
    bl dw_repair_database_from_jsonl
    cbz x0, 60f
541: // Rebuild refused / dry-run skipped / failed -> close session, drop hold, error_config!
    add x0, sp, #384
    bl dw_session_close
    add x0, sp, #512
    bl SYM(hold_drop)
    add x11, sp, #1056
    ldp x0, x1, [x11]
    and x2, x19, #1
    bl dw_error_config_keep_stdout
    b 99f

60: add x0, sp, #864
    add x1, x22, #(DWP_SU + SU_DB)
    bl dw_lost_words
    // Re-collect post_repair report
    ldr x0, [sp, #1072]
    mov x1, x20
    ldr x2, [sp, #1080]
    add x3, sp, #240
    bl dw_look_again

    add x0, sp, #240
    ldr x1, [sp, #(864 + RBR_KEPT)]
    bl dw_jsonl_rebuild_db_verified
    str x0, [sp, #1120]             // db_ver (0 or 1)
    add x1, sp, #864
    bl dw_verified
    mov x26, x0
    cbnz x26, 601f
    add x0, sp, #384
    mov x1, x22
    add x2, sp, #864
    add x3, sp, #240
    add x4, sp, #1040
    bl dw_failed_marker
    str x0, [sp, #1104]             // 1: it couldn't be written
    mov x1, x0
    add x0, sp, #1040
    add x2, sp, #1056
    ldr x3, [sp, #1120]
    bl dw_fail_words
601:

    tbz x19, #0, 70f

    // JSON rebuild output (br_doctor.rs lines 15757-15780)
    add x0, sp, #992
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_1
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x26, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_2
    bl SYM(doc_sb_put_c)
    mov x1, #2
    cmp x26, #0
    csel x1, xzr, x1, ne
    add x0, sp, #992
    bl SYM(doc_sb_u64)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_3
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_healthy
    ADDR x2, dw_s_fix_partial
    cmp x26, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(96 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x1, sp, #640
    bl dw_sb_put_local_repair_json
    add x0, sp, #992
    ADDR x1, dw_s_rbj_6
    bl SYM(doc_sb_put_c)
    ADDR x3, dw_s_oc_verified
    ADDR x9, dw_s_oc_verfail
    cmp x26, #0
    csel x3, x3, x9, ne
    add x0, sp, #992
    ADDR x1, dw_s_ph_reb
    ADDR x2, dw_s_act_reb
    add x4, sp, #640
    add x5, sp, #864
    add x6, sp, #1056
    cmp x26, #0
    csel x6, xzr, x6, ne
    bl dw_sb_put_recovery_audit_json
    add x0, sp, #992
    ADDR x1, dw_s_rbj_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldr x1, [sp, #(864 + RBR_IMPORTED)]
    bl SYM(doc_sb_u64)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_8
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldr x1, [sp, #(864 + RBR_SKIPPED)]
    bl SYM(doc_sb_u64)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_9
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldr x1, [sp, #(864 + RBR_FK_CLEAN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #992
    add x1, sp, #864
    ADDR x2, dw_s_kj_5
    bl dw_kept_json
    add x0, sp, #992
    ADDR x1, dw_s_rbj_10
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldp x1, x2, [sp, #(240 + RR_JSON_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #992
    ADDR x1, dw_s_rbj_11
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #1120]
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x9, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    mov x0, #1
    add x1, sp, #864
    bl dw_verified
    ADDR x1, dw_s_rbj_12
    ADDR x2, dw_s_rbj_12f
    cmp x0, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    ADDR x1, dw_s_true
    ADDR x2, dw_s_false
    cmp x26, #0
    csel x1, x1, x2, ne
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    cbnz x26, 603f
    ldr x9, [sp, #1104]
    ADDR x1, dw_s_rbj_13a
    ADDR x10, dw_s_rbj_13b
    cmp x9, #0
    csel x1, x1, x10, eq
    add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    add x11, sp, #1040
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    ldr x9, [sp, #1104]
    ADDR x1, dw_s_rbj_13c
    ADDR x10, dw_s_rbj_13d
    cmp x9, #0
    csel x1, x1, x10, eq
    b 604f
603: ADDR x1, dw_s_rbj_13
604: add x0, sp, #992
    bl SYM(doc_sb_put_c)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    bl SYM(out_bytes)
    mov x0, #2
    cmp x26, #0
    csel x0, xzr, x0, ne
    b 95f

70: // Text rebuild output
    add x0, sp, #992
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #992
    ADDR x1, dw_s_txt_rec1
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldr x1, [sp, #(864 + RBR_IMPORTED)]
    bl SYM(doc_sb_u64)
    add x0, sp, #992
    ADDR x1, dw_s_txt_rec2
    bl SYM(doc_sb_put_c)
    add x0, sp, #992
    ldr x1, [sp, #(864 + RBR_SKIPPED)]
    bl SYM(doc_sb_u64)
    add x11, sp, #(992 + WV_PTR)
    ldp x0, x1, [x11]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_info_str

    add x0, sp, #864
    ubfx x1, x19, #1, #1
    bl dw_kept_text
    add x0, sp, #864
    ubfx x1, x19, #1, #1
    bl dw_lost_text
    ADDR x0, dw_s_txt_rec_chk
    and x1, x19, #1
    ubfx x2, x19, #1, #1
    bl dw_info_c
    ldp x0, x1, [sp, #(240 + RR_TEXT_P)]
    cbz x1, 71f
    bl SYM(out_bytes)
71: cbz x26, 72f
    ADDR x0, dw_s_txt_rec_ok
    and x1, x19, #1
    ubfx x2, x19, #1, #1
    bl dw_info_c
    mov x0, #0
    b 95f
72: add x11, sp, #1056
    ldp x0, x1, [x11]
    and x2, x19, #1
    ubfx x3, x19, #1, #1
    bl dw_warn_str
    mov x0, #2

95: str x0, [sp, #1120]
    add x0, sp, #384
    bl dw_session_close
    add x0, sp, #512
    bl SYM(hold_drop)
    ldr x0, [sp, #1120]
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1136
    ret

// ============================================================================
// SECTION 13: Live `doctor undo` Restore Engine (files, rename, chmod, db_exec)
// ============================================================================

// dw_is_safe_sql_ident(x0=p, x1=n) -> 1 if non-empty [A-Za-z0-9_], else 0
dw_is_safe_sql_ident:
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
    b.ne 9f
2:  add x9, x9, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dw_hex_nibble(w0) -> 0..15, or -1
dw_hex_nibble:
    sub w9, w0, #'0'
    cmp w9, #9
    b.ls 1f
    sub w9, w0, #'a'
    cmp w9, #5
    b.ls 2f
    sub w9, w0, #'A'
    cmp w9, #5
    b.ls 2f
    mov x0, #-1
    ret
1:  mov w0, w9
    ret
2:  add w0, w9, #10
    ret

// dw_hex_decode_arena(x0=p, x1=n, x2=STR* out) -> 0 ok or -1 err
dw_hex_decode_arena:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    tbnz x1, #0, 9f                 // odd length
    mov x19, x0
    lsr x20, x1, #1                 // out_len
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    lsl x9, x23, #1
    ldrb w0, [x19, x9]
    bl dw_hex_nibble
    tbnz x0, #63, 9f
    lsl w10, w0, #4
    lsl x9, x23, #1
    add x9, x9, #1
    str x10, [sp, #56]
    ldrb w0, [x19, x9]
    bl dw_hex_nibble
    tbnz x0, #63, 9f
    ldr w10, [sp, #56]
    orr w10, w10, w0
    strb w10, [x22, x23]
    add x23, x23, #1
    b 1b
8:  stp x22, x20, [x21]
    mov x0, #0
    b 99f
9:  mov x0, #-1
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_jsonv_to_dbval(x0=const JSONV* jv, x1=DB_VAL* out) -> 0 ok or -1 err
dw_jsonv_to_dbval:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [x20, #0]
    str xzr, [x20, #16]

    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_BOOL
    b.eq 1f
    cmp x9, #JV_U64
    b.eq 1f
    cmp x9, #JV_I64
    b.eq 1f
    cmp x9, #JV_F64
    b.eq 2f
    cmp x9, #JV_STR
    b.eq 3f
    cmp x9, #JV_OBJECT
    b.ne 9f
    // {"$blob_hex": "..."}
    mov x0, x19
    ADDR x1, dw_s_k_blob_hex
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x0, x1, [x0, #JV_A]
    add x2, sp, #32
    bl dw_hex_decode_arena
    tbnz x0, #63, 9f
    mov x9, #DB_VAL_BLOB
    str x9, [x20, #DV_TYPE]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20, #DV_PTR]
    b 8f

1:  mov x9, #DB_VAL_INT
    str x9, [x20, #DV_TYPE]
    ldr x9, [x19, #JV_A]
    str x9, [x20, #DV_INT]
    b 8f
2:  mov x9, #DB_VAL_FLOAT
    str x9, [x20, #DV_TYPE]
    ldr x9, [x19, #JV_A]
    str x9, [x20, #DV_INT]
    b 8f
3:  mov x9, #DB_VAL_TEXT
    str x9, [x20, #DV_TYPE]
    ldp x9, x10, [x19, #JV_A]
    stp x9, x10, [x20, #DV_PTR]
8:  mov x0, #0
    b 99f
9:  mov x0, #-1
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_insert_row_and_indexes(x0=PAGER* pager, x1=cstr tbl_name, x2=uint32_t tbl_root, x3=const DROW* row) -> 0 or -1
dw_insert_row_and_indexes:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..247]  DB_VAL key_vals[7] (168B)
    // [sp, #248..263] STR rec
    mov x19, x0                     // pager
    mov x20, x1                     // tbl_name cstr
    mov w21, w2                     // tbl_root
    mov x22, x3                     // row DROW*

    ldr x0, [x22, #DROW_VALS]
    ldr x1, [x22, #DROW_NCOLS]
    add x2, sp, #248
    bl SYM(record_make)
    mov x0, x19
    mov w1, w21
    ldr x2, [x22, #DROW_ROWID]
    add x3, sp, #248
    bl SYM(table_put)
    tbnz x0, #63, 9f

    ADDR x23, dw_indexes_tbl
1:  ldr x24, [x23, #0]
    cbz x24, 8f
    ldr x0, [x23, #8]
    mov x1, x20
    bl SYM(c_equal)
    cbz x0, 7f

    mov x0, x24
    bl dw_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x24
    bl dw_pager_find_root
    cbz w0, 7f
    mov w25, w0

    ldrb w0, [x23, #17]
    ldr x1, [x22, #DROW_VALS]
    ldr x2, [x22, #DROW_NCOLS]
    ldrb w3, [x23, #18]
    bl dw_takes_pred
    cbz x0, 7f

    ldrb w26, [x23, #16]
    ldr x14, [x22, #DROW_VALS]
    ldr x15, [x22, #DROW_NCOLS]
    mov x9, #0
2:  cmp x9, x26
    b.hs 5f
    add x10, x23, #18
    ldrb w11, [x10, x9]
    add x10, sp, #80
    mov x12, #DV_SIZE
    madd x12, x9, x12, x10
    cmp w11, #COL_ROWID
    b.ne 3f
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x22, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]
    b 4f
3:  cmp x11, x15
    b.lo 35f
    stp xzr, xzr, [x12, #DV_TYPE]
    str xzr, [x12, #DV_LEN]
    b 4f
35: mov x13, #DV_SIZE
    madd x13, x11, x13, x14
    ldp x16, x17, [x13, #0]
    stp x16, x17, [x12, #0]
    ldr x16, [x13, #16]
    str x16, [x12, #16]
4:  add x9, x9, #1
    b 2b
5:  add x10, sp, #80
    mov x12, #DV_SIZE
    madd x12, x26, x12, x10
    mov x13, #DB_VAL_INT
    str x13, [x12, #DV_TYPE]
    ldr x13, [x22, #DROW_ROWID]
    str x13, [x12, #DV_INT]
    str xzr, [x12, #DV_LEN]

    add x0, sp, #80
    add x1, x26, #1
    add x2, sp, #248
    bl SYM(record_make)
    mov x0, x19
    mov w1, w25
    add x2, sp, #248
    bl SYM(index_put)
    tbnz x0, #63, 9f
7:  add x23, x23, #32
    b 1b

8:  mov x0, #0
    b 99f
9:  mov x0, #-1
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// dw_undo_restore_db_exec(x0=STR* repo_root, x1=STORED_ACTION* rec, x2=STR* target, x3=UNDO_STEP* out)
dw_undo_restore_db_exec:
    sub sp, sp, #1024
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  joined STR
    // [sp, #112..127] snap_path STR
    // [sp, #128..143] snap_bytes STR
    // [sp, #144..159] tmp STR / sha STR
    // [sp, #160..183] SBUF
    // [sp, #184..207] envs DVEC (JSONV: 24B each)
    // [sp, #208..231] issues_ids DVEC (STR[])
    // [sp, #232..255] exp_tbls DVEC (STR[])
    // [sp, #256..287] JSONV_ERR (32B)
    // [sp, #288..415] PAGER (128B)
    // [sp, #416..671] DB (256B)
    // [sp, #672..799] SETUP su_tmp (128B)
    // [sp, #800..807] DDB*
    // [sp, #808..815] repo_root
    // [sp, #816..823] target STR*
    // [sp, #824..831] out UNDO_STEP*
    // [sp, #832..847] env_pred STR (trimmed)
    // [sp, #848..863] rec_pred STR (trimmed)
    // [sp, #864..879] tbl_cstr STR (NUL-term copy)
    // [sp, #880..887] tbl_root (u64)
    // [sp, #888..895] max_rowid (i64)
    // [sp, #896..919] DROW tmp (24B)
    // [sp, #920..927] pk_rowid_flag
    // [sp, #928..935] env_idx
    // [sp, #936..943] pred_mode (0=all,1=ehc,2=dirty,3=cmt,4=lbl,5=dep)
    // [sp, #944..951] ncols
    // [sp, #952..959] cols_jv_arr
    // [sp, #960..967] rows_jv_arr
    // [sp, #968..975] rows_jv_cnt
    str x0, [sp, #808]              // repo_root
    mov x19, x1                     // rec
    str x2, [sp, #816]              // target
    str x3, [sp, #824]              // out

    ldp x20, x21, [x19, #SA_SNAPS_PTR] // snaps, nsnaps
    cbnz x21, 1f
    mov x0, x19
    ADDR x1, dw_s_us_nosnaps
    mov x2, #0
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

1:  ldr x0, [sp, #816]
    ldr x0, [x0]
    bl dw_stat_is_reg
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, dw_s_us_dbmiss
    mov x2, #0
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

2:  // Join db_snapshots with ","
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x22, #0
21: cmp x22, x21
    b.hs 22f
    cbz x22, 215f
    add x0, sp, #160
    mov w1, #','
    bl SYM(doc_sb_byte)
215: add x9, x20, x22, lsl #4
    add x0, sp, #160
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x22, x22, #1
    b 21b
22: add x0, sp, #160
    add x1, sp, #96                 // joined STR
    bl dw_sb_to_str

    // Check sha count mismatch
    ldr x9, [x19, #SA_SHAS_LEN]
    cbz x9, 3f
    cmp x9, x21
    b.eq 3f
    mov x0, x19
    ADDR x1, dw_s_us_shacnt
    add x2, sp, #96
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

3:  // Read, verify sha256, parse JSON for each snapshot -> envs DVEC
    stp xzr, xzr, [sp, #184]
    str xzr, [sp, #200]
    mov x22, #0
31: cmp x22, x21
    b.hs 40f
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x9]
    bl dw_has_path_traversal
    cbz x0, 32f
    mov x23, x0
    add x0, sp, #160
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_us_inv_snap
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, x23
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    add x1, sp, #144
    bl dw_sb_to_str
    add x9, x20, x22, lsl #4
    b 85f

32: ldr x10, [sp, #808]
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x10]
    ldp x2, x3, [x9]
    add x4, sp, #112                // snap_path
    bl dw_join_path
    ldr x0, [sp, #112]
    add x1, sp, #128                // snap_bytes
    bl SYM(file_map)
    cbz x0, 33f
    add x1, sp, #144
    bl SYM(error_os)
    add x0, sp, #160
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_us_rdsnap
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    add x1, sp, #144
    bl dw_sb_to_str
    add x9, sp, #112
    b 85f

33: ldr x9, [x19, #SA_SHAS_LEN]
    cmp x22, x9
    b.hs 34f
    ldp x0, x1, [sp, #128]
    add x2, sp, #144
    bl dw_sha256_prefixed
    ldr x9, [x19, #SA_SHAS_PTR]
    add x9, x9, x22, lsl #4
    ldp x0, x1, [sp, #144]
    ldp x2, x3, [x9]
    bl dw_str_eq
    cbnz x0, 34f
    add x0, sp, #160
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_us_shamis
    bl SYM(doc_sb_put_c)
    add x9, x20, x22, lsl #4
    add x0, sp, #160
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    add x1, sp, #144
    bl dw_sb_to_str
    add x9, sp, #112
    b 85f

34: add x0, sp, #184
    mov x1, #JV_SIZE
    bl dw_vec_push
    mov x23, x0                     // JSONV* slot
    ldp x0, x1, [sp, #128]
    mov x2, x23
    add x3, sp, #256
    bl SYM(jsonv_parse)
    cbz x0, 35f
    add x0, sp, #160
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, dw_s_us_psnap
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #(256 + JVE_MSG)]
    bl SYM(doc_sb_put)
    add x0, sp, #160
    add x1, sp, #144
    bl dw_sb_to_str
    add x9, sp, #112
    b 85f

35: ldr x9, [x23, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 84f
    // Validate schema_version == "br.doctor.db_snapshot.v1"
    mov x0, x23
    ADDR x1, dw_mf_00               // "schema_version"
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 84f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 84f
    ldp x0, x1, [x0, #JV_A]
    ADDR x2, dw_s_dbsnap_v1
    bl dw_str_eq_c
    cbz x0, 84f
    // Validate table ident
    mov x0, x23
    ADDR x1, dw_s_table
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, 84f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 84f
    ldp x0, x1, [x0, #JV_A]
    bl dw_is_safe_sql_ident
    cbz x0, 84f
    add x22, x22, #1
    b 31b

40: // Validate affected_tables contract
    ldr x9, [x19, #SA_ATBL_P]
    cbnz x9, 41f
    mov x0, x19
    ADDR x1, dw_s_us_noatbl
    add x2, sp, #96
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

41: // Split affected_tables by ',' into exp_tbls DVEC
    stp xzr, xzr, [sp, #232]
    str xzr, [sp, #248]
    ldp x22, x23, [x19, #SA_ATBL_P]
    mov x24, #0
411: cmp x24, x23
    b.hs 415f
    mov x25, x24
412: cmp x24, x23
    b.hs 413f
    ldrb w9, [x22, x24]
    cmp w9, #','
    b.eq 413f
    add x24, x24, #1
    b 412b
413: sub x10, x24, x25
    add x9, x22, x25
    stp x9, x10, [sp, #144]
    add x0, sp, #144
    bl SYM(text_trim)
    ldr x9, [sp, #152]
    cbz x9, 414f
    add x0, sp, #232
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
414: cmp x24, x23
    b.hs 415f
    add x24, x24, #1
    b 411b

415: // Count must match nsnaps and each table name & predicate must match
    ldr x9, [sp, #(232 + WV_LEN)]
    cmp x9, x21
    b.ne 84f
    ldp x9, x10, [x19, #SA_APRED_P]
    add x11, sp, #848
    stp x9, x10, [x11]
    cbz x9, 416f
    add x0, sp, #848
    bl SYM(text_trim)

416: // Open DB via ddb_open_walk + db_open_image + pager_open
    ldr x0, [sp, #816]
    ldr x0, [x0]
    add x1, sp, #800
    bl SYM(ddb_open_walk)
    ldr x23, [sp, #800]
    cbz x23, 83f

    // Build sorted issues_ids for orphan predicates
    stp xzr, xzr, [sp, #208]
    str xzr, [sp, #224]
    mov x0, x23
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 42f
    ldp x24, x25, [x0, #DTBL_ROWS]
417: cbz x25, 419f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #144
    bl dw_val_text
    cbz x0, 418f
    add x0, sp, #208
    mov x1, #16
    bl dw_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
418: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 417b
419: ldp x0, x1, [sp, #(208 + WV_PTR)]
    cmp x1, #2
    b.lo 42f
    bl SYM(strs_sort)

42: ldr x0, [sp, #816]
    ldr x0, [x0]
    add x1, sp, #416
    add x2, sp, #288
    bl dw_open_for_rows
    cbnz x0, 83f

    // Replay each snapshot envelope
    str xzr, [sp, #928]             // env_idx = 0
50: ldr x22, [sp, #928]
    cmp x22, x21
    b.hs 70f
    ldr x9, [sp, #(184 + WV_PTR)]
    mov x10, #JV_SIZE
    madd x23, x22, x10, x9          // env JSONV*

    // Verify table == exp_tbls[env_idx]
    mov x0, x23
    ADDR x1, dw_s_table
    mov x2, #5
    bl SYM(jsonv_get)
    ldp x24, x25, [x0, #JV_A]       // tbl_p, tbl_n
    ldr x9, [sp, #(232 + WV_PTR)]
    add x9, x9, x22, lsl #4
    mov x0, x24
    mov x1, x25
    ldp x2, x3, [x9]
    bl dw_str_eq
    cbz x0, 84f

    // Make NUL-terminated copy of tbl_name in [sp, #864]
    add x0, x25, #1
    bl SYM(arena_alloc)
    add x11, sp, #864
    stp x0, x25, [x11]
    mov x1, x24
    mov x2, x25
    bl dw_memcpy

    // Check predicate == rec_pred (trimmed)
    add x11, sp, #832
    stp xzr, xzr, [x11]
    mov x0, x23
    ADDR x1, dw_s_k_pred
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 51f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 51f
    ldp x9, x10, [x0, #JV_A]
    add x11, sp, #832
    stp x9, x10, [x11]
    add x0, sp, #832
    bl SYM(text_trim)
51: add x11, sp, #832
    ldp x0, x1, [x11]
    add x11, sp, #848
    ldp x2, x3, [x11]
    bl dw_str_eq
    cbz x0, 84f

    // Classify predicate mode: 0=all, 1=ehc, 2=dirty, 3=cmt, 4=lbl, 5=dep
    add x11, sp, #832
    ldp x24, x25, [x11]
    cbnz x25, 511f
    mov x9, #0
    b 52f
511: mov x0, x24
    mov x1, x25
    ADDR x2, dw_pred_ehc
    bl dw_str_eq_c
    cbnz x0, 512f
    mov x0, x24
    mov x1, x25
    ADDR x2, dw_pred_dirty
    bl dw_str_eq_c
    cbnz x0, 513f
    mov x0, x24
    mov x1, x25
    ADDR x2, dw_pred_cmt
    bl dw_str_eq_c
    cbnz x0, 514f
    mov x0, x24
    mov x1, x25
    ADDR x2, dw_pred_lbl
    bl dw_str_eq_c
    cbnz x0, 515f
    mov x0, x24
    mov x1, x25
    ADDR x2, dw_pred_dep
    bl dw_str_eq_c
    cbnz x0, 516f
    b 82f                           // unsupported predicate!
512: mov x9, #1
    b 52f
513: mov x9, #2
    b 52f
514: mov x9, #3
    b 52f
515: mov x9, #4
    b 52f
516: mov x9, #5
52: str x9, [sp, #936]

    // Find tbl_root in pager
    add x0, sp, #288
    add x11, sp, #864
    ldp x1, x2, [x11]
    bl dw_pager_find_root
    cbz w0, 82f
    str x0, [sp, #880]

    // 1) DELETE matching rows from live table
    ldr x0, [sp, #800]              // DDB*
    add x11, sp, #864
    ldp x1, x2, [x11]
    bl dw_find_ddb_table
    cbz x0, 58f
    ldp x24, x25, [x0, #DTBL_ROWS]
53: cbz x25, 58f
    ldr x26, [sp, #936]             // pred_mode
    cbz x26, 56f                    // 0 = delete all
    cmp x26, #1
    b.ne 54f
    // mode 1: metadata key = 'jsonl_content_hash'
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #144
    bl dw_val_text
    cbz x0, 57f
    ldp x0, x1, [sp, #144]
    ADDR x2, dw_s_k_jl_chash
    bl dw_str_eq_c
    cbz x0, 57f
    b 56f
54: // mode 2..5: orphan predicate
    mov x2, #0
    cmp x26, #3
    mov x9, #1
    csel x2, x9, x2, eq             // comments uses col 1
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    add x3, sp, #144
    bl dw_val_text
    cbz x0, 56f
    ldp x0, x1, [sp, #(208 + WV_PTR)]
    ldp x2, x3, [sp, #144]
    bl dw_sorted_has_str
    cbz x0, 56f
    cmp x26, #5
    b.ne 57f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #144
    bl dw_val_text
    cbz x0, 56f
    ldp x0, x1, [sp, #144]
    bl SYM(id_like_external)        // br asks with LIKE, which knows no capitals
    cbnz x0, 57f
    ldp x0, x1, [sp, #(208 + WV_PTR)]
    ldp x2, x3, [sp, #144]
    bl dw_sorted_has_str
    cbnz x0, 57f
56: add x0, sp, #288
    ldr x1, [sp, #864]
    ldr w2, [sp, #880]
    mov x3, x24
    bl dw_drop_row_and_indexes
    tbnz x0, #63, 82f
57: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 53b

58: // 2) INSERT rows from snapshot envelope
    mov x0, x23
    ADDR x1, dw_s_k_columns
    mov x2, #7
    bl SYM(jsonv_get)
    cbz x0, 82f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 82f
    ldp x9, x10, [x0, #JV_A]
    str x9, [sp, #952]              // cols_jv_arr
    str x10, [sp, #944]             // ncols

    mov x0, x23
    ADDR x1, dw_s_k_rows
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, 82f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 82f
    ldp x9, x10, [x0, #JV_A]
    str x9, [sp, #960]              // rows_jv_arr
    str x10, [sp, #968]             // rows_jv_cnt
    cbz x10, 69f

    // Determine pk_rowid_flag (1 for comments/events/gate_result_history/capacity_exemption_history)
    ldr x0, [sp, #864]
    ADDR x1, dw_ct_06               // "comments"
    bl SYM(c_equal)
    str x0, [sp, #920]

    // Get current max rowid
    add x0, sp, #288
    ldr w1, [sp, #880]
    add x2, sp, #888
    bl SYM(table_last)

    mov x24, #0                     // row index
60: ldr x9, [sp, #968]
    cmp x24, x9
    b.hs 69f
    ldr x10, [sp, #960]
    mov x11, #JV_SIZE
    madd x25, x24, x11, x10         // row JSONV*
    ldr x9, [x25, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 82f

    // Allocate DB_VAL[ncols]
    ldr x26, [sp, #944]             // ncols
    mov x9, #DV_SIZE
    mul x0, x26, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x27, x0                     // vals*

    mov x28, #0                     // col idx
61: cmp x28, x26
    b.hs 64f
    ldr x9, [sp, #952]
    mov x10, #JV_SIZE
    madd x10, x28, x10, x9
    ldr x11, [x10, #JV_KIND]
    cmp x11, #JV_STR
    b.ne 82f
    mov x0, x25
    ldp x1, x2, [x10, #JV_A]        // col_name
    bl SYM(jsonv_get)
    mov x9, #DV_SIZE
    madd x1, x28, x9, x27           // &vals[col]
    cbz x0, 62f                     // missing -> DB_VAL_NULL (already zeroed)
    bl dw_jsonv_to_dbval
    tbnz x0, #63, 82f
62: add x28, x28, #1
    b 61b

64: // Compute rowid & handle INTEGER PRIMARY KEY col 0
    ldr x9, [sp, #920]
    cbz x9, 65f
    ldr x10, [x27, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 65f
    ldr x11, [x27, #DV_INT]         // explicit rowid
    stp xzr, xzr, [x27, #0]
    str xzr, [x27, #16]             // col 0 stored as NULL in record
    b 66f
65: ldr x11, [sp, #888]
    add x11, x11, #1
    str x11, [sp, #888]
66: str x11, [sp, #(896 + DROW_ROWID)]
    str x27, [sp, #(896 + DROW_VALS)]
    str x26, [sp, #(896 + DROW_NCOLS)]
    add x0, sp, #288
    ldr x1, [sp, #864]
    ldr w2, [sp, #880]
    add x3, sp, #896
    bl dw_insert_row_and_indexes
    tbnz x0, #63, 82f
    add x24, x24, #1
    b 60b

69: ldr x22, [sp, #928]
    add x22, x22, #1
    str x22, [sp, #928]
    b 50b

70: // Commit atomically!
    add x0, sp, #672
    mov x1, #SU_SIZE
    bl dw_memzero
    ldr x0, [sp, #816]              // target STR*
    add x1, sp, #(672 + SU_DIR)
    bl dw_parent_dir
    ldr x11, [sp, #816]
    ldp x9, x10, [x11]
    add x12, sp, #(672 + SU_DB)
    stp x9, x10, [x12]
    ADDR x9, SYM(g_keep)
    stp xzr, xzr, [x9]
    add x0, sp, #288
    add x1, sp, #672
    mov x2, #0
    bl SYM(pager_commit)
    cbnz x0, 82f

    mov x0, x19
    ADDR x1, dw_s_us_restored
    add x2, sp, #96
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

82: mov x0, x19
    ADDR x1, dw_s_us_replay_err
    add x2, sp, #96
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

83: mov x0, x19
    ADDR x1, dw_s_us_opendb_err
    mov x2, #0
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

84: mov x0, x19
    ADDR x1, dw_s_us_snap_bad
    add x2, sp, #96
    ldr x3, [sp, #824]
    bl dw_make_undo_step_c
    b 99f

85: // Custom error in [sp, #144], bak STR* in x9
    ldr x10, [sp, #824]
    ldp x11, x12, [x19, #SA_PATH_P]
    stp x11, x12, [x10, #US_PATH_P]
    ldp x11, x12, [x19, #SA_OP_P]
    stp x11, x12, [x10, #US_OP_P]
    ldp x11, x12, [sp, #144]
    stp x11, x12, [x10, #US_ST_P]
    ldp x11, x12, [x9]
    stp x11, x12, [x10, #US_BAK_P]

99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1024
    ret

// dw_undo_restore_one(x0=REPAIR_SESS* undo_sess, x1=STR* run_dir, x2=STR* backups_dir, x3=STORED_ACTION* rec, x4=UNDO_STEP* out)
dw_undo_restore_one:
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
    // [sp, #192..207] rel_bak STR
    // [sp, #208..223] tmp STR / sha STR
    // [sp, #224..247] SBUF
    // [sp, #248..255] bak_mode (u64, -1 if none)
    // [sp, #368..]    stat1, [sp, #(368+STAT_STRUCT)..] stat2
    mov x19, x0                     // undo_sess (RS_REPO_P = repo_root)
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

1:  ldp x0, x1, [x19, #RS_REPO_P]
    ldp x2, x3, [x22, #SA_PATH_P]
    add x4, sp, #80                 // target
    bl dw_join_path

    // Validate rel_backup
    ldp x9, x10, [x22, #SA_BPATH_P]
    cbnz x9, 2f
    ldp x9, x10, [x22, #SA_PATH_P]
2:  stp x9, x10, [sp, #192]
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
    ldp x2, x3, [sp, #192]
    add x4, sp, #96                 // backup
    bl dw_join_path

    // 2. op == "rename"
    ldp x0, x1, [x22, #SA_OP_P]
    ADDR x2, dw_s_op_rename
    bl dw_str_eq_c
    cbz x0, 30f
    ldr x9, [x22, #SA_RTO_P]
    cbnz x9, 5f
    mov x0, x22
    ADDR x1, dw_s_us_noop
    mov x2, #0
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

5:  mov x0, x22
    add x1, sp, #96
    add x2, sp, #112
    mov x3, x23
    bl dw_read_verified_backup
    cbz x0, 99f

    ldp x24, x25, [x22, #SA_RTO_P]
    cbz x25, 11f
    ldrb w9, [x24]
    CMP_ABS x24, w9
    b.eq 10f
    mov x0, x24
    mov x1, x25
    ldp x2, x3, [x20]
    bl dw_path_starts_with
    cbnz x0, 10f
11: ldp x0, x1, [x19, #RS_REPO_P]
    mov x2, x24
    mov x3, x25
    add x4, sp, #144
    bl dw_join_path
    b 12f
10: add x0, x25, #1
    bl SYM(arena_alloc)
    stp x0, x25, [sp, #144]
    mov x1, x24
    mov x2, x25
    bl dw_memcpy

12: add x0, sp, #144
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

13: add x0, sp, #224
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

14: ldr x0, [sp, #144]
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

155: // Un-rename cand -> target via dw_mutate_file
    mov x0, x19
    add x1, sp, #144
    mov x2, #MUT_RENAME
    add x3, sp, #80
    mov x4, #0
    bl dw_mutate_file
    cbz x0, 156f
    add x25, x22, #SA_RTO_P
    b 88f
156: mov x0, x22
    ADDR x1, dw_s_us_restored
    add x2, x22, #SA_RTO_P
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

16: // Quarantined file missing -> check idempotence, else write backup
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
17: mov x24, #0644
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, 175f
    add x9, sp, #368
    DW_LOAD_MODE w24, x9
    and w24, w24, #07777
175: mov x0, x19
    add x1, sp, #80
    mov x2, #MUT_WRITE_MODE
    add x3, sp, #112
    mov x4, x24
    bl dw_mutate_file
    cbz x0, 176f
    add x25, sp, #96
    b 88f
176: mov x0, x22
    ADDR x1, dw_s_us_restored
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

30: // 3. op == "db_exec"
    ldp x0, x1, [x22, #SA_OP_P]
    ADDR x2, dw_s_op_dbexec
    bl dw_str_eq_c
    cbz x0, 50f
    add x0, x19, #RS_REPO_P
    mov x1, x22
    add x2, sp, #80
    mov x3, x23
    bl dw_undo_restore_db_exec
    b 99f

50: // 4. Default file / chmod / legacy_op restore
    mov x0, x22
    add x1, sp, #96
    add x2, sp, #112
    mov x3, x23
    bl dw_read_verified_backup
    cbz x0, 99f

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

51: // Check if live bytes match backup bytes
    mov x26, #0                     // bytes_match
    ldr x0, [sp, #80]
    add x1, sp, #128
    bl SYM(file_map)
    cbnz x0, 55f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #112]
    bl dw_str_eq
    cbz x0, 55f
    mov x26, #1                     // bytes_match = 1
    ldr x24, [sp, #248]             // bak_mode
    tbnz x24, #63, 54f
    ldr x0, [sp, #80]
    add x1, sp, #(368 + STAT_STRUCT)
    bl SYM(sys_stat)
    tbnz x0, #63, 53f
    add x9, sp, #(368 + STAT_STRUCT)
    DW_LOAD_MODE w10, x9
    and w10, w10, #07777
    cmp x10, x24
    b.eq 54f
53: // Bytes match, mode differs: if op == "chmod" && bak_mode >= 0 -> Op::Chmod
    ldp x0, x1, [x22, #SA_OP_P]
    ADDR x2, dw_s_op_chmod
    bl dw_str_eq_c
    cbz x0, 55f
    mov x0, x19
    add x1, sp, #80
    mov x2, #MUT_CHMOD
    ldr x3, [sp, #248]
    mov x4, #0
    bl dw_mutate_file
    cbz x0, 56f
    add x25, sp, #96
    b 88f

54: mov x0, x22
    ADDR x1, dw_s_us_idemp
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

55: // WriteFile with backup_bytes and backup_mode (fallback 0644)
    ldr x24, [sp, #248]
    mov x9, #0644
    tbnz x24, #63, 551f
    mov x9, x24
551: mov x0, x19
    add x1, sp, #80
    mov x2, #MUT_WRITE_MODE
    add x3, sp, #112
    mov x4, x9
    bl dw_mutate_file
    cbz x0, 56f
    add x25, sp, #96
    b 88f

56: mov x0, x22
    ADDR x1, dw_s_us_restored
    add x2, sp, #96
    mov x3, x23
    bl dw_make_undo_step_c
    b 99f

88: // failed_mutate:<os_err> (x0=-errno, x25=bak STR*)
    add x1, sp, #208
    bl SYM(error_os)
    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, dw_s_us_fmut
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
    ldp x9, x10, [x25]
    stp x9, x10, [x23, #US_BAK_P]

99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT + STAT_STRUCT)
    ret

// dw_mark_report_undone(x0=STR* run_dir, x1=STR* run_id)
// Atomically writes {"run_id": "<run_id>", "undone_at": "<RFC3339>"} to <run_dir>/report.json via file_put_mode.
// dw_mark_report_undone(x0=STR* run_dir, x1=STR* run_id)
// Preserves existing JSON object fields in report.json, updates run_id and undone_at (+00:00), writes atomically.
dw_mark_report_undone:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   report_path STR
    // [sp, #80..95]   now DATE
    // [sp, #96..111]  iso STR
    // [sp, #112..135] SBUF
    // [sp, #136..151] existing_map STR
    // [sp, #152..175] JSONV root (24B)
    // [sp, #176..207] JSONV_ERR jerr (32B)
    // [sp, #208..223] tmp_val STR
    mov x19, x0                     // run_dir
    mov x20, x1                     // run_id

    mov x0, x19
    ADDR x1, dw_s_report_json
    add x2, sp, #64
    bl dw_join_c

    add x0, sp, #80
    bl dw_fill_now
    add x0, sp, #80
    add x1, sp, #96
    bl SYM(date_format_chrono)      // +00:00 RFC3339

    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, dw_s_obj_open_nl
    bl SYM(doc_sb_put_c)

    // Preserve any existing JSON object fields other than "run_id" and "undone_at"
    ldr x0, [sp, #64]
    add x1, sp, #136
    bl SYM(file_map)
    cbnz x0, 20f
    ldp x0, x1, [sp, #136]
    cbz x1, 20f
    add x2, sp, #152
    add x3, sp, #176
    bl SYM(jsonv_parse)
    cbnz x0, 20f
    ldr x9, [sp, #(152 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 20f
    ldp x21, x22, [sp, #(152 + JV_A)] // JVKV* arr, n
    mov x23, #0
10: cmp x23, x22
    b.hs 20f
    mov x9, #JVKV_SIZE
    madd x24, x23, x9, x21
    ldp x0, x1, [x24, #JVKV_KEY_P]
    ADDR x2, dw_s_k_run_id
    bl dw_str_eq_c
    cbnz x0, 19f
    ldp x0, x1, [x24, #JVKV_KEY_P]
    ADDR x2, dw_s_k_undone_at
    bl dw_str_eq_c
    cbnz x0, 19f
    add x0, sp, #112
    ADDR x1, dw_s_ind2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x24, #JVKV_KEY_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_colon_sp
    bl SYM(doc_sb_put_c)
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    add x0, x24, #JVKV_VAL
    bl SYM(jsonv_write)
    mov x0, x19
    add x1, sp, #208
    bl SYM(out_taken)
    add x0, sp, #112
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
19: add x23, x23, #1
    b 10b

20: add x0, sp, #112
    ADDR x1, dw_s_ru_j1_bare
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_ru_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, dw_s_nl_rbrace
    bl SYM(doc_sb_put_c)

    ldr x0, [sp, #64]
    ldp x1, x2, [sp, #(112 + WV_PTR)]
    mov x3, #0                      // as the umask has it
    bl SYM(file_put_mode)

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// ============================================================================
// SECTION 14: Live `doctor migrate-schema` (plan v13..18, apply, heal, undo)
// ============================================================================

// MIG_BUILD_ARGS (48 bytes)
#define MBA_OLD_DDB     0
#define MBA_FROM_VER    8
#define MBA_MARKED_AT   16      // STR*
#define MBA_OLD_FCC     24      // u64
#define MBA_PAGER_OUT   32
#define MBA_DB_OUT      40
#define MBA_SIZE        48

// MIG_APPLY_RES (64 bytes)
#define MAR_RUNID_P     0
#define MAR_RUNID_N     8
#define MAR_FB_P        16
#define MAR_FB_N        24
#define MAR_FROM_VER    32
#define MAR_EXIT_CODE   40
#define MAR_SIZE        48

// dw_ddb_table_has_col_in_sql(x0=DDB*, x1=tbl_cstr, x2=col_cstr) -> 1 or 0
dw_ddb_table_has_col_in_sql:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldr x19, [x0, #DDB_SCHEMAS]
    ldr x20, [x0, #DDB_NSCHEMAS]
    mov x21, x1                     // tbl_cstr
    mov x22, x2                     // col_cstr
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    mov x9, #DS_SIZE
    madd x24, x23, x9, x19
    ldp x0, x1, [x24, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbz x0, 2f
    ldp x0, x1, [x24, #DS_NAME_P]
    mov x2, x21
    bl dw_str_eq_c
    cbz x0, 2f
    ldp x0, x1, [x24, #DS_SQL_P]
    mov x2, x22
    bl dw_contains_c
    b 10f
2:  add x23, x23, #1
    b 1b
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_raw_family_witness(x0=STR* db_path, x1=RAW_COMP comps[4]) -> 0 ok, -1 err
dw_raw_family_witness:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db_path
    mov x20, x1                     // comps[4]
    ADDR x21, dw_raw_sfxs
    mov x22, #0
1:  cmp x22, #4
    b.hs 8f
    mov x0, x19
    ldr x1, [x21, x22, lsl #3]
    mov x9, #RC_SIZE
    madd x2, x22, x9, x20
    bl dw_raw_comp_witness_ok
    cbnz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_logical_witness(x0=DDB*, x1=LOG_WIT* out) -> 0 ok, NOT_MINE err
// Computes exact br LogicalDatabaseWitness (supports v13..19 canonical tables).
dw_logical_witness:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  DVEC schema_buf
    // [sp, #120..143] DVEC contents_buf
    // [sp, #144..167] DVEC tmp_sb
    // [sp, #168..191] DVEC tbl_buf
    // [sp, #192..215] DVEC row_encs
    // [sp, #216..239] DB_VAL tmp_val
    // [sp, #240..255] STR fp_tmp
    // [sp, #256..263] col_count
    // [sp, #264..271] int_pk_col0
    // [sp, #272..287] sorted_tnames (ptr, n)
    // [sp, #288..295] issues_has_prereq (u64)
    mov x19, x0                     // ddb
    mov x20, x1                     // LOG_WIT*

    mov x0, x20
    mov x1, #LW_SIZE
    bl dw_memzero

    mov x0, x19
    add x1, x20, #LW_IC_P
    bl dw_mig_integrity
    cbnz x0, 97f
    ldr w9, [x19, #DDB_EFF_UVER]
    uxtw x9, w9
    str x9, [x20, #LW_UVER]

    mov x0, x19
    ADDR x1, dw_s_issues
    ADDR x2, dw_sm_col_prereq
    bl dw_ddb_table_has_col_in_sql
    str x0, [sp, #288]

    // 1) schema_sha256: sort pointers to DDB_SCHEMA rows by (type, name, tbl, sql)
    ldr x23, [x19, #DDB_NSCHEMAS]
    lsl x0, x23, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x25, [x19, #DDB_SCHEMAS]
    mov x26, #0
1:  cmp x26, x23
    b.hs 2f
    mov x9, #DS_SIZE
    madd x10, x26, x9, x25
    str x10, [x24, x26, lsl #3]
    add x26, x26, #1
    b 1b
2:  mov x26, #1
3:  cmp x26, x23
    b.hs 6f
    ldr x27, [x24, x26, lsl #3]
    sub x28, x26, #1
4:  tbnz x28, #63, 5f
    ldr x0, [x24, x28, lsl #3]
    mov x1, x27
    bl dw_schema_row_cmp
    cmp x0, #0
    b.le 5f
    ldr x9, [x24, x28, lsl #3]
    add x10, x28, #1
    str x9, [x24, x10, lsl #3]
    sub x28, x28, #1
    b 4b
5:  add x10, x28, #1
    str x27, [x24, x10, lsl #3]
    add x26, x26, #1
    b 3b

6:  add x0, sp, #96
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x26, #0
7:  cmp x26, x23
    b.hs 9f
    ldr x25, [x24, x26, lsl #3]
    mov x27, #0
8:  cmp x27, #3
    b.hs 85f
    str xzr, [sp, #(144 + WV_LEN)]
    add x10, x25, x27, lsl #4
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(216 + DV_TYPE)]
    ldp x9, x11, [x10]
    stp x9, x11, [sp, #(216 + DV_PTR)]
    add x0, sp, #144
    add x1, sp, #216
    bl dw_encode_raw_val
    add x0, sp, #96
    ldp x1, x2, [sp, #(144 + WV_PTR)]
    bl dw_sb_sized
    add x27, x27, #1
    b 8b
85: ldp x0, x1, [x25, #DS_SQL_P]
    add x2, sp, #240
    bl dw_ddl_token_fingerprint
    add x0, sp, #96
    ldp x1, x2, [sp, #240]
    bl dw_sb_sized
    add x26, x26, #1
    b 7b

9:  ldp x0, x1, [sp, #(96 + WV_PTR)]
    bl dw_sha256_hex
    str x0, [x20, #LW_SCHEMA_P]

    // 2) Collect & sort all type=="table" names
    add x0, sp, #120
    mov x1, #4096
    bl SYM(doc_sb_init)
    ldr x23, [x19, #DDB_NSCHEMAS]
    lsl x0, x23, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
    ldr x26, [x19, #DDB_SCHEMAS]
    mov x27, #0
10: cmp x27, x23
    b.hs 11f
    mov x9, #DS_SIZE
    madd x28, x27, x9, x26
    ldp x0, x1, [x28, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbz x0, 105f
    ldp x9, x10, [x28, #DS_NAME_P]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
105: add x27, x27, #1
    b 10b
11: mov x0, x24
    mov x1, x25
    bl SYM(doc_sort_strs)
    stp x24, x25, [sp, #272]

    mov x23, #0                     // ti
12: ldp x24, x25, [sp, #272]
    cmp x23, x25
    b.hs 20f
    add x26, x24, x23, lsl #4       // STR* tname
    ldp x0, x1, [x26]
    add x2, sp, #256
    add x3, sp, #264
    bl dw_canon_table_info
    cbz x0, 97f
    // Adjust issues col_count to 38 when prerequisites column is absent (v13..17)
    ldp x0, x1, [x26]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbz x0, 125f
    ldr x9, [sp, #288]
    cbnz x9, 125f
    mov x9, #38
    str x9, [sp, #256]
125: mov x0, x19
    ldp x1, x2, [x26]
    bl dw_find_ddb_table
    cbz x0, 97f
    mov x27, x0                     // DDB_TABLE*

    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    mov x28, #0                     // ri
13: ldr x9, [x27, #DTBL_NROWS]
    cmp x28, x9
    b.hs 16f
    str xzr, [sp, #(144 + WV_LEN)]
    ldr x9, [x27, #DTBL_ROWS]
    mov x10, #DROW_SIZE
    madd x22, x28, x10, x9          // DDB_ROW*
    mov x25, #0                     // ci
14: ldr x9, [sp, #256]              // col_count
    cmp x25, x9
    b.hs 15f
    cbnz x25, 142f
    ldr x9, [sp, #264]              // int_pk_col0
    cbz x9, 142f
    ldr x9, [x22, #DROW_NCOLS]
    cbz x9, 141f
    ldr x10, [x22, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cbnz x11, 142f
141: mov x9, #DB_VAL_INT
    str x9, [sp, #(216 + DV_TYPE)]
    ldr x9, [x22, #DROW_ROWID]
    str x9, [sp, #(216 + DV_INT)]
    add x0, sp, #144
    add x1, sp, #216
    bl dw_encode_raw_val
    b 149f
142: ldr x9, [x22, #DROW_NCOLS]
    cmp x25, x9
    b.lo 145f
    cmp x25, #38
    b.ne 143f
    ldp x0, x1, [x26]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbz x0, 143f
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(216 + DV_TYPE)]
    stp xzr, xzr, [sp, #(216 + DV_PTR)]
    add x0, sp, #144
    add x1, sp, #216
    bl dw_encode_raw_val
    b 149f
143: str xzr, [sp, #(216 + DV_TYPE)]
    add x0, sp, #144
    add x1, sp, #216
    bl dw_encode_raw_val
    b 149f
145: ldr x10, [x22, #DROW_VALS]
    mov x11, #DV_SIZE
    madd x1, x25, x11, x10
    add x0, sp, #144
    bl dw_encode_raw_val
149: add x25, x25, #1
    b 14b

15: add x0, sp, #192
    mov x1, #16
    bl dw_vec_push
    mov x1, x0
    add x0, sp, #144
    bl dw_sb_to_str
    add x28, x28, #1
    b 13b

16: ldp x0, x1, [sp, #(192 + WV_PTR)]
    bl SYM(doc_sort_strs)
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ldp x1, x2, [x26]
    bl dw_sb_sized
    ldp x24, x25, [sp, #(192 + WV_PTR)]
    mov x28, #0
17: cmp x28, x25
    b.hs 18f
    add x22, x24, x28, lsl #4
    add x0, sp, #168
    ldp x1, x2, [x22]
    bl dw_sb_sized
    add x0, sp, #120
    ldp x1, x2, [x26]
    bl dw_sb_sized
    add x0, sp, #120
    ldp x1, x2, [x22]
    bl dw_sb_sized
    add x28, x28, #1
    b 17b
18: ldp x0, x1, [sp, #(168 + WV_PTR)]
    bl dw_sha256_hex
    mov x28, x0
    add x0, x20, #LW_TBLS_PTR
    mov x1, #TW_SIZE
    bl dw_vec_push
    ldp x9, x10, [x26]
    stp x9, x10, [x0, #TW_NAME]
    str x25, [x0, #TW_COUNT]
    str x28, [x0, #TW_SHA_P]
    add x23, x23, #1
    b 12b

20: ldp x0, x1, [sp, #(120 + WV_PTR)]
    bl dw_sha256_hex
    str x0, [x20, #LW_CONT_P]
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

// dw_build_mig_forecast(x0=DDB*, x1=from_ver, x2=MIG_FORECAST* out)
dw_build_mig_forecast:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // ddb
    mov x20, x1                     // from_ver
    mov x21, x2                     // out
    mov x0, x21
    mov x1, #MF_SIZE
    bl dw_memzero
    str x20, [x21, #MF_FROM]
    mov x9, #19
    str x9, [x21, #MF_TO]
    cmp x20, #13
    b.ne 1f
    mov x0, x19
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 1f
    ldr x9, [x0, #DTBL_NROWS]
    str x9, [x21, #MF_CHASH_CNT]
1:  mov x0, x19
    ADDR x1, dw_ct_12               // "gate_result_history"
    mov x2, #19
    bl dw_find_ddb_table
    cmp x0, #0
    cset x9, eq
    str x9, [x21, #MF_GATE_HIST]
    cmp x20, #18
    cset x9, lo
    str x9, [x21, #MF_PREREQ_ADD]
    mov x9, #1
    str x9, [x21, #MF_DEP_KEY]
    str x9, [x21, #MF_POST_MAINT]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_compute_plan_token(x0=STR* db_path, x1=LOG_WIT*, x2=MIG_FORECAST*, x3=char hex65_out[65])
dw_compute_plan_token:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]  DVEC sb (24B)
    // [sp, #88..119] raw sha256 (32B)
    mov x19, x0                     // db_path
    mov x20, x1                     // lw
    mov x21, x2                     // mf
    mov x22, x3                     // hex65_out

    add x0, sp, #64
    mov x1, #2048
    bl SYM(doc_sb_init)

    add x0, sp, #64
    ADDR x1, dw_sm_pt_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #MF_FROM]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #MF_TO]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x20, #LW_UVER]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20, #LW_IC_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x20, #LW_SCHEMA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x20, #LW_CONT_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_8
    bl SYM(doc_sb_put_c)

    // tables array (compact)
    ldp x23, x24, [x20, #LW_TBLS_PTR]
    mov x19, #0                     // i (x19 free now)
1:  cmp x19, x24
    b.hs 2f
    cbz x19, 11f
    add x0, sp, #64
    mov w1, #','
    bl SYM(doc_sb_byte)
11: add x9, x23, x19, lsl #5        // TW_SIZE=32
    add x0, sp, #64
    ADDR x1, dw_sm_pt_t1
    bl SYM(doc_sb_put_c)
    add x9, x23, x19, lsl #5
    add x0, sp, #64
    ldp x1, x2, [x9, #TW_NAME]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_t2
    bl SYM(doc_sb_put_c)
    add x9, x23, x19, lsl #5
    add x0, sp, #64
    ldr x1, [x9, #TW_COUNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_t3
    bl SYM(doc_sb_put_c)
    add x9, x23, x19, lsl #5
    add x0, sp, #64
    ldr x1, [x9, #TW_SHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x19, x19, #1
    b 1b

2:  // forecast (compact, skipping false bool fields!)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #MF_FROM]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #MF_TO]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f3
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldr x1, [x21, #MF_CHASH_CNT]
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f4
    bl SYM(doc_sb_put_c)
    ldr x9, [x21, #MF_GATE_HIST]
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x9, #0
    csel x1, x1, x10, ne
    add x0, sp, #64
    bl SYM(doc_sb_put_c)
    ldr x9, [x21, #MF_PREREQ_ADD]
    cbz x9, 21f
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f5
    bl SYM(doc_sb_put_c)
21: ldr x9, [x21, #MF_DEP_KEY]
    cbz x9, 22f
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f6
    bl SYM(doc_sb_put_c)
22: ldr x9, [x21, #MF_POST_MAINT]
    cbz x9, 23f
    add x0, sp, #64
    ADDR x1, dw_sm_pt_f7
    bl SYM(doc_sb_put_c)
23: add x0, sp, #64
    ADDR x1, dw_sm_pt_end
    bl SYM(doc_sb_put_c)

    ldp x0, x1, [sp, #(64 + WV_PTR)]
    add x2, sp, #88
    bl SYM(sha256)
    add x0, sp, #88
    mov x1, x22
    bl SYM(hex32)
    strb wzr, [x22, #64]

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_emit_raw_witness_json(x0=DVEC* sb, x1=RAW_COMP comps[4])
// Pretty-prints `{ "components": [ ... ] }` at top-level field indent 2 (same as plan.v1 / prepared / applied / undo).
dw_emit_raw_witness_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sb
    mov x20, x1                     // comps[4]
    ADDR x1, dw_sm_rw_open
    bl SYM(doc_sb_put_c)
    mov x21, #0
1:  cmp x21, #4
    b.hs 2f
    cbz x21, 11f
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
11: mov x9, #RC_SIZE
    madd x22, x21, x9, x20
    mov x0, x19
    ADDR x1, dw_s_plan_rc1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x22, #RC_SUF]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_plan_rc2
    bl SYM(doc_sb_put_c)
    ldr x9, [x22, #RC_PRESENT]
    cbnz x9, 12f
    mov x0, x19
    ADDR x1, dw_s_plan_rc_abs
    bl SYM(doc_sb_put_c)
    b 15f
12: mov x0, x19
    ADDR x1, dw_s_plan_rc_len
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x22, #RC_LEN]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_plan_rc_sha
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x22, #RC_SHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_plan_rc_mode
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x22, #RC_MODE]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_plan_rc_end
    bl SYM(doc_sb_put_c)
15: add x21, x21, #1
    b 1b
2:  mov x0, x19
    ADDR x1, dw_sm_rw_close
    bl SYM(doc_sb_put_c)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_emit_logical_witness_json(x0=DVEC* sb, x1=LOG_WIT* lw)
dw_emit_logical_witness_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // sb
    mov x20, x1                     // lw
    ADDR x1, dw_sm_lw_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #LW_UVER]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_sm_lw_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #LW_IC_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_lw_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #LW_SCHEMA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_plan_j4
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #LW_CONT_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_lw_4
    bl SYM(doc_sb_put_c)

    ldp x21, x22, [x20, #LW_TBLS_PTR]
    cbnz x22, 1f
    mov x0, x19
    ADDR x1, dw_s_empty_arr
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_sm_obj_c2
    bl SYM(doc_sb_put_c)
    b 9f
1:  mov x0, x19
    ADDR x1, dw_s_arr_open_nl
    bl SYM(doc_sb_put_c)
    mov x23, #0
2:  cmp x23, x22
    b.hs 3f
    cbz x23, 21f
    mov x0, x19
    ADDR x1, dw_s_comma_nl
    bl SYM(doc_sb_put_c)
21: add x9, x21, x23, lsl #5
    mov x0, x19
    ADDR x1, dw_s_plan_tw1
    bl SYM(doc_sb_put_c)
    add x9, x21, x23, lsl #5
    mov x0, x19
    ldp x1, x2, [x9, #TW_NAME]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_plan_tw2
    bl SYM(doc_sb_put_c)
    add x9, x21, x23, lsl #5
    mov x0, x19
    ldr x1, [x9, #TW_COUNT]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_s_plan_tw3
    bl SYM(doc_sb_put_c)
    add x9, x21, x23, lsl #5
    mov x0, x19
    ldr x1, [x9, #TW_SHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_s_plan_rc_end
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 2b
3:  mov x0, x19
    ADDR x1, dw_sm_rw_close
    bl SYM(doc_sb_put_c)
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_emit_forecast_json(x0=DVEC* sb, x1=MIG_FORECAST* mf, x2=is_effects)
dw_emit_forecast_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // sb
    mov x20, x1                     // mf
    mov x21, x2                     // is_effects
    ADDR x1, dw_sm_fc_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #MF_FROM]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_sm_fc_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #MF_TO]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_sm_fc_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #MF_CHASH_CNT]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, dw_sm_fc_4
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #MF_GATE_HIST]
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x9, #0
    csel x1, x1, x10, ne
    mov x0, x19
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #MF_PREREQ_ADD]
    cbz x9, 1f
    mov x0, x19
    ADDR x1, dw_sm_fc_5
    bl SYM(doc_sb_put_c)
1:  ldr x9, [x20, #MF_DEP_KEY]
    cbz x9, 2f
    mov x0, x19
    ADDR x1, dw_sm_fc_6
    bl SYM(doc_sb_put_c)
2:  ldr x9, [x20, #MF_POST_MAINT]
    cbz x9, 3f
    mov x0, x19
    ADDR x1, dw_sm_fc_7f
    ADDR x10, dw_sm_fc_7e
    cmp x21, #0
    csel x1, x10, x1, ne
    bl SYM(doc_sb_put_c)
3:  mov x0, x19
    ADDR x1, dw_sm_obj_c2
    bl SYM(doc_sb_put_c)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_shape_skip(x0=STR *text, x1=cstr) -> 1 and the text goes on behind it, if it begins with it. 0 otherwise
dw_shape_skip:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x2, x1
    ldp x0, x1, [x19]
    bl dw_starts_with_c
    cbz x0, 9f
    mov x0, x20
    bl dw_c_len
    ldp x9, x10, [x19]
    add x9, x9, x0
    sub x10, x10, x0
    stp x9, x10, [x19]
    mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

#define SH_NAME 0
#define SH_TBL 8
#define SH_HASH 16
#define SH_UNIQUE 24
#define SH_FROM 25
#define SH_TO 26
#define SH_SIZE 32
// what is known of a row of sqlite_master
#define SR_FP 0                         // STR: its definition's words, behind "create table"
#define SR_KIND 16                      // 0 as br's releases made it, 1 only the name is br's, 2 somebody else's, 3 as they made it for another schema
#define SR_SIZE 24

// dw_shape_row(x0=const DDB_SCHEMA *, x1=schema version, x2=SR *out) -> its number in dw_shapes, or -1
dw_shape_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    str xzr, [x21, #SR_KIND]
    ldp x0, x1, [x19, #DS_SQL_P]
    cbz x1, 8f                      // the engine makes it itself, for its table
    mov x9, #2
    str x9, [x21, #SR_KIND]
    mov x2, x21
    bl dw_ddl_token_fingerprint
    mov x0, x21
    ADDR x1, dw_sh_create
    bl dw_shape_skip
    cbz x0, 8f
    mov x0, x21
    ADDR x1, dw_sh_unique
    bl dw_shape_skip
    mov x25, x0
    ldp x0, x1, [x19, #DS_TYPE_P]
    ADDR x2, dw_s_index
    bl dw_str_eq_c
    mov x22, x0
    mov x0, x21
    ADDR x1, dw_sh_table
    cbz x22, 1f
    ADDR x1, dw_sh_index
1:  bl dw_shape_skip
    cbz x0, 8f
    mov x0, x21
    ADDR x1, dw_sh_ifnot
    bl dw_shape_skip
    ADDR x23, dw_shapes
    mov x24, #0
2:  ldr x2, [x23, #SH_NAME]
    cbz x2, 8f
    ldr x9, [x23, #SH_TBL]
    cmp x9, #0
    cset x9, ne
    cmp x9, x22
    b.ne 5f
    ldp x0, x1, [x19, #DS_NAME_P]
    bl dw_str_eq_c
    cbz x0, 5f
    cbz x22, 3f
    ldp x0, x1, [x19, #DS_TBL_P]
    ldr x2, [x23, #SH_TBL]
    bl dw_str_eq_c
    cbz x0, 8f
3:  ldr x9, [x21, #SR_KIND]
    cmp x9, #3
    b.eq 31f
    mov x9, #1
    str x9, [x21, #SR_KIND]
31: ldrb w9, [x23, #SH_UNIQUE]
    cmp x25, x9
    b.ne 5f
    ldp x0, x1, [x21, #SR_FP]
    bl dw_sha256_hex
    mov x1, #64
    ldr x2, [x23, #SH_HASH]
    mov x3, #64
    bl dw_str_eq
    cbz x0, 5f
    mov x9, #3
    str x9, [x21, #SR_KIND]
    ldrb w9, [x23, #SH_FROM]
    cmp x20, x9
    b.lo 5f
    ldrb w9, [x23, #SH_TO]
    cmp x20, x9
    b.hi 5f
    str xzr, [x21, #SR_KIND]
    mov x0, x24
    b 9f
5:  add x23, x23, #SH_SIZE
    add x24, x24, #1
    b 2b
8:  mov x0, #-1
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_mig_shape(x0=DDB *, x1=schema version 13..18, x2=STR *reason) -> 0: each table and each index is as br's releases made them; 1: br refuses it, and says `reason`; 2: br refuses it, but
// which table it names isn't known (and reason is empty); NOT_MINE: somebody else changed the schema, and what br makes of that isn't known
//   x19 ddb  x20 version  x21 reason  x22 row  x23 how many are left  x24 SR *  x25 the seen ones, a bit each  x26 br's table  x27 its flags: 1 there, 2 br refuses it, 4 its definition isn't known
//   x28 a table before it isn't known
dw_mig_shape:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: SR *all  [sp, #104]: DVEC
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    ldr x23, [x19, #DDB_NSCHEMAS]
    cbz x23, 97f
    mov x9, #SR_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    mov x24, x0
    ldr x22, [x19, #DDB_SCHEMAS]
    mov x25, #0
1:  ldp x0, x1, [x22, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [x22, #DS_TYPE_P]
    ADDR x2, dw_s_index
    bl dw_str_eq_c
    cbz x0, 97f                     // a trigger or a view
2:  mov x0, x22
    mov x1, x20
    mov x2, x24
    bl dw_shape_row
    tbnz x0, #63, 3f
    mov x9, #1
    lsl x9, x9, x0
    orr x25, x25, x9
3:  add x22, x22, #DS_SIZE
    add x24, x24, #SR_SIZE
    sub x23, x23, #1
    cbnz x23, 1b

    // what br asks of its core tables: their definition, and that it knows each index by name
    mov x28, #0
    ADDR x26, dw_shape_core
10: ldr x9, [x26]
    cbz x9, 30f
    ldr x22, [x19, #DDB_SCHEMAS]
    ldr x23, [x19, #DDB_NSCHEMAS]
    ldr x24, [sp, #96]
    mov x27, #0
11: ldp x0, x1, [x22, #DS_TBL_P]
    ldr x2, [x26]
    bl dw_str_eq_c
    cbz x0, 15f
    ldp x0, x1, [x22, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    ldr x9, [x24, #SR_KIND]
    cbnz x0, 12f
    cmp x9, #2
    b.ne 15f
    orr x27, x27, #2
    b 15f
12: orr x27, x27, #1
    cbz x9, 15f
    orr x27, x27, #4
    cmp x9, #3
    b.ne 13f
    orr x27, x27, #2
    b 15f
13:
    ldr x9, [x26, #8]
    cbz x9, 15f
    ldp x0, x1, [x24, #SR_FP]
    cbz x1, 15f
    ADDR x2, dw_sh_refs
    bl dw_contains_c
    cbnz x0, 15f
    orr x27, x27, #2                // it belongs to an issue and doesn't say so
15: add x22, x22, #DS_SIZE
    add x24, x24, #SR_SIZE
    sub x23, x23, #1
    cbnz x23, 11b
    tbz x27, #0, 97f
    tbnz x27, #1, 20f
    tbz x27, #2, 16f
    mov x28, #1
16: add x26, x26, #16
    b 10b
20: cmp x20, #15
    b.eq 97f                        // br converts one older shape of that schema
    mov x0, #2
    cbnz x28, 99f
    add x0, sp, #104
    mov x1, #400
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, dw_sh_w1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldr x1, [x26]
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ADDR x1, dw_sh_w2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x21
    bl dw_sb_to_str
    mov x0, #1
    b 99f

30: // nothing that br refuses. Is it exactly a release's?
    cbnz x28, 97f
    ldr x23, [x19, #DDB_NSCHEMAS]
    ldr x24, [sp, #96]
31: ldr x9, [x24, #SR_KIND]
    cbnz x9, 97f
    add x24, x24, #SR_SIZE
    sub x23, x23, #1
    cbnz x23, 31b
    ADDR x9, dw_shapes
    mov x10, #1
32: ldr x11, [x9, #SH_NAME]
    cbz x11, 35f
    ldrb w11, [x9, #SH_FROM]
    cmp x20, x11
    b.lo 33f
    ldrb w11, [x9, #SH_TO]
    cmp x20, x11
    b.hi 33f
    tst x25, x10
    b.ne 33f
    ldr x11, [x9, #SH_TBL]
    cbz x11, 97f                    // a table isn't there. An index is made anew
33: lsl x10, x10, #1
    add x9, x9, #SH_SIZE
    b 32b
35: cmp x20, #18
    b.hs 37f
    ldr x22, [x19, #DDB_SCHEMAS]
36: ldp x0, x1, [x22, #DS_NAME_P]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    mov x9, x0
    mov x0, x22
    add x22, x22, #DS_SIZE
    cbz x9, 36b                     // it is there
    add x0, x0, #DS_SQL_P
    add x1, sp, #104
    bl dw_mig_add_column
    cbnz x0, 97f
37: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// uint64_t schema_row_known(const DB_VAL vals[5]): 1 if that row of sqlite_master says what br's releases say for today's schema, in whatever spacing
FN(schema_row_known)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    // [sp, #16]: DDB_SCHEMA  [sp, #96]: SR
    ldr x9, [x0, #(4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x9, x10, [x0, #(0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #(16 + DS_TYPE_P)]
    ldp x9, x10, [x0, #(1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #(16 + DS_NAME_P)]
    ldp x9, x10, [x0, #(2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #(16 + DS_TBL_P)]
    ldp x9, x10, [x0, #(4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #(16 + DS_SQL_P)]
    cbz x10, 8f
    add x0, sp, #16
    mov x1, #19
    add x2, sp, #96
    bl dw_shape_row
    tbnz x0, #63, 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #128
    ret
END(schema_row_known)

// dw_mig_add_column(x0=const STR *sql, x1=STR *out) -> 0: the definition of `issues` with today's last column, where br's engine puts it: behind the last one. NOT_MINE: it isn't found
dw_mig_add_column:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]
    mov x21, x1
    mov x22, x20
1:  cbz x22, 8f
    sub x22, x22, #1
    add x0, x19, x22
    sub x1, x20, x22
    ADDR x2, dw_sh_ac
    bl dw_starts_with_c
    cbz x0, 1b
    add x22, x22, #18               // to the comma
    add x0, x20, #64
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x1, x19
    mov x2, x22
    bl dw_memcpy
    ADDR x0, dw_sh_prereq
    bl dw_c_len
    str x0, [sp, #48]
    mov x2, x0
    ldr x0, [x21]
    add x0, x0, x22
    ADDR x1, dw_sh_prereq
    bl dw_memcpy
    ldr x9, [sp, #48]
    ldr x0, [x21]
    add x0, x0, x22
    add x0, x0, x9
    add x1, x19, x22
    sub x2, x20, x22
    add x10, x20, x9
    str x10, [x21, #8]
    bl dw_memcpy
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_mig_put_text(x0=PAGER *, x1, x2: a table's name, x3, x4: the words that define it) -> 0 or NOT_MINE
dw_mig_put_text:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64]: DB_VAL[5]  [sp, #184]: STR record  [sp, #200]: its rowid
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x3, sp, #200
    bl dw_pager_find_root_rowid
    uxtw x0, w0
    cbz x0, 8f
    mov x9, #DB_VAL_INT
    str x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    str x0, [sp, #(64 + 3 * DV_SIZE + DV_INT)]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    str x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    str x9, [sp, #(64 + 2 * DV_SIZE + DV_TYPE)]
    str x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    add x0, sp, #64
    ADDR x9, dw_s_table
    mov x10, #5
    stp x9, x10, [x0, #(0 * DV_SIZE + DV_PTR)]
    stp x20, x21, [x0, #(1 * DV_SIZE + DV_PTR)]
    stp x20, x21, [x0, #(2 * DV_SIZE + DV_PTR)]
    stp x22, x23, [x0, #(4 * DV_SIZE + DV_PTR)]
    mov x1, #5
    add x2, sp, #184
    bl SYM(record_make)
    mov x0, x19
    mov w1, #1
    ldr x2, [sp, #200]
    add x3, sp, #184
    bl SYM(table_put)
    cbz x0, 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// dw_mig_keep_texts(x0=PAGER *new, x1=DDB *old, x2=old version) -> 0 or NOT_MINE: the new database's tables get the words that define them in the old one, and those that the migration makes
// get its own (dw_mig_made)
dw_mig_keep_texts:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64]: STR sql
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x20, #DDB_SCHEMAS]
    ldr x23, [x20, #DDB_NSCHEMAS]
1:  cbz x23, 7f
    ldp x0, x1, [x22, #DS_TYPE_P]
    ADDR x2, dw_s_table
    bl dw_str_eq_c
    cbz x0, 6f
    ldp x9, x10, [x22, #DS_SQL_P]
    cbz x10, 6f
    stp x9, x10, [sp, #64]
    ldp x0, x1, [x22, #DS_NAME_P]
    ADDR x2, dw_s_dependencies
    bl dw_str_eq_c
    cbnz x0, 6f
    cmp x21, #18
    b.hs 2f
    ldp x0, x1, [x22, #DS_NAME_P]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbz x0, 2f
    add x0, x22, #DS_SQL_P
    add x1, sp, #64
    bl dw_mig_add_column
    cbnz x0, 8f
2:  mov x0, x19
    ldp x1, x2, [x22, #DS_NAME_P]
    ldp x3, x4, [sp, #64]
    bl dw_mig_put_text
    cbnz x0, 8f
6:  add x22, x22, #DS_SIZE
    sub x23, x23, #1
    b 1b
7:  ADDR x22, dw_mig_made
71: ldr x0, [x22]
    cbz x0, 79f
    ldr x9, [x22, #16]
    cmp x21, x9
    b.hi 72f
    bl dw_c_len
    str x0, [sp, #64]
    ldr x0, [x22, #8]
    bl dw_c_len
    mov x4, x0
    ldr x3, [x22, #8]
    ldr x2, [sp, #64]
    ldr x1, [x22]
    mov x0, x19
    bl dw_mig_put_text
    cbnz x0, 8f
72: add x22, x22, #24
    b 71b
79: mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_mig_gone(x0=DDB *, x1=schema version, x2=1: of the tables whose shape the migration itself asks for, 0: of the others) -> how many indexes that the releases of that version made aren't
// there. Those of `dependencies` don't count: that table is made anew
//   x19 rows  x20 version  x21 x2  x22 SH *  x23 the sum  x24, x25 rows, how many
dw_mig_gone:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x23, #0
    ADDR x22, dw_shapes
1:  ldr x9, [x22, #SH_NAME]
    cbz x9, 9f
    ldr x10, [x22, #SH_TBL]
    cbz x10, 5f
    ldrb w9, [x22, #SH_FROM]
    cmp x20, x9
    b.lo 5f
    ldrb w9, [x22, #SH_TO]
    cmp x20, x9
    b.hi 5f
    ADDR x9, dw_sh_n8
    cmp x10, x9
    b.eq 5f
    mov x11, #1
    ADDR x9, dw_sh_n1
    cmp x10, x9
    b.eq 2f
    ADDR x9, dw_sh_n2
    cmp x10, x9
    b.eq 2f
    ADDR x9, dw_sh_n3
    cmp x10, x9
    b.eq 2f
    ADDR x9, dw_sh_n12
    cmp x10, x9
    b.eq 2f
    mov x11, #0
2:  cmp x11, x21
    b.ne 5f
    ldr x24, [x19, #DDB_SCHEMAS]
    ldr x25, [x19, #DDB_NSCHEMAS]
3:  cbz x25, 4f
    ldp x0, x1, [x24, #DS_NAME_P]
    ldr x2, [x22, #SH_NAME]
    bl dw_str_eq_c
    cbnz x0, 5f
    add x24, x24, #DS_SIZE
    sub x25, x25, #1
    b 3b
4:  add x23, x23, #1
5:  add x22, x22, #SH_SIZE
    b 1b
9:  mov x0, x23
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_mig_integrity(x0=DDB *, x1=STR *said) -> 0 and what the engine's check says of it: "ok", or that a page of an older schema is never used, which the migration repairs. NOT_MINE otherwise
dw_mig_integrity:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR
    mov x19, x1
    ldr w9, [x0, #DDB_FLAGS]
    tst w9, #DDB_F_CLEAN
    b.eq 1f
    ADDR x9, dw_sm_s_ok
    mov x10, #2
    stp x9, x10, [x19]
    mov x0, #0
    b 9f
1:  ldr w9, [x0, #DDB_EFF_UVER]
    cmp w9, #19
    b.hs 8f
    ldr x9, [x0, #DDB_UNUSED]
    cbz x9, 8f
    add x1, sp, #32
    bl SYM(index_check)
    cmp x0, #1
    b.ne 8f
    add x0, sp, #32
    mov x1, x19
    bl SYM(index_fault_text)
    cmp x0, #1
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// (x3 = 1: to migrate it now, and not only to plan that)
// dw_mig_verify_v13_18_canonical(x0=DDB*, x1=from_ver, x2=STR* reason_out, x3) -> 0 ok, 1 refused, 2 refused and br's words aren't known (reason empty), -1 NOT_MINE
dw_mig_verify_v13_18_canonical:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: STR  [sp, #104]: how many issues are left  [sp, #112]: where the last one was found  [sp, #120]: x3
    mov x19, x0                     // ddb
    mov x20, x1                     // from_ver
    mov x21, x2                     // reason_out
    str x3, [sp, #120]

    // 1. The tables that have to be there
    mov x0, x19
    mov x1, x21
    bl dw_check_v13_18_refusal
    cmn x0, #1
    b.eq 97f
    cbnz x0, 81f                    // 1 = refused

    // 2. The shape, and the engine's check
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl dw_mig_shape
    cmn x0, #1
    b.eq 97f
    mov x24, x0
    mov x0, x19
    add x1, sp, #80
    bl dw_mig_integrity
    cbz x0, 2f
    cbz x24, 97f
    mov x24, #2                     // br says something else first
    stp xzr, xzr, [x21]
2:  mov x0, x24
    cbnz x24, 99f

3:  // What only the migration itself finds, when br has begun it already: an index of its newer tables is gone, or a dependency's issue. What it leaves then is only br's
    ldr x9, [sp, #120]
    cbz x9, 80f
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl dw_mig_gone
    cbnz x0, 82f
    str xzr, [sp, #112]
    mov x0, x19
    ADDR x1, dw_s_dependencies
    mov x2, #12
    bl dw_find_ddb_table
    cbz x0, 80f
    ldp x22, x23, [x0, #DTBL_ROWS]
    cbz x23, 80f
    mov x0, x19
    ADDR x1, dw_s_issues
    mov x2, #6
    bl dw_find_ddb_table
    cbz x0, 82f
    ldp x24, x25, [x0, #DTBL_ROWS]  // issues rows, nrows
31: cbz x23, 80f
    ldr x9, [x22, #DROW_NCOLS]
    cbz x9, 82f
    ldr x10, [x22, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 82f
    // from the issue of the dependency before it on, and around
    ldr x26, [sp, #112]
    mov x9, x25
32: str x9, [sp, #104]              // how many are left to look at
    cbz x9, 83f                     // it is gone
    cmp x26, x25
    csel x26, x26, xzr, lo
    mov x9, #DROW_SIZE
    madd x9, x26, x9, x24
    ldr x10, [x9, #DROW_NCOLS]
    cbz x10, 33f
    ldr x10, [x9, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 33f
    ldr x12, [x22, #DROW_VALS]
    ldp x0, x1, [x12, #DV_PTR]
    ldp x2, x3, [x10, #DV_PTR]
    bl dw_str_eq
    cbnz x0, 34f
33: add x26, x26, #1
    ldr x9, [sp, #104]
    sub x9, x9, #1
    b 32b
34: str x26, [sp, #112]
    add x22, x22, #DROW_SIZE
    sub x23, x23, #1
    b 31b

80: mov x0, #0
    b 99f
83: bl dw_batch_said
82: stp xzr, xzr, [x21]
    mov x0, #2
    b 99f
81: mov x0, #1
    b 99f
97: mov x0, #-1
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// dw_mig_chash_field(x0=DVEC* sb, x1=DB_VAL* vals, x2=ncols, x3=col_idx)
// Appends u64_le(len) + text_bytes (empty if NULL or out-of-range)
dw_mig_chash_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    cmp x3, x2
    b.hs 1f
    mov x9, #DV_SIZE
    madd x10, x3, x9, x1
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 1f
    ldp x1, x2, [x10, #DV_PTR]
    bl dw_sb_sized
    b 2f
1:  mov x1, #0
    mov x2, #0
    bl dw_sb_sized
2:  ldp x29, x30, [sp], #32
    ret

// dw_mig_content_hash_row(x0=DB_VAL* vals, x1=ncols, x2=char hex65_out[65])
// Exact br::util::content_hash_from_parts for v13 -> v14 schema migration.
dw_mig_content_hash_row:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]   DVEC sb
    // [sp, #72..103]  raw sha256 (32B)
    // [sp, #104..127] DVEC num_sb
    // [sp, #128..143] STR a status or a type as br reads it
    mov x19, x0                     // vals
    mov x20, x1                     // ncols
    mov x21, x2                     // hex65_out

    add x0, sp, #48
    mov x1, #512
    bl SYM(doc_sb_init)

    // 1..5: title(2), desc(3), design(4), acc(5), notes(6)
    mov x22, #2
1:  cmp x22, #7
    b.hs 2f
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, x22
    bl dw_mig_chash_field
    add x22, x22, #1
    b 1b

2:  // 6: status(7) (default "open" if NULL)
    cmp x20, #8
    b.lo 21f
    mov x9, #DV_SIZE
    mov x10, #7
    madd x10, x10, x9, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 21f
    ldp x0, x1, [x10, #DV_PTR]
    add x2, sp, #128
    bl SYM(policy_norm_status)
    add x0, sp, #48
    ldp x1, x2, [sp, #128]
    bl dw_sb_sized
    b 22f
21: add x0, sp, #48
    ADDR x1, dw_s_open
    mov x2, #4
    bl dw_sb_sized

22: // 7: priority(8) decimal string (default "2")
    mov x9, #2
    cmp x20, #9
    b.lo 23f
    mov x10, #DV_SIZE
    mov x11, #8
    madd x10, x11, x10, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 23f
    ldr x9, [x10, #DV_INT]
23: mov x22, x9
    add x0, sp, #104
    mov x1, #32
    bl SYM(doc_sb_init)
    tbz x22, #63, 24f
    add x0, sp, #104
    mov w1, #'-'
    bl SYM(doc_sb_byte)
    neg x22, x22
24: add x0, sp, #104
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ldp x1, x2, [sp, #(104 + WV_PTR)]
    bl dw_sb_sized

    // 8: issue_type(9) (default "task")
    cmp x20, #10
    b.lo 25f
    mov x9, #DV_SIZE
    mov x10, #9
    madd x10, x10, x9, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 25f
    ldp x0, x1, [x10, #DV_PTR]
    add x2, sp, #128
    bl SYM(policy_uni_lower)
    add x0, sp, #48
    ldp x1, x2, [sp, #128]
    bl dw_sb_sized
    b 26f
25: add x0, sp, #48
    ADDR x1, dw_sm_s_task
    mov x2, #4
    bl dw_sb_sized

26: // 9..13: assignee(10), owner(11), created_by(14), external_ref(21), source_system(22)
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, #10
    bl dw_mig_chash_field
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, #11
    bl dw_mig_chash_field
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, #14
    bl dw_mig_chash_field
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, #21
    bl dw_mig_chash_field
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    mov x3, #22
    bl dw_mig_chash_field

    // 14: pinned(34) -> "pinned" if int != 0 else ""
    mov x22, #0
    cmp x20, #35
    b.lo 27f
    mov x9, #DV_SIZE
    mov x10, #34
    madd x10, x10, x9, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 27f
    ldr x11, [x10, #DV_INT]
    cmp x11, #0
    cset x22, ne
27: add x0, sp, #48
    ADDR x1, dw_sm_s_pinned
    mov x2, #6
    cmp x22, #0
    csel x2, x2, xzr, ne
    bl dw_sb_sized

    // 15: is_template(35) -> "template" if int != 0 else ""
    mov x22, #0
    cmp x20, #36
    b.lo 28f
    mov x9, #DV_SIZE
    mov x10, #35
    madd x10, x10, x9, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 28f
    ldr x11, [x10, #DV_INT]
    cmp x11, #0
    cset x22, ne
28: add x0, sp, #48
    ADDR x1, dw_sm_s_template
    mov x2, #8
    cmp x22, #0
    csel x2, x2, xzr, ne
    bl dw_sb_sized

    // 16..32: 17 reserved slots (slot 4 == "0", rest "")
    mov x22, #0
3:  cmp x22, #17
    b.hs 4f
    add x0, sp, #48
    cmp x22, #4
    b.ne 31f
    ADDR x1, dw_sm_s_zero
    mov x2, #1
    b 32f
31: mov x1, #0
    mov x2, #0
32: bl dw_sb_sized
    add x22, x22, #1
    b 3b

4:  // Optional prerequisites(38) if non-empty
    cmp x20, #39
    b.lo 5f
    mov x9, #DV_SIZE
    mov x10, #38
    madd x10, x10, x9, x19
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 5f
    ldr x11, [x10, #DV_LEN]
    cbz x11, 5f
    add x0, sp, #48
    ADDR x1, dw_sm_col_prereq
    mov x2, #13
    bl dw_sb_sized
    mov x9, #DV_SIZE
    mov x10, #38
    madd x10, x10, x9, x19
    add x0, sp, #48
    ldp x1, x2, [x10, #DV_PTR]
    bl dw_sb_sized

5:  ldp x0, x1, [sp, #(48 + WV_PTR)]
    add x2, sp, #72
    bl SYM(sha256)
    add x0, sp, #72
    mov x1, x21
    bl SYM(hex32)
    strb wzr, [x21, #64]

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// dw_mig_build_v19_db(x0=MIG_BUILD_ARGS*) -> 0 ok, NOT_MINE err
// Builds a pristine schema-19 SQLite DB in memory from a verified v13..18 source DB.
dw_mig_build_v19_db:
    sub sp, sp, #416
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..263]  DB_VAL key_vals[7] (168B)
    // [sp, #264..279] STR rec
    // [sp, #280..287] idx_root scratch
    // [sp, #288..295] new_issues_rows (DROW*)
    // [sp, #296..303] new_issues_n (u64)
    // [sp, #304..311] new_dirty_rows (DROW*)
    // [sp, #312..319] new_dirty_n (u64)
    // [sp, #320..327] cur_tbl_is_issues
    // [sp, #328..335] cur_tbl_root (u64)
    // [sp, #336..351] DVEC dirty_ids (of STR, for v13)
    // [sp, #352..367] tmp_unused / dirty_ids cap
    // [sp, #368..375] mba ptr
    mov x19, x0                     // mba
    str x19, [sp, #368]
    ldr x20, [x19, #MBA_PAGER_OUT]
    ldr x21, [x19, #MBA_DB_OUT]
    stp xzr, xzr, [sp, #288]
    stp xzr, xzr, [sp, #304]
    stp xzr, xzr, [sp, #336]
    str xzr, [sp, #352]

    mov x0, x20
    mov x1, x21
    bl SYM(newdb_empty)
    cbnz x0, 97f

    // Clear newdb_empty's bootstrap metadata rowid 1 and reset idx_metadata_key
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

    mov x0, x20
    ldr x1, [x19, #MBA_OLD_DDB]
    ldr x2, [x19, #MBA_FROM_VER]
    bl dw_mig_keep_texts
    cbnz x0, 97f

    // 1) Copy every row of every table in old_ddb into new_db
    ldr x9, [x19, #MBA_OLD_DDB]
    ldr x22, [x9, #DDB_TABLES]
    ldr x23, [x9, #DDB_NTABLES]
1:  cbz x23, 18f
    ldp x24, x25, [x22, #DTBL_ROWS]
    cbz x25, 17f

    // Skip old dirty_issues & export_hashes when from_ver == 13 (rebuilt below)
    ldr x9, [x19, #MBA_FROM_VER]
    cmp x9, #13
    b.ne 11f
    ldp x0, x1, [x22, #DTBL_NAME_P]
    ADDR x2, dw_s_dirty_issues
    bl dw_str_eq_c
    cbnz x0, 17f
    ldp x0, x1, [x22, #DTBL_NAME_P]
    ADDR x2, dw_s_export_hashes
    bl dw_str_eq_c
    cbnz x0, 17f

11: mov x0, x20
    ldp x1, x2, [x22, #DTBL_NAME_P]
    bl dw_pager_find_root
    cbz w0, 97f
    str x0, [sp, #328]              // cur_tbl_root

    ldp x0, x1, [x22, #DTBL_NAME_P]
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    str x0, [sp, #320]              // cur_tbl_is_issues
    cbz x0, 12f
    // Allocate new_issues_rows (DROW[nrows]) so index builder sees padded/rehashed issues!
    mov x9, #DROW_SIZE
    mul x0, x25, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #288]
    str x25, [sp, #296]

12: mov x26, #0                     // ri
13: cmp x26, x25
    b.hs 17f
    mov x9, #DROW_SIZE
    madd x27, x26, x9, x24          // old DROW*
    ldr x9, [sp, #320]
    cbz x9, 15f

    // issues table: copy/pad to 39 cols, and if from_ver == 13 recompute col 1 (content_hash)
    mov x0, #(39 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0                     // new DB_VAL[39]
    ldr x9, [x27, #DROW_NCOLS]
    mov x10, #39
    cmp x9, x10
    csel x9, x9, x10, lo            // copy_n = min(old_ncols, 39)
    mov x11, #DV_SIZE
    mul x2, x9, x11
    mov x0, x28
    ldr x1, [x27, #DROW_VALS]
    bl dw_memcpy
    // Pad any missing columns (e.g. col 38 prerequisites for v13..17)
    ldr x9, [x27, #DROW_NCOLS]
131: cmp x9, #39
    b.hs 135f
    mov x10, #DV_SIZE
    madd x11, x9, x10, x28
    cmp x9, #38
    b.ne 132f
    mov x12, #DB_VAL_TEXT
    str x12, [x11, #DV_TYPE]
    ADDR x12, dw_s_empty
    str x12, [x11, #DV_PTR]
    str xzr, [x11, #DV_LEN]
    b 133f
132: stp xzr, xzr, [x11, #DV_TYPE]
    str xzr, [x11, #DV_LEN]
133: add x9, x9, #1
    b 131b

135: ldr x9, [x19, #MBA_FROM_VER]
    cmp x9, #13
    b.ne 14f
    mov x0, #65
    bl SYM(arena_alloc)
    mov x10, x0
    mov x0, x28
    mov x1, #39
    mov x2, x10
    str x10, [sp, #280]
    bl dw_mig_content_hash_row
    ldr x10, [sp, #280]
    mov x11, #DV_SIZE
    add x11, x28, x11               // col 1 (content_hash)
    mov x12, #DB_VAL_TEXT
    str x12, [x11, #DV_TYPE]
    str x10, [x11, #DV_PTR]
    mov x12, #64
    str x12, [x11, #DV_LEN]
    // Collect id (col 0) into dirty_ids
    add x0, sp, #336
    mov x1, #16
    bl dw_vec_push
    ldp x10, x11, [x28, #DV_PTR]
    stp x10, x11, [x0]

14: // Store updated DROW into new_issues_rows[ri]
    ldr x9, [sp, #288]
    mov x10, #DROW_SIZE
    madd x9, x26, x10, x9
    ldr x10, [x27, #DROW_ROWID]
    str x10, [x9, #DROW_ROWID]
    str x28, [x9, #DROW_VALS]
    mov x10, #39
    str x10, [x9, #DROW_NCOLS]

    mov x0, x28
    mov x1, #39
    add x2, sp, #264
    bl SYM(record_make)
    mov x0, x20
    ldr w1, [sp, #328]
    ldr x2, [x27, #DROW_ROWID]
    add x3, sp, #264
    bl SYM(table_put)
    tbnz x0, #63, 97f
    b 16f

15: // Non-issues table: copy verbatim
    ldr x0, [x27, #DROW_VALS]
    ldr x1, [x27, #DROW_NCOLS]
    add x2, sp, #264
    bl SYM(record_make)
    mov x0, x20
    ldr w1, [sp, #328]
    ldr x2, [x27, #DROW_ROWID]
    add x3, sp, #264
    bl SYM(table_put)
    tbnz x0, #63, 97f

16: add x26, x26, #1
    b 13b

17: add x22, x22, #DTBL_SIZE
    sub x23, x23, #1
    b 1b

18: // If from_ver == 13: populate dirty_issues sorted by id with marked_at
    ldr x9, [x19, #MBA_FROM_VER]
    cmp x9, #13
    b.ne 20f
    ldp x0, x1, [sp, #(336 + WV_PTR)]
    cbz x1, 20f
    bl SYM(doc_sort_strs)
    ldp x24, x25, [sp, #(336 + WV_PTR)]
    mov x9, #DROW_SIZE
    mul x0, x25, x9
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #304]
    str x25, [sp, #312]
    mov x0, x20
    ADDR x1, dw_s_dirty_issues
    mov x2, #12
    bl dw_pager_find_root
    cbz w0, 97f
    str x0, [sp, #328]
    mov x26, #0
181: cmp x26, x25
    b.hs 20f
    mov x0, #(2 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x28, x0
    mov x9, #DB_VAL_TEXT
    str x9, [x28, #DV_TYPE]
    add x10, x24, x26, lsl #4
    ldp x11, x12, [x10]
    stp x11, x12, [x28, #DV_PTR]
    add x10, x28, #DV_SIZE
    str x9, [x10, #DV_TYPE]
    ldr x11, [x19, #MBA_MARKED_AT]
    ldp x12, x13, [x11]
    stp x12, x13, [x10, #DV_PTR]

    ldr x9, [sp, #304]
    mov x10, #DROW_SIZE
    madd x9, x26, x10, x9
    add x10, x26, #1
    str x10, [x9, #DROW_ROWID]
    str x28, [x9, #DROW_VALS]
    mov x10, #2
    str x10, [x9, #DROW_NCOLS]

    mov x0, x28
    mov x1, #2
    add x2, sp, #264
    bl SYM(record_make)
    mov x0, x20
    ldr w1, [sp, #328]
    add x2, x26, #1
    add x3, sp, #264
    bl SYM(table_put)
    tbnz x0, #63, 97f
    add x26, x26, #1
    b 181b

20: // 2) Populate all 55 canonical indexes from migrated rows
    ADDR x22, dw_indexes_tbl
21: ldr x23, [x22, #0]
    cbz x23, 40f
    mov x0, x23
    bl dw_c_len
    mov x2, x0
    mov x0, x20
    mov x1, x23
    bl dw_pager_find_root
    cbz w0, 97f
    str x0, [sp, #280]              // idx_root

    // Choose rows source: new_issues_rows for issues, new_dirty_rows for dirty_issues (v13), empty for export_hashes (v13), else old_ddb
    ldr x0, [x22, #8]
    bl dw_c_len
    mov x26, x0                     // tbl_name_len
    ldr x0, [x22, #8]
    mov x1, x26
    ADDR x2, dw_s_issues
    bl dw_str_eq_c
    cbz x0, 212f
    ldp x24, x25, [sp, #288]
    b 22f
212: ldr x9, [x19, #MBA_FROM_VER]
    cmp x9, #13
    b.ne 214f
    ldr x0, [x22, #8]
    mov x1, x26
    ADDR x2, dw_s_dirty_issues
    bl dw_str_eq_c
    cbz x0, 213f
    ldp x24, x25, [sp, #304]
    b 22f
213: ldr x0, [x22, #8]
    mov x1, x26
    ADDR x2, dw_s_export_hashes
    bl dw_str_eq_c
    cbnz x0, 39f                    // empty in v13
214: ldr x0, [x19, #MBA_OLD_DDB]
    ldr x1, [x22, #8]
    mov x2, x26
    bl dw_find_ddb_table
    cbz x0, 39f
    ldp x24, x25, [x0, #DTBL_ROWS]

22: cbz x25, 39f
    ldrb w0, [x22, #17]             // takes
    ldr x1, [x24, #DROW_VALS]
    ldr x2, [x24, #DROW_NCOLS]
    ldrb w3, [x22, #18]
    bl dw_takes_pred
    cbz x0, 38f

    ldrb w26, [x22, #16]
    ldr x27, [x24, #DROW_VALS]
    ldr x28, [x24, #DROW_NCOLS]
    mov x9, #0
25: cmp x9, x26
    b.hs 28f
    add x10, x22, #18
    ldrb w11, [x10, x9]
    add x10, sp, #96
    mov x12, #DV_SIZE
    madd x12, x9, x12, x10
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

28: add x10, sp, #96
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
    ldr w1, [sp, #280]
    add x2, sp, #264
    bl SYM(index_put)
    tbnz x0, #63, 97f

38: add x24, x24, #DROW_SIZE
    sub x25, x25, #1
    b 22b
39: add x22, x22, #32
    b 21b

40: // Stamp page 1 header: change_counter = old_fcc + 1, page_count, user_version = 19, sqlite_version = 3052000, and as many changes of the schema as br makes: it drops each index that
    // is there, and makes them all
    ldr x19, [sp, #368]
    ldr x0, [x19, #MBA_OLD_DDB]
    ldr x1, [x19, #MBA_FROM_VER]
    mov x2, #0
    bl dw_mig_gone
    mov x22, x0
    mov x0, x20
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 97f
    ldr x9, [x19, #MBA_FROM_VER]
    sub x9, x9, #13
    ADDR x10, dw_mig_turns
    add x10, x10, x9
    ldrb w10, [x10]
    ldr x11, [x19, #MBA_OLD_DDB]
    ldr w11, [x11, #DB_SCHEMA_COOKIE]
    add w10, w10, w11
    sub w10, w10, w22
    str w10, [x21, #DB_SCHEMA_COOKIE]
    rev w10, w10
    str w10, [x0, #40]
    ldr w9, [x19, #MBA_OLD_FCC]
    add w9, w9, #1
    rev w9, w9
    str w9, [x0, #24]
    str w9, [x0, #92]
    ldr w9, [x20, #PG_PAGE_COUNT]
    rev w9, w9
    str w9, [x0, #28]
    mov w9, #19
    rev w9, w9
    str w9, [x0, #60]
    movz w9, #0x9270
    movk w9, #0x002e, lsl #16       // 3052000 = 0x2e9270 (wait: 0x2e9270 = 3052144 -> 3052000 = 0x2e91e0!)
    movz w9, #0x91e0
    movk w9, #0x002e, lsl #16
    rev w9, w9
    str w9, [x0, #96]
    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #416
    ret

// dw_pager_write_file(x0=PAGER*, x1=cstr path, x2=mode) -> 0 or -errno
dw_pager_write_file:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // path
    mov x21, x2                     // mode
    ldr w22, [x19, #PG_PAGE_COUNT]  // npages
    ldr x23, [x19, #PG_PAGE_SIZE]   // psize
    uxtw x9, w22
    mul x24, x9, x23                // total_bytes
    mov x0, x24
    bl SYM(arena_alloc)
    mov x25, x0                     // buf
    mov w26, #1                     // p = 1..npages
1:  cmp w26, w22
    b.hi 2f
    mov x0, x19
    mov w1, w26
    bl SYM(pager_read)
    cbz x0, 9f
    mov x1, x0
    sub w9, w26, #1
    uxtw x9, w9
    madd x0, x9, x23, x25
    mov x2, x23
    bl dw_memcpy
    add w26, w26, #1
    b 1b
2:  mov x0, x20
    mov x1, x25
    mov x2, x24
    mov x3, x21
    bl SYM(file_put_mode)
    b 10f
9:  mov x0, #-5                     // -EIO
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_mig_fsync_dir(x0=cstr dir)
dw_mig_fsync_dir:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x19, x0
    bl SYM(sys_fsync)
    mov x0, x19
    bl SYM(sys_close)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_mig_fmt_stamp_pid(x0=DVEC* sb)
// Appends "<YYYYMMDDTHHMMSS.uuuuuuZ>-<pid>" using live sys_clock.
dw_mig_fmt_stamp_pid:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] DATE now
    // [sp, #64..79] STR rfc
    // [sp, #80..87] char usec[8]
    mov x19, x0                     // sb
    add x0, sp, #48
    bl dw_fill_now
    add x0, sp, #48
    add x1, sp, #64
    bl SYM(date_format_chrono)
    ldp x20, x9, [sp, #64]
    cmp x9, #19
    b.lo 2f
    mov x21, #0
1:  cmp x21, #19
    b.hs 2f
    ldrb w1, [x20, x21]
    add x21, x21, #1
    cmp w1, #'-'
    b.eq 1b
    cmp w1, #':'
    b.eq 1b
    mov x0, x19
    bl SYM(doc_sb_byte)
    b 1b
2:  mov x0, x19
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    ldr w9, [sp, #56]               // ns
    mov w10, #1000
    udiv w9, w9, w10                // usec
    mov w10, #10
    mov x11, #6
3:  sub x11, x11, #1
    udiv w12, w9, w10
    msub w13, w12, w10, w9
    add w13, w13, #'0'
    add x14, sp, #80
    strb w13, [x14, x11]
    mov w9, w12
    cbnz x11, 3b
    mov x0, x19
    add x1, sp, #80
    mov x2, #6
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, dw_s_z_dash
    bl SYM(doc_sb_put_c)
    bl SYM(sys_getpid)
    mov x1, x0
    mov x0, x19
    bl SYM(doc_sb_u64)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// dw_mig_allocate_run_id(x0=STR* beads_dir, x1=STR* run_id_out, x2=STR* run_dir_out, x3=STR* before_dir_out) -> 0 or -errno
dw_mig_allocate_run_id:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   STR rec_root
    // [sp, #80..95]   STR sm_root
    // [sp, #96..119]  DVEC sb
    // [sp, #120..135] STR base_id
    mov x19, x0                     // beads_dir
    mov x20, x1                     // run_id_out
    mov x21, x2                     // run_dir_out
    mov x22, x3                     // before_dir_out

    mov x0, x19
    ADDR x1, dw_s_br_recovery
    add x2, sp, #64
    bl dw_join_c
    ldr x0, [sp, #64]
    mov x1, #0700
    bl SYM(sys_mkdir)
    ldr x0, [sp, #64]
    mov x1, #0700
    bl SYM(sys_chmod)

    mov x0, x19
    ADDR x1, dw_s_rec_sm_rel
    add x2, sp, #80
    bl dw_join_c
    ldr x0, [sp, #80]
    mov x1, #0700
    bl SYM(sys_mkdir)
    ldr x0, [sp, #80]
    mov x1, #0700
    bl SYM(sys_chmod)

    mov x23, #0                     // counter = 0..999
1:  cmp x23, #1000
    b.hs 9f
    add x0, sp, #96
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #96
    bl dw_mig_fmt_stamp_pid
    add x0, sp, #96
    mov w1, #'-'
    bl SYM(doc_sb_byte)
    add x0, sp, #96
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    mov x1, x20
    bl dw_sb_to_str

    ldp x0, x1, [sp, #80]
    ldp x2, x3, [x20]
    mov x4, x21
    bl SYM(path_join)

    ldr x0, [x21]
    mov x1, #0700
    bl SYM(sys_mkdir)
    cbz x0, 2f
    cmn x0, #E_EXIST
    b.ne 10f
    add x23, x23, #1
    b 1b

2:  mov x0, x21
    ADDR x1, dw_sm_s_before
    mov x2, x22
    bl dw_join_c
    ldr x0, [x22]
    mov x1, #0700
    bl SYM(sys_mkdir)
    cbnz x0, 10f
    mov x0, #0
    b 10f
9:  mov x0, #-17                    // -EEXIST
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dw_mig_backup_comp_path(x0=STR* dir, x1=STR* db_path, x2=cstr suffix, x3=STR* out)
dw_mig_backup_comp_path:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] STR fname
    // [sp, #64..79] STR full_fname
    mov x19, x0                     // dir
    mov x20, x1                     // db_path
    mov x21, x2                     // suffix
    mov x22, x3                     // out
    mov x0, x20
    add x1, sp, #48
    bl dw_file_name
    add x0, sp, #48
    mov x1, x21
    add x2, sp, #64
    bl dw_join_cat_c
    ldp x0, x1, [x19]
    ldp x2, x3, [sp, #64]
    mov x4, x22
    bl SYM(path_join)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_mig_copy_family_to_dir(x0=STR* db_path, x1=STR* dst_dir, x2=RAW_COMP comps[4]) -> 0 or -errno
dw_mig_copy_family_to_dir:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]   STR src_path
    // [sp, #80..95]   STR dst_path
    // [sp, #96..111]  STR bytes
    mov x19, x0                     // db_path
    mov x20, x1                     // dst_dir
    mov x21, x2                     // comps[4]
    mov x22, #0
1:  cmp x22, #4
    b.hs 8f
    mov x9, #RC_SIZE
    madd x23, x22, x9, x21
    ldr x9, [x23, #RC_PRESENT]
    cbz x9, 19f
    mov x0, x19
    ldr x1, [x23, #RC_SUF]
    add x2, sp, #64
    bl SYM(doc_sidecar_path)
    mov x0, x20
    mov x1, x19
    ldr x2, [x23, #RC_SUF]
    add x3, sp, #80
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 10f
    ldr x0, [sp, #80]
    ldp x1, x2, [sp, #96]
    mov x3, #0600                   // the receipt has the source's mode
    bl SYM(file_put_mode)
    cbnz x0, 10f
19: add x22, x22, #1
    b 1b
8:  ldr x0, [x20]
    bl dw_mig_fsync_dir
    mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dw_mig_verify_family_dir(x0=STR* db_path, x1=STR* dir, x2=RAW_COMP expected[4]) -> 1 ok, 0 mismatch
dw_mig_verify_family_dir:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]   STR p
    // [sp, #80..95]   STR bytes
    // [sp, #144..]    stat buf
    mov x19, x0                     // db_path
    mov x20, x1                     // dir
    mov x21, x2                     // expected[4]
    mov x22, #0
1:  cmp x22, #4
    b.hs 8f
    mov x9, #RC_SIZE
    madd x23, x22, x9, x21
    mov x0, x20
    mov x1, x19
    ldr x2, [x23, #RC_SUF]
    add x3, sp, #64
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #64]
    add x1, sp, #144
    bl dw_lstat
    ldr x9, [x23, #RC_PRESENT]
    cbnz x9, 2f
    // Expected absent -> must NOT exist
    tbz x0, #63, 9f
    b 19f
2:  // Expected present -> regular file, exact len & sha256
    tbnz x0, #63, 9f
    add x9, sp, #144
    DW_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, 9f
    ldp x0, x1, [sp, #80]
    ldr x9, [x23, #RC_LEN]
    cmp x1, x9
    b.ne 9f
    bl dw_sha256_hex
    mov x1, #64
    ldr x2, [x23, #RC_SHA_P]
    mov x3, #64
    bl dw_str_eq
    cbz x0, 9f
19: add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// dw_mig_plan_v13_18(x0=is_json, x1=SU*, x2=DDB*) -> exit status or NOT_MINE
dw_mig_plan_v13_18:
    sub sp, sp, #576
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..239]  RAW_COMP raw[4] (192B)
    // [sp, #240..303] LOG_WIT lw (64B)
    // [sp, #304..367] MIG_FORECAST mf (64B)
    // [sp, #368..439] char token[72]
    // [sp, #440..463] DVEC sb (24B)
    // [sp, #464..479] STR reason
    mov x19, x0                     // is_json
    mov x20, x1                     // SU*
    mov x21, x2                     // ddb*

    ldr w22, [x21, #DDB_EFF_UVER]
    uxtw x22, w22
    mov x0, x21
    mov x1, x22
    add x2, sp, #464
    mov x3, #0
    bl dw_mig_verify_v13_18_canonical
    cmn x0, #1
    b.eq 97f
    cbz x0, 1f
    ldr x9, [sp, #472]
    cbz x9, 97f
    // Refused (e.g. orphan dependencies) -> emit refusal!
    mov x0, x20
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #464]
    cbz x1, 97f
    bl dw_report_migration_refusal
    b 99f

1:  add x0, x20, #SU_DB
    add x1, sp, #48
    bl dw_raw_family_witness
    cbnz x0, 97f
    mov x0, x21
    add x1, sp, #240
    bl dw_logical_witness
    cbnz x0, 97f
    mov x0, x21
    mov x1, x22
    add x2, sp, #304
    bl dw_build_mig_forecast
    add x0, x20, #SU_DB
    add x1, sp, #240
    add x2, sp, #304
    add x3, sp, #368
    bl dw_compute_plan_token

    mov x0, x20
    mov x1, #HOLD_TWO
    bl dw_touch_locks

    add x0, sp, #440
    mov x1, #4096
    bl SYM(doc_sb_init)
    cbnz x19, 10f

    // Text output
    add x0, sp, #440
    ADDR x1, dw_sm_ptxt_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #440
    ADDR x1, dw_sm_ptxt_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #368
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_sm_ptxt_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #368
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #440
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 80f

10: // JSON output (br.doctor.schema_migration.plan.v1, eligible: true)
    add x0, sp, #440
    ADDR x1, dw_sm_pj_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    ldp x1, x2, [x20, #SU_DB]
    bl SYM(doc_sb_jstr)
    add x0, sp, #440
    ADDR x1, dw_sm_pj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #440
    ADDR x1, dw_sm_pj_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #48
    bl dw_emit_raw_witness_json
    add x0, sp, #440
    ADDR x1, dw_sm_pj_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #240
    bl dw_emit_logical_witness_json
    add x0, sp, #440
    ADDR x1, dw_sm_pj_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #304
    mov x2, #0
    bl dw_emit_forecast_json
    add x0, sp, #440
    ADDR x1, dw_sm_pj_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #368
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #440
    ADDR x1, dw_sm_pj_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    add x1, sp, #368
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_sm_pj_8
    ldr x9, [sp, #(240 + LW_IC_N)]
    cmp x9, #2                      // "ok"
    b.eq 79f
    ADDR x1, dw_sm_pj_9
79: bl SYM(doc_sb_put_c)

80: ldp x0, x1, [sp, #(440 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #576
    ret

// dw_mig_apply_core(x0=SU*, x1=STR* token_or_0, x2=STR* applied_json_out_or_0, x3=STR* before_dir_out, x4=MIG_APPLY_RES* res_out)
// Returns: 0 = migrated!, 1 = refused before write (res->fallback_err set), 2 = error already emitted (res->exit_code set), NOT_MINE.
dw_mig_apply_core:
    sub sp, sp, #1712
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..223]    HOLD (128B)
    // [sp, #224..415]   RAW_COMP raw_before[4] (192B)
    // [sp, #416..479]   LOG_WIT log_before (64B)
    // [sp, #480..543]   MIG_FORECAST mf (64B)
    // [sp, #544..615]   char token[72]
    // [sp, #616..687]   char prep_sha[72]
    // [sp, #688..703]   DATE now
    // [sp, #704..719]   STR marked_at
    // [sp, #720..735]   STR run_id
    // [sp, #736..751]   STR run_dir
    // [sp, #752..767]   STR before_dir
    // [sp, #768..783]   STR cand_path
    // [sp, #784..799]   STR disp_dir
    // [sp, #800..815]   STR tmp_p1
    // [sp, #816..831]   STR tmp_p2
    // [sp, #832..855]   DVEC sb (24B)
    // [sp, #856..863]   DDB* ddb
    // [sp, #864..911]   MIG_BUILD_ARGS mba (48B)
    // [sp, #912..1039]  PAGER pager (128B)
    // [sp, #1040..1295] DB db (256B)
    // [sp, #1296..1359] LOG_WIT log_after (64B)
    // [sp, #1360..1551] RAW_COMP raw_after[4] (192B)
    // [sp, #1552..1615] LOG_WIT log_live (64B)
    // [sp, #1616..1631] STR db_parent
    // [sp, #1632..1647] STR db_fname
    // [sp, #1648..1655] u64 hold_active
    // [sp, #1656..1663] STR* applied_json_out
    // [sp, #1664..1671] STR* before_dir_out
    // [sp, #1672..1679] MIG_APPLY_RES* res_out
    // [sp, #1680..1687] STR* token_in
    // [sp, #1688..1695] u64 old_fcc
    mov x19, x0                     // SU*
    str x1, [sp, #1680]             // token_in
    str x2, [sp, #1656]             // applied_json_out
    str x3, [sp, #1664]             // before_dir_out
    str x4, [sp, #1672]             // res_out
    str xzr, [sp, #1648]            // hold_active = 0

    mov x0, x4
    mov x1, #MAR_SIZE
    bl dw_memzero

    // Pre-check before locks (never lock before sure!)
    ldr x0, [x19, #SU_DB]
    add x1, sp, #856
    bl SYM(ddb_open_walk)
    cbnz x0, 97f
    ldr x20, [sp, #856]
    cbz x20, 97f
    ldr w21, [x20, #DDB_EFF_UVER]
    uxtw x21, w21
    cmp x21, #13
    b.lo 97f
    cmp x21, #18
    b.hi 97f

    mov x0, x20
    mov x1, x21
    add x2, sp, #800
    mov x3, #1
    bl dw_mig_verify_v13_18_canonical
    cmn x0, #1
    b.eq 97f
    cbz x0, 1f
    // Refused cleanly BEFORE locks/writes!
    ldr x9, [sp, #1672]
    add x11, sp, #800
    ldp x10, x12, [x11]
    stp x10, x12, [x9, #MAR_FB_P]
    str x21, [x9, #MAR_FROM_VER]
    mov x0, #1
    b 99f

1:  // Acquire HOLD_TWO, and not the openers' lease: br takes none, and doesn't wait for others that read
    add x0, sp, #96
    mov x1, #H_SIZE
    bl dw_memzero
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, sp, #96
    bl SYM(hold_take)
    cmn x0, #1
    b.eq 97f
    cbz x0, 2f
    ldr x9, [sp, #1672]
    str x0, [x9, #MAR_EXIT_CODE]
    mov x0, #2
    b 99f

2:  mov x9, #1
    str x9, [sp, #1648]             // hold_active = 1

    // Re-read DB & recompute plan under lock!
    ldr x0, [x19, #SU_DB]
    add x1, sp, #856
    bl SYM(ddb_open_walk)
    cbnz x0, 90f
    ldr x20, [sp, #856]
    cbz x20, 90f
    ldr w21, [x20, #DDB_EFF_UVER]
    uxtw x21, w21
    cmp x21, #13
    b.lo 90f
    cmp x21, #18
    b.ls 205f
    ldr x9, [sp, #1656]
    cbnz x9, 90f
    add x0, sp, #96                 // somebody else has migrated it before these locks, and nothing is written
    bl SYM(hold_drop)
    b 97f
205:
    ldr x9, [sp, #1672]
    str x21, [x9, #MAR_FROM_VER]

    mov x0, x20
    mov x1, x21
    add x2, sp, #800
    mov x3, #1
    bl dw_mig_verify_v13_18_canonical
    cbz x0, 21f
    mov x22, x0
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1648]
    cmp x22, #1
    b.lo 90f
    cmp x22, #2
    b.hi 90f
    ldr x9, [sp, #1672]
    add x11, sp, #800
    ldp x10, x12, [x11]
    stp x10, x12, [x9, #MAR_FB_P]
    mov x0, #1
    b 99f

21: add x0, x19, #SU_DB
    add x1, sp, #224
    bl dw_raw_family_witness
    cbnz x0, 90f
    mov x0, x20
    add x1, sp, #416
    bl dw_logical_witness
    cbnz x0, 90f
    mov x0, x20
    mov x1, x21
    add x2, sp, #480
    bl dw_build_mig_forecast
    add x0, x19, #SU_DB
    add x1, sp, #416
    add x2, sp, #480
    add x3, sp, #544
    bl dw_compute_plan_token

    // Check caller --plan-token if provided
    ldr x22, [sp, #1680]
    cbz x22, 3f
    ldp x0, x1, [x22]
    add x2, sp, #544
    mov x3, #64
    bl dw_str_eq
    cbnz x0, 3f
    // Stale/mismatched plan token! Emit exact br error
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1648]
    add x0, sp, #832
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #832
    ADDR x1, dw_sm_tok_bad1
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    ldp x1, x2, [x22]
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_tok_bad2
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #544
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_tok_bad3
    bl SYM(doc_sb_put_c)
    add x11, sp, #832
    ldp x0, x1, [x11, #WV_PTR]
    bl SYM(error_internal)
    ldr x9, [sp, #1672]
    str x0, [x9, #MAR_EXIT_CODE]
    mov x0, #2
    b 99f

3:  // Read old file_change_counter from db header
    ldr x0, [x19, #SU_DB]
    add x1, sp, #800
    bl SYM(file_map)
    cbnz x0, 90f
    add x11, sp, #800
    ldp x9, x10, [x11]
    cmp x10, #100
    b.lo 90f
    ldr w9, [x9, #24]
    rev w9, w9
    uxtw x9, w9
    str x9, [sp, #1688]

    // Allocate run_id, run_dir, before_dir
    add x0, x19, #SU_DIR
    add x1, sp, #720                // run_id
    add x2, sp, #736                // run_dir
    add x3, sp, #752                // before_dir
    bl dw_mig_allocate_run_id
    cbnz x0, 90f

    // Copy family to before/ and verify exact byte-for-byte backup!
    add x0, x19, #SU_DB
    add x1, sp, #752
    add x2, sp, #224
    bl dw_mig_copy_family_to_dir
    cbnz x0, 90f
    add x0, x19, #SU_DB
    add x1, sp, #752
    add x2, sp, #224
    bl dw_mig_verify_family_dir
    cbz x0, 90f

    // marked_at (RFC3339 +00:00)
    add x0, sp, #688
    bl dw_fill_now
    add x0, sp, #688
    add x1, sp, #704
    bl SYM(date_format_chrono)

    // Write prepared.json (atomic 0600) + hash -> prep_sha
    add x0, sp, #832
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #832
    ADDR x1, dw_sm_pr_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #720
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_dbp
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    ldp x1, x2, [x19, #SU_DB]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_tok
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #544
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_mat
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #704
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_fc
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #480
    mov x2, #0
    bl dw_emit_forecast_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_rb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #224
    bl dw_emit_raw_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_lb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #416
    bl dw_emit_logical_witness_json
    add x0, sp, #832
    ADDR x1, dw_s_nl_rbrace
    bl SYM(doc_sb_put_c)

    add x0, sp, #736
    ADDR x1, dw_sm_f_prep
    add x2, sp, #800
    bl dw_join_c
    add x11, sp, #832
    ldp x0, x1, [x11, #WV_PTR]
    bl dw_sha256_hex
    mov x1, x0
    add x0, sp, #616
    mov x2, #65
    bl dw_memcpy
    ldr x0, [sp, #800]
    add x11, sp, #832
    ldp x1, x2, [x11, #WV_PTR]
    mov x3, #0600
    bl SYM(file_put_mode)
    cbnz x0, 90f
    ldr x0, [sp, #736]
    bl dw_mig_fsync_dir

    // Build migrated v19 DB in memory!
    add x22, sp, #864               // MIG_BUILD_ARGS
    str x20, [x22, #MBA_OLD_DDB]
    str x21, [x22, #MBA_FROM_VER]
    add x9, sp, #704
    str x9, [x22, #MBA_MARKED_AT]
    ldr x9, [sp, #1688]
    str x9, [x22, #MBA_OLD_FCC]
    add x9, sp, #912
    str x9, [x22, #MBA_PAGER_OUT]
    add x9, sp, #1040
    str x9, [x22, #MBA_DB_OUT]
    mov x0, x22
    bl dw_mig_build_v19_db
    cbnz x0, 90f

    // Candidate path = <db_parent>/.<db_fname>.schema-migration-<run_id>.vacuum
    add x0, x19, #SU_DB
    add x1, sp, #1616
    bl dw_parent_dir
    add x0, x19, #SU_DB
    add x1, sp, #1632
    bl dw_file_name
    add x0, sp, #832
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #832
    add x11, sp, #1616
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_cand1            // "/."
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #1632
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_cand2            // ".schema-migration-"
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #720
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_cand3            // ".vacuum"
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #768
    bl dw_sb_to_str

    // Write candidate file atomically with source unix_mode
    add x0, sp, #912
    ldr x1, [sp, #768]
    ldr x2, [sp, #(224 + RC_MODE)]
    and x2, x2, #0777
    bl dw_pager_write_file
    cbnz x0, 90f

    // Attest candidate with fresh ddb_open_walk + dw_logical_witness!
    ldr x0, [sp, #768]
    add x1, sp, #856
    bl SYM(ddb_open_walk)
    cbnz x0, 90f
    ldr x23, [sp, #856]
    cbz x23, 90f
    ldr w9, [x23, #DDB_EFF_UVER]
    cmp w9, #19
    b.ne 90f
    ldr w9, [x23, #DDB_FLAGS]
    and w9, w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    cmp w9, #(DDB_F_CANON_V19 | DDB_F_CLEAN)
    b.ne 90f
    mov x0, x23
    add x1, sp, #1296               // log_after
    bl dw_logical_witness
    cbnz x0, 90f

    // Write commit-ready.json (atomic 0600) + fsync run_dir
    add x0, sp, #832
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #832
    ADDR x1, dw_sm_cr_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #720
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_dbp
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    ldp x1, x2, [x19, #SU_DB]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_tok
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #544
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_psha
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #616
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_mat
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #704
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_fc
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #480
    mov x2, #0
    bl dw_emit_forecast_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_eff
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #480
    mov x2, #1
    bl dw_emit_forecast_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_rb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #224
    bl dw_emit_raw_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_lb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #416
    bl dw_emit_logical_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_la
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #1296
    bl dw_emit_logical_witness_json
    add x0, sp, #832
    ADDR x1, dw_s_nl_rbrace
    bl SYM(doc_sb_put_c)

    add x0, sp, #736
    ADDR x1, dw_sm_f_cr
    add x2, sp, #800
    bl dw_join_c
    ldr x0, [sp, #800]
    add x11, sp, #832
    ldp x1, x2, [x11, #WV_PTR]
    mov x3, #0600
    bl SYM(file_put_mode)
    cbnz x0, 90f
    ldr x0, [sp, #736]
    bl dw_mig_fsync_dir

    // Displace any present live sidecars (-wal, -shm, -journal) into maintenance-displaced/
    add x0, sp, #736
    ADDR x1, dw_sm_s_disp
    add x2, sp, #784
    bl dw_join_c
    ldr x0, [sp, #784]
    mov x1, #0700
    bl SYM(sys_mkdir)
    cbnz x0, 90f

    mov x24, #1                     // suffix 1..3 (-wal, -shm, -journal)
4:  cmp x24, #4
    b.hs 5f
    mov x9, #RC_SIZE
    add x10, sp, #224
    madd x25, x24, x9, x10
    ldr x9, [x25, #RC_PRESENT]
    cbz x9, 49f
    add x0, x19, #SU_DB
    ldr x1, [x25, #RC_SUF]
    add x2, sp, #800
    bl SYM(doc_sidecar_path)
    add x0, sp, #784
    add x1, x19, #SU_DB
    ldr x2, [x25, #RC_SUF]
    add x3, sp, #816
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #800]
    ldr x1, [sp, #816]
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    cbnz x0, 85f
49: add x24, x24, #1
    b 4b
85: // the database is still the old one: what lay beside it comes back
    cmp x24, #1
    b.ls 90f
    sub x24, x24, #1
    mov x9, #RC_SIZE
    add x10, sp, #224
    madd x25, x24, x9, x10
    ldr x9, [x25, #RC_PRESENT]
    cbz x9, 85b
    add x0, x19, #SU_DB
    ldr x1, [x25, #RC_SUF]
    add x2, sp, #800
    bl SYM(doc_sidecar_path)
    add x0, sp, #784
    add x1, x19, #SU_DB
    ldr x2, [x25, #RC_SUF]
    add x3, sp, #816
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #816]
    ldr x1, [sp, #800]
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    b 85b

5:  // ATOMIC EXCHANGE candidate <-> live db_path!
    ldr x0, [sp, #768]
    ldr x1, [x19, #SU_DB]
    NUMBER w2, RENAME_F_EXCHANGE
    bl SYM(sys_rename_ex)
    cbnz x0, 85b

    // Move displaced original main (now at cand_path) to maintenance-displaced/<db_fname>
    add x0, sp, #784
    add x1, x19, #SU_DB
    ADDR x2, dw_s_empty
    add x3, sp, #816
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #768]
    ldr x1, [sp, #816]
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    cbnz x0, 90f

    ldr x0, [sp, #1616]
    bl dw_mig_fsync_dir
    ldr x0, [sp, #784]
    bl dw_mig_fsync_dir

    // Post-install witness: raw_after + log_live (verify matches log_after!)
    add x0, x19, #SU_DB
    add x1, sp, #1360
    bl dw_raw_family_witness
    cbnz x0, 90f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #856
    bl SYM(ddb_open_walk)
    cbnz x0, 90f
    ldr x0, [sp, #856]
    add x1, sp, #1552
    bl dw_logical_witness
    cbnz x0, 90f
    add x0, sp, #1552
    add x1, sp, #1296
    bl dw_logical_witness_eq
    cbz x0, 90f

    // Build & write applied.json (atomic 0600) + fsync run_dir!
    add x0, sp, #832
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #832
    ADDR x1, dw_sm_ap_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #720
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_dbp
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    ldp x1, x2, [x19, #SU_DB]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_tok
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #544
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_psha
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #616
    mov x2, #64
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_mat
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #704
    ldp x1, x2, [x11]
    bl SYM(doc_sb_jstr)
    add x0, sp, #832
    ADDR x1, dw_sm_j_fc
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #480
    mov x2, #0
    bl dw_emit_forecast_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_eff
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #480
    mov x2, #1
    bl dw_emit_forecast_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_rb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #224
    bl dw_emit_raw_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_lb
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #416
    bl dw_emit_logical_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_ra
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #1360
    bl dw_emit_raw_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_j_la
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x1, sp, #1552
    bl dw_emit_logical_witness_json
    add x0, sp, #832
    ADDR x1, dw_sm_ap_tail1
    bl SYM(doc_sb_put_c)
    add x0, sp, #832
    add x11, sp, #720
    ldp x1, x2, [x11]
    bl SYM(doc_sb_put)
    add x0, sp, #832
    ADDR x1, dw_sm_ap_tail2
    bl SYM(doc_sb_put_c)

    add x0, sp, #736
    ADDR x1, dw_s_applied_json
    add x2, sp, #800
    bl dw_join_c
    ldr x0, [sp, #800]
    add x11, sp, #832
    ldp x1, x2, [x11, #WV_PTR]
    mov x3, #0600
    bl SYM(file_put_mode)
    cbnz x0, 90f
    ldr x0, [sp, #736]
    bl dw_mig_fsync_dir

    // Drop locks and fill outputs!
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1648]

    ldr x9, [sp, #1656]             // applied_json_out_or_0
    cbz x9, 61f
    add x0, sp, #832
    mov x1, x9
    bl dw_sb_to_str
61: ldr x9, [sp, #1664]             // before_dir_out
    add x11, sp, #752
    ldp x10, x12, [x11]
    stp x10, x12, [x9]
    ldr x9, [sp, #1672]             // res_out
    add x11, sp, #720
    ldp x10, x12, [x11]
    stp x10, x12, [x9, #MAR_RUNID_P]
    str x21, [x9, #MAR_FROM_VER]
    mov x0, #0
    b 99f

90: // Internal failure AFTER lock acquired -> drop lock, emit internal error (NEVER NOT_MINE after writes!)
    ldr x9, [sp, #1648]
    cbz x9, 91f
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1648]
91: ADDR x0, dw_sm_err_apply
    mov x1, #dw_sm_err_apply_len
    bl SYM(error_internal)
    ldr x9, [sp, #1672]
    str x0, [x9, #MAR_EXIT_CODE]
    mov x0, #2
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1712
    ret

// dw_mig_apply_core_heal(x0=SU*, x1=0, x2=STR* before_dir_out, x3=STR* fallback_out, x4=u64* from_ver_out) -> 0 migrated, 1 fallback, 0x100+ec error, NOT_MINE
dw_mig_apply_core_heal:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95] MIG_APPLY_RES (48B)
    mov x19, x3                     // fallback_out
    mov x20, x4                     // from_ver_out
    mov x3, x2                      // before_dir_out
    mov x2, #0                      // applied_json_out = 0
    add x4, sp, #48
    bl dw_mig_apply_core
    cmn x0, #1
    b.eq 99f
    cbnz x0, 1f
    ldr x9, [sp, #(48 + MAR_FROM_VER)]
    str x9, [x20]
    mov x0, #0
    b 99f
1:  cmp x0, #1
    b.ne 2f
    ldp x9, x10, [sp, #(48 + MAR_FB_P)]
    stp x9, x10, [x19]
    mov x0, #1
    b 99f
2:  ldr x0, [sp, #(48 + MAR_EXIT_CODE)]
    add x0, x0, #0x100
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// int64_t doc_migrate_startup(SETUP *, uint64_t zero, STR *before, STR *reason, uint64_t *from): a command opens a database of schema 13 to 18: 0 it is migrated, 1 br refuses it (and nothing
// is written), 256 + status with an error, NOT_MINE
FN(doc_migrate_startup)
    sub sp, sp, #(80 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR the name  [sp, #64]: STR its folder  [sp, #80]: SETUP with the whole path, as br's receipts and its notice have it
    mov x19, x0
    mov x20, x2
    mov x21, x3
    mov x22, x4
    add x0, sp, #80
    mov x1, x19
    mov x2, #SU_SIZE
    bl dw_memcpy
    add x0, x19, #SU_DB
    add x1, sp, #48
    bl dw_file_name
    cbz x0, 8f
    add x0, x19, #SU_DB
    add x1, sp, #64
    bl dw_parent_dir
    cbz x0, 8f
    ldr x9, [sp, #72]
    cbnz x9, 1f
    ADDR x9, dw_s_dot
    mov x10, #1
    stp x9, x10, [sp, #64]
1:  ldr x0, [sp, #64]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #48]
    add x4, sp, #(80 + SU_DB)
    bl dw_join_path
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #(80 + SU_DIR)
    bl SYM(file_canon_dir)
    cbnz x0, 8f
    add x0, sp, #80
    mov x1, #0
    mov x2, x20
    mov x3, x21
    mov x4, x22
    bl dw_mig_apply_core_heal
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + SU_SIZE)
    ret
END(doc_migrate_startup)

// dw_heal_render_migrated(x0=is_json, x1=from_ver, x2=STR* before_dir) -> 0
dw_heal_render_migrated:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] DVEC sb
    mov x19, x0                     // is_json
    mov x20, x1                     // from_ver
    mov x21, x2                     // before_dir
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    cbz x19, 1f
    add x0, sp, #48
    ADDR x1, dw_s_hliv_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_sm_hm_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, dw_sm_hm_j3
    bl SYM(doc_sb_put_c)
    b 2f
1:  add x0, sp, #48
    ADDR x1, dw_s_hliv_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, dw_sm_hm_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    mov w1, #10
    bl SYM(doc_sb_byte)
2:  ldp x0, x1, [sp, #(48 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// dw_mig_apply_cmd(x0=LINE*, x1=SU*) -> exit status or NOT_MINE
dw_mig_apply_cmd:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   STR token_trimmed
    // [sp, #64..79]   STR applied_json
    // [sp, #80..95]   STR before_dir
    // [sp, #96..143]  MIG_APPLY_RES (48B)
    // [sp, #144..167] DVEC sb
    mov x19, x0                     // line
    mov x20, x1                     // su

    // is_json
    mov x0, x19
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x21, x0
    mov x0, x19
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x21, x21, x0                // the line alone, never the environment

    // Trim --plan-token
    mov x0, x19
    mov w1, #OPT_PLAN_TOKEN
    bl SYM(line_value)
    cbz x0, 97f
    mov x22, x0
11: ldrb w9, [x22]
    cmp w9, #' '
    b.eq 12f
    cmp w9, #9
    b.eq 12f
    cmp w9, #10
    b.eq 12f
    cmp w9, #13
    b.ne 13f
12: add x22, x22, #1
    b 11b
13: mov x0, x22
    bl dw_c_len
14: cbz x0, 15f
    sub x9, x0, #1
    ldrb w10, [x22, x9]
    cmp w10, #' '
    b.eq 145f
    cmp w10, #9
    b.eq 145f
    cmp w10, #10
    b.eq 145f
    cmp w10, #13
    b.ne 15f
145: mov x0, x9
    b 14b
15: stp x22, x0, [sp, #48]

    mov x0, x20
    add x1, sp, #48
    add x2, sp, #64
    add x3, sp, #80
    add x4, sp, #96
    bl dw_mig_apply_core
    cmn x0, #1
    b.eq 97f
    cbz x0, 20f
    cmp x0, #1
    b.ne 19f
    ldr x9, [sp, #(96 + MAR_FB_N)]
    cbz x9, 97f
    mov x0, x20
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldp x0, x1, [sp, #(96 + MAR_FB_P)]
    bl dw_report_migration_refusal
    b 99f
19: ldr x0, [sp, #(96 + MAR_EXIT_CODE)]
    b 99f

20: cbnz x21, 25f
    // Text output
    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, dw_sm_atxt_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldr x1, [sp, #(96 + MAR_FROM_VER)]
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, dw_sm_atxt_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [sp, #(96 + MAR_RUNID_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, dw_sm_atxt_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [sp, #(96 + MAR_RUNID_P)]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, dw_sm_atxt_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    mov w1, #10
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #(144 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

25: ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ADDR x0, dw_sm_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// UNDO_MIG_ARGS (112 bytes)
#define UMA_RUNID_P     0
#define UMA_RUNID_N     8
#define UMA_DRY         16
#define UMA_DBP_P       24
#define UMA_DBP_N       32
#define UMA_QPATH_P     40
#define UMA_QPATH_N     48
#define UMA_APSHA_P     56
#define UMA_RAW_EXPB    64
#define UMA_LOG_EXPB    72
#define UMA_RAW_LIVEB   80
#define UMA_LOG_LIVEB   88
#define UMA_RAW_REST    96
#define UMA_LOG_REST    104
#define UMA_SIZE        112

// dw_parse_raw_witness_jv(x0=const JSONV* jv, x1=RAW_COMP out[4]) -> 1 ok, 0 err
dw_parse_raw_witness_jv:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // jv
    mov x20, x1                     // out[4]
    mov x0, x20
    mov x1, #(4 * RC_SIZE)
    bl dw_memzero

    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 9f
    mov x0, x19
    ADDR x1, dw_sm_k_comps
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 9f
    ldp x21, x9, [x0, #JV_A]        // JSONV* elems, len
    cmp x9, #4
    b.ne 9f

    mov x22, #0
1:  cmp x22, #4
    b.hs 8f
    mov x9, #JV_SIZE
    madd x23, x22, x9, x21          // &elems[i]
    ldr x9, [x23, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 9f
    mov x9, #RC_SIZE
    madd x24, x22, x9, x20          // &out[i]

    // suffix
    mov x0, x23
    ADDR x1, dw_sm_k_suf
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    ADDR x11, dw_raw_sfxs
    ldr x2, [x11, x22, lsl #3]
    stp x2, x10, [x24, #RC_SUF]     // store NUL-terminated cstr ptr + len!
    mov x0, x9
    mov x1, x10
    bl dw_str_eq_c
    cbz x0, 9f

    // present
    mov x0, x23
    ADDR x1, dw_sm_k_pres
    mov x2, #7
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne 9f
    ldr x25, [x0, #JV_A]
    str x25, [x24, #RC_PRESENT]
    cbz x25, 15f

    // present == true: length (u64), sha256 (64-char str), unix_mode (u64 or null)
    mov x0, x23
    ADDR x1, dw_sm_k_len
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #JV_A]
    str x9, [x24, #RC_LEN]

    mov x0, x23
    ADDR x1, dw_sm_k_sha
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    cmp x10, #64
    b.ne 9f
    str x9, [x24, #RC_SHA_P]

    mov x0, x23
    ADDR x1, dw_sm_k_umode
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 19f
    ldr x9, [x0, #JV_KIND]
    cbz x9, 19f
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #JV_A]
    str x9, [x24, #RC_MODE]
    b 19f

15: // present == false: length/sha256/unix_mode must be null
    mov x0, x23
    ADDR x1, dw_sm_k_len
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 19f
    ldr x9, [x0, #JV_KIND]
    cbnz x9, 9f
19: add x22, x22, #1
    b 1b

8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_parse_logical_witness_jv(x0=const JSONV* jv, x1=LOG_WIT* out) -> 1 ok, 0 err
dw_parse_logical_witness_jv:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    mov x1, #LW_SIZE
    bl dw_memzero

    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 9f

    mov x0, x19
    ADDR x1, dw_sm_k_uver
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #JV_A]
    str x9, [x20, #LW_UVER]

    mov x0, x19
    ADDR x1, dw_sm_k_ic
    mov x2, #15
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #LW_IC_P]

    mov x0, x19
    ADDR x1, dw_sm_k_ssha
    mov x2, #13
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    cmp x10, #64
    b.ne 9f
    str x9, [x20, #LW_SCHEMA_P]

    mov x0, x19
    ADDR x1, dw_sm_k_csha
    mov x2, #15
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    cmp x10, #64
    b.ne 9f
    str x9, [x20, #LW_CONT_P]

    mov x0, x19
    ADDR x1, dw_sm_k_tbls
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 9f
    ldp x21, x22, [x0, #JV_A]       // JSONV* elems, n
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    mov x9, #JV_SIZE
    madd x24, x23, x9, x21
    ldr x9, [x24, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 9f
    add x0, x20, #LW_TBLS_PTR
    mov x1, #TW_SIZE
    bl dw_vec_push
    mov x25, x0

    mov x0, x24
    ADDR x1, dw_sm_k_name
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x25, #TW_NAME]

    mov x0, x24
    ADDR x1, dw_sm_k_rcnt
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #JV_A]
    str x9, [x25, #TW_COUNT]

    mov x0, x24
    ADDR x1, dw_sm_k_rsha
    mov x2, #11
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    cmp x10, #64
    b.ne 9f
    str x9, [x25, #TW_SHA_P]

    add x23, x23, #1
    b 1b

8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dw_raw_witness_eq(x0=RAW_COMP a[4], x1=RAW_COMP b[4], x2=ignore_shm) -> 1 eq, 0 neq
dw_raw_witness_eq:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, #4
    b.hs 8f
    cbz x21, 11f
    cmp x22, #2                     // suffix 2 is "-shm"
    b.eq 19f
11: mov x9, #RC_SIZE
    madd x10, x22, x9, x19
    madd x11, x22, x9, x20
    ldr x12, [x10, #RC_PRESENT]
    ldr x13, [x11, #RC_PRESENT]
    cmp x12, x13
    b.ne 9f
    cbz x12, 19f
    ldr x12, [x10, #RC_LEN]
    ldr x13, [x11, #RC_LEN]
    cmp x12, x13
    b.ne 9f
    ldr x12, [x10, #RC_MODE]
    ldr x13, [x11, #RC_MODE]
    cmp x12, x13
    b.ne 9f
    ldr x0, [x10, #RC_SHA_P]
    ldr x1, [x11, #RC_SHA_P]
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 9f
19: add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_logical_witness_eq(x0=LOG_WIT* a, x1=LOG_WIT* b) -> 1 eq, 0 neq
dw_logical_witness_eq:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #LW_UVER]
    ldr x10, [x20, #LW_UVER]
    cmp x9, x10
    b.ne 9f
    ldp x0, x1, [x19, #LW_IC_P]
    ldp x2, x3, [x20, #LW_IC_P]
    bl dw_str_eq
    cbz x0, 9f
    ldr x0, [x19, #LW_SCHEMA_P]
    ldr x1, [x20, #LW_SCHEMA_P]
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 9f
    ldr x0, [x19, #LW_CONT_P]
    ldr x1, [x20, #LW_CONT_P]
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 9f
    ldr x21, [x19, #LW_TBLS_LEN]
    ldr x10, [x20, #LW_TBLS_LEN]
    cmp x21, x10
    b.ne 9f
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    ldr x9, [x19, #LW_TBLS_PTR]
    ldr x10, [x20, #LW_TBLS_PTR]
    add x9, x9, x22, lsl #5
    add x10, x10, x22, lsl #5
    ldr x11, [x9, #TW_COUNT]
    ldr x12, [x10, #TW_COUNT]
    cmp x11, x12
    b.ne 9f
    ldp x0, x1, [x9, #TW_NAME]
    ldp x2, x3, [x10, #TW_NAME]
    bl dw_str_eq
    cbz x0, 9f
    ldr x9, [x19, #LW_TBLS_PTR]
    ldr x10, [x20, #LW_TBLS_PTR]
    add x9, x9, x22, lsl #5
    add x10, x10, x22, lsl #5
    ldr x0, [x9, #TW_SHA_P]
    ldr x1, [x10, #TW_SHA_P]
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_emit_undo_receipt_json(x0=DVEC* sb, x1=UNDO_MIG_ARGS* u)
dw_emit_undo_receipt_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // sb
    mov x20, x1                     // uma

    ADDR x1, dw_sm_ur_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #UMA_RUNID_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_ur_2
    bl SYM(doc_sb_put_c)
    ldr x9, [x20, #UMA_DRY]
    ADDR x1, dw_s_true
    ADDR x10, dw_s_false
    cmp x9, #0
    csel x1, x1, x10, ne
    mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, dw_sm_j_dbp
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #UMA_DBP_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_ur_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #UMA_QPATH_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_ur_4
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #UMA_APSHA_P]
    mov x2, #64
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, dw_sm_ur_5
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #UMA_RAW_EXPB]
    bl dw_emit_raw_witness_json
    mov x0, x19
    ADDR x1, dw_sm_ur_6
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #UMA_LOG_EXPB]
    bl dw_emit_logical_witness_json
    mov x0, x19
    ADDR x1, dw_sm_ur_7
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #UMA_RAW_LIVEB]
    bl dw_emit_raw_witness_json
    mov x0, x19
    ADDR x1, dw_sm_ur_8
    bl SYM(doc_sb_put_c)
    ldr x1, [x20, #UMA_LOG_LIVEB]
    cbnz x1, 1f
    mov x0, x19
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 2f
1:  mov x0, x19
    bl dw_emit_logical_witness_json
2:  mov x0, x19
    ADDR x1, dw_sm_ur_9
    bl SYM(doc_sb_put_c)
    ldr x1, [x20, #UMA_RAW_REST]
    cbnz x1, 3f
    mov x0, x19
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 4f
3:  mov x0, x19
    bl dw_emit_raw_witness_json
4:  mov x0, x19
    ADDR x1, dw_sm_ur_10
    bl SYM(doc_sb_put_c)
    ldr x1, [x20, #UMA_LOG_REST]
    cbnz x1, 5f
    mov x0, x19
    ADDR x1, dw_s_null
    bl SYM(doc_sb_put_c)
    b 6f
5:  mov x0, x19
    bl dw_emit_logical_witness_json
6:  mov x0, x19
    ADDR x1, dw_s_nl_rbrace
    bl SYM(doc_sb_put_c)

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_emit_mig_undo_out(x0=is_json, x1=UNDO_MIG_ARGS* u) -> 0
dw_emit_mig_undo_out:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] DVEC sb
    mov x19, x0                     // is_json
    mov x20, x1                     // uma
    add x0, sp, #32
    mov x1, #2048
    bl SYM(doc_sb_init)
    cbz x19, 1f
    add x0, sp, #32
    mov x1, x20
    bl dw_emit_undo_receipt_json
    add x0, sp, #32
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 9f
1:  ldr x9, [x20, #UMA_DRY]
    cbz x9, 2f
    add x0, sp, #32
    ADDR x1, dw_sm_ut_dry1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #UMA_RUNID_P]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    ADDR x1, dw_sm_ut_dry2
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #UMA_QPATH_P]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 9f
2:  add x0, sp, #32
    ADDR x1, dw_sm_ut_liv1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #UMA_RUNID_P]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    ADDR x1, dw_sm_ut_liv2
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20, #UMA_QPATH_P]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    mov w1, #10
    bl SYM(doc_sb_byte)
9:  ldp x0, x1, [sp, #(32 + WV_PTR)]
    bl SYM(out_bytes)
    mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// dw_mig_undo_live(x0=SU*, x1=STR* run_id, x2=STR* run_dir, x3=is_json, x4=dry_run) -> exit status or NOT_MINE
dw_mig_undo_live:
    sub sp, sp, #2432
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..223]    HOLD (128B)
    // [sp, #224..239]   STR tmp_p1
    // [sp, #240..255]   STR tmp_p2
    // [sp, #256..271]   STR mapped1 (applied.json)
    // [sp, #272..287]   STR mapped2 (undone.json / prepared.json / commit-ready.json)
    // [sp, #288..311]   JSONV jv_app (24B)
    // [sp, #312..335]   JSONV jv_aux (24B)
    // [sp, #336..367]   JSONV_ERR jerr (32B)
    // [sp, #368..439]   char app_sha[72]
    // [sp, #440..463]   DVEC sb (24B)
    // [sp, #464..479]   STR before_dir
    // [sp, #480..495]   STR q_parent
    // [sp, #496..511]   STR q_dir
    // [sp, #512..527]   STR cand_dir
    // [sp, #528..543]   STR cand_path
    // [sp, #544..559]   STR db_parent
    // [sp, #560..575]   STR msg_str
    // [sp, #576..767]   RAW_COMP raw_before[4] (192B)
    // [sp, #768..831]   LOG_WIT log_before (64B)
    // [sp, #832..1023]  RAW_COMP raw_after[4] (192B)
    // [sp, #1024..1087] LOG_WIT log_after (64B)
    // [sp, #1088..1279] RAW_COMP raw_live[4] (192B)
    // [sp, #1280..1343] LOG_WIT log_live (64B)
    // [sp, #1344..1535] RAW_COMP raw_rest[4] (192B)
    // [sp, #1536..1599] LOG_WIT log_rest (64B)
    // [sp, #1600..1711] UNDO_MIG_ARGS uma (112B)
    // [sp, #1712..1903] RAW_COMP u_raw_live[4] (192B) (for idempotent undone.json)
    // [sp, #1904..1967] LOG_WIT u_log_live (64B)
    // [sp, #1968..1975] DDB* ddb
    // [sp, #1976..1983] u64 hold_active
    // [sp, #1984..1991] u64 has_raw_after
    // [sp, #1992..1999] u64 has_log_after
    // [sp, #2000..2007] u64 has_log_live
    // [sp, #2008..2015] u64 is_json
    // [sp, #2016..2023] u64 dry_run
    // [sp, #2024..2039] STR undone_path
    // [sp, #2040..2055] STR applied_path
    mov x19, x0                     // SU*
    mov x20, x1                     // run_id STR*
    mov x21, x2                     // run_dir STR*
    str x3, [sp, #2008]             // is_json
    str x4, [sp, #2016]             // dry_run
    str xzr, [sp, #1976]            // hold_active = 0
    str xzr, [sp, #1984]
    str xzr, [sp, #1992]
    str xzr, [sp, #2000]

    // Build paths: undone.json, applied.json, before/
    mov x0, x21
    ADDR x1, dw_s_undone_json
    add x2, sp, #2024
    bl dw_join_c
    mov x0, x21
    ADDR x1, dw_s_applied_json
    add x2, sp, #2040
    bl dw_join_c
    mov x0, x21
    ADDR x1, dw_sm_s_before
    add x2, sp, #464
    bl dw_join_c

    // Always read & validate applied.json first (needed for both undone.json check & normal undo!)
    ldr x0, [sp, #2040]
    add x1, sp, #256
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #256]
    bl dw_sha256_hex
    mov x1, x0
    add x0, sp, #368                // app_sha
    mov x2, #65
    bl dw_memcpy
    ldp x0, x1, [sp, #256]
    add x2, sp, #288
    add x3, sp, #336
    bl SYM(jsonv_parse)
    cbnz x0, 90f
    ldr x9, [sp, #(288 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 90f

    // Validate applied.json core fields: schema_version, run_id, database_path, raw_before, logical_before, raw_after, logical_after
    add x0, sp, #288
    ADDR x1, dw_sm_k_sver
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x0, x1, [x0, #JV_A]
    ADDR x2, dw_sm_s_app_sc
    bl dw_str_eq_c
    cbz x0, 90f

    add x0, sp, #288
    ADDR x1, dw_s_k_run_id
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x0, x1, [x0, #JV_A]
    ldp x2, x3, [x20]
    bl dw_str_eq
    cbz x0, 90f

    add x0, sp, #288
    ADDR x1, dw_sm_k_dbp
    mov x2, #13
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x0, x1, [x0, #JV_A]
    ldp x2, x3, [x19, #SU_DB]
    bl dw_str_eq
    cbz x0, 90f

    // Parse raw_before & logical_before
    add x0, sp, #288
    ADDR x1, dw_sm_k_rb
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, 90f
    add x1, sp, #576
    bl dw_parse_raw_witness_jv
    cbz x0, 90f

    add x0, sp, #288
    ADDR x1, dw_sm_k_lb
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 90f
    add x1, sp, #768
    bl dw_parse_logical_witness_jv
    cbz x0, 90f

    // Parse optional raw_after & logical_after
    add x0, sp, #288
    ADDR x1, dw_sm_k_ra
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 11f
    ldr x9, [x0, #JV_KIND]
    cbz x9, 11f
    add x1, sp, #832
    bl dw_parse_raw_witness_jv
    cbz x0, 90f
    mov x9, #1
    str x9, [sp, #1984]

11: add x0, sp, #288
    ADDR x1, dw_sm_k_la
    mov x2, #13
    bl SYM(jsonv_get)
    cbz x0, 12f
    ldr x9, [x0, #JV_KIND]
    cbz x9, 12f
    add x1, sp, #1024
    bl dw_parse_logical_witness_jv
    cbz x0, 90f
    mov x9, #1
    str x9, [sp, #1992]

12: ldr x9, [sp, #1984]
    ldr x10, [sp, #1992]
    orr x9, x9, x10
    cbz x9, 90f                     // must have at least one committed-state witness

    // Validate prepared.json hash chain!
    add x0, sp, #288
    ADDR x1, dw_sm_k_psha
    mov x2, #23
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x22, x23, [x0, #JV_A]
    cmp x23, #64
    b.ne 90f
    mov x0, x21
    ADDR x1, dw_sm_f_prep
    add x2, sp, #224
    bl dw_join_c
    ldr x0, [sp, #224]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #272]
    bl dw_sha256_hex
    mov x1, x22
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 90f

    // Validate commit-ready.json exists and parses as JSON object
    mov x0, x21
    ADDR x1, dw_sm_f_cr
    add x2, sp, #224
    bl dw_join_c
    ldr x0, [sp, #224]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #272]
    add x2, sp, #312
    add x3, sp, #336
    bl SYM(jsonv_parse)
    cbnz x0, 90f

    // ---- STEP A: Idempotent check if undone.json ALREADY exists! ----
    ldr x0, [sp, #2024]
    bl dw_stat_exists
    cbz x0, 20f

    ldr x0, [sp, #2024]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 90f
    ldp x0, x1, [sp, #272]
    add x2, sp, #312
    add x3, sp, #336
    bl SYM(jsonv_parse)
    cbnz x0, 90f
    ldr x9, [sp, #(312 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 90f

    // Validate undone.json: schema_version, run_id, database_path, dry_run==false, applied_receipt_sha256, quarantine_path
    add x0, sp, #312
    ADDR x1, dw_sm_k_sver
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x0, x1, [x0, #JV_A]
    ADDR x2, dw_sm_s_undo_sc
    bl dw_str_eq_c
    cbz x0, 90f

    add x0, sp, #312
    ADDR x1, dw_sm_k_apsha
    mov x2, #22
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x0, x1, [x0, #JV_A]
    cmp x1, #64
    b.ne 90f
    add x1, sp, #368
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 90f

    add x0, sp, #312
    ADDR x1, dw_sm_k_dry
    mov x2, #7
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne 90f
    ldr x9, [x0, #JV_A]
    cbnz x9, 90f

    add x0, sp, #312
    ADDR x1, dw_sm_k_qpath
    mov x2, #15
    bl SYM(jsonv_get)
    cbz x0, 90f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 90f
    ldp x9, x10, [x0, #JV_A]
    add x11, sp, #496
    stp x9, x10, [x11]

    // Parse raw_live_before_undo, raw_restored, logical_restored
    add x0, sp, #312
    ADDR x1, dw_sm_k_rlb
    mov x2, #20
    bl SYM(jsonv_get)
    cbz x0, 90f
    add x1, sp, #1712
    bl dw_parse_raw_witness_jv
    cbz x0, 90f

    add x0, sp, #312
    ADDR x1, dw_sm_k_rr
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, 90f
    add x1, sp, #1344
    bl dw_parse_raw_witness_jv
    cbz x0, 90f

    add x0, sp, #312
    ADDR x1, dw_sm_k_lr
    mov x2, #16
    bl SYM(jsonv_get)
    cbz x0, 90f
    add x1, sp, #1536
    bl dw_parse_logical_witness_jv
    cbz x0, 90f

    // Verify quarantine dir still matches raw_live_before_undo
    add x0, x19, #SU_DB
    add x1, sp, #496
    add x2, sp, #1712
    bl dw_mig_verify_family_dir
    cbz x0, 90f

    // Verify live DB STILL matches restored state!
    ldr x0, [x19, #SU_DB]
    add x1, sp, #1968
    bl SYM(ddb_open_walk)
    cbnz x0, 18f
    ldr x0, [sp, #1968]
    add x1, sp, #1280
    bl dw_logical_witness
    cbnz x0, 18f
    add x0, sp, #1280
    add x1, sp, #1536
    bl dw_logical_witness_eq
    cbz x0, 18f
    add x0, x19, #SU_DB
    add x1, sp, #1088
    bl dw_raw_family_witness
    cbnz x0, 18f
    add x0, sp, #1088
    add x1, sp, #1344
    mov x2, #1                      // ignore -shm
    bl dw_raw_witness_eq
    cbz x0, 18f

    // Idempotent undo confirmed! Emit completed receipt!
    mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    // Fill UMA from undone.json (note: if is_json, emit exact undone.json bytes or re-emit)
    ldr x9, [sp, #2008]
    cbz x9, 17f
    ldp x0, x1, [sp, #272]
    bl SYM(out_bytes)
    // Ensure trailing newline
    ldp x9, x10, [sp, #272]
    cbz x10, 165f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    cmp w11, #10
    b.eq 165f
    ADDR x0, dw_sm_nl
    mov x1, #1
    bl SYM(out_bytes)
165: mov x0, #0
    b 99f

17: add x22, sp, #1600              // UMA (for text output)
    mov x0, x22
    mov x1, #UMA_SIZE
    bl dw_memzero
    ldp x9, x10, [x20]
    stp x9, x10, [x22, #UMA_RUNID_P]
    add x11, sp, #496
    ldp x9, x10, [x11]
    stp x9, x10, [x22, #UMA_QPATH_P]
    mov x0, #0
    mov x1, x22
    bl dw_emit_mig_undo_out
    b 99f

18: // Live DB changed since prior undo!
    mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    add x0, sp, #440
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #440
    ADDR x1, dw_sm_u_prevchg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_sm_u_prevchg2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(440 + WV_PTR)]
    bl SYM(error_internal)
    b 99f

20: // ---- STEP B: Normal undo (dry-run or live) ----
    // Verify before/ backup family matches raw_before!
    add x0, x19, #SU_DB
    add x1, sp, #464
    add x2, sp, #576
    bl dw_mig_verify_family_dir
    cbz x0, 90f

    // For live undo, the two write locks before anything changes (br's undo takes no lease of the openers)
    ldr x9, [sp, #2016]             // dry_run
    cbnz x9, 25f
    add x0, sp, #96
    mov x1, #H_SIZE
    bl dw_memzero
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_USE_TIMEOUT)
    add x2, sp, #96
    bl SYM(hold_take)
    cmn x0, #1
    b.eq 97f
    cbnz x0, 99f
    mov x9, #1
    str x9, [sp, #1976]             // hold_active = 1

25: // Probe live DB logical + raw witnesses
    ldr x0, [x19, #SU_DB]
    add x1, sp, #1968
    bl SYM(ddb_open_walk)
    cbnz x0, 26f
    ldr x0, [sp, #1968]
    cbz x0, 26f
    add x1, sp, #1280
    bl dw_logical_witness
    cbnz x0, 26f
    mov x9, #1
    str x9, [sp, #2000]             // has_log_live = 1
26: add x0, x19, #SU_DB
    add x1, sp, #1088
    bl dw_raw_family_witness
    cbnz x0, 90f

    // Require unchanged applied state!
    ldr x9, [sp, #1992]             // has_log_after
    cbz x9, 27f
    ldr x9, [sp, #2000]             // has_log_live
    cbz x9, 28f
    add x0, sp, #1280
    add x1, sp, #1024
    bl dw_logical_witness_eq
    cbnz x0, 30f
    b 28f
27: ldr x9, [sp, #1984]             // has_raw_after
    cbz x9, 28f
    add x0, sp, #1088
    add x1, sp, #832
    mov x2, #1                      // ignore -shm
    bl dw_raw_witness_eq
    cbnz x0, 30f

28: // Live database changed since migration -> refuse undo cleanly!
    ldr x9, [sp, #1976]
    cbz x9, 281f
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1976]
    b 282f
281: mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
282: add x0, sp, #440
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #440
    ADDR x1, dw_sm_u_chg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_sm_u_chg2
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #(440 + WV_PTR)]
    bl SYM(error_internal)
    b 99f

30: // Build quarantine_path = <run_dir>/undo-quarantine/undo-<YYYYMMDDTHHMMSS.uuuuuuZ>-<pid>
    mov x0, x21
    ADDR x1, dw_sm_s_uq
    add x2, sp, #480                // q_parent
    bl dw_join_c
    add x0, sp, #440
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #440
    ldp x1, x2, [sp, #480]
    bl SYM(doc_sb_put)
    add x0, sp, #440
    ADDR x1, dw_sm_s_sl_undo        // "/undo-"
    bl SYM(doc_sb_put_c)
    add x0, sp, #440
    bl dw_mig_fmt_stamp_pid
    add x0, sp, #440
    add x1, sp, #496                // q_dir
    bl dw_sb_to_str

    // Populate UNDO_MIG_ARGS
    add x22, sp, #1600
    mov x0, x22
    mov x1, #UMA_SIZE
    bl dw_memzero
    ldp x9, x10, [x20]
    stp x9, x10, [x22, #UMA_RUNID_P]
    ldr x9, [sp, #2016]
    str x9, [x22, #UMA_DRY]
    ldp x9, x10, [x19, #SU_DB]
    stp x9, x10, [x22, #UMA_DBP_P]
    add x11, sp, #496
    ldp x9, x10, [x11]
    stp x9, x10, [x22, #UMA_QPATH_P]
    add x9, sp, #368
    str x9, [x22, #UMA_APSHA_P]
    add x9, sp, #576
    str x9, [x22, #UMA_RAW_EXPB]
    add x9, sp, #768
    str x9, [x22, #UMA_LOG_EXPB]
    add x9, sp, #1088
    str x9, [x22, #UMA_RAW_LIVEB]
    ldr x9, [sp, #2000]
    cbz x9, 31f
    add x9, sp, #1280
    str x9, [x22, #UMA_LOG_LIVEB]

31: // If --dry-run: touch HOLD_TWO and emit preview!
    ldr x9, [sp, #2016]
    cbz x9, 35f
    mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
    ldr x0, [sp, #2008]
    mov x1, x22
    bl dw_emit_mig_undo_out
    b 99f

35: // ---- LIVE UNDO ATOMIC EXCHANGE & QUARANTINE ----
    ldr x0, [sp, #480]              // undo-quarantine/
    mov x1, #0700
    bl SYM(sys_mkdir)
    ldr x0, [sp, #480]
    mov x1, #0700
    bl SYM(sys_chmod)

    // Write undo-prepared.json (dry_run=false, raw_restored=null, logical_restored=null)
    add x0, sp, #440
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #440
    mov x1, x22
    bl dw_emit_undo_receipt_json
    mov x0, x21
    ADDR x1, dw_sm_f_uprep
    add x2, sp, #224
    bl dw_join_c
    ldr x0, [sp, #224]
    ldp x1, x2, [sp, #(440 + WV_PTR)]
    mov x3, #0600
    bl SYM(file_put_mode)
    cbnz x0, 90f

    // Create <quarantine_dir> and <run_dir>/undo-restored-candidate
    ldr x0, [sp, #496]
    mov x1, #0700
    bl SYM(sys_mkdir)
    cbnz x0, 90f
    mov x0, x21
    ADDR x1, dw_sm_s_urc
    add x2, sp, #512                // cand_dir
    bl dw_join_c
    ldr x0, [sp, #512]
    mov x1, #0700
    bl SYM(sys_mkdir)
    ldr x0, [sp, #512]
    mov x1, #0700
    bl SYM(sys_chmod)

    // Copy before/<db_fname> -> undo-restored-candidate/<db_fname> with raw_before[0].mode
    add x0, sp, #464
    add x1, x19, #SU_DB
    ADDR x2, dw_s_empty
    add x3, sp, #224                // backup_main
    bl dw_mig_backup_comp_path
    add x0, sp, #512
    add x1, x19, #SU_DB
    ADDR x2, dw_s_empty
    add x3, sp, #528                // cand_path
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #224]
    add x1, sp, #240                // bytes
    bl SYM(file_map)
    cbnz x0, 90f
    ldr x0, [sp, #528]
    ldp x1, x2, [sp, #240]
    add x11, sp, #576
    ldr x3, [x11, #RC_MODE]
    and x3, x3, #0777
    bl SYM(file_put_mode)
    cbnz x0, 90f

    // ATOMIC EXCHANGE cand_path <-> live db_path!
    ldr x0, [sp, #528]
    ldr x1, [x19, #SU_DB]
    NUMBER w2, RENAME_F_EXCHANGE
    bl SYM(sys_rename_ex)
    cbnz x0, 90f

    // Move displaced applied main (now at cand_path) -> <quarantine_dir>/<db_fname>
    add x0, sp, #496
    add x1, x19, #SU_DB
    ADDR x2, dw_s_empty
    add x3, sp, #224
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #528]
    ldr x1, [sp, #224]
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    cbnz x0, 90f

    // Quarantine any present live sidecars (-wal, -shm, -journal) from raw_live -> <quarantine_dir>/
    mov x23, #1
36: cmp x23, #4
    b.hs 37f
    mov x9, #RC_SIZE
    add x10, sp, #1088
    madd x24, x23, x9, x10
    ldr x9, [x24, #RC_PRESENT]
    cbz x9, 365f
    add x0, x19, #SU_DB
    ldr x1, [x24, #RC_SUF]
    add x2, sp, #224
    bl SYM(doc_sidecar_path)
    add x0, sp, #496
    add x1, x19, #SU_DB
    ldr x2, [x24, #RC_SUF]
    add x3, sp, #240
    bl dw_mig_backup_comp_path
    ldr x0, [sp, #224]
    ldr x1, [sp, #240]
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    cbnz x0, 90f
365: add x23, x23, #1
    b 36b

37: // Restore any present backup sidecars (-wal, -shm, -journal) from before/ -> live family
    mov x23, #1
38: cmp x23, #4
    b.hs 39f
    mov x9, #RC_SIZE
    add x10, sp, #576
    madd x24, x23, x9, x10
    ldr x9, [x24, #RC_PRESENT]
    cbz x9, 385f
    add x0, sp, #464
    add x1, x19, #SU_DB
    ldr x2, [x24, #RC_SUF]
    add x3, sp, #224                // backup sidecar
    bl dw_mig_backup_comp_path
    add x0, x19, #SU_DB
    ldr x1, [x24, #RC_SUF]
    add x2, sp, #240                // live sidecar
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #224]
    add x1, sp, #256
    bl SYM(file_map)
    cbnz x0, 90f
    ldr x0, [sp, #240]
    ldp x1, x2, [sp, #256]
    ldr x3, [x24, #RC_MODE]
    and x3, x3, #0777
    bl SYM(file_put_mode)
    cbnz x0, 90f
385: add x23, x23, #1
    b 38b

39: // Prove byte-for-byte raw restore AND logical restore!
    add x0, x19, #SU_DB
    add x1, sp, #1344               // raw_rest
    bl dw_raw_family_witness
    cbnz x0, 90f
    add x0, sp, #1344
    add x1, sp, #576
    mov x2, #0                      // exact raw match
    bl dw_raw_witness_eq
    cbz x0, 90f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #1968
    bl SYM(ddb_open_walk)
    cbnz x0, 90f
    ldr x0, [sp, #1968]
    add x1, sp, #1536               // log_rest
    bl dw_logical_witness
    cbnz x0, 90f
    add x0, sp, #1536
    add x1, sp, #768
    bl dw_logical_witness_eq
    cbz x0, 90f

    // Fsync dirs and write undone.json!
    add x0, x19, #SU_DB
    add x1, sp, #544
    bl dw_parent_dir
    ldr x0, [sp, #544]
    bl dw_mig_fsync_dir
    ldr x0, [sp, #496]
    bl dw_mig_fsync_dir
    ldr x0, [sp, #512]
    bl dw_mig_fsync_dir
    ldr x0, [x21]
    bl dw_mig_fsync_dir

    add x9, sp, #1344
    str x9, [x22, #UMA_RAW_REST]
    add x9, sp, #1536
    str x9, [x22, #UMA_LOG_REST]
    add x0, sp, #440
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #440
    mov x1, x22
    bl dw_emit_undo_receipt_json
    ldr x0, [sp, #2024]             // undone.json
    ldp x1, x2, [sp, #(440 + WV_PTR)]
    mov x3, #0600
    bl SYM(file_put_mode)
    cbnz x0, 90f
    ldr x0, [x21]
    bl dw_mig_fsync_dir

    // Drop locks and emit output!
    ldr x9, [sp, #1976]
    cbz x9, 40f
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1976]
40: ldr x0, [sp, #2008]
    mov x1, x22
    bl dw_emit_mig_undo_out
    b 99f

90: ldr x9, [sp, #1976]
    cbz x9, 91f
    add x0, sp, #96
    bl SYM(hold_drop)
    str xzr, [sp, #1976]
    b 92f
91: mov x0, x19
    mov x1, #HOLD_TWO
    bl dw_touch_locks
92: ADDR x0, dw_sm_err_undo
    mov x1, #dw_sm_err_undo_len
    bl SYM(error_internal)
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #2432
    ret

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
TEXT_LIT dw_s_only_here, "br: beads.db has changed in a way that this port can't repair. The database is as it was\n"
TEXT_LIT dw_s_no_look, "br: this port can't inspect the tracker after its first repairs. Nothing more was changed\n"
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
dw_s_rules_1:               .asciz "Internal error: schema migration refused because PRAGMA integrity_check returned diagnostics that are not eligible for reviewed page-layout maintenance: \""
dw_s_rules_2:               .asciz "CHECK constraint failed in issues"
dw_s_rules_3:               .asciz "\\n"
dw_s_tombstone_w:           .asciz "tombstone"
dw_s_closed_w:              .asciz "closed"
TEXT_LIT dw_s_batch,        "execute_batch failed on statement: INSERT INTO main.dependencies\n            (rowid, issue_id, depends_on_id, type, created_at, created_by, metadata, thread_id)\n            SELECT source_rowid, issue_id, depends_on_id, type, created_at,\n                   created_by, metadata, thread_id FROM main.dependencies_v19_stage\nError: ForeignKeyViolation\n"
dw_s_v13_req2:              .asciz "->19 migration requires table "
dw_s_v13_req3:              .asciz ", but it is absent"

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
TEXT_LIT dw_s_sole, "index repair requires a verified sole opener; close peer br processes and retry"
TEXT_LIT dw_s_rec_wal_frames, "engine recovery refused before opening: WAL contains frames that may hold committed, uncheckpointed changes; close other database readers/writers and have the owning SQLite engine complete a truncating checkpoint before retrying; do not delete or replace the WAL or rebuild this database from JSONL"
dw_s_rec_sm_mid:            .ascii SEP_S ".br_recovery" SEP_S "schema-migrations" SEP_S "\0"
dw_s_z_dash:                .asciz "Z-"
dw_ec_internal:             .asciz "INTERNAL_ERROR"
dw_ec_database:             .asciz "DATABASE_ERROR"
dw_s_rule_title:            .ascii "CHECK constraint failed: length(title) <= 500"
.equ dw_s_rule_title_len, . - dw_s_rule_title
dw_s_rule_priority:         .ascii "CHECK constraint failed: priority >= 0 AND priority <= 4"
.equ dw_s_rule_priority_len, . - dw_s_rule_priority
dw_s_rule_closed:           .ascii "CHECK constraint failed: status = 'closed' AND closed_at IS NOT NULL OR status = 'tombstone' OR status NOT IN ('closed', 'tombstone') AND closed_at IS NULL"
.equ dw_s_rule_closed_len, . - dw_s_rule_closed
dw_s_rule_tomb:             .ascii "tombstone"
.equ dw_s_rule_tomb_len, . - dw_s_rule_tomb
dw_s_rule_shut:             .ascii "closed"
.equ dw_s_rule_shut_len, . - dw_s_rule_shut
dw_s_carry_1:               .ascii "schema-heal restore rehearsal failed; the live database rebuild was not started"
.equ dw_s_carry_1_len, . - dw_s_carry_1
dw_s_carry_2:               .ascii ": Rebuild from JSONL succeeded, but failed to restore "
.equ dw_s_carry_2_len, . - dw_s_carry_2
dw_s_carry_3:               .ascii " dirty unflushed issue(s) and refresh their blocked-state cache. Issue restoration is atomic, but a cache-refresh failure can occur after restored rows have committed. Inspect the retained recovery evidence before attempting another repair."
.equ dw_s_carry_3_len, . - dw_s_carry_3
dw_s_carry_4:               .ascii ": Database error: "
.equ dw_s_carry_4_len, . - dw_s_carry_4
dw_ek_message:              .asciz "message"
dw_ek_wrapper_ctx:          .asciz "wrapper_context"

dw_s_rec_sm_rel:            .asciz ".br_recovery/schema-migrations"
dw_s_undone_json:           .asciz "undone.json"
dw_s_applied_json:          .asciz "applied.json"
dw_s_msu_badid:             .asciz "invalid schema migration run id "
dw_s_msu_noart:             .asciz "schema migration artifact does not exist: "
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
dw_only_tables:     // br's AUXILIARY_HISTORY_TABLES, and the list of unsaved issues
    .quad dw_ct_09, dw_ct_10, dw_ct_13, dw_ct_12, dw_ct_05, dw_ct_03, dw_ct_02, dw_ct_01, 0

dw_meta_must:       // the rows that br gives a database which hasn't them
    .quad dw_mm_1, dw_mm_2, dw_mm_3, dw_mm_4, dw_mm_5, dw_mm_6, dw_mm_7, 0

dw_lw_relations:    // whose rows br reads for each issue that stays
    .quad dw_lw_labels, dw_lw_deps, dw_lw_comments, 0

dw_raw_sfxs:
    .quad dw_suf_empty, dw_suf_wal, dw_suf_shm, dw_suf_journal

// The tables that a migration makes: name, br's words, the last schema that it makes them for
.p2align 3
dw_mig_made:
    .quad dw_sh_n8, dw_mk_n8, 18
    .quad dw_sh_n2, dw_mk_n2, 15
    .quad dw_sh_n1, dw_mk_n1, 15
    .quad dw_sh_n3, dw_mk_n3, 16
    .quad 0

// The tables and indexes that br's releases made for the schemas 13 to 19, with the fingerprints of their definitions: name, an index's table, sha256; unique, first schema, last schema
dw_shapes:
    .quad dw_sh_n0, 0, dw_sh_h0
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n1, 0, dw_sh_h1
    .byte 0, 16, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n2, 0, dw_sh_h2
    .byte 0, 16, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n3, 0, dw_sh_h3
    .byte 0, 17, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n4, 0, dw_sh_h4
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n5, 0, dw_sh_h5
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n6, 0, dw_sh_h6
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n7, 0, dw_sh_h7
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n8, 0, dw_sh_h8
    .byte 0, 13, 18, 0, 0, 0, 0, 0
    .quad dw_sh_n9, 0, dw_sh_h9
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n10, 0, dw_sh_h10
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n11, 0, dw_sh_h11
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n12, 0, dw_sh_h12
    .byte 0, 15, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n13, 0, dw_sh_h13
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n58, 0, dw_sh_h14
    .byte 0, 13, 17, 0, 0, 0, 0, 0
    .quad dw_sh_n58, 0, dw_sh_h15
    .byte 0, 18, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n59, 0, dw_sh_h16
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n60, 0, dw_sh_h17
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n61, 0, dw_sh_h18
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n14, dw_sh_n0, dw_sh_h19
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n15, dw_sh_n1, dw_sh_h20
    .byte 0, 16, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n16, dw_sh_n2, dw_sh_h21
    .byte 0, 16, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n17, dw_sh_n3, dw_sh_h22
    .byte 0, 17, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n18, dw_sh_n3, dw_sh_h23
    .byte 0, 17, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n19, dw_sh_n3, dw_sh_h24
    .byte 0, 17, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n20, dw_sh_n5, dw_sh_h25
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n21, dw_sh_n5, dw_sh_h26
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n22, dw_sh_n6, dw_sh_h27
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n23, dw_sh_n6, dw_sh_h28
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n24, dw_sh_n7, dw_sh_h29
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n25, dw_sh_n8, dw_sh_h30
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n26, dw_sh_n8, dw_sh_h31
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n27, dw_sh_n8, dw_sh_h32
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n28, dw_sh_n8, dw_sh_h33
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n29, dw_sh_n8, dw_sh_h34
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n30, dw_sh_n8, dw_sh_h35
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n31, dw_sh_n9, dw_sh_h36
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n32, dw_sh_n10, dw_sh_h37
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n33, dw_sh_n10, dw_sh_h38
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n34, dw_sh_n10, dw_sh_h39
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n35, dw_sh_n10, dw_sh_h40
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n36, dw_sh_n12, dw_sh_h41
    .byte 0, 15, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n37, dw_sh_n12, dw_sh_h42
    .byte 0, 15, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n38, dw_sh_n13, dw_sh_h43
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n39, dw_sh_n58, dw_sh_h44
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n40, dw_sh_n58, dw_sh_h45
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n41, dw_sh_n58, dw_sh_h46
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n42, dw_sh_n58, dw_sh_h47
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n43, dw_sh_n58, dw_sh_h48
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n44, dw_sh_n58, dw_sh_h49
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n45, dw_sh_n58, dw_sh_h50
    .byte 1, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n46, dw_sh_n58, dw_sh_h51
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n47, dw_sh_n58, dw_sh_h52
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n48, dw_sh_n58, dw_sh_h53
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n49, dw_sh_n58, dw_sh_h54
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n50, dw_sh_n58, dw_sh_h55
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n51, dw_sh_n58, dw_sh_h56
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n52, dw_sh_n58, dw_sh_h57
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n53, dw_sh_n58, dw_sh_h58
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n54, dw_sh_n58, dw_sh_h59
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n55, dw_sh_n59, dw_sh_h60
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n56, dw_sh_n59, dw_sh_h61
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n57, dw_sh_n60, dw_sh_h62
    .byte 0, 13, 19, 0, 0, 0, 0, 0
    .quad dw_sh_n8, 0, dw_sh_dep19
    .byte 0, 19, 19, 0, 0, 0, 0, 0
    .quad 0, 0, 0, 0
// the tables that br looks at, in its order, and whether they belong to an issue
dw_shape_core:
    .quad dw_sh_n58, 0
    .quad dw_sh_n8, 1
    .quad dw_sh_n59, 1
    .quad dw_sh_n6, 1
    .quad dw_sh_n10, 1
    .quad dw_sh_n7, 0
    .quad dw_sh_n60, 0
    .quad dw_sh_n9, 1
    .quad dw_sh_n11, 1
    .quad dw_sh_n0, 1
    .quad dw_sh_n4, 1
    .quad 0, 0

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
dw_sh_n0: .asciz "blocked_issues_cache"
dw_sh_n1: .asciz "capacity_exemption_history"
dw_sh_n2: .asciz "capacity_exemptions"
dw_sh_n3: .asciz "capacity_occupancy"
dw_sh_n4: .asciz "child_counters"
dw_sh_n5: .asciz "close_metadata"
dw_sh_n6: .asciz "comments"
dw_sh_n7: .asciz "config"
dw_sh_n8: .asciz "dependencies"
dw_sh_n9: .asciz "dirty_issues"
dw_sh_n10: .asciz "events"
dw_sh_n11: .asciz "export_hashes"
dw_sh_n12: .asciz "gate_result_history"
dw_sh_n13: .asciz "gate_results"
dw_sh_n14: .asciz "idx_blocked_cache_blocked_at"
dw_sh_n15: .asciz "idx_capacity_exemption_history_issue"
dw_sh_n16: .asciz "idx_capacity_exemptions_capacity"
dw_sh_n17: .asciz "idx_capacity_occupancy_actor"
dw_sh_n18: .asciz "idx_capacity_occupancy_harness"
dw_sh_n19: .asciz "idx_capacity_occupancy_session"
dw_sh_n20: .asciz "idx_close_metadata_bypassed"
dw_sh_n21: .asciz "idx_close_metadata_recorded_at"
dw_sh_n22: .asciz "idx_comments_created_at"
dw_sh_n23: .asciz "idx_comments_issue"
dw_sh_n24: .asciz "idx_config_key"
dw_sh_n25: .asciz "idx_dependencies_blocking"
dw_sh_n26: .asciz "idx_dependencies_depends_on"
dw_sh_n27: .asciz "idx_dependencies_depends_on_type"
dw_sh_n28: .asciz "idx_dependencies_issue"
dw_sh_n29: .asciz "idx_dependencies_thread"
dw_sh_n30: .asciz "idx_dependencies_type"
dw_sh_n31: .asciz "idx_dirty_issues_marked_at"
dw_sh_n32: .asciz "idx_events_actor"
dw_sh_n33: .asciz "idx_events_created_at"
dw_sh_n34: .asciz "idx_events_issue"
dw_sh_n35: .asciz "idx_events_type"
dw_sh_n36: .asciz "idx_gate_result_history_issue"
dw_sh_n37: .asciz "idx_gate_result_history_scope"
dw_sh_n38: .asciz "idx_gate_results_issue"
dw_sh_n39: .asciz "idx_issues_assignee"
dw_sh_n40: .asciz "idx_issues_content_hash"
dw_sh_n41: .asciz "idx_issues_created_at"
dw_sh_n42: .asciz "idx_issues_defer_until"
dw_sh_n43: .asciz "idx_issues_due_at"
dw_sh_n44: .asciz "idx_issues_ephemeral"
dw_sh_n45: .asciz "idx_issues_external_ref_unique"
dw_sh_n46: .asciz "idx_issues_issue_type"
dw_sh_n47: .asciz "idx_issues_list_active_order"
dw_sh_n48: .asciz "idx_issues_pinned"
dw_sh_n49: .asciz "idx_issues_priority"
dw_sh_n50: .asciz "idx_issues_ready"
dw_sh_n51: .asciz "idx_issues_status"
dw_sh_n52: .asciz "idx_issues_status_priority_created"
dw_sh_n53: .asciz "idx_issues_tombstone"
dw_sh_n54: .asciz "idx_issues_updated_at"
dw_sh_n55: .asciz "idx_labels_issue"
dw_sh_n56: .asciz "idx_labels_label"
dw_sh_n57: .asciz "idx_metadata_key"
dw_sh_n58: .asciz "issues"
dw_sh_n59: .asciz "labels"
dw_sh_n60: .asciz "metadata"
dw_sh_n61: .asciz "sqlite_sequence"
dw_sh_h0: .ascii "bd894c0c705cd73333082ee637de0baa43dc240eda8b6a9becde1c3f088cccda"
dw_sh_h1: .ascii "1839bd73157e08a08ce8fe89422bc89c1e1390d226cf814230daa89745adea0e"
dw_sh_h2: .ascii "6382cfecdf010b1a9ee89f181bea7d1e10d77c74d0fd14c94684d8d902a3a153"
dw_sh_h3: .ascii "68c918e7dcc1f47c2a54da0368eac51d09499143e52a9e3b8b7ed732ad5b188e"
dw_sh_h4: .ascii "e0e9c749d444ddd5ab3dcf1ac1a237fe5ec6946bddcbf5ebece0c5dc3c57aa89"
dw_sh_h5: .ascii "18164b0295b26a55a3cef9cc91be233f8c8a367abbaebf1e9a50c63c6908128f"
dw_sh_h6: .ascii "5a1cd1f706c5e68b066d741619917b692946ce104ba03819c197991a2b56b3a8"
dw_sh_h7: .ascii "7ac7b4fa3377a2d41b80cbd20a166c1d4498a789125e56fcd27ae67c8ac79d9d"
dw_sh_h8: .ascii "e19ded4fa114b340988923d4f1b527740752969f3680f60ceaf01fbb9cbb4698"
dw_sh_h9: .ascii "abd3caa153a606c03de51bcf14ec80055d9eb375e272a1073cecf16fa973b47f"
dw_sh_h10: .ascii "caf8e5ba7d6201fb8d6914764dffc145d86dbc49e4c7e0d142022a66c3ecc088"
dw_sh_h11: .ascii "dee402de42ed884245bf5c8b5694b7e25b9dda7f6991216620e13c0a4bcbecfd"
dw_sh_h12: .ascii "517c9e02de1ffe9f2f491f2bcb2da878584d9d0597e917019027f4bf55836a52"
dw_sh_h13: .ascii "b17215777f48e0e0c54e133000796262bc689b1a782f3631a352b4e5c604a45e"
dw_sh_h14: .ascii "d018a58cb488a72a98e17eea2cc865044e89f1f971d091c0a5191d95bf71b7eb"
dw_sh_h15: .ascii "5eaf0c3663bd8993f90f9fd9eea7f19d8c9d9c1573d1158be2f6825b875cd37a"
dw_sh_h16: .ascii "09db9fcad97b6ee1ddf80a31b2f545b10aa175fb44301050bd7fbbd27389cfbf"
dw_sh_h17: .ascii "0aa8871cb5ff27d072b886e6ee1941a368f982b3c74db3b5044050dd9ea4a361"
dw_sh_h18: .ascii "e93a2205303a54f1dd8d5425478ca3f6b5b9f68a738a6cbee33575cd016c4d9d"
dw_sh_h19: .ascii "09a739472a64fa9467d20a20b5c25614ecf732586e032ebaa50aec2d1d4eaae6"
dw_sh_h20: .ascii "74065ef15c3d5f2f6298725d83c6efa9ce9214359d07a6cdccba071f6852dac8"
dw_sh_h21: .ascii "381a56a2fba93af7de4ac542bbe6f82d8762666c67ab3c4ecca1c658022384b7"
dw_sh_h22: .ascii "06408ef778e452d87bf0fc6812e881e9c740e68b56fa67a622c6221bd61ddbb0"
dw_sh_h23: .ascii "393738da6f20fcf2486b722ed2de4f609d54505a15e05146b720b4ca35fdc10a"
dw_sh_h24: .ascii "e34249b6b1f34a5583dbb3335a7684d7bff437b842228aa346ac2a606c68f254"
dw_sh_h25: .ascii "2bcccaf9fbaa64039a35f4bfce69dd7251a9e5a6fa65eda9dfb2b68dea6c5862"
dw_sh_h26: .ascii "edea9bbf33e366100c668d510c156da8e82c3c755e086295ad468dd41cd13b68"
dw_sh_h27: .ascii "2ff20fa8916476cec9c55175eb86004c82601cbee9e837ad0a9ff0a00e0260d8"
dw_sh_h28: .ascii "16c6a62120dacfe8f45752747fef128de7aa2b4f77ad1a776774ff06ef6385c0"
dw_sh_h29: .ascii "87246cd69914c628f19f49915ad26f660e790a86cbd5b476d2b159cf196de988"
dw_sh_h30: .ascii "4da541584977e00ffbe6fe62040bb4ac3d924120d0b527b991fff692cd3230df"
dw_sh_h31: .ascii "7e746a0a14fe627018f5d519d61179eb8d7c3f3289e85fdb3d678692deff56f2"
dw_sh_h32: .ascii "178a84e41fe09cf183f4168f33971e63383b03dab357c20c5b09807e0aadb7e3"
dw_sh_h33: .ascii "057240e64694e6a130f2d7080d64efa1844955d42bac43ce26bf1dd2546f07a8"
dw_sh_h34: .ascii "aaa58c3585bef96440b7260d377da7e751034393d24fbdf4c81bfbd614469dbf"
dw_sh_h35: .ascii "3d2d016b4947ba59c664a4160196ed7446c0a9cd9ff0e268ea2f64c994781d84"
dw_sh_h36: .ascii "4c0a34d08f8fd4e7d60e2b94079b3277ecd51cf276c5797bb9a84ac9519bd674"
dw_sh_h37: .ascii "eed343a52bbaa67495dfecf22646d7ca63d2535683b821cc3059899d41df82e5"
dw_sh_h38: .ascii "1db9ae4e4da8c4834933b63eaf631fb230fff208d6366505199f624666ac2f7c"
dw_sh_h39: .ascii "c9af6c6f37b77bea7f961fa1096655dc544a812877c61276891ef86ee8cb42bb"
dw_sh_h40: .ascii "3baba638bf90eac6bbae85ecbac543d940fff2d01f69a2018b4175c17e60c288"
dw_sh_h41: .ascii "7319db30e55b236a4bcb277ca9a5d44d37fa737abc09202375e8ecbebe0020d2"
dw_sh_h42: .ascii "f7faf4882eb3642e053b363c329c952381bfaea3e949f5a13174cd69aa6cd2eb"
dw_sh_h43: .ascii "db8ef2f91e3135810ee2b602eaeeba05a2c0880f82032905819293785d1b8131"
dw_sh_h44: .ascii "6abfac89f75c62d5834e6764c7e1b4f0b7153822f8b899cd4287811c23188368"
dw_sh_h45: .ascii "31f2f451c7b5c3427725b227e6fca2941e931abacab075862aaba20536925879"
dw_sh_h46: .ascii "29013c243c0953c3596afb83979c7096c8713e5afee88643f99b2e301ad02c11"
dw_sh_h47: .ascii "cda91c72e5c59e3713456e636bc13b6f4cb2782e09a034e4d974fec1df10030d"
dw_sh_h48: .ascii "20ed4bd4fed691e14f4c16302b16b982642627d3414496db1321e537f6c08ebb"
dw_sh_h49: .ascii "87bafbf2518093a89afddf558dc386d0d91a40d674b6aab01eb2b634c2b826d3"
dw_sh_h50: .ascii "abbf51eacd43d42c76a772c3a9da8d4832da00b8316e6742e529a421fb3fa9f3"
dw_sh_h51: .ascii "a8e45e338a2c51238c10b3cb2979388a907f4371cb52e408e0ca254aedb5d779"
dw_sh_h52: .ascii "1a0ccece12d6c06c82b2861cd678247f899aa2288c75afc6f573c4f609d6d7a9"
dw_sh_h53: .ascii "5bbb3d78da25319cf23755633b8e0a9da87424f8d4b265c3d3dc9e1ab409c3ed"
dw_sh_h54: .ascii "5b1d87b39b22cfe9bd98d773a052785ab7752bb80c1a616c28519ac5a6118c1b"
dw_sh_h55: .ascii "03996f53637f52a8c5e88df78ff4b3b812eb6756f4c361df2d99cc4298592270"
dw_sh_h56: .ascii "d5ac8d234ccb39ac1a91d892df013df84f45a5e7035bc04acdb0966e95795335"
dw_sh_h57: .ascii "e2cb0055e2b7d71147fe4d6ffd911d2feae369431433f0063a9efba06ec902fd"
dw_sh_h58: .ascii "de0577b4faa19712c30a605167f750fa815c73ea0864f6bcdf063f343111a3c4"
dw_sh_h59: .ascii "6912bdab5f0c26835b475b4aee0de39dbb9284dd8ecb3454fd38a2cc4cd214b4"
dw_sh_h60: .ascii "799ab81b4aa7e20641177352f9b475cf70f7b89fb5326a6731d95aa6b69ae377"
dw_sh_h61: .ascii "7d3b1a51ec861eb73b5f29cd54652eef195457e741df10374fbd80382eb2424d"
dw_sh_h62: .ascii "ce85cdceeca77dc8badd728a5d10d5af79d8751a7de099af99eb1ee8ea21d0dd"
dw_sh_dep19: .ascii "51ce27b4e9e4f7a72d703edb39a102131a7dd669bb6e81cd2896eca021cff730"
dw_mk_n8:
    .asciz "CREATE TABLE dependencies (\n            issue_id TEXT NOT NULL,\n            depends_on_id TEXT NOT NULL,\n            type TEXT NOT NULL DEFAULT 'blocks',\n            created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n            created_by TEXT NOT NULL DEFAULT '',\n            metadata TEXT DEFAULT '{}',\n            thread_id TEXT DEFAULT '',\n            PRIMARY KEY (issue_id, depends_on_id, type),\n            FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n        )"
dw_mk_n2:
    .asciz "CREATE TABLE capacity_exemptions (\n            issue_id TEXT NOT NULL,\n            capacity_kind TEXT NOT NULL,\n            capacity_name TEXT NOT NULL,\n            provider TEXT NOT NULL,\n            reason TEXT NOT NULL,\n            granted_by TEXT NOT NULL,\n            granted_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n            expires_at DATETIME,\n            ended_at DATETIME,\n            ended_action TEXT,\n            ended_by TEXT,\n            PRIMARY KEY (issue_id, capacity_kind, capacity_name),\n            FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n        )"
dw_mk_n1:
    .asciz "CREATE TABLE capacity_exemption_history (\n            id INTEGER PRIMARY KEY AUTOINCREMENT,\n            issue_id TEXT NOT NULL,\n            capacity_kind TEXT NOT NULL,\n            capacity_name TEXT NOT NULL,\n            action TEXT NOT NULL,\n            provider TEXT NOT NULL,\n            reason TEXT,\n            actor TEXT NOT NULL,\n            expires_at DATETIME,\n            recorded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n            FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n        )"
dw_mk_n3:
    .asciz "CREATE TABLE capacity_occupancy (\n            issue_id TEXT PRIMARY KEY,\n            actor TEXT,\n            agent_name TEXT,\n            harness TEXT,\n            session TEXT,\n            recorded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n            FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n        )"
dw_mig_turns:   .byte 110, 110, 107, 103, 99, 98    // from schema 13 .. 18: so often br changes the schema
dw_sh_ac:       .asciz "agent_context TEXT,"
dw_sh_prereq:   .asciz ", prerequisites TEXT NOT NULL DEFAULT ''"
dw_sh_create:   .asciz "create "
dw_sh_unique:   .asciz "unique "
dw_sh_table:    .asciz "table "
dw_sh_index:    .asciz "index "
dw_sh_ifnot:    .asciz "if not exists "
dw_sh_refs:     .asciz " references "
dw_sh_w1:       .asciz "Configuration error: reviewed schema migration refused: unsupported historical shape for core table "
dw_sh_w2:       .asciz "; its columns, constraints, or operator indexes require an explicit data/schema decision. Preserve the source database and resolve that table before planning again; no migration token was issued"
dw_env_runs_dir:            .asciz "BR_DOCTOR_RUNS_DIR="
dw_s_dot:                   .asciz "."
dw_s_nl_one:                .asciz "\n"
dw_s_colon_sp:              .asciz ": "
dw_s_rbrace_nl:             .asciz "}\n"
dw_s_empty_obj:             .asciz "{}"
dw_s_config_yaml:           .asciz "config.yaml"
dw_s_write_lock:            .asciz ".write.lock"
dw_s_dot_gitignore:         .asciz ".gitignore"
dw_s_dot_doctor:            .asciz ".doctor"
dw_s_dot_doctor_sl:         .asciz ".doctor/"
dw_s_sl_dot_doctor:         .ascii SEP_S ".doctor\0"
dw_s_sl_dot_doctor_sl:      .ascii SEP_S ".doctor" SEP_S "\0"
dw_s_dot_doctor_runs:       .asciz ".doctor/runs"
dw_s_runs:                  .asciz "runs"
dw_s_latest:                .asciz "latest"
dw_s_backups:               .asciz "backups"
dw_s_actions_jsonl:         .asciz "actions.jsonl"
dw_s_ver_fail_suf:          .asciz ".verification-failed.json"
dw_s_fp_suf:                .asciz ".fingerprint.json"
dw_s_pre_repidx:            .asciz ".db.pre-repair-indexes"
dw_s_absolute:              .asciz "absolute"
dw_s_path_trav:             .asciz "path_traversal"
dw_s_op_repair:             .asciz "--repair"
dw_s_op_repidx:             .asciz "--repair-indexes"
dw_s_op_undo:               .asciz "doctor undo"
dw_s_op_rename:             .asciz "rename"
dw_s_op_dbexec:             .asciz "db_exec"
dw_s_sha256_pfx:            .asciz "sha256:"

// YAML scan errors

// Bad config/metadata JSON report strings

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
TEXT_LIT dw_s_mp_no_meta,   "Database error: no such table: metadata"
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
dw_s_dbe:                   .asciz "Database error: "
dw_s_unable1:               .asciz "Database error: unable to open database file: '"
dw_s_nodb_shut:             .asciz "Refusing no-DB mutation because pending sync-merge state could not be inspected under database-family authority: "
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
dw_s_reb_failed:            .asciz ".rebuild-failed"
TEXT_LIT dw_s_err_pfx,      "Error: "
TEXT_LIT dw_s_nl,           "\n"
dw_s_rep_1:                 .ascii ",\"database_verified\":false,\"preservation_verified\":false,\"verified\":false,\"dirty_preservation_warnings\":[],"
                            .asciz "\"history_preservation_warnings\":[],\"recovery_audit\":"
dw_s_rep_2:                 .asciz ",\"recovery_failure_marker\":null,\"message\":"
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
dw_s_ri_live1a:             .asciz "\342\234\223 doctor --repair-indexes: REINDEX completed on "
dw_s_ri_live1b:             .asciz " user indexes (pre-snapshot retained at "
dw_s_ru_j1_bare:            .asciz "  \"run_id\": "
dw_s_k_run_id:              .asciz "run_id"
dw_s_k_undone_at:           .asciz "undone_at"
dw_s_ri_snap_lnk:           .asciz "doctor --repair-indexes: refusing to write pre-snapshot backup through symlink "
dw_s_ri_snap_nonf:          .asciz "doctor --repair-indexes: refusing to overwrite non-file pre-snapshot target "
dw_s_ri_snap_fail1:         .asciz "doctor --repair-indexes: pre-snapshot backup failed ("
dw_s_ri_snap_fail2:         .asciz "): "
dw_s_ri_stale_fail1:        .asciz "doctor --repair-indexes: failed to remove stale sidecar snapshot "
dw_s_ri_stale_fail2:        .asciz "; refusing to continue because restore could incorrectly use it as pre-state: "
TEXT_LIT dw_s_ri_commit_err, "doctor --repair-indexes: commit failed"
TEXT_LIT dw_s_ri_nodbinode,  "Database appeared before its inode authority was bound"
dw_empty_sqlite_hdr:
    .ascii "SQLite format 3\0"
    .byte 0x10, 0x00, 0x01, 0x01, 0x00, 0x40, 0x20, 0x20
    .byte 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01
    .byte 0x00, 0x2e, 0x09, 0x30
    .byte 0x0d, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00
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
dw_s_k_atbl:                .asciz "affected_tables"
dw_s_k_apred:               .asciz "affected_predicate"
dw_s_k_dbsnaps:             .asciz "db_snapshots"
dw_s_k_dbshas:              .asciz "db_snapshot_sha256"
dw_s_k_blob_hex:            .asciz "$blob_hex"
dw_s_k_pred:                .asciz "predicate"
dw_s_k_columns:             .asciz "columns"
dw_s_k_rows:                .asciz "rows"
dw_s_dbsnap_v1:             .asciz "br.doctor.db_snapshot.v1"
dw_s_fld_run_id:            .asciz "run_id"
dw_s_fx_undo1:              .asciz "doctor_undo["
dw_s_act_line_pfx:          .asciz "actions.jsonl:"
TEXT_LIT dw_s_op_parse_act, "parse_action"
TEXT_LIT dw_s_us_parse_err, "failed_parse_action:invalid json"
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
dw_s_us_dbmiss:             .asciz "failed_db_missing"
dw_s_us_noatbl:             .asciz "failed_missing_affected_tables"
dw_s_us_shacnt:             .asciz "failed_snapshot_sha_count_mismatch"
dw_s_us_inv_snap:           .asciz "failed_invalid_snapshot_path:"
dw_s_us_nosnap:             .asciz "failed_no_snapshot"
dw_s_us_rdsnap:             .asciz "failed_read_snapshot:"
dw_s_us_psnap:              .asciz "failed_parse_snapshot:"
dw_s_us_shamis:             .asciz "failed_snapshot_sha_mismatch:"
dw_s_us_snap_bad:           .asciz "failed_snapshot_contract_mismatch"
dw_s_us_opendb_err:         .asciz "failed_open_db"
dw_s_us_replay_err:         .asciz "failed_replay"
dw_s_us_fmut:               .asciz "failed_mutate:"
dw_s_uj_1:                  .asciz "{\n  \"schema_version\": \"br.doctor.undo.v1\",\n  \"run_id\": "
dw_s_uj_2:                  .asciz ",\n  \"run_dir\": "
dw_s_uj_3a:                 .asciz ",\n  \"undo_run_id\": "
dw_s_uj_3b_t:               .asciz ",\n  \"dry_run\": true,\n  \"steps\": "
dw_s_uj_3b_f:               .asciz ",\n  \"dry_run\": false,\n  \"steps\": "
dw_s_ru_j2:                 .asciz ",\n  \"undone_at\": "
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

// Section 11: Run-dir & mutate chokepoint strings
dw_s_op_doctor:             .asciz "doctor"
dw_s_op_write:              .asciz "write_file"
dw_s_op_append:             .asciz "append_file"
dw_s_op_chmod:              .asciz "chmod"
dw_s_op_legacy:             .asciz "legacy_op"
dw_s_report_json:           .asciz "report.json"
dw_s_runs_sl:               .asciz "runs/"
dw_s_latest_tmp:            .ascii SEP_S ".latest.doctor-tmp.\0"
dw_s_dunder:                .asciz "__"
dw_s_dot_versions_sl:       .asciz ".versions/"
dw_s_db_leaf:               .asciz "db"
dw_s_dot_json:              .asciz ".json"
TEXT_LIT dw_s_sha256_empty, "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
TEXT_LIT dw_s_dry_mut1,     "[dry-run] would mutate "
dw_s_ar_1:                  .asciz "{\"path\":"
dw_s_ar_2:                  .asciz ",\"op\":"
dw_s_ar_3:                  .asciz ",\"before_hash\":"
dw_s_ar_4:                  .asciz ",\"after_hash\":"
dw_s_ar_5:                  .asciz ",\"started_at_ns\":"
dw_s_ar_6:                  .asciz ",\"finished_at_ns\":"
dw_s_ar_7:                  .asciz ",\"run_id\":"
dw_s_ar_8:                  .asciz ",\"fixer_id\":"
dw_s_ar_bpath:              .asciz ",\"backup_path\":"
dw_s_ar_ok_true:            .asciz ",\"ok\":true"
dw_s_ar_ok_false:           .asciz ",\"ok\":false,\"error\":"
dw_s_ar_rto:                .asciz ",\"rename_to\":"
dw_s_ar_existed_f:          .asciz ",\"existed_before\":false"
dw_s_dar_op:                .asciz ",\"op\":\"db_exec\",\"before_hash\":"
dw_s_dar_atbl:              .asciz ",\"ok\":true,\"affected_tables\":"
dw_s_dar_apred:             .asciz ",\"affected_predicate\":"
dw_s_dar_snaps:             .asciz ",\"db_snapshots\":["
dw_s_dar_shas:              .asciz "],\"db_snapshot_sha256\":["
dw_s_dar_end:               .asciz "]}\n"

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

RODATA
// Section 12 RODATA strings
TEXT_LIT dw_s_warn_pfx,     "Warning: "
dw_hex_digits:              .ascii "0123456789abcdef"
dw_s_sp_one:                .asciz " "
dw_s_arrow:                 .ascii "\342\206\222\0"
dw_s_nl_rbrace:             .asciz "\n}"
dw_s_dot_tmp:               .asciz ".tmp"
dw_s_beads_base_jl:         .asciz "beads.base.jsonl"
dw_s_dot_base_jl:           .asciz ".base.jsonl"
dw_s_dot_left_jl:           .asciz ".left.jsonl"
dw_s_dot_right_jl:          .asciz ".right.jsonl"
dw_s_q_beads:               .asciz "quarantine/.beads"
dw_s_q_base_jl:             .asciz "quarantine/.beads/beads.base.jsonl"
dw_s_k_jl_chash:            .asciz "jsonl_content_hash"
dw_s_k_blk_st:              .asciz "blocked_cache_state"
dw_s_k_id:                  .asciz "id"
dw_s_stale:                 .asciz "stale"
dw_s_kind_sym:              .asciz "\"kind\":\"symlink\""
dw_s_kind_stale:            .asciz "\"kind\":\"stale\""
dw_s_pexp_true:             .asciz "\"pending_export\":true"
dw_s_pimp_false:            .asciz "\"pending_import\":false"

// Sidecar suffixes (exact existing_sqlite_family_paths_for_legacy_op order)
dw_suf_mig_st:              .asciz ".fsqlite-migration-state"
dw_suf_ns_gate:             .asciz "-fsqlite-ns-gate"
dw_suf_ns_use:              .asciz "-fsqlite-ns-use"
dw_suf_wcert:               .asciz "-wal-cert"
dw_suf_wcert_h:             .asciz "-wal-cert-head"

// Check names
dw_chk_gi_inner:            .asciz "gitignore.beads_inner"
dw_chk_gi_pres:             .asciz "gitignore.beads_inner_present"
dw_chk_perm_rgi:            .asciz "permissions.root_gitignore"
dw_chk_merge_art:           .asciz "jsonl.merge_artifacts"
dw_chk_ehc:                 .asciz "db.export_hash_cache"
dw_chk_base_jl:             .asciz "base_jsonl"
dw_chk_tmp_orp:             .asciz "tmp_files_orphan"
dw_chk_jl_eof:              .asciz "jsonl_eof_newline"
dw_chk_jl_bom:              .asciz "jsonl_bom"
dw_chk_jl_crlf:             .asciz "jsonl_crlf"
dw_chk_perm_jl:             .asciz "permissions.jsonl_world_writable"
dw_chk_perm_cfg:            .asciz "permissions.config_yaml_secrets"
dw_chk_perm_sc:             .asciz "permissions.db_sidecars"
dw_chk_dirty_bm:            .asciz "dirty_bitmap"
dw_chk_cmt_orp:             .asciz "comments.orphans"
dw_chk_lbl_orp:             .asciz "labels.orphans"
dw_chk_dep_orp:             .asciz "dependencies.orphans"
dw_chk_rec_anom:            .asciz "db.recoverable_anomalies"
dw_chk_sq_int:              .asciz "sqlite.integrity_check"
dw_chk_sq3_int:             .asciz "sqlite3.integrity_check"
dw_chk_rec_aged:            .asciz "db.recovery_artifacts.aged"
dw_chk_rec_art:             .asciz "db.recovery_artifacts"
dw_chk_wal_size:            .asciz "wal_size"
dw_chk_null_def:            .asciz "db.null_defaults"
dw_chk_db_bloat:            .asciz "db_bloat"
dw_chk_sidecars:            .asciz "db.sidecars"
dw_chk_nodb:                .asciz "db.no_db_mode"
dw_chk_rust_log:            .asciz "rust_log"
dw_chk_path_dup:            .asciz "br_path_dupes"
dw_chk_sync_meta:           .asciz "sync.metadata"

// Finding messages & lowercase match needles
dw_s_blk_f1:                .asciz "blocked_issues_cache is marked stale and needs rebuild"
dw_s_blk_f2:                .asciz "blocked_issues_cache content differs from direct dependency graph and needs rebuild"
dw_s_blk_f3:                .asciz "ready projection content differs from direct dependency graph and needs rebuild"
dw_s_miss_idx_lc:           .asciz "missing from index"
dw_s_auto_iss_lc:           .asciz "sqlite_autoindex_issues_"
dw_s_never_used_lc:         .asciz "never used"
dw_s_free_space_lc:         .asciz "free space corruption"
dw_s_malformed_lc:          .asciz "malformed"
dw_s_disk_img_lc:           .asciz "disk image"

// FM identifiers
dw_fm_gi_leak:              .asciz "fm-configs-gitignore-leaking-beads"
dw_fm_merge_art:            .asciz "fm-state_files-merge-artifact-stuck"
dw_fm_rec_aged:             .asciz "fm-state_files-recovery-artifacts-orphaned"
dw_fm_ehc:                  .asciz "fm-caches_indexes-export-hash-cache-divergence"
dw_fm_base_jl:              .asciz "fm-state_files-base-jsonl-missing-or-stale"
dw_fm_orp_tmp:              .asciz "fm-state_files-orphan-tmp-files"
dw_fm_jl_eof:               .asciz "fm-state_files-jsonl-missing-trailing-newline"
dw_fm_jl_bom:               .asciz "fm-state_files-jsonl-utf8-bom-prefix"
dw_fm_jl_crlf:              .asciz "fm-state_files-jsonl-crlf-line-endings"
dw_fm_jl_ww:                .asciz "fm-permissions-jsonl-world-writable"
dw_fm_cfg_sec:              .asciz "fm-permissions-config-yaml-mode-leaks-secrets"
dw_fm_db_sc:                .asciz "fm-permissions-db-sidecar-mode-too-open"
dw_fm_dirty_bm:             .asciz "fm-caches_indexes-dirty-bitmap-divergence"
dw_fm_cmt_orp:              .asciz "fm-caches_indexes-comments-orphans"
dw_fm_lbl_orp:              .asciz "fm-caches_indexes-labels-orphans"
dw_fm_dep_orp:              .asciz "fm-caches_indexes-dependencies-orphans"
dw_fm_wal_over:             .asciz "fm-state_files-wal-oversized"
dw_fm_db_bloat:             .asciz "fm-caches_indexes-db-bloat-vs-jsonl"
dw_fm_blk_st:               .asciz "fm-caches_indexes-blocked-cache-stale"
dw_fm_pidx_st:              .asciz "fm-caches_indexes-partial-index-stale"
dw_fm_row_cnt:              .asciz "fm-state_files-jsonl-row-count-mismatch"
dw_fm_empty_db:             .asciz "fm-state_files-empty-or-truncated-database"
dw_fm_page_mal:             .asciz "fm-state_files-sqlite-page-malformed"
dw_fm_sidecar:              .asciz "fm-state_files-wal-shm-sidecar-orphan"
dw_fm_miss_tbl:             .asciz "fm-schemas-missing-required-table"
dw_fm_miss_col:             .asciz "fm-schemas-missing-required-column"

// Fixer IDs
dw_fx_gitignore:            .asciz "doctor.gitignore_repair"
dw_fx_merge_art:            .asciz "doctor.merge_artifact_quarantine"
dw_fx_ehc:                  .asciz "doctor.export_hash_cache_repair"
dw_fx_base_sym:             .asciz "doctor.base_jsonl_symlink_quarantine"
dw_fx_base_reg:             .asciz "doctor.base_jsonl_regen"
dw_fx_orp_tmp:              .asciz "doctor.orphan_tmp_quarantine"
dw_fx_jl_eof:               .asciz "doctor.jsonl_trailing_newline_append"
dw_fx_jl_bom:               .asciz "doctor.jsonl_bom_strip"
dw_fx_jl_crlf:              .asciz "doctor.jsonl_crlf_to_lf"
dw_fx_jl_ww:                .asciz "doctor.jsonl_world_writable_chmod"
dw_fx_cfg_sec:              .asciz "doctor.config_yaml_secret_chmod"
dw_fx_db_sc_mode:           .asciz "doctor.db_sidecar_mode_chmod"
dw_fx_igi_cre:              .asciz "doctor.inner_gitignore_create"
dw_fx_igi_app:              .asciz "doctor.inner_gitignore_append"
dw_fx_dirty_orp:            .asciz "doctor.dirty_bitmap_orphan_prune"
dw_fx_cmt_orp:              .asciz "doctor.comments_orphan_prune"
dw_fx_lbl_orp:              .asciz "doctor.labels_orphan_prune"
dw_fx_dep_orp:              .asciz "doctor.dependencies_orphan_prune"
dw_fx_rec_db:               .asciz "repair_recoverable_db_state"
dw_fx_reidx:                .asciz "repair_partial_indexes"
dw_fx_jl_reb:               .asciz "doctor.jsonl_rebuild"
dw_fx_vacuum:               .asciz "repair_via_vacuum"
dw_pk_metadata:             .asciz "metadata"
dw_pk_witness:              .asciz "runtime_schema_witness_v1"
dw_hr_meta_key:             .asciz "idx_metadata_key"
dw_hr_cache:                .asciz "blocked_issues_cache"
dw_hr_counters:             .asciz "child_counters"
dw_hr_config:               .asciz "config"
dw_hr_hashes:               .asciz "export_hashes"

// DB Snapshot & predicates
dw_s_snap_j1:               .asciz "{\n  \"schema_version\": \"br.doctor.db_snapshot.v1\",\n  \"table\": "
dw_s_snap_j2:               .asciz ",\n  \"predicate\": "
dw_s_snap_j3:               .asciz ",\n  \"columns\": [\n"
dw_s_snap_j4:               .asciz "\n  ],\n  \"rows\": "
dw_s_snap_row_o:            .asciz "    {\n"
dw_s_snap_row_c:            .asciz "\n    }"
dw_s_blob_j1:               .asciz "{\n        \"$blob_hex\": \""
dw_s_blob_j2:               .asciz "\"\n      }"
TEXT_LIT dw_pred_ehc,       "key = 'jsonl_content_hash'"
    .byte 0                                 // dw_db_snapshot_write reads up to it
dw_pred_dirty:              .asciz "NOT EXISTS (SELECT 1 FROM issues WHERE issues.id = dirty_issues.issue_id)"
dw_pred_cmt:                .asciz "NOT EXISTS (SELECT 1 FROM issues WHERE issues.id = comments.issue_id)"
dw_pred_lbl:                .asciz "NOT EXISTS (SELECT 1 FROM issues WHERE issues.id = labels.issue_id)"
dw_pred_dep:                .asciz "issue_id NOT IN (SELECT id FROM issues) OR (depends_on_id NOT LIKE 'external:%' AND depends_on_id NOT IN (SELECT id FROM issues))"

// Table column names
dw_c_key:                   .asciz "key"
dw_c_value:                 .asciz "value"
dw_c_issue_id:              .asciz "issue_id"
dw_c_marked_at:             .asciz "marked_at"
dw_c_id:                    .asciz "id"
dw_c_author:                .asciz "author"
dw_c_text:                  .asciz "text"
dw_c_created_at:            .asciz "created_at"
dw_c_label:                 .asciz "label"
dw_c_depends_on_id:         .asciz "depends_on_id"
dw_c_type:                  .asciz "type"
dw_c_created_by:            .asciz "created_by"
dw_c_metadata:              .asciz "metadata"
dw_c_thread_id:             .asciz "thread_id"

// Root .gitignore offending patterns
dw_rgi_0: .asciz ".beads"
dw_rgi_1: .asciz ".beads/"
dw_rgi_2: .asciz ".beads/*"
dw_rgi_3: .asciz ".beads/**"
dw_rgi_4: .asciz ".beads/.gitignore"
dw_rgi_5: .asciz "/.beads"
dw_rgi_6: .asciz "/.beads/"
dw_rgi_7: .asciz "/.beads/*"
dw_rgi_8: .asciz "/.beads/**"
dw_rgi_9: .asciz "/.beads/.gitignore"

// Canonical 1346-byte .beads/.gitignore template (verbatim from br init)
dw_tpl_gitignore:
    .ascii "# Database\n*.db\n*.db-journal\n*.db-shm\n# -wal plus fsqlite 0.2+'s -wal-cert / -wal-cert-head durability sidecars\n*.db-wal*\n# fsqlite multi-process namespace sidecars (-fsqlite-ns-gate / -fsqlite-ns-use),\n# including the `.<db>.schema-migration-<run>.vacuum-*` copies left by\n# `br doctor migrate-schema` (#427)\n*-fsqlite-ns-gate\n*-fsqlite-ns-use\n*.vacuum-wal-cert*\n# fsqlite 0.3.6+ engine-upgrade bookkeeping written beside the database\n*.fsqlite-migration-state\n\n# Lock files\n.write.lock\n.write-waiters.lock/\n*.lock\n\n# Temporary\nlast-touched\n*.tmp\n\n# Local history backups\n.br_history/\n\n# DB-family recovery artifacts (truncated WAL/SHM, quarantined sidecars)\n# "
    .byte 226, 128, 148
    .ascii " same lifecycle as .br_history/, written by recovery paths and\n# `br doctor --repair`. Recovery artifacts live under their own directory\n# rather than relying on the database globs above (#271).\n.br_recovery/\n# WAL-index quarantine evidence retained beside the database\n.br-wal-index-*/\n\n# Sync state (local-only, per-machine)\n.sync.lock\nsync_base.jsonl\n\n# Merge artifacts (temporary files from 3-way merge)\nbeads.base.jsonl\nbeads.base.meta.json\nbeads.left.jsonl\nbeads.left.meta.json\nbeads.right.jsonl\nbeads.right.meta.json\n\n# Daemon runtime files\ndaemon.lock\ndaemon.log\ndaemon.pid\nbd.sock\nsync-state.json\n\n# Worktree redirect file\nredirect\n\n# bv (beads viewer) lock file\n.bv.lock\n"
    .set dw_tpl_gitignore_len, . - dw_tpl_gitignore

// Fixer info / warn messages
dw_m_root_gi:               .asciz "Removed offending .beads ignore pattern(s) from root .gitignore"
dw_s_info_q1:               .asciz "Quarantined "
dw_s_info_q_merge:          .asciz " stuck merge artifact(s) under "
dw_s_info_q_tmp:            .asciz " orphan tmp file(s) under "
dw_s_info_ehc:              .asciz "Recomputed metadata.jsonl_content_hash = "
dw_s_info_bsym:             .asciz "Quarantined symlinked merge anchor to "
dw_s_info_eof:              .asciz "Appended trailing newline to "
dw_s_info_bom:              .asciz "Stripped UTF-8 BOM from "
dw_s_info_crlf:             .ascii "Converted CRLF\342\206\222LF in \0"
dw_s_info_bst1:             .asciz "Regenerated merge anchor "
dw_s_info_bst2:             .asciz " from current JSONL"
dw_s_info_jlww:             .asciz "Stripped world-write bit from "
dw_s_info_cfgsec:           .asciz "Stripped world-read/write bits from "
dw_s_info_mode1:            .asciz " (mode "
dw_s_info_dbsc:             .asciz "Restored owner-only mode on "
dw_s_info_igi_c1:           .asciz "Created "
dw_s_info_igi_c2:           .asciz " from the canonical template"
dw_s_info_igi_a1:           .asciz "Appended missing pattern(s) to "
dw_s_info_pruned:           .asciz "Pruned orphan rows from "
dw_s_skip_orp1:             .asciz "Skipping "
dw_s_skip_orp2:             .asciz " orphan prune: the integrity check found damage that can make a live issue look missing; the JSONL rebuild repairs this damage instead"

// Preflight & rebuild strings
dw_s_cm_start:              .asciz "<<<<<<<"
dw_s_cm_sep:                .asciz "======="
dw_s_cm_end:                .asciz ">>>>>>>"
dw_s_cm_t_start:            .asciz "Start"
dw_s_cm_t_sep:              .asciz "Separator"
dw_s_cm_t_end:              .asciz "End"
dw_s_line_sp:               .asciz "line "
dw_s_sp_dots:               .asciz " ..."
dw_s_auth_cm1:              .asciz "Cannot repair: JSONL authority is unsafe: found "
dw_s_auth_cm2:              .asciz " merge conflict marker(s): "
dw_s_auth_cm3:              .asciz ". Resolve JSONL conflicts before rebuilding SQLite from it."
dw_s_auth_inv1:             .asciz "Cannot repair: JSONL authority is unsafe: found "
dw_s_auth_inv2:             .asciz " invalid issue record(s): "
dw_s_auth_inv3:             .asciz ". Fix JSONL before rebuilding SQLite from it."
TEXT_LIT dw_s_reb_dry_skip, "doctor --repair --dry-run skipped JSONL rebuild; no database writes were applied"
dw_s_imp_failed:            .asciz "Repair import failed: "
dw_s_lock_tail:             .asciz ". Inspect the operation state before retrying: this authority may be acquired after writes. Do not delete the lock file or blindly repeat the primary mutation."
dw_s_src_open:              .asciz "Repair import failed: Configuration error: Could not open pinned JSONL leaf "
dw_s_src_gone1:             .asciz "Repair import failed: Configuration error: JSONL source "
dw_s_src_gone2:             .asciz " does not exist"
dw_s_outside:               .asciz " for external JSONL outside workspace: "
dw_s_out_eof:               .asciz "Skipping jsonl-trailing-newline fix"
dw_s_out_bom:               .asciz "Skipping BOM strip"
dw_s_out_crlf:              .asciz "Skipping CRLF→LF conversion"
dw_s_out_ww:                .asciz "Skipping world-writable chmod"
dw_s_no_ehc:                .asciz "Failed to repair export-hash cache: "
dw_s_no_orp1:               .asciz "Failed to prune orphan "
dw_s_no_orp2:               .asciz " rows: "
dw_s_no_chmod:              .asciz "Failed to chmod database sidecar "
dw_s_io_err:                .asciz "I/O error: "
dw_s_still1:                .asciz "chmod on database sidecar "
dw_s_still2:                .asciz " returned success but the mode is still "
dw_s_still3:                .asciz ": this filesystem does not persist POSIX permission bits (a Windows drive under WSL mounted without `metadata`, FAT/exFAT). Mount it with `metadata` or keep the .beads database on the Linux filesystem"
dw_s_no_empty:              .asciz ""
dw_s_src_tail:              .asciz ". Preserve the recovery files and re-run `br doctor --json` to inspect the current state before retrying."
TEXT_LIT dw_s_reb_unread, "Repair import failed: the JSONL file changed while it was looked at"
TEXT_LIT dw_s_reb_lock_err, "Repair import failed: could not acquire JSONL write lock"
dw_s_leaf_failed: .asciz "Repair import failed: "
dw_s_leaf_keep: .asciz ". Preserve the recovery files and re-run `br doctor --json` to inspect the current state before retrying."
TEXT_LIT dw_s_no_jsonl_err, "Cannot repair: no JSONL file found to rebuild from"

// Early repair action labels & outcome messages
dw_ea_00: .asciz "gitignore_repaired"
dw_ea_01: .asciz "merge_artifacts_quarantined"
dw_ea_02: .asciz "export_hash_cache_recomputed"
dw_ea_03: .asciz "base_jsonl_symlink_quarantined"
dw_ea_04: .asciz "base_jsonl_anchor_regenerated"
dw_ea_05: .asciz "orphan_tmp_quarantined"
dw_ea_06: .asciz "jsonl_trailing_newline_appended"
dw_ea_07: .asciz "jsonl_bom_stripped"
dw_ea_08: .asciz "jsonl_crlf_converted"
dw_ea_09: .asciz "jsonl_world_write_stripped"
dw_ea_10: .asciz "config_yaml_secret_mode_chmod"
dw_ea_11: .asciz "inner_gitignore_created"
dw_ea_12: .asciz "inner_gitignore_appended"
dw_ea_13: .asciz "dirty_bitmap_orphans_pruned"
dw_ea_14: .asciz "comments_orphans_pruned"
dw_ea_15: .asciz "labels_orphans_pruned"
dw_ea_16: .asciz "dependencies_orphans_pruned"

dw_em_00: .asciz "Removed offending .beads ignore pattern(s) from root .gitignore"
dw_em_01: .asciz "Quarantined stuck merge artifacts."
dw_em_02: .asciz "Recomputed metadata.jsonl_content_hash."
dw_em_03: .asciz "Quarantined symlinked merge anchor."
dw_em_04: .asciz "Regenerated stale merge anchor from current JSONL."
dw_em_05: .asciz "Quarantined orphan tmp files."
dw_em_06: .asciz "Appended missing trailing newline to the selected JSONL export."
dw_em_07: .asciz "Stripped UTF-8 BOM from the selected JSONL export."
dw_em_08: .asciz "Converted CRLF line endings to LF in the selected JSONL export."
dw_em_09: .asciz "Stripped world-write bit from the selected JSONL export."
dw_em_10: .asciz "Stripped world-read/write bits from `.beads/config.yaml` (contains secrets)."
dw_em_11: .asciz "Created `.beads/.gitignore` from the canonical template."
dw_em_12: .asciz "Appended canonical patterns to `.beads/.gitignore`."
dw_em_13: .asciz "Pruned orphan rows from dirty_issues table."
dw_em_14: .asciz "Pruned orphan rows from comments table."
dw_em_15: .asciz "Pruned orphan rows from labels table."
dw_em_16: .asciz "Pruned orphan rows from dependencies table."

TEXT_LIT dw_s_noop_msg,     "No errors detected; nothing to repair."
dw_s_reidx_inc:             .asciz "REINDEX was attempted but did not complete."
TEXT_LIT dw_s_lrm_blk,      "rebuilt the blocked cache"
TEXT_LIT dw_s_lrm_reidx,    "rebuilt all indexes via REINDEX"
dw_s_lrm_pfx:               .asciz "Repair complete: "
TEXT_LIT dw_s_la_blk,       "blocked_cache_rebuilt"
TEXT_LIT dw_s_la_reidx,     "indexes_reindexed"

// Repair JSON envelope fragments
dw_s_lrj_1:                 .asciz "{\"blocked_cache_rebuilt\":"
dw_s_lrj_2:                 .asciz ",\"indexes_reindexed\":"
dw_s_lrj_3:                 .asciz ",\"vacuumed\":"
dw_s_raj_1:                 .asciz "{\"phase\":"
dw_s_raj_2:                 .asciz ",\"action\":"
dw_s_raj_3:                 .asciz ",\"outcome\":"
dw_s_raj_rsn:               .asciz ",\"reason\":"
dw_s_raj_acts:              .asciz ",\"applied_actions\":"
dw_s_raj_vbak:              .asciz ",\"verified_backups\":"
dw_s_raj_imp:               .asciz ",\"imported\":"
dw_s_raj_skp:               .asciz ",\"skipped\":"
dw_s_raj_fk:                .asciz ",\"fk_violations_cleaned\":"

dw_s_ph_noop:               .asciz "doctor.noop"
dw_s_ph_early:              .asciz "doctor.early_repair"
dw_s_ph_warn:               .asciz "doctor.warn_repair"
dw_s_ph_local:              .asciz "doctor.local_repair"
dw_s_ph_reb:                .asciz "doctor.jsonl_rebuild"
dw_s_act_repair:            .asciz "repair"
dw_s_act_local:             .asciz "local_repair"
dw_s_act_reb:               .asciz "jsonl_rebuild"
dw_s_oc_nothing:            .asciz "nothing_to_repair"
dw_s_oc_applied:            .asciz "repairs_applied"
dw_s_oc_verified:           .asciz "verified"
dw_s_oc_refused:            .asciz "refused"
dw_s_oc_verfail:            .asciz "verification_failed"
dw_s_healthy:               .asciz "healthy"
dw_s_fix_partial:           .asciz "fix_partial"

// Repair output JSON keys & text lines
dw_s_rj_open:               .asciz "{\"report\":"
dw_s_rj_rep:                .asciz ",\"repaired\":"
dw_s_rj_loc:                .asciz ",\"local_repair\":"
dw_s_rj_aud:                .asciz ",\"recovery_audit\":"
dw_s_rj_msg:                .asciz ",\"message\":"
dw_s_rj_post:               .asciz ",\"post_repair\":"
dw_s_rj_ver:                .asciz ",\"verified\":"

dw_s_rf_j1:                 .asciz "{\"ok\":false,\"exit_code\":4,\"code\":\"refused_unsafe\",\"report\":"
dw_s_rf_j2:                 .asciz ",\"message\":\"JSONL rebuild refused: filtered out by --only/--skip\"}\n"
dw_s_rf_rsn:                .asciz "JSONL rebuild filtered out by --only/--skip (no rebuild-addressed FM allowed)"
TEXT_LIT dw_s_rf_txt,       "Error: Refusing JSONL rebuild: filtered out by --only/--skip\n"

dw_s_rbj_1:                 .asciz "{\"ok\":"
dw_s_rbj_2:                 .asciz ",\"exit_code\":"
dw_s_rbj_3:                 .asciz ",\"code\":"
dw_s_rbj_4:                 .asciz ",\"report\":"
dw_s_rbj_5:                 .asciz ",\"repaired\":true,\"local_repair\":"
dw_s_rbj_6:                 .asciz ",\"recovery_audit\":"
dw_s_rbj_7:                 .asciz ",\"imported\":"
dw_s_rbj_8:                 .asciz ",\"skipped\":"
dw_s_rbj_9:                 .asciz ",\"fk_violations_cleaned\":"
dw_s_rbj_10:                .asciz ",\"post_repair\":"
dw_s_kj_1:                  .asciz ",\"preserved_tombstones\":"
dw_s_kj_2:                  .asciz ",\"preserved_dirty_issues\":"
dw_s_kj_3:                  .asciz ",\"preserved_dirty_issue_ids\":"
dw_s_kj_4:                  .asciz ",\"preserved_history\":["
dw_s_kj_t1:                 .asciz "{\"table\":"
dw_s_kj_t2:                 .asciz ",\"restored\":"
dw_s_kj_t3:                 .asciz ",\"skipped\":"
dw_s_kj_5:                  .asciz "],\"history_preservation_warnings\":"
dw_s_kj_6:                  .asciz ",\"dirty_preservation_warnings\":"
dw_s_bak_1:                 .asciz "{\"original\":"
dw_s_bak_2:                 .asciz ",\"backup\":"
dw_s_bak_3:                 .asciz ",\"kind\":\"file\",\"size_bytes\":"
dw_s_bak_4:                 .asciz ",\"sha256\":\""
dw_s_bak_5:                 .asciz "\"}"
dw_s_kt_1:                  .asciz "Preserved "
dw_s_kt_2:                  .asciz " unflushed local issue(s) across the rebuild; run `br sync --flush-only` to export them"
dw_s_kt_3:                  .asciz "Preserved DB-only history across the rebuild: "
dw_s_kt_4:                  .asciz " (+"
dw_s_kt_5:                  .asciz " orphaned skipped)"
dw_s_kt_6:                  .asciz ", "
dw_s_kd_1:                  .asciz "\"only_jsonl_count\":0,"
dw_s_kd_2:                  .asciz "\"only_db_count\":"
dw_s_kd_3:                  .asciz "\"only_db\":["
dw_s_kd_name:               .asciz "counts.db_vs_jsonl"
dw_s_kj_5m:                 .asciz "],\"dirty_preservation_warnings\":"
dw_s_kj_6m:                 .asciz ",\"history_preservation_warnings\":"
dw_s_mk_1t:                 .ascii "{\"phase\":\"doctor.jsonl_rebuild\",\"action\":\"jsonl_rebuild\",\"outcome\":\"verification_failed\",\"repaired\":true,"
                            .asciz "\"database_verified\":true,\"preservation_verified\":false,\"verified\":false,\"created_at\":"
dw_s_mk_1f:                 .ascii "{\"phase\":\"doctor.jsonl_rebuild\",\"action\":\"jsonl_rebuild\",\"outcome\":\"verification_failed\",\"repaired\":true,"
                            .asciz "\"database_verified\":false,\"preservation_verified\":false,\"verified\":false,\"created_at\":"
dw_s_mk_1:                  .ascii "{\"phase\":\"doctor.jsonl_rebuild\",\"action\":\"jsonl_rebuild\",\"outcome\":\"verification_failed\",\"repaired\":true,"
                            .asciz "\"database_verified\":false,\"preservation_verified\":true,\"verified\":false,\"created_at\":"
dw_s_mk_2:                  .asciz ",\"db_path\":"
dw_s_mk_3:                  .asciz ",\"workspace_health\":"
dw_s_mk_4:                  .asciz ",\"failed_checks\":["
dw_s_mk_5:                  .asciz "]}"
dw_s_mk_wh:                 .asciz "\"workspace_health\":\""
dw_s_mk_bad1:               .asciz "Verification marker persistence could not be confirmed: I/O error: "
dw_s_mk_bad2:               .asciz ". Preserve this repair result and the recovery files; automatic retry protection cannot be guaranteed until the evidence is retained."
dw_fx_reb_mark:             .asciz "doctor.jsonl_rebuild_verification_marker"
dw_s_txt_mark1:             .asciz "evidence marker written to '"
dw_s_rbj_13a:               .asciz ",\"recovery_failure_marker\":"
dw_s_rbj_13b:               .asciz ",\"recovery_failure_marker\":null,\"recovery_failure_marker_error\":"
dw_s_rbj_13c:               .asciz ",\"recovery_failure_marker_error\":null}\n"
dw_s_rbj_13d:               .asciz "}\n"
dw_s_rbj_11:                .asciz ",\"database_verified\":"
dw_s_rbj_12:                .asciz ",\"preservation_verified\":true,\"verified\":"
dw_s_rbj_12f:               .asciz ",\"preservation_verified\":false,\"verified\":"
dw_s_rbj_13:                .asciz ",\"recovery_failure_marker\":null,\"recovery_failure_marker_error\":null}\n"

dw_s_txt_post_ver:          .asciz "Post-repair verification:"
dw_s_txt_warn_fb:           .asciz "Local warning repair did not clear all integrity warnings; rebuilding DB from JSONL..."
dw_s_txt_rebuilding:        .asciz "Repairing: rebuilding DB from JSONL..."
dw_s_txt_rec1:              .asciz "Database reconstruction complete: imported "
dw_s_txt_rec2:              .asciz ", skipped "
dw_s_txt_rec_chk:           .asciz "Reconstructed database checks:"
dw_s_txt_rec_ok:            .asciz "Repair verified: database checks and local-state preservation passed."
dw_s_txt_rec_fail:          .asciz "Repair verification failed (database_verified=false, preservation_verified=true): post-repair database checks did not pass; "
dw_s_txt_rec_lost:          .ascii "Repair verification failed (database_verified=true, preservation_verified=false): local-state preservation could not be verified; "
                            .asciz "inspect retained recovery files before accepting the rebuilt database; "
dw_s_txt_rec_both:          .ascii "Repair verification failed (database_verified=false, preservation_verified=false): local-state preservation could not be verified; "
                            .asciz "inspect retained recovery files before accepting the rebuilt database; "
dw_mm_1:                    .asciz "blocked_cache_state"
dw_mm_2:                    .asciz "needs_flush"
dw_mm_3:                    .asciz "jsonl_content_hash"
dw_mm_4:                    .asciz "jsonl_mtime"
dw_mm_5:                    .asciz "jsonl_size"
dw_mm_6:                    .asciz "last_export_time"
dw_mm_7:                    .asciz "last_import_time"
dw_lw_say_h:                .asciz "History NOT fully preserved: "
dw_lw_say_d:                .asciz "Unflushed change NOT fully preserved: "
dw_lw_name:                 .asciz "db.recovery_preservation"
dw_lw_hist:                 .asciz ": could not snapshot rows ("
dw_lw_close:                .asciz ")"
dw_lw_open:                 .asciz " ("
dw_lw_shut_h:               .ascii "could not open the pre-repair database to preserve history tables (events, gate_results, gate_result_history, close_metadata, capacity_occupancy, "
                            .asciz "capacity_exemptions, capacity_exemption_history): "
dw_lw_shut_1:               .asciz "database "
dw_lw_shut_2:               .asciz " could not be opened for a pre-rebuild snapshot ("
dw_lw_shut_3:               .asciz "); preservation of unflushed tombstones, dirty issues, and their relationships could not be established"
dw_lw_ids_1:                .asciz "the tombstone issue IDs could not be read before the rebuild ("
dw_lw_marks:                .asciz "the dirty-issue markers could not be read before the rebuild ("
dw_lw_ids_2:                .asciz "); preservation of unflushed local state could not be established"
dw_lw_tomb:                 .asciz "tombstone "
dw_lw_dirty:                .asciz "dirty issue "
dw_lw_one_1:                .asciz " could not be read before the rebuild ("
dw_lw_one_2:                .asciz "); preservation of its unflushed state could not be established"
dw_lw_part_1:               .asciz " could not be completely snapshotted before the rebuild: unreadable "
dw_lw_part_2:               .asciz "); preservation of these relationships could not be established"
dw_lw_by_id:                .asciz "sqlite_autoindex_issues_1"
dw_lw_by_date:              .asciz "idx_dirty_issues_marked_at"
dw_lw_labels:               .asciz "labels"
dw_lw_deps:                 .asciz "dependencies"
dw_lw_comments:             .asciz "comments"
dw_lw_det_1:                .asciz "\"markers\":[],\"preservation_verified\":false,\"dirty_preservation_warnings\":"
dw_lw_det_2:                .asciz ",\"history_preservation_warnings\":"
TEXT_LIT dw_lw_check, "Local-state preservation could not be verified. Inspect the retained recovery files and resolve the preservation failures before accepting the rebuilt database."

RELRO
.p2align 3
dw_fam_sidecars:
    .quad dw_suf_wal, dw_suf_shm, dw_suf_journal, dw_suf_mig_st
    .quad dw_suf_ns_gate, dw_suf_ns_use, dw_suf_wcert, dw_suf_wcert_h, 0

dw_rebuild_fms:
    .quad dw_fm_row_cnt, dw_fm_empty_db, dw_fm_page_mal
    .quad dw_fm_miss_tbl, dw_fm_miss_col, dw_fm_blk_st, 0

dw_root_gi_bad:
    .quad dw_rgi_0, dw_rgi_1, dw_rgi_2, dw_rgi_3, dw_rgi_4
    .quad dw_rgi_5, dw_rgi_6, dw_rgi_7, dw_rgi_8, dw_rgi_9, 0

dw_cols_meta:   .quad dw_c_key, dw_c_value, 0
dw_cols_dirty:  .quad dw_c_issue_id, dw_c_marked_at, 0
dw_cols_cmt:    .quad dw_c_id, dw_c_issue_id, dw_c_author, dw_c_text, dw_c_created_at, 0
dw_cols_lbl:    .quad dw_c_issue_id, dw_c_label, 0
dw_cols_dep:    .quad dw_c_issue_id, dw_c_depends_on_id, dw_c_type, dw_c_created_at, dw_c_created_by, dw_c_metadata, dw_c_thread_id, 0

// ORP_SPEC (48B): chk, fixer, tbl, pred, cols, pk_rowid
dw_orp_specs:
    .quad dw_chk_dirty_bm, dw_fx_dirty_orp, dw_ct_09, dw_pred_dirty, dw_cols_dirty, 0
    .quad dw_chk_cmt_orp,  dw_fx_cmt_orp,   dw_ct_06, dw_pred_cmt,   dw_cols_cmt,   1
    .quad dw_chk_lbl_orp,  dw_fx_lbl_orp,   dw_ct_15, dw_pred_lbl,   dw_cols_lbl,   0
    .quad dw_chk_dep_orp,  dw_fx_dep_orp,   dw_ct_08, dw_pred_dep,   dw_cols_dep,   0

// (es_offset, match_val, label_cstr)
dw_es_act_tbl:
    .quad ES_GITIGNORE,   0, dw_ea_00
    .quad ES_MERGE_ART,   0, dw_ea_01
    .quad ES_EXPORT_HASH, 0, dw_ea_02
    .quad ES_BASE_SYM,    0, dw_ea_03
    .quad ES_BASE_STALE,  0, dw_ea_04
    .quad ES_ORPHAN_TMP,  0, dw_ea_05
    .quad ES_JL_EOF_NL,   0, dw_ea_06
    .quad ES_JL_BOM,      0, dw_ea_07
    .quad ES_JL_CRLF,     0, dw_ea_08
    .quad ES_JL_WW,       0, dw_ea_09
    .quad ES_CFG_SECRET,  0, dw_ea_10
    .quad ES_INNER_GI,    1, dw_ea_11
    .quad ES_INNER_GI,    2, dw_ea_12
    .quad ES_DIRTY_ORP,   0, dw_ea_13
    .quad ES_CMT_ORP,     0, dw_ea_14
    .quad ES_LBL_ORP,     0, dw_ea_15
    .quad ES_DEP_ORP,     0, dw_ea_16
    .quad -1, 0, 0

dw_es_msg_tbl:
    .quad ES_GITIGNORE,   0, dw_em_00
    .quad ES_MERGE_ART,   0, dw_em_01
    .quad ES_EXPORT_HASH, 0, dw_em_02
    .quad ES_BASE_SYM,    0, dw_em_03
    .quad ES_BASE_STALE,  0, dw_em_04
    .quad ES_ORPHAN_TMP,  0, dw_em_05
    .quad ES_JL_EOF_NL,   0, dw_em_06
    .quad ES_JL_BOM,      0, dw_em_07
    .quad ES_JL_CRLF,     0, dw_em_08
    .quad ES_JL_WW,       0, dw_em_09
    .quad ES_CFG_SECRET,  0, dw_em_10
    .quad ES_INNER_GI,    1, dw_em_11
    .quad ES_INNER_GI,    2, dw_em_12
    .quad ES_DIRTY_ORP,   0, dw_em_13
    .quad ES_CMT_ORP,     0, dw_em_14
    .quad ES_LBL_ORP,     0, dw_em_15
    .quad ES_DEP_ORP,     0, dw_em_16
    .quad -1, 0, 0

RODATA
// Section 14: migrate-schema strings
dw_sm_s_ok:                 .asciz "ok"
dw_sm_s_task:               .asciz "task"
dw_sm_s_pinned:             .asciz "pinned"
dw_sm_s_template:           .asciz "template"
dw_sm_s_zero:               .asciz "0"
dw_sm_nl:                   .asciz "\n"
dw_sm_col_prereq:           .asciz "prerequisites"
dw_sm_col_srp:              .asciz "source_repo_path"
dw_sm_col_ac:               .asciz "agent_context"
dw_sm_s_before:             .asciz "before"
dw_sm_s_disp:               .asciz "maintenance-displaced"
dw_sm_s_uq:                 .asciz "undo-quarantine"
dw_sm_s_sl_undo:            .ascii SEP_S "undo-\0"
dw_sm_s_urc:                .asciz "undo-restored-candidate"
dw_sm_f_prep:               .asciz "prepared.json"
dw_sm_f_cr:                 .asciz "commit-ready.json"
dw_sm_f_uprep:              .asciz "undo-prepared.json"
dw_sm_cand1:                .ascii SEP_S ".\0"
dw_sm_cand2:                .asciz ".schema-migration-"
dw_sm_cand3:                .asciz ".vacuum"
dw_sm_s_app_sc:             .asciz "br.doctor.schema_migration.applied.v1"
dw_sm_s_undo_sc:            .asciz "br.doctor.schema_migration.undo.v1"

// JSON keys for undo/receipt parser
dw_sm_k_comps:              .asciz "components"
dw_sm_k_suf:                .asciz "suffix"
dw_sm_k_pres:               .asciz "present"
dw_sm_k_len:                .asciz "length"
dw_sm_k_sha:                .asciz "sha256"
dw_sm_k_umode:              .asciz "unix_mode"
dw_sm_k_uver:               .asciz "user_version"
dw_sm_k_ic:                 .asciz "integrity_check"
dw_sm_k_ssha:               .asciz "schema_sha256"
dw_sm_k_csha:               .asciz "contents_sha256"
dw_sm_k_tbls:               .asciz "tables"
dw_sm_k_name:               .asciz "name"
dw_sm_k_rcnt:               .asciz "row_count"
dw_sm_k_rsha:               .asciz "rows_sha256"
dw_sm_k_sver:               .asciz "schema_version"
dw_sm_k_dbp:                .asciz "database_path"
dw_sm_k_rb:                 .asciz "raw_before"
dw_sm_k_lb:                 .asciz "logical_before"
dw_sm_k_ra:                 .asciz "raw_after"
dw_sm_k_la:                 .asciz "logical_after"
dw_sm_k_psha:               .asciz "prepared_receipt_sha256"
dw_sm_k_apsha:              .asciz "applied_receipt_sha256"
dw_sm_k_dry:                .asciz "dry_run"
dw_sm_k_qpath:              .asciz "quarantine_path"
dw_sm_k_rlb:                .asciz "raw_live_before_undo"
dw_sm_k_rr:                 .asciz "raw_restored"
dw_sm_k_lr:                 .asciz "logical_restored"

// PlanTokenMaterial compact JSON fragments
dw_sm_pt_1:                 .asciz "{\"contract\":\"br.doctor.schema_migration.plan.v1\",\"database_path\":"
dw_sm_pt_2:                 .asciz ",\"from_version\":"
dw_sm_pt_3:                 .asciz ",\"to_version\":"
dw_sm_pt_4:                 .asciz ",\"logical_witness\":{\"user_version\":"
dw_sm_pt_5:                 .asciz ",\"integrity_check\":"
dw_sm_pt_6:                 .asciz ",\"schema_sha256\":"
dw_sm_pt_7:                 .asciz ",\"contents_sha256\":"
dw_sm_pt_8:                 .asciz ",\"tables\":["
dw_sm_pt_t1:                .asciz "{\"name\":"
dw_sm_pt_t2:                .asciz ",\"row_count\":"
dw_sm_pt_t3:                .asciz ",\"rows_sha256\":"
dw_sm_pt_f1:                .asciz "]},\"forecast\":{\"from_version\":"
dw_sm_pt_f2:                .asciz ",\"to_version\":"
dw_sm_pt_f3:                .asciz ",\"content_hash_rows_rebuilt\":"
dw_sm_pt_f4:                .asciz ",\"gate_result_history_created\":"
dw_sm_pt_f5:                .asciz ",\"prerequisites_column_added\":true"
dw_sm_pt_f6:                .asciz ",\"dependency_type_key_added\":true"
dw_sm_pt_f7:                .asciz ",\"post_migration_maintenance\":true"
dw_sm_pt_end:               .asciz "}}"

// Pretty JSON witness/forecast fragments
dw_sm_rw_open:              .asciz "{\n    \"components\": [\n"
dw_sm_rw_close:             .asciz "\n    ]\n  }"
dw_sm_obj_c2:               .asciz "\n  }"
dw_sm_lw_1:                 .asciz "{\n    \"user_version\": "
dw_sm_lw_2:                 .asciz ",\n    \"integrity_check\": "
dw_sm_lw_3:                 .asciz ",\n    \"schema_sha256\": "
dw_sm_lw_4:                 .asciz ",\n    \"tables\": "
dw_sm_fc_1:                 .asciz "{\n    \"from_version\": "
dw_sm_fc_2:                 .asciz ",\n    \"to_version\": "
dw_sm_fc_3:                 .asciz ",\n    \"content_hash_rows_rebuilt\": "
dw_sm_fc_4:                 .asciz ",\n    \"gate_result_history_created\": "
dw_sm_fc_5:                 .asciz ",\n    \"prerequisites_column_added\": true"
dw_sm_fc_6:                 .asciz ",\n    \"dependency_type_key_added\": true"
dw_sm_fc_7f:                .asciz ",\n    \"post_migration_maintenance\": true"
dw_sm_fc_7e:                .asciz ",\n    \"post_migration_maintenance_completed\": true"

// Plan v13..18 output fragments
dw_sm_ptxt_1:               .asciz "Reviewed schema migration: "
dw_sm_ptxt_2:               .asciz " -> 19\nPlan token: "
dw_sm_ptxt_3:               .asciz "\nApply: br doctor migrate-schema apply --plan-token "
dw_sm_pj_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.plan.v1\",\n  \"eligible\": true,\n  \"database_path\": "
dw_sm_pj_2:                 .asciz ",\n  \"from_version\": "
dw_sm_pj_3:                 .asciz ",\n  \"to_version\": 19,\n  \"raw_witness\": "
dw_sm_pj_4:                 .asciz ",\n  \"logical_witness\": "
dw_sm_pj_5:                 .asciz ",\n  \"forecast\": "
dw_sm_pj_6:                 .asciz ",\n  \"plan_token\": "
dw_sm_pj_7:                 .asciz ",\n  \"apply_command\": \"br doctor migrate-schema apply --plan-token "
dw_sm_pj_9:                 .asciz "\",\n  \"note\": \"the supported source schema has a repairable page-layout diagnostic; review the forecast and retain this receipt. Apply will recompute the complete logical witness, back up the current raw SQLite family, migrate it, run mandatory page-layout maintenance, and require a clean fresh-connection integrity check\"\n}\n"
dw_sm_pj_8:                 .asciz "\",\n  \"note\": \"review the forecast and retain this receipt; apply will recompute the complete logical witness and refuse semantic drift, then back up the current raw SQLite family before migration and mandatory post-migration page maintenance\"\n}\n"

// Prepared / commit-ready / applied receipt fragments
dw_sm_pr_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.prepared.v1\",\n  \"run_id\": "
dw_sm_cr_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.commit_ready.v1\",\n  \"run_id\": "
dw_sm_ap_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.applied.v1\",\n  \"run_id\": "
dw_sm_j_dbp:                .asciz ",\n  \"database_path\": "
dw_sm_j_tok:                .asciz ",\n  \"plan_token\": "
dw_sm_j_psha:               .asciz ",\n  \"prepared_receipt_sha256\": "
dw_sm_j_mat:                .asciz ",\n  \"marked_at\": "
dw_sm_j_fc:                 .asciz ",\n  \"forecast\": "
dw_sm_j_eff:                .asciz ",\n  \"effects\": "
dw_sm_j_rb:                 .asciz ",\n  \"raw_before\": "
dw_sm_j_lb:                 .asciz ",\n  \"logical_before\": "
dw_sm_j_ra:                 .asciz ",\n  \"raw_after\": "
dw_sm_j_la:                 .asciz ",\n  \"logical_after\": "
dw_sm_ap_tail1:             .asciz ",\n  \"attested\": true,\n  \"attestation_errors\": [],\n  \"undo_command\": \"br doctor migrate-schema undo "
dw_sm_ap_tail2:             .asciz "\"\n}"

// Heal migrated & Apply text output fragments
dw_sm_hm_j2:                .asciz ",\n  \"to_version\": 19,\n  \"action\": \"migrated\",\n  \"backup\": "
dw_sm_hm_j3:                .asciz ",\n  \"restored_db_only\": [],\n  \"backup_only_db_only\": []\n}\n"
dw_sm_hm_t2:                .asciz " (this br uses 19); migrated it in place \342\200\224 backup at "
dw_sm_atxt_1:               .asciz "Applied reviewed schema migration "
dw_sm_atxt_2:               .asciz " -> 19 (run "
dw_sm_atxt_3:               .asciz ")\nUndo: br doctor migrate-schema undo "
dw_sm_atxt_4:               .asciz "\nRecovery bundle: "

// Undo receipt JSON & text output fragments
dw_sm_ur_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.schema_migration.undo.v1\",\n  \"run_id\": "
dw_sm_ur_2:                 .asciz ",\n  \"dry_run\": "
dw_sm_ur_3:                 .asciz ",\n  \"quarantine_path\": "
dw_sm_ur_4:                 .asciz ",\n  \"applied_receipt_sha256\": "
dw_sm_ur_5:                 .asciz ",\n  \"raw_expected_before\": "
dw_sm_ur_6:                 .asciz ",\n  \"logical_expected_before\": "
dw_sm_ur_7:                 .asciz ",\n  \"raw_live_before_undo\": "
dw_sm_ur_8:                 .asciz ",\n  \"logical_live_before_undo\": "
dw_sm_ur_9:                 .asciz ",\n  \"raw_restored\": "
dw_sm_ur_10:                .asciz ",\n  \"logical_restored\": "
dw_sm_ut_dry1:              .asciz "Undo preconditions verified for schema migration run "
dw_sm_ut_dry2:              .asciz "\nCurrent state would be quarantined at "
dw_sm_ut_liv1:              .asciz "Undid schema migration run "
dw_sm_ut_liv2:              .asciz "\nDisplaced applied state retained at "

// Error strings
dw_sm_tok_bad1:             .asciz "schema migration plan token is stale or belongs to a different database state (provided "
dw_sm_tok_bad2:             .asciz ", recomputed "
dw_sm_tok_bad3:             .asciz "); run `br doctor migrate-schema plan` again"
TEXT_LIT dw_sm_err_apply,   "reviewed schema migration failed; the verified pre-state remains retained in .br_recovery/schema-migrations"
TEXT_LIT dw_sm_err_undo,    "schema migration undo failed verification; the displaced state remains preserved"
dw_sm_u_chg1:               .asciz "schema migration undo refused because the live database has changed since run "
dw_sm_u_chg2:               .asciz "; preserving both states is safer than overwriting newer tracker work"
dw_sm_u_prevchg1:           .asciz "schema migration run "
dw_sm_u_prevchg2:           .asciz " was previously undone, but the live database family has since changed"

NOTE_STACK
