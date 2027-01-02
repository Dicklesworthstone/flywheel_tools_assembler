// cmd_doctor.S (arm64): `br doctor` and `br doctor health` (fta-fyk.6.4).
// Hand-written arm64 assembly translated to x86-64 by br/tools/a2x.py.
// Links against doctordb.S (SQLite page/B-tree walker & existing-DB checks).
// Read-only invariant: nothing is created, modified, or locked until all checks succeed (no NOT_MINE).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"
#include "engine.h"
#include "hold.h"
#include "page.h"
#include "ddb.h"
#undef DV_LEN
#undef DV_PTR                       // those of db.h; here they are a DVEC's

// ---- Shared struct layouts (MUST match doctordb.S & doc_sub.S byte-for-byte) ----
// DVEC / SBUF (24 bytes)
#define DV_PTR 0
#define DV_LEN 8
#define DV_CAP 16
#define DV_SIZE 24

// DOC_WS (64 bytes; matches doc_sub.S)
#define DWS_BD_P     0
#define DWS_BD_N     8
#define DWS_DB_P     16
#define DWS_DB_N     24
#define DWS_JL_P     32
#define DWS_JL_N     40
#define DWS_FOUND    48
#define DWS_IS_STD   56
#define DWS_SIZE     64

// Flat doctor flag bits passed to doc_run_flat
#define DFB_JSON        1
#define DFB_QUIET       2
#define DFB_QUICK       4
#define DFB_NO_DB       8
#define DFB_GIT_RF      16
#define DFB_TRIAGE      32
#define DFB_RICH        64
#define DFB_COLLECT     128
#define DFB_PRESERV_RPT 256
#define DFB_REPAIR_TEXT 512
#define DFB_ALLOW_REP   1024
#define DFB_REPAIR_SNAP 2048

// REPAIR_RPT (144 bytes) returned by doc_collect_repair_report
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

// PRESERV_RPT (128 bytes) returned by doc_build_repair_preservation_report
#define PRPT_JSON_P    0
#define PRPT_JSON_N    8
#define PRPT_MK_PTR    16
#define PRPT_MK_LEN    24
#define PRPT_MK_CAP    32
#define PRPT_DW_PTR    40
#define PRPT_DW_LEN    48
#define PRPT_DW_CAP    56
#define PRPT_HW_PTR    64
#define PRPT_HW_LEN    72
#define PRPT_HW_CAP    80
#define PRPT_ART_CNT   88
#define PRPT_NO_DB     96
#define PRPT_OTHER_ERR 104
#define PRPT_SIZE      128

// CHECK_ITEM (64 bytes)
#define CHK_NAME_P 0
#define CHK_NAME_N 8
#define CHK_MSG_P  16
#define CHK_MSG_N  24
#define CHK_DET_P  32
#define CHK_DET_N  40
#define CHK_STATUS 48
#define CHK_SIZE   64

// ANOMALY_ITEM (48 bytes)
#define ANO_CODE_P 0
#define ANO_CODE_N 8
#define ANO_MSG_P  16
#define ANO_MSG_N  24
#define ANO_SEV    32
#define ANO_SIZE   48

// DDB_INSPECT_ARGS (96 bytes; MUST match doctordb.S)
#define DIA_DB_P         0
#define DIA_DB_N         8
#define DIA_BD_P         16
#define DIA_BD_N         24
#define DIA_JL_P         32
#define DIA_JL_N         40
#define DIA_JL_STATE     48
#define DIA_JL_COUNT     56
#define DIA_FLAGS        64     // bit 0 = is_quick, bit 1 = live_inspectable
#define DIA_NOW_SEC      72
#define DIA_STRICT_ARR   80     // const STR * (0 if none)
#define DIA_STRICT_CNT   88
#define DIA_SIZE         96

// ---- Local struct layouts ----
// (EF_*, OL_*, ENG_* come from engine.h)

// META_INFO (64 bytes)
#define MI_PRESENT     0
#define MI_EMPTY       8
#define MI_WRONG_SHAPE 16
#define MI_BYTES       24
#define MI_DB_P        32
#define MI_DB_N        40
#define MI_JL_P        48
#define MI_JL_N        56
#define MI_SIZE        64

// ROUTE_ENTRY (32 bytes)
#define RE_PFX_P  0
#define RE_PFX_N  8
#define RE_PATH_P 16
#define RE_PATH_N 24
#define RE_SIZE   32

// YAML_NODE / YAML_ENTRY (matches setup.S & api.h)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YAML_TAGGED 5
#define YN_KIND   0
#define YN_DATA   8
#define YN_LEN    16
#define YN_FLAGS  24
#define YN_SIZE   32
#define YE_KEY_P  0
#define YE_KEY_N  8
#define YE_IS_STR 16
#define YE_VAL    32
#define YE_SIZE   64

// JSONV (matches jsonv.S & api.h)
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

// PREP (256 bytes: prepared flat-doctor state)
#define PR_BD_P        0
#define PR_BD_N        8
#define PR_ROOT_P      16
#define PR_ROOT_N      24
#define PR_DBNAME_P    32
#define PR_DBNAME_N    40
#define PR_DBPATH_P    48
#define PR_DBPATH_N    56
#define PR_DBOV_P      64
#define PR_DBOV_N      72
#define PR_CFGJL_P     80
#define PR_CFGJL_N     88
#define PR_SELJL_P     96
#define PR_SELJL_N     104
#define PR_NO_DB       112
#define PR_NOW_SEC     120
#define PR_NOW_NS      128
#define PR_DDB         136
#define PR_META        144
#define PR_WLOCK_EXIST 152      // 1 if .write.lock already existed before doctor
#define PR_IS_JSON     160
#define PR_IS_QUIET    168
#define PR_IS_QUICK    176
#define PR_LIVE        184
#define PR_DB_EXISTS   192
#define PR_WLOCK_HELD  200      // 1 if this doctor run holds .write.lock (!no_db && !collect_only)
#define PR_SIZE        208

// Startup lock error codes
#define SL_OK          0
#define SL_UNWRITABLE  1
#define SL_UNSAFE_PATH 2
#define SL_WAITER_ERR  3
#define SL_CONTENDED   4
#define SL_OTHER       5
#define SL_DATABASE    6            // what stands in the database's place, its lock, or itself

// POSIX stat mode constants
#define S_IFMT   0170000
#define S_IFIFO  0010000
#define S_IFDIR  0040000
#define S_IFREG  0100000
#define S_IFLNK  0120000

// Thresholds matching br 0.7.6
#define WAL_OVERSIZED_BYTES            33554432   // 32 MiB
#define CRLF_SCAN_PREFIX_BYTES         65536      // 64 KiB
#define JSONL_OVERSIZED_BYTES          104857600  // 100 MiB
#define ORPHAN_TMP_AGE_SECS            3600
#define BR_HISTORY_SNAPSHOT_THRESHOLD  100
#define DOCTOR_RUNS_THRESHOLD          50
#define RECOVERY_AGED_TTL_SECS         2592000    // 30 * 86400
#define DEFAULT_STALE_LOCK_SECS        300
#define RECOVERY_ARTIFACT_LIMIT        50
#define FOREIGN_DEBRIS_SCAN_LIMIT      4096

// Policy tree node kinds (close_policy.rs)

// OS-portable stat mode load
.macro DOC_LOAD_MODE wdst, base
#ifdef OS_MAC
    ldrh \wdst, [\base, #STAT_MODE_OFF]
#else
    ldr \wdst, [\base, #STAT_MODE_OFF]
#endif
.endm

// ============================================================================
// SECTION 1: Exported doc_* helpers (called by doctordb.S & cmd_doctor.S)
// ============================================================================
TEXT

// doc_c_len(x0=cstr) -> len
doc_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// doc_copy_n(x0=dst, x1=src, x2=n) -> dst + n
doc_copy_n:
1:  cbz x2, 2f
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    sub x2, x2, #1
    b 1b
2:  ret

// doc_str_eq(x0=ap, x1=an, x2=bp, x3=bn) -> 1 or 0
doc_str_eq:
    cmp x1, x3
    b.ne 9f
    mov x3, x2
    mov x2, x1
    mov x1, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// doc_str_eq_c(x0=ap, x1=an, x2=cstr) -> 1 or 0
doc_str_eq_c:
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

// doc_starts_with(x0=p, x1=n, x2=pfx_p, x3=pfx_n) -> 1 or 0
doc_starts_with:
    cmp x1, x3
    b.lo 9f
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// doc_starts_with_c(x0=p, x1=n, x2=cstr) -> 1 or 0
doc_starts_with_c:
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

// doc_ends_with_c(x0=p, x1=n, x2=cstr) -> 1 or 0
doc_ends_with_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x2
    bl doc_c_len
    cmp x20, x0
    b.lo 9f
    mov x2, x0
    sub x9, x20, x2
    add x0, x19, x9
    mov x1, x21
    bl SYM(k_equal)
    b 8f
9:  mov x0, #0
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_contains_c(x0=hay_p, x1=hay_n, x2=ndl_cstr) -> 1 or 0
doc_contains_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x2
    bl doc_c_len
    mov x22, x0                     // ndl_n
    cbz x22, 8f
    cmp x20, x22
    b.lo 9f
    sub x20, x20, x22
    add x20, x20, #1                // # of start positions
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

// doc_contains(x0=hay_p, x1=hay_n, x2=ndl_p, x3=ndl_n) -> 1 or 0
doc_contains:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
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

// doc_vec_grow(x0=DVEC*, x1=elem_sz) -> ptr to new zeroed slot
doc_vec_grow:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #DV_LEN]
    ldr x22, [x19, #DV_CAP]
    cmp x21, x22
    b.lo 2f
    mov x9, #8
    lsl x10, x22, #1
    cmp x22, #0
    csel x23, x9, x10, eq
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x19, #DV_PTR]
    cbz x21, 1f
    mul x2, x21, x20
    bl doc_copy_n
1:  str x22, [x19, #DV_PTR]
    str x23, [x19, #DV_CAP]
2:  ldr x9, [x19, #DV_PTR]
    mul x10, x21, x20
    add x0, x9, x10
    add x21, x21, #1
    str x21, [x19, #DV_LEN]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_sb_init)(x0=SBUF*, x1=cap)
FN(doc_sb_init)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    cmp x1, #64
    mov x9, #64
    csel x20, x9, x1, lo
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #DV_PTR]
    str xzr, [x19, #DV_LEN]
    str x20, [x19, #DV_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(doc_sb_init)

// FN(doc_sb_put)(x0=SBUF*, x1=p, x2=n)
FN(doc_sb_put)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #DV_LEN]
    ldr x23, [x19, #DV_CAP]
    add x9, x22, x21
    add x9, x9, #1                  // always keep room for trailing NUL
    cmp x9, x23
    b.ls 2f
    mov x10, #64
    cmp x23, #0
    csel x23, x10, x23, eq
1:  lsl x23, x23, #1
    cmp x23, x9
    b.lo 1b
    mov x0, x23
    bl SYM(arena_alloc)
    mov x9, x0
    ldr x1, [x19, #DV_PTR]
    cbz x22, 11f
    mov x2, x22
    bl doc_copy_n
11: str x9, [x19, #DV_PTR]
    str x23, [x19, #DV_CAP]
2:  ldr x0, [x19, #DV_PTR]
    add x0, x0, x22
    mov x1, x20
    mov x2, x21
    bl doc_copy_n
    strb wzr, [x0]
    add x22, x22, x21
    str x22, [x19, #DV_LEN]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_sb_put)

// FN(doc_sb_put_c)(x0=SBUF*, x1=cstr)
FN(doc_sb_put_c)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl doc_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(doc_sb_put_c)

// FN(doc_sb_byte)(x0=SBUF*, w1=byte)
FN(doc_sb_byte)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl SYM(doc_sb_put)
    ldp x29, x30, [sp], #32
    ret
END(doc_sb_byte)

// FN(doc_sb_u64)(x0=SBUF*, x1=val)
FN(doc_sb_u64)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x9, sp, #56                 // write backwards from [sp+56]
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
    sub x2, x10, x9
    mov x0, x19
    mov x1, x9
    bl SYM(doc_sb_put)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_sb_u64)

// FN(doc_sb_octal)(x0=SBUF*, x1=val, x2=min_width)
FN(doc_sb_octal)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2                     // min_width
    add x9, sp, #56
    cbnz x1, 1f
    sub x9, x9, #1
    mov w10, #'0'
    strb w10, [x9]
    b 2f
1:  cbz x1, 2f
    and x10, x1, #7
    add w10, w10, #'0'
    sub x9, x9, #1
    strb w10, [x9]
    lsr x1, x1, #3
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
END(doc_sb_octal)

// FN(doc_sb_jstr)(x0=SBUF*, x1=p, x2=n): JSON-quoted string (serde_json rules)
FN(doc_sb_jstr)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sb
    mov x20, x1                     // p
    mov x21, x2                     // rem
    mov w1, #'"'
    bl SYM(doc_sb_byte)
1:  cbz x21, 9f
    mov x0, x20
    mov x1, x21
    bl SYM(k_plain)
    mov x22, x0
    cbz x22, 2f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl SYM(doc_sb_put)
    add x20, x20, x22
    sub x21, x21, x22
    cbz x21, 9f
2:  ldrb w22, [x20], #1
    sub x21, x21, #1
    cmp w22, #'"'
    b.eq 21f
    cmp w22, #'\\'
    b.eq 22f
    cmp w22, #8
    b.eq 23f
    cmp w22, #12
    b.eq 24f
    cmp w22, #10
    b.eq 25f
    cmp w22, #13
    b.eq 26f
    cmp w22, #9
    b.eq 27f
    // Other control < 0x20 -> \u00xx
    ADDR x9, doc_hex_digits
    lsr w10, w22, #4
    and w10, w10, #15
    ldrb w10, [x9, x10]
    and w11, w22, #15
    ldrb w11, [x9, x11]
    mov w12, #'\\'
    strb w12, [sp, #48]
    mov w12, #'u'
    strb w12, [sp, #49]
    mov w12, #'0'
    strb w12, [sp, #50]
    strb w12, [sp, #51]
    strb w10, [sp, #52]
    strb w11, [sp, #53]
    mov x0, x19
    add x1, sp, #48
    mov x2, #6
    bl SYM(doc_sb_put)
    b 1b
21: mov w10, #'"'
    b 28f
22: mov w10, #'\\'
    b 28f
23: mov w10, #'b'
    b 28f
24: mov w10, #'f'
    b 28f
25: mov w10, #'n'
    b 28f
26: mov w10, #'r'
    b 28f
27: mov w10, #'t'
28: mov w11, #'\\'
    strb w11, [sp, #48]
    strb w10, [sp, #49]
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    bl SYM(doc_sb_put)
    b 1b
9:  mov x0, x19
    mov w1, #'"'
    bl SYM(doc_sb_byte)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_sb_jstr)

// FN(doc_sb_jstr_c)(x0=SBUF*, x1=cstr)
FN(doc_sb_jstr_c)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl doc_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_jstr)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(doc_sb_jstr_c)

// FN(doc_sb_jstr_arr)(x0=SBUF*, x1=const STR*, x2=count)
FN(doc_sb_jstr_arr)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    mov w1, #'['
    bl SYM(doc_sb_byte)
1:  cmp x22, x21
    b.hs 2f
    cbz x22, 11f
    mov x0, x19
    mov w1, #','
    bl SYM(doc_sb_byte)
11: mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_jstr)
    add x22, x22, #1
    b 1b
2:  mov x0, x19
    mov w1, #']'
    bl SYM(doc_sb_byte)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_sb_jstr_arr)

// FN(doc_sb_jraw_arr)(x0=SBUF*, x1=const STR*, x2=count)
FN(doc_sb_jraw_arr)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    mov w1, #'['
    bl SYM(doc_sb_byte)
1:  cmp x22, x21
    b.hs 2f
    cbz x22, 11f
    mov x0, x19
    mov w1, #','
    bl SYM(doc_sb_byte)
11: mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x22, x22, #1
    b 1b
2:  mov x0, x19
    mov w1, #']'
    bl SYM(doc_sb_byte)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_sb_jraw_arr)

// FN(doc_sb_join)(x0=SBUF*, x1=const STR*, x2=count, x3=sep_cstr)
FN(doc_sb_join)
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
1:  cmp x23, x21
    b.hs 2f
    cbz x23, 11f
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_put_c)
11: mov x0, x19
    add x9, x20, x23, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_put)
    add x23, x23, #1
    b 1b
2:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_sb_join)

// doc_sb_to_str(x0=SBUF*, x1=STR *out): NUL-terminates and copies (ptr, len)
doc_sb_to_str:
    ldp x9, x10, [x0, #DV_PTR]
    cbnz x9, 1f
    ADDR x9, doc_s_empty
    mov x10, #0
    b 2f
1:  strb wzr, [x9, x10]
2:  stp x9, x10, [x1]
    ret

// doc_finding_id_for_name(x0=name_p, x1=name_n) -> cstr or 0
doc_finding_id_for_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, doc_fid_table
1:  ldr x2, [x21]
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl doc_str_eq_c
    cbnz x0, 8f
    add x21, x21, #16
    b 1b
8:  ldr x0, [x21, #8]
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// FN(doc_push_check_raw)(x0=DVEC*, x1=name_cstr, x2=status, x3=const STR* msg_or_0, x4=const STR* det_or_0)
FN(doc_push_check_raw)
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
    mov x1, #CHK_SIZE
    bl doc_vec_grow
    mov x19, x0                     // slot
    mov x0, x20
    bl doc_c_len
    stp x20, x0, [x19, #CHK_NAME_P]
    str x21, [x19, #CHK_STATUS]
    cbz x22, 1f
    ldp x9, x10, [x22]
    stp x9, x10, [x19, #CHK_MSG_P]
    b 2f
1:  stp xzr, xzr, [x19, #CHK_MSG_P]
2:  cbz x23, 3f
    ldp x9, x10, [x23]
    stp x9, x10, [x19, #CHK_DET_P]
    b 4f
3:  stp xzr, xzr, [x19, #CHK_DET_P]
4:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_push_check_raw)

// FN(doc_push_check_fid)(x0=DVEC*, x1=name_cstr, x2=status, x3=const STR* msg_or_0, x4=const STR* det_or_0)
// Injects `"finding_id":"..."` from doc_fid_table unless already present in det.
FN(doc_push_check_fid)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF, [sp, #88..103] STR det_out
    mov x19, x0                     // checks
    mov x20, x1                     // name_cstr
    mov x21, x2                     // status
    mov x22, x3                     // msg_or_0
    mov x23, x4                     // det_or_0

    mov x0, x20
    bl doc_c_len
    mov x1, x0
    mov x0, x20
    bl doc_finding_id_for_name
    cbz x0, 8f                      // no finding_id -> push raw
    mov x24, x0                     // fid_cstr

    // If det_or_0 != 0 && det.p != 0 && contains("\"finding_id\":") -> push raw
    cbz x23, 1f
    ldp x0, x1, [x23]
    cbz x0, 1f
    cbz x1, 1f
    ADDR x2, doc_s_fid_needle
    bl doc_contains_c
    cbnz x0, 8f

    // Non-empty det without finding_id: det + ",\"finding_id\":" + jstr(fid)
    add x0, sp, #64
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x23]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_comma_fid_key
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str
    add x4, sp, #88
    b 9f

1:  // None or empty det: "\"finding_id\":" + jstr(fid)
    add x0, sp, #64
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_fid_key
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str
    add x4, sp, #88
    b 9f

8:  mov x4, x23
9:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl SYM(doc_push_check_raw)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(doc_push_check_fid)

// doc_push_check_fid_c(x0=DVEC*, x1=name_cstr, x2=status, x3=msg_cstr_or_0, x4=det_cstr_or_0)
doc_push_check_fid_c:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] msg STR, [sp, #80..95] det STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    cbz x22, 1f
    mov x0, x22
    bl doc_c_len
    stp x22, x0, [sp, #64]
    add x22, sp, #64
1:  cbz x23, 2f
    mov x0, x23
    bl doc_c_len
    stp x23, x0, [sp, #80]
    add x23, sp, #80
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl SYM(doc_push_check_fid)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// FN(doc_push_anomaly)(x0=DVEC*, x1=code_cstr, x2=sev, x3=const STR* msg)
// Deduplicates exact (code, sev, msg).
FN(doc_push_anomaly)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // anomalies
    mov x20, x1                     // code_cstr
    mov x21, x2                     // sev
    ldp x22, x23, [x3]              // msg_p, msg_n
    mov x0, x20
    bl doc_c_len
    mov x24, x0                     // code_n

    ldr x25, [x19, #DV_PTR]
    ldr x26, [x19, #DV_LEN]
1:  cbz x26, 2f
    ldr x9, [x25, #ANO_SEV]
    cmp x9, x21
    b.ne 11f
    ldp x0, x1, [x25, #ANO_CODE_P]
    mov x2, x20
    mov x3, x24
    bl doc_str_eq
    cbz x0, 11f
    ldp x0, x1, [x25, #ANO_MSG_P]
    mov x2, x22
    mov x3, x23
    bl doc_str_eq
    cbnz x0, 9f                     // duplicate!
11: add x25, x25, #ANO_SIZE
    sub x26, x26, #1
    b 1b

2:  mov x0, x19
    mov x1, #ANO_SIZE
    bl doc_vec_grow
    stp x20, x24, [x0, #ANO_CODE_P]
    stp x22, x23, [x0, #ANO_MSG_P]
    str x21, [x0, #ANO_SEV]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(doc_push_anomaly)

// doc_push_anomaly_c(x0=DVEC*, x1=code_cstr, x2=sev, x3=msg_cstr)
doc_push_anomaly_c:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x3
    bl doc_c_len
    stp x22, x0, [sp, #48]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x3, sp, #48
    bl SYM(doc_push_anomaly)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_sort_strs)(x0=STR* arr, x1=count)
FN(doc_sort_strs)
    b SYM(strs_sort)
END(doc_sort_strs)

// FN(doc_dedup_strs)(x0=STR* arr, x1=count) -> new_count
FN(doc_dedup_strs)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x1, #2
    b.hs 1f
    mov x0, x1
    b 9f
1:  mov x19, x0                     // arr
    mov x20, x1                     // count
    mov x21, #1                     // write idx
    mov x22, #1                     // read idx
2:  cmp x22, x20
    b.hs 8f
    sub x9, x21, #1
    add x9, x19, x9, lsl #4
    ldp x0, x1, [x9]
    add x10, x19, x22, lsl #4
    ldp x2, x3, [x10]
    bl doc_str_eq
    cbnz x0, 3f
    add x10, x19, x22, lsl #4
    ldp x2, x3, [x10]
    add x9, x19, x21, lsl #4
    stp x2, x3, [x9]
    add x21, x21, #1
3:  add x22, x22, #1
    b 2b
8:  mov x0, x21
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_dedup_strs)

// FN(doc_sidecar_path)(x0=const STR* base, x1=suffix_cstr, x2=STR* out)
FN(doc_sidecar_path)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0]
    mov x21, x1
    mov x22, x2
    mov x0, x1
    bl doc_c_len
    mov x23, x0
    add x0, x20, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x19
    mov x2, x20
    bl doc_copy_n
    mov x1, x21
    mov x2, x23
    bl doc_copy_n
    strb wzr, [x0]
    add x9, x20, x23
    stp x24, x9, [x22]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_sidecar_path)

// FN(doc_read_prefix)(x0=cpath, x1=buf, x2=len) -> 0 if exact len bytes read, else -1
FN(doc_read_prefix)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1                     // buf
    mov x20, x2                     // rem
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x21, x0                     // fd
1:  cbz x20, 7f
    mov x0, x21
    mov x1, x19
    mov x2, x20
    bl SYM(sys_read)
    tbnz x0, #63, 8f
    cbz x0, 8f                      // EOF before len
    add x19, x19, x0
    sub x20, x20, x0
    b 1b
7:  mov x0, x21
    bl SYM(sys_close)
    mov x0, #0
    b 10f
8:  mov x0, x21
    bl SYM(sys_close)
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_read_prefix)

// ---- Local path, filesystem, time, and string helpers ----

// doc_join_path(x0=dir_p, x1=dir_n, x2=child_p, x3=child_n, x4=STR* out)
// Arena NUL-terminated dir + "/" + child (or child directly if child starts with '/' or dir is empty).
doc_join_path:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    // If child starts with '/' or dir_n == 0 -> copy child only
    cbz x22, 1f
    ldrb w9, [x21]
    CMP_ABS x21, w9
    b.eq 2f
1:  cbz x20, 2f
    // Check if dir already ends with '/'
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    cset x24, ne                    // need_slash (0 or 1)
    add x0, x20, x22
    add x0, x0, x24
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x1, x19
    mov x2, x20
    bl doc_copy_n
    cbz x24, 11f
    mov w9, #SEP
    strb w9, [x0], #1
11: mov x1, x21
    mov x2, x22
    bl doc_copy_n
    strb wzr, [x0]
    ldr x9, [sp, #64]
    sub x10, x0, x9
    stp x9, x10, [x23]
    b 9f
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x21
    mov x2, x22
    bl doc_copy_n
    strb wzr, [x0]
    stp x24, x22, [x23]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// doc_join_c(x0=const STR* dir, x1=child_cstr, x2=STR* out)
doc_join_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x1
    bl doc_c_len
    mov x3, x0
    ldp x0, x1, [x19]
    mov x2, x20
    mov x4, x21
    bl doc_join_path
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_parent_dir(x0=const STR* path, x1=STR* out) -> 1 if parent found, 0 if none (e.g. "/" or bare name)
doc_parent_dir:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0]
    mov x21, x1
    // Strip trailing slashes (except root "/")
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  cbz x20, 9f
    // If "/" -> no parent
    cmp x20, #1
    b.ne 3f
    ldrb w9, [x19]
    CMP_SEP w9
    b.eq 9f
3:  // Scan backwards for '/'
    mov x9, x20
4:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 4b
    // Found '/' at x9. If x9 == 0, parent is "/" (len 1); else len is x9 (strip repeated trailing '/' down to 1).
    cbnz x9, 5f
    mov x20, #1
    b 6f
5:  mov x20, x9
51: cmp x20, #1
    b.ls 6f
    sub x10, x20, #1
    ldrb w11, [x19, x10]
    CMP_SEP w11
    b.ne 6f
    mov x20, x10
    b 51b
6:  add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl doc_copy_n
    strb wzr, [x0]
    stp x9, x20, [x21]
    mov x0, #1
    b 10f
9:  stp xzr, xzr, [x21]
    mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_file_name(x0=const STR* path, x1=STR* out) -> 1 if name exists, 0 if none
// Returns slice inside path (NOT NUL-terminated if trailing slash stripped; copies NUL-terminated to arena).
doc_file_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0]
    mov x21, x1
1:  cbz x20, 9f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 2f
    mov x20, x9
    b 1b
2:  mov x9, x20
3:  cbz x9, 4f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 3b
    add x9, x9, #1
4:  sub x10, x20, x9
    cbz x10, 9f
    add x19, x19, x9
    mov x20, x10
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl doc_copy_n
    strb wzr, [x0]
    stp x9, x20, [x21]
    mov x0, #1
    b 10f
9:  stp xzr, xzr, [x21]
    mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_read_file(x0=cpath, x1=STR* out) -> 0 on success, or -errno
// Reads entire regular file into arena (NUL-terminated). Safe for 0-byte files.
doc_read_file:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // out
    stp xzr, xzr, [x19]
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0                     // fd
    add x1, sp, #80
    bl SYM(sys_fstat)
    tbnz x0, #63, 8f
    add x9, sp, #80
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 1f
    mov x0, #-21                    // -EISDIR
    b 8f
1:  ldr x21, [x9, #STAT_SIZE_OFF]   // size
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // buf
    mov x23, #0                     // read_so_far
2:  cmp x23, x21
    b.hs 3f
    mov x0, x20
    add x1, x22, x23
    sub x2, x21, x23
    bl SYM(sys_read)
    tbnz x0, #63, 8f
    cbz x0, 3f
    add x23, x23, x0
    b 2b
3:  strb wzr, [x22, x23]
    mov x0, x20
    bl SYM(sys_close)
    stp x22, x23, [x19]
    mov x0, #0
    b 9f
8:  mov x24, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x24
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// doc_list_dir(x0=dir_cpath, x1=DVEC* out_strs) -> 0 on success, or -errno
// Appends arena NUL-terminated STR entry names (excluding "." and "..") to out_strs.
doc_list_dir:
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
    // Skip "." and ".."
    ldrb w9, [x25]
    cmp w9, #'.'
    b.ne 3f
    ldrb w10, [x25, #1]
    cbz w10, 4f
    cmp w10, #'.'
    b.ne 3f
    ldrb w11, [x25, #2]
    cbz w11, 4f
3:  mov x0, x25
    bl doc_c_len
    mov x26, x0
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x25
    mov x2, x26
    bl doc_copy_n
    strb wzr, [x0]
    mov x25, x9
    mov x0, x19
    mov x1, #16
    bl doc_vec_grow
    stp x25, x26, [x0]
4:  add x22, x22, x24
    b 2b
7:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 9f
8:  mov x26, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x26
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// doc_stat_is_dir(x0=cpath) -> 1 if follows-symlink directory, else 0
doc_stat_is_dir:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// doc_stat_is_file(x0=cpath) -> 1 if follows-symlink regular file, else 0
doc_stat_is_file:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// doc_stat_exists(x0=cpath) -> 1 if sys_stat succeeds, else 0
doc_stat_exists:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    lsr x0, x0, #63
    eor x0, x0, #1
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// doc_lstat(x0=cpath, x1=stat_buf) -> 0 or -errno
doc_lstat:
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    b SYM(sys_statat)

// doc_age_secs_from_stat(x0=stat_buf, x1=now_sec, x2=now_ns) -> age_secs or -1 if mtime > now or mtime < 0
doc_age_secs_from_stat:
    ldr x3, [x0, #STAT_MTIME_OFF]        // m_sec
    ldr x4, [x0, #(STAT_MTIME_OFF + 8)]  // m_ns
    tbnz x3, #63, 9f                     // before 1970 -> None
    cmp x3, x1
    b.gt 9f
    b.lt 1f
    cmp x4, x2
    b.gt 9f
1:  sub x0, x1, x3
    cmp x2, x4
    b.ge 2f
    sub x0, x0, #1
2:  ret
9:  mov x0, #-1
    ret

// doc_age_gt_from_stat(x0=stat_buf, x1=now_sec, x2=now_ns, x3=threshold) -> 1 if (now - mtime) > threshold (strictly!), else 0
doc_age_gt_from_stat:
    ldr x4, [x0, #STAT_MTIME_OFF]        // m_sec
    ldr x5, [x0, #(STAT_MTIME_OFF + 8)]  // m_ns
    tbnz x4, #63, 9f
    cmp x4, x1
    b.gt 9f
    b.lt 1f
    cmp x5, x2
    b.gt 9f
1:  sub x6, x1, x4                       // secs
    cmp x2, x5
    b.ge 2f
    sub x6, x6, #1
    NUMBER w9, 1000000000
    add x7, x2, x9
    sub x7, x7, x5                       // nanos
    b 3f
2:  sub x7, x2, x5
3:  cmp x6, x3
    b.hi 8f
    b.lo 9f
    cmp x7, #0
    cset x0, hi
    ret
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// doc_is_ascii_ws(w0) -> 1 or 0 (space 32, \t 9, \n 10, \v 11, \f 12, \r 13)
doc_is_ascii_ws:
    cmp w0, #32
    b.eq 8f
    sub w9, w0, #9
    cmp w9, #4
    cset x0, ls
    ret
8:  mov x0, #1
    ret

// doc_trim_ascii(x0=p, x1=n, x2=STR* out)
doc_trim_ascii:
1:  cbz x1, 2f
    ldrb w9, [x0]
    cmp w9, #32
    b.eq 11f
    sub w10, w9, #9
    cmp w10, #4
    b.hi 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    cmp w10, #32
    b.eq 21f
    sub w11, w10, #9
    cmp w11, #4
    b.hi 3f
21: mov x1, x9
    b 2b
3:  stp x0, x1, [x2]
    ret

// doc_is_blank(x0=p, x1=n) -> 1 if there is only White_Space, of any script
doc_is_blank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    bl SYM(text_trim)
    ldr x9, [sp, #24]
    cmp x9, #0
    cset x0, eq
    ldp x29, x30, [sp], #32
    ret

// doc_lower_copy(x0=p, x1=n, x2=STR* out): arena NUL-terminated ASCII-lowercased copy
doc_lower_copy:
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
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x19, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 11f
    add w11, w11, #32
11: strb w11, [x9, x10]
    add x10, x10, #1
    b 1b
2:  strb wzr, [x9, x20]
    stp x9, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_parse_u64_ascii(x0=p, x1=n, x2=uint64_t* out) -> 1 ok, 0 err
doc_parse_u64_ascii:
    cbz x1, 9f
    mov x3, #0
    mov x4, #10
    movz x5, #0x9999
    movk x5, #0x9999, lsl #16
    movk x5, #0x9999, lsl #32
    movk x5, #0x1999, lsl #48       // u64::MAX / 10 = 1844674407370955161
1:  cbz x1, 8f
    ldrb w6, [x0], #1
    sub x1, x1, #1
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    cmp x3, x5
    b.hi 9f
    b.lo 2f
    cmp w6, #5
    b.hi 9f
2:  mul x3, x3, x4
    add x3, x3, w6, uxtw
    b 1b
8:  str x3, [x2]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// doc_named_jsonl(x0=STR* out) -> 1 and the place of issues.jsonl, as BEADS_JSONL spells it, or 0 if it's not set or blank
doc_named_jsonl:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x0, doc_env_beads_jsonl
    bl SYM(env_find)
    cbz x0, 9f
    str x0, [x19]
    str x0, [sp, #32]
    bl doc_c_len
    str x0, [x19, #8]
    str x0, [sp, #40]
    add x0, sp, #32
    bl SYM(text_trim)
    ldr x9, [sp, #40]
    cmp x9, #0
    cset x0, ne
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_env_nonempty(x0=env_eq_cstr) -> 1 if set & len > 0, else 0
doc_env_nonempty:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(env_find)
    cbz x0, 9f
    ldrb w9, [x0]
    cmp w9, #0
    cset x0, ne
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #16
    ret

// doc_env_format(x0=env_eq_cstr) -> 0 unset/other, 1 text/plain/csv, 2 json, 3 toon
doc_env_format:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #64]
    // [sp, #16..31] trimmed STR, [sp, #32..47] lower STR
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl doc_c_len
    stp x19, x0, [sp, #16]
    add x0, sp, #16
    bl SYM(text_trim)
    ldp x0, x1, [sp, #16]
    add x2, sp, #32
    bl doc_lower_copy
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_json
    bl doc_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_toon
    bl doc_str_eq_c
    cbnz x0, 3f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_text
    bl doc_str_eq_c
    cbnz x0, 1f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_plain
    bl doc_str_eq_c
    cbnz x0, 1f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_csv
    bl doc_str_eq_c
    cbnz x0, 1f
9:  mov x0, #0
    b 10f
1:  mov x0, #1
    b 10f
2:  mov x0, #2
    b 10f
3:  mov x0, #3
10: ldr x19, [sp, #64]
    ldp x29, x30, [sp], #80
    ret

// doc_env_is_json() -> 1 or 0
FN(doc_env_is_json)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, doc_env_br_out_fmt
    bl doc_env_format
    cbz x0, 1f
    cmp x0, #2
    cset x0, eq
    b 9f
1:  ADDR x0, doc_env_toon_def_fmt
    bl doc_env_format
    cmp x0, #2
    cset x0, eq
9:  ldp x29, x30, [sp], #16
    ret
END(doc_env_is_json)

// doc_env_is_toon() -> 1 or 0
FN(doc_env_is_toon)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, doc_env_br_out_fmt
    bl doc_env_format
    cbz x0, 1f
    cmp x0, #3
    cset x0, eq
    b 9f
1:  ADDR x0, doc_env_toon_def_fmt
    bl doc_env_format
    cmp x0, #3
    cset x0, eq
9:  ldp x29, x30, [sp], #16
    ret
END(doc_env_is_toon)

// doc_is_startup_cache_enabled() -> 1 or 0 (BR_STARTUP_CACHE = 1/true/yes/y/on)
doc_is_startup_cache_enabled:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #64]
    ADDR x0, doc_env_startup_cache
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl doc_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #16
    bl doc_trim_ascii
    ldp x0, x1, [sp, #16]
    add x2, sp, #32
    bl doc_lower_copy
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_1
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_true
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_yes
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_y
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_on
    bl doc_str_eq_c
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldr x19, [sp, #64]
    ldp x29, x30, [sp], #80
    ret

// doc_yaml_bool_true(x0=p, x1=n) -> 1 if trimmed unquoted lower is true/1/yes/on
doc_yaml_bool_true:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    add x2, sp, #16
    bl doc_trim_ascii
    ldp x0, x1, [sp, #16]
    cmp x1, #2
    b.lo 1f
    ldrb w9, [x0]
    sub x10, x1, #1
    ldrb w11, [x0, x10]
    cmp w9, #'"'
    b.eq 10f
    cmp w9, #'\''
    b.ne 1f
10: cmp w9, w11
    b.ne 1f
    add x0, x0, #1
    sub x1, x1, #2
1:  add x2, sp, #32
    bl doc_lower_copy
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_true
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_1
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_yes
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    ADDR x2, doc_s_on
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 2: Workspace discovery, `doctor health`, startup lock pre-validation
// ============================================================================

// doc_discover_beads_dir(x0=STR* out) -> 1 if found, 0 if not found
// Checks BEADS_DIR env first; else walks up from file_canon_dir(".") looking for ".beads" dir.
doc_discover_beads_dir:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] cur STR, [sp, #48..63] cand STR, [sp, #64..79] next STR
    mov x19, x0
    stp xzr, xzr, [x19]
    ADDR x0, doc_env_beads_dir
    bl SYM(env_find)
    cbz x0, 10f
    ldrb w9, [x0]
    cbz w9, 10f
    mov x20, x0
    bl doc_stat_is_dir
    cbz x0, 9f                      // BEADS_DIR set & not a dir -> None
    mov x0, x20
    mov x1, x19
    bl SYM(file_canon_dir)
    cbz x0, 8f
    // Fallback to raw BEADS_DIR if canonicalize failed
    mov x0, x20
    bl doc_c_len
    stp x20, x0, [x19]
    b 8f

10: // Walk up from CWD
    ADDR x0, doc_s_dot
    add x1, sp, #32
    bl SYM(file_canon_dir)
    cbnz x0, 9f
11: add x0, sp, #32
    ADDR x1, doc_s_dot_beads
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    bl doc_stat_is_dir
    cbnz x0, 12f
    add x0, sp, #32
    add x1, sp, #64
    bl doc_parent_dir
    cbz x0, 9f
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #32]
    b 11b
12: ldp x9, x10, [sp, #48]
    stp x9, x10, [x19]
8:  mov x0, #1
    b 20f
9:  mov x0, #0
20: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// doc_lstat_is_link(x0=cpath) -> 1 or 0
doc_lstat_is_link:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl doc_lstat
    tbnz x0, #63, 1f
    add x9, sp, #32
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    cset x0, eq
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// doc_run_health(x0=is_json, x1=cli_db_or_0) -> exit status (0, 1, 66) or NOT_MINE
doc_run_health:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] beads_dir STR
    // [sp, #112..127] tmp path STR
    // [sp, #128..151] dir entries DVEC
    // [sp, #152..159] schema_user_version (u64)
    // [sp, #160..183] SBUF line
    // [sp, #184..207] SBUF out
    // [sp, #208..223] STR line_str
    // [sp, #224..231] exit_code
    // [sp, #240..303] DOC_WS (64B)
    mov x19, x0                     // is_json
    mov x0, x1                      // cli_db_or_0
    mov x1, #1                      // report_err
    add x2, sp, #240
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f
    ldp x9, x10, [sp, #(240 + DWS_BD_P)]
    stp x9, x10, [sp, #96]
    ldr x20, [sp, #(240 + DWS_FOUND)]   // beads_dir_present
    mov x21, #0                     // db_present
    mov x22, #0                     // jsonl_present
    mov x23, #0                     // merge_present
    mov x24, #0                     // orphan_write_lock
    mov x25, #0                     // orphan_sync_lock
    mov x26, #0                     // has_schema_ver
    str xzr, [sp, #152]

    cbz x20, 20f

    // db_present = beads_dir/beads.db is_file
    add x0, sp, #96
    ADDR x1, doc_s_beads_db
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_is_file
    mov x21, x0
    cbz x21, 1f
    ldr x0, [sp, #112]              // br doesn't read through a link
    bl doc_lstat_is_link
    cbnz x0, 1f
    ldr x0, [sp, #112]
    add x1, sp, #152
    bl SYM(ddb_read_hdr_user_version)
    cmp x0, #0
    cset x26, eq

1:  // jsonl_present = issues.jsonl is_file || beads.jsonl is_file
    add x0, sp, #96
    ADDR x1, doc_s_issues_jsonl
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_is_file
    mov x22, x0
    cbnz x22, 2f
    add x0, sp, #96
    ADDR x1, doc_s_beads_jsonl
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_is_file
    mov x22, x0

2:  // merge_artifacts_present: entries starting with MERGE_, containing .bad_, or containing .rej
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    ldr x0, [sp, #96]
    add x1, sp, #128
    bl doc_list_dir
    tbnz x0, #63, 4f
    ldr x27, [sp, #128]
    ldr x28, [sp, #136]
3:  cbz x28, 4f
    ldp x0, x1, [x27]
    ADDR x2, doc_s_merge_pfx
    bl doc_starts_with_c
    cbnz x0, 31f
    ldp x0, x1, [x27]
    ADDR x2, doc_s_dot_bad_
    bl doc_contains_c
    cbnz x0, 31f
    ldp x0, x1, [x27]
    ADDR x2, doc_s_dot_rej
    bl doc_contains_c
    cbz x0, 32f
31: mov x23, #1
    b 4f
32: add x27, x27, #16
    sub x28, x28, #1
    b 3b

4:  // orphan_write_lock & orphan_sync_lock
    add x0, sp, #96
    ADDR x1, doc_s_write_lock
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_exists
    mov x24, x0

    add x0, sp, #96
    ADDR x1, doc_s_sync_lock
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_exists
    mov x25, x0

20: // Compute is_schema_incompatible (x27), health_findings (x28), exit_code (sp+224)
    mov x27, #0
    cbz x20, 21f
    cbz x21, 21f
    cbz x26, 21f
    ldr x9, [sp, #152]
    cbz x9, 21f
    cmp x9, #19
    b.eq 21f
    mov x27, #1                     // schema_incompatible
21: mov x28, #0
    cbz x21, 22f
    cbz x22, 22f
    cbnz x23, 22f
    cbnz x27, 22f
    b 23f
22: mov x28, #1                     // health_findings
23: // exit_code: !beads_dir -> 66, else findings -> 1, else 0
    mov x9, #66
    cbz x20, 24f
    mov x9, #1
    cbnz x28, 24f
    mov x9, #0
24: str x9, [sp, #224]              // exit_code

    // Build health_line into [sp, #160]
    add x0, sp, #160
    mov x1, #128
    bl SYM(doc_sb_init)
    cbnz x20, 25f
    add x0, sp, #160
    ADDR x1, doc_s_hl_no_ws
    bl SYM(doc_sb_put_c)
    b 30f
25: add x0, sp, #160
    ADDR x1, doc_s_healthy
    ADDR x2, doc_s_findings_present
    cmp x28, #0
    csel x1, x1, x2, eq
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, doc_s_hl_mid1
    bl SYM(doc_sb_put_c)
    // db word
    ADDR x1, doc_s_missing
    cbz x21, 26f
    ADDR x1, doc_s_schema_incompat
    cbnz x27, 26f
    ADDR x1, doc_s_ok
26: add x0, sp, #160
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, doc_s_hl_mid2
    bl SYM(doc_sb_put_c)
    ADDR x1, doc_s_ok
    ADDR x2, doc_s_missing
    cmp x22, #0
    csel x1, x1, x2, ne
    add x0, sp, #160
    bl SYM(doc_sb_put_c)
    // schema tag
    cbz x27, 27f
    add x0, sp, #160
    ADDR x1, doc_s_hl_schema
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldr x1, [sp, #152]
    bl SYM(doc_sb_u64)
    add x0, sp, #160
    ADDR x1, doc_s_slash19
    bl SYM(doc_sb_put_c)
27: cbz x23, 28f
    add x0, sp, #160
    ADDR x1, doc_s_hl_merge
    bl SYM(doc_sb_put_c)
28: cbz x24, 29f
    add x0, sp, #160
    ADDR x1, doc_s_hl_wlock
    bl SYM(doc_sb_put_c)
29: cbz x25, 30f
    add x0, sp, #160
    ADDR x1, doc_s_hl_slock
    bl SYM(doc_sb_put_c)

30: add x0, sp, #160
    add x1, sp, #208
    bl doc_sb_to_str

    cbnz x19, 40f
    // Plain output: line + '\n'
    ldp x0, x1, [sp, #208]
    bl SYM(out_bytes)
    ADDR x0, doc_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #224]
    b 99f

40: // Pretty JSON output
    add x0, sp, #184
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #184
    ADDR x1, doc_s_hj_1
    bl SYM(doc_sb_put_c)
    // status word
    ADDR x1, doc_s_no_workspace
    cbz x20, 41f
    ADDR x1, doc_s_findings_present
    cbnz x28, 41f
    ADDR x1, doc_s_healthy
41: add x0, sp, #184
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #184
    ADDR x1, doc_s_hj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldr x1, [sp, #224]
    bl SYM(doc_sb_u64)

    // booleans
    add x0, sp, #184
    ADDR x1, doc_s_hj_bd
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    mov x1, x20
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_db
    bl SYM(doc_sb_put_c)
    and x1, x20, x21
    add x0, sp, #184
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_jl
    bl SYM(doc_sb_put_c)
    and x1, x20, x22
    add x0, sp, #184
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_mg
    bl SYM(doc_sb_put_c)
    and x1, x20, x23
    add x0, sp, #184
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_wl
    bl SYM(doc_sb_put_c)
    and x1, x20, x24
    add x0, sp, #184
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_sl
    bl SYM(doc_sb_put_c)
    and x1, x20, x25
    add x0, sp, #184
    bl doc_sb_put_bool

    // schema_user_version
    add x0, sp, #184
    ADDR x1, doc_s_hj_sv
    bl SYM(doc_sb_put_c)
    and x9, x20, x21
    and x9, x9, x26
    cbz x9, 42f
    add x0, sp, #184
    ldr x1, [sp, #152]
    bl SYM(doc_sb_u64)
    b 43f
42: add x0, sp, #184
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)

43: add x0, sp, #184
    ADDR x1, doc_s_hj_sc
    bl SYM(doc_sb_put_c)
    eor x1, x27, #1
    add x0, sp, #184
    bl doc_sb_put_bool

    add x0, sp, #184
    ADDR x1, doc_s_hj_ln
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_hj_end
    bl SYM(doc_sb_put_c)

    ldp x0, x1, [sp, #184]
    bl SYM(out_bytes)
    ldr x0, [sp, #224]
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// doc_sb_put_bool(x0=SBUF*, x1=0 or nonzero)
doc_sb_put_bool:
    ADDR x2, doc_s_true
    ADDR x3, doc_s_false
    cmp x1, #0
    csel x1, x2, x3, ne
    b SYM(doc_sb_put_c)

// ---- Startup lock pre-validation (READ-ONLY) & deferred lock acquisition ----

// doc_is_valid_waiter_name(x0=p, x1=n) -> 1 or 0
// Format: 20 digits + '-' + 16 ASCII alnum + ".waiter" (total length 44)
doc_is_valid_waiter_name:
    cmp x1, #44
    b.ne 9f
    // Check suffix ".waiter" at +37
    add x2, x0, #37
    mov x3, #7
    // Check 20 digits at 0..19
    mov x4, #0
1:  cmp x4, #20
    b.hs 2f
    ldrb w5, [x0, x4]
    sub w5, w5, #'0'
    cmp w5, #9
    b.hi 9f
    add x4, x4, #1
    b 1b
2:  ldrb w5, [x0, #20]
    cmp w5, #'-'
    b.ne 9f
    // 16 alnum at 21..36
    mov x4, #21
3:  cmp x4, #37
    b.hs 4f
    ldrb w5, [x0, x4]
    sub w6, w5, #'0'
    cmp w6, #9
    b.ls 31f
    sub w6, w5, #'A'
    cmp w6, #25
    b.ls 31f
    sub w6, w5, #'a'
    cmp w6, #25
    b.hi 9f
31: add x4, x4, #1
    b 3b
4:  mov x0, x2
    mov x1, x3
    ADDR x2, doc_s_dot_waiter
    b doc_str_eq_c
9:  mov x0, #0
    ret

// doc_check_workspace_waiters(x0=const STR* beads_dir, x1=STR* out_detail) -> 0 ok or SL_WAITER_ERR
doc_check_workspace_waiters:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] queue STR, [sp, #64..79] resolved STR, [sp, #80..103] entries DVEC
    // [sp, #104..127] SBUF, [sp, #128..143] os_err STR
    // [sp, #192..] stat
    mov x19, x1                     // out_detail
    ADDR x1, doc_s_write_waiters_lock
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    add x1, sp, #192
    bl doc_lstat
    tbnz x0, #63, 10f
    add x9, sp, #192
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 20f
    // Not a directory (symlink or special)
    add x0, sp, #104
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_waiter_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, doc_s_waiter_not_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x19
    bl doc_sb_to_str
    mov x0, #SL_WAITER_ERR
    b 99f

10: // lstat error: if -ENOENT -> ok
    cmn x0, #E_NOENT
    b.eq 80f
    add x1, sp, #128
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #104
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_waiter_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #128]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov x1, x19
    bl doc_sb_to_str
    mov x0, #SL_WAITER_ERR
    b 99f

20: // Canonicalize queue dir for entry errors
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbz x0, 21f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #64]
21: stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl doc_list_dir
    tbnz x0, #63, 25f
    ldr x21, [sp, #80]
    ldr x22, [sp, #88]
22: cbz x22, 80f
    ldp x0, x1, [x21]
    bl SYM(k_utf8)
    cbz x0, 26f
    ldp x0, x1, [x21]
    bl doc_is_valid_waiter_name
    cbz x0, 27f
    add x21, x21, #16
    sub x22, x22, #1
    b 22b

25: // Failed to inspect queue dir
    add x1, sp, #128
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #104
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_waiter_inspect_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #128]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov x1, x19
    bl doc_sb_to_str
    mov x0, #SL_WAITER_ERR
    b 99f

26: ADDR x20, doc_s_waiter_non_utf8
    b 28f
27: ADDR x20, doc_s_waiter_unexpected
28: add x0, sp, #104
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_waiter_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #104
    mov x1, x20
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x19
    bl doc_sb_to_str
    mov x0, #SL_WAITER_ERR
    b 99f

80: mov x0, #SL_OK
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

BSS_SYM(doc_g_engine_, 40, 3)            // doc_engine_state: the answer, STR of the words, STR of the whole sentence

BSS_SYM(doc_g_waited_, 16, 3)           // doc_wait: whoever asks wants br's error put out, and the status that it gave

// doc_wait(x0 = const STR *folder, x1 = const STR *db, x2 = STR *said): somebody has .write.lock, and br waits as long as --lock-timeout says, or the settings,
// else 30 s, but not at all with --repair or --repair-indexes. 0 it's free now, SL_CONTENDED, or NOT_MINE
.p2align 2
doc_wait:
    sub sp, sp, #(80 + SU_SIZE + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40]: LINE. [sp, #80]: SETUP. Behind it a HOLD
    mov x19, x2
    mov x9, #0
    add x10, sp, #80
1:  str xzr, [x10, x9]
    add x9, x9, #8
    cmp x9, #(SU_SIZE + H_SIZE)
    b.lo 1b
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #(80 + SU_DIR)]
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #(80 + SU_DB)]
    mov x20, #HOLD_WRITE
    bl SYM(line_cmd_id)
    cmp x0, #CMD_DOCTOR
    b.ne 3f
    add x1, sp, #40
    bl SYM(asked_line)
    cbnz x0, 7f
    add x0, sp, #40
    mov w1, #OPT_ROBOT_TRIAGE
    bl SYM(line_flag)
    cbnz x0, 3f
    add x0, sp, #40
    mov w1, #OPT_REPAIR
    bl SYM(line_flag)
    cbnz x0, 2f
    add x0, sp, #40
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cbnz x0, 2f
    add x0, sp, #40
    mov w1, #OPT_REPAIR_INDEXES
    bl SYM(line_flag)
    cbz x0, 3f
2:  mov w0, #OPT_LOCK_TIMEOUT
    bl SYM(line_global)
    cbnz x0, 3f
    add x0, sp, #40
    bl SYM(setup_lock_timeout)
    cbnz x0, 3f
    mov x20, #(HOLD_WRITE | HOLD_USE_TIMEOUT)
3:  ADDR x21, SYM(doc_g_waited_)
    ldr x9, [x21]
    eor x0, x9, #1
    bl SYM(error_quiet)
    add x0, sp, #80
    mov x1, x20
    add x2, sp, #(80 + SU_SIZE)
    bl SYM(hold_take)
    str x0, [x21, #8]
    mov x20, x0
    mov x0, #0
    bl SYM(error_quiet)
    cbz x20, 5f
    cmn x20, #1
    b.eq 7f
    mov x0, x19
    bl SYM(error_words)
    mov x0, #SL_CONTENDED
    b 9f
5:  add x0, sp, #(80 + SU_SIZE)
    bl SYM(hold_drop)
    mov x0, #0
    b 9f
7:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + SU_SIZE + H_SIZE)
    ret

// int64_t doc_startup_look(const STR *folder, const STR *db, uint64_t *had_lock, STR *said): may br have the tracker and its database? SL_OK, or an SL_* with br's
// whole message, or NOT_MINE. In br's order: what stands in the database's place, .write.lock, the database's lock, the database. br makes a lock before it asks for
// what comes next, so they are made here once it is known that it stops
FN(doc_startup_look)
    sub sp, sp, #(48 + SU_SIZE + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: SETUP. Behind it a HOLD
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    str xzr, [x21]
    mov x2, x22
    bl SYM(file_leaf_refused)
    cbnz x0, 7f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(doc_precheck_startup_locks)
    cbz x0, 3f
    cmp x0, #SL_CONTENDED
    b.ne 9f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl doc_wait
    cbnz x0, 9f
3:
    mov x9, #0
    add x10, sp, #48
1:  str xzr, [x10, x9]
    add x9, x9, #8
    cmp x9, #SU_SIZE
    b.lo 1b
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #(48 + SU_DIR)]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #(48 + SU_DB)]
    add x0, sp, #48
    mov x1, x22
    bl SYM(setup_db_gone_said)      // it takes only the first lock then
    tbnz x0, #63, 9f
    mov x21, x0
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl SYM(file_family_refused)
    mov x21, x0
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl doc_engine_shut
    cmp x0, #3
    csetm x0, eq                    // NOT_MINE. For 1 and 2 whoever asked looks at doc_engine_state
    b 9f
2:  add x0, sp, #48
    mov x1, #HOLD_WRITE
    mov x9, #HOLD_TWO
    cmp x21, #2
    csel x1, x9, x1, eq
    add x2, sp, #(48 + SU_SIZE)
    bl SYM(hold_take)
    cbnz x0, 7f
    add x0, sp, #(48 + SU_SIZE)
    bl SYM(hold_drop)
7:  mov x0, #SL_DATABASE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE + H_SIZE)
    ret
END(doc_startup_look)

// doc_engine_shut(x0 = const STR *folder, x1 = const STR *db, x2 = STR *said): what file_engine_shut says of this tracker, 3 also with a link or a folder in the
// database's place. It is kept for doc_engine_state
doc_engine_shut:
    sub sp, sp, #(48 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: SETUP
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(file_leaf_refused)
    cbnz x0, 8f
    mov x9, #0
    add x10, sp, #48
1:  str xzr, [x10, x9]
    add x9, x9, #8
    cmp x9, #SU_SIZE
    b.lo 1b
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #(48 + SU_DIR)]
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #(48 + SU_DB)]
    add x0, sp, #48
    mov x1, x21
    bl SYM(file_engine_shut)
    b 9f
8:  mov x0, #3
9:  ADDR x9, SYM(doc_g_engine_)
    str x0, [x9]
    ldp x10, x11, [x21]
    stp x10, x11, [x9, #8]
    stp xzr, xzr, [x9, #24]
    cmp x0, #2
    b.ne 10f
    mov x0, x20                     // before the engine opens anything, br reads the files itself
    bl SYM(ddb_leaf_look)
    ADDR x10, SYM(g_ddb_leaf)
    str xzr, [x10]
    sub x9, x0, #1
    cmp x9, #1
    b.hi 10f
    ldp x10, x11, [x10, #8]
    ADDR x9, SYM(doc_g_engine_)
    stp x10, x11, [x9, #24]
10: ADDR x9, SYM(doc_g_engine_)
    ldr x0, [x9]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE)
    ret

// int64_t doc_engine_state(STR *said): the last answer of file_engine_shut for this command, and for 2 the words behind "Database error: " (said may be 0)
FN(doc_engine_state)
    ADDR x9, SYM(doc_g_engine_)
    cbz x0, 1f
    ldp x10, x11, [x9, #8]
    stp x10, x11, [x0]
1:  ldr x0, [x9]
    ret
END(doc_engine_state)

// int64_t doc_engine_sentence(STR *said): 1 with br's whole sentence about the files that nobody may read, if it is another one than "Database error: " and the words of doc_engine_state
FN(doc_engine_sentence)
    ADDR x9, SYM(doc_g_engine_)
    ldp x10, x11, [x9, #24]
    stp x10, x11, [x0]
    cmp x10, #0
    cset x0, ne
    ret
END(doc_engine_sentence)

// int64_t doc_startup_said(const STR *folder, const STR *db, uint64_t json): for undo and migrate-schema, which br doesn't begin without the tracker and its
// database. 0 go on, else the status with br's error out, or NOT_MINE
FN(doc_startup_said)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR, the message. [sp, #48]: was .write.lock there?
    mov x19, x2
    cbz x19, 3f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_JSON
    str x10, [x9, #CTX_FLAGS]
3:  ADDR x9, SYM(doc_g_waited_)
    mov x10, #1
    str x10, [x9]
    add x2, sp, #48
    add x3, sp, #32
    bl SYM(doc_startup_look)
    ADDR x9, SYM(doc_g_waited_)
    str xzr, [x9]
    cbz x0, 9f
    cmp x0, #SL_CONTENDED
    b.eq 1f
    cmp x0, #SL_DATABASE
    b.eq 2f
    cmp x0, #SL_UNWRITABLE
    b.eq 2f
    cmp x0, #SL_UNSAFE_PATH
    b.eq 2f
    mov x0, #NOT_MINE
    b 9f
1:  ldr x0, [x9, #8]               // its error is out
    b 9f
2:  add x0, sp, #32
    mov x1, x19
    bl doc_emit_startup_refusal
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_startup_said)

// doc_precheck_startup_locks(x0=const STR* beads_dir, x1=uint64_t* existed_out, x2=STR* detail_out)
// Read-only pre-validation of .write.lock and .write-waiters.lock (NEVER creates files!).
// Returns SL_OK, SL_UNWRITABLE, SL_UNSAFE_PATH, SL_WAITER_ERR, SL_CONTENDED, SL_OTHER, or NOT_MINE.
FN(doc_precheck_startup_locks)
    sub sp, sp, #(176 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] lock_path STR, [sp, #64..87] SBUF, [sp, #88..103] os_err STR
    // [sp, #176..] stat
    mov x19, x0                     // beads_dir
    mov x20, x1                     // existed_out
    mov x21, x2                     // detail_out
    str xzr, [x20]
    stp xzr, xzr, [x21]

    mov x0, x19
    ADDR x1, doc_s_write_lock
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    add x1, sp, #176
    bl doc_lstat
    tbnz x0, #63, 20f

    // .write.lock exists!
    mov x9, #1
    str x9, [x20]
    add x9, sp, #176
    DOC_LOAD_MODE w22, x9
    and w10, w22, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 10f
    // Unsafe path (symlink / dir / special)
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_unsafe_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_sl_unsafe_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_UNSAFE_PATH
    b 99f

10: tst w22, #0200
    b.ne 11f
    // Owner not writable -> SL_UNWRITABLE
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_open_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_sl_perm_denied
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_UNWRITABLE
    b 99f

11: // Existing regular writable .write.lock: open O_RDWR (no O_CREAT), check waiters, test flock
    ldr x0, [sp, #48]
    NUMBER w1, O_RDWR
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 25f
    mov x22, x0                     // fd
    mov x0, x19
    mov x1, x21
    bl doc_check_workspace_waiters
    cbz x0, 12f
    mov x19, x0
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x19
    b 99f
12: mov x0, x22
    NUMBER w1, (LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    mov x19, x0
    mov x0, x22
    bl SYM(sys_close)
    tbz x19, #63, 80f
    // Contended!
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_contended
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_CONTENDED
    b 99f

20: // lstat failed
    cmn x0, #E_NOENT
    b.ne 24f
    // .write.lock absent: check if beads_dir is writable (if not writable & non-root, open(O_CREAT) will EACCES)
    ldr x0, [x19]
    add x1, sp, #176
    bl SYM(sys_stat)
    tbnz x0, #63, 25f
    add x9, sp, #176
    DOC_LOAD_MODE w22, x9
    tst w22, #0200
    b.ne 22f
    bl SYM(sys_geteuid)
    cbz x0, 22f
    // Non-root & .beads/ not owner-writable -> SL_OTHER with Permission denied (os error 13)
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_open_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_sl_perm_denied
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_OTHER
    b 99f
22: // Still check workspace waiters!
    mov x0, x19
    mov x1, x21
    bl doc_check_workspace_waiters
    b 99f

24: // lstat unexpected error
    add x1, sp, #88
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_inspect_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_OTHER
    b 99f

25: // open error
    add x1, sp, #88
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_sl_open_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    mov x1, x21
    bl doc_sb_to_str
    mov x0, #SL_OTHER
    b 99f

80: mov x0, #SL_OK
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT)
    ret
END(doc_precheck_startup_locks)

// doc_acquire_final_locks(x0=const STR* beads_dir, x1=const STR* db_path):
// Called ONLY AFTER all checks succeed (never on NOT_MINE).
// Creates/locks/closes .write.lock and .br-db-write-<24hex>.lock to match br's exact workspace side effects.
FN(doc_acquire_final_locks)
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] lock_path STR, [sp, #64..79] canon_bd STR, [sp, #80..103] SBUF key
    // [sp, #104..135] sha256[32], [sp, #136..207] hex[64]+pad, [sp, #208..231] SBUF name
    mov x19, x0                     // beads_dir
    mov x20, x1                     // db_path

    // 1. .beads/.write.lock
    mov x0, x19
    ADDR x1, doc_s_write_lock
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    NUMBER w1, (O_RDWR | O_CREAT)
    mov w2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 2f
    mov x21, x0
    NUMBER w1, (LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    mov x0, x21
    bl SYM(sys_close)

2:  // 2. .br-db-write-<24hex>.lock, beside the database
    mov x0, x20
    ADDR x1, doc_s_db_lock_key_pfx
    mov x2, #doc_s_db_lock_key_pfx_len
    ADDR x3, doc_s_db_wlock_pfx
    bl doc_leave_db_lock
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret
END(doc_acquire_final_locks)

// doc_leave_db_lock(x0=const STR* db_path, x1=key, x2=its length, x3=the file's name up to its number):
// makes the lock file that belongs to this database, beside it, if there is none, and leaves it, as br does
//   x19 the folder, [sp, #(272 + STAT_STRUCT)]  x20 the database's name, [sp, #(256 + STAT_STRUCT)]  x22 key  x23 its length  x24 name
doc_leave_db_lock:
    sub sp, sp, #(288 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #(240 + STAT_STRUCT)]
    mov x21, x0
    mov x22, x1                     // key
    mov x23, x2
    mov x24, x3                     // name
    add x20, sp, #(256 + STAT_STRUCT)
    mov x1, x20
    bl doc_file_name
    cbz x0, 9f
    mov x0, x21
    add x1, sp, #48
    bl doc_parent_dir
    cbnz x0, 1f
    ADDR x9, doc_s_here             // a bare name: in the current folder
    mov x10, #1
    stp x9, x10, [sp, #48]
1:  add x0, sp, #80                 // with a NUL behind it
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    add x1, sp, #48
    bl doc_sb_to_str
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 9f
    add x19, sp, #(272 + STAT_STRUCT)
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x19]
    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    mov x1, x22
    mov x2, x23
    bl SYM(doc_sb_put)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #SEP
    bl SYM(doc_sb_byte)
    add x0, sp, #80
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    ldp x0, x1, [sp, #80]
    add x2, sp, #104
    LOCK_SHA256 x23
    add x0, sp, #104
    add x1, sp, #136
    bl SYM(hex32)
    // Build the name + hex[0..24] + ".lock"
    add x0, sp, #208
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #208
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    add x1, sp, #136
    mov x2, #24
    bl SYM(doc_sb_put)
    add x0, sp, #208
    ADDR x1, doc_s_dot_lock
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    add x1, sp, #64
    bl doc_sb_to_str
    ldp x0, x1, [x19]
    ldp x2, x3, [sp, #64]
    add x4, sp, #48
    bl doc_join_path
    // Skip if non-regular existing file
    ldr x0, [sp, #48]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 3f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
3:  ldr x0, [sp, #48]
    NUMBER w1, (O_RDWR | O_CREAT)
    mov w2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    bl SYM(sys_close)
9:  ldp x23, x24, [sp, #(240 + STAT_STRUCT)]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(288 + STAT_STRUCT)
    ret

// doc_emit_ro_write_lock_startup(x0=const STR* beads_dir, x1=const STR* detail, x2=is_json, x3=robot_triage) -> exit 1
doc_emit_ro_write_lock_startup:
    sub sp, sp, #(256 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #168]
    // [sp, #48..63] lock_path STR, [sp, #64..87] SBUF msg, [sp, #88..111] SBUF rem
    // [sp, #112..135] SBUF out, [sp, #136..151] msg STR, [sp, #152..167] rem STR
    mov x19, x0                     // beads_dir
    mov x20, x1                     // detail
    mov x21, x2                     // is_json
    mov x23, x3                     // robot_triage
    ADDR x1, doc_s_write_lock
    add x2, sp, #48
    bl doc_join_c

    // rem = "`chmod u+w <lock>` (preserve the existing lock file)"
    add x0, sp, #88
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, doc_s_ro_wl_rem1
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #88
    ADDR x1, doc_s_ro_wl_rem2
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    add x1, sp, #152
    bl doc_sb_to_str

    // msg = "<lock> is not writable by owner; br doctor cannot acquire the startup workspace lock for live inspection"
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_ro_wl_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #136
    bl doc_sb_to_str

    add x0, sp, #112
    mov x1, #512
    bl SYM(doc_sb_init)
    cbnz x21, 10f

    // Plain -> stderr (via out_as_note)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_txt1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_txt2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #152]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_txt3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov w1, #10
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, #0
    bl SYM(out_as_note)
    mov x0, #1
    b 99f

10: // JSON -> stdout (robot_triage vs flat doctor startup error)
    cbz x23, 100f
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_t3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_t4
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #152]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_t5
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, #1
    b 99f

100:
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j4
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #152]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j5
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_j6
    bl SYM(doc_sb_put_c)
    // Optional mode_octal if lstat succeeds
    ldr x0, [sp, #48]
    add x1, sp, #256
    bl doc_lstat
    tbnz x0, #63, 11f
    add x9, sp, #256
    DOC_LOAD_MODE w22, x9
    and w22, w22, #0777
    add x0, sp, #112
    ADDR x1, doc_s_ro_wl_jmode
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov w1, w22
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #112
    mov w1, #'"'
    bl SYM(doc_sb_byte)
11: add x0, sp, #112
    ADDR x1, doc_s_ro_wl_jend
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, #1
99: ldr x23, [sp, #168]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(256 + STAT_STRUCT)
    ret

// doc_emit_live_owner(x0=const STR* beads_dir, x1=const STR* detail, x2=is_json, x3=robot_triage) -> exit 5: somebody had .write.lock all the time
.p2align 2
doc_emit_live_owner:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] lock_path STR, [sp, #64..87] SBUF, [sp, #96..111] msg STR, [sp, #112..135] SBUF out
    mov x19, x1                     // detail
    mov x20, x2                     // is_json
    mov x21, x3                     // robot_triage
    ADDR x1, doc_s_write_lock
    add x2, sp, #48
    bl doc_join_c
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_live_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_live_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #96
    bl doc_sb_to_str
    add x0, sp, #112
    mov x1, #1024
    bl SYM(doc_sb_init)
    orr x9, x20, x21
    cbnz x9, 2f
    add x0, sp, #112
    ADDR x1, doc_s_live_x1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, doc_s_live_x2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov w1, #10
    bl SYM(doc_sb_byte)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, #0
    bl SYM(out_as_note)
    b 9f
2:  ADDR x1, doc_s_live_j1
    ADDR x9, doc_s_live_t1
    cmp x21, #0
    csel x1, x9, x1, ne
    add x0, sp, #112
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
    ADDR x1, doc_s_live_j2
    ADDR x9, doc_s_live_t2
    cmp x21, #0
    csel x1, x9, x1, ne
    add x0, sp, #112
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    ADDR x1, doc_s_live_j3
    ADDR x9, doc_s_live_t3
    cmp x21, #0
    csel x1, x9, x1, ne
    add x0, sp, #112
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    ADDR x1, doc_s_live_j4
    ADDR x9, doc_s_live_t4
    cmp x21, #0
    csel x1, x9, x1, ne
    add x0, sp, #112
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
9:  mov x0, #5
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// doc_emit_startup_refusal(x0=const STR* detail, x1=is_json) -> br exit code (via error_config / error_internal)
doc_emit_startup_refusal:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // Ensure CTX_FLAGS F_JSON reflects is_json for error_*
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    mov x11, #(F_JSON | F_TOON)
    bic x10, x10, x11
    cbz x1, 1f
    orr x10, x10, #F_JSON
1:  str x10, [x9, #CTX_FLAGS]
    ldp x19, x20, [x0]
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cfg_err_pfx
    bl doc_starts_with_c
    cbz x0, 2f
    add x0, x19, #21
    sub x1, x20, #21
    bl SYM(error_config)
    b 9f
2:  mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_int_err_pfx
    bl doc_starts_with_c
    cbz x0, 3f
    add x0, x19, #16
    sub x1, x20, #16
    bl SYM(error_internal)
    b 9f
3:  mov x0, x19
    mov x1, x20
    bl SYM(error_config)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// SECTION 3: Engine Info, File State Classification, Early & Middle Checks
// ============================================================================

// doc_file_has_conflict_markers(x0=cpath) -> 1 if any line starts with <<<<<<< / ======= / >>>>>>> / |||||||, else 0
doc_file_has_conflict_markers:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] file STR
    add x1, sp, #32
    bl doc_read_file
    tbnz x0, #63, 9f
    ldp x19, x20, [sp, #32]         // p, rem
1:  cbz x20, 9f
    cmp x20, #7
    b.lo 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cm_lt
    bl doc_starts_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cm_eq
    bl doc_starts_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cm_gt
    bl doc_starts_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cm_pipe
    bl doc_starts_with_c
    cbnz x0, 8f
2:  mov x0, x19
    mov x1, x20
    bl SYM(k_line)
    add x19, x19, x0
    sub x20, x20, x0
    cbz x20, 9f
    add x19, x19, #1                // skip '\n'
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// (Engine inventory uses committed engine.S: engine_look, engine_is_own, engine_own, lease_path)

// doc_classify_file_state(x0=const PREP* prep, x1=DVEC* anomalies)
doc_classify_file_state:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] wal STR, [sp, #80..95] shm STR, [sp, #96..111] tmp STR, [sp, #112..127] hdr[16]
    mov x19, x0                     // prep
    mov x20, x1                     // anomalies

    ldr x0, [x19, #PR_DBPATH_P]
    bl doc_stat_is_file
    mov x21, x0                     // db_is_file
    ldr x0, [x19, #PR_CFGJL_P]
    bl doc_stat_is_file
    mov x22, x0                     // jl_is_file

    // 1. !db_is_file && jl_is_file -> database_missing
    cbnz x21, 1f
    cbz x22, 1f
    mov x0, x20
    ADDR x1, doc_s_ano_db_missing
    mov x2, #2
    ADDR x3, doc_s_ano_db_missing_msg
    bl doc_push_anomaly_c

1:  // 2. db_is_file -> check 16-byte SQLite header (if openable!)
    cbz x21, 2f
    ldr x0, [x19, #PR_DBPATH_P]
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 2f
    mov x23, x0
    mov x24, #0                     // read_total
11: cmp x24, #16
    b.hs 12f
    mov x0, x23
    add x1, sp, #112
    add x1, x1, x24
    mov x2, #16
    sub x2, x2, x24
    bl SYM(sys_read)
    tbnz x0, #63, 12f
    cbz x0, 12f
    add x24, x24, x0
    b 11b
12: mov x0, x23
    bl SYM(sys_close)
    cmp x24, #16
    b.lo 13f
    add x0, sp, #112
    ADDR x1, doc_s_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbnz x0, 2f
13: mov x0, x20
    ADDR x1, doc_s_ano_not_sqlite
    mov x2, #2
    ADDR x3, doc_s_ano_not_sqlite_msg
    bl doc_push_anomaly_c

2:  // 3. WAL / SHM sidecars
    add x0, x19, #PR_DBPATH_P
    ADDR x1, doc_s_sfx_wal
    add x2, sp, #64
    bl SYM(doc_sidecar_path)
    add x0, x19, #PR_DBPATH_P
    ADDR x1, doc_s_sfx_shm
    add x2, sp, #80
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #64]
    bl doc_stat_is_file
    mov x23, x0                     // has_wal
    ldr x0, [sp, #80]
    bl doc_stat_is_file
    mov x24, x0                     // has_shm
    cbz x24, 3f
    cbnz x23, 3f
    mov x0, x20
    ADDR x1, doc_s_ano_sidecar_mm
    mov x2, #1
    ADDR x3, doc_s_ano_sidecar_mm_msg
    bl doc_push_anomaly_c

3:  // 4. truncated WAL (0 < len < 32)
    cbz x23, 4f
    ldr x0, [sp, #64]
    add x1, sp, #144
    bl SYM(sys_stat)
    tbnz x0, #63, 4f
    add x9, sp, #144
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 4f
    cmp x10, #32
    b.hs 4f
    mov x0, x20
    ADDR x1, doc_s_ano_trunc_wal
    mov x2, #2
    ADDR x3, doc_s_ano_trunc_wal_msg
    bl doc_push_anomaly_c

4:  // 5. jsonl conflict markers
    cbz x22, 5f
    ldr x0, [x19, #PR_CFGJL_P]
    bl doc_file_has_conflict_markers
    cbz x0, 5f
    mov x0, x20
    ADDR x1, doc_s_ano_jl_cm
    mov x2, #3
    ADDR x3, doc_s_ano_jl_cm_msg
    bl doc_push_anomaly_c

5:  // 6. journal sidecar
    add x0, x19, #PR_DBPATH_P
    ADDR x1, doc_s_sfx_journal
    add x2, sp, #96
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #96]
    bl doc_stat_is_file
    cbz x0, 6f
    mov x0, x20
    ADDR x1, doc_s_ano_jrn
    mov x2, #1
    ADDR x3, doc_s_ano_jrn_msg
    bl doc_push_anomaly_c

6:  // 7. orphaned .beads.lock (> 300s old)
    add x0, x19, #PR_DBPATH_P
    add x1, sp, #96
    bl doc_parent_dir
    cbz x0, 9f
    add x0, sp, #96
    ADDR x1, doc_s_dot_beads_lock
    add x2, sp, #64
    bl doc_join_c
    ldr x0, [sp, #64]
    add x1, sp, #144
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #144
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
    mov x0, x9
    ldr x1, [x19, #PR_NOW_SEC]
    ldr x2, [x19, #PR_NOW_NS]
    mov x3, #300
    bl doc_age_gt_from_stat
    cbz x0, 9f
    mov x0, x20
    ADDR x1, doc_s_ano_old_lock
    mov x2, #1
    ADDR x3, doc_s_ano_old_lock_msg
    bl doc_push_anomaly_c

9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ---- Metadata & Config YAML readers ----

// doc_read_metadata_json(x0=const STR* beads_dir, x1=META_INFO* out) -> 0 ok or NOT_MINE
FN(doc_read_metadata_json)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] path STR, [sp, #64..79] body STR
    // [sp, #80..103] JSONV root (24B), [sp, #104..135] JSONV_ERR (32B), [sp, #136..151] tmp STR
    mov x19, x1                     // META_INFO*
    mov x9, #0
0:  cmp x9, #MI_SIZE
    b.hs 01f
    str xzr, [x19, x9]
    add x9, x9, #8
    b 0b
01: ADDR x1, doc_s_metadata_json
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    bl doc_stat_is_file
    cbz x0, 80f                     // absent -> present=0, ok!

    ldr x0, [sp, #48]
    add x1, sp, #64
    bl doc_read_file
    tbnz x0, #63, 97f
    ldp x0, x1, [sp, #64]
    bl doc_is_blank
    cbnz x0, 97f                    // blank metadata.json -> NOT_MINE (matches shell/src/examining.rt)
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    add x3, sp, #104
    bl SYM(jsonv_parse)
    cbnz x0, 97f
    ldr x9, [sp, #(80 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 97f

    mov x9, #1
    str x9, [x19, #MI_PRESENT]
    ldr x9, [sp, #72]
    str x9, [x19, #MI_BYTES]

    // database
    add x0, sp, #80
    ADDR x1, doc_s_database
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 1f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 1f
    ldp x21, x22, [x0, #JV_A]
    mov x0, x21
    mov x1, x22
    add x2, sp, #136
    bl doc_trim_ascii
    ldr x9, [sp, #144]
    cbz x9, 1f
    // Copy NUL-terminated to arena
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x21
    mov x2, x22
    bl doc_copy_n
    strb wzr, [x0]
    stp x9, x22, [x19, #MI_DB_P]

1:  // jsonl_export
    ADDR x9, SYM(g_doc_meta_jl)
    stp xzr, xzr, [x9]
    add x0, sp, #80
    ADDR x1, doc_s_jsonl_export
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, 80f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 80f
    ldp x21, x22, [x0, #JV_A]
    mov x0, x21
    mov x1, x22
    add x2, sp, #136
    bl doc_trim_ascii
    ldr x9, [sp, #144]
    cbz x9, 80f
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x21
    mov x2, x22
    bl doc_copy_n
    strb wzr, [x0]
    ADDR x10, SYM(g_doc_meta_jl)    // the check of this file has it in any case
    stp x9, x22, [x10]
    mov x0, x21
    mov x1, x22
    bl SYM(jsonl_excluded)          // a name that br never takes leads nowhere else
    cbnz x0, 80f
    ADDR x10, SYM(g_doc_meta_jl)
    ldp x9, x10, [x10]
    stp x9, x10, [x19, #MI_JL_P]

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(doc_read_metadata_json)

// YAML_KV entry (32 bytes): STR key (0..15), STR val (16..31)
#define DKV_KEY_P 0
#define DKV_KEY_N 8
#define DKV_VAL_P 16
#define DKV_VAL_N 24
#define DKV_SIZE  32

// doc_yaml_collect_kvs_rec(x0=const YAML_NODE*, x1=pfx_p, x2=pfx_n, x3=DVEC* out_kvs, x4=1: look behind the tags of lists and maps)
// Walks YAML_NODE producing dot-joined leaf keys for config.yaml (preserving original key spelling; includes YAML_NULL/SEQ leaves, skips empty YAML_MAP).
doc_yaml_collect_kvs_rec:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] SBUF
    mov x19, x0                     // node
    mov x20, x1                     // pfx_p
    mov x21, x2                     // pfx_n
    mov x22, x3                     // out DVEC*
    orr x9, x4, #2                  // what comes below isn't the root
    str x9, [sp, #104]
    ldr x9, [x19, #YN_KIND]
    tbz x4, #0, 90f
    cmp x9, #YAML_TAGGED
    b.ne 90f
    ldr x19, [x19, #YN_DATA]
    ldr x9, [x19, #YN_KIND]
90: cmp x9, #YAML_MAP
    b.eq 10f
    // Non-map leaf, but for the root
    tbz x4, #1, 99f
    mov x0, x22
    mov x1, #DKV_SIZE
    bl doc_vec_grow
    stp x20, x21, [x0, #DKV_KEY_P]
    ldr x9, [x19, #YN_KIND]
    cmp x9, #YAML_SCALAR
    b.eq 1f
    cmp x9, #YAML_BOOL
    b.eq 2f
    // NULL or SEQ -> empty val string
    ADDR x9, doc_s_empty
    mov x10, #0
    stp x9, x10, [x0, #DKV_VAL_P]
    b 99f
1:  ldp x9, x10, [x19, #YN_DATA]
    stp x9, x10, [x0, #DKV_VAL_P]
    b 99f
2:  ldr x9, [x19, #YN_DATA]
    ADDR x10, doc_s_true
    mov x11, #4
    ADDR x12, doc_s_false
    mov x13, #5
    cmp x9, #0
    csel x10, x10, x12, ne
    csel x11, x11, x13, ne
    stp x10, x11, [x0, #DKV_VAL_P]
    b 99f

10: // YAML_MAP
    ldp x23, x24, [x19, #YN_DATA]   // entries*, count
    mov x25, #0
11: cmp x25, x24
    b.hs 99f
    add x26, x23, x25, lsl #6       // YE_SIZE = 64
    ldr x9, [x26, #YE_IS_STR]
    cbz x9, 13f
    cbnz x21, 12f
    // Empty prefix
    add x0, x26, #YE_VAL
    ldp x1, x2, [x26, #YE_KEY_P]
    mov x3, x22
    ldr x4, [sp, #104]
    bl doc_yaml_collect_kvs_rec
    b 13f
12: // pfx + "." + key
    add x0, sp, #80
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #80
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #80
    ldp x1, x2, [x26, #YE_KEY_P]
    bl SYM(doc_sb_put)
    add x0, x26, #YE_VAL
    ldp x1, x2, [sp, #80]
    mov x3, x22
    ldr x4, [sp, #104]
    bl doc_yaml_collect_kvs_rec
13: add x25, x25, #1
    b 11b
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// doc_config_says_no_db(x0=const STR* beads_dir, x1=no_db_flag, x2=has_cli_db, x3=uint64_t* out_no_db) -> 0, 1 if br can't read the settings (doc_startup_failed says it),
// or NOT_MINE, also where a setting names another database
FN(doc_config_says_no_db)
    stp x29, x30, [sp, #-(64 + SU_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] STR, [sp, #64..] SETUP
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x1, [x0]
    add x0, sp, #64
    bl SYM(setup_settings_of)
    cbnz x0, 9f
    bl SYM(setup_no_db)
    orr x20, x20, x0
    str x20, [x22]
    mov x0, #0
    cbnz x21, 9f
    add x0, sp, #48
    bl SYM(setup_db_setting)
    neg x0, x0                      // NOT_MINE is -1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + SU_SIZE)
    ret
END(doc_config_says_no_db)

// ---- Early Group Checks ----

// doc_check_merge_artifacts(x0=const PREP* prep, x1=DVEC* checks)
doc_check_merge_artifacts:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] entries DVEC, [sp, #88..111] names DVEC, [sp, #112..135] art_objs DVEC
    // [sp, #136..151] path STR, [sp, #152..175] SBUF obj/det, [sp, #176..191] det STR
    mov x19, x0                     // prep
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    stp xzr, xzr, [sp, #88]
    str xzr, [sp, #104]
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]

    ldr x0, [x19, #PR_BD_P]
    add x1, sp, #64
    bl doc_list_dir
    tbnz x0, #63, 10f
    ldr x21, [sp, #64]
    ldr x22, [sp, #72]
1:  cbz x22, 10f
    ldp x0, x1, [x21]
    bl SYM(k_utf8)
    cbz x0, 2f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_beads_base_jsonl
    bl doc_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_base_jsonl
    bl doc_contains_c
    cbnz x0, 11f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_left_jsonl
    bl doc_contains_c
    cbnz x0, 11f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_right_jsonl
    bl doc_contains_c
    cbz x0, 2f
11: add x0, sp, #88
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x21]
    stp x9, x10, [x0]
2:  add x21, x21, #16
    sub x22, x22, #1
    b 1b

10: ldr x22, [sp, #96]
    cbnz x22, 20f
    mov x0, x20
    ADDR x1, doc_chk_merge_art
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 99f

20: ldr x0, [sp, #88]
    mov x1, x22
    bl SYM(strs_sort)
    ldr x21, [sp, #88]
    ldr x22, [sp, #96]
21: cbz x22, 30f
    ldp x0, x1, [x19, #PR_BD_P]
    ldp x2, x3, [x21]
    add x4, sp, #136
    bl doc_join_path
    // kind
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_left_jsonl
    bl doc_contains_c
    ADDR x23, doc_s_kind_mleft
    cbnz x0, 22f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_right_jsonl
    bl doc_contains_c
    ADDR x23, doc_s_kind_mright
    cbnz x0, 22f
    ADDR x23, doc_s_kind_sbase
22: ldr x0, [sp, #136]
    bl doc_file_has_conflict_markers
    mov x24, x0
    add x0, sp, #152
    mov x1, #160
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_obj_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_art_kind
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x23
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #152
    ADDR x1, doc_s_j_cm_found
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x24
    bl doc_sb_put_bool
    add x0, sp, #152
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #152
    bl doc_sb_to_str
    add x21, x21, #16
    sub x22, x22, #1
    b 21b

30: add x0, sp, #152
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_files
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #152
    ADDR x1, doc_s_j_artifacts
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #152
    ADDR x1, doc_s_j_canon_jl
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [x19, #PR_CFGJL_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_merge_rec
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str
    ADDR x9, doc_s_merge_art_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #136]
    mov x0, x20
    ADDR x1, doc_chk_merge_art
    mov x2, #1
    add x3, sp, #136
    add x4, sp, #176
    bl SYM(doc_push_check_fid)

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// doc_check_base_jsonl(x0=const PREP* prep, x1=DVEC* checks)
doc_check_base_jsonl:
    sub sp, sp, #(176 + STAT_STRUCT * 2)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] base STR, [sp, #48..63] live STR, [sp, #64..87] SBUF msg, [sp, #88..111] SBUF det
    // [sp, #112..127] msg STR, [sp, #128..143] det STR
    // [sp, #176] base_stat, [sp, #176+STAT_STRUCT] live_stat
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_beads_base_jsonl
    add x2, sp, #32
    bl doc_join_c
    ldr x0, [sp, #32]
    add x1, sp, #176
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #176
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 10f
    // Symlink warning
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_base_symlink_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #112
    bl doc_sb_to_str

    add x0, sp, #88
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, doc_s_j_kind_symlink
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    add x1, sp, #128
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_base_jsonl
    mov x2, #1
    add x3, sp, #112
    add x4, sp, #128
    bl SYM(doc_push_check_fid)
    b 99f

10: // Check live issues.jsonl
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_issues_jsonl
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    add x1, sp, #(176 + STAT_STRUCT)
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #(176 + STAT_STRUCT)
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 80f
    // Compare mtime(base) < mtime(live)
    add x10, sp, #176
    ldr x11, [x10, #STAT_MTIME_OFF]
    ldr x12, [x10, #(STAT_MTIME_OFF + 8)]
    ldr x13, [x9, #STAT_MTIME_OFF]
    ldr x14, [x9, #(STAT_MTIME_OFF + 8)]
    tbnz x11, #63, 80f
    tbnz x13, #63, 80f
    cmp x11, x13
    b.gt 80f
    b.lt 20f
    cmp x12, x14
    b.ge 80f

20: // Stale base anchor
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_base_stale_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_base_stale_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #112
    bl doc_sb_to_str

    add x0, sp, #88
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, doc_s_j_kind_stale_live
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    add x1, sp, #128
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_base_jsonl
    mov x2, #1
    add x3, sp, #112
    add x4, sp, #128
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_base_jsonl
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT * 2)
    ret

// doc_check_doctor_runs_dir(x0=const PREP* prep, x1=DVEC* checks)
doc_check_doctor_runs_dir:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] dot_doc STR, [sp, #80..95] runs_dir STR, [sp, #96..119] entries DVEC
    // [sp, #120..135] child STR, [sp, #136..159] SBUF, [sp, #160..175] msg STR, [sp, #176..191] det STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_ROOT_P
    ADDR x1, doc_s_dot_doctor
    add x2, sp, #64
    bl doc_join_c
    add x0, sp, #64
    ADDR x1, doc_s_runs
    add x2, sp, #80
    bl doc_join_c
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl doc_list_dir
    tbnz x0, #63, 80f
    ldr x21, [sp, #96]
    ldr x22, [sp, #104]
    mov x23, #0                     // count of subdirs
1:  cbz x22, 2f
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [x21]
    add x4, sp, #120
    bl doc_join_path
    ldr x0, [sp, #120]
    bl doc_stat_is_dir
    add x23, x23, x0
    add x21, x21, #16
    sub x22, x22, #1
    b 1b
2:  cmp x23, #DOCTOR_RUNS_THRESHOLD
    b.ls 80f
    // Warn
    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #136
    ADDR x1, doc_s_runs_dir_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_runs_dir_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_runs_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_run_count
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #136
    ADDR x1, doc_s_j_runs_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_runs_dir
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_runs_dir
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// doc_check_owner_writable_node(x0=DVEC* checks, x1=const STR* path, x2=want_dir(1=dir,0=reg), x3=chk_name_cstr, x4=kind_idx)
// Shared helper for doctor.runs_creatable (0), permissions.recovery_dir (1), permissions.root_gitignore (2)
doc_check_owner_writable_node:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87] SBUF, [sp, #88..103] msg STR, [sp, #104..119] rem STR, [sp, #120..135] det STR
    // [sp, #136..151] mo STR
    mov x19, x0                     // checks
    mov x20, x1                     // path STR*
    mov x21, x2                     // want_dir
    mov x22, x3                     // chk_name_cstr
    mov x23, x4                     // kind_idx (0, 1, 2)

    ldr x0, [x20]
    add x1, sp, #192
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #192
    DOC_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    mov w12, #S_IFREG
    mov w13, #S_IFDIR
    cmp x21, #0
    csel w12, w13, w12, ne
    cmp w11, w12
    b.ne 80f
    tst w10, #0200
    b.ne 80f

    // Owner not writable -> warn
    and w21, w10, #0777             // mode & 0777
    // Format mode octal (min_width 1)
    add x0, sp, #64
    mov x1, #16
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov w1, w21
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #64
    add x1, sp, #136
    bl doc_sb_to_str

    // msg = "<path> is not writable by owner (mode <mo>); <tail>"
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_not_w_mid
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_put)
    ADDR x9, doc_owner_w_msg_tails
    ldr x1, [x9, x23, lsl #3]
    add x0, sp, #64
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    // rem = "`chmod u+w <path>` <rem_tail>"
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_ro_wl_rem1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    ADDR x9, doc_owner_w_rem_tails
    ldr x1, [x9, x23, lsl #3]
    add x0, sp, #64
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    // det = "\"path\":...,\"mode_octal\":...,\"remediation\":..."
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_mode_octal
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_remediation
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x19
    mov x1, x22
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x19
    mov x1, x22
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// doc_check_write_lock_writable(x0=const PREP* prep, x1=DVEC* checks)
doc_check_write_lock_writable:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] lock_path STR, [sp, #64..87] SBUF, [sp, #88..103] mo STR
    // [sp, #104..119] msg STR, [sp, #120..135] rem STR, [sp, #136..151] det STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_write_lock
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    add x1, sp, #192
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #192
    DOC_LOAD_MODE w21, x9
    and w10, w21, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 10f
    // Non-regular lock node: ok with explanatory message
    mov x0, x20
    ADDR x1, doc_chk_perm_wlock
    mov x2, #0
    ADDR x3, doc_s_wl_nonreg_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 99f

10: tst w21, #0200
    b.ne 80f
    and w21, w21, #0777
    add x0, sp, #64
    mov x1, #16
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov w1, w21
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_not_w_mid
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_perm_wl_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_ro_wl_rem1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_ro_wl_rem2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #120
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_mode_octal
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_remediation
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #120]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    add x1, sp, #136
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_perm_wlock
    mov x2, #1
    add x3, sp, #104
    add x4, sp, #136
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_perm_wlock
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// doc_check_config_yaml_secrets(x0=const PREP* prep, x1=DVEC* checks)
doc_check_config_yaml_secrets:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] cfg STR, [sp, #80..95] bytes STR, [sp, #96..111] lower STR
    // [sp, #112..135] matched DVEC, [sp, #136..159] SBUF, [sp, #160..175] mo STR
    // [sp, #176..191] msg STR, [sp, #192..207] rem STR, [sp, #208..223] det STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_config_yaml
    add x2, sp, #64
    bl doc_join_c
    ldr x0, [sp, #64]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #240
    DOC_LOAD_MODE w21, x9
    and w10, w21, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 80f
    tst w21, #0004
    b.eq 80f
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl doc_read_file
    tbnz x0, #63, 80f
    ldp x0, x1, [sp, #80]
    bl SYM(k_utf8)
    cbz x0, 80f
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl doc_lower_copy

    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    ADDR x22, doc_secret_keywords
1:  ldr x23, [x22], #8
    cbz x23, 2f
    ldp x0, x1, [sp, #96]
    mov x2, x23
    bl doc_contains_c
    cbz x0, 1b
    mov x0, x23
    bl doc_c_len
    mov x24, x0
    add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    stp x23, x24, [x0]
    b 1b

2:  ldr x9, [sp, #120]
    cbz x9, 80f
    and w21, w21, #0777
    add x0, sp, #136
    mov x1, #16
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov w1, w21
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_cfg_sec_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_cfg_sec_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    mov w1, #'`'
    bl SYM(doc_sb_byte)
    add x0, sp, #136
    add x1, sp, #176
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_chmod_0600
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    add x1, sp, #192
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_mode_octal
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_matched_kw
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #136
    ADDR x1, doc_s_j_remediation
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    add x1, sp, #208
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_cfg_secrets
    mov x2, #1
    add x3, sp, #176
    add x4, sp, #208
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_cfg_secrets
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_check_br_path_dupes(x0=DVEC* checks)
// Walks $PATH, checks <dir>/br (regular file & mode & 0111 != 0), deduplicates by canonical (dev, ino)
// (matching fs::canonicalize dedup on POSIX for existing files).
doc_check_br_path_dupes:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] found DVEC of STR, [sp, #88..111] seen_ids DVEC of {u64 dev, u64 ino}
    // [sp, #112..135] SBUF cand/out, [sp, #136..151] cand STR, [sp, #152..167] msg STR, [sp, #168..183] det STR
    mov x19, x0                     // checks
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    stp xzr, xzr, [sp, #88]
    str xzr, [sp, #104]

    ADDR x0, doc_env_path
    bl SYM(env_find)
    cbz x0, 80f
    mov x20, x0                     // cursor
    ldrb w9, [x20]
    cbz w9, 80f
1:  mov x21, x20                    // dir start
2:  ldrb w9, [x20]
    cbz w9, 3f
#ifdef OS_WIN
    cmp w9, #59                     // a semicolon
#else
    cmp w9, #':'
#endif
    b.eq 3f
    add x20, x20, #1
    b 2b
3:  sub x22, x20, x21               // dir_n
    mov w23, w9                     // delim
    add x0, sp, #112
    mov x1, #128
    bl SYM(doc_sb_init)
    cbz x22, 31f
    add x0, sp, #112
    mov x1, x21
    mov x2, x22
    bl SYM(doc_sb_put)
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.eq 31f
    add x0, sp, #112
    mov w1, #SEP
    bl SYM(doc_sb_byte)
31: add x0, sp, #112
    ADDR x1, doc_s_br
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #136
    bl doc_sb_to_str

    ldr x0, [sp, #136]
    add x1, sp, #240
    bl SYM(sys_stat)
    tbnz x0, #63, 6f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 6f
#ifndef OS_WIN
    mov w11, #0111
    tst w10, w11
    b.eq 6f
#endif
    // Dedup by (st_dev, st_ino)
#ifdef OS_MAC
    ldrsw x21, [x9, #0]
#else
    ldr x21, [x9, #0]
#endif
    ldr x22, [x9, #STAT_INO_OFF]
    ldr x24, [sp, #88]
    ldr x9, [sp, #96]
4:  cbz x9, 5f
    ldp x10, x11, [x24]
    cmp x10, x21
    ccmp x11, x22, #0, eq
    b.eq 6f                         // already seen
    add x24, x24, #16
    sub x9, x9, #1
    b 4b
5:  add x0, sp, #88
    mov x1, #16
    bl doc_vec_grow
    stp x21, x22, [x0]
    add x0, sp, #64
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #136]
    stp x9, x10, [x0]

6:  cbz w23, 10f
    add x20, x20, #1
    b 1b

10: ldr x20, [sp, #72]              // found.len
    cmp x20, #1
    b.ls 80f
    // Warn
    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, doc_s_br_dupes_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, doc_s_br_dupes_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #152
    bl doc_sb_to_str

    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, doc_s_j_br_paths
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #112
    ADDR x1, doc_s_j_br_dupes_rem
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #168
    bl doc_sb_to_str

    mov x0, x19
    ADDR x1, doc_chk_br_dupes
    mov x2, #1
    add x3, sp, #152
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x19
    ADDR x1, doc_chk_br_dupes
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// ---- Middle Group Checks ----

// doc_glob_match(x0=pat_p, x1=pat_n, x2=name_p, x3=name_n) -> 1 or 0
// Iterative backtracking '*' and '?' matcher (O(pat_n * name_n), zero recursion overflow).
doc_glob_match:
    mov x4, #0                      // pi
    mov x5, #0                      // ni
    mov x6, #-1                     // star_pi
    mov x7, #0                      // star_ni
1:  cmp x5, x3
    b.hs 4f
    cmp x4, x1
    b.hs 2f
    ldrb w9, [x0, x4]
    cmp w9, #'*'
    b.eq 11f
    cmp w9, #'?'
    b.eq 12f
    ldrb w10, [x2, x5]
    cmp w9, w10
    b.eq 12f
2:  // Mismatch: backtrack to last '*' if any
    cmn x6, #1
    b.eq 9f
    add x7, x7, #1
    mov x5, x7
    mov x4, x6
    b 1b
11: add x4, x4, #1
    mov x6, x4
    mov x7, x5
    b 1b
12: add x4, x4, #1
    add x5, x5, #1
    b 1b
4:  // Name exhausted: remaining pat must all be '*'
    cmp x4, x1
    b.hs 8f
    ldrb w9, [x0, x4]
    cmp w9, #'*'
    b.ne 9f
    add x4, x4, #1
    b 4b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// doc_gi_apply_line(x0=raw_p, x1=raw_n, x2=is_dir, x3=probe_cstr, x4=ignored_in) -> ignored_out
doc_gi_apply_line:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // is_dir
    mov x22, x3                     // probe_cstr
    mov x23, x4                     // ignored

    // Strip trailing '\r'
    cbz x20, 90f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #13
    b.ne 1f
    mov x20, x9
1:  // Strip unescaped trailing spaces (odd number of preceding backslashes escapes the space)
    mov x9, x20                     // end
2:  cbz x9, 3f
    sub x10, x9, #1
    ldrb w11, [x19, x10]
    cmp w11, #' '
    b.ne 3f
    // Count consecutive backslashes before index x10
    mov x12, #0
    mov x13, x10
21: cbz x13, 22f
    sub x13, x13, #1
    ldrb w14, [x19, x13]
    cmp w14, #'\\'
    b.ne 22f
    add x12, x12, #1
    b 21b
22: tbnz x12, #0, 3f                // odd backslashes -> escaped space, stop stripping!
    mov x9, x10
    b 2b
3:  mov x20, x9
    cbz x20, 90f
    ldrb w9, [x19]
    cmp w9, #'#'
    b.eq 90f
    mov x24, #0                     // negated
    cmp w9, #'!'
    b.ne 4f
    mov x24, #1
    add x19, x19, #1
    sub x20, x20, #1
4:  // Strip leading '/'
    cbz x20, 90f
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne 5f
    add x19, x19, #1
    sub x20, x20, #1
5:  // Drop repeated leading "**/"
    cmp x20, #3
    b.lo 6f
    ldrb w9, [x19]
    ldrb w10, [x19, #1]
    ldrb w11, [x19, #2]
    cmp w9, #'*'
    b.ne 6f
    cmp w10, #'*'
    b.ne 6f
    cmp w11, #'/'
    b.ne 6f
    add x19, x19, #3
    sub x20, x20, #3
    b 5b
6:  cbz x20, 90f
    // Check trailing '/' (dir_only)
    mov x25, #0                     // dir_only
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.ne 7f
    mov x25, #1
    mov x20, x9
7:  cbz x20, 90f
    cbz x25, 8f
    cbz x21, 90f                    // dir_only && !is_dir -> unchanged
8:  // Check if pat contains '[', '\\', or '/'
    mov x9, #0
    mov x10, #0                     // has_bracket_or_bs
    mov x11, #0                     // has_slash
81: cmp x9, x20
    b.hs 82f
    ldrb w12, [x19, x9]
    cmp w12, #'['
    b.eq 811f
    cmp w12, #'\\'
    b.ne 812f
811: mov x10, #1
812: cmp w12, #'/'
    b.ne 813f
    mov x11, #1
813: add x9, x9, #1
    b 81b
82: // if is_dir && negated && has_bracket_or_bs -> return 0
    cbz x21, 83f
    cbz x24, 83f
    cbz x10, 83f
    mov x0, #0
    b 99f
83: cbnz x11, 90f                   // has_slash -> unchanged
    mov x0, x22
    bl doc_c_len
    mov x3, x0
    mov x2, x22
    mov x0, x19
    mov x1, x20
    bl doc_glob_match
    cbz x0, 90f
    eor x0, x24, #1                 // !negated
    b 99f
90: mov x0, x23
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// doc_gi_ignores(x0=contents_p, x1=contents_n, x2=is_dir, x3=probe_cstr) -> 1 or 0
doc_gi_ignores:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cur p
    mov x20, x1                     // rem
    mov x21, x2                     // is_dir
    mov x22, x3                     // probe
    mov x23, #0                     // ignored = false
1:  cbz x20, 8f
    mov x0, x19
    mov x1, x20
    bl SYM(k_line)
    mov x24, x0                     // line_len
    mov x0, x19
    mov x1, x24
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl doc_gi_apply_line
    mov x23, x0
    add x19, x19, x24
    sub x20, x20, x24
    cbz x20, 8f
    add x19, x19, #1
    sub x20, x20, #1
    b 1b
8:  mov x0, x23
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// FN(doc_inner_gitignore_missing)(x0=p, x1=n, x2=DVEC* out_strs)
// Evaluates all 15 canonical inner .gitignore probe groups and appends missing patterns to out_strs.
FN(doc_inner_gitignore_missing)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out DVEC*
    ADDR x22, doc_inner_gi_groups
1:  ldr x23, [x22, #0]              // pat_cstr
    cbz x23, 9f
    ldr x24, [x22, #8]              // is_dir
    mov x0, x19
    mov x1, x20
    mov x2, x24
    ldr x3, [x22, #16]
    bl doc_gi_ignores
    cbz x0, 5f
    ldr x3, [x22, #24]
    cbz x3, 6f
    mov x0, x19
    mov x1, x20
    mov x2, x24
    bl doc_gi_ignores
    cbz x0, 5f
    ldr x3, [x22, #32]
    cbz x3, 6f
    mov x0, x19
    mov x1, x20
    mov x2, x24
    bl doc_gi_ignores
    cbnz x0, 6f
5:  mov x0, x23
    bl doc_c_len
    mov x24, x0
    mov x0, x21
    mov x1, #16
    bl doc_vec_grow
    stp x23, x24, [x0]
6:  add x22, x22, #40
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_inner_gitignore_missing)

// doc_check_inner_gitignore_present(x0=const PREP* prep, x1=DVEC* checks)
// Runs all 15 probe groups from inner_gitignore_missing.
doc_check_inner_gitignore_present:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] path STR, [sp, #80..95] bytes STR, [sp, #96..119] missing DVEC
    // [sp, #120..143] SBUF, [sp, #144..159] msg STR, [sp, #160..175] rem STR, [sp, #176..191] det STR
    // [sp, #192..207] joined STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_dot_gitignore
    add x2, sp, #64
    bl doc_join_c
    ldr x0, [sp, #64]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 10f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 20f

    ldr x0, [sp, #64]
    add x1, sp, #80
    bl doc_read_file
    tbnz x0, #63, 80f
    ldp x0, x1, [sp, #80]
    bl SYM(k_utf8)
    cbz x0, 80f

    // Evaluate all 15 probe groups from doc_inner_gi_groups (each: pat_cstr, is_dir, probe1, probe2, probe3; 40B)
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    ADDR x21, doc_inner_gi_groups
30: ldr x22, [x21, #0]              // pat_cstr
    cbz x22, 40f
    ldr x23, [x21, #8]              // is_dir
    // Probe 1
    ldp x0, x1, [sp, #80]
    mov x2, x23
    ldr x3, [x21, #16]
    bl doc_gi_ignores
    cbz x0, 35f
    // Probe 2 (optional)
    ldr x3, [x21, #24]
    cbz x3, 36f
    ldp x0, x1, [sp, #80]
    mov x2, x23
    bl doc_gi_ignores
    cbz x0, 35f
    // Probe 3 (optional)
    ldr x3, [x21, #32]
    cbz x3, 36f
    ldp x0, x1, [sp, #80]
    mov x2, x23
    bl doc_gi_ignores
    cbnz x0, 36f
35: // Missing pattern -> push to missing DVEC
    mov x0, x22
    bl doc_c_len
    mov x24, x0
    add x0, sp, #96
    mov x1, #16
    bl doc_vec_grow
    stp x22, x24, [x0]
36: add x21, x21, #40
    b 30b

40: ldr x9, [sp, #104]
    cbz x9, 80f
    // Incomplete inner .gitignore
    add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ldp x1, x2, [sp, #96]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #120
    add x1, sp, #192
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, doc_s_igi_incomp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    add x1, sp, #144
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_j_igi_incomp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #120
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_igi_present
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 99f

10: // lstat failed: only warn on ENOENT
    cmn x0, #E_NOENT
    b.ne 80f
    ADDR x21, doc_s_igi_missing_msg
    ADDR x22, doc_s_j_kind_missing_exp
    ADDR x23, doc_s_igi_rem_create1
    ADDR x24, doc_s_igi_rem_create2
    b 25f

20: // Symlink
    ADDR x21, doc_s_igi_symlink_msg
    ADDR x22, doc_s_j_kind_symlink_exp
    ADDR x23, doc_s_igi_rem_repl1
    ADDR x24, doc_s_igi_rem_repl2

25: // Shared builder for missing / symlink
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov x1, x21
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #144
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #120
    mov x1, x23
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, doc_s_igi_all_joined
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    mov x1, x22
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, doc_s_igi_all_json
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, doc_s_j_remediation
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_igi_present
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_igi_present
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_is_orphan_tmp_name(x0=p, x1=n) -> 1 if ends with ".tmp" or contains ".tmp." with all-digit tail after last '.'
doc_is_orphan_tmp_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, doc_s_dot_tmp
    bl doc_ends_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_dot_tmp_dot
    bl doc_contains_c
    cbz x0, 9f
    // Find last '.'
    mov x9, x20
1:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.ne 1b
    add x9, x9, #1
    cmp x9, x20
    b.hs 9f
2:  cmp x9, x20
    b.hs 8f
    ldrb w10, [x19, x9]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 9f
    add x9, x9, #1
    b 2b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_check_orphan_tmp_files(x0=const PREP* prep, x1=DVEC* checks)
doc_check_orphan_tmp_files:
    sub sp, sp, #(208 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] entries DVEC, [sp, #72..95] orphans DVEC, [sp, #96..111] path STR
    // [sp, #112..135] SBUF, [sp, #136..151] msg STR, [sp, #152..167] det STR
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    stp xzr, xzr, [sp, #72]
    str xzr, [sp, #88]
    ldr x0, [x19, #PR_BD_P]
    add x1, sp, #48
    bl doc_list_dir
    tbnz x0, #63, 80f
    ldr x21, [sp, #48]
    ldr x22, [sp, #56]
1:  cbz x22, 10f
    ldp x0, x1, [x21]
    bl SYM(k_utf8)
    cbz x0, 2f
    ldp x0, x1, [x21]
    bl doc_is_orphan_tmp_name
    cbz x0, 2f
    ldp x0, x1, [x19, #PR_BD_P]
    ldp x2, x3, [x21]
    add x4, sp, #96
    bl doc_join_path
    ldr x0, [sp, #96]
    add x1, sp, #208
    bl doc_lstat
    tbnz x0, #63, 2f
    add x9, sp, #208
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 2f
    mov x0, x9
    ldr x1, [x19, #PR_NOW_SEC]
    ldr x2, [x19, #PR_NOW_NS]
    mov x3, #ORPHAN_TMP_AGE_SECS
    bl doc_age_gt_from_stat
    cbz x0, 2f
    add x0, sp, #72
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x21]
    stp x9, x10, [x0]
2:  add x21, x21, #16
    sub x22, x22, #1
    b 1b

10: ldr x22, [sp, #80]
    cbz x22, 80f
    ldr x0, [sp, #72]
    mov x1, x22
    bl SYM(strs_sort)

    add x0, sp, #112
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #112
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #112
    ADDR x1, doc_s_tmp_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x19, #PR_BD_P]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    add x1, sp, #136
    bl doc_sb_to_str

    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, doc_s_j_files
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #112
    ADDR x1, doc_s_j_tmp_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #152
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_tmp_orphan
    mov x2, #1
    add x3, sp, #136
    add x4, sp, #152
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_tmp_orphan
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(208 + STAT_STRUCT)
    ret

// doc_is_valid_backup_name(x0=p, x1=n) -> 1 if matches history::parse_backup_name, else 0
// Format: <stem(>=1B)>.YYYYMMDD_HHMMSS[_nanos(1..9d)][.digits(>=1d)].jsonl
doc_is_valid_backup_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cmp x1, #22                     // min: "a.20260101_000000.jsonl" (23B) -> check >= 7 + ".jsonl"
    b.lo 9f
    mov x19, x0
    mov x20, x1
    ADDR x2, doc_s_dot_jsonl
    bl doc_ends_with_c
    cbz x0, 9f
    sub x20, x20, #6                // base len without ".jsonl"
    // Scan dot at index 1..base_len-15
    mov x9, #1
1:  add x10, x9, #16                // need '.' + 15 chars
    cmp x10, x20
    b.hi 9f
    ldrb w11, [x19, x9]
    cmp w11, #'.'
    b.ne 19f
    // Test rest = x19 + x9 + 1, rest_len = x20 - (x9 + 1)
    add x11, x19, x9
    add x11, x11, #1                // rest_p
    sub x12, x20, x9
    sub x12, x12, #1                // rest_n (>= 15)
    // Check 8 digits, '_', 6 digits
    mov x13, #0
11: cmp x13, #8
    b.hs 12f
    ldrb w14, [x11, x13]
    sub w14, w14, #'0'
    cmp w14, #9
    b.hi 19f
    add x13, x13, #1
    b 11b
12: ldrb w14, [x11, #8]
    cmp w14, #'_'
    b.ne 19f
    mov x13, #9
13: cmp x13, #15
    b.hs 14f
    ldrb w14, [x11, x13]
    sub w14, w14, #'0'
    cmp w14, #9
    b.hi 19f
    add x13, x13, #1
    b 13b
14: // Check tail from offset 15: optional _digits(1..9) then optional .digits(>=1)
    add x13, x11, #15               // tail_p
    sub x14, x12, #15               // tail_n
    cbz x14, 16f
    ldrb w15, [x13]
    cmp w15, #'_'
    b.ne 15f
    add x13, x13, #1
    sub x14, x14, #1
    mov x15, #0                     // digit count
141: cmp x15, x14
    b.hs 142f
    ldrb w16, [x13, x15]
    sub w16, w16, #'0'
    cmp w16, #9
    b.hi 142f
    add x15, x15, #1
    b 141b
142: cbz x15, 19f
    cmp x15, #9
    b.hi 19f
    add x13, x13, x15
    sub x14, x14, x15
    cbz x14, 16f
15: // Must be '.' followed by >=1 all digits
    ldrb w15, [x13]
    cmp w15, #'.'
    b.ne 19f
    add x13, x13, #1
    sub x14, x14, #1
    cbz x14, 19f
    mov x15, #0
151: cmp x15, x14
    b.hs 16f
    ldrb w16, [x13, x15]
    sub w16, w16, #'0'
    cmp w16, #9
    b.hi 19f
    add x15, x15, #1
    b 151b

16: // Validate calendar date/clock: YYYY MM DD HH MM SS
    // year = [0..3], month = [4..5], day = [6..7], hour = [9..10], min = [11..12], sec = [13..14]
    ldrb w0, [x11, #0]
    ldrb w1, [x11, #1]
    ldrb w2, [x11, #2]
    ldrb w3, [x11, #3]
    sub w0, w0, #'0'
    sub w1, w1, #'0'
    sub w2, w2, #'0'
    sub w3, w3, #'0'
    mov w4, #10
    mul w0, w0, w4
    add w0, w0, w1
    mul w0, w0, w4
    add w0, w0, w2
    mul w0, w0, w4
    add w0, w0, w3                  // year
    ldrb w1, [x11, #4]
    ldrb w2, [x11, #5]
    sub w1, w1, #'0'
    sub w2, w2, #'0'
    mul w1, w1, w4
    add w1, w1, w2                  // month
    cmp w1, #1
    b.lo 19f
    cmp w1, #12
    b.hi 19f
    ldrb w2, [x11, #6]
    ldrb w3, [x11, #7]
    sub w2, w2, #'0'
    sub w3, w3, #'0'
    mul w2, w2, w4
    add w2, w2, w3                  // day
    cmp w2, #1
    b.lo 19f
    // days_in_month(year=w0, month=w1) -> w5
    mov w5, #31
    cmp w1, #4
    b.eq 161f
    cmp w1, #6
    b.eq 161f
    cmp w1, #9
    b.eq 161f
    cmp w1, #11
    b.eq 161f
    cmp w1, #2
    b.ne 162f
    // Feb: leap iff (y%4==0 && (y%100!=0 || y%400==0))
    mov w5, #28
    tst w0, #3
    b.ne 162f
    mov w6, #100
    udiv w7, w0, w6
    msub w15, w7, w6, w0
    cbnz w15, 160f
    mov w6, #400
    udiv w7, w0, w6
    msub w15, w7, w6, w0
    cbnz w15, 162f
160: mov w5, #29
    b 162f
161: mov w5, #30
162: cmp w2, w5
    b.hi 19f
    // hour <= 23, min <= 59, sec <= 59
    ldrb w1, [x11, #9]
    ldrb w2, [x11, #10]
    sub w1, w1, #'0'
    sub w2, w2, #'0'
    mul w1, w1, w4
    add w1, w1, w2
    cmp w1, #23
    b.hi 19f
    ldrb w1, [x11, #11]
    ldrb w2, [x11, #12]
    sub w1, w1, #'0'
    sub w2, w2, #'0'
    mul w1, w1, w4
    add w1, w1, w2
    cmp w1, #59
    b.hi 19f
    ldrb w1, [x11, #13]
    ldrb w2, [x11, #14]
    sub w1, w1, #'0'
    sub w2, w2, #'0'
    mul w1, w1, w4
    add w1, w1, w2
    cmp w1, #59
    b.hi 19f
    mov x0, #1
    b 10f
19: add x9, x9, #1
    b 1b
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_check_br_history_size(x0=const PREP* prep, x1=DVEC* checks) -> 0 or NOT_MINE
doc_check_br_history_size:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] hdir STR, [sp, #80..103] entries DVEC, [sp, #104..119] cpath STR
    // [sp, #120..143] SBUF, [sp, #144..159] err STR, [sp, #160..175] msg STR, [sp, #176..191] det STR
    // [sp, #192..207] os_err STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_br_history
    add x2, sp, #64
    bl doc_join_c
    ldr x0, [sp, #64]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 10f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 11f
    cmp w10, #S_IFDIR
    b.ne 12f
    // List entries
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl doc_list_dir
    tbnz x0, #63, 13f
    ldr x21, [sp, #80]
    ldr x22, [sp, #88]
    mov x23, #0                     // count
1:  cbz x22, 2f
    ldp x0, x1, [x21]
    bl SYM(k_utf8)
    cbz x0, 19f
    ldp x0, x1, [x21]
    bl doc_is_valid_backup_name
    cbz x0, 19f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x21]
    add x4, sp, #104
    bl doc_join_path
    ldr x0, [sp, #104]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 19f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 19f
    add x23, x23, #1
19: add x21, x21, #16
    sub x22, x22, #1
    b 1b

2:  cmp x23, #BR_HISTORY_SNAPSHOT_THRESHOLD
    b.ls 80f
    // Warn oversized history
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, doc_s_hist_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, doc_s_hist_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_j_hist_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_j_snap_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, doc_s_j_hist_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_hist_size
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 81f

10: cmn x0, #E_NOENT
    b.eq 80f
13: // I/O error
    add x1, sp, #192
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_io_err_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    add x1, sp, #144
    bl doc_sb_to_str
    b 15f

11: ADDR x21, doc_s_hist_err_symlink
    b 14f
12: ADDR x21, doc_s_hist_err_notdir
14: add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_hist_err_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov x1, x21
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #144
    bl doc_sb_to_str

15: // Emit warn with err STR in [sp, #144]
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_hist_inspect_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_j_hist_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_j_error
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_j_hist_err_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_hist_size
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 81f

80: mov x0, x20
    ADDR x1, doc_chk_hist_size
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
81: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_is_offending_root_gi_line(x0=p, x1=n) -> 1 or 0
doc_is_offending_root_gi_line:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    add x2, sp, #48
    bl doc_trim_ascii
    ldp x19, x20, [sp, #48]
    ADDR x21, doc_offending_root_gi_lines
1:  ldr x2, [x21], #8
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl doc_str_eq_c
    cbnz x0, 8f
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_check_root_gitignore(x0=const PREP* prep, x1=DVEC* checks) -> 0 or NOT_MINE
doc_check_root_gitignore:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] parent STR, [sp, #80..95] gi STR, [sp, #96..111] bytes STR
    // [sp, #112..135] offending DVEC, [sp, #136..159] SBUF
    // [sp, #160..175] msg STR, [sp, #176..191] det STR, [sp, #192..207] os_err/joined STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    add x1, sp, #64
    bl doc_parent_dir
    cbz x0, 81f
    add x0, sp, #64
    ADDR x1, doc_s_dot_gitignore
    add x2, sp, #80
    bl doc_join_c
    ldr x0, [sp, #80]
    add x1, sp, #240
    bl doc_lstat
    tbnz x0, #63, 10f
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 11f
    cmp w10, #S_IFREG
    b.ne 12f
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 13f
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, 14f

    // Collect offending lines
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    ldp x21, x22, [sp, #96]
1:  cbz x22, 2f
    mov x0, x21
    mov x1, x22
    bl SYM(k_line)
    mov x23, x0                     // line_len
    // Strip trailing '\r'
    mov x9, x23
    cbz x9, 110f
    sub x10, x9, #1
    ldrb w11, [x21, x10]
    cmp w11, #13
    b.ne 110f
    mov x9, x10
110: mov x0, x21
    mov x1, x9
    str x9, [sp, #208]
    bl doc_is_offending_root_gi_line
    cbz x0, 111f
    add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    ldr x9, [sp, #208]
    stp x21, x9, [x0]
111: add x21, x21, x23
    sub x22, x22, x23
    cbz x22, 2f
    add x21, x21, #1
    sub x22, x22, #1
    b 1b

2:  ldr x9, [sp, #120]
    cbz x9, 80f
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ldp x1, x2, [sp, #112]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #136
    add x1, sp, #192
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_rgi_off_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_gi_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_off_pats
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #136
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_gi_beads_inner
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 81f

10: cmn x0, #E_NOENT
    b.eq 81f                        // missing root .gitignore -> do NOT push check at all!
13: add x1, sp, #192
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #136
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_rgi_io_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str
    b 15f
14: // non-UTF-8 -> Rust read_to_string gives "stream did not contain valid UTF-8"
    add x0, sp, #136
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_rgi_utf8_err
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str
    b 15f

11: ADDR x21, doc_s_rgi_symlink
    b 141f
12: ADDR x21, doc_s_rgi_notreg
141: add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, x21
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str

15: add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_gi_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    add x1, sp, #176
    bl doc_sb_to_str
    mov x0, x20
    ADDR x1, doc_chk_gi_beads_inner
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 81f

80: mov x0, x20
    ADDR x1, doc_chk_gi_beads_inner
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
81: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_check_routes_jsonl(x0=const PREP* prep, x1=DVEC* checks, x2=DVEC* out_routes, x3=uint64_t* out_has_valid) -> 0 or NOT_MINE
doc_check_routes_jsonl:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] path STR, [sp, #112..127] body STR, [sp, #128..143] trimmed STR
    // [sp, #144..167] JSONV (24B), [sp, #168..199] JSONV_ERR (32B)
    // [sp, #200..223] malformed DVEC, [sp, #224..247] reasons DVEC (per line)
    // [sp, #248..271] SBUF, [sp, #272..287] msg STR, [sp, #288..303] det STR
    // [sp, #304..311] valid_count
    mov x19, x0                     // prep
    mov x20, x1                     // checks
    mov x21, x2                     // out_routes DVEC*
    mov x22, x3                     // out_has_valid*
    str xzr, [x22]
    str xzr, [sp, #304]
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]

    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_routes_jsonl
    add x2, sp, #96
    bl doc_join_c
    ldr x0, [sp, #96]
    bl doc_stat_is_file
    cbnz x0, 1f
    mov x0, x20
    ADDR x1, doc_chk_routes_jsonl
    mov x2, #0
    ADDR x3, doc_s_no_routes_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 80f

1:  ldr x0, [sp, #96]
    add x1, sp, #112
    bl doc_read_file
    tbnz x0, #63, 97f
    ldp x0, x1, [sp, #112]
    bl SYM(k_utf8)
    cbz x0, 97f

    stp xzr, xzr, [sp, #200]
    str xzr, [sp, #216]
    ldp x23, x24, [sp, #112]        // cur, rem
    mov x25, #0                     // line_no
2:  cbz x24, 20f
    add x25, x25, #1
    mov x0, x23
    mov x1, x24
    bl SYM(k_line)
    mov x26, x0                     // line_len
    mov x0, x23
    mov x1, x26
    add x2, sp, #128
    bl doc_trim_ascii
    add x23, x23, x26
    sub x24, x24, x26
    cbz x24, 21f
    add x23, x23, #1
    sub x24, x24, #1
21: ldp x0, x1, [sp, #128]
    cbz x1, 2b
    ldrb w9, [x0]
    cmp w9, #'#'
    b.eq 2b

    // Strict JSON parse
    add x2, sp, #144
    add x3, sp, #168
    bl SYM(jsonv_parse)
    cbnz x0, 97f

    // Reset per-line reasons
    stp xzr, xzr, [sp, #224]
    str xzr, [sp, #240]
    mov x27, #0                     // pfx_p
    mov x28, #0                     // path_p (store lengths in stack/regs via JV ptr)

    ldr x9, [sp, #(144 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 97f                        // non-object fails serde RouteEntry in routes.targets -> NOT_MINE

    // Check "prefix": must be string (missing or non-string fails serde RouteEntry -> NOT_MINE)
    add x0, sp, #144
    ADDR x1, doc_s_prefix
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 97f
    ldr x10, [x0, #JV_KIND]
    cmp x10, #JV_STR
    b.ne 97f
    mov x27, x0                     // JSONV* for prefix (even if empty)
    ldr x10, [x0, #JV_B]
    cbnz x10, 5f
    ADDR x9, doc_s_rt_empty_pfx
    mov x0, x9
    bl doc_c_len
    str x9, [sp, #272]
    str x0, [sp, #280]
    add x0, sp, #224
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x0]

5:  // Check "path": must be string (missing or non-string fails serde RouteEntry -> NOT_MINE)
    add x0, sp, #144
    ADDR x1, doc_s_path
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, 97f
    ldr x10, [x0, #JV_KIND]
    cmp x10, #JV_STR
    b.ne 97f
    mov x28, x0                     // JSONV* for path (even if empty)
    ldr x10, [x0, #JV_B]
    cbnz x10, 12f
    ADDR x9, doc_s_rt_empty_path
    mov x0, x9
    bl doc_c_len
    str x9, [sp, #272]
    str x0, [sp, #280]
    add x0, sp, #224
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x0]

12: // Always push RouteEntry for routes.targets (serde RouteEntry accepts empty strings)
    mov x0, x21
    mov x1, #RE_SIZE
    bl doc_vec_grow
    ldp x9, x10, [x27, #JV_A]
    stp x9, x10, [x0, #RE_PFX_P]
    ldp x9, x10, [x28, #JV_A]
    stp x9, x10, [x0, #RE_PATH_P]

    ldr x9, [sp, #232]              // reasons.len
    cbnz x9, 14f
    ldr x10, [sp, #304]
    add x10, x10, #1
    str x10, [sp, #304]
    b 2b

14: // Malformed line object
    add x0, sp, #248
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #248
    ldp x1, x2, [sp, #224]
    ADDR x3, doc_s_semi_sp
    bl SYM(doc_sb_join)
    add x0, sp, #248
    add x1, sp, #272
    bl doc_sb_to_str

    add x0, sp, #248
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #248
    ADDR x1, doc_s_j_obj_line
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    ADDR x1, doc_s_j_reason
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    ldp x1, x2, [sp, #272]
    bl SYM(doc_sb_jstr)
    add x0, sp, #248
    ADDR x1, doc_s_j_reasons
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #248
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #200
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #248
    bl doc_sb_to_str
    b 2b

20: mov x9, #1
    str x9, [x22]                   // every non-ignorable line deserialized cleanly as RouteEntry
    ldr x23, [sp, #208]             // malformed.len
    ldr x24, [sp, #304]             // valid_count
    cbnz x23, 25f
    // All clean!
    add x0, sp, #248
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #248
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    ADDR x1, doc_s_rt_clean_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    add x1, sp, #272
    bl doc_sb_to_str

    add x0, sp, #248
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #248
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
    add x0, sp, #248
    ADDR x1, doc_s_j_valid_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    add x1, sp, #288
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_routes_jsonl
    mov x2, #0
    add x3, sp, #272
    add x4, sp, #288
    bl SYM(doc_push_check_fid)
    b 80f

25: // Warn malformed routes
    add x0, sp, #248
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #248
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    ADDR x1, doc_s_rt_bad_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    ADDR x1, doc_s_rt_bad_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    add x1, sp, #272
    bl doc_sb_to_str

    add x0, sp, #248
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #248
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
    add x0, sp, #248
    ADDR x1, doc_s_j_valid_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #248
    ADDR x1, doc_s_j_malformed
    bl SYM(doc_sb_put_c)
    add x0, sp, #248
    ldp x1, x2, [sp, #200]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #248
    add x1, sp, #288
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_routes_jsonl
    mov x2, #1
    add x3, sp, #272
    add x4, sp, #288
    bl SYM(doc_push_check_fid)

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// doc_is_quiet_level(x0=p, x1=n) -> 1 if "off", "error", or "warn"
doc_is_quiet_level:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, doc_s_off
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_error
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_warn
    bl doc_str_eq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// doc_rust_log_seg_reason(x0=seg_p, x1=seg_n) -> reason_cstr or 0
doc_rust_log_seg_reason:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] trimmed STR, [sp, #64..79] level STR
    add x2, sp, #48
    bl doc_trim_ascii
    ldp x19, x20, [sp, #48]
    cbz x20, 9f
    // Find last '='
    mov x9, x19
    mov x10, x20
    mov x21, #0                     // has_eq
    mov x11, #0
1:  cmp x11, x20
    b.hs 2f
    ldrb w12, [x19, x11]
    cmp w12, #'='
    b.ne 11f
    mov x21, #1
    add x9, x19, x11
    add x9, x9, #1
    sub x10, x20, x11
    sub x10, x10, #1
11: add x11, x11, #1
    b 1b
2:  mov x0, x9
    mov x1, x10
    add x2, sp, #64
    bl doc_trim_ascii
    ldp x0, x1, [sp, #64]
    bl doc_is_quiet_level
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    ADDR x2, doc_s_info
    bl doc_str_eq_c
    ADDR x9, doc_s_rl_dir_info
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    ADDR x2, doc_s_debug
    bl doc_str_eq_c
    ADDR x9, doc_s_rl_dir_debug
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    ADDR x2, doc_s_trace
    bl doc_str_eq_c
    ADDR x9, doc_s_rl_dir_trace
    cbnz x0, 8f
    ADDR x9, doc_s_rl_dir_target
    cbz x21, 8f
    ADDR x9, doc_s_rl_dir_unclass
8:  mov x0, x9
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// doc_check_rust_log(x0=DVEC* checks)
doc_check_rust_log:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] lower STR, [sp, #80..95] norm STR
    // [sp, #96..119] SBUF, [sp, #120..135] msg STR, [sp, #136..151] det STR
    mov x19, x0                     // checks
    bl SYM(log_given)
    ADDR x0, doc_env_rust_log
    bl SYM(env_find)
    bl SYM(log_hidden)
    cbnz x0, 1f
    // Unset
    mov x0, x19
    ADDR x1, doc_chk_rust_log
    mov x2, #0
    ADDR x3, doc_s_rl_unset_msg
    ADDR x4, doc_s_rl_unset_det
    bl doc_push_check_fid_c
    b 99f

1:  mov x20, x0                     // raw cstr
    bl doc_c_len
    mov x21, x0                     // raw_n
    mov x0, x20
    mov x1, x21
    add x2, sp, #64
    bl doc_lower_copy
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl doc_trim_ascii
    ldp x22, x23, [sp, #80]         // norm_p, norm_n
    mov x24, #0                     // reason_cstr
    cbz x23, 20f
    mov x0, x22
    mov x1, x23
    bl doc_is_quiet_level
    cbnz x0, 20f
    mov x0, x22
    mov x1, x23
    ADDR x2, doc_s_info
    bl doc_str_eq_c
    ADDR x24, doc_s_rl_bare_info
    cbnz x0, 20f
    mov x0, x22
    mov x1, x23
    ADDR x2, doc_s_debug
    bl doc_str_eq_c
    ADDR x24, doc_s_rl_bare_debug
    cbnz x0, 20f
    mov x0, x22
    mov x1, x23
    ADDR x2, doc_s_trace
    bl doc_str_eq_c
    ADDR x24, doc_s_rl_bare_trace
    cbnz x0, 20f

    // Walk comma-separated segments
    mov x24, #0
10: mov x9, #0
11: cmp x9, x23
    b.hs 12f
    ldrb w10, [x22, x9]
    cmp w10, #','
    b.eq 12f
    add x9, x9, #1
    b 11b
12: str x9, [sp, #152]
    mov x0, x22
    mov x1, x9
    bl doc_rust_log_seg_reason
    cbnz x0, 15f
    ldr x9, [sp, #152]
    cmp x9, x23
    b.hs 20f
    add x9, x9, #1
    add x22, x22, x9
    sub x23, x23, x9
    b 10b
15: mov x24, x0

20: cbnz x24, 30f
    // Quiet
    add x0, sp, #96
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_env_rust_log
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, doc_s_rl_quiet_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #120
    bl doc_sb_to_str

    add x0, sp, #96
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_rust_log
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    add x1, sp, #136
    bl doc_sb_to_str

    mov x0, x19
    ADDR x1, doc_chk_rust_log
    mov x2, #0
    add x3, sp, #120
    add x4, sp, #136
    bl SYM(doc_push_check_fid)
    b 99f

30: // Noisy warning
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_env_rust_log
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, doc_s_rl_warn_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #120
    bl doc_sb_to_str

    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_rust_log
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_j_reason
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #96
    ADDR x1, doc_s_j_rl_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #136
    bl doc_sb_to_str

    mov x0, x19
    ADDR x1, doc_chk_rust_log
    mov x2, #1
    add x3, sp, #120
    add x4, sp, #136
    bl SYM(doc_push_check_fid)

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ============================================================================
// SECTION 4A: Late Group Checks (permissions, config, policy, metadata, version, write_lock, routes.targets, startup_cache)
// ============================================================================

// doc_check_permissions_beads_dir(x0=const PREP* prep, x1=DVEC* checks)
doc_check_permissions_beads_dir:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] ro_paths DVEC, [sp, #88..111] ro_objs DVEC
    // [sp, #112..127] child STR, [sp, #128..151] SBUF
    // [sp, #152..167] mo STR, [sp, #168..183] fix STR, [sp, #184..199] msg STR, [sp, #200..215] det STR
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    stp xzr, xzr, [sp, #88]
    str xzr, [sp, #104]

    ldr x0, [x19, #PR_BD_P]
    add x1, sp, #240
    bl SYM(sys_stat)
    tbz x0, #63, 1f
    // Not stat-able
    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ldp x1, x2, [x19, #PR_BD_P]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, doc_s_pbd_unstat
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #184
    bl doc_sb_to_str
    mov x0, x20
    ADDR x1, doc_chk_perm_beads_dir
    mov x2, #0
    add x3, sp, #184
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 99f

1:  add x9, sp, #240
    DOC_LOAD_MODE w21, x9
    and w21, w21, #0777
    tst w21, #0200
    b.ne 2f
    // beads_dir readonly
    add x0, x19, #PR_BD_P
    mov w1, w21
    ADDR x2, doc_s_directory
    add x3, sp, #64
    add x4, sp, #88
    bl doc_push_ro_entry

2:  // Check issues.jsonl and beads.db
    ADDR x22, doc_pbd_children
3:  ldr x23, [x22], #8
    cbz x23, 10f
    add x0, x19, #PR_BD_P
    mov x1, x23
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    add x1, sp, #240
    bl SYM(sys_stat)
    tbnz x0, #63, 3b
    add x9, sp, #240
    DOC_LOAD_MODE w21, x9
    and w21, w21, #0777
    tst w21, #0200
    b.ne 3b
    add x0, sp, #112
    mov w1, w21
    ADDR x2, doc_s_file
    add x3, sp, #64
    add x4, sp, #88
    bl doc_push_ro_entry
    b 3b

10: ldr x24, [sp, #96]              // ro_objs.len
#ifndef OS_WIN
    cbnz x24, 20f
#endif
    // OK
    add x0, sp, #128
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_beads_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x19, #PR_BD_P]
    bl SYM(doc_sb_jstr)
#ifdef OS_WIN
    add x0, sp, #128
    ADDR x1, doc_s_j_windows
    bl SYM(doc_sb_put_c)
#endif
    add x0, sp, #128
    add x1, sp, #200
    bl doc_sb_to_str
    ADDR x9, doc_s_pbd_ok_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #184]
    mov x0, x20
    ADDR x1, doc_chk_perm_beads_dir
    mov x2, #0
    add x3, sp, #184
    add x4, sp, #200
    bl SYM(doc_push_check_fid)
    b 99f

20: // Warn
    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ldp x1, x2, [sp, #64]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #128
    add x1, sp, #168                // joined ro_paths
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #128
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #128
    ADDR x1, doc_s_pbd_warn1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, doc_s_pbd_warn2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #184
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_beads_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x19, #PR_BD_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_ro_paths
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #128
    add x1, sp, #200
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_perm_beads_dir
    mov x2, #1
    add x3, sp, #184
    add x4, sp, #200
    bl SYM(doc_push_check_fid)

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_push_ro_entry(x0=const STR* path, w1=mode_0777, x2=kind_cstr, x3=DVEC* ro_paths, x4=DVEC* ro_objs)
doc_push_ro_entry:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87] SBUF, [sp, #88..103] mo STR, [sp, #104..119] fix STR
    mov x19, x0                     // path STR*
    mov w20, w1                     // mode
    mov x21, x2                     // kind_cstr
    mov x22, x3                     // ro_paths
    mov x23, x4                     // ro_objs

    mov x0, x22
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x19]
    stp x9, x10, [x0]

    add x0, sp, #64
    mov x1, #16
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov w1, w20
    mov x2, #3
    bl SYM(doc_sb_octal)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_chmod_uw
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_obj_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_mode_octal
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_kind
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #64
    mov w1, #'}'
    bl SYM(doc_sb_byte)

    mov x0, x23
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #64
    bl doc_sb_to_str

    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- config.yaml & config.unknown_keys ----

// doc_replace_byte_copy(x0=p, x1=n, w2=from, w3=to, x4=STR* out)
doc_replace_byte_copy:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov w21, w2
    mov w22, w3
    mov x23, x4
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x19, x10]
    cmp w11, w21
    csel w11, w22, w11, eq
    strb w11, [x9, x10]
    add x10, x10, #1
    b 1b
2:  strb wzr, [x9, x20]
    stp x9, x20, [x23]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_is_known_config_key(x0=p, x1=n) -> 1 or 0
doc_is_known_config_key:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] trim STR, [sp, #64..79] lower STR, [sp, #80..95] under STR, [sp, #96..111] hyph STR
    add x2, sp, #48
    bl doc_trim_ascii
    ldp x0, x1, [sp, #48]
    cbz x1, 9f
    add x2, sp, #64
    bl doc_lower_copy
    ldp x0, x1, [sp, #64]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #80
    bl doc_replace_byte_copy
    ldp x0, x1, [sp, #64]
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #96
    bl doc_replace_byte_copy

    // Prefix checks
    ldp x0, x1, [sp, #80]
    ADDR x2, doc_s_ck_ext_u
    bl doc_starts_with_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #96]
    ADDR x2, doc_s_ck_ext_h
    bl doc_starts_with_c
    cbnz x0, 8f
    ADDR x21, doc_ck_prefixes
1:  ldr x22, [x21], #8
    cbz x22, 2f
    ldp x0, x1, [sp, #96]
    mov x2, x22
    bl doc_starts_with_c
    cbnz x0, 8f
    b 1b

2:  // Exact table checks (against lower, under, hyph)
    ADDR x21, doc_ck_exact_tbl
3:  ldr x22, [x21], #8
    cbz x22, 9f
    ldp x0, x1, [sp, #64]
    mov x2, x22
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #80]
    mov x2, x22
    bl doc_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #96]
    mov x2, x22
    bl doc_str_eq_c
    cbnz x0, 8f
    b 3b

8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// doc_nearest_config_keys(x0=key_p, x1=key_n, x2=DVEC* out_strs): appends up to 3 nearest KNOWN_KEYS STRs
doc_nearest_config_keys:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] trim, [sp, #112..127] lower, [sp, #128..143] norm
    // [sp, #144..167] tokens DVEC, [sp, #168..191] scored DVEC of {u64 score, const char* spec} (16B)
    mov x19, x2                     // out_strs DVEC*
    add x2, sp, #96
    bl doc_trim_ascii
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl doc_lower_copy
    ldp x0, x1, [sp, #112]
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #128
    bl doc_replace_byte_copy

    // Tokenize on '.', '_', ' ' keeping tokens len >= 2
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    ldp x20, x21, [sp, #128]        // p, n
    mov x22, #0                     // i
    mov x23, #0                     // tok_start
1:  cmp x22, x21
    b.hs 2f
    ldrb w9, [x20, x22]
    cmp w9, #'.'
    b.eq 11f
    cmp w9, #'_'
    b.eq 11f
    cmp w9, #' '
    b.eq 11f
    add x22, x22, #1
    b 1b
11: sub x24, x22, x23
    cmp x24, #2
    b.lo 12f
    add x0, sp, #144
    mov x1, #16
    bl doc_vec_grow
    add x9, x20, x23
    stp x9, x24, [x0]
12: add x22, x22, #1
    mov x23, x22
    b 1b
2:  sub x24, x22, x23
    cmp x24, #2
    b.lo 3f
    add x0, sp, #144
    mov x1, #16
    bl doc_vec_grow
    add x9, x20, x23
    stp x9, x24, [x0]

3:  // Score each spec in doc_known_keys_16
    stp xzr, xzr, [sp, #168]
    str xzr, [sp, #184]
    ADDR x20, doc_known_keys_16
4:  ldr x21, [x20], #8              // spec cstr
    cbz x21, 10f
    mov x0, x21
    bl doc_c_len
    mov x22, x0                     // spec_n
    ldr x23, [sp, #144]             // toks
    ldr x24, [sp, #152]             // ntoks
    mov x25, #0                     // score
5:  cbz x24, 6f
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [x23]
    bl doc_contains
    add x25, x25, x0
    add x23, x23, #16
    sub x24, x24, #1
    b 5b
6:  cbz x25, 4b
    add x0, sp, #168
    mov x1, #16
    bl doc_vec_grow
    stp x25, x21, [x0]
    b 4b

10: // Insertion sort scored by (score desc, spec asc)
    ldr x20, [sp, #168]
    ldr x21, [sp, #176]
    mov x22, #1
11: cmp x22, x21
    b.hs 20f
    mov x23, x22
12: cbz x23, 15f
    sub x24, x23, #1
    add x25, x20, x24, lsl #4
    add x26, x20, x23, lsl #4
    ldp x9, x27, [x25]              // s1, k1
    ldp x10, x28, [x26]             // s2, k2
    cmp x10, x9
    b.hi 14f                        // s2 > s1 -> swap
    b.lo 15f                        // s2 < s1 -> stop
    // Tie-break: k2 < k1 lexicographically
    mov x0, x27
    bl doc_c_len
    stp x27, x0, [sp, #192]
    mov x0, x28
    bl doc_c_len
    stp x28, x0, [sp, #208]
    add x0, sp, #208
    add x1, sp, #192
    bl SYM(k_compare)
    tbz x0, #63, 15f                // k2 >= k1 -> stop
14: // Swap [x24] and [x23]
    add x25, x20, x24, lsl #4
    add x26, x20, x23, lsl #4
    ldp x9, x10, [x25]
    ldp x11, x12, [x26]
    stp x11, x12, [x25]
    stp x9, x10, [x26]
    mov x23, x24
    b 12b
15: add x22, x22, #1
    b 11b

20: // Take up to 3
    ldr x20, [sp, #168]
    ldr x21, [sp, #176]
    cmp x21, #3
    mov x9, #3
    csel x21, x9, x21, hi
21: cbz x21, 99f
    ldr x22, [x20, #8]              // spec cstr
    mov x0, x22
    bl doc_c_len
    mov x23, x0
    mov x0, x19
    mov x1, #16
    bl doc_vec_grow
    stp x22, x23, [x0]
    add x20, x20, #16
    sub x21, x21, #1
    b 21b

99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// doc_check_config_yaml_and_unknown(x0=const PREP* prep, x1=DVEC* checks) -> 0 or NOT_MINE
doc_check_config_yaml_and_unknown:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] path STR, [sp, #80..95] bytes STR, [sp, #96..127] YAML_NODE
    // [sp, #128..151] kvs DVEC, [sp, #152..175] unk_names DVEC, [sp, #176..199] unk_objs DVEC
    // [sp, #200..223] near DVEC, [sp, #224..247] SBUF, [sp, #248..263] msg STR, [sp, #264..279] det STR
    // [sp, #280..295] joined STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_config_yaml
    add x2, sp, #64
    bl doc_join_c
    ldr x0, [sp, #64]
    bl doc_stat_is_file
    cbnz x0, 1f
    // Absent
    mov x0, x20
    ADDR x1, doc_chk_config_yaml
    mov x2, #0
    ADDR x3, doc_s_cfg_absent_msg
    mov x4, #0
    bl doc_push_check_fid_c
    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 80f

1:  ldr x0, [sp, #64]
    add x1, sp, #80
    bl doc_read_file
    tbnz x0, #63, 97f
    ldp x0, x1, [sp, #80]
    cbz x1, 11f
    bl SYM(k_utf8)
    cbnz x0, 11f
    mov x0, x20
    ADDR x1, doc_chk_config_yaml
    ADDR x2, doc_br_noread1
    add x3, sp, #64
    bl doc_push_not_utf8
    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 80f
11: ldp x0, x1, [sp, #80]
    bl doc_is_blank
    cbz x0, 2f
    // Blank config.yaml
    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, doc_s_j_bytes_0
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #264
    bl doc_sb_to_str
    ADDR x9, doc_s_cfg_empty_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #248]
    mov x0, x20
    ADDR x1, doc_chk_config_yaml
    mov x2, #0
    add x3, sp, #248
    add x4, sp, #264
    bl SYM(doc_push_check_fid)
    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 80f

2:  ldp x0, x1, [sp, #80]
    mov x2, #0
    add x3, sp, #96
    add x4, sp, #280
    bl SYM(yaml_value)
    cbz x0, 21f
    tbnz x0, #63, 97f
    mov x0, x20
    ADDR x1, doc_broken_config
    add x2, sp, #64
    add x3, sp, #280
    bl doc_push_broken
    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 80f
21: // Emit ok for config.yaml
    add x0, sp, #224
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_cfg_clean1
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldr x1, [sp, #88]
    bl SYM(doc_sb_u64)
    add x0, sp, #224
    ADDR x1, doc_s_bytes_paren
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #248
    bl doc_sb_to_str

    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, doc_s_j_bytes
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldr x1, [sp, #88]
    bl SYM(doc_sb_u64)
    add x0, sp, #224
    add x1, sp, #264
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_config_yaml
    mov x2, #0
    add x3, sp, #248
    add x4, sp, #264
    bl SYM(doc_push_check_fid)

    // Collect flattened leaf keys & check unknown
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    stp xzr, xzr, [sp, #152]
    str xzr, [sp, #168]
    stp xzr, xzr, [sp, #176]
    str xzr, [sp, #192]
    add x0, sp, #96
    ADDR x1, doc_s_empty
    mov x2, #0
    add x3, sp, #128
    mov x4, #1
    bl doc_yaml_collect_kvs_rec

    ldr x21, [sp, #128]
    ldr x22, [sp, #136]
3:  cbz x22, 10f
    ldp x0, x1, [x21, #DKV_KEY_P]
    bl doc_is_known_config_key
    cbnz x0, 4f
    // Unknown key!
    add x0, sp, #152
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x21, #DKV_KEY_P]
    stp x9, x10, [x0]

    stp xzr, xzr, [sp, #200]
    str xzr, [sp, #216]
    ldp x0, x1, [x21, #DKV_KEY_P]
    add x2, sp, #200
    bl doc_nearest_config_keys

    add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_j_obj_key
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [x21, #DKV_KEY_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, doc_s_j_nearest
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #200]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #224
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #176
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #224
    bl doc_sb_to_str
4:  add x21, x21, #DKV_SIZE
    sub x22, x22, #1
    b 3b

10: ldr x23, [sp, #184]             // unk_objs.len
    cbnz x23, 12f
    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 80f

12: add x0, sp, #224
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ldp x1, x2, [sp, #152]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #224
    add x1, sp, #280
    bl doc_sb_to_str

    add x0, sp, #224
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_cfg_unk_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #224
    ADDR x1, doc_s_cfg_unk_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #280]
    bl SYM(doc_sb_put)
    add x0, sp, #224
    ADDR x1, doc_s_cfg_unk_msg3
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    add x1, sp, #248
    bl doc_sb_to_str

    add x0, sp, #224
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #224
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #224
    ADDR x1, doc_s_j_unk_keys
    bl SYM(doc_sb_put_c)
    add x0, sp, #224
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #224
    add x1, sp, #264
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_cfg_unk
    mov x2, #1
    add x3, sp, #248
    add x4, sp, #264
    bl SYM(doc_push_check_fid)

80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// ---- policy.unknown_keys (full tree walk matching close_policy.rs) ----

// doc_check_policy_unknown_keys(x0=const PREP* prep, x1=DVEC* checks) -> 0 or NOT_MINE
doc_check_policy_unknown_keys:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] path STR, [sp, #64..79] bytes STR, [sp, #80..111] YAML_NODE
    // [sp, #112..135] unk DVEC, [sp, #136..159] SBUF, [sp, #160..175] msg STR
    // [sp, #176..191] det STR, [sp, #192..207] joined STR
    mov x19, x0
    mov x20, x1
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_policy_yaml
    add x2, sp, #48
    bl doc_join_c
    ldr x0, [sp, #48]
    bl doc_stat_is_file
    cbz x0, 81f                     // absent -> do NOT push check!
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl doc_read_file
    tbnz x0, #63, 97f
    ldp x0, x1, [sp, #64]
    bl doc_is_blank
    cbnz x0, 80f

    ldp x0, x1, [sp, #64]
    add x2, sp, #112
    bl SYM(policy_unknown)
    tbnz x0, #63, 97f
    cbnz x0, 81f                    // not YAML: left to the commands that load it
    ldr x21, [sp, #120]
    cbz x21, 80f

    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ldp x1, x2, [sp, #112]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #136
    add x1, sp, #192
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_pol_unk1
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #136
    ADDR x1, doc_s_pol_unk2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_pol_unk3
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #160
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_unk_keys
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #136
    add x1, sp, #176
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_pol_unk
    mov x2, #1
    add x3, sp, #160
    add x4, sp, #176
    bl SYM(doc_push_check_fid)
    b 81f

80: mov x0, x20
    ADDR x1, doc_chk_pol_unk
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
81: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// What metadata.json says for jsonl_export: STR, or 0
BSS_SYM(g_doc_meta_jl, 16, 3)

// ---- metadata.json check ----

// doc_check_metadata_json(x0=const PREP* prep, x1=DVEC* checks)
doc_check_metadata_json:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] mpath STR, [sp, #64..79] target STR
    // [sp, #80..103] drift_fields DVEC, [sp, #104..127] drift_objs DVEC
    // [sp, #128..151] SBUF, [sp, #152..167] msg STR, [sp, #168..183] det STR
    // [sp, #184..199] joined STR, [sp, #200..215] fix STR
    mov x19, x0                     // prep
    mov x20, x1                     // checks
    ldr x21, [x19, #PR_META]        // META_INFO*
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_metadata_json
    add x2, sp, #48
    bl doc_join_c

    ldr x9, [x21, #MI_PRESENT]
    cbnz x9, 1f
    mov x0, x20
    ADDR x1, doc_chk_metadata_json
    mov x2, #0
    ADDR x3, doc_s_meta_absent_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 99f

1:  stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    stp xzr, xzr, [sp, #104]
    str xzr, [sp, #120]

    // Check database field target
    ldp x2, x3, [x21, #MI_DB_P]
    cbz x2, 2f
    ldp x0, x1, [x19, #PR_BD_P]
    add x4, sp, #64
    bl doc_join_path
    ldr x0, [sp, #64]
    bl doc_stat_exists
    cbnz x0, 2f
    // Drift on database
    add x0, sp, #80
    mov x1, #16
    bl doc_vec_grow
    ADDR x9, doc_s_database
    mov x10, #8
    stp x9, x10, [x0]
    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_drift_db
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [x21, #MI_DB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_exp_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_tgt_missing
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #128
    bl doc_sb_to_str

2:  // Check jsonl_export field target
    ADDR x9, SYM(g_doc_meta_jl)
    ldp x2, x3, [x9]
    cbz x2, 3f
    ldp x0, x1, [x19, #PR_BD_P]
    add x4, sp, #64
    bl doc_join_path
    ldr x0, [sp, #64]
    bl doc_stat_exists
    cbnz x0, 3f
    add x0, sp, #80
    mov x1, #16
    bl doc_vec_grow
    ADDR x9, doc_s_jsonl_export
    mov x10, #12
    stp x9, x10, [x0]
    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_drift_jl
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ADDR x9, SYM(g_doc_meta_jl)
    ldp x1, x2, [x9]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_exp_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_tgt_missing
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #128
    bl doc_sb_to_str

3:  ldr x22, [sp, #112]             // drift_objs.len
    cbnz x22, 10f
    // Clean
    add x0, sp, #128
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_meta_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldr x1, [x21, #MI_BYTES]
    bl SYM(doc_sb_u64)
    add x0, sp, #128
    ADDR x1, doc_s_meta_ok2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #152
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_bytes
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldr x1, [x21, #MI_BYTES]
    bl SYM(doc_sb_u64)
    add x0, sp, #128
    ADDR x1, doc_s_j_database
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x21, #MI_DB_P]
    cbnz x1, 31f
    add x0, sp, #128
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)
    b 32f
31: add x0, sp, #128
    bl SYM(doc_sb_jstr)
32: add x0, sp, #128
    ADDR x1, doc_s_j_jsonl_export
    bl SYM(doc_sb_put_c)
    ADDR x9, SYM(g_doc_meta_jl)
    ldp x1, x2, [x9]
    cbnz x1, 33f
    add x0, sp, #128
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)
    b 34f
33: add x0, sp, #128
    bl SYM(doc_sb_jstr)
34: add x0, sp, #128
    add x1, sp, #168
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_metadata_json
    mov x2, #0
    add x3, sp, #152
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 99f

10: // Drift warning
    add x0, sp, #128
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ldp x1, x2, [sp, #80]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #128
    add x1, sp, #184
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_meta_drift1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #128
    ADDR x1, doc_s_meta_drift2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #184]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, doc_s_meta_drift3
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #152
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_meta_fix1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, doc_s_meta_fix2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #200
    bl doc_sb_to_str

    add x0, sp, #128
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    ADDR x1, doc_s_j_drift
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #128
    ADDR x1, doc_s_j_rec_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #200]
    bl SYM(doc_sb_jstr)
    add x0, sp, #128
    add x1, sp, #168
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_metadata_json
    mov x2, #1
    add x3, sp, #152
    add x4, sp, #168
    bl SYM(doc_push_check_fid)

99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// ---- binary_version check ----

// doc_parse_cargo_field(x0=body_p, x1=body_n, x2=field_cstr, x3=STR* out) -> 1 if found, 0 else
doc_parse_cargo_field:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95] trimmed STR, [sp, #96..111] val STR
    mov x19, x0                     // p
    mov x20, x1                     // rem
    mov x21, x2                     // field_cstr
    mov x22, x3                     // out
    mov x0, x21
    bl doc_c_len
    mov x23, x0                     // field_n
    mov x24, #0                     // in_pkg

1:  cbz x20, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(k_line)
    mov x25, x0
    mov x0, x19
    mov x1, x25
    add x2, sp, #80
    bl doc_trim_ascii
    add x19, x19, x25
    sub x20, x20, x25
    cbz x20, 11f
    add x19, x19, #1
    sub x20, x20, #1
11: ldp x0, x1, [sp, #80]
    cbz x1, 1b
    ldrb w9, [x0]
    cmp w9, #'#'
    b.eq 1b
    cmp w9, #'['
    b.ne 2f
    // Section header
    add x0, x0, #1
    sub x1, x1, #1
    cbz x1, 12f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    cmp w10, #']'
    b.ne 12f
    mov x1, x9
12: add x2, sp, #96
    bl doc_trim_ascii
    ldp x0, x1, [sp, #96]
    ADDR x2, doc_s_package
    bl doc_str_eq_c
    mov x24, x0
    b 1b

2:  cbz x24, 1b
    // Check prefix == field_cstr
    mov x2, x21
    mov x3, x23
    bl doc_starts_with
    cbz x0, 1b
    ldp x0, x1, [sp, #80]
    add x0, x0, x23
    sub x1, x1, x23
    add x2, sp, #96
    bl doc_trim_ascii
    ldp x0, x1, [sp, #96]
    cbz x1, 1b
    ldrb w9, [x0]
    cmp w9, #'='
    b.ne 1b
    add x0, x0, #1
    sub x1, x1, #1
    // Cut at '#' if present
    mov x9, #0
3:  cmp x9, x1
    b.hs 4f
    ldrb w10, [x0, x9]
    cmp w10, #'#'
    b.eq 31f
    add x9, x9, #1
    b 3b
31: mov x1, x9
4:  add x2, sp, #96
    bl doc_trim_ascii
    ldp x0, x1, [sp, #96]
    cmp x1, #2
    b.lo 1b
    ldrb w9, [x0]
    sub x10, x1, #1
    ldrb w11, [x0, x10]
    cmp w9, #'"'
    b.eq 5f
    cmp w9, #'\''
    b.ne 1b
5:  cmp w9, w11
    b.ne 1b
    add x0, x0, #1
    sub x1, x1, #2
    stp x0, x1, [x22]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// doc_parse_semver3(x0=p, x1=n, x2=uint64_t out[3]) -> 1 ok, 0 err
doc_parse_semver3:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    // Cut at '+' or '-'
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    cmp w10, #'+'
    b.eq 11f
    cmp w10, #'-'
    b.eq 11f
    add x9, x9, #1
    b 1b
11: mov x20, x9
2:  // Find first '.'
    mov x9, #0
21: cmp x9, x20
    b.hs 9f
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.eq 22f
    add x9, x9, #1
    b 21b
22: mov x0, x19
    mov x1, x9
    mov x2, x21
    str x9, [sp, #48]
    bl doc_parse_u64_ascii
    cbz x0, 9f
    ldr x9, [sp, #48]
    add x9, x9, #1
    add x19, x19, x9
    sub x20, x20, x9
    // Find second '.'
    mov x9, #0
31: cmp x9, x20
    b.hs 9f
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.eq 32f
    add x9, x9, #1
    b 31b
32: mov x0, x19
    mov x1, x9
    add x2, x21, #8
    str x9, [sp, #48]
    bl doc_parse_u64_ascii
    cbz x0, 9f
    ldr x9, [sp, #48]
    add x9, x9, #1
    add x19, x19, x9
    sub x20, x20, x9
    mov x0, x19
    mov x1, x20
    add x2, x21, #16
    bl doc_parse_u64_ascii
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_check_binary_version(x0=const PREP* prep, x1=DVEC* checks)
doc_check_binary_version:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] cur STR, [sp, #64..79] next STR, [sp, #80..95] cargo STR
    // [sp, #96..111] body STR, [sp, #112..127] val STR, [sp, #128..151] semver[3]
    // [sp, #152..175] SBUF, [sp, #176..191] msg STR, [sp, #192..207] det STR, [sp, #208..223] fix STR
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // found_root = 0
    add x0, x19, #PR_BD_P
    add x1, sp, #48
    bl doc_parent_dir
    cbz x0, 10f
    mov x22, #0                     // depth
1:  cmp x22, #32
    b.hs 10f
    add x0, sp, #48
    ADDR x1, doc_s_cargo_toml
    add x2, sp, #80
    bl doc_join_c
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 2f
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, 2f
    ldp x0, x1, [sp, #96]
    ADDR x2, doc_s_name
    add x3, sp, #112
    bl doc_parse_cargo_field
    cbz x0, 2f
    ldp x0, x1, [sp, #112]
    ADDR x2, doc_s_beads_rust
    bl doc_str_eq_c
    mov x21, x0
    b 10f                           // break once any Cargo.toml with [package] name is found
2:  add x0, sp, #48
    add x1, sp, #64
    bl doc_parent_dir
    cbz x0, 10f
    ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #48]
    add x22, x22, #1
    b 1b

10: cbnz x21, 20f
    mov x0, x20
    ADDR x1, doc_chk_bin_ver
    mov x2, #0
    ADDR x3, doc_s_bv_notin_msg
    ADDR x4, doc_s_bv_notin_det
    bl doc_push_check_fid_c
    b 99f

20: // Found beads_rust Cargo.toml at [sp, #80], body already in [sp, #96]
    ldp x0, x1, [sp, #96]
    ADDR x2, doc_s_version
    add x3, sp, #112
    bl doc_parse_cargo_field
    cbnz x0, 22f
    // No readable version
    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_bv_nover1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_bv_nover2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str

    add x0, sp, #152
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_bv_cargo
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    add x1, sp, #192
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_bin_ver
    mov x2, #0
    add x3, sp, #176
    add x4, sp, #192
    bl SYM(doc_push_check_fid)
    b 99f

22: ldp x0, x1, [sp, #112]
    add x2, sp, #128
    bl doc_parse_semver3
    cbnz x0, 24f
    // Unparseable semver
    add x0, sp, #152
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_bv_badsv1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_bv_badsv2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str
    mov x0, x20
    ADDR x1, doc_chk_bin_ver
    mov x2, #0
    add x3, sp, #176
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 99f

24: // Compare (maj, min, pat) > (0, 7, 6)
    ldr x9, [sp, #128]              // maj
    ldr x10, [sp, #136]             // min
    ldr x11, [sp, #144]             // pat
    cbnz x9, 30f
    cmp x10, #7
    b.hi 30f
    b.lo 25f
    cmp x11, #6
    b.hi 30f

25: // Matches or ahead
    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_bv_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    mov w1, #')'
    bl SYM(doc_sb_byte)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str

    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_bv_tree
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_cargo_toml
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    add x1, sp, #192
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_bin_ver
    mov x2, #0
    add x3, sp, #176
    add x4, sp, #192
    bl SYM(doc_push_check_fid)
    b 99f

30: // Newer tree version -> warn
    add x0, sp, #152
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_bv_warn1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_bv_warn2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_bv_warn3
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str

    add x0, sp, #152
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_bv_fix1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, doc_s_bv_fix2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #208
    bl doc_sb_to_str

    add x0, sp, #152
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_bv_tree
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_cargo_toml
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_repo_root
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_rec_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    add x1, sp, #192
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_bin_ver
    mov x2, #1
    add x3, sp, #176
    add x4, sp, #192
    bl SYM(doc_push_check_fid)

99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// ---- write_lock check ----

// doc_stale_lock_threshold() -> u64 (default 300; parses BR_DOCTOR_STALE_LOCK_THRESHOLD_SECS with optional '+')
doc_stale_lock_threshold:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x0, doc_env_stale_lock
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl doc_c_len
    cbz x0, 9f
    ldrb w9, [x19]
    cmp w9, #'+'
    b.ne 1f
    add x19, x19, #1
    sub x0, x0, #1
    cbz x0, 9f
1:  mov x1, x0
    mov x0, x19
    add x2, sp, #32
    bl doc_parse_u64_ascii
    cbz x0, 9f
    ldr x0, [sp, #32]
    b 10f
9:  mov x0, #DEFAULT_STALE_LOCK_SECS
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_check_orphaned_write_lock(x0=const PREP* prep, x1=DVEC* checks)
// Note: when !no_db, br holds .write.lock during checks (and created it if absent -> age 0s).
// We defer creation until after all checks pass (0 touches on NOT_MINE), so simulate age=0 / held accurately here.
doc_check_orphaned_write_lock:
    sub sp, sp, #(240 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] lp STR, [sp, #80..103] SBUF, [sp, #104..119] msg STR, [sp, #120..135] det STR
    // [sp, #136..151] DATE (16B), [sp, #152..167] mtime_str STR
    mov x19, x0                     // prep
    mov x20, x1                     // checks
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_write_lock
    add x2, sp, #64
    bl doc_join_c

    bl doc_stale_lock_threshold
    mov x21, x0                     // threshold

    ldr x0, [sp, #64]
    add x1, sp, #240
    bl doc_lstat
    tbz x0, #63, 10f

    // .write.lock doesn't exist yet on disk
    ldr x9, [x19, #PR_WLOCK_HELD]
    cbnz x9, 5f
    // --no-db (or collect_only) and absent
    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #0
    ADDR x3, doc_s_wl_absent_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 99f

5:  // !no_db: br created .write.lock at startup (real wall-clock mtime).
    // Without --now, prep.now >= wall-clock -> age_secs = 0.
    // With --now, compare prep.now against real sys_clock() (matches br's mtime_in_future on past --now!).
    mov w0, #OPT_NOW
    bl SYM(line_global)
    cbnz x0, 51f
    mov x22, #0
    cmp x22, x21
    b.lo 30f
    b 40f
51: add x0, sp, #136
    bl SYM(sys_clock)
    ldp x9, x10, [sp, #136]
    add x11, sp, #240
    str x9, [x11, #STAT_MTIME_OFF]
    str x10, [x11, #(STAT_MTIME_OFF + 8)]
    mov x0, x11
    ldr x1, [x19, #PR_NOW_SEC]
    ldr x2, [x19, #PR_NOW_NS]
    bl doc_age_secs_from_stat
    cmn x0, #1
    b.eq 22f
    mov x22, x0
    cmp x22, x21
    b.lo 30f
    b 40f                           // threshold == 0 or past wall-clock -> held by live process (this doctor)

10: // .write.lock exists on disk
    add x9, sp, #240
    DOC_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 20f
    // Non-regular node -> error
    ADDR x23, doc_s_kind_unknown
    cmp w11, #S_IFLNK
    b.ne 11f
    ADDR x23, doc_s_symlink
    b 14f
11: cmp w11, #S_IFDIR
    b.ne 12f
    ADDR x23, doc_s_directory
    b 14f
12: cmp w11, #S_IFIFO
    b.ne 14f
    ADDR x23, doc_s_fifo
14: add x0, sp, #80
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_wl_nonreg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x23
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ADDR x1, doc_s_wl_nonreg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_nonreg
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x23
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #2
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

20: // Regular file: check mtime
    add x9, sp, #240
    ldr x23, [x9, #STAT_MTIME_OFF]  // m_sec
    tbnz x23, #63, 21f
    mov x0, x9
    ldr x1, [x19, #PR_NOW_SEC]
    ldr x2, [x19, #PR_NOW_NS]
    bl doc_age_secs_from_stat
    cmn x0, #1
    b.eq 22f                        // mtime in future!
    mov x22, x0                     // age_secs
    cmp x22, x21
    b.lo 30f
    // age_secs >= threshold: if this doctor holds lock -> would_block_live_holder!
    ldr x9, [x19, #PR_WLOCK_HELD]
    cbnz x9, 40f
    // --no-db (or collect_only): actually probe O_RDWR + flock(LOCK_EX|LOCK_NB)
    ldr x0, [sp, #64]
    NUMBER w1, O_RDWR
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 45f               // probe open failed -> warn stale_mtime!
    mov x24, x0
    NUMBER w1, (LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    mov x9, x0
    mov x0, x24
    str x9, [sp, #168]
    bl SYM(sys_close)
    ldr x9, [sp, #168]
    tbnz x9, #63, 40f               // would block -> live holder!
    // Acquired free!
    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_wl_free1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_wl_free2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_age_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_free
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #0
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

21: // Unreadable mtime (before epoch)
    add x0, sp, #80
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str
    ADDR x9, doc_s_wl_unreadable_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #104]
    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #0
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

22: // mtime in future -> warn
    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_future
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str
    ADDR x9, doc_s_wl_future_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #104]
    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #1
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

30: // age_secs < threshold -> ok
    add x0, sp, #80
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_wl_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_wl_ok2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_wl_ok3
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_age_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_thresh_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_persist
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #0
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

40: // Held by live process -> ok
    add x0, sp, #80
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_age_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_live
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str
    ADDR x9, doc_s_wl_live_msg
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #104]
    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #0
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

45: // Probe open failed -> warn stale_mtime
    // Format mtime RFC3339 (UTC seconds -> YYYY-MM-DDTHH:MM:SSZ) via date_format_chrono? Wait: date_format_chrono uses +00:00, out_date uses Z!
    // Let's format UTC seconds directly via doc_fmt_utc_z(x23, &mtime_str)
    mov x0, x23
    add x1, sp, #152
    bl doc_fmt_utc_z

    add x0, sp, #80
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_wl_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_wl_stale1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_wl_stale2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #104
    bl doc_sb_to_str

    add x0, sp, #80
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_mtime
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [sp, #152]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, doc_s_j_age_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_thresh_secs
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, doc_s_j_wl_stale_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_write_lock
    mov x2, #1
    add x3, sp, #104
    add x4, sp, #120
    bl SYM(doc_push_check_fid)

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(240 + STAT_STRUCT)
    ret

// doc_fmt_utc_z(x0=unix_sec, x1=STR* out): formats YYYY-MM-DDTHH:MM:SSZ into arena (Civil from days, Howard Hinnant)
doc_fmt_utc_z:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0                      // buf
    // days = sec / 86400, rem = sec % 86400
    NUMBER w10, 86400
    udiv x11, x19, x10              // z (days since 1970-01-01)
    msub x12, x11, x10, x19         // sod
    mov x10, #3600
    udiv x13, x12, x10              // hour
    msub x12, x13, x10, x12
    mov x10, #60
    udiv x14, x12, x10              // min
    msub x15, x14, x10, x12         // sec

    // Civil date from days z:
    NUMBER w10, 719468
    add x11, x11, x10               // z += 719468
    NUMBER w10, 146097
    udiv x0, x11, x10               // era
    msub x1, x0, x10, x11           // doe [0..146096]
    // yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365
    mov x2, #1460
    udiv x3, x1, x2
    sub x4, x1, x3
    NUMBER w2, 36524
    udiv x3, x1, x2
    add x4, x4, x3
    NUMBER w2, 146096
    udiv x3, x1, x2
    sub x4, x4, x3
    mov x2, #365
    udiv x5, x4, x2                 // yoe [0..399]
    mov x2, #400
    mul x6, x0, x2
    add x6, x6, x5                  // y
    // doy = doe - (365*yoe + yoe/4 - yoe/100)
    mov x2, #365
    mul x3, x5, x2
    lsr x4, x5, #2
    add x3, x3, x4
    mov x2, #100
    udiv x4, x5, x2
    sub x3, x3, x4
    sub x7, x1, x3                  // doy [0..365]
    // mp = (5*doy + 2) / 153
    mov x2, #5
    mul x3, x7, x2
    add x3, x3, #2
    mov x2, #153
    udiv x16, x3, x2                // mp [0..11]
    // d = doy - (153*mp + 2)/5 + 1
    mul x3, x16, x2
    add x3, x3, #2
    mov x2, #5
    udiv x3, x3, x2
    sub x3, x7, x3
    add x3, x3, #1                  // day [1..31]
    // m = mp < 10 ? mp + 3 : mp - 9
    cmp x16, #10
    add x4, x16, #3
    sub x5, x16, #9
    csel x4, x4, x5, lo             // month [1..12]
    // y += (m <= 2)
    cmp x4, #2
    cinc x6, x6, ls                 // year

    // Write YYYY-MM-DDTHH:MM:SSZ into [x9]
    mov x2, #10
    mov x5, x6
    udiv x7, x5, x2
    msub x10, x7, x2, x5
    add w10, w10, #'0'
    strb w10, [x9, #3]
    mov x5, x7
    udiv x7, x5, x2
    msub x10, x7, x2, x5
    add w10, w10, #'0'
    strb w10, [x9, #2]
    mov x5, x7
    udiv x7, x5, x2
    msub x10, x7, x2, x5
    add w10, w10, #'0'
    strb w10, [x9, #1]
    add w7, w7, #'0'
    strb w7, [x9, #0]
    mov w10, #'-'
    strb w10, [x9, #4]
    udiv x7, x4, x2
    msub x10, x7, x2, x4
    add w7, w7, #'0'
    add w10, w10, #'0'
    strb w7, [x9, #5]
    strb w10, [x9, #6]
    mov w10, #'-'
    strb w10, [x9, #7]
    udiv x7, x3, x2
    msub x10, x7, x2, x3
    add w7, w7, #'0'
    add w10, w10, #'0'
    strb w7, [x9, #8]
    strb w10, [x9, #9]
    mov w10, #'T'
    strb w10, [x9, #10]
    udiv x7, x13, x2
    msub x10, x7, x2, x13
    add w7, w7, #'0'
    add w10, w10, #'0'
    strb w7, [x9, #11]
    strb w10, [x9, #12]
    mov w10, #':'
    strb w10, [x9, #13]
    udiv x7, x14, x2
    msub x10, x7, x2, x14
    add w7, w7, #'0'
    add w10, w10, #'0'
    strb w7, [x9, #14]
    strb w10, [x9, #15]
    mov w10, #':'
    strb w10, [x9, #16]
    udiv x7, x15, x2
    msub x10, x7, x2, x15
    add w7, w7, #'0'
    add w10, w10, #'0'
    strb w7, [x9, #17]
    strb w10, [x9, #18]
    mov w10, #'Z'
    strb w10, [x9, #19]
    strb wzr, [x9, #20]
    mov x10, #20
    stp x9, x10, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- routes.targets check ----

// doc_is_dot_beads_name(x0=const STR* path) -> 1 if file_name == ".beads" or "_beads"
doc_is_dot_beads_name:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    bl doc_file_name
    cbz x0, 9f
    ldp x0, x1, [sp, #16]
    ADDR x2, doc_s_dot_beads
    bl doc_str_eq_c
    cbnz x0, 10f
    ldp x0, x1, [sp, #16]
    ADDR x2, doc_s_under_beads
    bl doc_str_eq_c
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #32
    ret

// doc_check_routes_targets(x0=const PREP* prep, x1=const DVEC* routes, x2=has_valid_routes, x3=DVEC* checks) -> 0 or NOT_MINE
doc_check_routes_targets:
    sub sp, sp, #336
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] rpath STR, [sp, #96..111] base STR, [sp, #112..127] full/target STR
    // [sp, #128..143] resolved STR, [sp, #144..159] trim/reason STR
    // [sp, #160..183] unresolved DVEC, [sp, #184..207] SBUF, [sp, #208..223] msg STR, [sp, #224..239] det STR
    // [sp, #240..255] cur STR, [sp, #256..271] tmp STR, [sp, #272..287] tmp2 STR
    mov x19, x0                     // prep
    mov x20, x1                     // routes DVEC*
    mov x21, x2                     // has_valid
    mov x22, x3                     // checks
    add x0, x19, #PR_BD_P
    ADDR x1, doc_s_routes_jsonl
    add x2, sp, #80
    bl doc_join_c

    // Compute project_root -> [sp, #96]
    add x0, x19, #PR_BD_P
    add x1, sp, #96
    bl doc_parent_dir
    cbnz x0, 2f
    ldp x9, x10, [x19, #PR_BD_P]
    stp x9, x10, [sp, #96]

2:  // Guard town routes: walk ancestors for mayor/town.json with distinct .beads/routes.jsonl -> NOT_MINE
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #240]
3:  add x0, sp, #240
    ADDR x1, doc_s_mayor_town
    add x2, sp, #256
    bl doc_join_c
    ldr x0, [sp, #256]
    bl doc_stat_is_file
    cbz x0, 4f
    add x0, sp, #240
    ADDR x1, doc_s_dot_beads
    add x2, sp, #256
    bl doc_join_c
    ldp x0, x1, [sp, #256]
    ldp x2, x3, [x19, #PR_BD_P]
    bl doc_str_eq
    cbnz x0, 5f                     // town_beads_dir == beads_dir -> stop search
    add x0, sp, #256
    ADDR x1, doc_s_routes_jsonl
    add x2, sp, #272
    bl doc_join_c
    ldr x0, [sp, #272]
    bl doc_stat_is_file
    cbnz x0, 97f                    // distinct town routes.jsonl present -> NOT_MINE
    b 5f
4:  add x0, sp, #240
    add x1, sp, #256
    bl doc_parent_dir
    cbz x0, 5f
    ldp x9, x10, [sp, #256]
    stp x9, x10, [sp, #240]
    b 3b

5:  cbnz x21, 10f
    // No valid routes: absent vs invalid
    ldr x0, [sp, #80]
    bl doc_stat_is_file
    cbnz x0, 97f                    // invalid routes.jsonl (already guarded, defensive NOT_MINE)
    mov x0, x22
    ADDR x1, doc_chk_routes_targets
    mov x2, #0
    ADDR x3, doc_s_rt_tgt_none_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 98f

10: // Have deserialized routes -> resolve each target
    stp xzr, xzr, [sp, #160]
    str xzr, [sp, #176]
    ldr x23, [x20, #DV_PTR]         // cur ROUTE_ENTRY*
    ldr x24, [x20, #DV_LEN]         // rem
    mov x25, #0                     // resolved_count
12: cbz x24, 30f
    ldp x0, x1, [x23, #RE_PATH_P]
    add x2, sp, #144
    bl doc_trim_ascii
    ldr x9, [sp, #152]
    cbnz x9, 13f
    // Empty route path
    add x0, sp, #184
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_file
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [x23, #RE_PFX_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [x23, #RE_PATH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_empty
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #184
    bl doc_sb_to_str
    b 29f

13: // Compute target path
    ldp x0, x1, [x23, #RE_PATH_P]
    ADDR x2, doc_s_dot
    bl doc_str_eq_c
    cbz x0, 14f
    add x0, sp, #96
    ADDR x1, doc_s_dot_beads
    add x2, sp, #112
    bl doc_join_c
    b 15f
14: ldp x0, x1, [sp, #96]
    ldp x2, x3, [x23, #RE_PATH_P]
    add x4, sp, #112
    bl doc_join_path
    add x0, sp, #112
    bl doc_is_dot_beads_name
    cbnz x0, 15f
    add x0, sp, #112
    ADDR x1, doc_s_dot_beads
    add x2, sp, #128
    bl doc_join_c
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #112]

15: // Canonicalize target if possible
    ldr x0, [sp, #112]
    add x1, sp, #128
    bl SYM(file_canon_dir)
    cbz x0, 16f
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #128]
16: ldr x0, [sp, #128]
    bl doc_stat_is_dir
    cbz x0, 17f
    // Guard redirect file inside target -> NOT_MINE (follow_redirects chain not ported)
    add x0, sp, #128
    ADDR x1, doc_s_redirect
    add x2, sp, #256
    bl doc_join_c
    ldr x0, [sp, #256]
    bl doc_stat_is_file
    cbnz x0, 97f
    add x0, sp, #128
    bl doc_is_dot_beads_name
    cbz x0, 18f
    add x25, x25, #1
    b 29f

17: ADDR x26, doc_s_rt_notfound
    b 19f
18: ADDR x26, doc_s_rt_mustbe
19: // reason = prefix + resolved
    add x0, sp, #184
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #184
    mov x1, x26
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #128]
    bl SYM(doc_sb_put)
    add x0, sp, #184
    add x1, sp, #144
    bl doc_sb_to_str

    add x0, sp, #184
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_file
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [x23, #RE_PFX_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [x23, #RE_PATH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_target
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_reason
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #160
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #184
    bl doc_sb_to_str

29: add x23, x23, #RE_SIZE
    sub x24, x24, #1
    b 12b

30: ldr x26, [sp, #168]             // unresolved.len
    cbnz x26, 35f
    // All resolved!
    add x0, sp, #184
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #184
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_rt_tgt_ok
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    add x1, sp, #208
    bl doc_sb_to_str

    add x0, sp, #184
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #184
    ADDR x1, doc_s_j_paths_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldr x1, [x20, #DV_LEN]
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_j_res_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    add x1, sp, #224
    bl doc_sb_to_str

    mov x0, x22
    ADDR x1, doc_chk_routes_targets
    mov x2, #0
    add x3, sp, #208
    add x4, sp, #224
    bl SYM(doc_push_check_fid)
    b 98f

35: // Unresolved warning
    add x0, sp, #184
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #184
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_rt_tgt_warn1
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_rt_tgt_warn2
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    add x1, sp, #208
    bl doc_sb_to_str

    add x0, sp, #184
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #184
    ADDR x1, doc_s_j_paths_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #184
    ADDR x1, doc_s_j_rt_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldr x1, [x20, #DV_LEN]
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_j_res_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #184
    ADDR x1, doc_s_j_unres_rts
    bl SYM(doc_sb_put_c)
    add x0, sp, #184
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #184
    add x1, sp, #224
    bl doc_sb_to_str

    mov x0, x22
    ADDR x1, doc_chk_routes_targets
    mov x2, #1
    add x3, sp, #208
    add x4, sp, #224
    bl SYM(doc_push_check_fid)

98: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #336
    ret

// ---- startup_cache.health check ----

// doc_startup_cache_dir(x0=STR* out)
doc_startup_cache_dir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] tmp STR
    mov x19, x0
    ADDR x0, doc_env_sc_dir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbz w9, 1f
    mov x20, x0
    bl doc_c_len
    stp x20, x0, [x19]
    b 9f
1:  ADDR x0, doc_env_xdg_cache
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbz w9, 2f
    mov x20, x0
    bl doc_c_len
    stp x20, x0, [sp, #32]
    add x0, sp, #32
    ADDR x1, doc_s_beads_startup
    mov x2, x19
    bl doc_join_c
    b 9f
2:  ADDR x0, doc_env_home
    bl SYM(env_find)
    cbz x0, 3f
    ldrb w9, [x0]
    cbz w9, 3f
    mov x20, x0
    bl doc_c_len
    stp x20, x0, [sp, #32]
    add x0, sp, #32
    ADDR x1, doc_s_dot_cache_beads
    mov x2, x19
    bl doc_join_c
    b 9f
3:  ADDR x0, doc_env_tmpdir
    bl SYM(env_find)
    cbz x0, 4f
    ldrb w9, [x0]
    cbz w9, 4f
    mov x20, x0
    bl doc_c_len
    stp x20, x0, [sp, #32]
    add x0, sp, #32
    ADDR x1, doc_s_beads_sc_tmp
    mov x2, x19
    bl doc_join_c
    b 9f
4:  ADDR x0, doc_s_tmp_beads_sc
    mov x20, x0
    bl doc_c_len
    stp x20, x0, [x19]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_check_startup_cache(x0=const PREP* prep, x1=DVEC* checks)
doc_check_startup_cache:
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] cache_dir STR, [sp, #80..95] cache_path STR, [sp, #96..111] body STR
    // [sp, #112..135] keys DVEC, [sp, #136..159] SBUF key_in/out
    // [sp, #160..191] sha256[32], [sp, #192..255] hex[64], [sp, #256..271] fname STR
    // [sp, #272..295] JSONV (24B), [sp, #296..327] JSONV_ERR (32B)
    // [sp, #328..343] msg STR, [sp, #344..359] det STR, [sp, #360..375] os_err STR
    mov x19, x0                     // prep
    mov x20, x1                     // checks

    add x0, sp, #64
    bl doc_startup_cache_dir

    // Build startup_cache_key buffer
    add x0, sp, #136
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_sc_key_v2
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [x19, #PR_BD_P]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    mov w1, #0
    bl SYM(doc_sb_byte)
    ldp x1, x2, [x19, #PR_DBOV_P]
    cbz x1, 1f
    add x0, sp, #136
    bl SYM(doc_sb_put)
1:  add x0, sp, #136
    mov w1, #0
    bl SYM(doc_sb_byte)

    // Collect fixed 8 env keys + any BD_* env keys from g_ctx.CTX_ENVP
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    ADDR x21, doc_sc_fixed_keys
2:  ldr x22, [x21], #8
    cbz x22, 3f
    mov x0, x22
    bl doc_c_len
    mov x23, x0
    add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    stp x22, x23, [x0]
    b 2b

3:  ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_ENVP]
4:  ldr x22, [x21], #8
    cbz x22, 5f
    ldrb w9, [x22]
    cmp w9, #'B'
    b.ne 4b
    ldrb w9, [x22, #1]
    cmp w9, #'D'
    b.ne 4b
    ldrb w9, [x22, #2]
    cmp w9, #'_'
    b.ne 4b
    // Find '='
    mov x23, #3
41: ldrb w9, [x22, x23]
    cbz w9, 4b
    cmp w9, #'='
    b.eq 42f
    add x23, x23, #1
    b 41b
42: add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    stp x22, x23, [x0]
    b 4b

5:  ldr x0, [sp, #112]
    ldr x1, [sp, #120]
    bl SYM(strs_sort)
    ldr x0, [sp, #112]
    ldr x1, [sp, #120]
    bl SYM(doc_dedup_strs)
    str x0, [sp, #120]

    // Append each KEY=VAL\0
    ldr x21, [sp, #112]
    ldr x22, [sp, #120]
6:  cbz x22, 7f
    add x0, sp, #136
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    mov w1, #'='
    bl SYM(doc_sb_byte)
    // Look up env var KEY= in g_ctx.CTX_ENVP
    ldp x0, x1, [x21]
    bl doc_env_find_len
    cbz x0, 61f
    mov x23, x0
    bl doc_c_len
    mov x2, x0
    mov x1, x23
    add x0, sp, #136
    bl SYM(doc_sb_put)
61: add x0, sp, #136
    mov w1, #0
    bl SYM(doc_sb_byte)
    add x21, x21, #16
    sub x22, x22, #1
    b 6b

7:  ldp x0, x1, [sp, #136]
    add x2, sp, #160
    bl SYM(sha256)
    add x0, sp, #160
    add x1, sp, #192
    bl SYM(hex32)

    // fname = "startup-" + hex[0..64] + ".json"
    add x0, sp, #136
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_startup_dash
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #192
    mov x2, #64
    bl SYM(doc_sb_put)
    add x0, sp, #136
    ADDR x1, doc_s_dot_json
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    add x1, sp, #256
    bl doc_sb_to_str

    ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #256]
    add x4, sp, #80
    bl doc_join_path

    ldr x0, [sp, #80]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 20f
    // Check UTF-8 & valid startup cache JSON
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, 21f
    ldp x0, x1, [sp, #96]
    add x2, sp, #272
    add x3, sp, #296
    bl SYM(jsonv_parse)
    cbnz x0, 25f
    ldr x9, [sp, #(272 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 25f
    ADDR x21, doc_sc_req_keys
10: ldr x22, [x21], #8
    cbz x22, 80f                    // all 6 required keys present -> healthy!
    mov x0, x22
    bl doc_c_len
    mov x2, x0
    mov x1, x22
    add x0, sp, #272
    bl SYM(jsonv_get)
    cbz x0, 25f
    b 10b

20: cmn x0, #E_NOENT
    b.eq 80f
    add x1, sp, #360
    bl SYM(error_os)
    cmn x0, #1
    b.ne 22f
21: ADDR x9, doc_s_utf8_err
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #360]
22: // Unreadable poisoned startup cache
    ADDR x21, doc_s_unreadable
    b 26f

25: // Parse error poisoned startup cache
    ADDR x9, doc_s_sc_inv_err
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #360]
    ADDR x21, doc_s_parse_error

26: // Emit warn with kind=x21, err=[sp, #360]
    add x0, sp, #136
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_sc_warn_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #136
    add x1, sp, #328
    bl doc_sb_to_str

    add x0, sp, #136
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ADDR x1, doc_s_j_sc_pois
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_kind
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov x1, x21
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #136
    ADDR x1, doc_s_j_error
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #360]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    ADDR x1, doc_s_j_sc_dir
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    add x0, sp, #136
    add x1, sp, #344
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_sc_health
    mov x2, #1
    add x3, sp, #328
    add x4, sp, #344
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_sc_health
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret

// doc_env_find_len(x0=key_p, x1=key_n) -> value cstr or 0
doc_env_find_len:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ENVP]
1:  ldr x10, [x9], #8
    cbz x10, 9f
    mov x11, #0
2:  cmp x11, x1
    b.hs 3f
    ldrb w12, [x0, x11]
    ldrb w13, [x10, x11]
    cmp w12, w13
    b.ne 1b
    add x11, x11, #1
    b 2b
3:  ldrb w13, [x10, x1]
    cmp w13, #'='
    b.ne 1b
    add x0, x10, x1
    add x0, x0, #1
    ret
9:  mov x0, #0
    ret

// ============================================================================
// SECTION 5: JSONL Checks, Dep Graph Audit, WAL, Recovery & Debris, Strict Policy
// ============================================================================

// doc_check_jsonl_world_writable(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_world_writable:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] SBUF, [sp, #72..87] mo STR, [sp, #88..103] msg STR
    // [sp, #104..119] rem STR, [sp, #120..135] det STR, [sp, #224..] stat
    mov x19, x0                     // jsonl_or_0
    mov x20, x1                     // checks
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #224
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #224
    DOC_LOAD_MODE w21, x9
    and w10, w21, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 80f
    tst w21, #0002
    b.eq 80f

    and w21, w21, #0777
    add x0, sp, #48
    mov x1, #16
    bl SYM(doc_sb_init)
    add x0, sp, #48
    mov w1, w21
    mov x2, #1
    bl SYM(doc_sb_octal)
    add x0, sp, #48
    add x1, sp, #72
    bl doc_sb_to_str

    // msg = "{p} is world-writable (mode {mo}); anyone could inject issues that `br sync` reimports"
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, doc_s_jww_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, doc_s_jww_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    add x1, sp, #88
    bl doc_sb_to_str

    // rem = "chmod o-w {p}"
    add x0, sp, #48
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, doc_s_chmod_ow
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    add x1, sp, #104
    bl doc_sb_to_str

    // det
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, doc_s_j_mode_octal
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #72]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, doc_s_j_remediation
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #104]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    add x1, sp, #120
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_perm_jww
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_perm_jww
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// doc_check_jsonl_crlf(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_crlf:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF, [sp, #88..103] msg STR, [sp, #104..119] det STR, [sp, #160..] stat
    mov x19, x0                     // jsonl_or_0
    mov x20, x1                     // checks
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #160
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #160
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x21, [x9, #STAT_SIZE_OFF]
    cbz x21, 80f
    mov x9, #CRLF_SCAN_PREFIX_BYTES
    cmp x21, x9
    csel x21, x9, x21, hi           // want = min(flen, 65536)

    ldr x0, [x19]
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 80f
    mov x22, x0                     // fd
    mov x0, x21
    bl SYM(arena_alloc)
    mov x23, x0                     // buf
    // Single read (matching Rust File::read(&mut buf) of <= 64KiB regular file)
    mov x0, x22
    mov x1, x23
    mov x2, x21
    bl SYM(sys_read)
    mov x24, x0                     // n
    mov x0, x22
    bl SYM(sys_close)
    tbnz x24, #63, 80f
    cmp x24, #2
    b.lo 80f

    // Scan buf[0..n) for \r\n
    sub x9, x24, #1
    mov x10, #0
1:  cmp x10, x9
    b.hs 80f
    ldrb w11, [x23, x10]
    cmp w11, #13
    b.ne 2f
    add x12, x10, #1
    ldrb w11, [x23, x12]
    cmp w11, #10
    b.eq 10f
2:  add x10, x10, #1
    b 1b

10: // Found CRLF!
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_crlf_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, doc_s_crlf_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_crlf_mid
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, doc_s_j_crlf_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_crlf
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #104
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_jsonl_crlf
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// doc_check_jsonl_bom(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_bom:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..55] head[8], [sp, #64..87] SBUF, [sp, #88..103] msg, [sp, #104..119] det, [sp, #160..] stat
    mov x19, x0
    mov x20, x1
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #160
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #160
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #3
    b.lo 80f
    ldr x0, [x19]
    add x1, sp, #48
    mov x2, #3
    bl SYM(doc_read_prefix)
    cbnz x0, 80f
    ldrb w9, [sp, #48]
    cmp w9, #0xef
    b.ne 80f
    ldrb w9, [sp, #49]
    cmp w9, #0xbb
    b.ne 80f
    ldrb w9, [sp, #50]
    cmp w9, #0xbf
    b.ne 80f

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_bom_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_bom_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_bom
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #104
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_jsonl_bom
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// doc_check_jsonl_eof_newline(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_eof_newline:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] last_byte, [sp, #64..87] SBUF, [sp, #88..103] msg, [sp, #104..119] det, [sp, #160..] stat
    mov x19, x0
    mov x20, x1
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #160
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #160
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x21, [x9, #STAT_SIZE_OFF]
    cbz x21, 80f

    ldr x0, [x19]
    NUMBER w1, O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 80f
    mov x22, x0
    add x1, sp, #48
    mov x2, #1
    sub x3, x21, #1
    bl SYM(sys_pread)
    mov x21, x0
    mov x0, x22
    bl SYM(sys_close)
    cmp x21, #1
    b.ne 80f
    ldrb w22, [sp, #48]
    cmp w22, #10
    b.eq 80f

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_eof_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_eof_mid
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov w1, w22
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, doc_s_j_eof_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_eof
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #104
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_jsonl_eof
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// doc_check_jsonl_size(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_size:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] SBUF, [sp, #72..87] msg, [sp, #88..103] det, [sp, #160..] stat
    mov x19, x0
    mov x20, x1
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #160
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #160
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x21, [x9, #STAT_SIZE_OFF]
    NUMBER w9, JSONL_OVERSIZED_BYTES
    cmp x21, x9
    b.ls 80f

    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    ADDR x1, doc_s_sp_is_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    lsr x1, x21, #20
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, doc_s_jsz_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    add x1, sp, #72
    bl doc_sb_to_str

    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, doc_s_j_size_bytes
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #48
    ADDR x1, doc_s_j_jsz_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    add x1, sp, #88
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_size
    mov x2, #1
    add x3, sp, #72
    add x4, sp, #88
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_jsonl_size
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// doc_check_jsonl_duplicate_ids(x0=const STR* jsonl_or_0, x1=DVEC* checks)
doc_check_jsonl_duplicate_ids:
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] file STR, [sp, #112..127] line STR, [sp, #128..151] all_ids DVEC
    // [sp, #152..175] dup_ids DVEC, [sp, #176..199] JSONV, [sp, #200..231] JSONV_ERR
    // [sp, #232..255] SBUF, [sp, #256..271] msg STR, [sp, #272..287] det STR
    // [sp, #368..] stat
    mov x19, x0
    mov x20, x1
    cbz x19, 80f
    ldr x0, [x19]
    cbz x0, 80f
    add x1, sp, #368
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #368
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 80f

    ldr x0, [x19]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 80f
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, 80f

    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #144]
    stp xzr, xzr, [sp, #152]
    str xzr, [sp, #168]

    ldp x21, x22, [sp, #96]         // cur, len
    add x22, x21, x22               // end
1:  cmp x21, x22
    b.hs 10f
    mov x0, x21
    sub x1, x22, x21
    bl SYM(k_line)
    mov x23, x0                     // raw_len
    add x24, x21, x23               // next
    cmp x24, x22
    b.hs 2f
    add x24, x24, #1
2:  // Strip trailing \r if any
    cbz x23, 9f
    sub x9, x23, #1
    ldrb w10, [x21, x9]
    cmp w10, #13
    b.ne 3f
    mov x23, x9
3:  mov x0, x21
    mov x1, x23
    add x2, sp, #112
    bl doc_trim_ascii
    ldp x0, x1, [sp, #112]
    cbz x1, 9f
    add x2, sp, #176
    add x3, sp, #200
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #(176 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 9f
    add x0, sp, #176
    ADDR x1, doc_s_id
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 9f
    ldp x25, x26, [x0, #JV_A]
    cbz x26, 9f
    add x0, sp, #128
    mov x1, #16
    bl doc_vec_grow
    stp x25, x26, [x0]
9:  mov x21, x24
    b 1b

10: // Sort all_ids and scan runs of length > 1
    ldp x21, x22, [sp, #128]        // ptr, count
    cmp x22, #2
    b.lo 80f
    mov x0, x21
    mov x1, x22
    bl SYM(doc_sort_strs)
    mov x23, #0                     // i
    mov x24, #0                     // total dup records
11: cmp x23, x22
    b.hs 20f
    add x25, x23, #1                // j
12: cmp x25, x22
    b.hs 13f
    add x9, x21, x23, lsl #4
    add x10, x21, x25, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x10]
    bl doc_str_eq
    cbz x0, 13f
    add x25, x25, #1
    b 12b
13: sub x26, x25, x23               // run len
    cmp x26, #1
    b.ls 14f
    add x24, x24, x26
    add x0, sp, #152
    mov x1, #16
    bl doc_vec_grow
    add x9, x21, x23, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
14: mov x23, x25
    b 11b

20: ldr x25, [sp, #(152 + DV_LEN)]
    cbz x25, 80f
    // Emit warning!
    add x0, sp, #232
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #232
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #232
    ADDR x1, doc_s_jdup_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #232
    ADDR x1, doc_s_jdup_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #232
    ADDR x1, doc_s_jdup_msg3
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    add x1, sp, #256
    bl doc_sb_to_str

    add x0, sp, #232
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #232
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #232
    ADDR x1, doc_s_j_jdup_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #232
    ADDR x1, doc_s_j_jdup_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #232
    ADDR x1, doc_s_j_jdup_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    ldr x1, [sp, #(152 + DV_PTR)]
    mov x9, #5
    cmp x25, x9
    csel x2, x9, x25, hi
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #232
    ADDR x1, doc_s_j_jdup_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #232
    add x1, sp, #272
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_dups
    mov x2, #1
    add x3, sp, #256
    add x4, sp, #272
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x20
    ADDR x1, doc_chk_jsonl_dups
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret

// doc_path_within_dir(x0=canon_path_p, x1=canon_path_n, x2=canon_dir_p, x3=canon_dir_n) -> 1 if equal or subdir
doc_path_within_dir:
    cmp x1, x3
    b.lo 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 8f
    cmp x20, x22
    b.eq 7f
    // If canon_dir ends with '/' (e.g. "/"), always ok; else canon_path[dir_n] must be '/'
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    b.eq 7f
    ldrb w10, [x19, x22]
    CMP_SEP w10
    cset x0, eq
    b 10f
7:  mov x0, #1
    b 10f
8:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
9:  mov x0, #0
    ret

// doc_has_parent_comp(x0=p, x1=n) -> 1 if any path component is ".."
doc_has_parent_comp:
    mov x2, #0
1:  cmp x2, x1
    b.hs 9f
    mov x3, x2
2:  cmp x3, x1
    b.hs 3f
    ldrb w9, [x0, x3]
    CMP_SEP w9
    b.eq 3f
    add x3, x3, #1
    b 2b
3:  sub x4, x3, x2
    cmp x4, #2
    b.ne 4f
    ldrb w9, [x0, x2]
    cmp w9, #'.'
    b.ne 4f
    add x10, x2, #1
    ldrb w9, [x0, x10]
    cmp w9, #'.'
    b.eq 8f
4:  add x2, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// What br's validate_sync_path says of a path (sync/path.rs)
#define VP_FINE 0
#define VP_OUTSIDE 1                // VR_A the path, VR_B the folder
#define VP_NAME 2                   // VR_A the path without "..", VR_B its extension
#define VP_DOTS 3                   // VR_A the path
#define VP_LINK 4                   // VR_A the link, VR_B where it leads
#define VP_GONE 5                   // VR_A the path, VR_B why
#define VP_ODD 6                    // VR_A the path of something that isn't a plain file
#define VP_GIT 7                    // VR_A the path
#define VR_A 0
#define VR_B 16
#define VR_SIZE 32

// doc_in_beads(x0=const STR *path, x1=const STR *beads_dir, x2=const STR *canon_bd) -> 1 if it is spelled below one of the two
.p2align 2
doc_in_beads:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    ldp x2, x3, [x1]
    ldp x0, x1, [x19]
    bl doc_path_within_dir
    cbnz x0, 9f
    ldp x0, x1, [x19]
    ldp x2, x3, [x20]
    bl doc_path_within_dir
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// doc_link_leads(x0=const char *link, x1=STR *out) -> 0 or NOT_MINE: what it names, without "..", as the system finds it, or as it is spelled if nothing is there
//   [sp, #32] STR, [sp, #48] STR the link, [sp, #64] its folder, [sp, #80] SBUF, [sp, #112] its text
.p2align 2
doc_link_leads:
    sub sp, sp, #512
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl doc_c_len
    stp x19, x0, [sp, #48]
    add x0, sp, #48
    add x1, sp, #64
    bl doc_parent_dir
    cbz x0, 8f
    mov x0, x19
    add x1, sp, #112
    mov x2, #400
    bl SYM(sys_readlink)
    cmp x0, #0
    b.le 8f
    cmp x0, #400
    b.hs 8f
    str x0, [sp, #56]
    add x0, sp, #80
    mov x1, #512
    bl SYM(doc_sb_init)
    ldrb w9, [sp, #112]
    add x10, sp, #112
    CMP_ABS x10, w9
    b.eq 1f
    add x0, sp, #80
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    mov w1, #'/'
    bl SYM(doc_sb_byte)
1:  add x0, sp, #80
    add x1, sp, #112
    ldr x2, [sp, #56]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    add x1, sp, #32
    bl doc_sb_to_str
    add x0, sp, #32
    mov x1, x20
    bl SYM(path_lexical)
    cbz x0, 2f
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20]
2:  ldr x0, [x20]
    bl doc_stat_exists
    cbz x0, 7f
    ldr x0, [x20]
    mov x1, x20
    bl SYM(policy_canonical_path)
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #512
    ret

// doc_sync_path(x0=const STR *path, x1=const STR *beads_dir, x2=const STR *canon_bd, x3=VR_* out) -> VP_*, or NOT_MINE
.p2align 2
doc_sync_path:
    sub sp, sp, #(176 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] the path without "..", [sp, #64] one of those above it, [sp, #80] where a link leads, [sp, #96] STR, [sp, #112] SBUF, [sp, #144] STR, [sp, #176] stat
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x9, x10, [x19]
    stp x9, x10, [x22, #VR_A]
    add x1, sp, #48
    bl SYM(path_lexical)
    cbnz x0, 3f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #64]
1:  add x0, sp, #64                 // a link in the tracker's folder that leads out of it
    mov x1, x20
    mov x2, x21
    bl doc_in_beads
    cbz x0, 2f
    ldr x0, [sp, #64]
    add x1, sp, #176
    bl doc_lstat
    tbnz x0, #63, 15f
    add x9, sp, #176
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 15f
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl doc_link_leads
    cbnz x0, 8f
    add x0, sp, #112
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    ldp x9, x10, [sp, #48]
    ldr x11, [sp, #72]
    add x1, x9, x11
    sub x2, x10, x11
    add x0, sp, #112
    bl SYM(doc_sb_put)
    add x0, sp, #112
    add x1, sp, #96
    bl doc_sb_to_str
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [x21]
    bl doc_path_within_dir
    cbnz x0, 15f
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x22, #VR_A]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x22, #VR_B]
    mov x0, #VP_LINK
    b 9f
15: ldp x9, x10, [sp, #64]
    stp x9, x10, [sp, #144]
    add x0, sp, #144
    add x1, sp, #64
    bl doc_parent_dir
    cbnz x0, 1b

2:  ldp x0, x1, [x19]
    bl doc_has_parent_comp
    cbz x0, 4f
    add x0, sp, #48
    mov x1, x20
    mov x2, x21
    bl doc_in_beads
    cbnz x0, 4f
3:  mov x0, #VP_DOTS
    b 9f
4:  ldr x0, [sp, #48]
    bl doc_stat_exists
    cbz x0, 5f
    ldr x0, [sp, #48]
    add x1, sp, #176
    bl doc_lstat
    tbnz x0, #63, 8f
    add x9, sp, #176
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    mov x0, #VP_ODD
    cmp w10, #S_IFREG
    b.ne 9f
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(policy_canonical_path)
    cbnz x0, 8f
    b 6f
5:  add x0, sp, #48
    add x1, sp, #64
    bl doc_parent_dir
    cbz x0, 51f
    ldr x0, [sp, #64]
    bl doc_stat_exists
    cbnz x0, 55f
51: add x0, sp, #48                 // its folder isn't there: only the spelling counts
    mov x1, x20
    mov x2, x21
    bl doc_in_beads
    cbnz x0, 7f
    ldr x0, [sp, #48]
    add x1, sp, #176
    bl doc_lstat
    tbz x0, #63, 8f
    add x1, x22, #VR_B
    bl SYM(error_os)
    cbnz x0, 8f
    mov x0, #VP_GONE
    b 9f
55: ldr x0, [sp, #64]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    cbnz x0, 8f
6:  ldp x0, x1, [sp, #80]
    ldp x2, x3, [x21]
    bl doc_path_within_dir
    cbnz x0, 7f
    ldp x9, x10, [x21]
    stp x9, x10, [x22, #VR_B]
    mov x0, #VP_OUTSIDE
    b 9f
7:  ldp x0, x1, [sp, #48]
    add x2, x22, #VR_B
    bl SYM(setup_name_end)
    tbnz x0, #63, 9f
    cbz x0, 9f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x22, #VR_A]
    mov x0, #VP_NAME
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT)
    ret

// doc_says_path(x0=SBUF *, x1=VP_*, x2=const VR_*) -> 0 or NOT_MINE: br's words for one of them
.p2align 2
doc_says_path:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x20, #VP_NAME
    b.eq 2f
    ADDR x1, doc_s_vp_path
    cmp x20, #VP_LINK
    b.ne 05f
    ADDR x1, doc_s_vp_link
05: cmp x20, #VP_GONE
    b.ne 1f
    ADDR x1, doc_s_vp_gone
1:  bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x21, #VR_A]
    bl SYM(doc_sb_put)
    ADDR x1, doc_s_vp_dots
    cmp x20, #VP_DOTS
    b.eq 3f
    ADDR x1, doc_s_vp_odd
    cmp x20, #VP_ODD
    b.eq 3f
    ADDR x1, doc_s_vp_git
    cmp x20, #VP_GIT
    b.eq 3f
    ADDR x1, doc_s_vp_outside
    cmp x20, #VP_OUTSIDE
    b.eq 15f
    cmp x20, #VP_GONE
    b.ne 14f
    mov x0, x19
    ADDR x1, doc_s_quote_colon
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x21, #VR_B]
    bl SYM(doc_sb_put)
    b 7f
14:
    ADDR x1, doc_s_sjp_out2
15: mov x0, x19
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x21, #VR_B]
    bl SYM(doc_sb_put)
    ADDR x1, doc_s_quote1
    b 3f
2:  ldp x0, x1, [x21, #VR_A]
    add x2, sp, #48
    bl SYM(setup_name_words)
    cbnz x0, 8f
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    b 7f
3:  mov x0, x19
    bl SYM(doc_sb_put_c)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_check_sync_jsonl_path(x0=const STR* jsonl, x1=const STR* beads_dir, x2=DVEC* checks) -> 0 or NOT_MINE
.p2align 2
doc_check_sync_jsonl_path:
    sub sp, sp, #(256 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] canon_bd, [sp, #80] where it really is, [sp, #96] SBUF, [sp, #128] det, [sp, #144] msg, [sp, #160] VR_*, [sp, #192] and [sp, #208] STR,
    // [sp, #256] stat
    mov x19, x0                     // jsonl
    mov x20, x1                     // beads_dir
    mov x21, x2                     // checks

    ldr x0, [x20]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 97f

    ldp x9, x10, [x19]
    stp x9, x10, [sp, #(160 + VR_A)]
    cbz x10, 05f
    add x9, x9, x10                 // one that ends with "..", or is just ".", has no name of its own, which br takes for a name that isn't UTF-8
    ldrb w11, [x9, #-1]
    cmp w11, #'.'
    b.ne 05f
    cmp x10, #1
    b.eq 03f
    ldrb w11, [x9, #-2]
    cmp w11, #'.'
    b.ne 05f
    cmp x10, #2
    b.eq 03f
    ldrb w11, [x9, #-3]
    CMP_SEP w11
    b.ne 05f
03:
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_utf8_rem
    bl SYM(doc_sb_put_c)
    ADDR x24, doc_s_sjp_utf8
    mov x22, #2
    b 39f
05: ldp x0, x1, [x19]
    bl SYM(setup_path_in_git)
    cbz x0, 1f
    add x0, sp, #96                 // a git folder comes before all else
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    mov x1, #VP_GIT
    add x2, sp, #160
    bl doc_says_path
    add x0, sp, #96
    add x1, sp, #192
    bl doc_sb_to_str
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_git
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    add x1, sp, #144
    bl doc_sb_to_str
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_reason
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_git_rem
    bl SYM(doc_sb_put_c)
    mov x22, #2
    b 80f

1:  // Is it outside? It is where the system finds it, or its folder; and if that isn't there either, where it is spelled
    ldr x0, [x19]
    bl doc_stat_exists
    cbz x0, 2f
    ldr x0, [x19]
    add x1, sp, #80
    bl SYM(policy_canonical_path)
    cbnz x0, 97f
    b 3f
2:  ldp x9, x10, [x19]
    stp x9, x10, [sp, #80]
    mov x0, x19
    add x1, sp, #192
    bl doc_parent_dir
    cbz x0, 3f
    ldr x0, [sp, #192]
    bl doc_stat_exists
    cbz x0, 3f
    ldr x0, [sp, #192]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    cbnz x0, 97f
3:  ldp x0, x1, [sp, #80]           // the git folder may be where a link leads
    bl SYM(setup_path_in_git)
    cbnz x0, 97f
    add x0, sp, #80
    mov x1, x20
    add x2, sp, #64
    bl doc_in_beads
    cbz x0, 40f

    // ---- in the tracker's folder ----
    mov x0, x19
    mov x1, x20
    add x2, sp, #64
    add x3, sp, #160
    bl doc_sync_path
    tbnz x0, #63, 97f
    cmp x0, #VP_GONE
    b.eq 97f
    mov x23, x0                     // VP_*
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_path
    cmp x23, #VP_LINK
    b.ne 31f
    ADDR x1, doc_s_sjp_symlink
31: bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #(160 + VR_A)]
    bl SYM(doc_sb_jstr)
    cbnz x23, 32f
    add x0, sp, #96
    ADDR x1, doc_s_j_comma_bd
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    ADDR x24, doc_s_sjp_ok_msg
    mov x22, #0
    b 39f
32: mov x22, #2
    cmp x23, #VP_ODD
    b.ne 33f
    add x0, sp, #96
    ADDR x1, doc_s_sjp_nonreg_rem
    bl SYM(doc_sb_put_c)
    ADDR x24, doc_s_sjp_nonreg
    b 39f
33: cmp x23, #VP_DOTS
    b.ne 34f
    add x0, sp, #96
    ADDR x1, doc_s_sjp_dots_rem
    bl SYM(doc_sb_put_c)
    ADDR x24, doc_s_sjp_dots
    b 39f
34: ADDR x1, doc_s_sjp_ext
    cmp x23, #VP_NAME
    b.eq 35f
    ADDR x1, doc_s_sjp_target
    cmp x23, #VP_LINK
    b.eq 35f
    ADDR x1, doc_s_j_comma_bd
35: add x0, sp, #96
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #(160 + VR_B)]
    bl SYM(doc_sb_jstr)
    cmp x23, #VP_NAME
    b.eq 36f
    ADDR x1, doc_s_sjp_link_rem
    ADDR x24, doc_s_sjp_link
    cmp x23, #VP_LINK
    b.eq 355f
    ADDR x1, doc_s_sjp_away_rem
    ADDR x24, doc_s_sjp_away
    mov x22, #1
355: add x0, sp, #96
    bl SYM(doc_sb_put_c)
    b 39f
36: add x0, sp, #96
    ADDR x1, doc_s_sjp_ext_rem
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #128
    bl doc_sb_to_str
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_ext_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #(160 + VR_B)]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    add x1, sp, #144
    bl doc_sb_to_str
    b 85f
39: mov x0, x24
    bl doc_c_len
    stp x24, x0, [sp, #144]
    b 80f

40: // ---- outside, which `sync --allow-external-jsonl` might take ----
    mov x22, #0
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_bad
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [x19]              // spelled as one of the tracker's own? One without a root stands in the current folder
    stp x9, x10, [sp, #208]
    ldrb w11, [x9]
    CMP_ABS x9, w11
    b.eq 405f
    ADDR x0, doc_s_here
    add x1, sp, #192
    bl SYM(file_canon_dir)
    cbnz x0, 97f
    add x0, sp, #192
    ldr x1, [x19]
    add x2, sp, #208
    bl doc_join_c
405: add x0, sp, #208
    mov x1, x20
    add x2, sp, #64
    bl doc_in_beads
    cbnz x0, 41f
    add x0, sp, #208
    add x1, sp, #192
    bl SYM(path_lexical)
    cbnz x0, 42f
    add x0, sp, #192
    mov x1, x20
    add x2, sp, #64
    bl doc_in_beads
    cbz x0, 42f
41: mov x0, x19
    mov x1, x20
    add x2, sp, #64
    add x3, sp, #160
    bl doc_sync_path
    tbnz x0, #63, 97f
    cbz x0, 50f
    mov x22, #2
    mov x1, x0
    add x0, sp, #96
    add x2, sp, #160
    bl doc_says_path
    cbnz x0, 97f
    b 50f
42: ldp x0, x1, [x19]
    ADDR x2, doc_s_dot_jsonl
    bl doc_ends_with_c
    ADDR x24, doc_s_sjp_x_name
    cbz x0, 45f
    ldp x0, x1, [x19]
    bl doc_has_parent_comp
    ADDR x24, doc_s_vp_dots + 1
    cbnz x0, 46f
    ldr x0, [x19]
    add x1, sp, #256
    bl doc_lstat
    tbnz x0, #63, 50f
    add x9, sp, #256
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 50f
    ADDR x24, doc_s_sjp_x_link
    cmp w10, #S_IFLNK
    b.eq 46f
    ADDR x24, doc_s_sjp_x_odd
    b 46f
45: ldp x0, x1, [x19]               // a name for something unfinished may do
    add x2, sp, #208
    bl SYM(setup_name_end)
    tbnz x0, #63, 97f
46: mov x22, #2
    ldp x0, x1, [x19]
    add x2, sp, #192
    bl SYM(setup_external_path)
    add x0, sp, #96
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov x1, x24
    bl SYM(doc_sb_put_c)
50: add x0, sp, #96
    add x1, sp, #144
    bl doc_sb_to_str
    cbnz x22, 51f
    ADDR x24, doc_s_sjp_x_ok
    mov x0, x24
    bl doc_c_len
    stp x24, x0, [sp, #144]
51: add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_j_comma_bd
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, doc_s_sjp_external
    bl SYM(doc_sb_put_c)

80: add x0, sp, #96
    add x1, sp, #128
    bl doc_sb_to_str
85: mov x0, x21
    ADDR x1, doc_chk_sync_jpath
    mov x2, x22
    add x3, sp, #144
    add x4, sp, #128
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(256 + STAT_STRUCT)
    ret

// doc_check_sync_conflict_markers(x0=const STR* jsonl, x1=DVEC* checks)
doc_check_sync_conflict_markers:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] file STR, [sp, #112..135] marker_objs DVEC, [sp, #136..151] branch STR
    // [sp, #152..175] SBUF, [sp, #176..191] msg STR, [sp, #192..207] det STR
    // [sp, #208..215] total, [sp, #216..223] line_no
    mov x19, x0                     // jsonl
    mov x20, x1                     // checks
    ldr x0, [x19]
    bl doc_stat_exists
    cbz x0, 99f
    ldr x0, [x19]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 40f
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, 99f

    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    str xzr, [sp, #208]             // total = 0
    str xzr, [sp, #216]             // line_no = 0
    ldp x21, x22, [sp, #96]
    add x22, x21, x22               // end

1:  cmp x21, x22
    b.hs 20f
    ldr x9, [sp, #216]
    add x9, x9, #1
    str x9, [sp, #216]
    mov x0, x21
    sub x1, x22, x21
    bl SYM(k_line)
    mov x23, x0                     // line_len
    add x24, x21, x23
    cmp x24, x22
    b.hs 2f
    add x24, x24, #1
2:  cbz x23, 19f
    sub x9, x23, #1
    ldrb w10, [x21, x9]
    cmp w10, #13
    b.ne 3f
    mov x23, x9
3:  mov x0, x21
    mov x1, x23
    ADDR x2, doc_s_cm_lt
    bl doc_starts_with_c
    cbnz x0, 10f
    mov x0, x21
    mov x1, x23
    ADDR x2, doc_s_cm_eq
    bl doc_starts_with_c
    cbnz x0, 11f
    mov x0, x21
    mov x1, x23
    ADDR x2, doc_s_cm_gt
    bl doc_starts_with_c
    cbz x0, 19f
    // End
    ADDR x25, doc_s_cm_end
    add x0, x21, #7
    sub x1, x23, #7
    add x2, sp, #136
    bl doc_trim_ascii
    b 15f
10: // Start
    ADDR x25, doc_s_cm_start
    add x0, x21, #7
    sub x1, x23, #7
    add x2, sp, #136
    bl doc_trim_ascii
    b 15f
11: // Separator
    ADDR x25, doc_s_cm_sep
    ADDR x9, doc_s_empty
    stp x9, xzr, [sp, #136]
15: ldr x9, [sp, #208]
    add x9, x9, #1
    str x9, [sp, #208]
    ldr x10, [sp, #(112 + DV_LEN)]
    cmp x10, #5
    b.hs 19f
    add x0, sp, #152
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_obj_line
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldr x1, [sp, #216]
    bl SYM(doc_sb_u64)
    add x0, sp, #152
    ADDR x1, doc_s_j_cm_type
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x25
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #152
    ADDR x1, doc_s_j_cm_branch
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #112
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #152
    bl doc_sb_to_str
19: mov x21, x24
    b 1b

20: ldr x25, [sp, #208]
    cbnz x25, 30f
    mov x0, x20
    ADDR x1, doc_chk_sync_cm
    mov x2, #0
    ADDR x3, doc_s_cm_ok_msg
    mov x4, #0
    bl doc_push_check_fid_c
    b 99f

30: add x0, sp, #152
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_cm_err1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #152
    ADDR x1, doc_s_cm_err2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str

    add x0, sp, #152
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_j_count
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #152
    ADDR x1, doc_s_j_cm_prev
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #152
    ADDR x1, doc_s_j_cm_rem
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    add x1, sp, #192
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_sync_cm
    mov x2, #2
    add x3, sp, #176
    add x4, sp, #192
    bl SYM(doc_push_check_fid)
    b 99f

40: cmn x0, #E_ISDIR
    b.eq 41f
    ADDR x21, doc_s_cm_io
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, 99f                    // no words for it: doc_check_jsonl_parse comes to the same, and refuses
    b 42f
41: ADDR x21, doc_s_cm_config
    mov x0, x19
    add x1, sp, #96
    bl SYM(setup_opened_says)
42: add x0, sp, #152
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_cm_no_scan
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x21
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    add x1, sp, #176
    bl doc_sb_to_str
    add x0, sp, #152
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #152
    ADDR x1, doc_s_cm_error
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    mov x1, x21
    bl SYM(doc_sb_put_c)
    // The words are a hash and plain text, nothing to escape
    add x0, sp, #152
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    mov w1, #'"'
    bl SYM(doc_sb_byte)
    add x0, sp, #152
    add x1, sp, #192
    bl doc_sb_to_str
    mov x0, x20
    ADDR x1, doc_chk_sync_cm
    mov x2, #1
    add x3, sp, #176
    add x4, sp, #192
    bl SYM(doc_push_check_fid)

99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// doc_check_jsonl_parse(x0=const STR* jsonl, x1=DVEC* checks, x2=uint64_t* out_state, x3=uint64_t* out_count) -> 0 or NOT_MINE
doc_check_jsonl_parse:
    sub sp, sp, #544
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] out_state/out_count ptrs
    // [sp, #112..127] file STR, [sp, #128..143] trimmed STR
    // [sp, #144..167] seen_ids DVEC, [sp, #168..191] preview DVEC
    // [sp, #192..215] line_nums DVEC, [sp, #216..239] examples DVEC
    // [sp, #240..303] SET (64B), [sp, #304..319] id STR, [sp, #320..335] err_msg STR
    // [sp, #336..359] SBUF, [sp, #360..375] msg STR, [sp, #376..391] det STR
    // [sp, #392..399] record_count, [sp, #400..407] invalid_count, [sp, #408..415] line_no
    // [sp, #416..431] os_err STR
    mov x19, x0                     // jsonl
    mov x20, x1                     // checks
    stp x2, x3, [sp, #96]

    ldr x0, [x19]
    add x1, sp, #112
    bl doc_read_file
    tbz x0, #63, 1f
    // Read error -> emit error check, state=3, count=0
    ADDR x21, doc_s_jp_no_file
    cmn x0, #E_ISDIR
    b.ne 60f
    mov x0, x19
    add x1, sp, #416
    bl SYM(setup_opened_says)
    b 61f
60: ADDR x21, doc_s_jp_read_err
    add x1, sp, #416
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
61: add x0, sp, #336
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #336
    mov x1, x21
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #416]
    bl SYM(doc_sb_put)
    add x0, sp, #336
    add x1, sp, #360
    bl doc_sb_to_str
    add x0, sp, #336
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #336
    add x1, sp, #376
    bl doc_sb_to_str
    mov x0, x20
    ADDR x1, doc_chk_jsonl_parse
    mov x2, #2
    add x3, sp, #360
    add x4, sp, #376
    bl SYM(doc_push_check_fid)
    ldp x9, x10, [sp, #96]
    mov x11, #3
    str x11, [x9]
    str xzr, [x10]
    mov x0, #0
    b 99f

1:  ldp x0, x1, [sp, #112]
    bl SYM(k_utf8)
    cbz x0, 97f

    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    stp xzr, xzr, [sp, #168]
    str xzr, [sp, #184]
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
    str xzr, [sp, #392]
    str xzr, [sp, #400]
    str xzr, [sp, #408]

    stp xzr, xzr, [sp, #416]        // from here: the next bad line that jsonl_check has found, and how many are left. 0: the loop here looks for them itself
    mov x0, #SG_SIZE
    bl SYM(arena_alloc)
    mov x23, x0
    add x0, sp, #112
    mov x1, x23
    mov x2, #JC_RECORDS
    bl SYM(jsonl_check)
    cmp x0, #1
    b.hi 11f                        // merge markers: that is for the loop here
    ldp x9, x10, [x23, #SG_REJECTED]
    stp x9, x10, [sp, #416]
    ldr x11, [x23, #SG_VALID]
    add x11, x11, x10
    str x11, [sp, #392]
    b 39f
11:
    ldp x21, x22, [sp, #112]
    add x22, x21, x22               // end

2:  cmp x21, x22
    b.hs 40f
    ldr x9, [sp, #408]
    add x9, x9, #1
    str x9, [sp, #408]              // line_no++
    mov x0, x21
    sub x1, x22, x21
    bl SYM(k_line)
    mov x23, x0                     // line_len
    add x24, x21, x23               // next
    cmp x24, x22
    b.hs 3f
    add x24, x24, #1
3:  cbz x23, 39f
    sub x9, x23, #1
    ldrb w10, [x21, x9]
    cmp w10, #13
    b.ne 4f
    mov x23, x9
4:  mov x0, x21
    mov x1, x23
    add x2, sp, #128
    bl doc_trim_ascii
    ldp x25, x26, [sp, #128]
    cbz x26, 39f

    ldr x9, [sp, #392]
    add x9, x9, #1
    str x9, [sp, #392]              // record_count++

    // Check line_no == 1 && raw line starts with UTF-8 BOM
    ldr x9, [sp, #408]
    cmp x9, #1
    b.ne 10f
    cmp x23, #3
    b.lo 10f
    ldrb w10, [x21, #0]
    cmp w10, #0xef
    b.ne 10f
    ldrb w10, [x21, #1]
    cmp w10, #0xbb
    b.ne 10f
    ldrb w10, [x21, #2]
    cmp w10, #0xbf
    b.eq 20f

10: // Check conflict marker prefix on trimmed line
    mov x0, x25
    mov x1, x26
    ADDR x2, doc_s_cm_lt
    bl doc_starts_with_c
    cbnz x0, 20f
    mov x0, x25
    mov x1, x26
    ADDR x2, doc_s_cm_eq
    bl doc_starts_with_c
    cbnz x0, 20f
    mov x0, x25
    mov x1, x26
    ADDR x2, doc_s_cm_gt
    bl doc_starts_with_c
    cbnz x0, 20f

    // Parse single line via jsonl_read!
    add x0, sp, #128
    add x1, sp, #240
    bl SYM(jsonl_read)
    cbz x0, 12f
    // jsonl_read failed -> try jsonv_parse for exact serde_json syntax error message
    ldp x0, x1, [sp, #128]
    add x2, sp, #432                // JSONV (24B)
    add x3, sp, #456                // JSONV_ERR (32B)
    bl SYM(jsonv_parse)
    cbz x0, 97f
    ldp x9, x10, [sp, #456]         // JVE_MSG (already includes " at line 1 column C")
    stp x9, x10, [sp, #320]         // err_msg STR
    b 25f
12: ldr x9, [sp, #(240 + S_COUNT)]
    cmp x9, #1
    b.ne 97f
    ldr x0, [sp, #(240 + S_ISSUES)]
    mov x1, #I_ID
    add x2, sp, #304
    bl SYM(issue_text)
    cbnz x0, 97f

    // Check if id already in seen_ids
    ldp x27, x28, [sp, #144]
15: cbz x28, 18f
    ldp x0, x1, [x27]
    ldp x2, x3, [sp, #304]
    bl doc_str_eq
    cbnz x0, 21f
    add x27, x27, #16
    sub x28, x28, #1
    b 15b

18: add x0, sp, #144
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #304]
    stp x9, x10, [x0]
    b 39f

20: // err_msg = "expected value at line 1 column 1"
    ADDR x9, doc_s_jp_expval
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #320]
    b 25f

21: // err_msg = "Duplicate issue id '{id}'"
    add x0, sp, #336
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_jp_dupid1
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_put)
    add x0, sp, #336
    mov w1, #39
    bl SYM(doc_sb_byte)
    add x0, sp, #336
    add x1, sp, #320
    bl doc_sb_to_str

25: // Record invalid line (up to 10 previews)
    ldr x9, [sp, #400]
    add x9, x9, #1
    str x9, [sp, #400]
    ldr x10, [sp, #(168 + DV_LEN)]
    cmp x10, #10
    b.hs 39f
    // preview: "line {line_no}: {err_msg}"
    add x0, sp, #336
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_line_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldr x1, [sp, #408]
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_put)
    add x0, sp, #168
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #336
    bl doc_sb_to_str
    // line_nums: "{line_no}"
    add x0, sp, #336
    mov x1, #32
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ldr x1, [sp, #408]
    bl SYM(doc_sb_u64)
    add x0, sp, #192
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #336
    bl doc_sb_to_str
    // examples: {"line":{line_no},"error":{json_str(err_msg)}}
    add x0, sp, #336
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_j_obj_line
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldr x1, [sp, #408]
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_j_error
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_jstr)
    add x0, sp, #336
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #216
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #336
    bl doc_sb_to_str

39: ldp x9, x10, [sp, #416]
    cbnz x9, 395f
    mov x21, x24
    b 2b
395: cbz x10, 40f
    ldr x11, [x9, #SGR_LINE]
    str x11, [sp, #408]
    ldp x11, x12, [x9, #SGR_ERROR]
    stp x11, x12, [sp, #320]
    add x9, x9, #SGR_SIZE
    sub x10, x10, #1
    stp x9, x10, [sp, #416]
    b 25b

40: ldr x25, [sp, #400]             // invalid_count
    ldr x26, [sp, #392]             // record_count
    cbnz x25, 50f
    // Valid!
    add x0, sp, #336
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_jp_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_jp_ok2
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    add x1, sp, #360
    bl doc_sb_to_str

    add x0, sp, #336
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #336
    ADDR x1, doc_s_j_records
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    add x1, sp, #376
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_parse
    mov x2, #0
    add x3, sp, #360
    add x4, sp, #376
    bl SYM(doc_push_check_fid)
    ldp x9, x10, [sp, #96]
    str xzr, [x9]                   // state = 0
    str x26, [x10]                  // count = record_count
    mov x0, #0
    b 99f

50: // Invalid records!
    add x0, sp, #336
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ldp x1, x2, [sp, #168]
    ADDR x3, doc_s_semi_sp
    bl SYM(doc_sb_join)
    add x0, sp, #336
    add x1, sp, #304
    bl doc_sb_to_str

    add x0, sp, #336
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_jp_bad1
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_put)
    add x0, sp, #336
    mov w1, #')'
    bl SYM(doc_sb_byte)
    add x0, sp, #336
    add x1, sp, #360
    bl doc_sb_to_str

    add x0, sp, #336
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #336
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #336
    ADDR x1, doc_s_j_records
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_j_jp_lines
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #336
    ADDR x1, doc_s_j_jp_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #336
    ADDR x1, doc_s_j_jp_ex
    bl SYM(doc_sb_put_c)
    add x0, sp, #336
    ldp x1, x2, [sp, #216]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #336
    add x1, sp, #376
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_jsonl_parse
    mov x2, #2
    add x3, sp, #360
    add x4, sp, #376
    bl SYM(doc_push_check_fid)
    ldp x9, x10, [sp, #96]
    mov x11, #1
    str x11, [x9]                   // state = 1
    str xzr, [x10]
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #544
    ret

// doc_is_term_status(x0=p, x1=n) -> 1 if "closed" or "tombstone"
doc_is_term_status:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, doc_s_closed
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_tombstone
    bl doc_str_eq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// doc_is_fwd_blocking(x0=p, x1=n) -> 1 if "blocks", "conditional-blocks", or "waits-for"
doc_is_fwd_blocking:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, doc_s_blocks
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_cond_blocks
    bl doc_str_eq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, doc_s_waits_for
    bl doc_str_eq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// doc_check_dep_graph_jsonl(x0=const STR* jsonl, x1=now_secs, x2=DVEC* checks, x3=expected_count) -> 0 or NOT_MINE
// Runs dep.dead_closed_blocking_edges and dep.fully_unblocked_open over JSONL.
doc_check_dep_graph_jsonl:
    sub sp, sp, #624
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] file STR, [sp, #112..175] SET (64B)
    // [sp, #176..183] now_secs, [sp, #184..191] checks, [sp, #192..199] expected_count
    // [sp, #200..207] gated byte*, [sp, #208..215] issues ptr, [sp, #216..223] n_issues
    // [sp, #224..247] dead_edge_objs DVEC, [sp, #248..271] dangling_ids DVEC
    // [sp, #272..295] fu_ids DVEC, [sp, #296..319] fu_ready DVEC
    // [sp, #320..343] fu_excl_objs DVEC, [sp, #344..367] fu_stale_blocked DVEC
    // [sp, #368..391] sat_vec DVEC, [sp, #392..415] dang_vec DVEC, [sp, #416..439] dead_vec DVEC
    // [sp, #440..463] reasons_vec DVEC, [sp, #464..487] SBUF
    // [sp, #488..503] tmp1 STR, [sp, #504..519] tmp2 STR, [sp, #520..535] msg STR, [sp, #536..551] det STR
    // [sp, #552..559] live_count, [sp, #560..567] has_blocking_targets, [sp, #568..575] cur_idx
    str x1, [sp, #176]
    str x2, [sp, #184]
    str x3, [sp, #192]

    ldr x0, [x0]
    add x1, sp, #96
    bl doc_read_file
    tbnz x0, #63, 88f
    add x0, sp, #96
    add x1, sp, #112
    bl SYM(jsonl_read)
    cbnz x0, 97f
    ldp x19, x20, [sp, #(112 + S_ISSUES)]   // issues, count
    ldr x9, [sp, #192]
    cmp x20, x9
    b.ne 97f                                // wisp dropped -> NOT_MINE (never omit ephemeral)
    str x19, [sp, #208]
    str x20, [sp, #216]

    // Allocate gated[count]
    cbz x20, 5f
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [sp, #200]

    // Pass 1: Direct blocking gates
    mov x21, #0                     // idx
1:  cmp x21, x20
    b.hs 2f
    mov x9, #ISSUE_SIZE
    mul x9, x21, x9
    add x22, x19, x9                // gi
    ldr w23, [x22, #I_NDEPS]
    cbz w23, 19f
    ldr x24, [x22, #I_DEPS]
    mov x25, #0                     // di
11: cmp x25, x23
    b.hs 19f
    add x26, x24, x25, lsl #7       // dep
    ldp x0, x1, [x26, #D_TYPE]
    bl doc_is_fwd_blocking
    cbz x0, 18f
    // target != gi.id
    ldp x0, x1, [x26, #D_TARGET]
    ldp x2, x3, [x22, #I_ID]
    bl doc_str_eq
    cbnz x0, 18f
    // external: -> direct gate
    ldp x0, x1, [x26, #D_TARGET]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 15f
    // lookup target in SET
    add x0, sp, #112
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 18f
    mov x9, #ISSUE_SIZE
    mul x9, x0, x9
    add x27, x19, x9                // t_issue
    ldr w9, [x27, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 18f
    ldp x0, x1, [x27, #I_STATUS]
    bl doc_is_term_status
    cbnz x0, 18f
15: ldr x9, [sp, #200]
    mov w10, #1
    strb w10, [x9, x21]
    b 19f
18: add x25, x25, #1
    b 11b
19: add x21, x21, #1
    b 1b

2:  // Pass 2: Propagate parent-child gates (fixed point over parent-child deps)
    mov x28, #0                     // changed
    mov x21, #0
21: cmp x21, x20
    b.hs 29f
    ldr x9, [sp, #200]
    ldrb w10, [x9, x21]
    cbnz w10, 28f                   // already gated
    mov x9, #ISSUE_SIZE
    mul x9, x21, x9
    add x22, x19, x9                // child issue
    ldp x0, x1, [x22, #I_ID]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 28f
    ldr w23, [x22, #I_NDEPS]
    cbz w23, 28f
    ldr x24, [x22, #I_DEPS]
    mov x25, #0
22: cmp x25, x23
    b.hs 28f
    add x26, x24, x25, lsl #7
    ldp x0, x1, [x26, #D_TYPE]
    ADDR x2, doc_s_parent_child
    bl doc_str_eq_c
    cbz x0, 27f
    ldp x0, x1, [x26, #D_TARGET]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 27f
    add x0, sp, #112
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 27f
    ldr x9, [sp, #200]
    ldrb w10, [x9, x0]
    cbz w10, 27f
    mov w10, #1
    strb w10, [x9, x21]
    mov x28, #1
    b 28f
27: add x25, x25, #1
    b 22b
28: add x21, x21, #1
    b 21b
29: cbnz x28, 2b

    // Pass 3: Epic parents with any non-terminal non-template child are gated
    mov x21, #0
3:  cmp x21, x20
    b.hs 5f
    mov x9, #ISSUE_SIZE
    mul x9, x21, x9
    add x22, x19, x9                // child issue
    ldr w9, [x22, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 39f
    ldp x0, x1, [x22, #I_STATUS]
    bl doc_is_term_status
    cbnz x0, 39f
    ldp x0, x1, [x22, #I_ID]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 39f
    ldr w23, [x22, #I_NDEPS]
    cbz w23, 39f
    ldr x24, [x22, #I_DEPS]
    mov x25, #0
31: cmp x25, x23
    b.hs 39f
    add x26, x24, x25, lsl #7
    ldp x0, x1, [x26, #D_TYPE]
    ADDR x2, doc_s_parent_child
    bl doc_str_eq_c
    cbz x0, 38f
    ldp x0, x1, [x26, #D_TARGET]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 38f
    add x0, sp, #112
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 38f
    mov x27, x0                     // parent idx
    mov x9, #ISSUE_SIZE
    mul x9, x27, x9
    add x28, x19, x9                // parent issue
    ldp x0, x1, [x28, #I_TYPE]
    ADDR x2, doc_s_epic
    bl doc_str_eq_c
    cbz x0, 38f
    ldr x9, [sp, #200]
    mov w10, #1
    strb w10, [x9, x27]
38: add x25, x25, #1
    b 31b
39: add x21, x21, #1
    b 3b

5:  // Initialize output DVECs
    stp xzr, xzr, [sp, #224]
    str xzr, [sp, #240]
    stp xzr, xzr, [sp, #248]
    str xzr, [sp, #264]
    stp xzr, xzr, [sp, #272]
    str xzr, [sp, #288]
    stp xzr, xzr, [sp, #296]
    str xzr, [sp, #312]
    stp xzr, xzr, [sp, #320]
    str xzr, [sp, #336]
    stp xzr, xzr, [sp, #344]
    str xzr, [sp, #360]

    // Pass 4: Evaluate each issue
    mov x21, #0
40: cmp x21, x20
    b.hs 70f
    str x21, [sp, #568]
    mov x9, #ISSUE_SIZE
    mul x9, x21, x9
    add x22, x19, x9                // gi
    ldp x0, x1, [x22, #I_STATUS]
    bl doc_is_term_status
    cbnz x0, 69f
    ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_draft
    bl doc_str_eq_c
    cbnz x0, 69f

    ldr w23, [x22, #I_NDEPS]
    cbz w23, 69f
    ldr x24, [x22, #I_DEPS]
    stp xzr, xzr, [sp, #368]        // sat_vec
    str xzr, [sp, #384]
    stp xzr, xzr, [sp, #392]        // dang_vec
    str xzr, [sp, #408]
    str xzr, [sp, #552]             // live_count = 0
    str xzr, [sp, #560]             // has_blocking_targets = 0

    mov x25, #0
41: cmp x25, x23
    b.hs 49f
    add x26, x24, x25, lsl #7
    ldp x0, x1, [x26, #D_TYPE]
    bl doc_is_fwd_blocking
    cbz x0, 48f
    ldp x0, x1, [x26, #D_TARGET]
    ldp x2, x3, [x22, #I_ID]
    bl doc_str_eq
    cbnz x0, 48f
    mov x9, #1
    str x9, [sp, #560]              // has_blocking_targets = 1
    ldp x0, x1, [x26, #D_TARGET]
    ADDR x2, doc_s_external_pfx
    bl doc_starts_with_c
    cbnz x0, 45f
    add x0, sp, #112
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 47f               // dangling!
    mov x9, #ISSUE_SIZE
    mul x9, x0, x9
    add x27, x19, x9
    ldp x0, x1, [x27, #I_STATUS]
    bl doc_is_term_status
    cbnz x0, 46f                    // satisfied!
    ldr w9, [x27, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 48f                        // NonGating
45: ldr x9, [sp, #552]
    add x9, x9, #1
    str x9, [sp, #552]
    b 48f
46: add x0, sp, #368
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x26, #D_TARGET]
    stp x9, x10, [x0]
    b 48f
47: add x0, sp, #392
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x26, #D_TARGET]
    stp x9, x10, [x0]
48: add x25, x25, #1
    b 41b

49: ldr x9, [sp, #560]
    cbz x9, 69f
    // If !sat.is_empty() || !dang.is_empty() -> record dead_edge_obj
    ldr x25, [sp, #(368 + DV_LEN)]
    ldr x26, [sp, #(392 + DV_LEN)]
    orr x9, x25, x26
    cbz x9, 55f
    // Build dead = sat ++ dang
    stp xzr, xzr, [sp, #416]
    str xzr, [sp, #432]
    ldr x27, [sp, #(368 + DV_PTR)]
    mov x28, x25
50: cbz x28, 51f
    add x0, sp, #416
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x27], #16
    stp x9, x10, [x0]
    sub x28, x28, #1
    b 50b
51: ldr x27, [sp, #(392 + DV_PTR)]
    mov x28, x26
52: cbz x28, 53f
    add x0, sp, #416
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x27], #16
    stp x9, x10, [x0]
    sub x28, x28, #1
    b 52b
53: add x0, sp, #464
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ADDR x1, doc_s_j_obj_id
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [x22, #I_ID]
    bl SYM(doc_sb_jstr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_dead
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #416]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_sat
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #368]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_dang
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #392]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #224
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #464
    bl doc_sb_to_str
    cbz x26, 55f
    add x0, sp, #248
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x0]

55: // If live_count == 0 -> fully unblocked open!
    ldr x9, [sp, #552]
    cbnz x9, 69f
    add x0, sp, #272
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x0]

    stp xzr, xzr, [sp, #440]        // reasons DVEC
    str xzr, [sp, #456]
    mov x25, #0                     // stale_b = 0

    ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_in_progress
    bl doc_str_eq_c
    cbz x0, 56f
    ADDR x26, doc_s_dg_r_inprog
    b 591f
56: ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_blocked
    bl doc_str_eq_c
    cbz x0, 57f
    mov x25, #1
    b 592f
57: ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_deferred
    bl doc_str_eq_c
    cbz x0, 58f
    ADDR x26, doc_s_dg_r_def
    b 591f
58: ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_pinned
    bl doc_str_eq_c
    cbz x0, 59f
    ADDR x26, doc_s_dg_r_pin_st
    b 591f
59: ldp x0, x1, [x22, #I_STATUS]
    ADDR x2, doc_s_open
    bl doc_str_eq_c
    cbnz x0, 592f
    ADDR x26, doc_s_dg_r_custom
591:
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

592:
    // defer_until in the future?
    ldr x9, [x22, #I_DEFER_SEC]
    ldr x10, [sp, #176]             // now_secs
    cmp x9, x10
    b.le 60f
    ADDR x26, doc_s_dg_r_defer
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

60: ldr w28, [x22, #I_BITS]
    tst w28, #IB_PINNED
    b.eq 61f
    ADDR x26, doc_s_pinned
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

61: tst w28, #IB_WISP
    b.eq 62f
    ADDR x26, doc_s_ephemeral
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

62: ldp x0, x1, [x22, #I_ID]
    ADDR x2, doc_s_wisp_mid
    bl doc_contains_c
    cbz x0, 63f
    ADDR x26, doc_s_wisp
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

63: tst w28, #IB_TEMPLATE
    b.eq 64f
    ADDR x26, doc_s_template
    mov x0, x26
    bl doc_c_len
    mov x27, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x27, [x0]

64: ldr x9, [sp, #200]
    ldr x10, [sp, #568]
    ldrb w27, [x9, x10]             // h_gated
    cbz w27, 65f
    ADDR x26, doc_s_dg_r_hier
    mov x0, x26
    bl doc_c_len
    mov x28, x0
    add x0, sp, #440
    mov x1, #16
    bl doc_vec_grow
    stp x26, x28, [x0]
    mov x25, #0                     // stale_b &= !h_gated

65: ldr w9, [x22, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.eq 66f
    mov x25, #0                     // stale_b &= !template

66: cbnz x25, 67f
    ldr x9, [sp, #(440 + DV_LEN)]
    cbnz x9, 68f
    // ready!
    add x0, sp, #296
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x0]
    b 69f
67: // stale_blocked!
    add x0, sp, #344
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x0]
    b 69f
68: // excluded!
    add x0, sp, #464
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ADDR x1, doc_s_j_obj_id
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [x22, #I_ID]
    bl SYM(doc_sb_jstr)
    add x0, sp, #464
    ADDR x1, doc_s_j_reasons
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #440]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #320
    mov x1, #16
    bl doc_vec_grow
    mov x1, x0
    add x0, sp, #464
    bl doc_sb_to_str

69: ldr x21, [sp, #568]
    add x21, x21, #1
    b 40b

70: // Emit dep.dead_closed_blocking_edges
    ldr x21, [sp, #184]             // checks
    ldr x22, [sp, #(224 + DV_LEN)]  // dead_edge_objs.len
    cbnz x22, 71f
    mov x0, x21
    ADDR x1, doc_chk_dep_dead
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 75f

71: ldr x23, [sp, #(248 + DV_LEN)]  // dangling_ids.len
    cbnz x23, 72f
    // Satisfied only (status 0)
    add x0, sp, #464
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #464
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_dead_ok
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    add x1, sp, #520
    bl doc_sb_to_str

    add x0, sp, #464
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_issues
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_dead_ok_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    add x1, sp, #536
    bl doc_sb_to_str

    mov x0, x21
    ADDR x1, doc_chk_dep_dead
    mov x2, #0
    add x3, sp, #520
    add x4, sp, #536
    bl SYM(doc_push_check_fid)
    b 75f

72: // Has dangling blockers (status 1)
    add x0, sp, #464
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ldp x1, x2, [sp, #248]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #464
    add x1, sp, #488
    bl doc_sb_to_str

    add x0, sp, #464
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #464
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_dang_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #488]
    bl SYM(doc_sb_put)
    add x0, sp, #464
    add x1, sp, #520
    bl doc_sb_to_str

    add x0, sp, #464
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_issues
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #224]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_dang_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_dang_rem
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    add x1, sp, #536
    bl doc_sb_to_str

    mov x0, x21
    ADDR x1, doc_chk_dep_dead
    mov x2, #1
    add x3, sp, #520
    add x4, sp, #536
    bl SYM(doc_push_check_fid)

75: // Emit dep.fully_unblocked_open
    ldr x22, [sp, #(272 + DV_LEN)]  // fu_ids.len
    cbnz x22, 76f
    mov x0, x21
    ADDR x1, doc_chk_dep_fu
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 88f

76: // Build base_det
    add x0, sp, #464
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_cnt
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_issues
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #272]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_ready
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #296]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_excl
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_jraw_arr)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_stale
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #344]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #464
    add x1, sp, #504                // base_det STR
    bl doc_sb_to_str

    ldr x23, [sp, #(344 + DV_LEN)]  // fu_stale_blocked.len
    cbnz x23, 77f
    // All ok (status 0)
    add x0, sp, #464
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #464
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_fu_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldr x1, [sp, #(296 + DV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_fu_ok2
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldr x1, [sp, #(320 + DV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_fu_ok3
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    add x1, sp, #520
    bl doc_sb_to_str

    mov x0, x21
    ADDR x1, doc_chk_dep_fu
    mov x2, #0
    add x3, sp, #520
    add x4, sp, #504
    bl SYM(doc_push_check_fid)
    b 88f

77: // Stale blocked warning (status 1)
    add x0, sp, #464
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ldp x1, x2, [sp, #344]
    ADDR x3, doc_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #464
    add x1, sp, #488
    bl doc_sb_to_str

    add x0, sp, #464
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #464
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #464
    ADDR x1, doc_s_dg_fu_warn
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    ldp x1, x2, [sp, #488]
    bl SYM(doc_sb_put)
    add x0, sp, #464
    add x1, sp, #520
    bl doc_sb_to_str

    add x0, sp, #464
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #464
    ldp x1, x2, [sp, #504]
    bl SYM(doc_sb_put)
    add x0, sp, #464
    ADDR x1, doc_s_j_dg_fu_rem
    bl SYM(doc_sb_put_c)
    add x0, sp, #464
    add x1, sp, #536
    bl doc_sb_to_str

    mov x0, x21
    ADDR x1, doc_chk_dep_fu
    mov x2, #1
    add x3, sp, #520
    add x4, sp, #536
    bl SYM(doc_push_check_fid)

88: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #624
    ret

// doc_check_wal_oversized(x0=const STR* db_path, x1=DVEC* checks)
doc_check_wal_oversized:
    sub sp, sp, #(176 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] wal_p STR, [sp, #64..87] SBUF, [sp, #88..103] msg, [sp, #104..119] det, [sp, #176..] stat
    mov x19, x1                     // checks
    ADDR x1, doc_s_sfx_wal
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #48]
    add x1, sp, #176
    bl doc_lstat
    tbnz x0, #63, 80f
    add x9, sp, #176
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 80f
    ldr x21, [x9, #STAT_SIZE_OFF]
    NUMBER w9, WAL_OVERSIZED_BYTES
    cmp x21, x9
    b.ls 80f

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, doc_s_sp_is_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    lsr x1, x21, #20
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, doc_s_wal_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_s_j_size_bytes
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, doc_s_j_wal_tail
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    mov x0, x19
    ADDR x1, doc_chk_wal_size
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #104
    bl SYM(doc_push_check_fid)
    b 99f

80: mov x0, x19
    ADDR x1, doc_chk_wal_size
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT)
    ret

// doc_recovery_artifacts_for_db(x0=const STR* beads_dir, x1=const STR* db_path, x2=DVEC* out_paths) -> 0, or -errno of a folder that can't be read
// (br_doctor.rs 3290). br's recovery folder lies beside the database
FN(doc_recovery_artifacts_for_db)
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] prefix STR, [sp, #96..111] bad_pfx STR, [sp, #112..127] rec_dir STR
    // [sp, #128..143] db_par STR, [sp, #144..167] entries DVEC, [sp, #168..191] SBUF
    // [sp, #192..207] joined STR
    mov x19, x0                     // beads_dir
    mov x20, x1                     // db_path
    mov x21, x2                     // out_paths

    mov x0, x20
    add x1, sp, #80
    bl doc_file_name
    cbnz x0, 1f
    ADDR x9, doc_s_beads_db
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #80]

1:  add x0, sp, #168
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #168
    ADDR x1, doc_s_dot_bad_
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    add x1, sp, #96
    bl doc_sb_to_str

    mov x0, x20
    add x1, sp, #128
    bl doc_parent_dir
    cbnz x0, 9f
    mov x0, #-E_NOENT               // a bare name: its folder is "", which nobody can read
    b 98f

9:  // 1. <db_parent>/.br_recovery entries starting with prefix
    add x0, sp, #128
    ADDR x1, doc_s_br_recovery
    add x2, sp, #112
    bl doc_join_c
    ldr x0, [sp, #112]
    bl doc_stat_is_dir
    cbz x0, 10f
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    ldr x0, [sp, #112]
    add x1, sp, #144
    bl doc_list_dir
    tbnz x0, #63, 98f
    ldp x22, x23, [sp, #144]
2:  cbz x23, 10f
    ldp x0, x1, [x22]
    ldp x2, x3, [sp, #80]
    bl doc_starts_with
    cbz x0, 3f
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [x22]
    add x4, sp, #192
    bl doc_join_path
    mov x0, x21
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0]
3:  add x22, x22, #16
    sub x23, x23, #1
    b 2b

10: // 2. db_parent entries starting with "{prefix}.bad_"
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl doc_list_dir
    tbnz x0, #63, 98f
    ldp x22, x23, [sp, #144]
12: cbz x23, 20f
    ldp x0, x1, [x22]
    ldp x2, x3, [sp, #96]
    bl doc_starts_with
    cbz x0, 13f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x22]
    add x4, sp, #192
    bl doc_join_path
    mov x0, x21
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0]
13: add x22, x22, #16
    sub x23, x23, #1
    b 12b

20: ldp x0, x1, [x21, #DV_PTR]
    cbz x1, 21f
    bl SYM(doc_sort_strs)
    ldp x0, x1, [x21, #DV_PTR]
    bl SYM(doc_dedup_strs)
    str x0, [x21, #DV_LEN]
21: mov x0, #0
    b 99f
98: str xzr, [x21, #DV_LEN]
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret
END(doc_recovery_artifacts_for_db)

// doc_json_closing_brace_pos(x0=p, x1=n, x2=u64* ln_out, x3=u64* col_out)
// Exact match to examining.rt::json_closing_brace_pos (1-based line & UTF-8 char col of last non-ws byte).
doc_json_closing_brace_pos:
    mov x9, x1
1:  cbz x9, 2f
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    cmp w11, #32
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

// doc_dvec_str_sort_dedup(x0=DVEC* v): sorts STR[] ascending and deduplicates adjacent equals in place.
doc_dvec_str_sort_dedup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x19, #DV_PTR]    // arr, n
    cmp x21, #2
    b.lo 9f
    mov x0, x20
    mov x1, x21
    bl SYM(strs_sort)
    mov x22, #1                     // dst_n = 1
    mov x20, #1                     // i = 1
1:  cmp x20, x21
    b.hs 8f
    ldr x9, [x19, #DV_PTR]
    add x10, x9, x20, lsl #4        // &arr[i]
    sub x11, x22, #1
    add x11, x9, x11, lsl #4        // &arr[dst_n - 1]
    ldp x0, x1, [x10]
    ldp x2, x3, [x11]
    bl doc_str_eq
    cbnz x0, 2f
    ldr x9, [x19, #DV_PTR]
    add x10, x9, x20, lsl #4
    add x11, x9, x22, lsl #4
    ldp x0, x1, [x10]
    stp x0, x1, [x11]
    add x22, x22, #1
2:  add x20, x20, #1
    b 1b
8:  str x22, [x19, #DV_LEN]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_extract_jv_str_arr(x0=const JSONV* arr_val, x1=DVEC* out) -> 1 ok, 0 invalid
doc_extract_jv_str_arr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne 9f
    ldp x19, x20, [x0, #JV_A]       // elems, count
    mov x21, x1                     // out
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
    bl doc_vec_grow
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

// doc_read_preservation_marker(x0=const STR* path, x1=u64* preserv_false_out, x2=DVEC* dirty_out, x3=DVEC* hist_out, x4=STR* err_out)
// Exact port of examining.rt::read_preservation_marker. Returns 0 ok, 1 error (*err_out filled).
doc_read_preservation_marker:
    sub sp, sp, #(288 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #96..111]  bytes STR
    // [sp, #112..135] JSONV root (24B)
    // [sp, #136..167] JSONV_ERR (32B)
    // [sp, #168..191] SBUF (24B)
    // [sp, #192..207] tmp STR
    // [sp, #208..215] ln, [sp, #216..223] col
    // [sp, #224..255] out ptrs (preserv_false, dirty, hist, err)
    // [sp, #288..]    stat buf
    mov x19, x0                     // path STR*
    stp x1, x2, [sp, #224]
    stp x3, x4, [sp, #240]
    str xzr, [x1]
    stp xzr, xzr, [x4]

    // lstat(path)
    ldr x0, [x19]
    add x1, sp, #288
    bl doc_lstat
    tbz x0, #63, 1f
    add x1, sp, #192
    bl SYM(error_os)
    ldp x9, x10, [sp, #192]
    ldr x11, [sp, #248]
    stp x9, x10, [x11]
    mov x0, #1
    b 99f

1:  add x9, sp, #288
    DOC_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 81f
    ldr x12, [x9, #STAT_SIZE_OFF]
    mov x13, #16
    lsl x13, x13, #20               // 16 MiB
    cmp x12, x13
    b.hi 81f

    // Read file
    ldr x0, [x19]
    add x1, sp, #96
    bl doc_read_file
    tbz x0, #63, 2f
    add x1, sp, #192
    bl SYM(error_os)
    add x0, sp, #168
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, doc_s_pm_io_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    add x0, sp, #168
    ldr x1, [sp, #248]
    bl doc_sb_to_str
    mov x0, #1
    b 99f

2:  ldr x12, [sp, #104]
    mov x13, #16
    lsl x13, x13, #20
    cmp x12, x13
    b.hi 82f

    // Strict JSON parse
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    add x3, sp, #136
    bl SYM(jsonv_parse)
    cbnz x0, 83f
    ldr x9, [sp, #(112 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 83f

    // Check "outcome" field
    add x0, sp, #112
    ADDR x1, doc_s_pm_k_outcome
    mov x2, #7
    bl SYM(jsonv_get)
    cbnz x0, 3f
    // Missing outcome -> "JSON error: missing field `outcome` at line L column C"
    ldp x0, x1, [sp, #96]
    add x2, sp, #208
    add x3, sp, #216
    bl doc_json_closing_brace_pos
    add x0, sp, #168
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, doc_s_pm_miss_out1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #208]
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, doc_s_pm_col
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #216]
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ldr x1, [sp, #248]
    bl doc_sb_to_str
    mov x0, #1
    b 99f

3:  ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 84f
    ldp x0, x1, [x0, #JV_A]
    ADDR x2, doc_s_pm_v_verfail
    bl doc_str_eq_c
    cbz x0, 84f

    // preservation_verified == false?
    add x0, sp, #112
    ADDR x1, doc_s_pm_k_pver
    mov x2, #21
    bl SYM(jsonv_get)
    cbz x0, 4f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne 4f
    ldr x9, [x0, #JV_A]
    cbnz x9, 4f
    ldr x10, [sp, #224]
    mov x9, #1
    str x9, [x10]

4:  // dirty_preservation_warnings
    add x0, sp, #112
    ADDR x1, doc_s_pm_k_dw
    mov x2, #27
    bl SYM(jsonv_get)
    cbz x0, 5f
    ldr x1, [sp, #232]
    bl doc_extract_jv_str_arr
    cbz x0, 85f

5:  // history_preservation_warnings
    add x0, sp, #112
    ADDR x1, doc_s_pm_k_hw
    mov x2, #29
    bl SYM(jsonv_get)
    cbz x0, 80f
    ldr x1, [sp, #240]
    bl doc_extract_jv_str_arr
    cbz x0, 86f

80: mov x0, #0
    b 99f

81: ADDR x20, doc_s_pm_notreg
    b 89f
82: ADDR x20, doc_s_pm_toobig
    b 89f
83: ADDR x20, doc_s_pm_invjson
    b 89f
84: ADDR x20, doc_s_pm_notfail
    b 89f
85: ADDR x20, doc_s_pm_baddw
    b 89f
86: ADDR x20, doc_s_pm_badhw
89: mov x0, x20
    bl doc_c_len
    ldr x11, [sp, #248]
    stp x20, x0, [x11]
    mov x0, #1
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(288 + STAT_STRUCT)
    ret

// FN(doc_collect_preservation_info)(x0=const DVEC* artifacts, x1=const STR* db_path, x2=DVEC* markers_out, x3=DVEC* dirty_out, x4=DVEC* hist_out)
FN(doc_collect_preservation_info)
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   prefix STR
    // [sp, #96..111]  mpfx STR
    // [sp, #112..135] SBUF
    // [sp, #136..151] fname STR
    // [sp, #152..159] preserv_false (u64)
    // [sp, #160..183] tmp_dw DVEC
    // [sp, #184..207] tmp_hw DVEC
    // [sp, #208..223] err STR
    // [sp, #224..239] msg STR
    ldp x19, x20, [x0, #DV_PTR]     // arr, count
    mov x21, x2                     // markers_out
    mov x22, x3                     // dirty_out
    mov x23, x4                     // hist_out
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    cbz x20, 99f

    mov x0, x1
    add x1, sp, #80
    bl doc_file_name
    cbnz x0, 1f
    ADDR x9, doc_s_beads_db
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #80]
1:  add x0, sp, #112
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #112
    add x1, sp, #96
    bl doc_sb_to_str

2:  cbz x20, 80f
    mov x0, x19
    add x1, sp, #136
    bl doc_file_name
    cbz x0, 39f
    ldp x0, x1, [sp, #136]
    ldp x2, x3, [sp, #96]
    bl doc_starts_with
    cbz x0, 39f
    ldp x0, x1, [sp, #136]
    ADDR x2, doc_s_ver_fail_suf
    bl doc_ends_with_c
    cbz x0, 39f

    // Matching verification-failed marker at x19 (STR*)
    stp xzr, xzr, [sp, #160]
    str xzr, [sp, #176]
    stp xzr, xzr, [sp, #184]
    str xzr, [sp, #200]
    mov x0, x19
    add x1, sp, #152
    add x2, sp, #160
    add x3, sp, #184
    add x4, sp, #208
    bl doc_read_preservation_marker
    cbnz x0, 30f

    // Ok: check preserv_false || !tmp_dw.empty() || !tmp_hw.empty()
    ldr x9, [sp, #152]
    ldr x10, [sp, #(160 + DV_LEN)]
    ldr x11, [sp, #(184 + DV_LEN)]
    orr x9, x9, x10
    orr x9, x9, x11
    cbz x9, 39f

    mov x0, x21
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x19]
    stp x9, x10, [x0]

    // Append tmp_dw -> dirty_out
    ldp x24, x25, [sp, #(160 + DV_PTR)]
21: cbz x25, 22f
    mov x0, x22
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x24], #16
    stp x9, x10, [x0]
    sub x25, x25, #1
    b 21b
22: // Append tmp_hw -> hist_out
    ldp x24, x25, [sp, #(184 + DV_PTR)]
23: cbz x25, 39f
    mov x0, x23
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x24], #16
    stp x9, x10, [x0]
    sub x25, x25, #1
    b 23b

30: // Error reading/parsing marker: push marker + synthetic dirty warning
    mov x0, x21
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x19]
    stp x9, x10, [x0]

    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #112
    ADDR x1, doc_s_pm_unr1
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, doc_s_pm_unr2
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    ADDR x1, doc_s_pm_unr3
    bl SYM(doc_sb_put_c)
    add x0, sp, #112
    add x1, sp, #224
    bl doc_sb_to_str
    mov x0, x22
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #224]
    stp x9, x10, [x0]

39: add x19, x19, #16
    sub x20, x20, #1
    b 2b

80: ldr x9, [x21, #DV_LEN]
    cbz x9, 99f
    mov x0, x22
    bl doc_dvec_str_sort_dedup
    mov x0, x23
    bl doc_dvec_str_sort_dedup

99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret
END(doc_collect_preservation_info)

// doc_push_unread(x0=DVEC* checks, x1=name_cstr, x2=context cstr, x3=-errno) -> 0 or NOT_MINE: br's push_inspection_error, "CONTEXT: I/O error: WHY"
doc_push_unread:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] why STR, [sp, #48..71] SBUF, [sp, #72..87] msg STR
    mov x19, x0
    mov x20, x1
    str x2, [sp, #88]
    mov x0, x3
    add x1, sp, #32
    bl SYM(error_os)
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ldr x1, [sp, #88]
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ADDR x1, doc_s_io_error
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    add x1, sp, #72
    bl doc_sb_to_str
    mov x0, x19
    mov x1, x20
    mov x2, #2
    add x3, sp, #72
    mov x4, #0
    bl SYM(doc_push_check_fid)
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// doc_check_recovery_preservation(x0=const DVEC* artifacts, x1=const STR* db_path, x2=DVEC* checks) -> 0
doc_check_recovery_preservation:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55]   markers DVEC
    // [sp, #56..79]   dirty DVEC
    // [sp, #80..103]  hist DVEC
    // [sp, #104..127] SBUF
    // [sp, #128..143] msg STR
    // [sp, #144..159] det STR
    mov x19, x2                     // checks
    add x2, sp, #32
    add x3, sp, #56
    add x4, sp, #80
    bl SYM(doc_collect_preservation_info)

    ldr x20, [sp, #(32 + DV_LEN)]
    cbz x20, 80f

    // Build message
    add x0, sp, #104
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_pm_chk1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #104
    ADDR x1, doc_s_pm_chk2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    add x1, sp, #128
    bl doc_sb_to_str

    // Build details JSON
    add x0, sp, #104
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #104
    ADDR x1, doc_s_j_pm_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #104
    ADDR x1, doc_s_j_pm_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #(56 + DV_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #104
    ADDR x1, doc_s_j_pm_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #104
    ldp x1, x2, [sp, #(80 + DV_PTR)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #104
    add x1, sp, #144
    bl doc_sb_to_str

    mov x0, x19
    ADDR x1, doc_chk_rec_pres
    mov x2, #2
    add x3, sp, #128
    add x4, sp, #144
    bl SYM(doc_push_check_fid)

80: mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// doc_check_recovery_and_debris(x0=const PREP* prep, x1=DVEC* checks) -> 0 or NOT_MINE
doc_check_recovery_and_debris:
    sub sp, sp, #(416 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119] artifacts DVEC, [sp, #120..143] aged DVEC
    // [sp, #144..167] f_dirs DVEC, [sp, #168..191] f_files DVEC
    // [sp, #192..215] entries DVEC, [sp, #216..239] stack DVEC
    // [sp, #240..255] db_pfx STR, [sp, #256..271] rebuild_pfx STR, [sp, #272..287] path STR
    // [sp, #288..311] SBUF, [sp, #312..327] msg STR, [sp, #328..343] det STR
    // [sp, #344..351] total_bytes, [sp, #352..359] budget, [sp, #360..367] truncated
    // [sp, #368..391] sub_entries DVEC, [sp, #392..407] child_path STR
    // [sp, #416..] stat
    mov x19, x0                     // prep
    mov x20, x1                     // checks

    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    add x0, x19, #PR_BD_P
    add x1, x19, #PR_DBPATH_P
    add x2, sp, #96
    bl SYM(doc_recovery_artifacts_for_db)
    cbz x0, 9f
    mov x21, x0
    mov x3, x0
    mov x0, x20
    ADDR x1, doc_chk_rec_art
    ADDR x2, doc_s_unread_art
    bl doc_push_unread
    cbnz x0, 97f
    mov x0, x20
    ADDR x1, doc_chk_rec_aged
    ADDR x2, doc_s_unread_aged
    mov x3, x21
    bl doc_push_unread
    cbnz x0, 97f
    b 20f

9:  // 1. db.recovery_preservation (if any marker exists -> NOT_MINE)
    add x0, sp, #96
    add x1, x19, #PR_DBPATH_P
    mov x2, x20
    bl doc_check_recovery_preservation
    cbnz x0, 97f

    // 2. db.recovery_artifacts
    ldr x21, [sp, #(96 + DV_LEN)]
    cbnz x21, 10f
    mov x0, x20
    ADDR x1, doc_chk_rec_art
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 15f
10: add x0, sp, #288
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #288
    ADDR x1, doc_s_rec_art1
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_rec_art2
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #312
    bl doc_sb_to_str

    add x0, sp, #288
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #288
    ADDR x1, doc_s_j_rec_arts
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #288
    add x1, sp, #328
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_rec_art
    mov x2, #1
    add x3, sp, #312
    add x4, sp, #328
    bl SYM(doc_push_check_fid)

15: // 3. db.recovery_artifacts.aged (> 30 days)
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    ldp x21, x22, [sp, #96]
151: cbz x22, 153f                   // beside the traces of a failed rebuild br calls nothing aged
    mov x0, x21
    add x1, sp, #240
    bl doc_file_name
    cbz x0, 152f
    ldp x0, x1, [sp, #240]
    ADDR x2, doc_s_pm_rebfail_mid
    bl doc_contains_c
    cbnz x0, 18f
    ldp x0, x1, [sp, #240]
    ADDR x2, doc_s_ver_fail_suf
    bl doc_ends_with_c
    cbnz x0, 18f
152: add x21, x21, #16
    sub x22, x22, #1
    b 151b
153: ldp x21, x22, [sp, #96]
16: cbz x22, 18f
    ldr x0, [x21]
    add x1, sp, #416
    bl SYM(sys_stat)
    tbnz x0, #63, 17f
    add x0, sp, #416
    ldr x1, [x19, #PR_NOW_SEC]
    ldr x2, [x19, #PR_NOW_NS]
    NUMBER w3, RECOVERY_AGED_TTL_SECS
    bl doc_age_gt_from_stat
    cbz x0, 17f
    add x0, sp, #120
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [x21]
    stp x9, x10, [x0]
17: add x21, x21, #16
    sub x22, x22, #1
    b 16b

18: ldr x21, [sp, #(120 + DV_LEN)]
    cbnz x21, 19f
    mov x0, x20
    ADDR x1, doc_chk_rec_aged
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 20f
19: add x0, sp, #288
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #288
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_rec_aged_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #312
    bl doc_sb_to_str

    add x0, sp, #288
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #288
    ADDR x1, doc_s_j_rec_arts
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    ldp x1, x2, [sp, #120]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #288
    ADDR x1, doc_s_j_ttl_30
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #328
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_rec_aged
    mov x2, #1
    add x3, sp, #312
    add x4, sp, #328
    bl SYM(doc_push_check_fid)

20: // 4. db.foreign_recovery_debris
    stp xzr, xzr, [sp, #144]        // f_dirs
    str xzr, [sp, #160]
    stp xzr, xzr, [sp, #168]        // f_files
    str xzr, [sp, #184]
    str xzr, [sp, #344]             // total_bytes = 0
    mov x9, #FOREIGN_DEBRIS_SCAN_LIMIT
    str x9, [sp, #352]              // budget = 4096
    str xzr, [sp, #360]             // truncated = 0

    add x0, x19, #PR_DBPATH_P
    add x1, sp, #240
    bl doc_file_name
    cbnz x0, 21f
    ADDR x9, doc_s_beads_db
    mov x0, x9
    bl doc_c_len
    stp x9, x0, [sp, #240]
21: add x0, sp, #288
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #288
    ldp x1, x2, [sp, #240]
    bl SYM(doc_sb_put)
    add x0, sp, #288
    ADDR x1, doc_s_dot_rebuild_
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #256
    bl doc_sb_to_str

    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    ldr x0, [x19, #PR_BD_P]
    add x1, sp, #192
    bl doc_list_dir
    tbnz x0, #63, 40f
    ldp x21, x22, [sp, #192]
22: cbz x22, 40f
    ldp x0, x1, [x19, #PR_BD_P]
    ldp x2, x3, [x21]
    add x4, sp, #272
    bl doc_join_path
    ldr x0, [sp, #272]
    add x1, sp, #416
    bl doc_lstat
    tbnz x0, #63, 39f
    add x9, sp, #416
    DOC_LOAD_MODE w23, x9
    and w23, w23, #S_IFMT
    cmp w23, #S_IFDIR
    b.eq 25f
    cmp w23, #S_IFREG
    b.ne 39f
    // Regular file starting with "{prefix}.rebuild_"
    ldp x0, x1, [x21]
    ldp x2, x3, [sp, #256]
    bl doc_starts_with
    cbz x0, 39f
    ldr x0, [sp, #272]
    add x1, sp, #416
    bl SYM(sys_stat)
    tbnz x0, #63, 24f
    ldr x9, [sp, #(416 + STAT_SIZE_OFF)]
    ldr x10, [sp, #344]
    add x10, x10, x9
    str x10, [sp, #344]
24: add x0, sp, #168
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x0]
    b 39f

25: // Directory: !starts_with(".br_") && (starts_with("recovery") || starts_with("snapshot") || starts_with(".beads_snap"))
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_br_
    bl doc_starts_with_c
    cbnz x0, 39f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_recovery
    bl doc_starts_with_c
    cbnz x0, 26f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_snapshot
    bl doc_starts_with_c
    cbnz x0, 26f
    ldp x0, x1, [x21]
    ADDR x2, doc_s_dot_beads_snap
    bl doc_starts_with_c
    cbz x0, 39f

26: // Walk directory with stack respecting budget
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
    add x0, sp, #216
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x0]
27: ldr x9, [sp, #(216 + DV_LEN)]
    cbz x9, 38f
    sub x9, x9, #1
    str x9, [sp, #(216 + DV_LEN)]
    ldr x10, [sp, #(216 + DV_PTR)]
    add x10, x10, x9, lsl #4
    ldp x24, x25, [x10]             // cur_dir STR
    stp xzr, xzr, [sp, #368]
    str xzr, [sp, #384]
    mov x0, x24
    add x1, sp, #368
    bl doc_list_dir
    tbnz x0, #63, 27b
    ldp x26, x27, [sp, #368]
28: cbz x27, 27b
    ldr x9, [sp, #352]              // budget
    cbnz x9, 29f
    mov x10, #1
    str x10, [sp, #360]             // truncated = 1
    b 27b
29: sub x9, x9, #1
    str x9, [sp, #352]
    mov x0, x24
    mov x1, x25
    ldp x2, x3, [x26]
    add x4, sp, #392
    bl doc_join_path
    ldr x0, [sp, #392]
    add x1, sp, #416
    bl doc_lstat
    tbnz x0, #63, 35f
    add x9, sp, #416
    DOC_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 30f
    cmp w10, #S_IFREG
    b.ne 35f
    ldr x9, [sp, #(416 + STAT_SIZE_OFF)]
    ldr x10, [sp, #344]
    add x10, x10, x9
    str x10, [sp, #344]
    b 35f
30: add x0, sp, #216
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #392]
    stp x9, x10, [x0]
35: add x26, x26, #16
    sub x27, x27, #1
    b 28b

38: add x0, sp, #144
    mov x1, #16
    bl doc_vec_grow
    ldp x9, x10, [sp, #272]
    stp x9, x10, [x0]

39: add x21, x21, #16
    sub x22, x22, #1
    b 22b

40: ldp x0, x1, [sp, #144]
    cbz x1, 41f
    bl SYM(doc_sort_strs)
41: ldp x0, x1, [sp, #168]
    cbz x1, 42f
    bl SYM(doc_sort_strs)
42: ldr x21, [sp, #(144 + DV_LEN)]  // f_dirs.len
    ldr x22, [sp, #(168 + DV_LEN)]  // f_files.len
    orr x9, x21, x22
    cbnz x9, 45f
    mov x0, x20
    ADDR x1, doc_chk_for_debris
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 88f

45: // tenths = (total_bytes * 10 + 524288) / 1048576
    ldr x23, [sp, #344]             // total_bytes
    mov x9, #10
    mul x10, x23, x9
    mov x11, #524288
    add x10, x10, x11
    lsr x24, x10, #20               // tenths
    udiv x25, x24, x9               // mb_whole
    msub x26, x25, x9, x24          // mb_frac

    add x0, sp, #288
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #288
    add x1, x21, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_fd_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_fd_dir1
    ADDR x2, doc_s_fd_dir2
    cmp x21, #1
    csel x1, x1, x2, eq
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_fd_msg2
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #360]
    cbz x9, 46f
    add x0, sp, #288
    ADDR x1, doc_s_at_least_sp
    bl SYM(doc_sb_put_c)
46: add x0, sp, #288
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #288
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_fd_msg3
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #312
    bl doc_sb_to_str

    add x0, sp, #288
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #288
    ADDR x1, doc_s_j_fd_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #288
    ADDR x1, doc_s_j_fd_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #288
    ADDR x1, doc_s_j_bytes
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #288
    ADDR x1, doc_s_j_fd_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    ldr x1, [sp, #360]
    bl doc_sb_put_bool
    add x0, sp, #288
    ADDR x1, doc_s_j_fd_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #288
    add x1, sp, #328
    bl doc_sb_to_str

    mov x0, x20
    ADDR x1, doc_chk_for_debris
    mov x2, #0
    add x3, sp, #312
    add x4, sp, #328
    bl SYM(doc_push_check_fid)

88: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(416 + STAT_STRUCT)
    ret

// doc_load_strict_workflow_statuses(x0=const STR* beads_dir, x1=STR** out_arr, x2=uint64_t* out_cnt) -> 0 or NOT_MINE
// The statuses of a strict workflow; none if it isn't strict; or, when policy.yaml can't be used, one STR with the reason, and -1 as the count.
.p2align 2
doc_load_strict_workflow_statuses:
    sub sp, sp, #(96 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #64..71] POLICY *, [sp, #96..] a SETUP with the folder alone
    mov x19, x1                     // out_arr
    mov x20, x2                     // out_cnt
    mov x21, x0                     // beads_dir
    str xzr, [x19]
    str xzr, [x20]
    add x0, sp, #96
    mov x9, #0
1:  str xzr, [x0, x9]
    add x9, x9, #8
    cmp x9, #SU_SIZE
    b.lo 1b
    ldp x9, x10, [x21]
    stp x9, x10, [sp, #(96 + SU_DIR)]
    str xzr, [sp, #64]
    mov x0, #1
    bl SYM(error_quiet)
    add x0, sp, #96
    add x1, sp, #64
    bl SYM(policy_load)
    mov x22, x0
    mov x0, #0
    bl SYM(error_quiet)
    cbz x22, 5f
    tbnz x22, #63, 97f
    mov x0, #16
    bl SYM(arena_alloc)
    str x0, [x19]
    bl SYM(error_words)
    mov x9, #-1
    str x9, [x20]
    b 80f
5:  ldr x21, [sp, #64]
    cbz x21, 80f
    mov x0, x21
    bl SYM(policy_is_strict)
    cbz x0, 80f
    mov x0, x21
    mov x1, x19
    bl SYM(policy_statuses)
    str x0, [x20]
80: mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + SU_SIZE)
    ret

// ============================================================================
// SECTION 6: Anomalies Merger, Report Renderer, Flat Driver & FN(cmd_doctor)
// ============================================================================

// doc_is_quick_suppressed(x0=p, x1=n) -> 1 if suppressed under --quick, else 0
doc_is_quick_suppressed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, doc_quick_sup_tbl
1:  ldr x2, [x21], #8
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl doc_str_eq_c
    cbnz x0, 8f
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// doc_add_check_anomalies(x0=DVEC* anomalies, x1=const DVEC* checks)
// Core examining.rt `add_check_anomalies` (6 check->anomaly mappings; deduped by doc_push_anomaly).
doc_add_check_anomalies:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF, [sp, #88..103] msg STR
    mov x19, x0                     // anomalies
    ldp x20, x21, [x1, #DV_PTR]     // checks ptr, count

1:  cbz x21, 99f
    ldr x22, [x20, #CHK_STATUS]
    // 1. db.exists && status == 2
    cmp x22, #2
    b.ne 10f
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_db_exists
    bl doc_str_eq_c
    cbz x0, 2f
    mov x0, x19
    ADDR x1, doc_s_ano_db_missing
    mov x2, #2
    ADDR x3, doc_s_ano_db_missing_msg
    bl doc_push_anomaly_c
    b 89f

2:  // 2. jsonl.parse && status == 2
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_jsonl_parse
    bl doc_str_eq_c
    cbz x0, 3f
    add x0, sp, #64
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_ano_jp_pfx
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x20, #CHK_MSG_P]
    cbz x1, 21f
    add x0, sp, #64
    bl SYM(doc_sb_put)
21: add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str
    mov x0, x19
    ADDR x1, doc_s_ano_jp_code
    mov x2, #3
    add x3, sp, #88
    bl SYM(doc_push_anomaly)
    b 89f

3:  // 3. sync_conflict_markers && status == 2
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_sync_cm
    bl doc_str_eq_c
    cbz x0, 4f
    mov x0, x19
    ADDR x1, doc_s_ano_jl_cm
    mov x2, #3
    ADDR x3, doc_s_ano_jl_cm_msg
    bl doc_push_anomaly_c
    b 89f

4:  // 4. db.recovery_preservation && status == 2
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_rec_pres
    bl doc_str_eq_c
    cbz x0, 5f
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_ano_pres_pfx
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x20, #CHK_MSG_P]
    cbz x1, 41f
    add x0, sp, #64
    bl SYM(doc_sb_put)
41: add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str
    mov x0, x19
    ADDR x1, doc_s_ano_pres_code
    mov x2, #3
    add x3, sp, #88
    bl SYM(doc_push_anomaly)
    b 89f

5:  // 5. db.sidecars && status == 2
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_db_sidecars
    bl doc_str_eq_c
    cbz x0, 89f
    // Check if msg contains "rollback journal"
    ldp x0, x1, [x20, #CHK_MSG_P]
    cbz x0, 51f
    ADDR x2, doc_s_rollback_jrn
    bl doc_contains_c
    cbz x0, 51f
    mov x0, x19
    ADDR x1, doc_s_ano_jrn
    mov x2, #1
    ADDR x3, doc_s_ano_jrn_msg
    bl doc_push_anomaly_c
    b 89f

51: // sidecar_anomaly: check det for "\"WAL sidecar" and "\"SHM sidecar"
    mov x23, #0                     // wal_f
    mov x24, #0                     // shm_f
    ldp x0, x1, [x20, #CHK_DET_P]
    cbz x0, 52f
    ADDR x2, doc_s_q_wal_sc
    bl doc_contains_c
    mov x23, x0
    ldp x0, x1, [x20, #CHK_DET_P]
    ADDR x2, doc_s_q_shm_sc
    bl doc_contains_c
    mov x24, x0
52: orr x9, x23, x24
    cbnz x9, 54f
    // Fallback to drop_ws(msg) starts with "WAL sidecar" / "SHM sidecar"
    ldp x0, x1, [x20, #CHK_MSG_P]
    cbz x0, 54f
    add x2, sp, #88
    bl doc_trim_ascii
    ldp x0, x1, [sp, #88]
    ADDR x2, doc_s_wal_sc
    bl doc_starts_with_c
    mov x23, x0
    ldp x0, x1, [sp, #88]
    ADDR x2, doc_s_shm_sc
    bl doc_starts_with_c
    mov x24, x0
54: add x0, sp, #64
    mov x1, #96
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_ano_sc_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x23
    bl doc_sb_put_bool
    add x0, sp, #64
    ADDR x1, doc_s_ano_sc_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl doc_sb_put_bool
    add x0, sp, #64
    mov w1, #')'
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str
    mov x0, x19
    ADDR x1, doc_s_ano_sidecar_mm
    mov x2, #1
    add x3, sp, #88
    bl SYM(doc_push_anomaly)
    b 89f

10: // 6. db.recovery_artifacts.aged && status == 1
    cmp x22, #1
    b.ne 89f
    ldp x0, x1, [x20, #CHK_NAME_P]
    ADDR x2, doc_chk_rec_aged
    bl doc_str_eq_c
    cbz x0, 89f
    mov x0, x19
    ADDR x1, doc_s_ano_stale_rec
    mov x2, #1
    ADDR x3, doc_s_ano_stale_rec_msg
    bl doc_push_anomaly_c

89: add x20, x20, #CHK_SIZE
    sub x21, x21, #1
    b 1b

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// doc_severity_word(x0=sev 0..3) -> cstr
doc_severity_word:
    cmp x0, #0
    b.ne 1f
    ADDR x0, doc_s_healthy
    ret
1:  cmp x0, #1
    b.ne 2f
    ADDR x0, doc_s_degraded
    ret
2:  cmp x0, #2
    b.ne 3f
    ADDR x0, doc_s_recoverable
    ret
3:  ADDR x0, doc_s_unsafe
    ret

// doc_status_lower(x0=st 0..2) -> cstr
doc_status_lower:
    cmp x0, #0
    b.ne 1f
    ADDR x0, doc_s_ok
    ret
1:  cmp x0, #1
    b.ne 2f
    ADDR x0, doc_s_warn
    ret
2:  ADDR x0, doc_s_error
    ret

// doc_status_upper(x0=st 0..2) -> cstr
doc_status_upper:
    cmp x0, #0
    b.ne 1f
    ADDR x0, doc_s_OK
    ret
1:  cmp x0, #1
    b.ne 2f
    ADDR x0, doc_s_WARN
    ret
2:  ADDR x0, doc_s_ERROR
    ret

// doc_sb_put_engine_files(x0=SBUF*, x1=const ENGINE_FILE* arr, x2=count)
doc_sb_put_engine_files:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sb
    mov x20, x1                     // arr
    mov x21, x2                     // count
    mov x22, #0                     // idx
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    mov x0, x19
    mov w1, #','
    bl SYM(doc_sb_byte)
2:  mov x0, x19
    ADDR x1, doc_s_j_ef_file
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #EF_FILE_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, doc_s_j_bytes
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #EF_BYTES]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, doc_s_j_ef_age
    bl SYM(doc_sb_put_c)
    ldr x1, [x20, #EF_AGE_S]
    tbnz x1, #63, 3f
    mov x0, x19
    bl SYM(doc_sb_u64)
    b 4f
3:  mov x0, x19
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)
4:  mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x20, x20, #EF_SIZE
    add x22, x22, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// doc_render_no_workspace(x0=is_json, x1=is_quiet) -> exit 66
FN(doc_render_no_workspace)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] SBUF
    mov x19, x0                     // is_json
    mov x20, x1                     // is_quiet
    add x0, sp, #32
    mov x1, #256
    bl SYM(doc_sb_init)
    cbnz x19, 10f
    cbnz x20, 80f                   // quiet plain -> empty stdout!
    add x0, sp, #32
    ADDR x1, doc_s_nowk_text
    bl SYM(doc_sb_put_c)
    b 70f
10: add x0, sp, #32
    ADDR x1, doc_s_nowk_json
    bl SYM(doc_sb_put_c)
70: ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
80: mov x0, #66
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(doc_render_no_workspace)

// FN(doc_put_check)(x0 = SBUF *, x1 = const CHK_ITEM *): the check as the report's JSON has it
FN(doc_put_check)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, doc_s_rj_chk_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #CHK_NAME_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, doc_s_rj_chk_2
    bl SYM(doc_sb_put_c)
    ldr x0, [x20, #CHK_STATUS]
    bl doc_status_lower
    mov x1, x0
    mov x0, x19
    bl SYM(doc_sb_jstr_c)
    ldr x9, [x20, #CHK_MSG_P]
    cbz x9, 1f
    mov x0, x19
    ADDR x1, doc_s_rj_ano_3
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #CHK_MSG_P]
    bl SYM(doc_sb_jstr)
1:  ldr x9, [x20, #CHK_DET_P]
    cbz x9, 2f
    mov x0, x19
    ADDR x1, doc_s_rj_chk_det
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x20, #CHK_DET_P]
    bl SYM(doc_sb_put)
    mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
2:  mov x0, x19
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(doc_put_check)

// doc_render_report, without health and engine where x4 is 0 (x0=mode (0 plain, 1 json, 2 rich), x1=is_quiet, x2=is_quick, x3=const ENGINE* eng_or_0, x4=const DVEC* anomalies, x5=const DVEC* checks) -> exit status (0 or 1) or NOT_MINE
doc_render_report:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119] shown DVEC (of CHK_ITEM*), [sp, #120..143] SBUF
    // [sp, #144] mode (0 plain, 1 json, 2 rich), [sp, #152] is_quiet, [sp, #160] eng_or_0, [sp, #168] anomalies
    str x0, [sp, #144]
    str x1, [sp, #152]
    str x3, [sp, #160]
    str x4, [sp, #168]
    mov x19, x2                     // is_quick
    mov x20, x5                     // checks DVEC*

    // 1. Filter shown = kept_checks(is_quick, checks) & compute is_ok = !has_non_ok(shown)
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    mov x21, #1                     // is_ok = 1
    ldp x22, x23, [x20, #DV_PTR]
1:  cbz x23, 5f
    cbz x19, 2f
    ldp x0, x1, [x22, #CHK_NAME_P]
    bl doc_is_quick_suppressed
    cbnz x0, 3f
2:  add x0, sp, #96
    mov x1, #8
    bl doc_vec_grow
    str x22, [x0]
    ldr x9, [x22, #CHK_STATUS]
    ldr x10, [sp, #144]
    cmp x10, #3
    b.ne 25f
    cmp x9, #2
    b.ne 3f
    mov x21, #0
    b 3f
25: cbz x9, 3f
    mov x21, #0
3:  add x22, x22, #CHK_SIZE
    sub x23, x23, #1
    b 1b

5:  // 2. Compute max_severity over anomalies
    mov x24, #0
    ldr x9, [sp, #168]
    cbz x9, 71f
    ldp x22, x23, [x9, #DV_PTR]
    mov x24, #0                     // max_sev
6:  cbz x23, 7f
    ldr x10, [x22, #ANO_SEV]
    cmp x10, x24
    csel x24, x10, x24, hi
    add x22, x22, #ANO_SIZE
    sub x23, x23, #1
    b 6b
7:  mov x0, x24
    bl doc_severity_word
    mov x24, x0                     // health_word cstr

71: ldr x9, [sp, #144]              // mode: 0 plain, 1 json, 2 rich, 3 repair-json, 4 repair-rich
    cmp x9, #1
    b.eq 20f
    cmp x9, #3
    b.eq 20f
    cmp x9, #4
    b.eq 72f
    cmp x9, #2
    b.ne 8f
72: // ---- Rich TTY Report ----
    lsr x0, x9, #1                  // no_workspace = 0
    and x0, x0, #2
    mov x1, x24                     // health_word cstr
    add x2, sp, #96                 // shown DVEC* of CHECK_ITEM*
    bl SYM(doc_render_rich)
    b 89f
8:  ldr x9, [sp, #152]              // is_quiet
    cbnz x9, 80f                    // quiet plain -> empty stdout

    // ---- Plain Text Report ----
    add x0, sp, #120
    mov x1, #4096
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_rep_txt_name
    bl SYM(doc_sb_put_c)
    cbz x24, 15f
    add x0, sp, #120
    ADDR x1, doc_s_rep_txt_hdr
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov w1, #10
    bl SYM(doc_sb_byte)

    // Optional ENGINE summary line
    ldr x25, [sp, #160]
    cbz x25, 15f
    add x0, sp, #120
    ADDR x1, doc_s_rep_eng_a
    bl SYM(doc_sb_put_c)
    ldp x26, x27, [x25, #(ENG_SIDECARS + DV_PTR)]
    cbnz x27, 11f
    add x0, sp, #120
    ADDR x1, doc_s_none
    bl SYM(doc_sb_put_c)
    b 13f
11: mov x28, #0
12: cmp x28, x27
    b.hs 13f
    cbz x28, 121f
    add x0, sp, #120
    ADDR x1, doc_s_comma_sp
    bl SYM(doc_sb_put_c)
121:
    // after_last('/', file)
    ldp x9, x10, [x26, #EF_FILE_P]
    mov x11, x10
122:
    cbz x11, 123f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    CMP_SEP w13
    b.eq 123f
    mov x11, x12
    b 122b
123:
    add x1, x9, x11
    sub x2, x10, x11
    add x0, sp, #120
    bl SYM(doc_sb_put)
    add x26, x26, #EF_SIZE
    add x28, x28, #1
    b 12b

13: add x0, sp, #120
    ADDR x1, doc_s_semi_sp
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #ENG_HAS_LEASE]
    cbnz x9, 131f
    ADDR x1, doc_s_lease_none
    b 134f
131:
    ldr x9, [x25, #(ENG_LEASE + OL_HELD)]
    cmp x9, #2
    b.ne 132f
    ADDR x1, doc_s_lease_held
    b 134f
132:
    cmp x9, #1
    b.ne 133f
    ADDR x1, doc_s_lease_free
    b 134f
133:
    ADDR x1, doc_s_lease_pres
134:
    add x0, sp, #120
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, doc_s_rep_eng_rec
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldr x1, [x25, #(ENG_RECOVERY + DV_LEN)]
    bl SYM(doc_sb_u64)
    ldr x9, [x25, #ENG_TRUNCATED]
    cbz x9, 135f
    add x0, sp, #120
    mov w1, #'+'
    bl SYM(doc_sb_byte)
135:
    add x0, sp, #120
    mov w1, #10
    bl SYM(doc_sb_byte)

15: // Check rows
    ldp x26, x27, [sp, #96]
16: cbz x27, 70f
    ldr x28, [x26], #8
    ldr x0, [x28, #CHK_STATUS]
    bl doc_status_upper
    mov x1, x0
    add x0, sp, #120
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov w1, #' '
    bl SYM(doc_sb_byte)
    add x0, sp, #120
    ldp x1, x2, [x28, #CHK_NAME_P]
    bl SYM(doc_sb_put)
    ldr x9, [x28, #CHK_MSG_P]
    cbz x9, 17f
    add x0, sp, #120
    ADDR x1, doc_s_colon_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x28, #CHK_MSG_P]
    bl SYM(doc_sb_put)
17: add x0, sp, #120
    mov w1, #10
    bl SYM(doc_sb_byte)
    sub x27, x27, #1
    b 16b

20: // ---- JSON Report ----
    add x0, sp, #120
    mov x1, #8192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, doc_s_rj_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x21
    bl doc_sb_put_bool
    cbz x24, 251f
    add x0, sp, #120
    ADDR x1, doc_s_rj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    ADDR x9, SYM(g_repair_unkept)
    ldr x9, [x9, #16]
    ADDR x1, doc_s_rj_3
    ADDR x10, doc_s_rj_3k
    cmp x9, #0
    csel x1, x1, x10, eq
    add x0, sp, #120
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #120
    ADDR x1, doc_s_rj_4
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #168]
    ldr x1, [x9, #DV_LEN]
    add x0, sp, #120
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, doc_s_rj_5
    bl SYM(doc_sb_put_c)

    // Anomalies array
    ldr x9, [sp, #168]
    ldp x26, x27, [x9, #DV_PTR]
    mov x28, #0
21: cmp x28, x27
    b.hs 25f
    cbz x28, 22f
    add x0, sp, #120
    mov w1, #','
    bl SYM(doc_sb_byte)
22: add x0, sp, #120
    ADDR x1, doc_s_rj_ano_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x26, #ANO_CODE_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_rj_ano_2
    bl SYM(doc_sb_put_c)
    ldr x0, [x26, #ANO_SEV]
    bl doc_severity_word
    mov x1, x0
    add x0, sp, #120
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #120
    ADDR x1, doc_s_rj_ano_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x26, #ANO_MSG_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x26, x26, #ANO_SIZE
    add x28, x28, #1
    b 21b

251:
    add x0, sp, #120
    ADDR x1, doc_s_rj_only
    bl SYM(doc_sb_put_c)
    b 252f
25: add x0, sp, #120
    ADDR x1, doc_s_rj_checks
    bl SYM(doc_sb_put_c)
252:

    // Checks array
    ldp x26, x27, [sp, #96]
    mov x25, #0
26: cmp x25, x27
    b.hs 30f
    cbz x25, 27f
    add x0, sp, #120
    mov w1, #','
    bl SYM(doc_sb_byte)
27: ldr x1, [x26, x25, lsl #3]
    add x0, sp, #120
    bl SYM(doc_put_check)
    add x25, x25, #1
    b 26b

30: add x0, sp, #120
    mov w1, #']'
    bl SYM(doc_sb_byte)

    // Optional engine block
    ldr x25, [sp, #160]
    cbz x25, 39f
    add x0, sp, #120
    ADDR x1, doc_s_rj_eng_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x25, #ENG_DB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_rj_eng_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x25, #(ENG_SIDECARS + DV_PTR)]
    bl doc_sb_put_engine_files
    add x0, sp, #120
    ADDR x1, doc_s_rj_eng_3
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #ENG_HAS_LEASE]
    cbnz x9, 32f
    add x0, sp, #120
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)
    b 36f
32: add x0, sp, #120
    ADDR x1, doc_s_j_ef_file
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x25, #(ENG_LEASE + OL_FILE_P)]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, doc_s_j_ef_age
    bl SYM(doc_sb_put_c)
    ldr x1, [x25, #(ENG_LEASE + OL_AGE_S)]
    tbnz x1, #63, 33f
    add x0, sp, #120
    bl SYM(doc_sb_u64)
    b 34f
33: add x0, sp, #120
    ADDR x1, doc_s_null
    bl SYM(doc_sb_put_c)
34: add x0, sp, #120
    ADDR x1, doc_s_rj_eng_held
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #(ENG_LEASE + OL_HELD)]
    cbz x9, 341f
    cmp x9, #1
    b.eq 342f
    ADDR x1, doc_s_true
    b 343f
341:
    ADDR x1, doc_s_null
    b 343f
342:
    ADDR x1, doc_s_false
343:
    add x0, sp, #120
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov w1, #'}'
    bl SYM(doc_sb_byte)

36: add x0, sp, #120
    ADDR x1, doc_s_rj_eng_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [x25, #(ENG_RECOVERY + DV_PTR)]
    bl doc_sb_put_engine_files
    add x0, sp, #120
    ADDR x1, doc_s_rj_eng_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldr x1, [x25, #ENG_TRUNCATED]
    bl doc_sb_put_bool
    add x0, sp, #120
    mov w1, #'}'
    bl SYM(doc_sb_byte)

39: add x0, sp, #120
    ADDR x1, doc_s_rj_end
    bl SYM(doc_sb_put_c)

70: ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
80: cmp x21, #0
    cset x0, eq                     // 0 if ok, 1 if findings
89: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// doc_push_broken(x0=DVEC* checks, x1=const u64 *its texts, x2=const STR* path, x3=const STR* err): the warning about a file of settings that can't be read
doc_push_broken:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #64..87] SBUF, [sp, #88..103] msg STR, [sp, #104..119] det STR, [sp, #120..135] fix STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldr x1, [x20, #8]
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x22]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ldr x1, [x20, #16]
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #88
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_br_open
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ldr x1, [x20, #32]
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    add x1, sp, #120
    bl doc_sb_to_str

    add x0, sp, #64
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ldr x1, [x20, #24]
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x22]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    ADDR x1, doc_br_fix
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #120]
    bl SYM(doc_sb_jstr)
    add x0, sp, #64
    add x1, sp, #104
    bl doc_sb_to_str

    mov x0, x19
    ldr x1, [x20]
    mov x2, #1
    add x3, sp, #88
    add x4, sp, #104
    bl SYM(doc_push_check_fid)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// doc_push_not_utf8(x0=DVEC* checks, x1=name cstr, x2=message cstr, x3=const STR* path): what br says when it can't read the file as a text
doc_push_not_utf8:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] SBUF, [sp, #72..87] msg STR, [sp, #88..103] det STR
    mov x19, x0
    mov x20, x1
    mov x21, x3
    str x2, [sp, #72]
    mov x0, x2
    bl doc_c_len
    str x0, [sp, #80]
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x21]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    add x1, sp, #88
    bl doc_sb_to_str
    mov x0, x19
    mov x1, x20
    mov x2, #1
    add x3, sp, #72
    add x4, sp, #88
    bl SYM(doc_push_check_fid)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// doc_push_empty_metadata(x0=DVEC* checks, x1=const STR* path)
doc_push_empty_metadata:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] SBUF, [sp, #56..71] msg STR, [sp, #72..87] det STR, [sp, #88..103] fix STR
    mov x19, x0
    mov x20, x1
    add x0, sp, #32
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, doc_br_emp2
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #32
    ADDR x1, doc_br_emp3
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    add x1, sp, #88
    bl doc_sb_to_str
    add x0, sp, #32
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #32
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    ADDR x1, doc_br_emp1
    bl SYM(doc_sb_put_c)
    add x0, sp, #32
    ldp x1, x2, [sp, #88]
    bl SYM(doc_sb_jstr)
    add x0, sp, #32
    add x1, sp, #72
    bl doc_sb_to_str
    ADDR x0, doc_br_emp0
    str x0, [sp, #56]
    bl doc_c_len
    str x0, [sp, #64]
    mov x0, x19
    ADDR x1, doc_chk_metadata_json
    mov x2, #1
    add x3, sp, #56
    add x4, sp, #72
    bl SYM(doc_push_check_fid)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// doc_startup_failed(x0=const STR* beads_dir, x1=is_json, x2=is_quiet) -> 1, or NOT_MINE
// `resolve_paths` has failed: two lines about config.yaml and metadata.json, one with its error, and nothing else is looked at. Nothing is locked or written
FN(doc_startup_failed)
    sub sp, sp, #592
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #64..271] PREP, [sp, #272..335] META_INFO, [sp, #336..359] checks DVEC, [sp, #360..375] path STR, [sp, #376..391] body STR
    // [sp, #392..407] the error, [sp, #408..431] SBUF, [sp, #432..463] JSONV_ERR, its STR first, or SETUP to #559, [sp, #560..575] msg STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x1, [x19]
    add x0, sp, #432
    bl SYM(setup_settings_of)
    cmp x0, #1
    b.ne 97f
    add x0, sp, #392
    bl SYM(error_words)
    add x9, sp, #64
    mov x10, #(208 + 64 + 24)
1:  str xzr, [x9], #8
    subs x10, x10, #8
    b.ne 1b
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #(64 + PR_BD_P)]
    add x9, sp, #272
    str x9, [sp, #(64 + PR_META)]

    // config.yaml: the first of these two checks
    add x0, sp, #64
    add x1, sp, #336
    bl doc_check_config_yaml_and_unknown
    cbnz x0, 97f
    mov x9, #1
    str x9, [sp, #(336 + DV_LEN)]

    // metadata.json
    mov x0, x19
    add x1, sp, #272
    bl SYM(doc_read_metadata_json)
    cbnz x0, 3f
    add x0, sp, #64
    add x1, sp, #336
    bl doc_check_metadata_json
    b 4f
3:  mov x0, x19
    ADDR x1, doc_s_metadata_json
    add x2, sp, #360
    bl doc_join_c
    ldr x0, [sp, #360]
    add x1, sp, #376
    bl doc_read_file
    tbnz x0, #63, 97f
    ldp x0, x1, [sp, #376]
    cbz x1, 31f
    bl SYM(k_utf8)
    cbnz x0, 31f
    add x0, sp, #336
    ADDR x1, doc_chk_metadata_json
    ADDR x2, doc_br_noread2
    add x3, sp, #360
    bl doc_push_not_utf8
    b 4f
31: ldp x0, x1, [sp, #376]
    bl doc_is_blank
    cbz x0, 32f
    add x0, sp, #336
    add x1, sp, #360
    bl doc_push_empty_metadata
    b 4f
32: ldp x0, x1, [sp, #376]
    add x2, sp, #408
    add x3, sp, #432
    bl SYM(jsonv_parse)
    cbz x0, 97f
    ldr x9, [sp, #432]
    cbz x9, 97f
    add x0, sp, #336
    ADDR x1, doc_broken_metadata
    add x2, sp, #360
    add x3, sp, #432
    bl doc_push_broken

4:  add x0, sp, #408
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #408
    ADDR x1, doc_br_failed
    bl SYM(doc_sb_put_c)
    add x0, sp, #408
    ldp x1, x2, [sp, #392]
    bl SYM(doc_sb_put)
    add x0, sp, #408
    add x1, sp, #560
    bl doc_sb_to_str
    add x0, sp, #336
    ADDR x1, doc_br_metadata
    mov x2, #2
    add x3, sp, #560
    mov x4, #0
    bl SYM(doc_push_check_fid)

    mov x0, #1
    cbnz x20, 6f
    mov x0, #0
    cbnz x21, 6f
    bl SYM(rich_mode)
    tbnz x0, #63, 97f
    cmp x0, #0
    mov x9, #2
    csel x0, x9, xzr, ne
6:  mov x1, x21
    mov x2, #0
    mov x3, #0
    mov x4, #0
    add x5, sp, #336
    bl doc_render_report
    b 99f
97: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #592
    ret
END(doc_startup_failed)

// doc_run_flat(x0=flags_bits DFB_*, x1=const char* cli_db_or_0, x2=DVEC* checks_out_or_0) -> status or NOT_MINE
doc_run_flat:
    sub sp, sp, #960
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..303]   PREP (208B)
    // [sp, #304..367]  META_INFO (64B)
    // [sp, #368..479]  ENGINE (112B)
    // [sp, #480..503]  checks DVEC (24B)
    // [sp, #504..527]  anomalies DVEC (24B)
    // [sp, #528..551]  local_routes DVEC (24B)
    // [sp, #552..559]  has_valid_routes
    // [sp, #560..575]  tmp_path STR
    // [sp, #576..591]  sl_detail STR
    // [sp, #592..615]  SBUF
    // [sp, #616..631]  msg STR
    // [sp, #632..647]  det STR
    // [sp, #648..655]  jl_state
    // [sp, #656..663]  jl_count
    // [sp, #664..687]  artifacts DVEC (for no_db mode)
    // [sp, #688..783]  DDB_INSPECT_ARGS (96B)
    // [sp, #784..799]  strict_arr / strict_cnt
    // [sp, #800..815]  alt_jsonl STR
    // [sp, #816..879]  DOC_WS (64B)
    // [sp, #880]       flags_bits (DFB_*)
    // [sp, #888]       cli_db_or_0
    // [sp, #896]       checks_out_or_0
    str x0, [sp, #880]
    str x1, [sp, #888]
    str x2, [sp, #896]
    and x19, x0, #DFB_JSON          // is_json (0/1)
    ubfx x20, x0, #1, #1            // is_quiet
    ubfx x21, x0, #2, #1            // is_quick
    ubfx x22, x0, #3, #1            // no_db_flag
    // eff_quick = is_quick && !robot_triage
    tst x0, #DFB_TRIAGE
    csel x21, xzr, x21, ne

    // Zero PREP, META_INFO, ENGINE, DVECs
    add x0, sp, #96
    mov x1, #(208 + 64 + 112 + 24 + 24 + 24)
1:  str xzr, [x0], #8
    subs x1, x1, #8
    b.ne 1b

    add x23, sp, #96                // PREP *prep
    str x19, [x23, #PR_IS_JSON]
    str x20, [x23, #PR_IS_QUIET]
    str x21, [x23, #PR_IS_QUICK]
    add x9, sp, #304
    str x9, [x23, #PR_META]

    // 1. Discover .beads (supporting --db)
    ldr x0, [sp, #888]              // cli_db_or_0
    ldr x9, [sp, #880]
    tst x9, #DFB_COLLECT
    cset x1, eq                     // report_err = !collect_only
    add x2, sp, #816                // DOC_WS*
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f                        // emitted db error status
    ldr x9, [sp, #(816 + DWS_FOUND)]
    cbnz x9, 2f

    // No workspace found
    ldr x9, [sp, #880]
    tst x9, #DFB_COLLECT
    b.ne 97f
    tst x9, #DFB_RICH
    b.eq 15f
    mov x0, #1                      // no_workspace = 1
    mov x1, #0
    mov x2, #0
    bl SYM(doc_render_rich)
    b 99f
15: mov x0, x19
    mov x1, x20
    tst x9, #DFB_TRIAGE
    csel x1, xzr, x1, ne            // triage never suppresses no-workspace JSON under -q
    bl SYM(doc_render_no_workspace)
    b 99f

2:  add x11, sp, #816
    ldp x9, x10, [x11, #DWS_BD_P]
    stp x9, x10, [x23, #PR_BD_P]

    // repo_root = parent(bd) else bd
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_ROOT_P
    bl doc_parent_dir
    cbnz x0, 3f
    ldp x9, x10, [x23, #PR_BD_P]
    stp x9, x10, [x23, #PR_ROOT_P]

3:  // config_says_no_db(bd, no_db_flag, has_db_override)
    add x0, x23, #PR_BD_P
    mov x1, x22
    mov x2, #1                      // the name of the database: further down
    add x3, x23, #PR_NO_DB
    bl SYM(doc_config_says_no_db)
    cbnz x0, 301f

    // read_metadata_json
    add x0, x23, #PR_BD_P
    add x1, sp, #304
    bl SYM(doc_read_metadata_json)
    cbz x0, 302f
301:
    ldr x9, [sp, #880]
    mov x10, #(DFB_COLLECT | DFB_PRESERV_RPT | DFB_REPAIR_SNAP)
    tst x9, x10
    b.ne 97f
    add x0, x23, #PR_BD_P
    mov x1, x19
    mov x2, x20
    bl SYM(doc_startup_failed)
    b 99f
302:

    // Check if explicit db_override from --db
    ldr x9, [sp, #(816 + DWS_DB_P)]
    cbz x9, 35f
    add x11, sp, #816
    ldp x9, x10, [x11, #DWS_DB_P]
    stp x9, x10, [x23, #PR_DBOV_P]
    stp x9, x10, [x23, #PR_DBPATH_P]
    // db_name = basename(db_path)
    mov x11, x10
32: cbz x11, 33f
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    CMP_SEP w13
    b.eq 33f
    mov x11, x12
    b 32b
33: add x12, x9, x11
    sub x13, x10, x11
    stp x12, x13, [x23, #PR_DBNAME_P]
    // configured_jsonl = meta.jl (joined with bd if relative) else dws.jl
    ldp x0, x1, [sp, #(304 + MI_JL_P)]
    cbz x0, 331f
    ADDR x2, doc_s_issues_jsonl     // the usual name says nothing
    bl doc_str_eq_c
    ldp x9, x10, [sp, #(304 + MI_JL_P)]
    cbz x0, 34f
331: add x11, sp, #816
    ldp x9, x10, [x11, #DWS_JL_P]
    stp x9, x10, [x23, #PR_CFGJL_P]
    b 6f
34: ldp x0, x1, [x23, #PR_BD_P]
    mov x2, x9
    mov x3, x10
    add x4, x23, #PR_CFGJL_P
    bl doc_join_path
    b 6f

35: // No --db override: db_name = the setting's, meta.db or "beads.db"
    add x0, sp, #560
    bl SYM(setup_db_name)
    tbnz x0, #63, 97f
    add x9, sp, #560
    ldp x9, x10, [x9]
    cbnz x0, 4f
    ldp x9, x10, [sp, #(304 + MI_DB_P)]
    cbnz x9, 4f
    ADDR x9, doc_s_beads_db
    mov x0, x9
    bl doc_c_len
    mov x10, x0
4:  stp x9, x10, [x23, #PR_DBNAME_P]
    // db_path = join(its folder, db_name)
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    bl SYM(cache_folder)
    ldp x0, x1, [x23, #PR_DBPATH_P]
    ldp x2, x3, [x23, #PR_DBNAME_P]
    add x4, x23, #PR_DBPATH_P
    bl doc_join_path
    // configured_jsonl = join(bd, meta.jl or "issues.jsonl")
    ldp x9, x10, [sp, #(304 + MI_JL_P)]
    cbnz x9, 5f
    ADDR x9, doc_s_issues_jsonl
    mov x0, x9
    bl doc_c_len
    mov x10, x0
5:  ldp x0, x1, [x23, #PR_BD_P]
    mov x2, x9
    mov x3, x10
    add x4, x23, #PR_CFGJL_P
    bl doc_join_path

6:  ldr x9, [x23, #PR_NO_DB]        // br doesn't begin beside a database whose folder isn't there
    cbnz x9, 41f
    add x0, x23, #PR_DBPATH_P
    add x1, sp, #560
    bl doc_parent_dir
    cbz x0, 41f                     // a bare name has the current folder
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    ldp x9, x10, [x23, #PR_BD_P]
    stp x9, x10, [x0, #SU_DIR]
    ldp x9, x10, [x23, #PR_DBPATH_P]
    stp x9, x10, [x0, #SU_DB]
    mov x1, #1
    bl SYM(setup_db_folder_error)
    cbnz x0, 99f
41:
    add x0, sp, #560
    bl doc_named_jsonl
    cbz x0, 60f
    add x9, sp, #560
    ldp x9, x10, [x9]
    stp x9, x10, [x23, #PR_CFGJL_P]
60: // PR_WLOCK_HELD = (flags & (DFB_PRESERV_RPT | DFB_REPAIR_SNAP)) ? 1 : (!PR_NO_DB && !(flags & DFB_COLLECT))
    ldr x10, [sp, #880]
    mov x11, #(DFB_PRESERV_RPT | DFB_REPAIR_SNAP)
    tst x10, x11
    b.eq 61f
    mov x9, #1
    b 62f
61: ldr x9, [x23, #PR_NO_DB]
    tst x10, #DFB_COLLECT
    cset x10, ne
    orr x9, x9, x10
    cmp x9, #0
    cset x9, eq
62: str x9, [x23, #PR_WLOCK_HELD]

    // Read-only startup lock precheck if !no_db && !collect_only && !preserv_rpt && !repair_snap
    ldr x9, [sp, #880]
    mov x11, #(DFB_COLLECT | DFB_PRESERV_RPT | DFB_REPAIR_SNAP)
    tst x9, x11
    b.ne 10f
    ADDR x9, SYM(g_ddb_leaf)
    str xzr, [x9]
    ldr x9, [x23, #PR_NO_DB]
    cbz x9, 63f
    ldr x9, [sp, #880]
    tst x9, #(DFB_REPAIR_TEXT | DFB_ALLOW_REP)
    b.ne 620f
    add x0, x23, #PR_DBPATH_P
    bl SYM(ddb_leaf_look)
    tbnz x0, #63, 97f
    cbnz x0, 10f
620:
    add x0, x23, #PR_BD_P           // it takes no lock then, but looks for a pending merge
    add x1, x23, #PR_DBPATH_P
    add x2, sp, #576
    bl doc_engine_shut
    cmp x0, #1                      // reading is enough for it
    b.hi 97f
    b 10f
63: add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    add x2, x23, #PR_WLOCK_EXIST
    add x3, sp, #576
    bl SYM(doc_startup_look)
    cmn x0, #1
    b.eq 97f
    cbnz x0, 7f
    mov x0, #0
    bl SYM(doc_engine_state)
    cbnz x0, 97f                    // its report tells of what the engine can't do
    b 10f
7:  cmp x0, #SL_CONTENDED
    b.ne 75f
    add x0, x23, #PR_BD_P
    add x1, sp, #576
    mov x2, x19
    ldr x9, [sp, #880]
    ubfx x3, x9, #5, #1             // robot_triage
    bl doc_emit_live_owner
    b 99f
75: cmp x0, #SL_UNWRITABLE
    b.ne 8f
    add x0, x23, #PR_BD_P
    add x1, sp, #576
    mov x2, x19
    ldr x9, [sp, #880]
    ubfx x3, x9, #5, #1             // robot_triage
    bl doc_emit_ro_write_lock_startup
    b 99f
8:  add x0, sp, #576
    ldr x9, [sp, #880]
    ubfx x1, x9, #5, #1             // robot_triage
    orr x1, x1, x19
    bl doc_emit_startup_refusal
    b 99f

10: // db_exists & ddb_open_walk
    ldr x0, [x23, #PR_DBPATH_P]
    bl doc_stat_exists
    str x0, [x23, #PR_DB_EXISTS]
    cbz x0, 11f
    ADDR x9, SYM(g_ddb_leaf)
    ldr x9, [x9]
    cmp x9, #1
    b.eq 11f                        // nobody can read it
    cmp x9, #3
    b.eq 11f
    // If !no_db && !collect_only && !preserv_rpt && !repair_snap and DB exists, probe O_RDWR|O_NOFOLLOW.
    ldr x9, [sp, #880]
    mov x11, #(DFB_COLLECT | DFB_PRESERV_RPT | DFB_REPAIR_SNAP)
    tst x9, x11
    b.ne 101f
    ldr x9, [x23, #PR_NO_DB]
    cbnz x9, 101f
    ldr x0, [x23, #PR_DBPATH_P]
    NUMBER w1, (O_RDWR | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 97f
    bl SYM(sys_close)
101:
    ldr x9, [sp, #880]
    mov x10, #(DFB_PRESERV_RPT | DFB_REPAIR_SNAP | DFB_REPAIR_TEXT | DFB_ALLOW_REP)
    tst x9, x10
    cset x10, eq                    // a repair needs the database as it is on the disk
    ADDR x9, SYM(g_ddb_lost_ok)
    str x10, [x9]
    ADDR x9, SYM(g_repair_hurt)
    ldr x9, [x9]
    orr x10, x10, x9                // a repair looks at a damaged tree itself before it begins
    ADDR x9, SYM(g_ddb_hurt_ok)
    str x10, [x9]
    ldr x0, [x23, #PR_DBPATH_P]
    add x1, x23, #PR_DDB
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_lost_ok)
    str xzr, [x9]
    ADDR x9, SYM(g_ddb_hurt_ok)
    str xzr, [x9]
    ldr x10, [x23, #PR_DDB]
    ADDR x9, SYM(g_repair_ddb)
    str x10, [x9]

11: // now from g_ctx
    // 2b. Snapshot current wall clock (fresh sys_clock for DFB_REPAIR_SNAP so newly created locks never look in-future)
    ldr x9, [sp, #880]
    tst x9, #DFB_REPAIR_SNAP
    b.eq 1105f
    add x0, x23, #PR_NOW_SEC
    bl SYM(sys_clock)
    b 1106f
1105: ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [x23, #PR_NOW_SEC]
    str x11, [x23, #PR_NOW_NS]
1106:

    // 3. engine_look (via committed engine.S; skipped in collect_only and preserv_rpt; cached in RR_ENG_PTR for repair_snap)
    ldr x9, [sp, #880]
    tst x9, #(DFB_COLLECT | DFB_PRESERV_RPT)
    b.ne 115f
    tst x9, #DFB_REPAIR_SNAP
    b.eq 112f
    ldr x27, [sp, #896]
    ldr x10, [x27, #RR_ENG_PTR]
    cbnz x10, 115f
    mov x0, #ENG_SIZE
    bl SYM(arena_alloc)
    str x0, [x27, #RR_ENG_PTR]
    mov x3, x0
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    mov x2, #0
    mov x4, #1
    bl SYM(engine_look)
    b 115f
112: add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    mov x2, #0
    add x3, sp, #368
    mov x4, #1
    bl SYM(engine_look)

115:
    add x24, sp, #480               // DVEC *checks

    // 4. Early group checks
    mov x25, #1                     // live_inspectable = 1
    ldr x9, [x23, #PR_DB_EXISTS]
    cbz x9, 12f
    add x0, x23, #PR_DBPATH_P
    mov x1, x24
    bl SYM(ddb_namespace_identity)
    tbnz x0, #63, 97f
    mov x25, x0
12: str x25, [x23, #PR_LIVE]

    mov x0, x23
    mov x1, x24
    bl doc_check_merge_artifacts
    mov x0, x23
    mov x1, x24
    bl doc_check_base_jsonl
    mov x0, x23
    mov x1, x24
    bl doc_check_doctor_runs_dir

    // doctor.runs_creatable
    add x0, x23, #PR_ROOT_P
    ADDR x1, doc_s_dot_doctor
    add x2, sp, #560
    bl doc_join_c
    mov x0, x24
    add x1, sp, #560
    mov x2, #1
    ADDR x3, doc_chk_runs_create
    mov x4, #0
    bl doc_check_owner_writable_node

    // permissions.recovery_dir (only if !no_db)
    ldr x9, [x23, #PR_NO_DB]
    cbnz x9, 13f
    add x0, x23, #PR_DBPATH_P
    add x1, sp, #560
    bl doc_parent_dir
    cbnz x0, 12f
    ADDR x9, doc_s_br_recovery      // beside a bare name: in the current folder
    mov x0, x9
    bl doc_c_len
    add x11, sp, #560
    stp x9, x0, [x11]
    b 121f
12: add x0, sp, #560
    ADDR x1, doc_s_br_recovery
    add x2, sp, #560
    bl doc_join_c
121:
    mov x0, x24
    add x1, sp, #560
    mov x2, #1
    ADDR x3, doc_chk_perm_recdir
    mov x4, #1
    bl doc_check_owner_writable_node

13: mov x0, x23
    mov x1, x24
    bl doc_check_write_lock_writable

    // permissions.root_gitignore
    add x0, x23, #PR_ROOT_P
    ADDR x1, doc_s_dot_gitignore
    add x2, sp, #560
    bl doc_join_c
    mov x0, x24
    add x1, sp, #560
    mov x2, #0
    ADDR x3, doc_chk_perm_rgi
    mov x4, #2
    bl doc_check_owner_writable_node

    // permissions.db_sidecars
    add x0, x23, #PR_DBPATH_P
    mov x1, x24
    bl SYM(ddb_sidecar_modes)

    mov x0, x23
    mov x1, x24
    bl doc_check_config_yaml_secrets
    mov x0, x24
    bl doc_check_br_path_dupes

    // 5. Middle checks
    mov x0, x23
    mov x1, x24
    bl doc_check_inner_gitignore_present
    mov x0, x23
    mov x1, x24
    bl doc_check_orphan_tmp_files
    mov x0, x23
    mov x1, x24
    bl doc_check_br_history_size
    cbnz x0, 97f
    mov x0, x23
    mov x1, x24
    bl doc_check_root_gitignore
    cbnz x0, 97f
    mov x0, x23
    mov x1, x24
    add x2, sp, #528
    add x3, sp, #552
    bl doc_check_routes_jsonl
    cbnz x0, 97f
    mov x0, x24
    bl doc_check_rust_log

    // 6. Late group checks
    mov x0, x23
    mov x1, x24
    bl doc_check_permissions_beads_dir
    mov x0, x23
    mov x1, x24
    bl doc_check_config_yaml_and_unknown
    cbnz x0, 97f
    mov x0, x23
    mov x1, x24
    bl doc_check_policy_unknown_keys
    cbnz x0, 97f
    mov x0, x23
    mov x1, x24
    bl doc_check_metadata_json
    mov x0, x23
    mov x1, x24
    bl doc_check_binary_version
    mov x0, x23
    mov x1, x24
    bl doc_check_orphaned_write_lock
    mov x0, x23
    add x1, sp, #528
    ldr x2, [sp, #552]
    mov x3, x24
    bl doc_check_routes_targets
    cbnz x0, 97f
    mov x0, x23
    mov x1, x24
    bl doc_check_startup_cache

    // sync.merge_pending
    ldr x9, [x23, #PR_DB_EXISTS]
    cbnz x9, 20f
    ADDR x9, SYM(g_ddb_leaf)        // a link that leads nowhere has words of its own
    ldr x9, [x9]
    cmp x9, #1
    b.eq 20f
    // DB missing -> sync.merge_pending error
    add x0, sp, #592
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #592
    ADDR x1, doc_s_mp_miss1
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    ldp x1, x2, [x23, #PR_DBPATH_P]
    bl SYM(doc_sb_put)
    add x0, sp, #592
    ADDR x1, doc_s_mp_miss2
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    add x1, sp, #616
    bl doc_sb_to_str

    add x0, sp, #592
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #592
    ADDR x1, doc_s_j_mp_miss1
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    ldp x1, x2, [x23, #PR_DBPATH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #592
    ADDR x1, doc_s_j_mp_miss2
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    add x1, sp, #632
    bl doc_sb_to_str

    mov x0, x24
    ADDR x1, doc_chk_sync_mp
    mov x2, #2
    add x3, sp, #616
    add x4, sp, #632
    bl SYM(doc_push_check_fid)
    b 22f

20: add x0, x23, #PR_DBPATH_P
    ldr x1, [x23, #PR_LIVE]
    ldr x2, [x23, #PR_DDB]
    mov x3, x24
    bl SYM(ddb_sync_merge_pending)
    cbnz x0, 97f

22: // Select JSONL path into PR_SELJL_P/N (0 if none)
    ldr x0, [x23, #PR_CFGJL_P]
    bl doc_stat_exists
    cbnz x0, 23f
    add x9, sp, #(304 + MI_JL_P)
    ldp x0, x1, [x9]
    cbz x0, 221f
    ADDR x2, doc_s_issues_jsonl     // another name than the usual one stays, with no file there too
    bl doc_str_eq_c
    cbz x0, 23f
221:
    add x0, sp, #560
    bl doc_named_jsonl
    cbnz x0, 23f                    // and so for BEADS_JSONL
    // Check if configured_jsonl == bd/issues.jsonl
    add x0, x23, #PR_BD_P
    ADDR x1, doc_s_issues_jsonl
    add x2, sp, #560
    bl doc_join_c
    ldp x0, x1, [x23, #PR_CFGJL_P]
    add x9, sp, #560
    ldp x2, x3, [x9]
    bl doc_str_eq
    cbz x0, 23f
    // Check bd/beads.jsonl fallback
    add x0, x23, #PR_BD_P
    ADDR x1, doc_s_beads_jsonl
    add x2, sp, #800
    bl doc_join_c
    ldr x0, [sp, #800]
    bl doc_stat_exists
    cbz x0, 24f                     // neither exists -> None (PR_SELJL_P = 0)
    add x11, sp, #800
    ldp x9, x10, [x11]
    stp x9, x10, [x23, #PR_SELJL_P]
    b 25f
23: ldp x9, x10, [x23, #PR_CFGJL_P]
    stp x9, x10, [x23, #PR_SELJL_P]
    b 25f
24: stp xzr, xzr, [x23, #PR_SELJL_P]

25: // x26 = selected_jsonl STR* (or 0)
    ldr x9, [x23, #PR_SELJL_P]
    add x10, x23, #PR_SELJL_P
    cmp x9, #0
    csel x26, x10, xzr, ne

    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_world_writable
    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_crlf
    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_bom
    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_eof_newline
    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_size
    mov x0, x26
    mov x1, x24
    bl doc_check_jsonl_duplicate_ids

    cbz x26, 26f
    mov x0, x26
    add x1, x23, #PR_BD_P
    mov x2, x24
    bl doc_check_sync_jsonl_path
    cbnz x0, 97f
    mov x0, x26
    mov x1, x24
    bl doc_check_sync_conflict_markers
    mov x0, x26
    mov x1, x24
    add x2, sp, #648
    add x3, sp, #656
    bl doc_check_jsonl_parse
    cbnz x0, 97f
    b 27f

26: // No JSONL file found
    mov x0, x24
    ADDR x1, doc_chk_jsonl_parse
    mov x2, #1
    ADDR x3, doc_s_no_jsonl_msg
    mov x4, #0
    bl doc_push_check_fid_c
    mov x9, #2
    str x9, [sp, #648]
    str xzr, [sp, #656]

27: // Dependency graph check over JSONL if !is_quick && jl_state == 0 && selected_jsonl != 0
    cbnz x21, 30f
    cbz x26, 30f
    ldr x9, [sp, #648]
    cbnz x9, 30f
    mov x0, x26
    ldr x1, [x23, #PR_NOW_SEC]
    mov x2, x24
    ldr x3, [sp, #656]
    bl doc_check_dep_graph_jsonl
    cbnz x0, 97f

30: // no_db vs DB checks
    ldr x9, [x23, #PR_NO_DB]
    cbz x9, 35f
    mov x0, x24
    ADDR x1, doc_chk_no_db_mode
    mov x2, #0
    ADDR x3, doc_s_nodb_msg
    ADDR x4, doc_s_j_nodb_det
    bl doc_push_check_fid_c
    str xzr, [sp, #664]
    str xzr, [sp, #672]
    str xzr, [sp, #680]
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    add x2, sp, #664
    bl SYM(doc_recovery_artifacts_for_db)
    cbz x0, 34f
    mov x3, x0
    mov x0, x24
    ADDR x1, doc_chk_rec_pres
    ADDR x2, doc_s_unread_pres
    bl doc_push_unread
    cbnz x0, 97f
    b 50f
34: add x0, sp, #664
    add x1, x23, #PR_DBPATH_P
    mov x2, x24
    bl doc_check_recovery_preservation
    cbnz x0, 97f
    b 50f

35: // DB mode checks
    add x0, x23, #PR_DBPATH_P
    mov x1, x26
    mov x2, x24
    bl SYM(ddb_bloat)
    add x0, x23, #PR_DBPATH_P
    mov x1, x24
    bl doc_check_wal_oversized
    mov x0, x23
    mov x1, x24
    bl doc_check_recovery_and_debris
    cbnz x0, 97f
    add x0, x23, #PR_DBPATH_P
    mov x1, x24
    bl SYM(ddb_sidecars_full)

    ldr x9, [x23, #PR_DB_EXISTS]
    cbnz x9, 40f
    // Missing DB -> db.exists error
    add x0, sp, #592
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #592
    ADDR x1, doc_s_db_miss_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    ldp x1, x2, [x23, #PR_DBPATH_P]
    bl SYM(doc_sb_put)
    add x0, sp, #592
    add x1, sp, #616
    bl doc_sb_to_str

    add x0, sp, #592
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #592
    ADDR x1, doc_s_j_path
    bl SYM(doc_sb_put_c)
    add x0, sp, #592
    ldp x1, x2, [x23, #PR_DBPATH_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #592
    add x1, sp, #632
    bl doc_sb_to_str

    mov x0, x24
    ADDR x1, doc_chk_db_exists
    mov x2, #2
    add x3, sp, #616
    add x4, sp, #632
    bl SYM(doc_push_check_fid)
    b 50f

40: // Existing DB -> load strict workflow statuses + ddb_inspect_existing: both with the database's own folder
    add x0, x23, #PR_DBPATH_P
    add x1, sp, #560
    bl doc_parent_dir
    cbz x0, 97f
    add x0, sp, #560
    add x1, sp, #784
    add x2, sp, #792
    bl doc_load_strict_workflow_statuses
    cbnz x0, 97f

    add x27, sp, #688               // DDB_INSPECT_ARGS *dia
    ldp x9, x10, [x23, #PR_DBPATH_P]
    stp x9, x10, [x27, #DIA_DB_P]
    add x11, sp, #560
    ldp x9, x10, [x11]
    stp x9, x10, [x27, #DIA_BD_P]
    cbz x26, 41f
    ldp x9, x10, [x26]
    stp x9, x10, [x27, #DIA_JL_P]
    b 42f
41: stp xzr, xzr, [x27, #DIA_JL_P]
42: add x11, sp, #648
    ldp x9, x10, [x11]              // jl_state, jl_count
    stp x9, x10, [x27, #DIA_JL_STATE]
    ldr x9, [x23, #PR_LIVE]
    lsl x9, x9, #1
    orr x9, x9, x21                 // bit0=is_quick, bit1=live_inspectable, bit2=nothing will be repaired
    ldr x10, [sp, #880]
    mov x11, #(DFB_PRESERV_RPT | DFB_REPAIR_SNAP | DFB_REPAIR_TEXT | DFB_ALLOW_REP)
    tst x10, x11
    cset x10, eq
    ldr x11, [x23, #PR_DDB]
    cbz x11, 43f
    ldr x11, [x11, #DDB_HURT]
    cbnz x11, 420f
    ADDR x11, SYM(g_ddb_refused)
    ldr x11, [x11]
    cbz x11, 43f
    ADDR x11, SYM(g_repair_loose)   // --dry-run beside lock files that others may read: the report has to stand as it is
    b 421f
420: ADDR x11, SYM(g_repair_hurt)   // a repair beside a damaged tree
421:
    ldr x11, [x11]
    orr x10, x10, x11
43: orr x9, x9, x10, lsl #2
    str x9, [x27, #DIA_FLAGS]
    ldr x9, [x23, #PR_NOW_SEC]
    str x9, [x27, #DIA_NOW_SEC]
    add x11, sp, #784
    ldp x9, x10, [x11]              // strict_arr, strict_cnt
    stp x9, x10, [x27, #DIA_STRICT_ARR]

    mov x0, x27
    ldr x1, [x23, #PR_DDB]
    mov x2, x24
    bl SYM(ddb_inspect_existing)
    cbnz x0, 97f

50: // Optional --git-runtime-files check
    ldr x9, [sp, #880]
    tst x9, #DFB_GIT_RF
    b.eq 505f
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    mov x2, x24
    bl SYM(doc_check_git_tracked_runtime_files)
    cbnz x0, 97f

505:
    ADDR x9, SYM(g_repair_unkept)   // a repair couldn't take everything along
    ldr x9, [x9, #16]
    cbz x9, 5050f
    mov x0, x24
    ADDR x1, doc_chk_rec_pres
    mov x2, #2
    ADDR x3, SYM(g_repair_unkept)
    add x4, x3, #16
    bl SYM(doc_push_check_fid)
5050:
    // If collect_only (for `doctor explain`), return checks DVEC without locks or rendering
    ldr x9, [sp, #880]
    tst x9, #DFB_COLLECT
    b.eq 506f
    ldr x10, [sp, #896]
    ldp x11, x12, [x24, #0]
    ldr x13, [x24, #16]
    stp x11, x12, [x10, #0]
    str x13, [x10, #16]
    ADDR x0, SYM(doc_g_opened_)     // what doc_leave_openers needs, once the command is sure
    stp xzr, xzr, [x0]
    ldr x9, [x23, #PR_DB_EXISTS]
    cbz x9, 5051f
    ldr x9, [x23, #PR_LIVE]
    cbz x9, 5051f
    ldr x0, [x23, #PR_DBPATH_P]
    add x1, sp, #560
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 5051f                  // no database by its first bytes: br doesn't open it
    ADDR x0, SYM(doc_g_opened_)
    ldp x9, x10, [x23, #PR_DBPATH_P]
    stp x9, x10, [x0]
5051:
    mov x0, #0
    b 99f

506:
    // If DFB_PRESERV_RPT (for `doctor --repair --json` preservation envelope):
    // capture compact JSON report (engine=0) + markers/warnings/has_other_err without locks or stdout.
    ldr x9, [sp, #880]
    tst x9, #DFB_PRESERV_RPT
    b.eq 507f
    ldr x28, [sp, #896]             // PRESERV_RPT *prpt
    // Compute has_other_err across checks
    mov x26, #0
    ldp x25, x27, [x24, #DV_PTR]    // arr, cnt
5061:
    cbz x27, 5063f
    ldr x9, [x25, #CHK_STATUS]
    cmp x9, #2
    b.ne 5062f
    ldp x0, x1, [x25, #CHK_NAME_P]
    ADDR x2, doc_chk_rec_pres
    bl doc_str_eq_c
    cbnz x0, 5062f
    mov x26, #1
5062:
    add x25, x25, #CHK_SIZE
    sub x27, x27, #1
    b 5061b
5063:
    str x26, [x28, #PRPT_OTHER_ERR]
    ldr x9, [x23, #PR_NO_DB]
    str x9, [x28, #PRPT_NO_DB]

    // Collect recovery artifacts & preservation markers/warnings
    str xzr, [sp, #664]
    str xzr, [sp, #672]
    str xzr, [sp, #680]
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    add x2, sp, #664
    bl SYM(doc_recovery_artifacts_for_db)
    cbnz x0, 97f
    ldr x9, [sp, #(664 + DV_LEN)]
    str x9, [x28, #PRPT_ART_CNT]
    add x0, sp, #664
    add x1, x23, #PR_DBPATH_P
    add x2, x28, #PRPT_MK_PTR
    add x3, x28, #PRPT_DW_PTR
    add x4, x28, #PRPT_HW_PTR
    bl SYM(doc_collect_preservation_info)

    // Collect anomalies and render compact JSON report (engine=0) into prpt->report_json via out_taken
    add x25, sp, #504               // anomalies DVEC*
    mov x0, x23
    mov x1, x25
    bl doc_classify_file_state
    mov x0, x25
    mov x1, x24
    bl SYM(ddb_append_check_anomalies)
    mov x0, x25
    mov x1, x24
    bl doc_add_check_anomalies

    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    mov x0, #1                      // JSON mode
    mov x1, #0                      // is_quiet = 0
    mov x2, #0                      // is_quick = 0
    mov x3, #0                      // engine = None
    mov x4, x25                     // anomalies
    mov x5, x24                     // checks
    bl doc_render_report
    cmn x0, #1
    b.eq 97f
    mov x0, x27
    add x1, x28, #PRPT_JSON_P
    bl SYM(out_taken)
    // Strip trailing '\n' bytes
    ldp x9, x10, [x28, #PRPT_JSON_P]
5064:
    cbz x10, 5065f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.ne 5065f
    mov x10, x11
    b 5064b
5065:
    str x10, [x28, #PRPT_JSON_N]
    mov x0, #0
    b 99f

507:
    // If DFB_REPAIR_SNAP (for live `doctor --repair`): collect full checks + anomalies + JSON & plain text reports!
    ldr x9, [sp, #880]
    tst x9, #DFB_REPAIR_SNAP
    b.eq 5070f
    ldr x28, [sp, #896]             // REPAIR_RPT *rr
    ldp x9, x10, [x24, #0]
    ldr x11, [x24, #16]
    stp x9, x10, [x28, #RR_CHECKS_PTR]
    str x11, [x28, #RR_CHECKS_CAP]
    ldp x9, x10, [x23, #PR_SELJL_P]
    stp x9, x10, [x28, #RR_SELJL_P]
    ldr x9, [x23, #PR_NO_DB]
    str x9, [x28, #RR_NO_DB]

    // Compute has_err and has_non_ok
    mov x26, #0                     // has_err
    mov x27, #0                     // has_non_ok
    ldp x9, x10, [x24, #DV_PTR]
5066: cbz x10, 5067f
    ldr x11, [x9, #CHK_STATUS]
    cbz x11, 50665f
    mov x27, #1
    cmp x11, #2
    b.ne 50665f
    mov x26, #1
50665: add x9, x9, #CHK_SIZE
    sub x10, x10, #1
    b 5066b
5067: str x26, [x28, #RR_HAS_ERR]
    str x27, [x28, #RR_HAS_NON_OK]
    eor x9, x26, #1
    str x9, [x28, #RR_OK]

    // Collect anomalies
    add x25, sp, #504
    mov x0, x23
    mov x1, x25
    bl doc_classify_file_state
    mov x0, x25
    mov x1, x24
    bl SYM(ddb_append_check_anomalies)
    mov x0, x25
    mov x1, x24
    bl doc_add_check_anomalies
    ldp x9, x10, [x25, #0]
    ldr x11, [x25, #16]
    stp x9, x10, [x28, #RR_ANO_PTR]
    str x11, [x28, #RR_ANO_CAP]

    // Render repair-mode JSON DoctorReport (mode=3: ok = !has_error, engine=0) into RR_JSON_P/N
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    mov x0, #3                      // repair-json mode
    mov x1, #0
    mov x2, #0
    mov x3, #0                      // engine = None
    mov x4, x25
    mov x5, x24
    bl doc_render_report
    cmn x0, #1
    b.eq 97f
    mov x0, x27
    add x1, x28, #RR_JSON_P
    bl SYM(out_taken)
    ldp x9, x10, [x28, #RR_JSON_P]
5068: cbz x10, 5069f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.ne 5069f
    mov x10, x11
    b 5068b
5069: str x10, [x28, #RR_JSON_N]

    // Render plain text report (mode=0, is_quiet=x20, engine=RR_ENG_PTR) into RR_TEXT_P/N
    ADDR x9, SYM(g_ctx)
    ldr x27, [x9, #CTX_OUT_LEN]
    ldr x9, [sp, #880]
    ands x0, x9, #DFB_RICH
    mov x10, #4
    csel x0, x10, x0, ne
    mov x1, x20                     // is_quiet
    mov x2, #0
    ldr x3, [x28, #RR_ENG_PTR]
    mov x4, x25
    mov x5, x24
    bl doc_render_report
    cmn x0, #1
    b.eq 97f
    mov x0, x27
    add x1, x28, #RR_TEXT_P
    bl SYM(out_taken)
    mov x0, #0
    b 99f

5070:
    // If DFB_REPAIR_TEXT, pre-verify preservation marker outcome BEFORE touching locks or stdout!
    ldr x9, [sp, #880]
    tst x9, #DFB_REPAIR_TEXT
    b.eq 508f
    mov x26, #0                     // has_preserv_err
    mov x27, #0                     // has_other_err
    ldp x25, x28, [x24, #DV_PTR]
5071:
    cbz x28, 5074f
    ldr x9, [x25, #CHK_STATUS]
    cmp x9, #2
    b.ne 5073f
    ldp x0, x1, [x25, #CHK_NAME_P]
    ADDR x2, doc_chk_rec_pres
    bl doc_str_eq_c
    cbz x0, 5072f
    mov x26, #1
    b 5073f
5072:
    mov x27, #1
5073:
    add x25, x25, #CHK_SIZE
    sub x28, x28, #1
    b 5071b
5074:
    cbz x26, 97f                    // no preservation err -> NOT_MINE before touching anything!
    ldr x9, [sp, #880]
    tst x9, #DFB_ALLOW_REP
    b.eq 5076f
    cbnz x27, 97f                   // allow_rep && has_other_err -> live repair -> NOT_MINE!
    b 508f
5076:
    // !allow_rep: ensure at least one evidence artifact exists
    str xzr, [sp, #664]
    str xzr, [sp, #672]
    str xzr, [sp, #680]
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    add x2, sp, #664
    bl SYM(doc_recovery_artifacts_for_db)
    cbnz x0, 97f
    ldr x9, [sp, #(664 + DV_LEN)]
    cbz x9, 97f

508:
    // ALL CHECKS SUCCEEDED! No more NOT_MINE possible!
    // Acquire final lock files (if !no_db || DFB_REPAIR_TEXT) so workspace files match br exactly
    ldr x9, [sp, #880]
    tst x9, #DFB_REPAIR_TEXT
    b.ne 5085f
    ldr x9, [x23, #PR_NO_DB]
    cbnz x9, 51f
5085:
    add x0, x23, #PR_BD_P
    add x1, x23, #PR_DBPATH_P
    bl SYM(doc_acquire_final_locks)
    ldr x0, [x23, #PR_DBPATH_P]
    bl SYM(ddb_opened_write)

51: // br registers as one that has the database open, with --no-db too, and the file for that stays: the next doctor says "lease free"
    ldr x9, [x23, #PR_DB_EXISTS]
    cbz x9, 511f
    ldr x9, [x23, #PR_LIVE]         // the engine's record isn't of this file: it isn't opened
    cbz x9, 511f
    ldr x0, [x23, #PR_DBPATH_P]
    add x1, sp, #560
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 511f                   // no database by its first bytes: br doesn't open it
    add x0, x23, #PR_DBPATH_P
    ADDR x1, doc_s_openers_key
    mov x2, #doc_s_openers_key_len
    ADDR x3, doc_s_openers_pfx
    bl doc_leave_db_lock
511:
    // Emit policy.yaml unknown-keys stderr warning if DB workflow audit ran

    // If --robot-triage, emit br.doctor.triage.v1 and return 0!
    ldr x9, [sp, #880]
    tst x9, #DFB_TRIAGE
    b.eq 52f
    mov x0, x24
    bl SYM(doc_render_robot_triage)
    b 99f

52: // Collect all anomalies: file_state + doctordb + core check anomalies
    add x25, sp, #504               // anomalies DVEC*
    mov x0, x23
    mov x1, x25
    bl doc_classify_file_state
    mov x0, x25
    mov x1, x24
    bl SYM(ddb_append_check_anomalies)
    mov x0, x25
    mov x1, x24
    bl doc_add_check_anomalies

    // Render report (mode: 0 plain, 1 json, 2 rich)
    mov x0, x19                     // 0 or 1
    ldr x9, [sp, #880]
    tst x9, #DFB_RICH
    mov x10, #2
    csel x0, x10, x0, ne
    mov x1, x20                     // is_quiet
    mov x2, x21                     // is_quick
    add x3, sp, #368                // engine
    mov x4, x25                     // anomalies
    mov x5, x24                     // checks
    bl doc_render_report
    ldr x9, [sp, #880]
    tst x9, #DFB_REPAIR_TEXT
    b.eq 99f

    // Text-mode --repair/--fix post-report preservation message on stderr (exit 4 or 2)
    tst x9, #DFB_ALLOW_REP
    b.ne 54f
    // Find first artifact whose filename contains ".rebuild-failed" or ends with ".verification-failed.json"
    add x11, sp, #664
    ldp x25, x26, [x11, #DV_PTR]
    mov x27, x26                    // total artifact count
    mov x28, #0                     // matched STR*
531:
    cbz x26, 535f
    mov x0, x25
    add x1, sp, #616
    bl doc_file_name
    cbz x0, 533f
    add x11, sp, #616
    ldp x0, x1, [x11]
    ADDR x2, doc_s_pm_rebfail_mid
    bl doc_contains_c
    cbnz x0, 532f
    add x11, sp, #616
    ldp x0, x1, [x11]
    ADDR x2, doc_s_ver_fail_suf
    bl doc_ends_with_c
    cbz x0, 533f
532:
    mov x28, x25
    b 535f
533:
    add x25, x25, #16
    sub x26, x26, #1
    b 531b
535:
    cbz x28, 97f
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x0, doc_s_rep_pres_err1
    mov x1, #doc_s_rep_pres_err1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x28]
    bl SYM(out_bytes)
    ADDR x0, doc_s_rep_pres_err2
    mov x1, #doc_s_rep_pres_err2_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    ADDR x0, doc_s_rep_pres_err3
    mov x1, #doc_s_rep_pres_err3_len
    bl SYM(out_bytes)
    mov x0, x25
    ldr x9, [sp, #880]
    tst x9, #DFB_RICH
    b.ne 536f
    bl SYM(out_as_note)
    mov x0, #4
    b 99f
536: mov x1, #3
    bl SYM(said_rich)
    mov x0, #4
    b 99f

54: // --allow-repeated-repair && !has_other_err -> Warning on stderr + exit 2
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x0, doc_s_rep_pres_warn
    mov x1, #doc_s_rep_pres_warn_len
    bl SYM(out_bytes)
    mov x0, x25
    ldr x9, [sp, #880]
    tst x9, #DFB_RICH
    b.ne 541f
    bl SYM(out_as_note)
    mov x0, #2
    b 99f
541: mov x1, #2
    bl SYM(said_rich)
    mov x0, #2
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #960
    ret

BSS_SYM(doc_g_opened_, 16, 3)            // STR: the database that the checks of `doctor explain` opened, or 0

// void doc_leave_openers(void): br registered there as one that has the database open. Its file for that stays, and lies there from now on
FN(doc_leave_openers)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, SYM(doc_g_opened_)
    ldr x9, [x0]
    cbz x9, 1f
    ADDR x1, doc_s_openers_key
    mov x2, #doc_s_openers_key_len
    ADDR x3, doc_s_openers_pfx
    bl doc_leave_db_lock
1:  ldp x29, x30, [sp], #16
    ret
END(doc_leave_openers)

// FN(doc_collect_flat_checks)(x0=no_db_flag, x1=const char* cli_db_or_0, x2=DVEC* checks_out) -> 0 or NOT_MINE
FN(doc_collect_flat_checks)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // no_db
    mov x20, x1                     // cli_db_or_0
    mov x21, x2                     // checks_out
    bl doc_is_startup_cache_enabled
    cbnz x0, 97f
    cbnz x20, 1f
    ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f
1:  mov x0, #DFB_COLLECT
    cbz x19, 2f
    orr x0, x0, #DFB_NO_DB
2:  mov x1, x20
    mov x2, x21
    bl doc_run_flat
    b 99f
97: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_collect_flat_checks)

// FN(doc_build_repair_preservation_report)(x0=no_db_flag, x1=const char* cli_db_or_0, x2=PRESERV_RPT* out) -> 0 or NOT_MINE
FN(doc_build_repair_preservation_report)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // no_db
    mov x20, x1                     // cli_db_or_0
    mov x21, x2                     // PRESERV_RPT *out
    bl doc_is_startup_cache_enabled
    cbnz x0, 97f
    cbnz x20, 1f
    ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f
1:  mov x0, #(DFB_JSON | DFB_PRESERV_RPT)
    cbz x19, 2f
    orr x0, x0, #DFB_NO_DB
2:  mov x1, x20
    mov x2, x21
    bl doc_run_flat
    b 99f
97: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_build_repair_preservation_report)

// FN(doc_collect_repair_report)(x0=flags (bit0=no_db, bit1=git_rf, bit2=is_quiet, bit3=on a terminal), x1=const char* cli_db_or_0, x2=REPAIR_RPT* out) -> 0 or NOT_MINE
// Caller initializes out (zeroed except optional cached RR_ENG_PTR).
FN(doc_collect_repair_report)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // flags
    mov x20, x1                     // cli_db_or_0
    mov x21, x2                     // REPAIR_RPT *out
    bl doc_is_startup_cache_enabled
    cbnz x0, 97f
    cbnz x20, 1f
    ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f
1:  mov x0, #DFB_REPAIR_SNAP
    tbz x19, #0, 2f
    orr x0, x0, #DFB_NO_DB
2:  tbz x19, #1, 3f
    orr x0, x0, #DFB_GIT_RF
3:  tbz x19, #2, 31f
    orr x0, x0, #DFB_QUIET
31: tbz x19, #3, 4f
    orr x0, x0, #DFB_RICH
4:  mov x1, x20
    mov x2, x21
    bl doc_run_flat
    b 99f
97: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(doc_collect_repair_report)

// ============================================================================
// FN(cmd_doctor)(void) -> exit status or NOT_MINE
// Dispatches `br doctor` (flat + --repair/--fix/--repair-indexes) and all subcommands:
//   health, capabilities, robot-docs, explain, ls, undo, migrate-schema {plan,heal,apply,recover,undo}.
// Any unported path returns NOT_MINE before anything is touched.
// ============================================================================
FN(cmd_doctor)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111] LINE (32B), [sp, #112..175] DOC_WS (64B)

    bl SYM(line_cmd_id)
    mov x19, x0                     // cmd_id
    cmp x19, #CMD_DOCTOR
    b.eq 1f
    cmp x19, #CMD_DOCTOR_HEALTH
    b.eq 1f
    cmp x19, #CMD_DOCTOR_CAPABILITIES
    b.eq 1f
    cmp x19, #CMD_DOCTOR_ROBOT_DOCS
    b.eq 1f
    cmp x19, #CMD_DOCTOR_EXPLAIN
    b.eq 1f
    cmp x19, #CMD_DOCTOR_LS
    b.eq 1f
    cmp x19, #CMD_DOCTOR_UNDO
    b.eq 1f
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_PLAN
    b.eq 1f
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    b.eq 1f
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_APPLY
    b.eq 1f
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER
    b.eq 1f
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_UNDO
    b.ne 97f

1:  mov x0, x19
    add x1, sp, #80
    bl SYM(line_command)
    cbnz x0, 97f

    // Doctor never converts output to TOON (BR_OUTPUT_FORMAT=toon / --format toon stay text/JSON)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]

    // Shared prefix checks (BEADS_DIR, --git-runtime-files conflicts, --selftest, --bundle)
    add x0, sp, #80
    cmp x19, #CMD_DOCTOR
    cset x1, ne                     // has_subcommand
    bl SYM(doc_check_prefix_flags)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

    // Read optional --db
    add x0, sp, #80
    mov w1, #OPT_DB
    bl SYM(line_value)
    mov x24, x0                     // cli_db_or_0
    cbnz x24, 3f

    // Whatever it does: br finds the tracker first, and ends if its redirect is broken
    mov x0, #0
    mov x1, #1
    add x2, sp, #112
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f
3:
    // ---- Dispatch doctor capabilities / robot-docs ----
    cmp x19, #CMD_DOCTOR_CAPABILITIES
    b.eq 30f
    cmp x19, #CMD_DOCTOR_ROBOT_DOCS
    b.ne 35f
30: ldr w9, [sp, #(80 + L_NWORDS)]
    cbnz w9, 97f
    cbz x24, 31f
    mov x0, x24
    mov x1, #1
    add x2, sp, #112
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f
    b 32f
31: ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f
32: add x0, sp, #80
    cmp x19, #CMD_DOCTOR_CAPABILITIES
    b.ne 33f
    bl SYM(doc_run_capabilities)
    b 99f
33: bl SYM(doc_run_robot_docs)
    b 99f

35: // ---- Dispatch doctor explain ----
    cmp x19, #CMD_DOCTOR_EXPLAIN
    b.ne 38f
    cbnz x24, 36f
    ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f
36: add x0, sp, #80
    mov x1, x24
    bl SYM(doc_run_explain)
    b 99f

38: // ---- Dispatch doctor undo / doctor migrate-schema undo (1 positional word: RUN_ID) ----
    cmp x19, #CMD_DOCTOR_UNDO
    b.ne 39f
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_run_undo)
    b 99f
39: cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_UNDO
    b.ne 40f
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_run_migrate_undo)
    b 99f

40: // ---- Remaining commands take NO positional words ----
    ldr w9, [sp, #(80 + L_NWORDS)]
    cbnz w9, 97f

    // Collect explicit CLI flags: cli_json, is_quiet, is_quick, no_db
    add x0, sp, #80
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x20, x0                     // cli_json
    add x0, sp, #80
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x20, x20, x0
    cmp x20, #0
    cset x20, ne

    // ---- Dispatch doctor migrate-schema plan / heal / apply / recover ----
    cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_PLAN   // these ask the line alone for JSON, never the environment
    b.ne 41f
    mov x0, x20
    mov x1, x24
    bl SYM(doc_run_migrate_plan)
    b 99f

41: cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    b.ne 42f
    add x0, sp, #80
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x21, ne
    add x0, sp, #80
    mov w1, #OPT_DISCARD_DB_ONLY
    bl SYM(line_flag)
    cmp x0, #0
    cset x22, ne
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x24
    bl SYM(doc_run_migrate_heal)
    b 99f

42: cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_APPLY
    b.ne 43f
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_run_migrate_apply)
    b 99f

43: cmp x19, #CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER
    b.ne 44f
    mov x0, x24
    bl SYM(doc_run_migrate_recover)
    b 99f

44: // ---- Dispatch doctor ls ----
    cmp x19, #CMD_DOCTOR_LS
    b.ne 45f
    mov x0, x20
    mov x1, x24
    bl SYM(doc_run_ls)
    b 99f

45: // ---- Dispatch doctor health ----
    cmp x19, #CMD_DOCTOR_HEALTH
    b.ne 50f
    add x0, sp, #80
    mov w1, #OPT_ALLOW_REPEATED_REPAIR
    bl SYM(line_flag)
    cbnz x0, 97f
    add x0, sp, #80
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbnz x0, 97f
    mov x0, x20
    mov x1, x24
    bl doc_run_health
    b 99f

50: // ---- Flat `br doctor` (including --repair, --fix, --repair-indexes) ----
    // Gather common flags first
    add x0, sp, #80
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cmp x0, #0
    cset x21, ne                    // is_quiet

    add x0, sp, #80
    mov w1, #OPT_QUICK
    bl SYM(line_flag)
    cmp x0, #0
    cset x22, ne                    // is_quick

    add x0, sp, #80
    mov w1, #OPT_NO_DB
    bl SYM(line_flag)
    cmp x0, #0
    cset x23, ne                    // no_db

    add x0, sp, #80
    mov w1, #OPT_ROBOT_TRIAGE
    bl SYM(line_flag)
    cmp x0, #0
    cset x26, ne                    // robot_triage

    // Check mutating flags: repair, fix, repair-indexes
    add x0, sp, #80
    mov w1, #OPT_REPAIR
    bl SYM(line_flag)
    mov x25, x0
    add x0, sp, #80
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    orr x25, x25, x0
    cmp x25, #0
    cset x25, ne                    // mutating (repair || fix)

    add x0, sp, #80
    mov w1, #OPT_REPAIR_INDEXES
    bl SYM(line_flag)
    cbz x0, 502f
    cbnz x25, 502f                  // repair_indexes && !mutating
    cbnz x26, 502f                  // --robot-triage only looks, whatever else is asked for
    // Dispatch doctor --repair-indexes
    add x0, sp, #80
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x19, ne                    // dry_run
    mov x9, x20                     // cli_json
    cbnz x9, 501f
    bl SYM(doc_env_is_json)
    mov x9, x0
501:
    orr x0, x9, x21, lsl #1         // bit0=is_json, bit1=is_quiet
    orr x0, x0, x19, lsl #2         // bit2=dry_run
    mov x1, x24                     // cli_db_or_0
    bl SYM(doc_run_repair_indexes)
    b 99f

502:
    // If mutating && !robot_triage -> dispatch doctor --repair / --fix
    str xzr, [sp, #192]             // extra_dfb (DFB_REPAIR_TEXT | DFB_ALLOW_REP)
    cbz x25, 506f
    cbnz x26, 506f
    add x0, sp, #80
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset x19, ne                    // dry_run
    add x0, sp, #80
    mov w1, #OPT_ALLOW_REPEATED_REPAIR
    bl SYM(line_flag)
    cmp x0, #0
    cset x25, ne                    // allow_repeated_repair
    // is_json = cli_json || (!is_quiet && env_is_json())
    mov x9, x20
    cbnz x9, 503f
    cbnz x21, 503f
    bl SYM(doc_env_is_json)
    mov x9, x0
503:
    orr x0, x9, x21, lsl #1         // bit0=is_json, bit1=is_quiet
    orr x0, x0, x19, lsl #2         // bit2=dry_run
    orr x0, x0, x23, lsl #3         // bit3=no_db
    orr x0, x0, x25, lsl #4         // bit4=allow_repeated_repair
    mov x1, x24                     // cli_db_or_0
    add x2, sp, #80                 // LINE* line
    bl SYM(doc_run_repair)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f
    // -2: text-mode preservation marker fallthrough into doc_run_flat!
    mov x9, #DFB_REPAIR_TEXT
    cbz x25, 504f
    orr x9, x9, #DFB_ALLOW_REP
504:
    str x9, [sp, #192]

506:
    // Startup cache or DB env overrides (when --db absent) -> NOT_MINE
    bl doc_is_startup_cache_enabled
    cbnz x0, 97f
    cbnz x24, 52f
    ADDR x0, doc_env_bd_db
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_bd_database
    bl doc_env_nonempty
    cbnz x0, 97f
    ADDR x0, doc_env_beads_db
    bl doc_env_nonempty
    cbnz x0, 97f

52: // Build DFB_* flags in x25
    add x0, sp, #80
    mov w1, #OPT_GIT_RUNTIME_FILES
    bl SYM(line_flag)
    cmp x0, #0
    cset x25, ne                    // git_rf

    // Effective is_json = cli_json || robot_triage || (!is_quiet && env_is_json())
    orr x20, x20, x26
    cbnz x20, 54f
    cbnz x21, 54f
    bl SYM(doc_env_is_json)
    mov x20, x0

54: // Pack DFB_* into x25
    lsl x25, x25, #4                // DFB_GIT_RF
    orr x25, x25, x20               // DFB_JSON
    orr x25, x25, x21, lsl #1       // DFB_QUIET
    orr x25, x25, x22, lsl #2       // DFB_QUICK
    orr x25, x25, x23, lsl #3       // DFB_NO_DB
    orr x25, x25, x26, lsl #5       // DFB_TRIAGE
    ldr x9, [sp, #192]
    orr x25, x25, x9                // optional DFB_REPAIR_TEXT | DFB_ALLOW_REP

    // Check Rich TTY (!is_json && !is_quiet && !env_is_toon() && rich_mode() > 0)
    cbnz x20, 56f
    cbnz x21, 56f
    bl SYM(doc_env_is_toon)
    cbnz x0, 56f
    bl SYM(rich_mode)
    tbnz x0, #63, 97f               // NOT_MINE (non-ASCII TERM)
    cbz x0, 56f
    orr x25, x25, #DFB_RICH

56: mov x0, x25
    mov x1, x24
    mov x2, #0
    bl doc_run_flat
    b 99f

97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(cmd_doctor)

// ============================================================================
// SECTION 7: RODATA String Literals & RELRO Lookup Tables
// ============================================================================
RODATA

doc_hex_digits:             .ascii "0123456789abcdef"
doc_s_empty:                .asciz ""
doc_s_nl:                   .asciz "\n"
doc_s_dot:                  .asciz "."
doc_s_comma_sp:             .asciz ", "
doc_s_semi_sp:              .asciz "; "
doc_s_colon_sp:             .asciz ": "
doc_s_sp_lparen:            .asciz " ("
doc_s_sp_is_sp:             .asciz " is "
doc_s_dot_quote:            .asciz ".\""
doc_s_1:                    .asciz "1"
doc_s_true:                 .asciz "true"
doc_s_false:                .asciz "false"
doc_s_null:                 .asciz "null"
doc_s_yes:                  .asciz "yes"
doc_s_y:                    .asciz "y"
doc_s_on:                   .asciz "on"
doc_s_ok:                   .asciz "ok"
doc_s_warn:                 .asciz "warn"
doc_s_error:                .asciz "error"
doc_s_OK:                   .asciz "OK"
doc_s_WARN:                 .asciz "WARN"
doc_s_ERROR:                .asciz "ERROR"
doc_s_off:                  .asciz "off"
doc_s_info:                 .asciz "info"
doc_s_debug:                .asciz "debug"
doc_s_trace:                .asciz "trace"
doc_s_json:                 .asciz "json"
doc_s_toon:                 .asciz "toon"
doc_s_text:                 .asciz "text"
doc_s_plain:                .asciz "plain"
doc_s_csv:                  .asciz "csv"
doc_s_none:                 .asciz "none"
doc_s_healthy:              .asciz "healthy"
doc_s_degraded:             .asciz "degraded"
doc_s_recoverable:          .asciz "recoverable"
doc_s_unsafe:               .asciz "unsafe"
doc_s_findings_present:     .asciz "findings_present"
doc_s_no_workspace:         .asciz "no_workspace"
doc_s_missing:              .asciz "missing"
doc_s_schema_incompat:      .asciz "schema_incompatible"
doc_s_slash19:              .asciz "/19"
doc_s_id:                   .asciz "id"
doc_s_name:                 .asciz "name"
doc_s_version:              .asciz "version"
doc_s_package:              .asciz "package"
doc_s_prefix:               .asciz "prefix"
doc_s_path:                 .asciz "path"
doc_s_database:             .asciz "database"
doc_s_jsonl_export:         .asciz "jsonl_export"
doc_s_db:                   .asciz "db"
doc_s_no_db:                .asciz "no_db"
doc_s_no_dash_db:           .asciz "no-db"
doc_s_no_dot_db:            .asciz "no.db"
doc_s_br:                   .asciz "br"
doc_s_beads_rust:           .asciz "beads_rust"
doc_s_cargo_toml:           .asciz "Cargo.toml"
doc_s_dot_beads:            .asciz ".beads"
doc_s_redirect:             .asciz "redirect"
doc_s_beads_db:             .asciz "beads.db"
doc_env_beads_jsonl:        .asciz "BEADS_JSONL="
doc_s_issues_jsonl:         .asciz "issues.jsonl"
doc_s_beads_jsonl:          .asciz "beads.jsonl"
doc_s_beads_base_jsonl:     .asciz "beads.base.jsonl"
doc_s_config_yaml:          .asciz "config.yaml"
doc_br_open:                .asciz "Open "
doc_br_fix:                 .asciz ",\"recommended_fix\":"
doc_br_metadata:            .asciz "metadata"
doc_br_failed:              .asciz "Failed to read metadata.json: "
doc_br_noread1:             .asciz "Failed to read config.yaml: stream did not contain valid UTF-8"
doc_br_noread2:             .asciz "Failed to read metadata.json: stream did not contain valid UTF-8"
doc_br_emp0:                .asciz "metadata.json is empty"
doc_br_emp1:                .asciz ",\"reason\":\"empty_file\",\"recommended_fix\":"
doc_br_emp2:                .asciz "Either delete "
doc_br_emp3:                .asciz " so br uses defaults, or write a valid JSON object."
doc_br_cfg1:                .asciz "config.yaml is malformed YAML: "
doc_br_cfg2:                .asciz ". Operator must fix manually; doctor never auto-rewrites config."
doc_br_cfg3:                .asciz ",\"parse_error\":"
doc_br_cfg4:                .asciz " in an editor and fix the YAML; see the parse_error field for the precise location."
doc_br_met1:                .asciz "metadata.json is malformed JSON: "
doc_br_met2:                .asciz ""
doc_br_met3:                .asciz ",\"reason\":\"parse_error\",\"parse_error\":"
doc_br_met4:                .asciz " in an editor and fix the JSON; see parse_error for the precise location."
doc_s_policy_yaml:          .asciz "policy.yaml"
doc_s_metadata_json:        .asciz "metadata.json"
doc_s_routes_jsonl:         .asciz "routes.jsonl"
doc_s_dot_gitignore:        .asciz ".gitignore"
doc_s_dot_doctor:           .asciz ".doctor"
doc_s_runs:                 .asciz "runs"
doc_s_br_history:           .asciz ".br_history"
doc_s_br_recovery:          .asciz ".br_recovery"
doc_s_write_lock:           .asciz ".write.lock"
doc_s_write_waiters_lock:   .asciz ".write-waiters.lock"
doc_s_sync_lock:            .asciz ".sync.lock"
doc_s_dot_beads_lock:       .asciz ".beads.lock"
doc_s_openers_pfx:          .asciz ".br-db-openers-"
doc_s_db_wlock_pfx:         .asciz ".br-db-write-"
doc_s_dot_lock:             .asciz ".lock"
doc_s_dot_waiter:           .asciz ".waiter"
doc_s_dot_json:             .asciz ".json"
doc_s_dot_jsonl:            .asciz ".jsonl"
doc_s_dot_tmp:              .asciz ".tmp"
doc_s_dot_tmp_dot:          .asciz ".tmp."
doc_s_dot_bad_:             .asciz ".bad_"
doc_s_dot_rej:              .asciz ".rej"
doc_s_dot_rebuild_:         .asciz ".rebuild_"
doc_s_dot_br_:              .asciz ".br_"
doc_s_recovery:             .asciz "recovery"
doc_s_snapshot:             .asciz "snapshot"
doc_s_dot_beads_snap:       .asciz ".beads_snap"
doc_s_ver_fail_suf:         .asciz ".verification-failed.json"
doc_s_merge_pfx:            .asciz "MERGE_"
doc_s_dot_base_jsonl:       .asciz ".base.jsonl"
doc_s_dot_left_jsonl:       .asciz ".left.jsonl"
doc_s_dot_right_jsonl:      .asciz ".right.jsonl"
doc_s_sfx_wal:              .asciz "-wal"
doc_s_sfx_shm:              .asciz "-shm"
doc_s_sfx_journal:          .asciz "-journal"
doc_s_sqlite_magic:         .ascii "SQLite format 3\0"
doc_s_startup_dash:         .asciz "startup-"
doc_s_beads_startup:        .asciz "beads/startup"
doc_s_dot_cache_beads:      .asciz ".cache/beads/startup"
doc_s_beads_sc_tmp:         .asciz "beads-startup-cache"
doc_s_tmp_beads_sc:         .asciz "/tmp/beads-startup-cache"
doc_s_sc_key_v2:            .asciz "br-startup-cache-v2"
doc_s_closed:               .asciz "closed"
doc_s_tombstone:            .asciz "tombstone"
doc_s_draft:                .asciz "draft"
doc_s_open:                 .asciz "open"
doc_s_in_progress:          .asciz "in_progress"
doc_s_blocked:              .asciz "blocked"
doc_s_deferred:             .asciz "deferred"
doc_s_pinned:               .asciz "pinned"
doc_s_ephemeral:            .asciz "ephemeral"
doc_s_wisp:                 .asciz "wisp"
doc_s_wisp_mid:             .asciz "-wisp-"
doc_s_template:             .asciz "template"
doc_s_epic:                 .asciz "epic"
doc_s_blocks:               .asciz "blocks"
doc_s_cond_blocks:          .asciz "conditional-blocks"
doc_s_waits_for:            .asciz "waits-for"
doc_s_parent_child:         .asciz "parent-child"
doc_s_external_pfx:         .asciz "external:"
doc_s_directory:            .asciz "directory"
doc_s_file:                 .asciz "file"
doc_s_symlink:              .asciz "symlink"
doc_s_fifo:                 .asciz "fifo"
doc_s_kind_unknown:         .asciz "unknown"
doc_s_kind_mleft:           .asciz "merge-left"
doc_s_kind_mright:          .asciz "merge-right"
doc_s_kind_sbase:           .asciz "stale-base-variant"
doc_s_unreadable:           .asciz "unreadable"
doc_s_parse_error:          .asciz "parse_error"
doc_s_cm_lt:                .asciz "<<<<<<<"
doc_s_cm_eq:                .asciz "======="
doc_s_cm_gt:                .asciz ">>>>>>>"
doc_s_cm_pipe:              .asciz "|||||||"
doc_s_cm_start:             .asciz "Start"
doc_s_cm_sep:               .asciz "Separator"
doc_s_cm_end:               .asciz "End"
doc_s_ck_ext_u:             .asciz "external_projects."
doc_s_ck_ext_h:             .asciz "external-projects."
doc_s_line_sp:              .asciz "line "
doc_s_at_least_sp:          .asciz "at least "
doc_s_rollback_jrn:         .asciz "rollback journal"
doc_s_q_wal_sc:             .asciz "\"WAL sidecar"
doc_s_q_shm_sc:             .asciz "\"SHM sidecar"
doc_s_wal_sc:               .asciz "WAL sidecar"
doc_s_shm_sc:               .asciz "SHM sidecar"

TEXT_LIT doc_s_db_lock_key_pfx, "beads-rust-database-write-authority-v1\0"
TEXT_LIT doc_s_openers_key, "beads-rust-database-openers-v1\0"

// Environment variable keys (with trailing '=')
doc_env_beads_dir:          .asciz "BEADS_DIR="
doc_env_br_out_fmt:         .asciz "BR_OUTPUT_FORMAT="
doc_env_toon_def_fmt:       .asciz "TOON_DEFAULT_FORMAT="
doc_env_startup_cache:      .asciz "BR_STARTUP_CACHE="
doc_env_bd_no_db:           .asciz "BD_NO_DB="
doc_env_bd_db:              .asciz "BD_DB="
doc_env_bd_database:        .asciz "BD_DATABASE="
doc_env_beads_db:           .asciz "BEADS_DB="
doc_env_path:               .asciz "PATH="
doc_env_rust_log:           .asciz "RUST_LOG="
doc_env_stale_lock:         .asciz "BR_DOCTOR_STALE_LOCK_THRESHOLD_SECS="
doc_env_sc_dir:             .asciz "BR_STARTUP_CACHE_DIR="
doc_env_xdg_cache:          .asciz "XDG_CACHE_HOME="
doc_env_home:               .asciz "HOME="
doc_env_tmpdir:             .asciz "TMPDIR="

// Check names
doc_chk_merge_art:          .asciz "jsonl.merge_artifacts"
doc_chk_base_jsonl:         .asciz "base_jsonl"
doc_chk_runs_dir:           .asciz "doctor.runs_dir"
doc_chk_runs_create:        .asciz "doctor.runs_creatable"
doc_chk_perm_recdir:        .asciz "permissions.recovery_dir"
doc_chk_perm_wlock:         .asciz "permissions.write_lock"
doc_chk_perm_rgi:           .asciz "permissions.root_gitignore"
doc_chk_cfg_secrets:        .asciz "permissions.config_yaml_secrets"
doc_chk_br_dupes:           .asciz "br_path_dupes"
doc_chk_igi_present:        .asciz "gitignore.beads_inner_present"
doc_chk_tmp_orphan:         .asciz "tmp_files_orphan"
doc_chk_hist_size:          .asciz "br_history.size"
doc_chk_gi_beads_inner:     .asciz "gitignore.beads_inner"
doc_chk_routes_jsonl:       .asciz "routes_jsonl"
doc_chk_rust_log:           .asciz "rust_log"
doc_chk_perm_beads_dir:     .asciz "permissions.beads_dir"
doc_chk_config_yaml:        .asciz "config.yaml"
doc_chk_cfg_unk:            .asciz "config.unknown_keys"
doc_chk_pol_unk:            .asciz "policy.unknown_keys"
doc_chk_metadata_json:      .asciz "metadata.json"
doc_chk_bin_ver:            .asciz "binary_version"
doc_chk_write_lock:         .asciz "write_lock"
doc_chk_routes_targets:     .asciz "routes.targets"
doc_chk_sc_health:          .asciz "startup_cache.health"
doc_chk_sync_mp:            .asciz "sync.merge_pending"
doc_chk_perm_jww:           .asciz "permissions.jsonl_world_writable"
doc_chk_jsonl_crlf:         .asciz "jsonl_crlf"
doc_chk_jsonl_bom:          .asciz "jsonl_bom"
doc_chk_jsonl_eof:          .asciz "jsonl_eof_newline"
doc_chk_jsonl_size:         .asciz "jsonl_size"
doc_chk_jsonl_dups:         .asciz "jsonl.duplicate_ids"
doc_chk_sync_jpath:         .asciz "sync_jsonl_path"
doc_chk_sync_cm:            .asciz "sync_conflict_markers"
doc_chk_jsonl_parse:        .asciz "jsonl.parse"
doc_chk_dep_dead:           .asciz "dep.dead_closed_blocking_edges"
doc_chk_dep_fu:             .asciz "dep.fully_unblocked_open"
doc_chk_no_db_mode:         .asciz "db.no_db_mode"
doc_chk_wal_size:           .asciz "wal_size"
doc_chk_rec_pres:           .asciz "db.recovery_preservation"
doc_chk_rec_art:            .asciz "db.recovery_artifacts"
doc_chk_rec_aged:           .asciz "db.recovery_artifacts.aged"
doc_s_io_error:             .asciz ": I/O error: "
doc_s_unread_pres:          .asciz "Failed to inspect retained preservation evidence"
doc_s_unread_art:           .asciz "Failed to inspect preserved recovery artifacts"
doc_s_unread_aged:          .asciz "Failed to inspect aged recovery artifacts"
doc_chk_for_debris:         .asciz "db.foreign_recovery_debris"
doc_chk_db_sidecars:        .asciz "db.sidecars"
doc_chk_db_exists:          .asciz "db.exists"

// Finding ID helpers
doc_s_fid_needle:           .asciz "\"finding_id\":"
doc_s_fid_key:              .asciz "\"finding_id\":"
doc_s_comma_fid_key:        .asciz ",\"finding_id\":"

// Health strings
doc_s_hl_no_ws:             .asciz "no_workspace  br=0.7.6 reason=missing_dot_beads"
doc_s_hl_mid1:              .asciz "  br=0.7.6 doctor=1 db="
doc_s_hl_mid2:              .asciz " jsonl="
doc_s_hl_schema:            .asciz " schema="
doc_s_hl_merge:             .asciz " merge_artifacts=present"
doc_s_hl_wlock:             .asciz " write_lock=present"
doc_s_hl_slock:             .asciz " sync_lock=present"
doc_s_hj_1:                 .asciz "{\n  \"schema_version\": \"br.doctor.health.v1\",\n  \"status\": "
doc_s_hj_2:                 .asciz ",\n  \"exit_code\": "
doc_s_hj_bd:                .asciz ",\n  \"beads_dir_present\": "
doc_s_hj_db:                .asciz ",\n  \"db_present\": "
doc_s_hj_jl:                .asciz ",\n  \"jsonl_present\": "
doc_s_hj_mg:                .asciz ",\n  \"merge_artifacts_present\": "
doc_s_hj_wl:                .asciz ",\n  \"orphan_write_lock\": "
doc_s_hj_sl:                .asciz ",\n  \"orphan_sync_lock\": "
doc_s_hj_sv:                .asciz ",\n  \"schema_user_version\": "
doc_s_hj_sc:                .asciz ",\n  \"schema_expected\": 19,\n  \"schema_compatible\": "
doc_s_hj_ln:                .asciz ",\n  \"elapsed_ms\": 0,\n  \"line\": "
doc_s_hj_end:               .asciz "\n}\n"

// Startup lock & error strings
doc_s_beads_dir_err:        .asciz "BEADS_DIR not found or not a .beads directory: "
doc_s_cfg_err_pfx:          .asciz "Configuration error: "
doc_s_int_err_pfx:          .asciz "Internal error: "
doc_s_io_err_pfx:           .asciz "I/O error: "
doc_s_waiter_pfx:           .asciz "Configuration error: Workspace write waiter queue "
doc_s_waiter_not_dir:       .asciz ": expected a directory, not a symlink or special file"
doc_s_waiter_inspect_pfx:   .asciz "Configuration error: Failed to inspect workspace write waiter queue at "
doc_s_waiter_non_utf8:      .asciz ": non-UTF-8 waiter name"
doc_s_waiter_unexpected:    .asciz ": unexpected waiter entry"
doc_s_sl_unsafe_1:          .asciz "Configuration error: Refusing unsafe workspace write lock path "
doc_s_sl_unsafe_2:          .asciz ": expected a regular file, not a symlink or special file"
doc_s_sl_open_1:            .asciz "Configuration error: Failed to open workspace write lock at "
doc_s_sl_perm_denied:       .asciz ": Permission denied (os error 13)"
doc_s_sl_contended:         .asciz "Timed out waiting for workspace write lock at "
doc_s_sl_inspect_1:         .asciz "Configuration error: Failed to inspect workspace write lock at "
doc_s_ro_wl_rem1:           .asciz "`chmod u+w "
doc_s_ro_wl_rem2:           .asciz "` (preserve the existing lock file)"
doc_s_ro_wl_msg:            .asciz " is not writable by owner; br doctor cannot acquire the startup workspace lock for live inspection"
doc_s_ro_wl_txt1:           .asciz "br doctor found an issue before live inspection could start:\npermissions.write_lock: warn\n"
doc_s_ro_wl_txt2:           .asciz "\nRemediation: "
doc_s_ro_wl_txt3:           .asciz "\nUnderlying error: "
doc_s_live_m1:              .asciz "Workspace advisory lock at "
doc_s_live_m2:              .asciz " is owned by another process; doctor did not inspect live state"
doc_s_live_x1:              .asciz "br doctor could not begin live inspection:\nwrite_lock: warn\n"
doc_s_live_x2:              .asciz "\nWait for the owning process to finish and retry. Do not move or delete the lock inode.\nUnderlying error: "
doc_s_live_j1:              .asciz "{\n  \"ok\": false,\n  \"exit_code\": 5,\n  \"code\": \"concurrency_lost\",\n  \"inspection_state\": \"not_started\",\n  \"checks\": [\n    {\n      \"name\": \"write_lock\",\n      \"status\": \"warn\",\n      \"message\": "
doc_s_live_j2:              .asciz ",\n      \"details\": {\n        \"path\": "
doc_s_live_j3:              .asciz ",\n        \"reason\": \"live_owner\",\n        \"startup_error\": "
doc_s_live_j4:              .asciz ",\n        \"finding_id\": \"fm-concurrency_primitives-orphaned-write-lock\",\n        \"remediation\": \"Wait for the owning process to finish and retry; do not move or delete the lock inode.\"\n      }\n    }\n  ]\n}\n"
doc_s_live_t1:              .asciz "{\n  \"schema_version\": \"br.doctor.triage.v1\",\n  \"summary\": \"0 error(s) and 1 warning(s) detected\",\n  \"findings\": [\n    {\n      \"id\": \"fm-concurrency_primitives-orphaned-write-lock\",\n      \"severity\": \"P1\",\n      \"message\": "
doc_s_live_t2:              .asciz "\n    }\n  ],\n  \"actions_planned\": [],\n  \"recommended_command\": \"br doctor\",\n  \"capabilities_url\": \"br doctor capabilities --format json\",\n  \"robot_docs_command\": \"br doctor robot-docs\",\n  \"quick_ref\": {\n    \"healthy\": 0,\n    \"warn\": 1,\n    \"error\": 0\n  },\n  \"ok\": false,\n  \"exit_code\": 5,\n  \"code\": \"concurrency_lost\",\n  \"inspection_state\": \"not_started\",\n  \"lock_path\": "
doc_s_live_t3:              .asciz ",\n  \"reason\": \"live_owner\",\n  \"startup_error\": "
doc_s_live_t4:              .asciz "\n}\n"
doc_s_ro_wl_j1:             .asciz "{\n  \"ok\": false,\n  \"workspace_health\": \"degraded\",\n  \"reliability_audit\": {\n    \"source\": \"doctor.startup\",\n    \"health\": \"degraded\",\n    \"anomaly_count\": 1,\n    \"anomalies\": [\n      {\n        \"code\": \"permissions.write_lock\",\n        \"severity\": \"degraded\",\n        \"message\": "
doc_s_ro_wl_j2:             .asciz "\n      }\n    ]\n  },\n  \"checks\": [\n    {\n      \"name\": \"permissions.write_lock\",\n      \"status\": \"warn\",\n      \"message\": "
doc_s_ro_wl_j3:             .asciz ",\n      \"details\": {\n        \"path\": "
doc_s_ro_wl_j4:             .asciz ",\n        \"remediation\": "
doc_s_ro_wl_j5:             .asciz ",\n        \"startup_error\": "
doc_s_ro_wl_j6:             .asciz ",\n        \"finding_id\": \"fm-state_files-orphaned-write-lock\""
doc_s_ro_wl_jmode:          .asciz ",\n        \"mode_octal\": \""
doc_s_ro_wl_jend:           .asciz "\n      }\n    }\n  ]\n}\n"
doc_s_ro_wl_t1:             .asciz "{\n  \"schema_version\": \"br.doctor.triage.v1\",\n  \"summary\": \"0 error(s) and 1 warning(s) detected\",\n  \"findings\": [\n    {\n      \"id\": \"fm-state_files-orphaned-write-lock\",\n      \"severity\": \"P2\",\n      \"message\": "
doc_s_ro_wl_t2:             .asciz "\n    }\n  ],\n  \"actions_planned\": [],\n  \"recommended_command\": \"br doctor\",\n  \"capabilities_url\": \"br doctor capabilities --format json\",\n  \"robot_docs_command\": \"br doctor robot-docs\",\n  \"quick_ref\": {\n    \"healthy\": 0,\n    \"warn\": 1,\n    \"error\": 0\n  },\n  \"ok\": false,\n  \"exit_code\": 1,\n  \"code\": \"findings_present\",\n  \"inspection_state\": \"not_started\",\n  \"lock_path\": "
doc_s_ro_wl_t3:             .asciz ",\n  \"reason\": \"owner_not_writable\",\n  \"startup_error\": "
doc_s_ro_wl_t4:             .asciz ",\n  \"remediation\": "
doc_s_ro_wl_t5:             .asciz "\n}\n"

// File state anomaly strings
doc_s_ano_db_missing:       .asciz "database_missing"
doc_s_ano_db_missing_msg:   .asciz "database file missing"
doc_s_ano_not_sqlite:       .asciz "database_not_sqlite"
doc_s_ano_not_sqlite_msg:   .asciz "database file is not SQLite"
doc_s_ano_sidecar_mm:       .asciz "sidecar_mismatch"
doc_s_ano_sidecar_mm_msg:   .asciz "sidecar mismatch (WAL=false, SHM=true)"
doc_s_ano_trunc_wal:        .asciz "truncated_wal"
doc_s_ano_trunc_wal_msg:    .asciz "truncated WAL sidecar (<32 bytes)"
doc_s_ano_jl_cm:            .asciz "jsonl_conflict_markers"
doc_s_ano_jl_cm_msg:        .asciz "JSONL contains merge conflict markers"
doc_s_ano_jrn:              .asciz "journal_sidecar_present"
doc_s_ano_jrn_msg:          .asciz "journal sidecar present (incomplete transaction)"
doc_s_ano_old_lock:         .asciz "orphaned_lock_file"
doc_s_ano_old_lock_msg:     .asciz "orphaned lock file (.beads.lock) present"
doc_s_ano_jp_code:          .asciz "jsonl_parse_error"
doc_s_ano_jp_pfx:           .asciz "JSONL parse error: "
doc_s_ano_pres_code:        .asciz "preservation_unverified"
doc_s_ano_pres_pfx:         .asciz "local-state preservation unverified: "
doc_s_ano_stale_rec:        .asciz "stale_recovery_artifacts"
doc_s_ano_stale_rec_msg:    .asciz "stale recovery artifacts present"
doc_s_ano_sc_1:             .asciz "sidecar mismatch (WAL="
doc_s_ano_sc_2:             .asciz ", SHM="

// Early & middle check strings
doc_s_merge_art_msg:        .asciz "Merge artifacts detected in .beads/"
doc_s_j_obj_path:           .asciz "{\"path\":"
doc_s_j_art_kind:           .asciz ",\"artifact_kind\":"
doc_s_j_cm_found:           .asciz ",\"conflict_markers_found\":"
doc_s_j_files:              .asciz "\"files\":"
doc_s_j_artifacts:          .asciz ",\"artifacts\":"
doc_s_j_canon_jl:           .asciz ",\"canonical_jsonl\":"
doc_s_j_merge_rec:          .asciz ",\"recovery\":[{\"kind\":\"quarantine\",\"command\":\"br doctor --repair\"},{\"kind\":\"undo\",\"command\":\"br doctor undo <run-id>\"}]"

doc_s_base_symlink_msg:     .asciz " is a symlink — refusing to trust it as a merge anchor"
doc_s_j_path:               .asciz "\"path\":"
doc_s_j_kind_symlink:       .asciz ",\"kind\":\"symlink\""
doc_s_base_stale_1:         .asciz "Merge anchor "
doc_s_base_stale_2:         .asciz " is older than the live JSONL — 3-way merges will diff against stale state"
doc_s_j_kind_stale_live:    .asciz ",\"kind\":\"stale\",\"live_jsonl\":"

doc_s_runs_dir_msg1:        .asciz " run directories accumulated in "
doc_s_runs_dir_msg2:        .asciz "; consider pruning (operator-driven; doctor cannot auto-prune its own audit history)"
doc_s_j_runs_dir:           .asciz "\"runs_dir\":"
doc_s_j_run_count:          .asciz ",\"run_count\":"
doc_s_j_runs_tail:          .asciz ",\"threshold\":50,\"remediation\":\"Operator: review and prune via `find .doctor/runs/ -maxdepth 1 -mtime +30 | xargs mv -t .doctor/runs/quarantine/`\""

doc_s_not_w_mid:            .asciz " is not writable by owner (mode "
doc_s_ow_msg_0:             .asciz "); next `br doctor --repair` will fail to create a per-run audit dir"
doc_s_ow_msg_1:             .asciz "); next `br doctor --repair` will fail to quarantine the DB family before rebuild"
doc_s_ow_msg_2:             .asciz "); `doctor --repair` will skip `.gitignore` repair until owner-write is restored"
doc_s_ow_rem_01:            .asciz "` or move it aside before re-running `--repair`"
doc_s_ow_rem_2:             .asciz "` or hand-edit before re-running `--repair`"
doc_s_j_mode_octal:         .asciz ",\"mode_octal\":"
doc_s_j_remediation:        .asciz ",\"remediation\":"
doc_s_wl_nonreg_msg:        .asciz ".beads/.write.lock is not a regular file; permission probe skipped (the write_lock check reports the non-regular node itself)"
doc_s_perm_wl_tail:         .asciz "); every mutating `br` invocation will fail to acquire the workspace lock"

doc_s_cfg_sec_msg1:         .asciz " is world-readable (mode "
doc_s_cfg_sec_msg2:         .asciz ") and appears to contain secret-shaped values; consider `chmod 0600 "
doc_s_chmod_0600:           .asciz "chmod 0600 "
doc_s_chmod_uw:             .asciz "chmod u+w "
doc_s_chmod_ow:             .asciz "chmod o-w "
doc_s_j_matched_kw:         .asciz ",\"matched_keywords\":"

doc_s_br_dupes_msg1:        .asciz "Found "
doc_s_br_dupes_msg2:        .asciz " `br` executables on $PATH — operator may be confused which one runs"
doc_s_j_br_paths:           .asciz "\"br_paths\":"
doc_s_j_br_dupes_rem:       .asciz ",\"remediation\":\"Reorder PATH so the canonical install resolves first, or remove stale copies\""

doc_s_igi_incomp:           .asciz " exists but is missing expected pattern(s): "
doc_s_j_igi_incomp:         .asciz ",\"kind\":\"incomplete\",\"missing_patterns\":"
doc_s_igi_missing_msg:      .asciz " is missing; transient .beads/ state can leak into git history"
doc_s_j_kind_missing_exp:   .asciz ",\"kind\":\"missing\",\"expected_patterns\":"
doc_s_igi_rem_create1:      .asciz "Create "
doc_s_igi_rem_create2:      .asciz " with at least: "
doc_s_igi_symlink_msg:      .asciz " is a symlink; git ignore files in the working tree must be regular files to reliably protect .beads/ state"
doc_s_j_kind_symlink_exp:   .asciz ",\"kind\":\"symlink\",\"expected_patterns\":"
doc_s_igi_rem_repl1:        .asciz "Replace "
doc_s_igi_rem_repl2:        .asciz " with a regular file containing at least: "
doc_s_igi_all_joined:       .asciz "*.db, *.db-journal, *.db-shm, *.db-wal*, *-fsqlite-ns-gate, *-fsqlite-ns-use, *.vacuum-wal-cert*, *.fsqlite-migration-state, .br-wal-index-*/, .br_recovery/, .br_history/, .write.lock, .write-waiters.lock/, *.lock, *.tmp"
doc_s_igi_all_json:         .asciz "[\"*.db\",\"*.db-journal\",\"*.db-shm\",\"*.db-wal*\",\"*-fsqlite-ns-gate\",\"*-fsqlite-ns-use\",\"*.vacuum-wal-cert*\",\"*.fsqlite-migration-state\",\".br-wal-index-*/\",\".br_recovery/\",\".br_history/\",\".write.lock\",\".write-waiters.lock/\",\"*.lock\",\"*.tmp\"]"

doc_s_tmp_msg:              .asciz " orphan tmp file(s) older than 3600s under "
doc_s_j_tmp_tail:           .asciz ",\"age_threshold_secs\":3600,\"remediation\":\"Verify no peer process is writing, then run br doctor --repair to quarantine the tmp files\""

doc_s_hist_msg1:            .asciz " snapshot file(s) accumulated in "
doc_s_hist_msg2:            .asciz "; consider pruning"
doc_s_j_hist_dir:           .asciz "\"history_dir\":"
doc_s_j_snap_cnt:           .asciz ",\"snapshot_count\":"
doc_s_j_hist_tail:          .asciz ",\"threshold\":100,\"remediation\":\"Review and archive old snapshots; `br history` commands manage selectively\""
doc_s_hist_err_pfx:         .asciz "Configuration error: History directory '"
doc_s_hist_err_symlink:     .asciz "' must not be a symlink"
doc_s_hist_err_notdir:      .asciz "' must be a directory"
doc_s_hist_inspect_msg:     .asciz "Could not inspect history directory "
doc_s_j_error:              .asciz ",\"error\":"
doc_s_j_hist_err_tail:      .asciz ",\"remediation\":\"Inspect .beads/.br_history/ permissions and symlink shape\""

doc_s_rgi_off_msg:          .asciz "Root .gitignore excludes .beads/.gitignore — br's ignore rules are ineffective. Remove the offending line(s) from .gitignore to fix: "
doc_s_j_gi_path:            .asciz "\"gitignore_path\":"
doc_s_j_off_pats:           .asciz ",\"offending_patterns\":"
doc_s_rgi_io_pfx:           .asciz "Could not inspect root .gitignore: I/O error: "
doc_s_rgi_utf8_err:         .asciz "Could not inspect root .gitignore: I/O error: stream did not contain valid UTF-8"
doc_s_rgi_symlink:          .asciz "Could not inspect root .gitignore: Configuration error: refusing to inspect or repair symlinked root .gitignore: "
doc_s_rgi_notreg:           .asciz "Could not inspect root .gitignore: Configuration error: root .gitignore is not a regular file: "

doc_s_no_routes_msg:        .asciz "No routes.jsonl present (cross-project routing is optional)"
doc_s_rt_miss_pfx:          .asciz "missing `prefix` field"
doc_s_rt_nonstr_pfx:        .asciz "non-string `prefix` field"
doc_s_rt_empty_pfx:         .asciz "empty `prefix` field"
doc_s_rt_miss_path:         .asciz "missing `path` field"
doc_s_rt_nonstr_path:       .asciz "non-string `path` field"
doc_s_rt_empty_path:        .asciz "empty `path` field"
doc_s_j_obj_line:           .asciz "{\"line\":"
doc_s_j_reason:             .asciz ",\"reason\":"
doc_s_j_reasons:            .asciz ",\"reasons\":"
doc_s_rt_clean_msg:         .asciz " routes parsed cleanly"
doc_s_j_valid_cnt:          .asciz ",\"valid_count\":"
doc_s_rt_bad_msg1:          .asciz " malformed route line(s) in routes.jsonl ("
doc_s_rt_bad_msg2:          .asciz " valid). Operator must rewrite manually; doctor never auto-rewrites routes."
doc_s_j_malformed:          .asciz ",\"malformed_lines\":"

doc_s_rl_unset_msg:         .asciz "RUST_LOG unset; release default is quiet enough for --json"
doc_s_rl_unset_det:         .asciz "\"rust_log\":null"
doc_s_rl_bare_info:         .asciz "bare_level_info"
doc_s_rl_bare_debug:        .asciz "bare_level_debug"
doc_s_rl_bare_trace:        .asciz "bare_level_trace"
doc_s_rl_dir_info:          .asciz "directive_info"
doc_s_rl_dir_debug:         .asciz "directive_debug"
doc_s_rl_dir_trace:         .asciz "directive_trace"
doc_s_rl_dir_target:        .asciz "directive_target_only"
doc_s_rl_dir_unclass:       .asciz "directive_unclassified"
doc_s_rl_quiet_tail:        .asciz " (quiet)"
doc_s_rl_warn_tail:         .asciz " would dump verbose tracing to stderr and break agents parsing --json. Run `export RUST_LOG=error` as documented in README.md."
doc_s_j_rust_log:           .asciz "\"rust_log\":"
doc_s_j_rl_fix:             .asciz ",\"recommended_fix\":\"export RUST_LOG=error\""

// Late group check strings
doc_s_pbd_unstat:           .asciz " not stat-able; deferring to beads_dir check"
#ifdef OS_WIN
doc_s_pbd_ok_msg:           .asciz "POSIX user-write bit check is not applicable on this platform"
doc_s_j_windows:            .asciz ",\"platform\":\"windows\""
#else
doc_s_pbd_ok_msg:           .asciz "`.beads/` and critical children are user-writable"
#endif
doc_s_pbd_warn1:            .asciz " path(s) under .beads/ lack the user-write bit: "
doc_s_pbd_warn2:            .asciz ". Operator must fix manually; doctor never auto-chmods."
doc_s_j_beads_dir:          .asciz "\"beads_dir\":"
doc_s_j_comma_bd:           .asciz ",\"beads_dir\":"
doc_s_j_ro_paths:           .asciz ",\"readonly_paths\":"
doc_s_j_fix:                .asciz ",\"fix\":"
doc_s_j_kind:               .asciz ",\"kind\":"

doc_s_cfg_absent_msg:       .asciz "No .beads/config.yaml present (project config is optional)"
doc_s_cfg_empty_msg:        .asciz "config.yaml is empty (all defaults)"
doc_s_j_bytes_0:            .asciz ",\"bytes\":0"
doc_s_cfg_clean1:           .asciz "config.yaml parses cleanly ("
doc_s_bytes_paren:          .asciz " bytes)"
doc_s_j_bytes:              .asciz ",\"bytes\":"
doc_s_j_obj_key:            .asciz "{\"key\":"
doc_s_j_nearest:            .asciz ",\"nearest\":"
doc_s_cfg_unk_msg1:         .asciz "config.yaml sets "
doc_s_cfg_unk_msg2:         .asciz " key(s) br does not read: "
doc_s_cfg_unk_msg3:         .asciz " (run `br config schema` for the keys it honors)"
doc_s_j_unk_keys:           .asciz ",\"unknown_keys\":"

doc_s_pol_unk1:             .asciz " has "
doc_s_pol_unk2:             .asciz " unknown key(s) that br ignores, so the rules they were meant to configure are NOT enforced: "
doc_s_pol_unk3:             .asciz ". Check for typos (run `br doctor` for details)."

doc_s_meta_absent_msg:      .asciz "No .beads/metadata.json present (br uses defaults: beads.db + issues.jsonl)"
doc_s_j_drift_db:           .asciz "{\"field\":\"database\",\"value\":"
doc_s_j_drift_jl:           .asciz "{\"field\":\"jsonl_export\",\"value\":"
doc_s_j_exp_path:           .asciz ",\"expected_path\":"
doc_s_j_tgt_missing:        .asciz ",\"reason\":\"target_missing\"}"
doc_s_meta_ok1:             .asciz "metadata.json parses cleanly ("
doc_s_meta_ok2:             .asciz " bytes); declared targets exist on disk"
doc_s_j_database:           .asciz ",\"database\":"
doc_s_j_jsonl_export:       .asciz ",\"jsonl_export\":"
doc_s_meta_drift1:          .asciz "metadata.json declares "
doc_s_meta_drift2:          .asciz " field(s) ("
doc_s_meta_drift3:          .asciz ") pointing at files that don't exist; operator must reconcile by either renaming the on-disk file or editing metadata.json."
doc_s_meta_fix1:            .asciz "Inspect "
doc_s_meta_fix2:            .asciz " and the listed expected_path entries; either rename the file or update metadata.json."
doc_s_j_drift:              .asciz ",\"drift\":"
doc_s_j_rec_fix:            .asciz ",\"recommended_fix\":"

doc_s_bv_notin_msg:         .asciz "Running br 0.7.6; no beads_rust Cargo.toml reachable from .beads/ — not flagging"
doc_s_bv_notin_det:         .asciz "\"binary_version\":\"0.7.6\",\"not_in_beads_rust_repo\":true"
doc_s_bv_nover1:            .asciz "Running br 0.7.6; beads_rust Cargo.toml at "
doc_s_bv_nover2:            .asciz " has no readable version"
doc_s_j_bv_cargo:           .asciz "\"binary_version\":\"0.7.6\",\"cargo_toml\":"
doc_s_bv_badsv1:            .asciz "Running br 0.7.6; Cargo.toml version "
doc_s_bv_badsv2:            .asciz " is not parseable semver"
doc_s_bv_ok1:               .asciz "Running br 0.7.6; matches (or is ahead of) Cargo.toml at "
doc_s_j_bv_tree:            .asciz "\"binary_version\":\"0.7.6\",\"tree_version\":"
doc_s_j_cargo_toml:         .asciz ",\"cargo_toml\":"
doc_s_bv_warn1:             .asciz "Running br 0.7.6 but beads_rust Cargo.toml at "
doc_s_bv_warn2:             .asciz " declares "
doc_s_bv_warn3:             .asciz ". Rebuild + reinstall to pick up the newer tree."
doc_s_bv_fix1:              .asciz "cd "
doc_s_bv_fix2:              .asciz " && cargo install --path . --locked"
doc_s_j_repo_root:          .asciz ",\"repo_root\":"

doc_s_wl_absent_msg:        .asciz "No .beads/.write.lock present (no writer contention)"
doc_s_wl_nonreg1:           .asciz ".beads/.write.lock is a "
doc_s_wl_nonreg2:           .asciz ", not a regular file; a symlinked or otherwise non-regular lock node silently relocates or breaks workspace mutual exclusion. Verify no live writer is running, then move the node aside manually — br never modifies the lock node itself; the next mutating call recreates a regular lock file"
doc_s_j_wl_nonreg:          .asciz ",\"reason\":\"non_regular_lock_node\",\"node_kind\":"
doc_s_wl_free1:             .asciz ".beads/.write.lock file is "
doc_s_wl_free2:             .asciz "s old but the advisory lock is FREE (non-blocking probe acquired it). Lock acquisition never updates mtime, so file age alone is not evidence of an orphan."
doc_s_j_age_secs:           .asciz ",\"age_secs\":"
doc_s_j_wl_free:            .asciz ",\"reason\":\"probe_acquired_free\""
doc_s_wl_unreadable_msg:    .asciz ".beads/.write.lock present but mtime unreadable; cannot assess staleness"
doc_s_wl_future_msg:        .asciz ".beads/.write.lock has an mtime in the future (clock skew?); review manually"
doc_s_j_wl_future:          .asciz ",\"reason\":\"mtime_in_future\""
doc_s_wl_ok1:               .asciz ".beads/.write.lock is "
doc_s_wl_ok2:               .asciz "s old (within "
doc_s_wl_ok3:               .asciz "s threshold); not stale"
doc_s_j_thresh_secs:        .asciz ",\"threshold_secs\":"
doc_s_j_wl_persist:         .asciz ",\"reason\":\"persistent_advisory_inode\""
doc_s_wl_live_msg:          .asciz ".beads/.write.lock is currently held by a live process (non-blocking probe would block) — possibly this doctor run itself, which holds the workspace lock while checking; a held advisory lock is never an orphan"
doc_s_j_wl_live:            .asciz ",\"reason\":\"persistent_advisory_inode\",\"probe_result\":\"would_block_live_holder\""
doc_s_wl_stale1:            .asciz "s old (threshold "
doc_s_wl_stale2:            .asciz "s) and the lock state could not be probed. Investigate whether a process holds it; do NOT move or rename the file — a holder keeps the old inode locked while the next writer would create and lock a new one, splitting mutual exclusion."
doc_s_j_mtime:              .asciz ",\"mtime\":"
doc_s_j_wl_stale_tail:      .asciz ",\"reason\":\"stale_mtime\",\"probe\":\"failed\",\"investigate_holders\":\"lsof -- .beads/.write.lock; pgrep -af 'br ' | grep -v doctor | grep -v grep\",\"env_override\":\"BR_DOCTOR_STALE_LOCK_THRESHOLD_SECS\""

doc_s_rt_tgt_none_msg:      .asciz "No local or town routes.jsonl present (route targets are optional)"
doc_s_under_beads:          .asciz "_beads"
doc_s_mayor_town:           .asciz "mayor/town.json"
doc_s_rt_tgt_inv_msg:       .asciz "Could not resolve route targets because routes.jsonl is invalid"
doc_s_j_rt_file:            .asciz "{\"route_file\":"
doc_s_j_rt_pfx:             .asciz ",\"prefix\":"
doc_s_j_rt_path:            .asciz ",\"path\":"
doc_s_j_rt_empty:           .asciz ",\"reason\":\"empty route path\"}"
doc_s_rt_notfound:          .asciz "Configuration error: Redirect target not found: "
doc_s_rt_mustbe:            .asciz "Configuration error: Redirect target must be a .beads or _beads directory: "
doc_s_j_rt_target:          .asciz ",\"target\":"
doc_s_rt_tgt_ok:            .asciz " route target(s) resolved cleanly"
doc_s_j_paths_open:         .asciz "\"paths\":["
doc_s_j_rt_cnt:             .asciz "],\"route_count\":"
doc_s_j_res_cnt:            .asciz ",\"resolved_count\":"
doc_s_rt_tgt_warn1:         .asciz " route target(s) failed to resolve ("
doc_s_rt_tgt_warn2:         .asciz " resolved). Update routes.jsonl or the referenced project paths."
doc_s_j_unres_rts:          .asciz ",\"unresolved_routes\":"

doc_s_utf8_err:             .asciz "stream did not contain valid UTF-8"
doc_s_sc_inv_err:           .asciz "invalid startup cache record"
doc_s_sc_warn_pfx:          .asciz "1 poisoned startup-cache file(s) under "
doc_s_j_sc_pois:            .asciz "\"poisoned\":[{\"path\":"
doc_s_j_sc_dir:             .asciz "}],\"cache_dir\":"

doc_s_mp_miss1:             .asciz "Could not prove that no sync merge is pending: Sync conflict: Pending sync-merge state is unknown because database '"
doc_s_mp_miss2:             .asciz "' is missing"
doc_s_j_mp_miss1:           .asciz "\"pending\":\"unknown\",\"database_path\":"
doc_s_j_mp_miss2:           .asciz ",\"remediation\":\"Restore read-only access to the database family, then rerun `br doctor`. Mutating commands must remain disabled until pending merge state can be inspected.\",\"schema_user_version\":null,\"schema_expected\":19,\"schema_state\":\"indeterminate\""

// Section 5 JSONL, dep-graph, WAL, recovery strings
doc_s_jww_msg1:             .asciz " is world-writable (mode "
doc_s_jww_msg2:             .asciz "); anyone could inject issues that `br sync` reimports"
doc_s_crlf_msg1:            .asciz " contains CRLF line endings (scanned first "
doc_s_crlf_msg2:            .asciz " bytes); git diff and streaming JSONL parsers may misbehave"
doc_s_j_crlf_mid:           .asciz ",\"scanned_bytes\":"
doc_s_j_crlf_tail:          .asciz ",\"remediation\":\"Convert line endings to LF for the selected JSONL export\""
doc_s_bom_msg:              .asciz " starts with a UTF-8 BOM (0xEF 0xBB 0xBF); JSONL parsers will fail on the first record"
doc_s_j_bom_tail:           .asciz ",\"remediation\":\"`br doctor --repair` strips the BOM when the selected JSONL is inside the workspace; otherwise strip it manually\""
doc_s_eof_msg:              .asciz " does not end with a newline; line-oriented tools may skip the last record"
doc_s_j_eof_mid:            .asciz ",\"last_byte\":"
doc_s_j_eof_tail:           .asciz ",\"remediation\":\"`br doctor --repair` will append a single newline when the selected JSONL is inside the workspace; otherwise append one manually\""
doc_s_jsz_msg2:             .asciz " MB (>100 MB threshold); flushes will be slow and may pressure low-RAM hosts"
doc_s_j_size_bytes:         .asciz ",\"size_bytes\":"
doc_s_j_jsz_tail:           .asciz ",\"threshold_bytes\":104857600,\"remediation\":\"Close stale issues, archive old comments, or split the workspace\""
doc_s_jdup_msg1:            .asciz " contains "
doc_s_jdup_msg2:            .asciz " duplicate id(s) across "
doc_s_jdup_msg3:            .asciz " record(s); usually an unresolved merge artifact"
doc_s_j_jdup_1:             .asciz ",\"distinct_duplicate_ids\":"
doc_s_j_jdup_2:             .asciz ",\"total_duplicate_records\":"
doc_s_j_jdup_3:             .asciz ",\"sample_duplicate_ids\":"
doc_s_j_jdup_4:             .asciz ",\"remediation\":\"If SQLite is authoritative, run `br sync --flush-only` to regenerate JSONL; if JSONL is authoritative, edit out stale duplicate records before import/rebuild\""
doc_s_sjp_ok_msg:           .asciz "JSONL path is within sync allowlist"
doc_s_sjp_nonreg:           .asciz "JSONL path is not a regular file"
doc_s_sjp_nonreg_rem:       .asciz ",\"remediation\":\"Replace the path with a regular .jsonl file\""
doc_s_sjp_external:         .asciz ",\"external\":true"
doc_s_sjp_bad:              .asciz "Configured external JSONL path is invalid: Configuration error: "
doc_s_sjp_x_ok:             .asciz "Configured external JSONL path is valid for sync I/O"
doc_s_sjp_x_name:           .asciz " must be a .jsonl file"
doc_s_sjp_x_link:           .asciz " must not be a symlink"
doc_s_sjp_x_odd:            .asciz " must be a regular file"
doc_s_sjp_git:              .asciz "JSONL path targets git internals: "
doc_s_sjp_utf8:             .asciz "Invalid JSONL path (not valid UTF-8)"
doc_s_sjp_utf8_rem:         .asciz ",\"remediation\":\"Ensure the path is valid UTF-8\""
doc_s_sjp_reason:           .asciz ",\"reason\":"
doc_s_sjp_git_rem:          .asciz ",\"remediation\":\"Move JSONL file inside .beads/ directory\""
doc_s_sjp_dots:             .asciz "JSONL path contains traversal sequences"
doc_s_sjp_dots_rem:         .asciz ",\"remediation\":\"Remove '..' sequences from path\""
doc_s_sjp_ext:              .asciz ",\"extension\":"
doc_s_sjp_ext_msg:          .asciz "JSONL path has disallowed extension: "
doc_s_sjp_ext_rem:          .asciz ",\"remediation\":\"Use a .jsonl extension for JSONL files\""
doc_s_sjp_symlink:          .asciz "\"symlink\":"
doc_s_sjp_target:           .asciz ",\"target\":"
doc_s_sjp_link:             .asciz "JSONL path is a symlink pointing outside .beads/"
doc_s_sjp_link_rem:         .asciz ",\"remediation\":\"Remove symlink and use a regular file inside .beads/\""
doc_s_sjp_away:             .asciz "JSONL path is outside .beads/ directory"
doc_s_sjp_away_rem:         .asciz ",\"remediation\":\"Use --allow-external-jsonl flag or move JSONL inside .beads/\""
doc_s_vp_path:              .asciz "Path '"
doc_s_vp_link:              .asciz "Symlink '"
doc_s_vp_dots:              .asciz "' contains traversal sequences"
doc_s_vp_odd:               .asciz "' must be a regular file"
doc_s_vp_git:               .asciz "' targets git internals - sync never accesses .git/ (safety invariant NGI-3)"
doc_s_vp_outside:           .asciz "' is outside the beads directory '"
doc_s_quote1:               .asciz "'"
doc_s_quote_colon:          .asciz "': "
doc_s_here:                 .asciz "."
doc_s_vp_gone:              .asciz "Failed to canonicalize path '"
doc_s_sjp_out2:             .asciz "' points outside beads directory to '"
doc_s_cm_ok_msg:            .asciz "No merge conflict markers found"
doc_s_cm_no_scan:           .asciz "Could not scan for conflict markers: "
doc_s_cm_config:            .asciz "Configuration error: "
doc_s_cm_io:                .asciz "I/O error: "
doc_s_cm_error:             .asciz ",\"error\":\""
doc_s_jp_no_file:           .asciz "Failed to read JSONL: Configuration error: "
doc_s_cm_err1:              .asciz "Found "
doc_s_cm_err2:              .asciz " merge conflict marker(s) in JSONL"
doc_s_j_cm_type:            .asciz ",\"type\":"
doc_s_j_cm_branch:          .asciz ",\"branch\":"
doc_s_j_count:              .asciz ",\"count\":"
doc_s_j_cm_prev:            .asciz ",\"markers_preview\":"
doc_s_j_cm_rem:             .asciz ",\"remediation\":\"Resolve git merge conflicts in the JSONL file before running sync\""
doc_s_no_jsonl_msg:         .asciz "No JSONL file found (.beads/issues.jsonl or .beads/beads.jsonl)"
doc_s_jp_read_err:          .asciz "Failed to read JSONL: I/O error: "
doc_s_jp_expval:            .asciz "expected value at line 1 column 1"
doc_s_jp_dupid1:            .asciz "Duplicate issue id '"
doc_s_jp_ok1:               .asciz "Parsed "
doc_s_jp_ok2:               .asciz " records"
doc_s_j_records:            .asciz ",\"records\":"
doc_s_jp_bad1:              .asciz "Malformed or invalid issue records: "
doc_s_j_jp_lines:           .asciz ",\"invalid_lines\":"
doc_s_j_jp_cnt:             .asciz ",\"invalid_count\":"
doc_s_j_jp_ex:              .asciz ",\"invalid_examples\":"

doc_s_j_obj_id:             .asciz "{\"id\":"
doc_s_j_dg_dead:            .asciz ",\"dead_blockers\":"
doc_s_j_dg_sat:             .asciz ",\"satisfied_blockers\":"
doc_s_j_dg_dang:            .asciz ",\"dangling_blockers\":"
doc_s_dg_r_inprog:          .asciz "claimed (status in_progress)"
doc_s_dg_r_def:             .asciz "status deferred"
doc_s_dg_r_pin_st:          .asciz "status pinned"
doc_s_dg_r_custom:          .asciz "custom status"
doc_s_dg_r_defer:           .asciz "defer_until in the future"
doc_s_dg_r_hier:            .asciz "blocked through the parent-child hierarchy"
doc_s_dg_dead_ok:           .asciz " open issue(s) have blocking edges whose blockers are closed (satisfied dependencies — the normal result of completing work)"
doc_s_j_dg_cnt:             .asciz "\"count\":"
doc_s_j_dg_issues:          .asciz ",\"issues\":"
doc_s_j_dg_dead_ok_tail:    .asciz ",\"dangling_count\":0,\"note\":\"Satisfied edges record completed dependencies and need no action; removing them would delete dependency history.\""
doc_s_dg_dang_msg:          .asciz " open issue(s) have dangling blocking edges (blocker absent from JSONL): "
doc_s_j_dg_dang_cnt:        .asciz ",\"dangling_count\":"
doc_s_j_dg_dang_rem:        .asciz ",\"remediation\":\"Remove or update the dangling `blocks`/dependency edges (e.g. `br dep remove`) so each blocker reflects an existing issue. Edges whose blockers are merely closed (`satisfied_blockers`) are history and should be left alone.\""
doc_s_j_dg_ready:           .asciz ",\"ready\":"
doc_s_j_dg_excl:            .asciz ",\"excluded\":"
doc_s_j_dg_stale:           .asciz ",\"stale_blocked\":"
doc_s_dg_fu_ok1:            .asciz " open issue(s) have all blockers completed ("
doc_s_dg_fu_ok2:            .asciz " ready to work, "
doc_s_dg_fu_ok3:            .asciz " deliberately excluded from ready)"
doc_s_dg_fu_warn:           .asciz " open issue(s) still have status `blocked` although every blocker is closed or absent and no parent-child blocker gates them: "
doc_s_j_dg_fu_rem:          .asciz ",\"remediation\":\"These issues have status `blocked` but no live blocker or parent-child gate remains — update their status (e.g. `br update <id> --status open`) so they surface as ready.\""

doc_s_nodb_msg:             .asciz "--no-db (JSONL-only): skipped 4 DB-backed check(s)"
doc_s_j_nodb_det:           .asciz "\"skipped_checks\":[\"db.recovery_dir_writable\",\"db.bloat_vs_jsonl\",\"db.wal_oversized\",\"db.inspect\"]"
doc_s_wal_msg2:             .asciz "MB (>32MB threshold); SQLite auto-checkpoint may be blocked by a long-running read snapshot"
doc_s_j_wal_tail:           .asciz ",\"threshold_bytes\":33554432,\"remediation\":\"Run `br doctor --repair --only fm-state_files-wal-oversized` or manually run `PRAGMA wal_checkpoint(TRUNCATE)` against the selected SQLite database\""
doc_s_rec_art1:             .asciz "Preserved recovery artifacts remain for this database family ("
doc_s_rec_art2:             .asciz " item(s))"
doc_s_pm_io_pfx:            .asciz "I/O error: "
doc_s_pm_notreg:            .asciz "Configuration error: verification marker is not a regular file within the 16 MiB limit"
doc_s_pm_toobig:            .asciz "Configuration error: verification marker exceeds the 16 MiB limit"
doc_s_pm_invjson:           .asciz "JSON error: invalid marker JSON"
doc_s_pm_notfail:           .asciz "Configuration error: verification marker does not describe a failed verification"
doc_s_pm_baddw:             .asciz "invalid dirty_preservation_warnings"
doc_s_pm_badhw:             .asciz "invalid history_preservation_warnings"
doc_s_pm_k_outcome:         .asciz "outcome"
doc_s_pm_v_verfail:         .asciz "verification_failed"
doc_s_pm_k_pver:            .asciz "preservation_verified"
doc_s_pm_k_dw:              .asciz "dirty_preservation_warnings"
doc_s_pm_k_hw:              .asciz "history_preservation_warnings"
doc_s_pm_miss_out1:         .asciz "JSON error: missing field `outcome` at line "
doc_s_pm_col:               .asciz " column "
doc_s_pm_unr1:              .asciz "prior verification evidence '"
doc_s_pm_unr2:              .asciz "' could not be read ("
doc_s_pm_unr3:              .asciz "); preservation of earlier local state could not be established"
doc_s_pm_chk1:              .asciz "Local-state preservation remains unverified from "
doc_s_pm_chk2:              .asciz " previous repair attempt(s). Inspect the retained recovery files and resolve the preservation failures before retiring their verification markers; --allow-repeated-repair does not establish preservation."
doc_s_j_pm_1:               .asciz "\"markers\":"
doc_s_j_pm_2:               .asciz ",\"preservation_verified\":false,\"dirty_preservation_warnings\":"
doc_s_j_pm_3:               .asciz ",\"history_preservation_warnings\":"
doc_s_pm_rebfail_mid:       .asciz ".rebuild-failed"
TEXT_LIT doc_s_rep_pres_err1, "Error: Cannot repair: previous JSONL rebuild verification failed: prior failed recovery evidence remains at '"
TEXT_LIT doc_s_rep_pres_err2, "' among "
TEXT_LIT doc_s_rep_pres_err3, " preserved database-family artifact(s). Inspect and preserve the recovery evidence before rerunning with --allow-repeated-repair.\n"
TEXT_LIT doc_s_rep_pres_warn, "Warning: Prior local-state preservation remains unverified; inspect the retained recovery files. --allow-repeated-repair does not recover or verify the missing state. No repair writes were applied.\n"
doc_s_j_rec_arts:           .asciz "\"artifacts\":"
doc_s_rec_aged_msg:         .asciz " recovery artifact(s) older than 30 days — eligible for quarantine via --repair"
doc_s_j_ttl_30:             .asciz ",\"ttl_days\":30"
doc_s_fd_msg1:              .asciz " foreign recovery artifact(s) in .beads/ were not created by br ("
doc_s_fd_dir1:              .asciz " directory, "
doc_s_fd_dir2:              .asciz " directories, "
doc_s_fd_msg2:              .asciz " file(s), "
doc_s_fd_msg3:              .asciz " MB); br will not remove them"
doc_s_j_fd_1:               .asciz "\"directories\":"
doc_s_j_fd_2:               .asciz ",\"files\":"
doc_s_j_fd_3:               .asciz ",\"bytes_are_lower_bound\":"
doc_s_j_fd_4:               .asciz ",\"remediation\":\"Inspect with `du -sh .beads/*` and remove what you no longer need. br never created these and will not delete them.\",\"finding_id\":\"fm-state_files-recovery-artifacts-orphaned\""
doc_s_db_miss_pfx:          .asciz "Missing database file at "

// Report renderer strings
doc_s_nowk_text:            .asciz "br doctor\nERROR beads_dir: Missing .beads directory (run `br init`)\n"
doc_s_nowk_json:            .asciz "{\"ok\":false,\"checks\":[{\"name\":\"beads_dir\",\"status\":\"error\",\"message\":\"Missing .beads directory (run `br init`)\",\"details\":{\"finding_id\":\"fm-configs-metadata-json-stale\"}}]}\n"
doc_s_rep_txt_name:         .asciz "br doctor\n"
doc_s_rep_txt_hdr:          .asciz "HEALTH workspace: "
doc_s_rep_eng_a:            .asciz "ENGINE frankensqlite 0.4.10 (fsqlite); sidecars: "
doc_s_lease_none:           .asciz "no lease file"
doc_s_lease_held:           .asciz "lease held"
doc_s_lease_free:           .asciz "lease free"
doc_s_lease_pres:           .asciz "lease present"
doc_s_rep_eng_rec:          .asciz "; recovery artifacts: "
doc_s_rj_1:                 .asciz "{\"ok\":"
doc_s_rj_only:              .asciz ",\"checks\":["
doc_s_rj_2:                 .asciz ",\"workspace_health\":"
doc_s_rj_3:                 .asciz ",\"reliability_audit\":{\"source\":\"doctor.inspect\",\"health\":"
doc_s_rj_3k:                .asciz ",\"reliability_audit\":{\"source\":\"doctor.jsonl_rebuild.post_repair\",\"health\":"
doc_s_rj_4:                 .asciz ",\"anomaly_count\":"
doc_s_rj_5:                 .asciz ",\"anomalies\":["
doc_s_rj_ano_1:             .asciz "{\"code\":"
doc_s_rj_ano_2:             .asciz ",\"severity\":"
doc_s_rj_ano_3:             .asciz ",\"message\":"
doc_s_rj_checks:            .asciz "]},\"checks\":["
doc_s_rj_chk_1:             .asciz "{\"name\":"
doc_s_rj_chk_2:             .asciz ",\"status\":"
doc_s_rj_chk_det:           .asciz ",\"details\":{"
doc_s_rj_eng_1:             .asciz ",\"engine\":{\"name\":\"frankensqlite\",\"crate\":\"fsqlite\",\"version\":\"0.4.10\",\"database\":"
doc_s_rj_eng_2:             .asciz ",\"sidecars\":["
doc_s_rj_eng_3:             .asciz "],\"sole_opener_lease\":"
doc_s_rj_eng_held:          .asciz ",\"held\":"
doc_s_rj_eng_4:             .asciz ",\"recovery_artifacts\":["
doc_s_rj_eng_5:             .asciz "],\"recovery_artifacts_truncated\":"
doc_s_rj_end:               .asciz "}\n"
doc_s_j_ef_file:            .asciz "{\"file\":"
doc_s_j_ef_age:             .asciz ",\"age_s\":"

// Table entry strings: engine sidecar suffixes
doc_esfx_0: .asciz "-wal"
doc_esfx_1: .asciz "-shm"
doc_esfx_2: .asciz "-wal-cert"
doc_esfx_3: .asciz "-wal-cert-head"
doc_esfx_4: .asciz "-ns"
doc_esfx_5: .asciz "-journal"
doc_esfx_6: .asciz "-fsqlite-ns-gate"
doc_esfx_7: .asciz "-fsqlite-ns-use"

// Secret keywords
doc_sk_0: .asciz "token"
doc_sk_1: .asciz "secret"
doc_sk_2: .asciz "password"
doc_sk_3: .asciz "api_key"
doc_sk_4: .asciz "private_key"

// Startup cache fixed env keys & required JSON keys
doc_sck_0: .asciz "BEADS_AUTO_START_DAEMON"
doc_sck_1: .asciz "BEADS_CACHE_DIR"
doc_sck_2: .asciz "BEADS_DIR"
doc_sck_3: .asciz "BEADS_FLUSH_DEBOUNCE"
doc_sck_4: .asciz "BEADS_IDENTITY"
doc_sck_5: .asciz "BEADS_JSONL"
doc_sck_6: .asciz "BEADS_REMOTE_SYNC_INTERVAL"
doc_sck_7: .asciz "HOME"
doc_scr_0: .asciz "version"
doc_scr_1: .asciz "key"
doc_scr_2: .asciz "witness"
doc_scr_3: .asciz "paths"
doc_scr_4: .asciz "layers"
doc_scr_5: .asciz "merged_config"

// Offending root .gitignore lines
doc_orgi_0: .asciz ".beads"
doc_orgi_1: .asciz ".beads/"
doc_orgi_2: .asciz ".beads/*"
doc_orgi_3: .asciz ".beads/**"
doc_orgi_4: .asciz ".beads/.gitignore"
doc_orgi_5: .asciz "/.beads"
doc_orgi_6: .asciz "/.beads/"
doc_orgi_7: .asciz "/.beads/*"
doc_orgi_8: .asciz "/.beads/**"
doc_orgi_9: .asciz "/.beads/.gitignore"

// Inner .gitignore patterns & probes
doc_igi_p00: .asciz "*.db"
doc_igi_p01: .asciz "*.db-journal"
doc_igi_p02: .asciz "*.db-shm"
doc_igi_p03: .asciz "*.db-wal*"
doc_igi_p04: .asciz "*-fsqlite-ns-gate"
doc_igi_p05: .asciz "*-fsqlite-ns-use"
doc_igi_p06: .asciz "*.vacuum-wal-cert*"
doc_igi_p07: .asciz "*.fsqlite-migration-state"
doc_igi_p08: .asciz ".br-wal-index-*/"
doc_igi_p09: .asciz ".br_recovery/"
doc_igi_p10: .asciz ".br_history/"
doc_igi_p11: .asciz ".write.lock"
doc_igi_p12: .asciz ".write-waiters.lock/"
doc_igi_p13: .asciz "*.lock"
doc_igi_p14: .asciz "*.tmp"

doc_igpr_00a: .asciz "beads.db"
doc_igpr_01a: .asciz "beads.db-journal"
doc_igpr_02a: .asciz "beads.db-shm"
doc_igpr_03a: .asciz "beads.db-wal"
doc_igpr_03b: .asciz "beads.db-wal-cert"
doc_igpr_03c: .asciz "beads.db-wal-cert-head"
doc_igpr_04a: .asciz "beads.db-fsqlite-ns-gate"
doc_igpr_04b: .asciz ".beads.db.schema-migration-20260101T000000.000000Z-0-0.vacuum-fsqlite-ns-gate"
doc_igpr_05a: .asciz "beads.db-fsqlite-ns-use"
doc_igpr_05b: .asciz ".beads.db.schema-migration-20260101T000000.000000Z-0-0.vacuum-fsqlite-ns-use"
doc_igpr_06a: .asciz ".beads.db.schema-migration-20260101T000000.000000Z-0-0.vacuum-wal-cert"
doc_igpr_06b: .asciz ".beads.db.schema-migration-20260101T000000.000000Z-0-0.vacuum-wal-cert-head"
doc_igpr_07a: .asciz "beads.db.fsqlite-migration-state"
doc_igpr_08a: .asciz ".br-wal-index-A1b2C3"
doc_igpr_08b: .asciz ".br-wal-index-9xYzQ7"
doc_igpr_09a: .asciz ".br_recovery"
doc_igpr_10a: .asciz ".br_history"
doc_igpr_11a: .asciz ".write.lock"
doc_igpr_12a: .asciz ".write-waiters.lock"
doc_igpr_13a: .asciz ".br-db-openers-28272a3cbb944240034e2559.lock"
doc_igpr_13b: .asciz ".br-db-write-18f36030f755a8a72324b23f.lock"
doc_igpr_14a: .asciz "probe.tmp"

// Config key prefixes & exact names
doc_ckp_0: .asciz "git."
doc_ckp_1: .asciz "routing."
doc_ckp_2: .asciz "validation."
doc_ckp_3: .asciz "directory."
doc_ckp_4: .asciz "sync."
doc_ckp_5: .asciz "display."

doc_cke_00: .asciz "issue_prefix"
doc_cke_01: .asciz "issue-prefix"
doc_cke_02: .asciz "prefix"
doc_cke_03: .asciz "min_hash_length"
doc_cke_04: .asciz "min-hash-length"
doc_cke_05: .asciz "max_hash_length"
doc_cke_06: .asciz "max-hash-length"
doc_cke_07: .asciz "max_collision_prob"
doc_cke_08: .asciz "max-collision-prob"
doc_cke_09: .asciz "default_priority"
doc_cke_10: .asciz "default-priority"
doc_cke_11: .asciz "default_type"
doc_cke_12: .asciz "default-type"
doc_cke_13: .asciz "display.color"
doc_cke_14: .asciz "display-color"
doc_cke_15: .asciz "display_color"
doc_cke_16: .asciz "no_auto_flush"
doc_cke_17: .asciz "no-auto-flush"
doc_cke_18: .asciz "no.auto.flush"
doc_cke_19: .asciz "no_auto_import"
doc_cke_20: .asciz "no-auto-import"
doc_cke_21: .asciz "no.auto.import"
doc_cke_22: .asciz "no_history"
doc_cke_23: .asciz "no-history"
doc_cke_24: .asciz "no.history"
doc_cke_25: .asciz "no_db"
doc_cke_26: .asciz "no-db"
doc_cke_27: .asciz "no.db"
doc_cke_28: .asciz "db"
doc_cke_29: .asciz "database"
doc_cke_30: .asciz "actor"
doc_cke_31: .asciz "claim_exclusive"
doc_cke_32: .asciz "claim-exclusive"
doc_cke_33: .asciz "claim.exclusive"
doc_cke_34: .asciz "lock_timeout"
doc_cke_35: .asciz "lock-timeout"
doc_cke_36: .asciz "no-daemon"
doc_cke_37: .asciz "json"
doc_cke_38: .asciz "identity"
doc_cke_39: .asciz "flush-debounce"
doc_cke_40: .asciz "remote-sync-interval"
doc_cke_41: .asciz "no-git-ops"
doc_cke_42: .asciz "no-push"
doc_cke_43: .asciz "sync-branch"
doc_cke_44: .asciz "external-projects"
doc_cke_45: .asciz "hierarchy.max-depth"
doc_cke_46: .asciz "sync.auto_flush"
doc_cke_47: .asciz "sync.auto_import"
doc_kk_hist: .asciz "sync.history_enabled"
doc_kk_ext:  .asciz "external_projects.<name>"

// Policy tree node keys

// Quick-suppressed check names
doc_qs_0: .asciz "db.recoverable_anomalies"
doc_qs_1: .asciz "counts.db_vs_jsonl"
doc_qs_2: .asciz "sync.metadata"
doc_qs_3: .asciz "sqlite.cli_integrity"
doc_qs_4: .asciz "sqlite3.integrity_check"
doc_qs_5: .asciz "db.write_probe"

// Extra check names for doc_fid_table
doc_fn_base_mpf:    .asciz "base_jsonl.missing_post_flush"
doc_fn_dirty_bm:    .asciz "dirty_bitmap"
doc_fn_perm_dbsc:   .asciz "permissions.db_sidecars"
doc_fn_cmt_orph:    .asciz "comments.orphans"
doc_fn_lbl_orph:    .asciz "labels.orphans"
doc_fn_dep_orph:    .asciz "dependencies.orphans"
doc_fn_gi_root:     .asciz "gitignore.root"
doc_fn_db_bloat:    .asciz "db_bloat"
doc_fn_db_open:     .asciz "db.open"
doc_fn_sq_int:      .asciz "sqlite.integrity_check"
doc_fn_ro_obs:      .asciz "db.read_only_open_observational"
doc_fn_ehc:         .asciz "db.export_hash_cache"
doc_fn_null_def:    .asciz "db.null_defaults"
doc_fn_sch_cols:    .asciz "schema.columns"
doc_fn_sch_tbls:    .asciz "schema.tables"
doc_fn_sch_insp:    .asciz "schema.inspect"
doc_fn_beads_dir:   .asciz "beads_dir"
doc_fn_metadata:    .asciz "metadata"
doc_fn_git_rt:      .asciz "git.tracked_runtime_files"
doc_fn_suspect:     .asciz "audit.suspect_close_reasons"
doc_fn_wf_st:       .asciz "policy.workflow_statuses"

// Finding IDs
doc_fid_jp:         .asciz "fm-state_files-jsonl-malformed-utf8"
doc_fid_mp:         .asciz "fm-state_files-sync-merge-pending"
doc_fid_ma:         .asciz "fm-state_files-merge-artifact-stuck"
doc_fid_bj:         .asciz "fm-state_files-base-jsonl-missing-or-stale"
doc_fid_dbm:        .asciz "fm-caches_indexes-dirty-bitmap-divergence"
doc_fid_rd:         .asciz "fm-observability-doctor-runs-dir-grows-unbounded"
doc_fid_rc:         .asciz "fm-permissions-doctor-runs-not-creatable"
doc_fid_prd:        .asciz "fm-permissions-recovery-dir-not-writable"
doc_fid_pwl:        .asciz "fm-state_files-orphaned-write-lock"
doc_fid_prgi:       .asciz "fm-permissions-gitignore-not-writable-blocks-repair"
doc_fid_pdsc:       .asciz "fm-permissions-db-sidecar-mode-too-open"
doc_fid_jdup:       .asciz "fm-state_files-jsonl-duplicate-ids"
doc_fid_co:         .asciz "fm-caches_indexes-comments-orphans"
doc_fid_lo:         .asciz "fm-caches_indexes-labels-orphans"
doc_fid_do:         .asciz "fm-caches_indexes-dependencies-orphans"
doc_fid_csec:       .asciz "fm-permissions-config-yaml-mode-leaks-secrets"
doc_fid_brp:        .asciz "fm-external_artifacts-multiple-br-in-path"
doc_fid_gi:         .asciz "fm-configs-gitignore-leaking-beads"
doc_fid_jww:        .asciz "fm-permissions-jsonl-world-writable"
doc_fid_tmp:        .asciz "fm-state_files-orphan-tmp-files"
doc_fid_jsz:        .asciz "fm-state_files-jsonl-oversized"
doc_fid_hist:       .asciz "fm-state_files-br-history-grows-unbounded"
doc_fid_jeof:       .asciz "fm-state_files-jsonl-missing-trailing-newline"
doc_fid_jcrlf:      .asciz "fm-state_files-jsonl-crlf-line-endings"
doc_fid_jbom:       .asciz "fm-state_files-jsonl-utf8-bom-prefix"
doc_fid_bloat:      .asciz "fm-caches_indexes-db-bloat-vs-jsonl"
doc_fid_wal:        .asciz "fm-state_files-wal-oversized"
doc_fid_sc:         .asciz "fm-configs-startup-cache-poisoned"
doc_fid_cnt:        .asciz "fm-state_files-jsonl-row-count-mismatch"
doc_fid_cm:         .asciz "fm-state_files-jsonl-conflict-markers"
doc_fid_dbex:       .asciz "fm-state_files-empty-or-truncated-database"
doc_fid_sqp:        .asciz "fm-state_files-sqlite-page-malformed"
doc_fid_dbsc:       .asciz "fm-state_files-wal-shm-sidecar-orphan"
doc_fid_roobs:      .asciz "fm-state_files-read-only-open-not-observational"
doc_fid_rec:        .asciz "fm-state_files-recovery-artifacts-orphaned"
doc_fid_ehc:        .asciz "fm-caches_indexes-export-hash-cache-divergence"
doc_fid_recan:      .asciz "fm-caches_indexes-blocked-cache-stale"
doc_fid_smeta:      .asciz "fm-state_files-dirty-flag-divergence"
doc_fid_scol:       .asciz "fm-schemas-missing-required-column"
doc_fid_stbl:       .asciz "fm-schemas-missing-required-table"
doc_fid_sinsp:      .asciz "fm-schemas-issue-column-order-divergence"
doc_fid_meta:       .asciz "fm-configs-metadata-json-stale"
doc_fid_cfgy:       .asciz "fm-configs-yaml-malformed"
doc_fid_cfgu:       .asciz "fm-configs-unknown-keys"
doc_fid_polu:       .asciz "fm-configs-policy-unknown-keys"
doc_fid_gitrt:      .asciz "fm-configs-vcs-tracked-runtime-files"
doc_fid_susp:       .asciz "fm-agent_coordination-suspect-close-reason"
doc_fid_wfst:       .asciz "fm-agent_coordination-workflow-status-out-of-set"
doc_fid_rtj:        .asciz "fm-routes_external-routes-jsonl-corrupt"
doc_fid_rtt:        .asciz "fm-routes_external-route-target-missing"
doc_fid_rl:         .asciz "fm-observability-rust-log-noisy-breaks-json"
doc_fid_pbd:        .asciz "fm-permissions-beads-dir-readonly"
doc_fid_bv:         .asciz "fm-external_artifacts-binary-version-mismatch"
doc_fid_wl:         .asciz "fm-concurrency_primitives-orphaned-write-lock"
doc_fid_nodb:       .asciz "fm-state_files-no-db-mode-db-checks-skipped"
doc_fid_dg_dead:    .asciz "fm-dependencies-dead-closed-blocking-edges"
doc_fid_dg_fu:      .asciz "fm-dependencies-fully-unblocked-open-issues"

RELRO
.p2align 3

doc_eng_sidecar_sfxs:
    .quad doc_esfx_0, doc_esfx_1, doc_esfx_2, doc_esfx_3
    .quad doc_esfx_4, doc_esfx_5, doc_esfx_6, doc_esfx_7, 0

doc_owner_w_msg_tails:
    .quad doc_s_ow_msg_0, doc_s_ow_msg_1, doc_s_ow_msg_2

doc_owner_w_rem_tails:
    .quad doc_s_ow_rem_01, doc_s_ow_rem_01, doc_s_ow_rem_2

doc_secret_keywords:
    .quad doc_sk_0, doc_sk_1, doc_sk_2, doc_sk_3, doc_sk_4, 0

doc_sc_fixed_keys:
    .quad doc_sck_0, doc_sck_1, doc_sck_2, doc_sck_3
    .quad doc_sck_4, doc_sck_5, doc_sck_6, doc_sck_7, 0

doc_sc_req_keys:
    .quad doc_scr_0, doc_scr_1, doc_scr_2, doc_scr_3, doc_scr_4, doc_scr_5, 0

doc_pbd_children:
    .quad doc_s_issues_jsonl, doc_s_beads_db, 0

doc_offending_root_gi_lines:
    .quad doc_orgi_0, doc_orgi_1, doc_orgi_2, doc_orgi_3, doc_orgi_4
    .quad doc_orgi_5, doc_orgi_6, doc_orgi_7, doc_orgi_8, doc_orgi_9, 0

doc_inner_gi_groups:
    .quad doc_igi_p00, 0, doc_igpr_00a, 0,            0
    .quad doc_igi_p01, 0, doc_igpr_01a, 0,            0
    .quad doc_igi_p02, 0, doc_igpr_02a, 0,            0
    .quad doc_igi_p03, 0, doc_igpr_03a, doc_igpr_03b, doc_igpr_03c
    .quad doc_igi_p04, 0, doc_igpr_04a, doc_igpr_04b, 0
    .quad doc_igi_p05, 0, doc_igpr_05a, doc_igpr_05b, 0
    .quad doc_igi_p06, 0, doc_igpr_06a, doc_igpr_06b, 0
    .quad doc_igi_p07, 0, doc_igpr_07a, 0,            0
    .quad doc_igi_p08, 1, doc_igpr_08a, doc_igpr_08b, 0
    .quad doc_igi_p09, 1, doc_igpr_09a, 0,            0
    .quad doc_igi_p10, 1, doc_igpr_10a, 0,            0
    .quad doc_igi_p11, 0, doc_igpr_11a, 0,            0
    .quad doc_igi_p12, 1, doc_igpr_12a, 0,            0
    .quad doc_igi_p13, 0, doc_igpr_13a, doc_igpr_13b, 0
    .quad doc_igi_p14, 0, doc_igpr_14a, 0,            0
    .quad 0, 0, 0, 0, 0

doc_ck_prefixes:
    .quad doc_ckp_0, doc_ckp_1, doc_ckp_2, doc_ckp_3, doc_ckp_4, doc_ckp_5, 0

doc_ck_exact_tbl:
    .quad doc_cke_00, doc_cke_01, doc_cke_02, doc_cke_03, doc_cke_04, doc_cke_05, doc_cke_06, doc_cke_07
    .quad doc_cke_08, doc_cke_09, doc_cke_10, doc_cke_11, doc_cke_12, doc_cke_13, doc_cke_14, doc_cke_15
    .quad doc_cke_16, doc_cke_17, doc_cke_18, doc_cke_19, doc_cke_20, doc_cke_21, doc_cke_22, doc_cke_23
    .quad doc_cke_24, doc_cke_25, doc_cke_26, doc_cke_27, doc_cke_28, doc_cke_29, doc_cke_30, doc_cke_31
    .quad doc_cke_32, doc_cke_33, doc_cke_34, doc_cke_35, doc_cke_36, doc_cke_37, doc_cke_38, doc_cke_39
    .quad doc_cke_40, doc_cke_41, doc_cke_42, doc_cke_43, doc_cke_44, doc_cke_45, doc_cke_46, doc_cke_47
    .quad 0

doc_known_keys_16:
    .quad doc_cke_00, doc_cke_03, doc_cke_05, doc_cke_07
    .quad doc_cke_09, doc_cke_11, doc_cke_13, doc_cke_46
    .quad doc_cke_47, doc_kk_hist, doc_cke_25, doc_cke_28
    .quad doc_cke_30, doc_cke_31, doc_cke_34, doc_kk_ext, 0



doc_quick_sup_tbl:
    .quad doc_qs_0, doc_qs_1, doc_qs_2, doc_qs_3, doc_qs_4, doc_qs_5, 0

doc_fid_table:
    .quad doc_chk_jsonl_parse,    doc_fid_jp
    .quad doc_chk_sync_mp,        doc_fid_mp
    .quad doc_chk_merge_art,      doc_fid_ma
    .quad doc_chk_base_jsonl,     doc_fid_bj
    .quad doc_fn_base_mpf,        doc_fid_bj
    .quad doc_fn_dirty_bm,        doc_fid_dbm
    .quad doc_chk_runs_dir,       doc_fid_rd
    .quad doc_chk_runs_create,    doc_fid_rc
    .quad doc_chk_perm_recdir,    doc_fid_prd
    .quad doc_chk_perm_wlock,     doc_fid_pwl
    .quad doc_chk_perm_rgi,       doc_fid_prgi
    .quad doc_fn_perm_dbsc,       doc_fid_pdsc
    .quad doc_chk_jsonl_dups,     doc_fid_jdup
    .quad doc_fn_cmt_orph,        doc_fid_co
    .quad doc_fn_lbl_orph,        doc_fid_lo
    .quad doc_fn_dep_orph,        doc_fid_do
    .quad doc_chk_cfg_secrets,    doc_fid_csec
    .quad doc_chk_br_dupes,       doc_fid_brp
    .quad doc_chk_igi_present,    doc_fid_gi
    .quad doc_chk_gi_beads_inner, doc_fid_gi
    .quad doc_fn_gi_root,         doc_fid_gi
    .quad doc_chk_perm_jww,       doc_fid_jww
    .quad doc_chk_tmp_orphan,     doc_fid_tmp
    .quad doc_chk_jsonl_size,     doc_fid_jsz
    .quad doc_chk_hist_size,      doc_fid_hist
    .quad doc_chk_jsonl_eof,      doc_fid_jeof
    .quad doc_chk_jsonl_crlf,     doc_fid_jcrlf
    .quad doc_chk_jsonl_bom,      doc_fid_jbom
    .quad doc_fn_db_bloat,        doc_fid_bloat
    .quad doc_chk_wal_size,       doc_fid_wal
    .quad doc_chk_sc_health,      doc_fid_sc
    .quad doc_chk_sync_jpath,     doc_fid_cnt
    .quad doc_qs_1,               doc_fid_cnt
    .quad doc_chk_sync_cm,        doc_fid_cm
    .quad doc_chk_db_exists,      doc_fid_dbex
    .quad doc_fn_db_open,         doc_fid_sqp
    .quad doc_fn_sq_int,          doc_fid_sqp
    .quad doc_qs_4,               doc_fid_sqp
    .quad doc_qs_5,               doc_fid_sqp
    .quad doc_chk_db_sidecars,    doc_fid_dbsc
    .quad doc_fn_ro_obs,          doc_fid_roobs
    .quad doc_chk_rec_art,        doc_fid_rec
    .quad doc_chk_rec_aged,       doc_fid_rec
    .quad doc_chk_for_debris,     doc_fid_rec
    .quad doc_fn_ehc,             doc_fid_ehc
    .quad doc_qs_0,               doc_fid_recan
    .quad doc_qs_2,               doc_fid_smeta
    .quad doc_fn_null_def,        doc_fid_scol
    .quad doc_fn_sch_cols,        doc_fid_scol
    .quad doc_fn_sch_tbls,        doc_fid_stbl
    .quad doc_fn_sch_insp,        doc_fid_sinsp
    .quad doc_fn_beads_dir,       doc_fid_meta
    .quad doc_fn_metadata,        doc_fid_meta
    .quad doc_chk_metadata_json,  doc_fid_meta
    .quad doc_chk_config_yaml,    doc_fid_cfgy
    .quad doc_chk_cfg_unk,        doc_fid_cfgu
    .quad doc_chk_pol_unk,        doc_fid_polu
    .quad doc_fn_git_rt,          doc_fid_gitrt
    .quad doc_fn_suspect,         doc_fid_susp
    .quad doc_fn_wf_st,           doc_fid_wfst
    .quad doc_chk_routes_jsonl,   doc_fid_rtj
    .quad doc_chk_routes_targets, doc_fid_rtt
    .quad doc_chk_rust_log,       doc_fid_rl
    .quad doc_chk_perm_beads_dir, doc_fid_pbd
    .quad doc_chk_bin_ver,        doc_fid_bv
    .quad doc_chk_write_lock,     doc_fid_wl
    .quad doc_chk_no_db_mode,     doc_fid_nodb
    .quad doc_chk_dep_dead,       doc_fid_dg_dead
    .quad doc_chk_dep_fu,         doc_fid_dg_fu
    .quad 0, 0

RELRO
.p2align 3
doc_broken_config:
    .quad doc_chk_config_yaml, doc_br_cfg1, doc_br_cfg2, doc_br_cfg3, doc_br_cfg4
doc_broken_metadata:
    .quad doc_chk_metadata_json, doc_br_met1, doc_br_met2, doc_br_met3, doc_br_met4

NOTE_STACK
