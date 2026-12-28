// policy.S (arm64): Project policy (.beads/policy.yaml) and cross-project routing
// (routes.jsonl, mayor/town.json).
// Rules: DISC-025, S41, S95 (slice 75), S99 (slice 79), S100 (slice 81), S101 (slice 82).
// Every exported function takes <= 5 arguments and follows the arm64 C ABI.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "hold.h"
#include "sysdef.h"

#define S_IFMT   0xF000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000
#define E_NOTDIR 20
#define E_ISDIR  21
#define MAX_WALK 64
#define MAX_SYML 40
#define ENT_BUF  8192
#define p_io_utf8_len  34
#define p_pv_hint_len  435
#define p_cap_hint_len 95

// YAML AST definitions (matching setup.S / api.h)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YN_KIND     0
#define YN_DATA     8
#define YN_LEN      16
#define YN_FLAGS    24
#define YN_SIZE     32
#define YE_KEY_P    0
#define YE_KEY_N    8
#define YE_IS_STR   16
#define YE_VAL      32
#define YE_SIZE     64

// JSONV definitions (matching jsonv.S / api.h)
#define JV_STR      5
#define JV_OBJECT   7
#define JV_KIND     0
#define JV_A        8
#define JV_B        16
#define JV_SIZE     24
#define JVE_MSG_P   0
#define JVE_MSG_N   8
#define JVE_LINE    16
#define JVE_COL     24
#define JVE_SIZE    32

// Growable vector header (24 bytes; reserve 32B)
#define PV_PTR      0
#define PV_LEN      8
#define PV_CAP      16
#define PV_SIZE     32

// Public API struct offsets (matching api.h)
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

#define PCM_ID          0
#define PCM_FROM        16
#define PCM_TO          32
#define PCM_TYPE        48
#define PCM_CUR_ASGN    64
#define PCM_PROSP_ASGN  80
#define PCM_SIZE        96

#define PCO_ID          0
#define PCO_ACTOR       16
#define PCO_HARNESS     32
#define PCO_SESSION     48
#define PCO_SIZE        64

#define PCE_ID          0
#define PCE_KIND        16
#define PCE_NAME        32
#define PCE_PROV        48
#define PCE_EXPIRES     64
#define PCE_ENDED       72
#define PCE_SIZE        80

#define PCC_SET         0
#define PCC_MOVES       8
#define PCC_NMOVES      16
#define PCC_OCC         24
#define PCC_NOCC        32
#define PCC_EXEMPTS     40
#define PCC_NEXEMPTS    48
#define PCC_ACTOR       56
#define PCC_HARNESS     72
#define PCC_SESSION     88
#define PCC_NOW_SEC     104
#define PCC_SIZE        112

#define PCW_ID          0
#define PCW_FROM        16
#define PCW_TO          32
#define PCW_KIND        48
#define PCW_NAME        64
#define PCW_SCOPE       80
#define PCW_SKEY        96
#define PCW_MODE        112
#define PCW_AGG         128
#define PCW_EXEMPT      136
#define PCW_CUR         144
#define PCW_PROSP       152
#define PCW_SOFT        160
#define PCW_HARD        168
#define PCW_PPATH       176
#define PCW_TEXT        192
#define PCW_JSON        208
#define PCW_SIZE        224

#define PMC_ID          0
#define PMC_FROM        16
#define PMC_TO          32
#define PMC_TYPE        48
#define PMC_ACCEPT      64
#define PMC_PREREQ      80
#define PMC_DESC        96
#define PMC_DESIGN      112
#define PMC_NOTES       128
#define PMC_LABELS      144
#define PMC_NLABELS     152
#define PMC_PRIO        160
#define PMC_COMMENT     168
#define PMC_HAS_CMT     184
#define PMC_SIZE        192

#define PLC_MOVE        0
#define PLC_REASON      8
#define PLC_ACTOR       24
#define PLC_IP_ACTOR    40
#define PLC_DEF_DEPS    56
#define PLC_NDEF_DEPS   64
#define PLC_SIZE        72

#define RG_DIR          0
#define RG_IS_LOCAL     16
#define RG_INDICES      24
#define RG_COUNT        32
#define RG_SIZE         40

#define PMF_CHECK_GRAPH         1
#define PMF_HAS_DB_GATE_HISTORY 2
#define PMF_CHECK_SAME_COMMENT  4

// Internal POLICY sub-structs
// POL_EDGE (32B): from_status (STR), targets (STR*), ntargets (u64)
#define PE_FROM         0
#define PE_TARGETS      16
#define PE_NTARGETS     24
#define PE_SIZE         32

// POL_CEDGE (48B): issue_type (STR), from (STR), to (STR)
#define PC_TYPE         0
#define PC_FROM         16
#define PC_TO           32
#define PC_SIZE         48

// POL_EROUTE (32B): label (STR), to (STR)
#define PR_LABEL        0
#define PR_TO           16
#define PR_SIZE         32

// POL_FRULE (64B): raw_key (STR), from (STR), to (STR), fields (STR*), nfields (u64)
#define PF_RAW          0
#define PF_FROM         16
#define PF_TO           32
#define PF_FIELDS       48
#define PF_NFIELDS      56
#define PF_SIZE         64

// POL_CGATE (64B): label (STR, p=0 if none), prios (u64*), nprios (u64), spec (POLICY_GATE_SPEC 32B)
#define PCG_LABEL       0
#define PCG_PRIOS       16
#define PCG_NPRIOS      24
#define PCG_SPEC        32
#define PCG_SIZE        64

// POL_GRULE (80B): raw_key (STR), from (STR), to (STR), req_all (PGS*), n_all, req_if (PCG*), n_if
#define PG_RAW          0
#define PG_FROM         16
#define PG_TO           32
#define PG_ALL          48
#define PG_NALL         56
#define PG_IF           64
#define PG_NIF          72
#define PG_SIZE         80

// Internal Capacity structs
// CAP_STAT (32B): name (STR), soft (i64, -1 unset), hard (i64, -1 unset)
#define CS_NAME         0
#define CS_SOFT         16
#define CS_HARD         24
#define CS_SIZE         32

// CAP_GRP (48B): name (STR), statuses (STR*), nstatuses (u64), soft (i64), hard (i64)
#define CG_NAME         0
#define CG_STATUSES     16
#define CG_NSTATUSES    24
#define CG_SOFT         32
#define CG_HARD         40
#define CG_SIZE         48

// CAP_KV (24B): key (STR), val (u64)
#define CKV_KEY         0
#define CKV_VAL         16
#define CKV_SIZE        24

// CAP_ADM (80B): name (STR), from (STR*, n), to (STR*, n), req_st (CKV*, n), req_gr (CKV*, n)
#define CA_NAME         0
#define CA_FROM         16
#define CA_NFROM        24
#define CA_TO           32
#define CA_NTO          40
#define CA_RST          48
#define CA_NRST         56
#define CA_RGR          64
#define CA_NRGR         72
#define CA_SIZE         80

// CAP_SCOPE (64B): kind (STR), raw_name (STR), statuses (CS*, n), groups (CG*, n)
#define CSC_KIND        0
#define CSC_RAW         16
#define CSC_ST          32
#define CSC_NST         40
#define CSC_GR          48
#define CSC_NGR         56
#define CSC_SIZE        64

// CAP_POL (224B)
#define CP_ACTIVE       0
#define CP_MODE         8           // STR
#define CP_WT_CFG       24          // u64
#define CP_WT_DEF       32          // i64 (-1 unset)
#define CP_WT_TYPES     40          // CKV*, n
#define CP_NWT_TYPES    48
#define CP_WT_ISSUES    56          // CKV*, n
#define CP_NWT_ISSUES   64
#define CP_STATUSES     72          // CS*, n
#define CP_NSTATUSES    80
#define CP_GROUPS       88          // CG*, n
#define CP_NGROUPS      96
#define CP_ADMISSION    104         // CA*, n
#define CP_NADMISSION   112
#define CP_EX_PROVS     120         // STR*, n
#define CP_NEX_PROVS    128
#define CP_EX_REQ_EXP   136         // u64
#define CP_EX_MAX_TTL   144         // i64 (-1 unset)
#define CP_SCOPES       152         // CSC*, n
#define CP_NSCOPES      160
#define CAPP_SIZE       176

// Internal POLICY struct (288 bytes)
#define POL_STRICT          0
#define POL_ALLOW_BYPASS    8
#define POL_REQ_CLOSE_RSN   16
#define POL_MIN_CLOSE_LEN   24
#define POL_HAS_CLOSE_RE    32
#define POL_REQ_ACCEPT      40
#define POL_FORBID_SELF     48
#define POL_FORBID_DEF      56
#define POL_REQ_TYPED_REFS  64
#define POL_IS_CAPTURING    72
#define POL_HAS_WF_GATES    80
#define POL_HAS_WF_OTHER    88
#define POL_HAS_WF_CAP      96
#define POL_STATUSES        104     // STR*, n
#define POL_NSTATUSES       112
#define POL_READY_GRP       120     // STR*, n
#define POL_NREADY_GRP      128
#define POL_REF_KINDS       136     // STR*, n
#define POL_NREF_KINDS      144
#define POL_TRANS           152     // PE*, n
#define POL_NTRANS          160
#define POL_CTRANS          168     // PC*, n
#define POL_NCTRANS         176
#define POL_EROUTES         184     // PR*, n
#define POL_NEROUTES        192
#define POL_FRULES          200     // PF*, n
#define POL_NFRULES         208
#define POL_GRULES          216     // PG*, n
#define POL_NGRULES         224
#define POL_CAP             232     // CAP_POL*
#define POL_UNKNOWN         240     // STR*, n
#define POL_NUNKNOWN        248
#define POL_ABS_PATH        256     // STR (canonical policy.yaml path)
#define POL_SIZE            288

// Internal ROUTES structs
// ROUTE_ENTRY (32B): prefix (STR), path (STR)
#define RE_PFX              0
#define RE_PATH             16
#define RE_SIZE             32

// ROUTES (112B)
#define RT_LOCAL_ROOT       0       // STR (canonical parent of SU_DIR)
#define RT_LOCAL_BEADS      16      // STR (canonical SU_DIR)
#define RT_LOCAL_DEV        32      // u64
#define RT_LOCAL_INO        40      // u64
#define RT_LOCAL_LIST       48      // RE*, n
#define RT_NLOCAL           56
#define RT_TOWN_ROOT        64      // STR (p=0 if no town)
#define RT_TOWN_LIST        80      // RE*, n
#define RT_NTOWN            88
#define RT_SIZE             112

// Unknown policy node kinds (examining.rt)
#define PN_SCALAR                  0
#define PN_DOCUMENT                1
#define PN_CLOSE_POLICY            2
#define PN_REQUIRE_CLOSE_REASON    3
#define PN_TOGGLE_GATE             4
#define PN_ATTRIBUTION             5
#define PN_REQUIRE_TYPED_REFS      6
#define PN_WORKFLOW                7
#define PN_STATUS_GROUPS           8
#define PN_GATES                   9
#define PN_GATE_RULE               10
#define PN_COND_GATE_LIST          11
#define PN_COND_GATE               12
#define PN_GATE_SPEC_LIST          13
#define PN_GATE_SPEC               14

// BSS: warning-once guard + cached policy
BSS_SYM(g_pol_state, 32, 4)
#define PS_WARNED 0

TEXT

// Load st_mode from stat buffer in `base` into `dst`
.macro P_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

// Load (st_dev, st_ino) from stat buffer in `base`
.macro P_LOAD_DEV_INO ddev, dino, base
#ifdef OS_MAC
    ldrsw \ddev, [\base, #0]
#else
    ldr \ddev, [\base, #0]
#endif
    ldr \dino, [\base, #STAT_INO_OFF]
.endm

// ============================================================================
// Section 1: Core String, Vector, Sort, Path, Canonicalize & Unicode Helpers
// ============================================================================

// p_c_len(x0 = C string) -> x0 length (leaf)
p_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// p_copy_n(x0 = dst, x1 = src, x2 = len) -> dst + len (leaf)
p_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// p_memeq(x0 = a, x1 = an, x2 = b, x3 = bn) -> 1 eq, 0 ne (leaf)
p_memeq:
    cmp x1, x3
    b.ne 3f
1:  cbz x1, 2f
    ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    cmp w4, w5
    b.ne 3f
    sub x1, x1, #1
    b 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// p_memeq_c(x0 = p, x1 = n, x2 = C str) -> 1 eq, 0 ne (leaf)
p_memeq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cbz w3, 3f
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// p_starts_c(x0 = p, x1 = n, x2 = C str) -> 1 if starts with C str (leaf)
p_starts_c:
1:  ldrb w3, [x2], #1
    cbz w3, 2f
    cbz x1, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// p_ascii_ci_eq(x0 = a, x1 = an, x2 = b, x3 = bn) -> 1 eq ASCII ci, 0 ne (leaf)
p_ascii_ci_eq:
    cmp x1, x3
    b.ne 3f
1:  cbz x1, 2f
    ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    sub w6, w4, #'A'
    cmp w6, #25
    b.hi 11f
    add w4, w4, #32
11: sub w6, w5, #'A'
    cmp w6, #25
    b.hi 12f
    add w5, w5, #32
12: cmp w4, w5
    b.ne 3f
    sub x1, x1, #1
    b 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// p_ascii_ci_eq_c(x0 = p, x1 = n, x2 = lowercase C str) -> 1 eq, 0 ne (leaf)
p_ascii_ci_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cbz w3, 3f
    sub w5, w4, #'A'
    cmp w5, #25
    b.hi 11f
    add w4, w4, #32
11: cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// p_cmp_bytes(x0 = a, x1 = an, x2 = b, x3 = bn) -> -1, 0, +1 (leaf)
p_cmp_bytes:
    cmp x1, x3
    csel x4, x1, x3, lo
1:  cbz x4, 2f
    ldrb w5, [x0], #1
    ldrb w6, [x2], #1
    cmp w5, w6
    b.lo 8f
    b.hi 9f
    sub x4, x4, #1
    b 1b
2:  cmp x1, x3
    b.lo 8f
    b.hi 9f
    mov x0, #0
    ret
8:  mov x0, #-1
    ret
9:  mov x0, #1
    ret

// p_strip_sp_tab(x0 = p, x1 = n) -> x0, x1 (leaf)
p_strip_sp_tab:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.ne 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #' '
    b.eq 21f
    cmp w2, #'\t'
    b.ne 3f
21: sub x1, x1, #1
    b 2b
3:  ret

// p_strip_ascii(x0 = p, x1 = n) -> x0, x1 (strips ' ', \t, \n, \v, \f, \r) (leaf)
p_strip_ascii:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    sub w3, w2, #9
    cmp w3, #4
    b.hi 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x4, x1, #1
    ldrb w2, [x0, x4]
    cmp w2, #' '
    b.eq 21f
    sub w3, w2, #9
    cmp w3, #4
    b.hi 3f
21: sub x1, x1, #1
    b 2b
3:  ret

// p_trim_uni(x0 = p, x1 = n, x2 = STR *out): trims Unicode White_Space from both ends via white()/skip_white()
p_trim_uni:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x23, x2
    add x20, x0, x1                 // end
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0                     // start
    mov x21, x19                    // cur
    mov x22, x19                    // last non-white end
1:  cmp x21, x20
    b.hs 2f
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbnz x0, 11f
    ldrb w2, [x21]
    mov x3, #1
    tbz w2, #7, 12f
    cmp w2, #0xE0
    b.lo 13f
    cmp w2, #0xF0
    b.lo 14f
    mov x3, #4
    b 12f
13: mov x3, #2
    b 12f
14: mov x3, #3
12: add x21, x21, x3
    cmp x21, x20
    csel x21, x20, x21, hi
    mov x22, x21
    b 1b
11: add x21, x21, x0
    b 1b
2:  sub x1, x22, x19
    stp x19, x1, [x23]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_utf8_chars(x0 = p, x1 = n) -> x0 count of UTF-8 lead bytes (leaf)
p_utf8_chars:
    mov x2, #0
1:  cbz x1, 2f
    ldrb w3, [x0], #1
    sub x1, x1, #1
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.eq 1b
    add x2, x2, #1
    b 1b
2:  mov x0, x2
    ret

// p_vec_push(x0 = PVEC *, x1 = elem_size) -> x0 address of zeroed new element
p_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #PV_PTR]
    ldr x9, [x19, #PV_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #PV_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #PV_PTR]
    mul x2, x22, x20
    mov x1, x21
    mov x21, x0
    bl p_copy_n
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #PV_LEN]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_buf_push(x0 = PVEC *bytebuf, x1 = src, x2 = len)
p_buf_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #PV_LEN]
    ldr x9, [x19, #PV_CAP]
    add x10, x22, x21
    cmp x10, x9
    b.ls 2f
    mov x11, #64
    cmp x9, x11
    csel x9, x9, x11, hs
1:  cmp x9, x10
    b.hs 11f
    lsl x9, x9, #1
    b 1b
11: str x9, [x19, #PV_CAP]
    add x0, x9, #1                  // extra NUL byte
    bl SYM(arena_alloc)
    ldr x1, [x19, #PV_PTR]
    str x0, [x19, #PV_PTR]
    mov x2, x22
    bl p_copy_n
2:  ldr x9, [x19, #PV_PTR]
    add x0, x9, x22
    mov x1, x20
    mov x2, x21
    bl p_copy_n
    strb wzr, [x0]
    add x22, x22, x21
    str x22, [x19, #PV_LEN]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_buf_push_b(x0 = PVEC *, w1 = byte)
p_buf_push_b:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl p_buf_push
    ldp x29, x30, [sp], #32
    ret

// p_buf_push_c(x0 = PVEC *, x1 = C string)
p_buf_push_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl p_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl p_buf_push
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_buf_push_u64(x0 = PVEC *, x1 = value)
p_buf_push_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x2, sp, #56                 // end of temp buffer [sp+32..56]
    mov x3, x2
    mov x4, #10
    cbnz x1, 1f
    mov w5, #'0'
    sub x3, x3, #1
    strb w5, [x3]
    b 2f
1:  cbz x1, 2f
    udiv x5, x1, x4
    msub x6, x5, x4, x1
    add w6, w6, #'0'
    sub x3, x3, #1
    strb w6, [x3]
    mov x1, x5
    b 1b
2:  mov x0, x19
    mov x1, x3
    sub x2, x2, x3
    bl p_buf_push
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_buf_str(x0 = PVEC *, x1 = STR *out): sets *out to non-null NUL-terminated STR
p_buf_str:
    ldp x2, x3, [x0, #PV_PTR]
    cbnz x2, 1f
    ADDR x2, p_lit_empty
    mov x3, #0
1:  stp x2, x3, [x1]
    ret

// p_dup_z(x0 = p, x1 = n, x2 = STR *out): arena copy with trailing NUL
p_dup_z:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
    mov x1, x19
    mov x2, x20
    bl p_copy_n
    strb wzr, [x0]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_ascii_lower(x0 = p, x1 = n, x2 = STR *out): arena-allocated ASCII lowercase copy (NUL-terminated)
p_ascii_lower:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 11f
    add w10, w10, #32
11: strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  strb wzr, [x0, x20]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_sort_dedup_strs(x0 = STR *arr, x1 = count) -> x0 = new count (byte order, deduped in-place)
p_sort_dedup_strs:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    cmp x20, #1
    b.ls 9f
    // Insertion sort
    mov x21, #1                     // i
1:  cmp x21, x20
    b.hs 4f
    add x9, x19, x21, lsl #4
    ldp x23, x24, [x9]              // key
    mov x22, x21                    // j
2:  cbz x22, 3f
    sub x9, x22, #1
    add x10, x19, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, x23
    mov x3, x24
    bl p_cmp_bytes
    cmp x0, #0
    b.le 3f
    sub x9, x22, #1
    add x10, x19, x9, lsl #4
    ldp x0, x1, [x10]
    add x11, x19, x22, lsl #4
    stp x0, x1, [x11]
    sub x22, x22, #1
    b 2b
3:  add x11, x19, x22, lsl #4
    stp x23, x24, [x11]
    add x21, x21, #1
    b 1b
4:  // Dedup in-place
    mov x21, #1                     // write idx
    mov x22, #1                     // read idx
5:  cmp x22, x20
    b.hs 8f
    sub x9, x21, #1
    add x10, x19, x9, lsl #4
    ldp x0, x1, [x10]
    add x11, x19, x22, lsl #4
    ldp x2, x3, [x11]
    bl p_memeq
    cbnz x0, 6f
    add x11, x19, x22, lsl #4
    ldp x0, x1, [x11]
    add x10, x19, x21, lsl #4
    stp x0, x1, [x10]
    add x21, x21, #1
6:  add x22, x22, #1
    b 5b
8:  mov x20, x21
9:  mov x0, x20
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_path_join(x0 = a_p, x1 = a_n, x2 = b_p, x3 = b_n, x4 = STR *out): joins a/b (NUL-terminated)
p_path_join:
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
    // Strip trailing '/' from a (unless a == "/")
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.ne 2f
    sub x20, x20, #1
    b 1b
2:  mov x24, #1                     // need_slash = 1
    cbz x20, 21f
    cmp x20, #1
    b.ne 22f
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne 22f
21: mov x24, #0
22: add x0, x20, x24
    add x0, x0, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x9, x20, x24
    add x9, x9, x22
    stp x0, x9, [x23]
    mov x1, x19
    mov x2, x20
    bl p_copy_n
    cbz x24, 3f
    mov w9, #'/'
    strb w9, [x0], #1
3:  mov x1, x21
    mov x2, x22
    bl p_copy_n
    strb wzr, [x0]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_split_parent_leaf(x0 = p, x1 = n, x2 = STR *parent_out, x3 = STR *leaf_out) -> 1 ok, 0 no leaf
p_split_parent_leaf:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    // Strip trailing '/'
1:  cmp x20, #1
    b.ls 2f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'/'
    b.ne 2f
    sub x20, x20, #1
    b 1b
2:  cbz x20, 9f
    // Find last '/'
    mov x23, x20
3:  cbz x23, 5f
    sub x23, x23, #1
    ldrb w10, [x19, x23]
    cmp w10, #'/'
    b.ne 3b
    // Found '/' at x23
    add x10, x23, #1
    sub x11, x20, x10
    cbz x11, 9f                     // root "/" has no leaf
    add x0, x19, x10
    mov x1, x11
    mov x2, x22
    bl p_dup_z
    cbz x23, 4f
    mov x0, x19
    mov x1, x23
    mov x2, x21
    bl p_dup_z
    b 8f
4:  ADDR x0, p_lit_slash
    mov x1, #1
    stp x0, x1, [x21]
    b 8f
5:  // No '/' -> parent = ".", leaf = p[0..n)
    ADDR x0, p_lit_dot
    mov x1, #1
    stp x0, x1, [x21]
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl p_dup_z
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Canonical absolute path resolution (equivalent to fs::canonicalize without sys_getcwd)

// p_canon_dir(x0 = existing dir path C str, x1 = STR *out):
// Walks '..' via sys_open(O_DIRECTORY) + sys_entries + sys_statat until root (dev,ino == parent dev,ino).
// Returns 0 ok, NOT_MINE on error.
#define PCD_FRAME (192 + STAT_STRUCT + STAT_STRUCT)
p_canon_dir:
    sub sp, sp, #PCD_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = PVEC parts (STRs collected leaf-to-root)
    // [sp, #128..143] = cur_path STR
    // [sp, #144..159] = next_path STR
    // [sp, #160..167] = STR *out
    // [sp, #168..175] = cur_dev
    // [sp, #176..183] = cur_ino
    // [sp, #184..191] = depth
    // [sp, #192..]    = stat1 (STAT_STRUCT), stat2 (STAT_STRUCT)
    str x1, [sp, #160]
    mov x19, x0
    bl p_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #128
    bl p_dup_z

    // Stat initial dir
    ldr x0, [sp, #128]
    add x1, sp, #192
    bl SYM(sys_stat)
    tbnz x0, #63, .pcd_fail
    add x9, sp, #192
    P_LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.ne .pcd_fail
    P_LOAD_DEV_INO x2, x3, x9
    stp x2, x3, [sp, #168]          // cur_dev, cur_ino

    // Init parts PVEC & allocate reusable dirent buffer
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    str xzr, [sp, #184]             // [sp+184]=depth(w), [sp+188]=pass(w)
    mov x0, #ENT_BUF
    bl SYM(arena_alloc)
    mov x21, x0                     // ent_buf

.pcd_loop:
    ldr w9, [sp, #184]
    cmp w9, #MAX_WALK
    b.hs .pcd_fail
    // next_path = cur_path + "/.."
    ldp x0, x1, [sp, #128]
    ADDR x2, p_lit_dotdot
    mov x3, #2
    add x4, sp, #144
    bl p_path_join
    str wzr, [sp, #188]             // pass = 0 (fast d_ino match when same dev)
.pcd_open_par:
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .pcd_pwd_fallback
    mov x20, x0                     // parent_fd
    add x1, sp, #(192 + STAT_STRUCT)
    bl SYM(sys_fstat)
    tbnz x0, #63, .pcd_close_fail
    add x9, sp, #(192 + STAT_STRUCT)
    P_LOAD_DEV_INO x22, x23, x9     // par_dev, par_ino
    ldp x24, x25, [sp, #168]        // cur_dev, cur_ino
    cmp x22, x24
    b.ne .pcd_scan
    cmp x23, x25
    b.ne .pcd_scan
    // Reached root!
    mov x0, x20
    bl SYM(sys_close)
    b .pcd_build

.pcd_scan:
    // Read entries of parent_fd looking for (cur_dev, cur_ino)
    mov x26, #0                     // found = 0
.pcd_read_ent:
    mov x0, x20
    mov x1, x21
    mov x2, #ENT_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, .pcd_close_fail
    cbz x0, .pcd_end_ent
    mov x27, x21                    // cur entry
    add x28, x21, x0                // end
.pcd_one_ent:
    cmp x27, x28
    b.hs .pcd_read_ent
    add x19, x27, #DE_NAME          // name C str
    // Skip "." and ".."
    ldrb w9, [x19]
    cmp w9, #'.'
    b.ne 1f
    ldrb w10, [x19, #1]
    cbz w10, .pcd_next_ent
    cmp w10, #'.'
    b.ne 1f
    ldrb w11, [x19, #2]
    cbz w11, .pcd_next_ent
1:  // Skip non-directories when d_type is known (DT_UNKNOWN == 0 or DT_DIR)
    ldrb w9, [x27, #DE_TYPE]
    cbz w9, 15f
    cmp w9, #DT_DIR
    b.ne .pcd_next_ent
15: // Pass 0 fast check: if same dev, check d_ino first (handles huge dirs like $TMPDIR);
    // Pass 1 skips d_ino filter (handles APFS firmlinks / mount points where d_ino != st_ino).
    ldr w9, [sp, #188]
    cbnz w9, 2f
    cmp x22, x24
    b.ne 2f
    ldr x9, [x27, #DE_INO]
    cmp x9, x25
    b.ne .pcd_next_ent
2:  // Confirm via sys_statat(parent_fd, name, &stat1)
    mov x0, x20
    mov x1, x19
    add x2, sp, #192
    bl SYM(sys_statat)
    tbnz x0, #63, .pcd_next_ent
    add x9, sp, #192
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .pcd_next_ent
    P_LOAD_DEV_INO x10, x11, x9
    cmp x10, x24
    b.ne .pcd_next_ent
    cmp x11, x25
    b.ne .pcd_next_ent
    // Matched! Copy name and push to parts
    mov x0, x19
    bl p_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #192                // reuse stat1 slot as tmp STR
    bl p_dup_z
    add x0, sp, #96
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0]
    mov x26, #1
    b .pcd_end_ent
.pcd_next_ent:
    ldrh w9, [x27, #DE_LENGTH]
    cbz w9, .pcd_end_ent
    add x27, x27, x9
    b .pcd_one_ent

.pcd_end_ent:
    mov x0, x20
    bl SYM(sys_close)
    cbnz x26, .pcd_advance
    // Retry once without d_ino filter (APFS firmlinks / bind mounts where d_ino != st_ino)
    ldr w9, [sp, #188]
    cbnz w9, .pcd_fail
    cmp x22, x24
    b.ne .pcd_fail
    mov w9, #1
    str w9, [sp, #188]
    b .pcd_open_par
.pcd_advance:
    // Advance cur = parent
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #128]
    stp x22, x23, [sp, #168]
    ldr w9, [sp, #184]
    add w9, w9, #1
    str w9, [sp, #184]
    b .pcd_loop

.pcd_pwd_fallback:
    // If parent was unreadable (EACCES) and depth == 0, try PWD if its (dev,ino) matches
    ldr w9, [sp, #184]
    cbnz w9, .pcd_fail
    ADDR x0, p_env_pwd
    bl SYM(env_find)
    cbz x0, .pcd_fail
    mov x19, x0
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne .pcd_fail
    add x1, sp, #192
    bl SYM(sys_stat)
    tbnz x0, #63, .pcd_fail
    add x9, sp, #192
    P_LOAD_DEV_INO x10, x11, x9
    ldp x24, x25, [sp, #168]
    cmp x10, x24
    b.ne .pcd_fail
    cmp x11, x25
    b.ne .pcd_fail
    mov x0, x19
    bl p_c_len
    mov x1, x0
    mov x0, x19
    ldr x2, [sp, #160]
    bl p_dup_z
    mov x0, #0
    b .pcd_ret

.pcd_build:
    // Assemble "/" + parts[len-1] + "/" + ... + parts[0]
    ldp x19, x20, [sp, #96]         // ptr, count
    cbnz x20, 1f
    ADDR x0, p_lit_slash
    mov x1, #1
    ldr x2, [sp, #160]
    bl p_dup_z
    mov x0, #0
    b .pcd_ret
1:  add x21, sp, #192               // reuse stat1 area as bytebuf PVEC (32B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x22, x20
2:  cbz x22, 3f
    sub x22, x22, #1
    mov x0, x21
    mov w1, #'/'
    bl p_buf_push_b
    add x9, x19, x22, lsl #4
    ldp x1, x2, [x9]
    mov x0, x21
    bl p_buf_push
    b 2b
3:  mov x0, x21
    ldr x1, [sp, #160]
    bl p_buf_str
    mov x0, #0
    b .pcd_ret

.pcd_close_fail:
    mov x0, x20
    bl SYM(sys_close)
.pcd_fail:
    mov x0, #NOT_MINE
.pcd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCD_FRAME
    ret

// int64_t policy_canonical_path(const char *path, STR *out):
// Canonical absolute path of existing dir/file (or non-existent leaf under existing ancestor).
// Equivalent to fs::canonicalize(p).unwrap_or_else(|_| abs(p)). Returns 0 ok, NOT_MINE on error.
#define PCP_FRAME (160 + STAT_STRUCT)
FN(policy_canonical_path)
    sub sp, sp, #PCP_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = cur STR
    // [sp, #80..95]  = parent STR
    // [sp, #96..111] = leaf STR
    // [sp, #112..143]= tail PVEC (STRs for missing suffix components)
    // [sp, #144..159]= canon STR
    // [sp, #160..]   = stat buf
    mov x19, x0                     // path
    mov x20, x1                     // out
    bl p_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #64
    bl p_dup_z

    add x9, sp, #112
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x21, #0                     // symlink follow count

.pcp_try:
    ldr x0, [sp, #64]
    add x1, sp, #160
    bl SYM(sys_stat)
    tbnz x0, #63, .pcp_peel
    add x9, sp, #160
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .pcp_check_file
    // Existing directory! Canonicalize directly
    ldr x0, [sp, #64]
    add x1, sp, #144
    bl p_canon_dir
    cbnz x0, .pcp_fail
    b .pcp_append_tail

.pcp_check_file:
    // Existing non-dir (file): check if symlink via lstat (sys_statat)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #160
    bl SYM(sys_statat)
    tbnz x0, #63, .pcp_peel
    add x9, sp, #160
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne .pcp_peel
    cmp x21, #MAX_SYML
    b.hs .pcp_fail
    add x21, x21, #1
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x0, [sp, #64]
    mov x1, x22
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .pcp_fail
    mov x23, x0
    strb wzr, [x22, x23]
    ldrb w9, [x22]
    cmp w9, #'/'
    b.ne 1f
    stp x22, x23, [sp, #64]
    b .pcp_try
1:  ldp x0, x1, [sp, #64]
    add x2, sp, #80
    add x3, sp, #96
    bl p_split_parent_leaf
    cbz x0, .pcp_fail
    ldp x0, x1, [sp, #80]
    mov x2, x22
    mov x3, x23
    add x4, sp, #64
    bl p_path_join
    b .pcp_try

.pcp_peel:
    // Split cur -> (parent, leaf), push leaf to tail, loop on parent
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    add x3, sp, #96
    bl p_split_parent_leaf
    cbz x0, .pcp_fail
    add x0, sp, #112
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #64]
    b .pcp_try

.pcp_append_tail:
    // Append tail components in reverse order (ignoring ".", collapsing "..")
    ldp x22, x23, [sp, #112]        // tail ptr, count
    mov x24, x23
1:  cbz x24, 2f
    sub x24, x24, #1
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    ADDR x2, p_lit_dot
    bl p_memeq_c
    cbnz x0, 1b
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    ADDR x2, p_lit_dotdot
    bl p_memeq_c
    cbz x0, 15f
    // Pop last component of canon
    ldp x0, x1, [sp, #144]
    add x2, sp, #80
    add x3, sp, #96
    bl p_split_parent_leaf
    cbz x0, 1b
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #144]
    b 1b
15: ldp x0, x1, [sp, #144]
    add x9, x22, x24, lsl #4
    ldp x2, x3, [x9]
    add x4, sp, #144
    bl p_path_join
    b 1b
2:  ldp x9, x10, [sp, #144]
    stp x9, x10, [x20]
    mov x0, #0
    b .pcp_ret
.pcp_fail:
    mov x0, #NOT_MINE
.pcp_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCP_FRAME
    ret
END(policy_canonical_path)

// ---- Unicode 17.0.0 str::to_lowercase() via uni.S (text_lower)

// void policy_uni_lower(const uint8_t *p, uint64_t n, STR *out):
// Exact Rust Unicode 17.0 str::to_lowercase() into arena (NUL-terminated).
FN(policy_uni_lower)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    mov x1, x2
    bl SYM(text_lower)
    ldp x29, x30, [sp], #32
    ret
END(policy_uni_lower)

// void policy_norm_status(const uint8_t *p, uint64_t n, STR *out):
// br Status::from_str: Unicode lowercase, "inprogress" -> "in_progress".
FN(policy_norm_status)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl SYM(policy_uni_lower)
    ldp x0, x1, [x19]
    ADDR x2, p_lit_inprogress
    bl p_memeq_c
    cbz x0, 9f
    ADDR x0, p_lit_in_progress
    mov x1, #11
    stp x0, x1, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(policy_norm_status)

// p_uni_ci_eq(x0 = a, x1 = an, x2 = b, x3 = bn) -> 1 eq Unicode ci, 0 ne
p_uni_ci_eq:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    // Fast path: if both ASCII, use p_ascii_ci_eq directly
    bl SYM(k_ascii)
    cmp x0, x20
    b.ne 1f
    mov x0, x21
    mov x1, x22
    bl SYM(k_ascii)
    cmp x0, x22
    b.ne 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl p_ascii_ci_eq
    b 9f
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #64
    bl SYM(policy_uni_lower)
    mov x0, x21
    mov x1, x22
    add x2, sp, #80
    bl SYM(policy_uni_lower)
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #80]
    bl p_memeq
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Section 2: YAML Policy Extraction & Validation Helpers
// ============================================================================

// p_yaml_u64(x0 = p, x1 = n, x2 = u64 *out) -> 1 ok (YAML 1.2 unsigned int: optional '+', dec / 0x / 0o / 0b), 0 err
p_yaml_u64:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl p_strip_ascii
    cbz x1, 9f
    ldrb w6, [x0]
    cmp w6, #'+'
    b.ne 0f
    add x0, x0, #1
    sub x1, x1, #1
    cbz x1, 9f
0:  mov x4, #10                     // radix
    cmp x1, #3
    b.lo 05f
    ldrb w6, [x0]
    cmp w6, #'0'
    b.ne 05f
    ldrb w6, [x0, #1]
    cmp w6, #'x'
    b.eq 01f
    cmp w6, #'X'
    b.eq 01f
    cmp w6, #'o'
    b.eq 02f
    cmp w6, #'O'
    b.eq 02f
    cmp w6, #'b'
    b.eq 03f
    cmp w6, #'B'
    b.ne 05f
03: mov x4, #2
    b 04f
02: mov x4, #8
    b 04f
01: mov x4, #16
04: add x0, x0, #2
    sub x1, x1, #2
05: mov x3, #0                      // acc
    mov x7, #-1                     // UINT64_MAX
    udiv x5, x7, x4                 // limit = UINT64_MAX / radix
    msub x7, x5, x4, x7             // rem = UINT64_MAX % radix
1:  cbz x1, 8f
    ldrb w6, [x0], #1
    sub x1, x1, #1
    sub w8, w6, #'0'
    cmp w8, #9
    b.ls 15f
    orr w8, w6, #0x20
    sub w8, w8, #'a'
    cmp w8, #5
    b.hi 9f
    add w8, w8, #10
15: uxtw x6, w8
    cmp x6, x4
    b.hs 9f
    cmp x3, x5
    b.hi 9f
    b.lo 2f
    cmp x6, x7
    b.hi 9f
2:  madd x3, x3, x4, x6
    b 1b
8:  str x3, [x19]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_yaml_bool_opt(x0 = YAML_NODE *, x1 = u64 *out): Bool -> val, Null -> 0, else err. Returns 1 ok, 0 err.
p_yaml_bool_opt:
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_NULL
    b.ne 1f
    str xzr, [x1]
    mov x0, #1
    ret
1:  cmp x2, #YAML_BOOL
    b.ne 9f
    ldr x3, [x0, #YN_DATA]
    str x3, [x1]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_yaml_opt_u32(x0 = YAML_NODE *, x1 = i64 *out): Null -> -1, plain Scalar u32 -> val (0..u32::MAX), else 0 err.
p_yaml_opt_u32:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_NULL
    b.ne 1f
    mov x3, #-1
    str x3, [x19]
    mov x0, #1
    b 9f
1:  cmp x2, #YAML_SCALAR
    b.ne 8f
    ldr x3, [x0, #YN_FLAGS]
    cbnz x3, 8f                     // quoted string is NOT an integer in serde_norway!
    ldp x0, x1, [x0, #YN_DATA]
    add x2, sp, #32
    bl p_yaml_u64
    cbz x0, 8f
    ldr x2, [sp, #32]
    mov x3, #0xFFFFFFFF
    cmp x2, x3
    b.hi 8f
    str x2, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_yaml_str_list(x0 = YAML_NODE *, x1 = STR **ptr_out, x2 = u64 *cnt_out):
// Null -> empty, Seq of Scalar/Bool -> STRs, else 0 err. Returns 1 ok, 0 err.
p_yaml_str_list:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // ptr_out
    mov x20, x2                     // cnt_out
    str xzr, [x19]
    str xzr, [x20]
    ldr x3, [x0, #YN_KIND]
    cmp x3, #YAML_NULL
    b.eq 8f
    cmp x3, #YAML_SEQ
    b.ne 9f
    ldp x21, x22, [x0, #YN_DATA]    // items YAML_NODE*, count
    cbz x22, 8f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // STR array
    mov x24, #0                     // i
1:  cmp x24, x22
    b.hs 7f
    lsl x9, x24, #5                 // i * YN_SIZE (32)
    add x10, x21, x9
    ldr x11, [x10, #YN_KIND]
    cmp x11, #YAML_SCALAR
    b.ne 2f
    ldp x0, x1, [x10, #YN_DATA]
    b 4f
2:  cmp x11, #YAML_BOOL
    b.ne 9f
    ldr x12, [x10, #YN_DATA]
    cbz x12, 3f
    ADDR x0, p_lit_true
    mov x1, #4
    b 4f
3:  ADDR x0, p_lit_false
    mov x1, #5
4:  add x12, x23, x24, lsl #4
    stp x0, x1, [x12]
    add x24, x24, #1
    b 1b
7:  str x23, [x19]
    str x22, [x20]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_split_arrow(x0 = p, x1 = n, x2 = STR *from_out, x3 = STR *to_out) -> 1 if "->" found, 0 else (leaf)
p_split_arrow:
    mov x4, #0
1:  add x5, x4, #1
    cmp x5, x1
    b.hs 9f
    ldrb w6, [x0, x4]
    cmp w6, #'-'
    b.ne 2f
    ldrb w7, [x0, x5]
    cmp w7, #'>'
    b.eq 3f
2:  add x4, x4, #1
    b 1b
3:  // from = strip_sp_tab(p[0..x4)), to = strip_sp_tab(p[x4+2..n))
    mov x8, x0
    mov x9, x1
    mov x10, x2
    mov x11, x3
    mov x1, x4
    // strip from
31: cbz x1, 33f
    ldrb w6, [x0]
    cmp w6, #' '
    b.eq 32f
    cmp w6, #'\t'
    b.ne 33f
32: add x0, x0, #1
    sub x1, x1, #1
    b 31b
33: cbz x1, 35f
    sub x12, x1, #1
    ldrb w6, [x0, x12]
    cmp w6, #' '
    b.eq 34f
    cmp w6, #'\t'
    b.ne 35f
34: sub x1, x1, #1
    b 33b
35: stp x0, x1, [x10]
    // strip to
    add x0, x8, x4
    add x0, x0, #2
    sub x1, x9, x4
    sub x1, x1, #2
36: cbz x1, 38f
    ldrb w6, [x0]
    cmp w6, #' '
    b.eq 37f
    cmp w6, #'\t'
    b.ne 38f
37: add x0, x0, #1
    sub x1, x1, #1
    b 36b
38: cbz x1, 40f
    sub x12, x1, #1
    ldrb w6, [x0, x12]
    cmp w6, #' '
    b.eq 39f
    cmp w6, #'\t'
    b.ne 40f
39: sub x1, x1, #1
    b 38b
40: stp x0, x1, [x11]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_is_field_word(x0 = p, x1 = n) -> 1 if known RequiredField, else 0
p_is_field_word:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, p_lit_ac
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_acp
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_pre
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_tcmt
    bl p_memeq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_is_literal_name(x0 = p, x1 = n, x2 = no_wild) -> 1 valid, 0 invalid (S100.5/S100.6)
p_is_literal_name:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x20, 8f
    bl SYM(k_utf8)
    cbz x0, 8f
    // No outer Unicode whitespace: check first and last char via p_trim_uni
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl p_trim_uni
    ldp x9, x10, [sp, #48]
    cmp x10, x20
    b.ne 8f
    // Scan for C0 (<32), DEL (127), C1 (0xC2 0x80..0x9F), and wildcards (*?[]) if no_wild
    mov x9, #0
1:  cmp x9, x20
    b.hs 7f
    ldrb w10, [x19, x9]
    cmp w10, #32
    b.lo 8f
    cmp w10, #127
    b.eq 8f
    cmp w10, #0xC2
    b.ne 2f
    add x11, x9, #1
    cmp x11, x20
    b.hs 2f
    ldrb w12, [x19, x11]
    cmp w12, #0x80
    b.lo 2f
    cmp w12, #0x9F
    b.ls 8f
2:  cbz x21, 3f
    cmp w10, #'*'
    b.eq 8f
    cmp w10, #'?'
    b.eq 8f
    cmp w10, #'['
    b.eq 8f
    cmp w10, #']'
    b.eq 8f
3:  add x9, x9, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_is_plain_text_gate_name(x0 = YAML_NODE *) -> 1 if string (quoted or non-number plain), 0 if plain number/etc.
p_is_plain_text_gate_name:
    ldr x1, [x0, #YN_KIND]
    cmp x1, #YAML_SCALAR
    b.ne 9f
    ldr x2, [x0, #YN_FLAGS]
    cbnz x2, 8f                     // quoted string -> always text!
    // Unquoted scalar: reject if looks like number (starts with +, -, ., 0..9)
    ldp x3, x4, [x0, #YN_DATA]
    cbz x4, 9f
    ldrb w5, [x3]
    cmp w5, #'+'
    b.eq 9f
    cmp w5, #'-'
    b.eq 9f
    cmp w5, #'.'
    b.eq 9f
    sub w6, w5, #'0'
    cmp w6, #9
    b.ls 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_parse_gate_spec(x0 = YAML_NODE *, x1 = POLICY_GATE_SPEC *out) -> 1 ok, 0 err
p_parse_gate_spec:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // node
    mov x20, x1                     // out
    stp xzr, xzr, [x20]
    stp xzr, xzr, [x20, #16]
    ldr x2, [x19, #YN_KIND]
    cmp x2, #YAML_SCALAR
    b.ne 2f
    bl p_is_plain_text_gate_name
    cbz x0, 9f
    ldp x0, x1, [x19, #YN_DATA]
    stp x0, x1, [x20, #PGS_NAME]
    mov x0, #1
    b 10f
2:  cmp x2, #YAML_MAP
    b.ne 9f
    ldp x21, x22, [x19, #YN_DATA]   // entries YAML_ENTRY*, count
    // Search for "min_reviewers" key
3:  cbz x22, 9f
    ldp x0, x1, [x21, #YE_KEY_P]
    ADDR x2, p_lit_min_rev
    bl p_memeq_c
    cbnz x0, 4f
    add x21, x21, #YE_SIZE
    sub x22, x22, #1
    b 3b
4:  add x0, x21, #YE_VAL
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_SCALAR
    b.ne 9f
    ldr x2, [x0, #YN_FLAGS]
    cbnz x2, 9f                     // quoted "2" is invalid!
    add x1, sp, #48
    bl p_yaml_opt_u32
    cbz x0, 9f
    ldr x2, [sp, #48]
    tbnz x2, #63, 9f                // Null not allowed for min_reviewers
    ADDR x0, p_lit_min_rev
    mov x1, #13
    stp x0, x1, [x20, #PGS_NAME]
    mov x3, #1
    stp x3, x2, [x20, #PGS_IS_MIN_REV]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_parse_prio_i32(x0 = YAML_NODE *, x1 = u64 *out) -> 1 ok, 0 err
p_parse_prio_i32:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_SCALAR
    b.ne 9f
    ldr x2, [x0, #YN_FLAGS]
    cbnz x2, 9f                     // quoted "2" is invalid i32!
    ldp x0, x1, [x0, #YN_DATA]
    bl p_strip_ascii
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'-'
    b.ne 2f
    add x0, x0, #1
    sub x1, x1, #1
    add x2, sp, #32
    bl p_yaml_u64
    cbz x0, 9f
    ldr x2, [sp, #32]
    mov x3, #0x80000000
    cmp x2, x3
    b.hi 9f
    mov x4, #-1                     // negative i32 -> u64::MAX (never matches issue priority 0..4)
    str x4, [x19]
    mov x0, #1
    b 10f
2:  cmp w2, #'+'
    b.ne 3f
    add x0, x0, #1
    sub x1, x1, #1
3:  add x2, sp, #32
    bl p_yaml_u64
    cbz x0, 9f
    ldr x2, [sp, #32]
    mov x3, #0x7FFFFFFF
    cmp x2, x3
    b.hi 9f
    str x2, [x19]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Section 3: GH #515 Unknown policy.yaml Key Tree Walker & Warning Emitter
// ============================================================================

// p_pol_child_node(w0 = PN_*, x1 = key_p, x2 = key_n) -> x0 = child PN_* or -1 (unknown)
p_pol_child_node:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov w21, w0
    mov x19, x1
    mov x20, x2

    cmp w21, #PN_DOCUMENT
    b.ne 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_close_policy
    bl p_memeq_c
    cbnz x0, .pcn_cp
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbnz x0, .pcn_wf
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_allow_bypass
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk
.pcn_cp: mov x0, #PN_CLOSE_POLICY
    b .pcn_ret
.pcn_wf: mov x0, #PN_WORKFLOW
    b .pcn_ret
.pcn_sc: mov x0, #PN_SCALAR
    b .pcn_ret

10: cmp w21, #PN_CLOSE_POLICY
    b.ne 20f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_req_cr
    bl p_memeq_c
    cbnz x0, 11f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_req_ac
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_forbid_self
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_forbid_def
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_attribution
    bl p_memeq_c
    cbnz x0, 13f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_req_trefs
    bl p_memeq_c
    cbnz x0, 14f
    b .pcn_unk
11: mov x0, #PN_REQUIRE_CLOSE_REASON
    b .pcn_ret
12: mov x0, #PN_TOGGLE_GATE
    b .pcn_ret
13: mov x0, #PN_ATTRIBUTION
    b .pcn_ret
14: mov x0, #PN_REQUIRE_TYPED_REFS
    b .pcn_ret

20: cmp w21, #PN_REQUIRE_CLOSE_REASON
    b.ne 30f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_min_length
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_regex
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk

30: cmp w21, #PN_TOGGLE_GATE
    b.ne 40f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk

40: cmp w21, #PN_ATTRIBUTION
    b.ne 50f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_tier
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_fields
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk

50: cmp w21, #PN_REQUIRE_TYPED_REFS
    b.ne 60f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_req_kinds
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk

60: cmp w21, #PN_WORKFLOW
    b.ne 70f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_gates
    bl p_memeq_c
    cbnz x0, 61f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_status_groups
    bl p_memeq_c
    cbnz x0, 62f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_strict
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_transitions
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_class_trans
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_entry_routes
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_req_fields
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_capacity
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk
61: mov x0, #PN_GATES
    b .pcn_ret
62: mov x0, #PN_STATUS_GROUPS
    b .pcn_ret

70: cmp w21, #PN_STATUS_GROUPS
    b.ne 80f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_ready
    bl p_memeq_c
    cbnz x0, .pcn_sc
    b .pcn_unk

80: cmp w21, #PN_GATE_RULE
    b.ne 90f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_require_all
    bl p_memeq_c
    cbnz x0, 81f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_require_if
    bl p_memeq_c
    cbnz x0, 82f
    b .pcn_unk
81: mov x0, #PN_GATE_SPEC_LIST
    b .pcn_ret
82: mov x0, #PN_COND_GATE_LIST
    b .pcn_ret

90: cmp w21, #PN_COND_GATE
    b.ne 100f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_label
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_priority
    bl p_memeq_c
    cbnz x0, .pcn_sc
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_gate
    bl p_memeq_c
    cbnz x0, 91f
    b .pcn_unk
91: mov x0, #PN_GATE_SPEC
    b .pcn_ret

100: cmp w21, #PN_GATE_SPEC
    b.ne .pcn_unk
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_min_rev
    bl p_memeq_c
    cbnz x0, .pcn_sc
.pcn_unk:
    mov x0, #-1
.pcn_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_walk_unknown(x0 = YAML_NODE *, w1 = PN_*, x2 = scope_p, x3 = scope_n, x4 = PVEC *out_strs)
p_walk_unknown:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = tmp bytebuf PVEC
    // [sp, #128..143] = tmp STR
    cbz w1, .pwu_ret                // PN_SCALAR -> done
    mov x19, x0                     // node
    mov w20, w1                     // pn
    mov x21, x2                     // scope_p
    mov x22, x3                     // scope_n
    mov x23, x4                     // out_strs PVEC*

    // List nodes: PN_COND_GATE_LIST / PN_GATE_SPEC_LIST
    cmp w20, #PN_COND_GATE_LIST
    b.eq 1f
    cmp w20, #PN_GATE_SPEC_LIST
    b.ne 10f
1:  ldr x9, [x19, #YN_KIND]
    cmp x9, #YAML_SEQ
    b.ne .pwu_ret
    mov w24, #PN_COND_GATE
    cmp w20, #PN_GATE_SPEC_LIST
    b.ne 2f
    mov w24, #PN_GATE_SPEC
2:  ldp x25, x26, [x19, #YN_DATA]   // items*, count
    mov x27, #0                     // idx
3:  cmp x27, x26
    b.hs .pwu_ret
    add x28, sp, #96
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x28
    mov w1, #'['
    bl p_buf_push_b
    mov x0, x28
    mov x1, x27
    bl p_buf_push_u64
    mov x0, x28
    mov w1, #']'
    bl p_buf_push_b
    mov x0, x28
    add x1, sp, #128
    bl p_buf_str
    add x0, x25, x27, lsl #5
    mov w1, w24
    ldp x2, x3, [sp, #128]
    mov x4, x23
    bl p_walk_unknown
    add x27, x27, #1
    b 3b

10: // Mapping node
    ldr x9, [x19, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne .pwu_ret
    ldp x25, x26, [x19, #YN_DATA]   // entries*, count
    mov x27, #0
11: cmp x27, x26
    b.hs .pwu_ret
    lsl x9, x27, #6                 // idx * YE_SIZE (64)
    add x24, x25, x9                // YAML_ENTRY*
    add x28, sp, #96
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    cmp w20, #PN_GATES
    b.ne 12f
    // workflow.gates."<key>"
    mov x0, x28
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_lit_dot_q
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x24, #YE_KEY_P]
    bl p_buf_push
    mov x0, x28
    mov w1, #'"'
    bl p_buf_push_b
    mov x0, x28
    add x1, sp, #128
    bl p_buf_str
    add x0, x24, #YE_VAL
    mov w1, #PN_GATE_RULE
    ldp x2, x3, [sp, #128]
    mov x4, x23
    bl p_walk_unknown
    b 15f
12: // Build path = scope.empty ? key : scope + "." + key
    cbz x22, 13f
    mov x0, x28
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x28
    mov w1, #'.'
    bl p_buf_push_b
13: mov x0, x28
    ldp x1, x2, [x24, #YE_KEY_P]
    bl p_buf_push
    mov x0, x28
    add x1, sp, #128
    bl p_buf_str
    mov w0, w20
    ldp x1, x2, [x24, #YE_KEY_P]
    bl p_pol_child_node
    tbnz x0, #63, 14f               // unknown key!
    mov w1, w0
    add x0, x24, #YE_VAL
    ldp x2, x3, [sp, #128]
    mov x4, x23
    bl p_walk_unknown
    b 15f
14: mov x0, x23
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0]
15: add x27, x27, #1
    b 11b

.pwu_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_append_note(x0 = p, x1 = n): appends bytes to g_ctx.CTX_NOTE (preserving any prior warning)
p_append_note:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x1, 9f
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldp x22, x9, [x21, #CTX_NOTE]   // old_p, old_n
    str x9, [sp, #48]
    add x0, x9, x20
    bl SYM(arena_alloc)
    ldr x9, [sp, #48]
    add x10, x9, x20
    stp x0, x10, [x21, #CTX_NOTE]
    mov x1, x22
    mov x2, x9
    bl p_copy_n
    mov x1, x19
    mov x2, x20
    bl p_copy_n
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// void policy_warn_unknown(const POLICY *pol):
// Emits GH #515 unknown-key stderr warning to CTX_NOTE (at most once per process).
FN(policy_warn_unknown)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x0, 9f
    mov x19, x0
    ldr x20, [x19, #POL_NUNKNOWN]
    cbz x20, 9f
    ADDR x9, SYM(g_pol_state)
    ldrb w10, [x9, #PS_WARNED]
    cbnz w10, 9f
    mov w10, #1
    strb w10, [x9, #PS_WARNED]
    add x21, sp, #48                // bytebuf PVEC (32B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x0, x21
    ADDR x1, p_w_pfx1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #POL_ABS_PATH]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_w_pfx2
    bl p_buf_push_c
    mov x0, x21
    mov x1, x20
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_w_pfx3
    bl p_buf_push_c
    ldr x22, [x19, #POL_UNKNOWN]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    str x9, [sp, #80]
    cbz x9, 11f
    mov x0, x21
    ADDR x1, p_lit_comma_sp
    bl p_buf_push_c
11: ldr x9, [sp, #80]
    add x10, x22, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, x21
    bl p_buf_push
    ldr x9, [sp, #80]
    add x9, x9, #1
    b 1b
2:  mov x0, x21
    ADDR x1, p_w_suf
    bl p_buf_push_c
    ldp x0, x1, [x21, #PV_PTR]
    bl p_append_note
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(policy_warn_unknown)

// uint64_t policy_unknown_keys(const POLICY *pol, const STR **out)
FN(policy_unknown_keys)
    cbz x0, 1f
    ldp x2, x3, [x0, #POL_UNKNOWN]
    cbz x1, 0f
    str x2, [x1]
0:  mov x0, x3
    ret
1:  cbz x1, 2f
    str xzr, [x1]
2:  mov x0, #0
    ret
END(policy_unknown_keys)

// ============================================================================
// Section 4: Policy YAML Parsing, Post-Parse Validation & Serde Diagnostics
// ============================================================================

// p_err_val(x0 = field C str, x1 = PVEC *reason_buf) -> exit status (4 or NOT_MINE)
p_err_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    add x1, sp, #32
    bl p_buf_str
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl SYM(error_validation)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_parse_transitions(x0 = YAML_NODE *map_node, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_transitions:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1                     // pol
    add x20, sp, #96                // PVEC of POL_EDGE (32B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    ldp x21, x22, [x0, #YN_DATA]    // entries*, count
    mov x23, #0                     // i
1:  cmp x23, x22
    b.hs 5f
    lsl x9, x23, #6
    add x24, x21, x9                // YAML_ENTRY*
    add x0, x24, #YE_VAL
    add x1, sp, #128                // targets*
    add x2, sp, #136                // ntargets
    bl p_yaml_str_list
    cbz x0, 9f
    // Last-wins on duplicate key
    ldp x25, x26, [x20, #PV_PTR]
    mov x27, #0
2:  cmp x27, x26
    b.hs 3f
    lsl x9, x27, #5                 // * PE_SIZE (32)
    add x28, x25, x9
    ldp x0, x1, [x28, #PE_FROM]
    ldp x2, x3, [x24, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 25f
    add x27, x27, #1
    b 2b
25: ldp x9, x10, [sp, #128]
    stp x9, x10, [x28, #PE_TARGETS]
    b 4f
3:  mov x0, x20
    mov x1, #PE_SIZE
    bl p_vec_push
    ldp x9, x10, [x24, #YE_KEY_P]
    stp x9, x10, [x0, #PE_FROM]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #PE_TARGETS]
4:  add x23, x23, #1
    b 1b
5:  // Insertion sort POL_EDGEs by PE_FROM byte order (BTreeMap order)
    ldp x21, x22, [x20, #PV_PTR]
    mov x23, #1
6:  cmp x23, x22
    b.hs 8f
    lsl x9, x23, #5
    add x24, x21, x9
    ldp x25, x26, [x24, #PE_FROM]
    ldp x27, x28, [x24, #PE_TARGETS]
    mov x24, x23
7:  cbz x24, 75f
    sub x9, x24, #1
    lsl x10, x9, #5
    add x11, x21, x10
    ldp x0, x1, [x11, #PE_FROM]
    mov x2, x25
    mov x3, x26
    bl p_cmp_bytes
    cmp x0, #0
    b.le 75f
    sub x9, x24, #1
    lsl x10, x9, #5
    add x11, x21, x10
    lsl x12, x24, #5
    add x13, x21, x12
    ldp x0, x1, [x11, #PE_FROM]
    ldp x2, x3, [x11, #PE_TARGETS]
    stp x0, x1, [x13, #PE_FROM]
    stp x2, x3, [x13, #PE_TARGETS]
    sub x24, x24, #1
    b 7b
75: lsl x12, x24, #5
    add x13, x21, x12
    stp x25, x26, [x13, #PE_FROM]
    stp x27, x28, [x13, #PE_TARGETS]
    add x23, x23, #1
    b 6b
8:  stp x21, x22, [x19, #POL_TRANS]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_class_trans(x0 = YAML_NODE *, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_class_trans:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_SEQ
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]    // items*, count
    cbz x21, 8f
    mov x9, #PC_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // POL_CEDGE*
    mov x23, #0                     // i
1:  cmp x23, x21
    b.hs 7f
    lsl x9, x23, #5
    add x24, x20, x9                // item YAML_NODE*
    ldr x9, [x24, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 9f
    mov x9, #PC_SIZE
    madd x25, x23, x9, x22          // dst POL_CEDGE*
    ldp x26, x27, [x24, #YN_DATA]   // entries*, nentries
    mov x28, #0                     // mask: bit0=issue_type, bit1=from, bit2=to
2:  cbz x27, 4f
    add x9, x26, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SCALAR
    b.ne 9f
    ldp x0, x1, [x26, #YE_KEY_P]
    ADDR x2, p_lit_issue_type
    bl p_memeq_c
    cbz x0, 21f
    tbnz x28, #0, 9f
    orr x28, x28, #1
    ldp x9, x10, [x26, #(YE_VAL + YN_DATA)]
    stp x9, x10, [x25, #PC_TYPE]
    b 3f
21: ldp x0, x1, [x26, #YE_KEY_P]
    ADDR x2, p_lit_from
    bl p_memeq_c
    cbz x0, 22f
    tbnz x28, #1, 9f
    orr x28, x28, #2
    ldp x9, x10, [x26, #(YE_VAL + YN_DATA)]
    stp x9, x10, [x25, #PC_FROM]
    b 3f
22: ldp x0, x1, [x26, #YE_KEY_P]
    ADDR x2, p_lit_to
    bl p_memeq_c
    cbz x0, 9f                      // deny_unknown_fields!
    tbnz x28, #2, 9f
    orr x28, x28, #4
    ldp x9, x10, [x26, #(YE_VAL + YN_DATA)]
    stp x9, x10, [x25, #PC_TO]
3:  add x26, x26, #YE_SIZE
    sub x27, x27, #1
    b 2b
4:  cmp x28, #7
    b.ne 9f
    add x23, x23, #1
    b 1b
7:  stp x22, x21, [x19, #POL_CTRANS]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_entry_routes(x0 = YAML_NODE *, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_entry_routes:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_SEQ
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    cbz x21, 8f
    lsl x0, x21, #5                 // * PR_SIZE (32)
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
1:  cmp x23, x21
    b.hs 7f
    lsl x9, x23, #5
    add x24, x20, x9
    ldr x9, [x24, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 9f
    lsl x9, x23, #5
    add x25, x22, x9
    ldp x26, x27, [x24, #YN_DATA]
    mov x28, #0
2:  cbz x27, 4f
    add x9, x26, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SCALAR
    b.ne 9f
    ldp x0, x1, [x26, #YE_KEY_P]
    ADDR x2, p_lit_label
    bl p_memeq_c
    cbz x0, 21f
    tbnz x28, #0, 9f
    orr x28, x28, #1
    ldp x9, x10, [x26, #(YE_VAL + YN_DATA)]
    stp x9, x10, [x25, #PR_LABEL]
    b 3f
21: ldp x0, x1, [x26, #YE_KEY_P]
    ADDR x2, p_lit_to
    bl p_memeq_c
    cbz x0, 9f
    tbnz x28, #1, 9f
    orr x28, x28, #2
    ldp x9, x10, [x26, #(YE_VAL + YN_DATA)]
    stp x9, x10, [x25, #PR_TO]
3:  add x26, x26, #YE_SIZE
    sub x27, x27, #1
    b 2b
4:  cmp x28, #3
    b.ne 9f
    add x23, x23, #1
    b 1b
7:  stp x22, x21, [x19, #POL_EROUTES]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_required_fields(x0 = YAML_NODE *map, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_required_fields:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    add x20, sp, #96                // PVEC of POL_FRULE (64B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    ldp x21, x22, [x0, #YN_DATA]    // entries*, count
    mov x23, #0
1:  cmp x23, x22
    b.hs 5f
    lsl x9, x23, #6
    add x24, x21, x9                // YAML_ENTRY*
    add x25, x24, #YE_VAL
    ldr x9, [x25, #YN_KIND]
    cmp x9, #YAML_SEQ
    b.ne 9f                         // must be a sequence (Null is rejected here in required_rules_of)
    ldp x26, x27, [x25, #YN_DATA]   // items*, nitems
    mov x28, #0
    str xzr, [sp, #128]
    cbz x27, 25f
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // STR *fields
2:  cmp x28, x27
    b.hs 25f
    lsl x9, x28, #5
    add x10, x26, x9
    ldr x11, [x10, #YN_KIND]
    cmp x11, #YAML_SCALAR
    b.ne 9f
    ldp x0, x1, [x10, #YN_DATA]
    bl p_is_field_word
    cbz x0, 9f
    lsl x9, x28, #5
    add x10, x26, x9
    ldp x0, x1, [x10, #YN_DATA]
    ldr x11, [sp, #128]
    add x12, x11, x28, lsl #4
    stp x0, x1, [x12]
    add x28, x28, #1
    b 2b
25: // Dedup last-wins by raw key
    ldp x25, x26, [x20, #PV_PTR]
    mov x28, #0
3:  cmp x28, x26
    b.hs 35f
    lsl x9, x28, #6
    add x10, x25, x9
    ldp x0, x1, [x10, #PF_RAW]
    ldp x2, x3, [x24, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 32f
    add x28, x28, #1
    b 3b
32: lsl x9, x28, #6
    add x10, x25, x9
    ldr x11, [sp, #128]
    stp x11, x27, [x10, #PF_FIELDS]
    b 4f
35: mov x0, x20
    mov x1, #PF_SIZE
    bl p_vec_push
    mov x28, x0
    ldp x9, x10, [x24, #YE_KEY_P]
    stp x9, x10, [x28, #PF_RAW]
    ldr x11, [sp, #128]
    stp x11, x27, [x28, #PF_FIELDS]
    // Split raw key into from/to (trimmed)
    mov x0, x9
    mov x1, x10
    bl p_strip_sp_tab
    str x0, [sp, #136]
    str x1, [sp, #144]
    add x2, x28, #PF_FROM
    add x3, x28, #PF_TO
    bl p_split_arrow
    cbnz x0, 4f
    stp xzr, xzr, [x28, #PF_FROM]
    ldp x9, x10, [sp, #136]
    stp x9, x10, [x28, #PF_TO]
4:  add x23, x23, #1
    b 1b
5:  // Insertion sort POL_FRULEs by PF_RAW byte order
    ldp x21, x22, [x20, #PV_PTR]
    mov x23, #1
6:  cmp x23, x22
    b.hs 8f
    mov x24, x23
7:  cbz x24, 75f
    sub x9, x24, #1
    lsl x10, x9, #6
    add x25, x21, x10
    lsl x10, x24, #6
    add x26, x21, x10
    ldp x0, x1, [x25, #PF_RAW]
    ldp x2, x3, [x26, #PF_RAW]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 75f
    // Swap 64B entries at x25 and x26
    mov x9, #0
71: ldr x10, [x25, x9]
    ldr x11, [x26, x9]
    str x11, [x25, x9]
    str x10, [x26, x9]
    add x9, x9, #8
    cmp x9, #PF_SIZE
    b.lo 71b
    sub x24, x24, #1
    b 7b
75: add x23, x23, #1
    b 6b
8:  stp x21, x22, [x19, #POL_FRULES]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// p_parse_cond_gate(x0 = YAML_NODE *, x1 = POL_CGATE *out) -> 1 ok, 0 err
p_parse_cond_gate:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
    mov x26, #0                     // saw_gate = 0
1:  cmp x22, x21
    b.hs 7f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_label
    bl p_memeq_c
    cbz x0, 2f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.ne 11f
    stp xzr, xzr, [x19, #PCG_LABEL]
    b 5f
11: cmp x10, #YAML_SCALAR
    b.ne 12f
    ldp x0, x1, [x9, #YN_DATA]
    stp x0, x1, [x19, #PCG_LABEL]
    b 5f
12: cmp x10, #YAML_BOOL
    b.ne 9f
    ldr x11, [x9, #YN_DATA]
    cbz x11, 13f
    ADDR x0, p_lit_true
    mov x1, #4
    stp x0, x1, [x19, #PCG_LABEL]
    b 5f
13: ADDR x0, p_lit_false
    mov x1, #5
    stp x0, x1, [x19, #PCG_LABEL]
    b 5f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_priority
    bl p_memeq_c
    cbz x0, 3f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.ne 21f
    stp xzr, xzr, [x19, #PCG_PRIOS]
    b 5f
21: cmp x10, #YAML_SEQ
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]    // items*, nitems
    stp xzr, xzr, [x19, #PCG_PRIOS]
    cbz x25, 5f
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    stp x0, x25, [x19, #PCG_PRIOS]
    str x0, [sp, #80]
    mov x9, #0
22: cmp x9, x25
    b.hs 5f
    str x9, [sp, #88]
    lsl x10, x9, #5
    add x0, x24, x10
    ldr x11, [sp, #80]
    add x1, x11, x9, lsl #3
    bl p_parse_prio_i32
    cbz x0, 9f
    ldr x9, [sp, #88]
    add x9, x9, #1
    b 22b
3:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_gate
    bl p_memeq_c
    cbz x0, 5f                      // unknown keys inside ConditionalGate are ignored (warned by GH #515)!
    add x0, x23, #YE_VAL
    add x1, x19, #PCG_SPEC
    bl p_parse_gate_spec
    cbz x0, 9f
    mov x26, #1
5:  add x22, x22, #1
    b 1b
7:  // ConditionalGate::gate has #[serde(default)] -> omitted gate defaults to GateSpec::Named("") (viol_spec_if_empty)
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_parse_gate_rule(x0 = YAML_NODE *rule_val, x1 = POL_GRULE *dst) -> 1 ok, 0 err
p_parse_gate_rule:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1                     // dst POL_GRULE*
    stp xzr, xzr, [x19, #PG_ALL]
    stp xzr, xzr, [x19, #PG_IF]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]    // entries*, count
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9                // YAML_ENTRY*
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_require_all
    bl p_memeq_c
    cbz x0, 2f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 5f
    cmp x10, #YAML_SEQ
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]    // items*, n
    stp xzr, xzr, [x19, #PG_ALL]
    cbz x25, 5f
    lsl x0, x25, #5                 // * PGS_SIZE (32)
    bl SYM(arena_alloc)
    mov x26, x0                     // specs*
    stp x26, x25, [x19, #PG_ALL]
    mov x27, #0
11: cmp x27, x25
    b.hs 5f
    lsl x9, x27, #5
    add x0, x24, x9
    add x1, x26, x9
    bl p_parse_gate_spec
    cbz x0, 9f
    add x27, x27, #1
    b 11b
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_require_if
    bl p_memeq_c
    cbz x0, 5f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 5f
    cmp x10, #YAML_SEQ
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]    // items*, n
    stp xzr, xzr, [x19, #PG_IF]
    cbz x25, 5f
    lsl x0, x25, #6                 // * PCG_SIZE (64)
    bl SYM(arena_alloc)
    mov x26, x0                     // conds*
    stp x26, x25, [x19, #PG_IF]
    mov x27, #0
21: cmp x27, x25
    b.hs 5f
    lsl x9, x27, #5
    add x0, x24, x9
    lsl x10, x27, #6
    add x1, x26, x10
    bl p_parse_cond_gate
    cbz x0, 9f
    add x27, x27, #1
    b 21b
5:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_workflow_gates(x0 = YAML_NODE *map, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_workflow_gates:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = PVEC of POL_GRULE (80B)
    // [sp, #128..143] = tmp from STR
    // [sp, #144..159] = tmp to STR
    mov x19, x1
    add x20, sp, #96
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    ldp x21, x22, [x0, #YN_DATA]
    cbz x22, 8f
    mov x9, #1
    str x9, [x19, #POL_HAS_WF_GATES]
    mov x23, #0
1:  cmp x23, x22
    b.hs 5f
    lsl x9, x23, #6
    add x24, x21, x9                // YAML_ENTRY*
    ldp x0, x1, [x24, #YE_KEY_P]
    bl SYM(k_ascii)
    ldr x1, [x24, #YE_KEY_N]
    cmp x0, x1
    b.eq 10f
    mov x9, #1
    str x9, [x19, #POL_HAS_WF_OTHER]
10: // Validate rule even if key has no "->" (e.g. closed: {require_all: [{}]})
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // tmp POL_GRULE*
    add x0, x24, #YE_VAL
    mov x1, x25
    bl p_parse_gate_rule
    cbz x0, 9f
    // Split key at "->": only non-empty from && non-empty to are stored in POL_GRULES
    ldp x0, x1, [x24, #YE_KEY_P]
    add x2, sp, #128
    add x3, sp, #144
    bl p_split_arrow
    cbz x0, 4f
    ldr x9, [sp, #136]              // from.n
    cbz x9, 4f
    ldr x9, [sp, #152]              // to.n
    cbz x9, 4f
    // Last-wins dedup on raw key
    ldp x26, x27, [x20, #PV_PTR]
    mov x28, #0
2:  cmp x28, x27
    b.hs 3f
    mov x9, #PG_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x10, #PG_RAW]
    ldp x2, x3, [x24, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 25f
    add x28, x28, #1
    b 2b
25: mov x9, #PG_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x25, #PG_ALL]
    ldp x2, x3, [x25, #PG_IF]
    stp x0, x1, [x10, #PG_ALL]
    stp x2, x3, [x10, #PG_IF]
    b 4f
3:  mov x0, x20
    mov x1, #PG_SIZE
    bl p_vec_push
    mov x28, x0
    ldp x9, x10, [x24, #YE_KEY_P]
    stp x9, x10, [x28, #PG_RAW]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x28, #PG_FROM]
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x28, #PG_TO]
    ldp x9, x10, [x25, #PG_ALL]
    stp x9, x10, [x28, #PG_ALL]
    ldp x9, x10, [x25, #PG_IF]
    stp x9, x10, [x28, #PG_IF]
4:  add x23, x23, #1
    b 1b
5:  // Insertion sort POL_GRULEs by PG_RAW byte order
    ldp x21, x22, [x20, #PV_PTR]
    mov x23, #1
6:  cmp x23, x22
    b.hs 7f
    mov x24, x23
61: cbz x24, 65f
    sub x9, x24, #1
    mov x10, #PG_SIZE
    madd x25, x9, x10, x21
    madd x26, x24, x10, x21
    ldp x0, x1, [x25, #PG_RAW]
    ldp x2, x3, [x26, #PG_RAW]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 65f
    mov x9, #0
62: ldr x10, [x25, x9]
    ldr x11, [x26, x9]
    str x11, [x25, x9]
    str x10, [x26, x9]
    add x9, x9, #8
    cmp x9, #PG_SIZE
    b.lo 62b
    sub x24, x24, #1
    b 61b
65: add x23, x23, #1
    b 6b
7:  stp x21, x22, [x19, #POL_GRULES]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ---- Capacity YAML Parsing (setup.rt:1765-2040)

// p_parse_cap_limit(x0 = YAML_NODE *map_or_null, x1 = i64 *soft_out, x2 = i64 *hard_out) -> 1 ok, 0 err
p_parse_cap_limit:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    mov x20, x2
    mov x9, #-1
    str x9, [x19]
    str x9, [x20]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x21, x22, [x0, #YN_DATA]
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    lsl x9, x23, #6
    add x24, x21, x9
    ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_soft
    bl p_memeq_c
    cbz x0, 2f
    add x0, x24, #YE_VAL
    mov x1, x19
    bl p_yaml_opt_u32
    cbz x0, 9f
    b 4f
2:  ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_hard
    bl p_memeq_c
    cbz x0, 9f
    add x0, x24, #YE_VAL
    mov x1, x20
    bl p_yaml_opt_u32
    cbz x0, 9f
4:  add x23, x23, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_parse_cap_statuses(x0 = YAML_NODE *, x1 = CAP_STAT **ptr_out, x2 = u64 *cnt_out) -> 1 ok, 0 err
p_parse_cap_statuses:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    mov x20, x2
    str xzr, [x19]
    str xzr, [x20]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    add x21, sp, #96                // PVEC of CAP_STAT (32B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x22, x23, [x0, #YN_DATA]
    mov x24, #0
1:  cmp x24, x23
    b.hs 5f
    lsl x9, x24, #6
    add x25, x22, x9
    add x0, x25, #YE_VAL
    add x1, sp, #128                // soft
    add x2, sp, #136                // hard
    bl p_parse_cap_limit
    cbz x0, 9f
    // Last-wins by exact key
    ldp x26, x27, [x21, #PV_PTR]
    mov x28, #0
2:  cmp x28, x27
    b.hs 3f
    lsl x9, x28, #5
    add x10, x26, x9
    ldp x0, x1, [x10, #CS_NAME]
    ldp x2, x3, [x25, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 25f
    add x28, x28, #1
    b 2b
25: lsl x9, x28, #5
    add x10, x26, x9
    ldp x0, x1, [sp, #128]
    stp x0, x1, [x10, #CS_SOFT]
    b 4f
3:  mov x0, x21
    mov x1, #CS_SIZE
    bl p_vec_push
    ldp x9, x10, [x25, #YE_KEY_P]
    stp x9, x10, [x0, #CS_NAME]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #CS_SOFT]
4:  add x24, x24, #1
    b 1b
5:  // Sort by CS_NAME byte order
    ldp x22, x23, [x21, #PV_PTR]
    mov x24, #1
6:  cmp x24, x23
    b.hs 7f
    mov x25, x24
61: cbz x25, 65f
    sub x9, x25, #1
    lsl x10, x9, #5
    add x26, x22, x10
    lsl x10, x25, #5
    add x27, x22, x10
    ldp x0, x1, [x26, #CS_NAME]
    ldp x2, x3, [x27, #CS_NAME]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 65f
    ldp x0, x1, [x26, #0]
    ldp x2, x3, [x26, #16]
    ldp x4, x5, [x27, #0]
    ldp x6, x7, [x27, #16]
    stp x4, x5, [x26, #0]
    stp x6, x7, [x26, #16]
    stp x0, x1, [x27, #0]
    stp x2, x3, [x27, #16]
    sub x25, x25, #1
    b 61b
65: add x24, x24, #1
    b 6b
7:  str x22, [x19]
    str x23, [x20]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_cap_group_one(x0 = YAML_NODE *val, x1 = CAP_GRP *dst) -> 1 ok, 0 err
p_parse_cap_group_one:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    stp xzr, xzr, [x19, #CG_STATUSES]
    mov x9, #-1
    stp x9, x9, [x19, #CG_SOFT]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbz x0, 2f
    add x0, x23, #YE_VAL
    add x1, x19, #CG_STATUSES
    add x2, x19, #CG_NSTATUSES
    bl p_yaml_str_list
    cbz x0, 9f
    b 5f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_soft
    bl p_memeq_c
    cbz x0, 3f
    add x0, x23, #YE_VAL
    add x1, x19, #CG_SOFT
    bl p_yaml_opt_u32
    cbz x0, 9f
    b 5f
3:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_hard
    bl p_memeq_c
    cbz x0, 9f
    add x0, x23, #YE_VAL
    add x1, x19, #CG_HARD
    bl p_yaml_opt_u32
    cbz x0, 9f
5:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// p_parse_cap_groups(x0 = YAML_NODE *, x1 = CAP_GRP **ptr_out, x2 = u64 *cnt_out) -> 1 ok, 0 err
p_parse_cap_groups:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    mov x20, x2
    str xzr, [x19]
    str xzr, [x20]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    add x21, sp, #96                // PVEC of CAP_GRP (48B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x22, x23, [x0, #YN_DATA]
    mov x24, #0
1:  cmp x24, x23
    b.hs 5f
    lsl x9, x24, #6
    add x25, x22, x9
    // Last-wins by exact key
    ldp x26, x27, [x21, #PV_PTR]
    mov x28, #0
2:  cmp x28, x27
    b.hs 3f
    mov x9, #CG_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x10, #CG_NAME]
    ldp x2, x3, [x25, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 25f
    add x28, x28, #1
    b 2b
25: mov x9, #CG_SIZE
    madd x1, x28, x9, x26
    add x0, x25, #YE_VAL
    bl p_parse_cap_group_one
    cbz x0, 9f
    b 4f
3:  mov x0, x21
    mov x1, #CG_SIZE
    bl p_vec_push
    mov x28, x0
    ldp x9, x10, [x25, #YE_KEY_P]
    stp x9, x10, [x28, #CG_NAME]
    add x0, x25, #YE_VAL
    mov x1, x28
    bl p_parse_cap_group_one
    cbz x0, 9f
4:  add x24, x24, #1
    b 1b
5:  // Sort by CG_NAME byte order
    ldp x22, x23, [x21, #PV_PTR]
    mov x24, #1
6:  cmp x24, x23
    b.hs 7f
    mov x25, x24
61: cbz x25, 65f
    sub x9, x25, #1
    mov x10, #CG_SIZE
    madd x26, x9, x10, x22
    madd x27, x25, x10, x22
    ldp x0, x1, [x26, #CG_NAME]
    ldp x2, x3, [x27, #CG_NAME]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 65f
    mov x9, #0
62: ldr x10, [x26, x9]
    ldr x11, [x27, x9]
    str x11, [x26, x9]
    str x10, [x27, x9]
    add x9, x9, #8
    cmp x9, #CG_SIZE
    b.lo 62b
    sub x25, x25, #1
    b 61b
65: add x24, x24, #1
    b 6b
7:  str x22, [x19]
    str x23, [x20]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_cap_u32_map(x0 = YAML_NODE *, x1 = CAP_KV **ptr_out, x2 = u64 *cnt_out) -> 1 ok, 0 err
p_parse_cap_u32_map:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    mov x20, x2
    str xzr, [x19]
    str xzr, [x20]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    add x21, sp, #96                // PVEC of CAP_KV (24B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x22, x23, [x0, #YN_DATA]
    mov x24, #0
1:  cmp x24, x23
    b.hs 5f
    lsl x9, x24, #6
    add x25, x22, x9
    add x0, x25, #YE_VAL
    add x1, sp, #128
    bl p_yaml_opt_u32
    cbz x0, 9f
    ldr x9, [sp, #128]
    tbnz x9, #63, 9f                // Null rejected for u32 map
    // Last-wins by exact key
    ldp x26, x27, [x21, #PV_PTR]
    mov x28, #0
2:  cmp x28, x27
    b.hs 3f
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x10, #CKV_KEY]
    ldp x2, x3, [x25, #YE_KEY_P]
    bl p_memeq
    cbnz x0, 25f
    add x28, x28, #1
    b 2b
25: mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    ldr x9, [sp, #128]
    str x9, [x10, #CKV_VAL]
    b 4f
3:  mov x0, x21
    mov x1, #CKV_SIZE
    bl p_vec_push
    ldp x9, x10, [x25, #YE_KEY_P]
    stp x9, x10, [x0, #CKV_KEY]
    ldr x9, [sp, #128]
    str x9, [x0, #CKV_VAL]
4:  add x24, x24, #1
    b 1b
5:  // Sort by CKV_KEY byte order
    ldp x22, x23, [x21, #PV_PTR]
    mov x24, #1
6:  cmp x24, x23
    b.hs 7f
    mov x25, x24
61: cbz x25, 65f
    sub x9, x25, #1
    mov x10, #CKV_SIZE
    madd x26, x9, x10, x22
    madd x27, x25, x10, x22
    ldp x0, x1, [x26, #CKV_KEY]
    ldp x2, x3, [x27, #CKV_KEY]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 65f
    ldp x0, x1, [x26, #0]
    ldr x2, [x26, #16]
    ldp x3, x4, [x27, #0]
    ldr x5, [x27, #16]
    stp x3, x4, [x26, #0]
    str x5, [x26, #16]
    stp x0, x1, [x27, #0]
    str x2, [x27, #16]
    sub x25, x25, #1
    b 61b
65: add x24, x24, #1
    b 6b
7:  str x22, [x19]
    str x23, [x20]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_parse_cap_adm_one(x0 = YAML_NODE *item, x1 = CAP_ADM *dst) -> 1 ok, 0 err
p_parse_cap_adm_one:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_name
    bl p_memeq_c
    cbz x0, 2f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 11f
    cmp x10, #YAML_SCALAR
    b.ne 9f
    ldp x0, x1, [x9, #YN_DATA]
    stp x0, x1, [x19, #CA_NAME]
    b 6f
11: stp xzr, xzr, [x19, #CA_NAME]
    b 6f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_transitions
    bl p_memeq_c
    cbz x0, 3f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
21: cmp x26, x25
    b.hs 6f
    lsl x9, x26, #6
    add x10, x24, x9
    str x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_from
    bl p_memeq_c
    cbz x0, 22f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CA_FROM
    add x2, x19, #CA_NFROM
    bl p_yaml_str_list
    cbz x0, 9f
    b 23f
22: ldr x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_to
    bl p_memeq_c
    cbz x0, 9f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CA_TO
    add x2, x19, #CA_NTO
    bl p_yaml_str_list
    cbz x0, 9f
23: add x26, x26, #1
    b 21b
3:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_require_below
    bl p_memeq_c
    cbz x0, 9f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
31: cmp x26, x25
    b.hs 6f
    lsl x9, x26, #6
    add x10, x24, x9
    str x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbz x0, 32f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CA_RST
    add x2, x19, #CA_NRST
    bl p_parse_cap_u32_map
    cbz x0, 9f
    b 33f
32: ldr x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_groups
    bl p_memeq_c
    cbz x0, 9f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CA_RGR
    add x2, x19, #CA_NRGR
    bl p_parse_cap_u32_map
    cbz x0, 9f
33: add x26, x26, #1
    b 31b
6:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_parse_cap_scope_one(x0 = YAML_NODE *val, x1 = CAP_SCOPE *dst) -> 1 ok, 0 err
p_parse_cap_scope_one:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    stp xzr, xzr, [x19, #CSC_ST]
    stp xzr, xzr, [x19, #CSC_GR]
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbz x0, 2f
    add x0, x23, #YE_VAL
    add x1, x19, #CSC_ST
    add x2, x19, #CSC_NST
    bl p_parse_cap_statuses
    cbz x0, 9f
    b 4f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_groups
    bl p_memeq_c
    cbz x0, 9f
    add x0, x23, #YE_VAL
    add x1, x19, #CSC_GR
    add x2, x19, #CSC_NGR
    bl p_parse_cap_groups
    cbz x0, 9f
4:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_parse_cap_counting(x0 = YAML_NODE *val, x1 = CAP_POL *cap) -> 1 ok, 0 err
p_parse_cap_counting:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_hierarchy
    bl p_memeq_c
    cbz x0, 2f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.ne 11f
    ADDR x0, p_lit_all
    mov x1, #3
    stp x0, x1, [x19, #CP_MODE]
    b 6f
11: cmp x10, #YAML_SCALAR
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x0, x24
    mov x1, x25
    ADDR x2, p_lit_all
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x24
    mov x1, x25
    ADDR x2, p_lit_leaf_work
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x24
    mov x1, x25
    ADDR x2, p_lit_roots
    bl p_memeq_c
    cbnz x0, 12f
    mov x0, x24
    mov x1, x25
    ADDR x2, p_lit_weighted
    bl p_memeq_c
    cbz x0, 9f
12: stp x24, x25, [x19, #CP_MODE]
    b 6f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_weights
    bl p_memeq_c
    cbz x0, 9f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
21: cmp x26, x25
    b.hs 6f
    lsl x9, x26, #6
    add x10, x24, x9
    str x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_default
    bl p_memeq_c
    cbz x0, 22f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CP_WT_DEF
    bl p_yaml_opt_u32
    cbz x0, 9f
    b 25f
22: ldr x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_types
    bl p_memeq_c
    cbz x0, 23f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CP_WT_TYPES
    add x2, x19, #CP_NWT_TYPES
    bl p_parse_cap_u32_map
    cbz x0, 9f
    b 25f
23: ldr x10, [sp, #80]
    ldp x0, x1, [x10, #YE_KEY_P]
    ADDR x2, p_lit_issues
    bl p_memeq_c
    cbz x0, 9f
    ldr x10, [sp, #80]
    add x0, x10, #YE_VAL
    add x1, x19, #CP_WT_ISSUES
    add x2, x19, #CP_NWT_ISSUES
    bl p_parse_cap_u32_map
    cbz x0, 9f
25: add x26, x26, #1
    b 21b
6:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_parse_workflow_capacity(x0 = YAML_NODE *map, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_workflow_capacity:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    ldp x20, x21, [x0, #YN_DATA]    // entries*, n
    // Allocate CAP_POL
    mov x0, #CAPP_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // CAP_POL*
    ADDR x9, p_lit_all
    mov x10, #3
    stp x9, x10, [x22, #CP_MODE]
    mov x9, #-1
    str x9, [x22, #CP_WT_DEF]
    str x9, [x22, #CP_EX_MAX_TTL]
    str x22, [x19, #POL_CAP]
    cbz x21, 8f
    mov x9, #1
    str x9, [x19, #POL_HAS_WF_CAP]
    mov x23, #0
1:  cmp x23, x21
    b.hs 7f
    lsl x9, x23, #6
    add x24, x20, x9
    ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_counting
    bl p_memeq_c
    cbz x0, 2f
    add x0, x24, #YE_VAL
    mov x1, x22
    bl p_parse_cap_counting
    cbz x0, 9f
    b 6f
2:  ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbz x0, 3f
    add x0, x24, #YE_VAL
    add x1, x22, #CP_STATUSES
    add x2, x22, #CP_NSTATUSES
    bl p_parse_cap_statuses
    cbz x0, 9f
    b 6f
3:  ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_groups
    bl p_memeq_c
    cbz x0, 4f
    add x0, x24, #YE_VAL
    add x1, x22, #CP_GROUPS
    add x2, x22, #CP_NGROUPS
    bl p_parse_cap_groups
    cbz x0, 9f
    b 6f
4:  ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_admission
    bl p_memeq_c
    cbz x0, 5f
    add x9, x24, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_SEQ
    b.ne 9f
    ldp x25, x26, [x9, #YN_DATA]
    stp xzr, xzr, [x22, #CP_ADMISSION]
    cbz x26, 6f
    mov x9, #CA_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    mov x27, x0
    stp x27, x26, [x22, #CP_ADMISSION]
    mov x28, #0
41: cmp x28, x26
    b.hs 6f
    lsl x9, x28, #5
    add x0, x25, x9
    mov x10, #CA_SIZE
    madd x1, x28, x10, x27
    bl p_parse_cap_adm_one
    cbz x0, 9f
    add x28, x28, #1
    b 41b
5:  ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_exemptions
    bl p_memeq_c
    cbz x0, 55f
    add x9, x24, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x25, x26, [x9, #YN_DATA]
    mov x27, #0
51: cmp x27, x26
    b.hs 6f
    lsl x9, x27, #6
    add x28, x25, x9
    ldp x0, x1, [x28, #YE_KEY_P]
    ADDR x2, p_lit_providers
    bl p_memeq_c
    cbz x0, 52f
    add x0, x28, #YE_VAL
    add x1, x22, #CP_EX_PROVS
    add x2, x22, #CP_NEX_PROVS
    bl p_yaml_str_list
    cbz x0, 9f
    b 54f
52: ldp x0, x1, [x28, #YE_KEY_P]
    ADDR x2, p_lit_req_expiry
    bl p_memeq_c
    cbz x0, 53f
    add x0, x28, #YE_VAL
    add x1, x22, #CP_EX_REQ_EXP
    bl p_yaml_bool_opt
    cbz x0, 9f
    b 54f
53: ldp x0, x1, [x28, #YE_KEY_P]
    ADDR x2, p_lit_max_ttl
    bl p_memeq_c
    cbz x0, 9f
    add x9, x28, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.ne 531f
    mov x11, #-1
    str x11, [x22, #CP_EX_MAX_TTL]
    b 54f
531: cmp x10, #YAML_SCALAR
    b.ne 9f
    ldr x11, [x9, #YN_FLAGS]
    cbnz x11, 9f
    ldp x0, x1, [x9, #YN_DATA]
    add x2, sp, #96
    bl p_yaml_u64
    cbz x0, 9f
    ldr x9, [sp, #96]
    tbnz x9, #63, 9f
    str x9, [x22, #CP_EX_MAX_TTL]
54: add x27, x27, #1
    b 51b
55: ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_scopes
    bl p_memeq_c
    cbz x0, 9f
    add x9, x24, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 6f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x25, x26, [x9, #YN_DATA]
    stp xzr, xzr, [x22, #CP_SCOPES]
    cbz x26, 6f
    add x27, sp, #96                // PVEC of CAP_SCOPE (64B)
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x28, #0
56: cmp x28, x26
    b.hs 58f
    lsl x9, x28, #6
    add x9, x25, x9
    str x9, [sp, #128]
    mov x0, x27
    mov x1, #CSC_SIZE
    bl p_vec_push
    str x0, [sp, #136]
    ldr x9, [sp, #128]
    ldp x10, x11, [x9, #YE_KEY_P]
    stp x10, x11, [x0, #CSC_RAW]
    mov x0, x10
    mov x1, x11
    bl p_strip_sp_tab
    ldr x2, [sp, #136]
    add x2, x2, #CSC_KIND
    bl p_ascii_lower
    ldr x9, [sp, #128]
    add x0, x9, #YE_VAL
    ldr x1, [sp, #136]
    bl p_parse_cap_scope_one
    cbz x0, 9f
    add x28, x28, #1
    b 56b
58: // Sort scopes by CSC_RAW byte order
    ldp x25, x26, [x27, #PV_PTR]
    mov x27, #1
581: cmp x27, x26
    b.hs 59f
    mov x28, x27
582: cbz x28, 585f
    sub x9, x28, #1
    lsl x10, x9, #6
    add x11, x25, x10
    lsl x10, x28, #6
    add x12, x25, x10
    str x11, [sp, #128]
    str x12, [sp, #136]
    ldp x0, x1, [x11, #CSC_RAW]
    ldp x2, x3, [x12, #CSC_RAW]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 585f
    ldr x11, [sp, #128]
    ldr x12, [sp, #136]
    mov x9, #0
583: ldr x10, [x11, x9]
    ldr x13, [x12, x9]
    str x13, [x11, x9]
    str x10, [x12, x9]
    add x9, x9, #8
    cmp x9, #CSC_SIZE
    b.lo 583b
    sub x28, x28, #1
    b 582b
585: add x27, x27, #1
    b 581b
59: stp x25, x26, [x22, #CP_SCOPES]
6:  add x23, x23, #1
    b 1b

7:  // Compute weights_configured and active flags
    ldr x9, [x22, #CP_WT_DEF]
    cmn x9, #1
    b.ne 71f
    ldr x9, [x22, #CP_NWT_TYPES]
    cbnz x9, 71f
    ldr x9, [x22, #CP_NWT_ISSUES]
    cbz x9, 72f
71: mov x9, #1
    str x9, [x22, #CP_WT_CFG]
72: ldr x9, [x22, #CP_NSTATUSES]
    cbnz x9, 73f
    ldr x9, [x22, #CP_NGROUPS]
    cbnz x9, 73f
    ldr x9, [x22, #CP_NADMISSION]
    cbnz x9, 73f
    ldr x9, [x22, #CP_NSCOPES]
    cbz x9, 8f
73: mov x9, #1
    str x9, [x22, #CP_ACTIVE]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- Post-Parse Validators (br load_for_beads_dir order: capacity -> required_fields -> class_transitions -> entry_routes)
// Each validator takes (x0 = POLICY *, x1 = emit_err [0 quiet, 1 emit]):
// Returns 0 ok, >0 emitted exit code (or 1 in quiet mode), NOT_MINE if unsure.

// p_cap_declared_has(x0 = STR *declared_low, x1 = n, x2 = raw_p, x3 = raw_n) -> 1 found, 0 not found
p_cap_declared_has:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x2
    mov x1, x3
    bl p_strip_sp_tab
    cbz x1, 8f
    mov x21, x0
    mov x22, x1
    mov x9, #0
1:  cmp x9, x20
    b.hs 8f
    str x9, [sp, #48]
    add x10, x19, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, x21
    mov x3, x22
    bl p_ascii_ci_eq
    cbnz x0, 7f
    ldr x9, [sp, #48]
    add x9, x9, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_val_cap_limit(x0 = soft i64, x1 = hard i64, x2 = path_p, x3 = path_n, x4 = req_thresh, x5 = PVEC *err_buf) -> 0 ok, 1 err
p_val_cap_limit:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // soft
    mov x20, x1                     // hard
    mov x21, x2                     // path_p
    mov x22, x3                     // path_n
    mov x23, x5                     // err_buf
    cbz x4, 1f
    cmn x19, #1
    b.ne 1f
    cmn x20, #1
    b.ne 1f
    mov x0, x23
    ADDR x1, p_ce_cap_pfx
    bl p_buf_push_c
    mov x0, x23
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_must_cfg
    bl p_buf_push_c
    mov x0, #1
    b 9f
1:  cbz x19, 15f
    cbnz x20, 2f
15: mov x0, x23
    ADDR x1, p_ce_cap_pfx
    bl p_buf_push_c
    mov x0, x23
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_gt_zero
    bl p_buf_push_c
    mov x0, #1
    b 9f
2:  cmn x19, #1
    b.eq 8f
    cmn x20, #1
    b.eq 8f
    cmp x19, x20
    b.le 8f
    mov x0, x23
    ADDR x1, p_ce_cap_pfx
    bl p_buf_push_c
    mov x0, x23
    mov x1, x21
    mov x2, x22
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_soft_gt1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x19
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_ce_soft_gt2
    bl p_buf_push_c
    mov x0, x23
    mov x1, x20
    bl p_buf_push_u64
    mov x0, x23
    mov w1, #')'
    bl p_buf_push_b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// p_val_cap_statuses(x0 = CAP_STAT *arr, x1 = n, x2 = STR *decl, x3 = ndecl, x4 = PVEC *err_buf) -> 0 ok, 1 err
p_val_cap_statuses:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // decl
    mov x22, x3                     // ndecl
    mov x23, x4                     // err_buf
    mov x24, #0                     // i
1:  cmp x24, x20
    b.hs 8f
    lsl x9, x24, #5
    add x25, x19, x9                // cur CAP_STAT*
    ldp x0, x1, [x25, #CS_NAME]
    bl p_strip_sp_tab
    cbnz x1, 2f
    mov x0, x23
    ADDR x1, p_ce_st_empty
    bl p_buf_push_c
    mov x0, #1
    b 9f
2:  mov x26, x0
    mov x27, x1
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [x25, #CS_NAME]
    bl p_cap_declared_has
    cbnz x0, 3f
    mov x0, x23
    ADDR x1, p_ce_undecl1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #CS_NAME]
    bl p_buf_push
    mov x0, x23
    mov w1, #'\''
    bl p_buf_push_b
    mov x0, #1
    b 9f
3:  // Duplicate check vs 0..i-1 (case-insensitive trimmed)
    mov x28, #0
31: cmp x28, x24
    b.hs 4f
    lsl x9, x28, #5
    add x10, x19, x9
    ldp x0, x1, [x10, #CS_NAME]
    bl p_strip_sp_tab
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbz x0, 32f
    mov x0, x23
    ADDR x1, p_ce_st_dup1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #CS_NAME]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    mov x0, #1
    b 9f
32: add x28, x28, #1
    b 31b
4:  // Build "statuses.<name>" and validate limit (require_threshold = 1)
    add x28, sp, #96                // tmp PVEC (32B)
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_lit_statuses_dot
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x25, #CS_NAME]
    bl p_buf_push
    ldp x0, x1, [x25, #CS_SOFT]
    ldp x2, x3, [x28, #PV_PTR]
    mov x4, #1
    mov x5, x23
    bl p_val_cap_limit
    cbnz x0, 9f
    add x24, x24, #1
    b 1b
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_val_cap_groups(x0 = CAP_GRP *arr, x1 = n, x2 = STR *decl, x3 = ndecl, x4 = PVEC *err_buf) -> 0 ok, 1 err
p_val_cap_groups:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // decl
    mov x22, x3                     // ndecl
    mov x23, x4                     // err_buf
    mov x24, #0                     // i
1:  cmp x24, x20
    b.hs 8f
    mov x9, #CG_SIZE
    madd x25, x24, x9, x19          // cur CAP_GRP*
    ldp x0, x1, [x25, #CG_NAME]
    bl p_strip_sp_tab
    cbnz x1, 2f
    mov x0, x23
    ADDR x1, p_ce_grp_empty
    bl p_buf_push_c
    mov x0, #1
    b 9f
2:  mov x26, x0
    mov x27, x1
    // Dup group name check vs 0..i-1
    mov x28, #0
21: cmp x28, x24
    b.hs 3f
    mov x9, #CG_SIZE
    madd x10, x28, x9, x19
    ldp x0, x1, [x10, #CG_NAME]
    bl p_strip_sp_tab
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbz x0, 22f
    mov x0, x23
    ADDR x1, p_ce_grp_dup1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #CG_NAME]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    mov x0, #1
    b 9f
22: add x28, x28, #1
    b 21b
3:  ldr x26, [x25, #CG_NSTATUSES]
    cbnz x26, 35f
    mov x0, x23
    ADDR x1, p_ce_grp_pfx
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #CG_NAME]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_grp_need_st
    bl p_buf_push_c
    mov x0, #1
    b 9f
35: // Check each status in group is declared & unique
    ldr x27, [x25, #CG_STATUSES]
    mov x28, #0                     // si
36: cmp x28, x26
    b.hs 4f
    add x9, x27, x28, lsl #4
    ldp x2, x3, [x9]
    mov x0, x21
    mov x1, x22
    bl p_cap_declared_has
    cbnz x0, 37f
    mov x0, x23
    ADDR x1, p_ce_undecl1
    bl p_buf_push_c
    mov x0, x23
    add x9, x27, x28, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    mov x0, x23
    mov w1, #'\''
    bl p_buf_push_b
    mov x0, #1
    b 9f
37: // Check duplicate within group 0..si-1
    str x28, [sp, #128]
    add x9, x27, x28, lsl #4
    ldp x0, x1, [x9]
    bl p_strip_sp_tab
    stp x0, x1, [sp, #136]
    mov x9, #0
38: ldr x10, [sp, #128]
    cmp x9, x10
    b.hs 39f
    str x9, [sp, #152]
    add x11, x27, x9, lsl #4
    ldp x0, x1, [x11]
    bl p_strip_sp_tab
    ldp x2, x3, [sp, #136]
    bl p_ascii_ci_eq
    cbz x0, 381f
    mov x0, x23
    ADDR x1, p_ce_grp_pfx
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #CG_NAME]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ce_grp_rep
    bl p_buf_push_c
    mov x0, x23
    ldr x10, [sp, #128]
    add x11, x27, x10, lsl #4
    ldp x1, x2, [x11]
    bl p_buf_push
    mov x0, x23
    mov w1, #'\''
    bl p_buf_push_b
    mov x0, #1
    b 9f
381: ldr x9, [sp, #152]
    add x9, x9, #1
    b 38b
39: add x28, x28, #1
    b 36b
4:  // Validate group limit (require_threshold = 0)
    add x28, sp, #96
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_lit_groups_dot
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x25, #CG_NAME]
    bl p_buf_push
    ldp x0, x1, [x25, #CG_SOFT]
    ldp x2, x3, [x28, #PV_PTR]
    mov x4, #0
    mov x5, x23
    bl p_val_cap_limit
    cbnz x0, 9f
    add x24, x24, #1
    b 1b
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// p_is_valid_scope_kind(x0 = p, x1 = n) -> 1 valid, 0 invalid
p_is_valid_scope_kind:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, p_lit_repository
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_actor
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_assignee
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_harness
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_session
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_subtree
    bl p_memeq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_validate_workflow_capacity(x0 = POLICY *, x1 = emit) -> 0 ok, >0 err
p_validate_workflow_capacity:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = err_buf PVEC
    // [sp, #128..159] = tmp_buf PVEC
    // [sp, #160..175] = declared STRs (ptr, cnt)
    // [sp, #176..183] = emit
    // [sp, #184..223] = scratch
    mov x19, x0                     // pol
    str x1, [sp, #176]              // emit
    ldr x20, [x19, #POL_CAP]
    cbz x20, .pvc_ok
    add x21, sp, #96                // err_buf
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]

    // 1. weights_configured requires weighted
    ldr x9, [x20, #CP_WT_CFG]
    cbz x9, 1f
    ldp x0, x1, [x20, #CP_MODE]
    ADDR x2, p_lit_weighted
    bl p_memeq_c
    cbnz x0, 1f
    mov x0, x21
    ADDR x1, p_ce_wt_req
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x20, #CP_MODE]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_wt_req2
    bl p_buf_push_c
    b .pvc_err

1:  // 2. weight_types: non-empty & unique ci
    ldp x22, x23, [x20, #CP_WT_TYPES]
    mov x24, #0
11: cmp x24, x23
    b.hs 2f
    mov x9, #CKV_SIZE
    madd x25, x24, x9, x22
    ldp x0, x1, [x25, #CKV_KEY]
    bl p_strip_sp_tab
    cbnz x1, 12f
    mov x0, x21
    ADDR x1, p_ce_wt_type_empty
    bl p_buf_push_c
    b .pvc_err
12: mov x26, x0
    mov x27, x1
    mov x28, #0
13: cmp x28, x24
    b.hs 14f
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x22
    ldp x0, x1, [x10, #CKV_KEY]
    bl p_strip_sp_tab
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbz x0, 131f
    mov x0, x21
    ADDR x1, p_ce_wt_type_dup
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    b .pvc_err
131: add x28, x28, #1
    b 13b
14: add x24, x24, #1
    b 11b

2:  // 3. weight_issues: non-empty
    ldp x22, x23, [x20, #CP_WT_ISSUES]
    mov x24, #0
21: cmp x24, x23
    b.hs 3f
    mov x9, #CKV_SIZE
    madd x25, x24, x9, x22
    ldp x0, x1, [x25, #CKV_KEY]
    bl p_strip_sp_tab
    cbnz x1, 22f
    mov x0, x21
    ADDR x1, p_ce_wt_iss_empty
    bl p_buf_push_c
    b .pvc_err
22: add x24, x24, #1
    b 21b

3:  // 4. exemption_providers: non-empty & unique ci
    ldp x22, x23, [x20, #CP_EX_PROVS]
    mov x24, #0
31: cmp x24, x23
    b.hs 4f
    add x25, x22, x24, lsl #4
    ldp x0, x1, [x25]
    bl p_strip_sp_tab
    cbnz x1, 32f
    mov x0, x21
    ADDR x1, p_ce_prov_empty
    bl p_buf_push_c
    b .pvc_err
32: mov x26, x0
    mov x27, x1
    mov x28, #0
33: cmp x28, x24
    b.hs 34f
    add x10, x22, x28, lsl #4
    ldp x0, x1, [x10]
    bl p_strip_sp_tab
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbz x0, 331f
    mov x0, x21
    ADDR x1, p_ce_prov_dup
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    b .pvc_err
331: add x28, x28, #1
    b 33b
34: add x24, x24, #1
    b 31b

4:  // 5. exemption_max_ttl == 0
    ldr x9, [x20, #CP_EX_MAX_TTL]
    cbnz x9, 5f
    mov x0, x21
    ADDR x1, p_ce_ttl_zero
    bl p_buf_push_c
    b .pvc_err

5:  // 6. If !active -> done
    ldr x9, [x20, #CP_ACTIVE]
    cbz x9, .pvc_ok
    // workflow.statuses must be non-empty and unique ci
    ldp x22, x23, [x19, #POL_STATUSES]
    cbnz x23, 51f
    mov x0, x21
    ADDR x1, p_ce_need_wf_st
    bl p_buf_push_c
    b .pvc_err
51: // Build declared list of trimmed lowercased wf_statuses; verify none empty & none dup
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // decl STR*
    stp x24, x23, [sp, #160]
    mov x25, #0                     // i
52: cmp x25, x23
    b.hs 55f
    add x9, x22, x25, lsl #4
    ldp x0, x1, [x9]
    bl p_strip_sp_tab
    cbz x1, 54f
    mov x26, x0
    mov x27, x1
    mov x28, #0
53: cmp x28, x25
    b.hs 535f
    add x9, x24, x28, lsl #4
    ldp x0, x1, [x9]
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbnz x0, 54f
    add x28, x28, #1
    b 53b
535: add x9, x24, x25, lsl #4
    stp x26, x27, [x9]
    add x25, x25, #1
    b 52b
54: mov x0, x21
    ADDR x1, p_ce_wf_st_uniq
    bl p_buf_push_c
    b .pvc_err

55: // 7. Validate repo statuses & repo groups
    ldp x0, x1, [x20, #CP_STATUSES]
    ldp x2, x3, [sp, #160]
    mov x4, x21
    bl p_val_cap_statuses
    cbnz x0, .pvc_err
    ldp x0, x1, [x20, #CP_GROUPS]
    ldp x2, x3, [sp, #160]
    mov x4, x21
    bl p_val_cap_groups
    cbnz x0, .pvc_err

    // 8. Validate admission rules
    ldp x22, x23, [x20, #CP_ADMISSION]
    mov x24, #0                     // ai
6:  cmp x24, x23
    b.hs 7f
    mov x9, #CA_SIZE
    madd x25, x24, x9, x22          // rule CAP_ADM*
    ldp x0, x1, [x25, #CA_NAME]
    bl p_strip_sp_tab
    cbnz x1, 61f
    mov x0, x21
    ADDR x1, p_ce_adm_empty
    bl p_buf_push_c
    b .pvc_err
61: mov x26, x0
    mov x27, x1
    mov x28, #0
611: cmp x28, x24
    b.hs 62f
    mov x9, #CA_SIZE
    madd x10, x28, x9, x22
    ldp x0, x1, [x10, #CA_NAME]
    bl p_strip_sp_tab
    mov x2, x26
    mov x3, x27
    bl p_ascii_ci_eq
    cbz x0, 612f
    mov x0, x21
    ADDR x1, p_ce_adm_dup1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    b .pvc_err
612: add x28, x28, #1
    b 611b
62: ldr x9, [x25, #CA_NFROM]
    cbz x9, 621f
    ldr x9, [x25, #CA_NTO]
    cbnz x9, 63f
621: mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_ft
    bl p_buf_push_c
    b .pvc_err
63: // Check from, to, req_statuses declared
    ldp x26, x27, [x25, #CA_FROM]
    mov x28, #0
631: cmp x28, x27
    b.hs 633f
    ldp x0, x1, [sp, #160]
    add x9, x26, x28, lsl #4
    ldp x2, x3, [x9]
    bl p_cap_declared_has
    cbnz x0, 632f
    mov x0, x21
    ADDR x1, p_ce_undecl1
    bl p_buf_push_c
    mov x0, x21
    add x9, x26, x28, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
632: add x28, x28, #1
    b 631b
633: ldp x26, x27, [x25, #CA_TO]
    mov x28, #0
634: cmp x28, x27
    b.hs 636f
    ldp x0, x1, [sp, #160]
    add x9, x26, x28, lsl #4
    ldp x2, x3, [x9]
    bl p_cap_declared_has
    cbnz x0, 635f
    mov x0, x21
    ADDR x1, p_ce_undecl1
    bl p_buf_push_c
    mov x0, x21
    add x9, x26, x28, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
635: add x28, x28, #1
    b 634b
636: ldp x26, x27, [x25, #CA_RST]
    mov x28, #0
637: cmp x28, x27
    b.hs 64f
    ldp x0, x1, [sp, #160]
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    ldp x2, x3, [x10, #CKV_KEY]
    bl p_cap_declared_has
    cbnz x0, 638f
    mov x0, x21
    ADDR x1, p_ce_undecl1
    bl p_buf_push_c
    mov x0, x21
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
638: add x28, x28, #1
    b 637b
64: // Must inspect >= 1 status or group
    ldr x9, [x25, #CA_NRST]
    cbnz x9, 65f
    ldr x9, [x25, #CA_NRGR]
    cbnz x9, 65f
    mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_insp
    bl p_buf_push_c
    b .pvc_err
65: // req_statuses unique ci & > 0
    ldp x26, x27, [x25, #CA_RST]
    mov x28, #0
651: cmp x28, x27
    b.hs 66f
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    str x10, [sp, #184]
    ldp x0, x1, [x10, #CKV_KEY]
    bl p_strip_sp_tab
    stp x0, x1, [sp, #192]
    mov x9, #0
652: cmp x9, x28
    b.hs 654f
    str x9, [sp, #208]
    mov x11, #CKV_SIZE
    madd x12, x9, x11, x26
    ldp x0, x1, [x12, #CKV_KEY]
    bl p_strip_sp_tab
    ldp x2, x3, [sp, #192]
    bl p_ascii_ci_eq
    cbz x0, 653f
    mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_rep_st
    bl p_buf_push_c
    mov x0, x21
    ldr x10, [sp, #184]
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_ci_end
    bl p_buf_push_c
    b .pvc_err
653: ldr x9, [sp, #208]
    add x9, x9, #1
    b 652b
654: ldr x10, [sp, #184]
    ldr x11, [x10, #CKV_VAL]
    cbnz x11, 655f
    mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_zero_st
    bl p_buf_push_c
    mov x0, x21
    ldr x10, [sp, #184]
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
655: add x28, x28, #1
    b 651b
66: // req_groups unique ci, declared in cap.groups, & > 0
    ldp x26, x27, [x25, #CA_RGR]
    mov x28, #0
661: cmp x28, x27
    b.hs 67f
    mov x9, #CKV_SIZE
    madd x10, x28, x9, x26
    str x10, [sp, #184]
    ldp x0, x1, [x10, #CKV_KEY]
    bl p_strip_sp_tab
    stp x0, x1, [sp, #192]
    mov x9, #0
662: cmp x9, x28
    b.hs 664f
    str x9, [sp, #208]
    mov x11, #CKV_SIZE
    madd x12, x9, x11, x26
    ldp x0, x1, [x12, #CKV_KEY]
    bl p_strip_sp_tab
    ldp x2, x3, [sp, #192]
    bl p_ascii_ci_eq
    cbz x0, 663f
    mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_rep_gr
    bl p_buf_push_c
    mov x0, x21
    ldr x10, [sp, #184]
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_ci_end
    bl p_buf_push_c
    b .pvc_err
663: ldr x9, [sp, #208]
    add x9, x9, #1
    b 662b
664: // Must exist in cap.groups
    ldp x9, x11, [x20, #CP_GROUPS]
    str x9, [sp, #208]
    str x11, [sp, #216]
    mov x9, #0
665: ldr x11, [sp, #216]
    cmp x9, x11
    b.hs 666f
    str x9, [sp, #128]
    ldr x12, [sp, #208]
    mov x13, #CG_SIZE
    madd x14, x9, x13, x12
    ldp x0, x1, [x14, #CG_NAME]
    bl p_strip_sp_tab
    ldp x2, x3, [sp, #192]
    bl p_ascii_ci_eq
    cbnz x0, 667f
    ldr x9, [sp, #128]
    add x9, x9, #1
    b 665b
666: mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_und_gr
    bl p_buf_push_c
    mov x0, x21
    ldr x10, [sp, #184]
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
667: ldr x10, [sp, #184]
    ldr x11, [x10, #CKV_VAL]
    cbnz x11, 668f
    mov x0, x21
    ADDR x1, p_ce_adm_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_adm_zero_gr
    bl p_buf_push_c
    mov x0, x21
    ldr x10, [sp, #184]
    ldp x1, x2, [x10, #CKV_KEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    b .pvc_err
668: add x28, x28, #1
    b 661b
67: add x24, x24, #1
    b 6b

7:  // 9. Validate scopes
    ldp x22, x23, [x20, #CP_SCOPES]
    mov x24, #0                     // sci
71: cmp x24, x23
    b.hs .pvc_ok
    lsl x9, x24, #6
    add x25, x22, x9                // CAP_SCOPE*
    ldp x0, x1, [x25, #CSC_KIND]
    bl p_is_valid_scope_kind
    cbnz x0, 72f
    mov x0, x21
    ADDR x1, p_ce_sc_bad1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CSC_RAW]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_sc_bad2
    bl p_buf_push_c
    b .pvc_err
72: // Duplicate scope kind vs 0..sci-1
    mov x26, #0
721: cmp x26, x24
    b.hs 73f
    lsl x9, x26, #6
    add x10, x22, x9
    ldp x0, x1, [x10, #CSC_KIND]
    ldp x2, x3, [x25, #CSC_KIND]
    bl p_memeq
    cbz x0, 722f
    mov x0, x21
    ADDR x1, p_ce_sc_bad1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CSC_RAW]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_dup_ci_end
    bl p_buf_push_c
    b .pvc_err
722: add x26, x26, #1
    b 721b
73: // At least one status or group limit
    ldr x9, [x25, #CSC_NST]
    cbnz x9, 74f
    ldr x9, [x25, #CSC_NGR]
    cbnz x9, 74f
    mov x0, x21
    ADDR x1, p_ce_sc_bad1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CSC_RAW]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_sc_empty
    bl p_buf_push_c
    b .pvc_err
74: // Validate scope statuses & groups (prefixing "scope '<raw>': " on error!)
    add x26, sp, #128               // tmp_buf
    stp xzr, xzr, [x26]
    str xzr, [x26, #16]
    ldp x0, x1, [x25, #CSC_ST]
    ldp x2, x3, [sp, #160]
    mov x4, x26
    bl p_val_cap_statuses
    cbnz x0, 75f
    ldp x0, x1, [x25, #CSC_GR]
    ldp x2, x3, [sp, #160]
    mov x4, x26
    bl p_val_cap_groups
    cbz x0, 76f
75: mov x0, x21
    ADDR x1, p_ce_sc_pfx
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x25, #CSC_RAW]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_ce_sc_sep
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x26, #PV_PTR]
    bl p_buf_push
    b .pvc_err
76: add x24, x24, #1
    b 71b

.pvc_ok:
    mov x0, #0
    b .pvc_ret
.pvc_err:
    ldr x9, [sp, #176]
    cbz x9, .pvc_quiet_err
    ADDR x0, p_fld_wf_cap
    mov x1, x21
    bl p_err_val
    b .pvc_ret
.pvc_quiet_err:
    mov x0, #1
.pvc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// p_push_allowed_list(x0 = PVEC *buf, x1 = POLICY *pol): appends pol->statuses joined by ", "
p_push_allowed_list:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1, #POL_STATUSES]
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    mov x0, x19
    ADDR x1, p_lit_comma_sp
    bl p_buf_push_c
2:  mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    add x22, x22, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_validate_required_fields(x0 = POLICY *, x1 = emit) -> 0 ok, >0 err, NOT_MINE unsure
p_validate_required_fields:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pol
    mov x20, x1                     // emit
    ldp x21, x22, [x19, #POL_FRULES]
    cbz x22, .pvrf_ok
    add x23, sp, #96                // err_buf PVEC (32B)
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    // enforced = strict && nstatuses > 0
    ldr x24, [x19, #POL_STRICT]
    cbz x24, 0f
    ldr x9, [x19, #POL_NSTATUSES]
    cmp x9, #0
    cset x24, ne
0:  mov x25, #0                     // i
1:  cmp x25, x22
    b.hs .pvrf_ok
    lsl x9, x25, #6
    add x26, x21, x9                // POL_FRULE*
    // Reject non-printable-ASCII raw key (except '\t') as NOT_MINE (br trims in Unicode)
    ldp x27, x28, [x26, #PF_RAW]
    mov x9, #0
11: cmp x9, x28
    b.hs 12f
    ldrb w10, [x27, x9]
    cmp w10, #9
    b.eq 111f
    cmp w10, #32
    b.lo .pvrf_nm
    cmp w10, #127
    b.hs .pvrf_nm
111: add x9, x9, #1
    b 11b
12: mov x0, x27
    mov x1, x28
    bl p_strip_sp_tab
    mov x27, x0                     // shown_p
    mov x28, x1                     // shown_n
    cbnz x28, 2f
    mov x0, x23
    ADDR x1, p_re_empty_key
    bl p_buf_push_c
    b .pvrf_err
2:  ldr x9, [x26, #PF_NFIELDS]
    cbnz x9, 3f
    mov x0, x23
    ADDR x1, p_re_rule_pfx
    bl p_buf_push_c
    mov x0, x23
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_re_need_fld
    bl p_buf_push_c
    b .pvrf_err
3:  // Count "->" occurrences in shown
    mov x9, #0                      // arrows
    mov x10, #0                     // j
31: add x11, x10, #1
    cmp x11, x28
    b.hs 32f
    ldrb w12, [x27, x10]
    cmp w12, #'-'
    b.ne 311f
    ldrb w12, [x27, x11]
    cmp w12, #'>'
    b.ne 311f
    add x9, x9, #1
311: add x10, x10, #1
    b 31b
32: cmp x9, #1
    b.ls 4f
    mov x0, x23
    ADDR x1, p_re_malf1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_re_malf_two
    bl p_buf_push_c
    b .pvrf_err
4:  cbz x9, 5f
    // Has 1 arrow: both from and to must be non-empty
    ldr x10, [x26, #PF_FROM + 8]
    cbz x10, 41f
    ldr x10, [x26, #PF_TO + 8]
    cbnz x10, 42f
41: mov x0, x23
    ADDR x1, p_re_malf1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_re_malf_one
    bl p_buf_push_c
    b .pvrf_err
42: cbz x24, 6f
    mov x0, x19
    ldp x1, x2, [x26, #PF_FROM]
    bl SYM(policy_status_declared)
    cbz x0, 43f
    mov x0, x19
    ldp x1, x2, [x26, #PF_TO]
    bl SYM(policy_status_declared)
    cbnz x0, 6f
43: mov x0, x23
    ADDR x1, p_re_trans_out1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_re_trans_out2
    bl p_buf_push_c
    mov x0, x23
    mov x1, x19
    bl p_push_allowed_list
    b .pvrf_err
5:  // Bare target status
    cbz x24, 6f
    mov x0, x19
    mov x1, x27
    mov x2, x28
    bl SYM(policy_status_declared)
    cbnz x0, 6f
    mov x0, x23
    ADDR x1, p_re_targ_out1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_re_targ_out2
    bl p_buf_push_c
    mov x0, x23
    mov x1, x19
    bl p_push_allowed_list
    b .pvrf_err
6:  add x25, x25, #1
    b 1b

.pvrf_ok:
    mov x0, #0
    b .pvrf_ret
.pvrf_nm:
    mov x0, #NOT_MINE
    b .pvrf_ret
.pvrf_err:
    cbz x20, .pvrf_q
    ADDR x0, p_fld_wf_req
    mov x1, x23
    bl p_err_val
    b .pvrf_ret
.pvrf_q:
    mov x0, #1
.pvrf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_validate_class_transitions(x0 = POLICY *, x1 = emit) -> 0 ok, >0 err (S100.5)
p_validate_class_transitions:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pol
    mov x20, x1                     // emit
    ldp x21, x22, [x19, #POL_CTRANS]
    cbz x22, .pvct_ok
    add x23, sp, #96                // err_buf
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    ldr x9, [x19, #POL_NTRANS]
    cbnz x9, 0f
    mov x0, x23
    ADDR x1, p_ct_nograph
    bl p_buf_push_c
    b .pvct_err
0:  mov x24, #0                     // idx
1:  cmp x24, x22
    b.hs .pvct_ok
    mov x9, #PC_SIZE
    madd x25, x24, x9, x21          // POL_CEDGE*
    // Check issue_type, from, to are literal names (no_wild=1)
    ldp x0, x1, [x25, #PC_TYPE]
    mov x2, #1
    bl p_is_literal_name
    cbnz x0, 11f
    ADDR x26, p_lit_issue_type
    b 15f
11: ldp x0, x1, [x25, #PC_FROM]
    mov x2, #1
    bl p_is_literal_name
    cbnz x0, 12f
    ADDR x26, p_lit_from
    b 15f
12: ldp x0, x1, [x25, #PC_TO]
    mov x2, #1
    bl p_is_literal_name
    cbnz x0, 2f
    ADDR x26, p_lit_to
15: mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    mov w1, #' '
    bl p_buf_push_b
    mov x0, x23
    mov x1, x26
    bl p_buf_push_c
    mov x0, x23
    ADDR x1, p_ct_lit_err
    bl p_buf_push_c
    b .pvct_err

2:  // Reserved source: "initial" or "any" (ASCII ci)
    ldp x0, x1, [x25, #PC_FROM]
    ADDR x2, p_lit_initial
    bl p_ascii_ci_eq_c
    cbnz x0, 21f
    ldp x0, x1, [x25, #PC_FROM]
    ADDR x2, p_lit_any
    bl p_ascii_ci_eq_c
    cbz x0, 3f
21: mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_ct_res1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #PC_FROM]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_res2
    bl p_buf_push_c
    b .pvct_err

3:  // Under strict && statuses > 0: both from & to must be declared
    ldr x9, [x19, #POL_STRICT]
    cbz x9, 4f
    ldr x9, [x19, #POL_NSTATUSES]
    cbz x9, 4f
    mov x0, x19
    ldp x1, x2, [x25, #PC_FROM]
    bl SYM(policy_status_declared)
    cbnz x0, 31f
    ldp x26, x27, [x25, #PC_FROM]
    b 32f
31: mov x0, x19
    ldp x1, x2, [x25, #PC_TO]
    bl SYM(policy_status_declared)
    cbnz x0, 4f
    ldp x26, x27, [x25, #PC_TO]
32: mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_ct_und1
    bl p_buf_push_c
    mov x0, x23
    mov x1, x26
    mov x2, x27
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_und2
    bl p_buf_push_c
    b .pvct_err

4:  // Duplicate (issue_type, from, to) Unicode ci vs 0..idx-1
    mov x26, #0
41: cmp x26, x24
    b.hs 5f
    mov x9, #PC_SIZE
    madd x27, x26, x9, x21
    ldp x0, x1, [x27, #PC_TYPE]
    ldp x2, x3, [x25, #PC_TYPE]
    bl p_uni_ci_eq
    cbz x0, 42f
    ldp x0, x1, [x27, #PC_FROM]
    ldp x2, x3, [x25, #PC_FROM]
    bl p_uni_ci_eq
    cbz x0, 42f
    ldp x0, x1, [x27, #PC_TO]
    ldp x2, x3, [x25, #PC_TO]
    bl p_uni_ci_eq
    cbz x0, 42f
    mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_ct_dup1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #PC_TYPE]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_dup2
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #PC_FROM]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_dup3
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #PC_TO]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_dup4
    bl p_buf_push_c
    b .pvct_err
42: add x26, x26, #1
    b 41b
5:  add x24, x24, #1
    b 1b

.pvct_ok:
    mov x0, #0
    b .pvct_ret
.pvct_err:
    cbz x20, .pvct_q
    ADDR x0, p_fld_wf_ct
    mov x1, x23
    bl p_err_val
    b .pvct_ret
.pvct_q:
    mov x0, #1
.pvct_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_trans_has_key(x0 = POLICY *, x1 = key_p, x2 = key_n) -> x0 = POL_EDGE* or 0 (Unicode ci)
p_trans_has_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #POL_TRANS]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    lsl x9, x23, #5
    add x24, x19, x9
    ldp x0, x1, [x24, #PE_FROM]
    mov x2, x21
    mov x3, x22
    bl p_uni_ci_eq
    cbnz x0, 7f
    add x23, x23, #1
    b 1b
7:  mov x0, x24
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_validate_entry_routes(x0 = POLICY *, x1 = emit) -> 0 ok, >0 err (S100.6)
p_validate_entry_routes:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pol
    mov x20, x1                     // emit
    ldp x21, x22, [x19, #POL_EROUTES]
    cbz x22, .pver_ok
    add x23, sp, #96                // err_buf
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    // Requires strict && transitions.len > 0 && transitions["initial"] present (even if empty? Wait: targets_of("initial").is_some() -> wait: check targets_of!)
    ldr x9, [x19, #POL_STRICT]
    cbz x9, 01f
    ldr x9, [x19, #POL_NTRANS]
    cbz x9, 01f
    mov x0, x19
    ADDR x1, p_lit_initial
    mov x2, #7
    bl p_trans_has_key
    cbnz x0, 0f
01: mov x0, x23
    ADDR x1, p_er_need_init
    bl p_buf_push_c
    b .pver_err
0:  mov x24, #0                     // idx
1:  cmp x24, x22
    b.hs .pver_ok
    lsl x9, x24, #5
    add x25, x21, x9                // POL_EROUTE*
    ldp x0, x1, [x25, #PR_LABEL]
    mov x2, #0                      // no_wild = 0
    bl p_is_literal_name
    cbnz x0, 11f
    ADDR x26, p_lit_label
    b 15f
11: ldp x0, x1, [x25, #PR_TO]
    mov x2, #0
    bl p_is_literal_name
    cbnz x0, 2f
    ADDR x26, p_lit_to
15: mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    mov w1, #' '
    bl p_buf_push_b
    mov x0, x23
    mov x1, x26
    bl p_buf_push_c
    mov x0, x23
    ADDR x1, p_er_lit_err
    bl p_buf_push_c
    b .pver_err
2:  ldr x9, [x19, #POL_STRICT]
    cbz x9, 3f
    ldr x9, [x19, #POL_NSTATUSES]
    cbz x9, 3f
    mov x0, x19
    ldp x1, x2, [x25, #PR_TO]
    bl SYM(policy_status_declared)
    cbnz x0, 3f
    mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_er_und1
    bl p_buf_push_c
    mov x0, x23
    ldp x1, x2, [x25, #PR_TO]
    bl p_buf_push
    mov x0, x23
    ADDR x1, p_ct_und2
    bl p_buf_push_c
    b .pver_err
3:  mov x26, #0
31: cmp x26, x24
    b.hs 4f
    lsl x9, x26, #5
    add x27, x21, x9
    ldp x0, x1, [x27, #PR_LABEL]
    ldp x2, x3, [x25, #PR_LABEL]
    bl p_uni_ci_eq
    cbz x0, 32f
    ldp x0, x1, [x27, #PR_TO]
    ldp x2, x3, [x25, #PR_TO]
    bl p_uni_ci_eq
    cbz x0, 32f
    mov x0, x23
    ADDR x1, p_lit_rule_sp
    bl p_buf_push_c
    mov x0, x23
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x23
    ADDR x1, p_er_dup
    bl p_buf_push_c
    b .pvc_err_skip
.pvc_err_skip:
    b .pver_err
32: add x26, x26, #1
    b 31b
4:  add x24, x24, #1
    b 1b

.pver_ok:
    mov x0, #0
    b .pver_ret
.pver_err:
    cbz x20, .pver_q
    ADDR x0, p_fld_wf_er
    mov x1, x23
    bl p_err_val
    b .pver_ret
.pver_q:
    mov x0, #1
.pver_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- Top-level Policy AST Population (p_parse_policy_ast)

// p_parse_close_policy(x0 = YAML_NODE *cp_node, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_close_policy:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_req_cr
    bl p_memeq_c
    cbz x0, 2f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
11: cmp x26, x25
    b.hs 7f
    lsl x9, x26, #6
    add x27, x24, x9
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbz x0, 12f
    add x0, x27, #YE_VAL
    add x1, x19, #POL_REQ_CLOSE_RSN
    bl p_yaml_bool_opt
    cbz x0, 9f
    b 14f
12: ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_min_length
    bl p_memeq_c
    cbz x0, 13f
    add x9, x27, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 14f
    cmp x10, #YAML_SCALAR
    b.ne 9f
    ldr x11, [x9, #YN_FLAGS]
    cbnz x11, 9f
    ldp x0, x1, [x9, #YN_DATA]
    add x2, x19, #POL_MIN_CLOSE_LEN
    bl p_yaml_u64
    cbz x0, 9f
    b 14f
13: ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_regex
    bl p_memeq_c
    cbz x0, 14f
    add x9, x27, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.ne 131f
    str xzr, [x19, #POL_HAS_CLOSE_RE]
    b 14f
131: cmp x10, #YAML_SCALAR
    b.ne 9f
    mov x11, #1
    str x11, [x19, #POL_HAS_CLOSE_RE]
14: add x26, x26, #1
    b 11b

2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_req_ac
    bl p_memeq_c
    cbz x0, 3f
    add x28, x19, #POL_REQ_ACCEPT
    b 25f
3:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_forbid_self
    bl p_memeq_c
    cbz x0, 4f
    add x28, x19, #POL_FORBID_SELF
    b 25f
4:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_forbid_def
    bl p_memeq_c
    cbz x0, 5f
    add x28, x19, #POL_FORBID_DEF
25: // Toggle gate { enabled: bool }
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
26: cmp x26, x25
    b.hs 7f
    lsl x9, x26, #6
    add x27, x24, x9
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbz x0, 27f
    add x0, x27, #YE_VAL
    mov x1, x28
    bl p_yaml_bool_opt
    cbz x0, 9f
27: add x26, x26, #1
    b 26b

5:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_req_trefs
    bl p_memeq_c
    cbz x0, 6f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
51: cmp x26, x25
    b.hs 7f
    lsl x9, x26, #6
    add x27, x24, x9
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_enabled
    bl p_memeq_c
    cbz x0, 52f
    add x0, x27, #YE_VAL
    add x1, x19, #POL_REQ_TYPED_REFS
    bl p_yaml_bool_opt
    cbz x0, 9f
    b 53f
52: ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_req_kinds
    bl p_memeq_c
    cbz x0, 53f
    add x0, x27, #YE_VAL
    add x1, x19, #POL_REF_KINDS
    add x2, x19, #POL_NREF_KINDS
    bl p_yaml_str_list
    cbz x0, 9f
53: add x26, x26, #1
    b 51b

6:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_attribution
    bl p_memeq_c
    cbz x0, 7f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_MAP
    b.ne 7f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
61: cmp x26, x25
    b.hs 7f
    lsl x9, x26, #6
    add x27, x24, x9
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_tier
    bl p_memeq_c
    cbz x0, 62f
    add x9, x27, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SCALAR
    b.ne 62f
    ldp x0, x1, [x9, #YN_DATA]
    ADDR x2, p_lit_capture
    bl p_memeq_c
    str x0, [x19, #POL_IS_CAPTURING]
62: add x26, x26, #1
    b 61b

7:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// p_parse_workflow(x0 = YAML_NODE *wf_node, x1 = POLICY *pol) -> 1 ok, 0 err
p_parse_workflow:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_NULL
    b.eq 8f
    cmp x9, #YAML_MAP
    b.ne 9f
    ldp x20, x21, [x0, #YN_DATA]
    mov x22, #0
    mov x28, #0                     // seen-fields bitmask (for struct duplicate field rejection)
1:  cmp x22, x21
    b.hs 8f
    lsl x9, x22, #6
    add x23, x20, x9
    // Reject non-string struct field key (e.g. `workflow:\n  1: x`)? Actually serde_norway ignores unknown fields or rejects non-ident; only reject known duplicates!
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_strict
    bl p_memeq_c
    cbz x0, 2f
    tbnz x28, #0, 9f
    orr x28, x28, #1
    add x0, x23, #YE_VAL
    add x1, x19, #POL_STRICT
    bl p_yaml_bool_opt
    cbz x0, 9f
    b 7f
2:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_statuses
    bl p_memeq_c
    cbz x0, 3f
    tbnz x28, #1, 9f
    orr x28, x28, #2
    add x0, x23, #YE_VAL
    add x1, x19, #POL_STATUSES
    add x2, x19, #POL_NSTATUSES
    bl p_yaml_str_list
    cbz x0, 9f
    b 7f
3:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_gates
    bl p_memeq_c
    cbz x0, 4f
    tbnz x28, #2, 9f
    orr x28, x28, #4
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    mov x0, x9
    mov x1, x19
    bl p_parse_workflow_gates
    cbz x0, 9f
    b 7f
4:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_capacity
    bl p_memeq_c
    cbz x0, 5f
    tbnz x28, #3, 9f
    orr x28, x28, #8
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    mov x0, x9
    mov x1, x19
    bl p_parse_workflow_capacity
    cbz x0, 9f
    b 7f
5:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_req_fields
    bl p_memeq_c
    cbz x0, 51f
    tbnz x28, #4, 9f
    orr x28, x28, #16
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    mov x0, x9
    mov x1, x19
    bl p_parse_required_fields
    cbz x0, 9f
    b 7f
51: ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_transitions
    bl p_memeq_c
    cbz x0, 52f
    tbnz x28, #5, 9f
    orr x28, x28, #32
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    mov x0, x9
    mov x1, x19
    bl p_parse_transitions
    cbz x0, 9f
    b 7f
52: ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_class_trans
    bl p_memeq_c
    cbz x0, 53f
    tbnz x28, #6, 9f
    orr x28, x28, #64
    add x0, x23, #YE_VAL
    mov x1, x19
    bl p_parse_class_trans
    cbz x0, 9f
    b 7f
53: ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_entry_routes
    bl p_memeq_c
    cbz x0, 6f
    tbnz x28, #7, 9f
    orr x28, x28, #128
    add x0, x23, #YE_VAL
    mov x1, x19
    bl p_parse_entry_routes
    cbz x0, 9f
    b 7f
6:  ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_status_groups
    bl p_memeq_c
    cbz x0, 7f
    tbnz x28, #8, 9f
    orr x28, x28, #256
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 7f
    cmp x10, #YAML_MAP
    b.ne 9f
    ldp x24, x25, [x9, #YN_DATA]
    mov x26, #0
61: cmp x26, x25
    b.hs 7f
    lsl x9, x26, #6
    add x27, x24, x9
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_ready
    bl p_memeq_c
    cbz x0, 62f
    add x0, x27, #YE_VAL
    add x1, x19, #POL_READY_GRP
    add x2, x19, #POL_NREADY_GRP
    bl p_yaml_str_list
    cbz x0, 9f
    b 63f
62: // Other status_groups keys still must be string lists!
    add x0, x27, #YE_VAL
    add x1, sp, #96
    add x2, sp, #104
    bl p_yaml_str_list
    cbz x0, 9f
63: add x26, x26, #1
    b 61b
7:  add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// p_new_empty_policy() -> POLICY* (arena-allocated with defaults: allow_bypass=1, min_close_reason_len=20)
p_new_empty_policy:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x0, #POL_SIZE
    bl SYM(arena_alloc)
    mov x9, #1
    str x9, [x0, #POL_ALLOW_BYPASS]
    mov x9, #20
    str x9, [x0, #POL_MIN_CLOSE_LEN]
    ldp x29, x30, [sp], #32
    ret

// ---- Serde Line/Col Policy Error Diagnostics (doctordb.rt + setup.rt S101.9/S101.10)

// p_find_colon_line(x0 = p, x1 = n) -> x0 = colon index or -1 (outside quotes, followed by space/tab/EOL)
p_find_colon_line:
    mov x2, #0                      // i
    mov w3, #0                      // quote
1:  cmp x2, x1
    b.hs 9f
    ldrb w4, [x0, x2]
    cbz w3, 2f
    cmp w3, #'"'
    b.ne 11f
    cmp w4, #'\\'
    b.ne 11f
    add x2, x2, #2
    b 1b
11: cmp w4, w3
    b.ne 13f
    cmp w3, #'\''
    b.ne 12f
    add x5, x2, #1
    cmp x5, x1
    b.hs 12f
    ldrb w6, [x0, x5]
    cmp w6, #'\''
    b.ne 12f
    add x2, x2, #2
    b 1b
12: mov w3, #0
13: add x2, x2, #1
    b 1b
2:  cmp w4, #'"'
    b.eq 21f
    cmp w4, #'\''
    b.eq 21f
    cmp w4, #'#'
    b.ne 22f
    cbz x2, 9f
    sub x5, x2, #1
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 9f
    cmp w6, #'\t'
    b.eq 9f
    b 13b
21: mov w3, w4
    b 13b
22: cmp w4, #':'
    b.ne 13b
    add x5, x2, #1
    cmp x5, x1
    b.hs 8f
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 8f
    cmp w6, #'\t'
    b.eq 8f
    cmp w6, #'\r'
    b.eq 8f
    b 13b
8:  mov x0, x2
    ret
9:  mov x0, #-1
    ret

// p_strip_comment_line(x0 = p, x1 = n) -> x0 = p', x1 = n' (strips trailing # comment outside quotes, then spaces/tabs)
p_strip_comment_line:
    mov x2, #0
    mov w3, #0
1:  cmp x2, x1
    b.hs 4f
    ldrb w4, [x0, x2]
    cbz w3, 2f
    cmp w3, #'"'
    b.ne 11f
    cmp w4, #'\\'
    b.ne 11f
    add x2, x2, #2
    b 1b
11: cmp w4, w3
    b.ne 13f
    cmp w3, #'\''
    b.ne 12f
    add x5, x2, #1
    cmp x5, x1
    b.hs 12f
    ldrb w6, [x0, x5]
    cmp w6, #'\''
    b.ne 12f
    add x2, x2, #2
    b 1b
12: mov w3, #0
13: add x2, x2, #1
    b 1b
2:  cmp w4, #'"'
    b.eq 21f
    cmp w4, #'\''
    b.eq 21f
    cmp w4, #'#'
    b.ne 13b
    cbz x2, 3f
    sub x5, x2, #1
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 3f
    cmp w6, #'\t'
    b.eq 3f
    b 13b
21: mov w3, w4
    b 13b
3:  mov x1, x2
4:  b p_strip_sp_tab

// p_is_decimal_tok(x0 = p, x1 = n) -> 1 if -?(0|[1-9][0-9]*), else 0 (leaf)
p_is_decimal_tok:
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'-'
    b.ne 1f
    add x0, x0, #1
    sub x1, x1, #1
1:  cbz x1, 9f
    cmp x1, #1
    b.ls 2f
    ldrb w2, [x0]
    cmp w2, #'0'
    b.eq 9f
2:  cbz x1, 8f
    ldrb w2, [x0], #1
    sub x1, x1, #1
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 9f
    b 2b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_is_simple_float_tok(x0 = p, x1 = n) -> 1 if [0-9]+\.[0-9]+, else 0 (leaf)
p_is_simple_float_tok:
    mov x2, #0                      // saw_dot
    mov x3, #0                      // before
    mov x4, #0                      // after
1:  cbz x1, 5f
    ldrb w5, [x0], #1
    sub x1, x1, #1
    cmp w5, #'.'
    b.ne 2f
    cbnz x2, 9f
    mov x2, #1
    b 1b
2:  sub w5, w5, #'0'
    cmp w5, #9
    b.hi 9f
    cbnz x2, 3f
    add x3, x3, #1
    b 1b
3:  add x4, x4, #1
    b 1b
5:  cbz x2, 9f
    cbz x3, 9f
    cbz x4, 9f
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_is_plain_tok(x0 = p, x1 = n) -> 1 if non-empty and first byte not YAML indicator/quote/space (leaf)
p_is_plain_tok:
    cbz x1, 9f
    ldrb w2, [x0]
    ADDR x3, p_plain_bad_marks
1:  ldrb w4, [x3], #1
    cbz w4, 8f
    cmp w2, w4
    b.eq 9f
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_is_yaml_null_tok(x0 = p, x1 = n) -> 1 if ~ / null / Null / NULL (leaf)
p_is_yaml_null_tok:
    cmp x1, #1
    b.ne 1f
    ldrb w2, [x0]
    cmp w2, #'~'
    cset x0, eq
    ret
1:  cmp x1, #4
    b.ne 9f
    ldrb w2, [x0]
    ldrb w3, [x0, #1]
    ldrb w4, [x0, #2]
    ldrb w5, [x0, #3]
    cmp w2, #'n'
    b.ne 2f
    cmp w3, #'u'
    b.ne 9f
    cmp w4, #'l'
    b.ne 9f
    cmp w5, #'l'
    cset x0, eq
    ret
2:  cmp w2, #'N'
    b.ne 9f
    cmp w3, #'u'
    b.ne 3f
    cmp w4, #'l'
    b.ne 9f
    cmp w5, #'l'
    cset x0, eq
    ret
3:  cmp w3, #'U'
    b.ne 9f
    cmp w4, #'L'
    b.ne 9f
    cmp w5, #'L'
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// p_is_yaml_bool_tok(x0 = p, x1 = n) -> 1 if true/True/TRUE/false/False/FALSE
p_is_yaml_bool_tok:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, p_lit_true
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_True
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_TRUE
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_false
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_False
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_lit_FALSE
    bl p_memeq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_is_text_word(x0 = p, x1 = n) -> 1 if starts with ASCII letter or '_' and plain and not null/bool
p_is_text_word:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    ldrb w2, [x19]
    cmp w2, #'_'
    b.eq 1f
    orr w3, w2, #0x20
    sub w3, w3, #'a'
    cmp w3, #25
    b.hi 9f
1:  mov x0, x19
    mov x1, x20
    bl p_is_plain_tok
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl p_is_yaml_null_tok
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl p_is_yaml_bool_tok
    cbnz x0, 9f
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_push_scalar_desc(x0 = PVEC *buf, x1 = tok_p, x2 = tok_n): appends serde type description
// (sequence, map, boolean `true`, integer `5`, unit value, or string "...")
p_push_scalar_desc:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // buf
    mov x20, x1                     // tok_p
    mov x21, x2                     // tok_n
    cbz x21, 5f
    ldrb w9, [x20]
    cmp w9, #'['
    b.ne 1f
    mov x0, x19
    ADDR x1, p_sd_seq
    bl p_buf_push_c
    b 9f
1:  cmp w9, #'{'
    b.ne 2f
    mov x0, x19
    ADDR x1, p_sd_map
    bl p_buf_push_c
    b 9f
2:  mov x0, x20
    mov x1, x21
    ADDR x2, p_lit_true
    bl p_memeq_c
    cbnz x0, 21f
    mov x0, x20
    mov x1, x21
    ADDR x2, p_lit_false
    bl p_memeq_c
    cbz x0, 3f
21: mov x0, x19
    ADDR x1, p_sd_bool
    bl p_buf_push_c
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x19
    mov w1, #'`'
    bl p_buf_push_b
    b 9f
3:  mov x0, x20
    mov x1, x21
    bl p_is_yaml_null_tok
    cbz x0, 4f
    mov x0, x19
    ADDR x1, p_sd_unit
    bl p_buf_push_c
    b 9f
4:  ldrb w9, [x20]
    cmp w9, #'"'
    b.eq 45f
    cmp w9, #'\''
    b.eq 45f
    // Check signed decimal integer
    mov x0, x20
    mov x1, x21
    bl p_is_decimal_tok
    cbz x0, 5f
    mov x0, x19
    ADDR x1, p_sd_int
    bl p_buf_push_c
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x19
    mov w1, #'`'
    bl p_buf_push_b
    b 9f
45: // Quoted string: strip outer quotes (unquoted inner via yaml_parse_policy)
    add x2, sp, #48                 // YAML_NODE (32B)
    mov x0, x20
    mov x1, x21
    bl SYM(yaml_parse_policy)
    cbnz x0, 5f
    ldr x9, [sp, #(48 + YN_KIND)]
    cmp x9, #YAML_SCALAR
    b.ne 5f
    ldp x20, x21, [sp, #(48 + YN_DATA)]
5:  // string <debug_quote>
    mov x0, x19
    ADDR x1, p_sd_str
    bl p_buf_push_c
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl SYM(err_debug_quote)
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl p_buf_push
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_unquote_key_tok(x0 = raw_p, x1 = raw_n, x2 = STR *out): parses single/double quoted or strips plain key
p_unquote_key_tok:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2
    bl p_strip_sp_tab
    mov x19, x0
    mov x20, x1
    cbz x20, 5f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq 1f
    cmp w9, #'\''
    b.ne 5f
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #48                 // YAML_NODE (32B)
    bl SYM(yaml_parse_policy)
    cbnz x0, 5f
    ldr x9, [sp, #(48 + YN_KIND)]
    cmp x9, #YAML_SCALAR
    b.ne 5f
    ldp x0, x1, [sp, #(48 + YN_DATA)]
    stp x0, x1, [x21]
    b 9f
5:  stp x19, x20, [x21]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_split_flow_items_pos(x0 = list_p, x1 = list_n, x2 = PVEC *out):
// Splits "[a, b, ...]" on one line into entries of (u64 offset_in_list, STR raw_tok) [24 bytes each].
// Returns 1 ok, 0 err.
p_split_flow_items_pos:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    cmp x1, #2
    b.lo 9f
    ldrb w9, [x0]
    cmp w9, #'['
    b.ne 9f
    sub x10, x1, #1
    ldrb w9, [x0, x10]
    cmp w9, #']'
    b.ne 9f
    mov x19, x0                     // list_p
    mov x20, x10                    // end = n - 1
    mov x21, x2                     // out PVEC*
    mov x22, #1                     // start
    mov x23, #1                     // at
    mov x24, #0                     // depth
    mov w25, #0                     // quote
1:  cmp x23, x20
    b.hs 5f
    ldrb w26, [x19, x23]
    cbz w25, 2f
    cmp w25, #'"'
    b.ne 11f
    cmp w26, #'\\'
    b.ne 11f
    add x23, x23, #2
    b 1b
11: cmp w26, w25
    b.ne 13f
    cmp w25, #'\''
    b.ne 12f
    add x9, x23, #1
    cmp x9, x20
    b.hs 12f
    ldrb w10, [x19, x9]
    cmp w10, #'\''
    b.ne 12f
    add x23, x23, #2
    b 1b
12: mov w25, #0
13: add x23, x23, #1
    b 1b
2:  cmp w26, #'"'
    b.eq 21f
    cmp w26, #'\''
    b.eq 21f
    cmp w26, #'['
    b.eq 22f
    cmp w26, #'{'
    b.eq 22f
    cmp w26, #']'
    b.eq 23f
    cmp w26, #'}'
    b.eq 23f
    cmp w26, #','
    b.ne 13b
    cbnz x24, 13b
    // Emit item [start..at)
    add x0, x19, x22
    sub x1, x23, x22
    bl p_strip_sp_tab
    cbz x1, 9f
    mov x27, x0
    mov x28, x1
    mov x0, x21
    mov x1, #24
    bl p_vec_push
    sub x9, x27, x19                // offset in list
    str x9, [x0]
    stp x27, x28, [x0, #8]
    add x22, x23, #1
    b 13b
21: mov w25, w26
    b 13b
22: add x24, x24, #1
    b 13b
23: cbz x24, 9f
    sub x24, x24, #1
    b 13b
5:  cbnz w25, 9f
    cbnz x24, 9f
    cmp x23, x20
    b.ne 9f
    add x0, x19, x22
    sub x1, x20, x22
    bl p_strip_sp_tab
    cbz x1, 8f
    mov x27, x0
    mov x28, x1
    mov x0, x21
    mov x1, #24
    bl p_vec_push
    sub x9, x27, x19
    str x9, [x0]
    stp x27, x28, [x0, #8]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_diagnose_yaml_bytes(x0 = bytes_p, x1 = bytes_n, x2 = PVEC *out_msg) -> 1 found, 0 none
// Exact port of doctordb.rt::diagnose_yaml_bytes (tab indent, mapping values not allowed,
// duplicate top-level key, flow-collection key `[a]: x`/`{a}: x`).
p_diagnose_yaml_bytes:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = seen_top PVEC (STRs of top keys)
    // [sp, #128..143] = cur_top_key STR
    // [sp, #144..151] = dup_check (1/0)
    // [sp, #152..159] = prev_plain_line (0 if none)
    // [sp, #160..167] = prev_plain_col
    // [sp, #168..175] = flow_doc (-1 unset, 0 false, 1 true)
    // [sp, #176..183] = flow_depth
    // [sp, #184..191] = flow_quote
    // [sp, #192..207] = tmp STR
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out_msg
    // Skip UTF-8 BOM if present
    cmp x20, #3
    b.lo 0f
    ldrb w9, [x19]
    cmp w9, #0xEF
    b.ne 0f
    ldrb w9, [x19, #1]
    cmp w9, #0xBB
    b.ne 0f
    ldrb w9, [x19, #2]
    cmp w9, #0xBF
    b.ne 0f
    add x19, x19, #3
    sub x20, x20, #3
0:  add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    stp xzr, xzr, [sp, #128]
    mov x9, #1
    str x9, [sp, #144]              // dup_check = 1
    stp xzr, xzr, [sp, #152]        // prev_plain = none
    mov x9, #-1
    str x9, [sp, #168]              // flow_doc = -1
    stp xzr, xzr, [sp, #176]        // flow_depth=0, flow_quote=0
    mov x22, #0                     // line_no
    add x23, x19, x20               // end

.pdy_line:
    cmp x19, x23
    b.hs .pdy_none
    add x22, x22, #1
    // Find '\n'
    mov x0, x19
    sub x1, x23, x19
    bl SYM(k_line)
    mov x24, x19                    // line_p
    mov x25, x0                     // line_n
    add x19, x19, x0
    cmp x19, x23
    b.hs 1f
    add x19, x19, #1                // skip '\n'
1:  // Strip trailing '\r'
    cbz x25, 11f
    sub x9, x25, #1
    ldrb w10, [x24, x9]
    cmp w10, #'\r'
    b.ne 11f
    sub x25, x25, #1
11: // Count leading spaces -> x26 = indent
    mov x26, #0
12: cmp x26, x25
    b.hs 13f
    ldrb w9, [x24, x26]
    cmp w9, #' '
    b.ne 13f
    add x26, x26, #1
    b 12b
13: // Check flow_doc tracking
    ldr x9, [sp, #176]              // flow_depth
    ldr x10, [sp, #184]             // flow_quote
    orr x27, x9, x10                // starts_inside != 0
    ldr x11, [sp, #168]             // flow_doc
    cmn x11, #1
    b.ne 14f
    cmp x26, x25
    b.hs 14f
    ldrb w12, [x24, x26]
    cmp w12, #'#'
    b.eq 14f
    mov x11, #0
    cbnz x26, 131f
    cmp w12, #'{'
    b.eq 130f
    cmp w12, #'['
    b.ne 131f
130: mov x11, #1
131: str x11, [sp, #168]
14: cmp x11, #1
    b.ne 15f
    // Advance flow depth/quote across line
    mov x12, x26
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
141: cmp x12, x25
    b.hs 148f
    ldrb w13, [x24, x12]
    cbz x10, 143f
    cmp x10, #'"'
    b.ne 142f
    cmp w13, #'\\'
    b.ne 142f
    add x12, x12, #2
    b 141b
142: cmp w13, w10
    b.ne 147f
    cmp x10, #'\''
    b.ne 1421f
    add x14, x12, #1
    cmp x14, x25
    b.hs 1421f
    ldrb w15, [x24, x14]
    cmp w15, #'\''
    b.ne 1421f
    add x12, x12, #2
    b 141b
1421: mov x10, #0
    b 147f
143: cmp w13, #'"'
    b.eq 144f
    cmp w13, #'\''
    b.eq 144f
    cmp w13, #'#'
    b.ne 145f
    cbz x12, 148f
    sub x14, x12, #1
    ldrb w15, [x24, x14]
    cmp w15, #' '
    b.eq 148f
    cmp w15, #'\t'
    b.eq 148f
    b 147f
144: uxtw x10, w13
    b 147f
145: cmp w13, #'{'
    b.eq 1451f
    cmp w13, #'['
    b.ne 146f
1451: add x9, x9, #1
    b 147f
146: cmp w13, #'}'
    b.eq 1461f
    cmp w13, #']'
    b.ne 147f
1461: cbz x9, 147f
    sub x9, x9, #1
147: add x12, x12, #1
    b 141b
148: str x9, [sp, #176]
    str x10, [sp, #184]
15: cbnz x27, .pdy_line

    // Tab indentation error?
    cmp x26, x25
    b.hs .pdy_line
    ldrb w9, [x24, x26]
    cmp w9, #'\t'
    b.ne 2f
    add x27, x26, #1                // col
    ldr x9, [sp, #152]              // prev_plain_line
    cbz x9, 16f
    mov x0, x21
    ADDR x1, p_ye_tab_plain1
    bl p_buf_push_c
    mov x0, x21
    mov x1, x22
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    mov x1, x27
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_tab_plain2
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [sp, #152]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [sp, #160]
    bl p_buf_push_u64
    b .pdy_found
16: mov x0, x21
    ADDR x1, p_ye_tab_tok1
    bl p_buf_push_c
    mov x0, x21
    mov x1, x22
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    mov x1, x27
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_tab_tok2
    bl p_buf_push_c
    b .pdy_found

2:  // content = line[indent..line_n)
    add x27, x24, x26               // content_p
    sub x28, x25, x26               // content_n
    ldrb w9, [x27]
    cmp w9, #'#'
    b.ne 21f
    str xzr, [sp, #152]
    b .pdy_line
21: // Check --- / ... at indent 0
    cbnz x26, 22f
    mov x0, x27
    mov x1, x28
    ADDR x2, p_lit_docstart
    bl p_starts_c
    cbnz x0, 211f
    mov x0, x27
    mov x1, x28
    ADDR x2, p_lit_docend
    bl p_starts_c
    cbz x0, 22f
211: str xzr, [sp, #144]            // dup_check = 0
22: // Sequence item?
    ldrb w9, [x27]
    cmp w9, #'-'
    b.ne 23f
    cmp x28, #1
    b.eq 221f
    ldrb w10, [x27, #1]
    cmp w10, #' '
    b.eq 221f
    cmp w10, #'\t'
    b.ne 23f
221: str xzr, [sp, #152]
    b .pdy_line
23: // Flow collection key (`[a]: x` or `{a}: x`) vs flow collection value (`{require_all: [...]}`)
    ldrb w9, [x27]
    cmp w9, #'['
    b.eq 231f
    cmp w9, #'{'
    b.ne 3f
231: // Find matching close bracket; if followed by ':' + (space/tab/EOL), it's a flow key -> invalid field identifier!
    mov x0, x27
    mov x1, x28
    bl p_find_colon_line
    tbnz x0, #63, 239f
    // Check if the byte before ':' is ']' or '}'
    mov x10, x0
    cbz x10, 239f
    sub x11, x10, #1
    ldrb w12, [x27, x11]
    ldrb w13, [x27]
    cmp w13, #'['
    b.ne 232f
    cmp w12, #']'
    b.ne 239f
    ADDR x14, p_sd_seq
    b 233f
232: cmp w12, #'}'
    b.ne 239f
    ADDR x14, p_sd_map
233: // Emit "<top_key>: invalid type: <seq|map>, expected field identifier at line L column C" (if indent>0 and top_key set)
    str x14, [sp, #192]
    cbz x26, 234f
    ldr x9, [sp, #136]
    cbz x9, 234f
    mov x0, x21
    ldp x1, x2, [sp, #128]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
234: mov x0, x21
    ADDR x1, p_ye_inv_type
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [sp, #192]
    bl p_buf_push_c
    mov x0, x21
    ADDR x1, p_ye_exp_ident
    bl p_buf_push_c
    mov x0, x21
    mov x1, x22
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    add x1, x26, #1
    bl p_buf_push_u64
    b .pdy_found
239: str xzr, [sp, #152]
    b .pdy_line

3:  // Block mapping line: find colon
    mov x0, x27
    mov x1, x28
    bl p_find_colon_line
    tbnz x0, #63, 39f
    str x0, [sp, #192]              // colon pos c
    // Unquote key -> sp+192? No, save c in x25 (line_n no longer needed)!
    mov x25, x0                     // c
    mov x0, x27
    mov x1, x25
    add x2, sp, #192                // key STR
    bl p_unquote_key_tok
    cbnz x26, 31f
    ldp x9, x10, [sp, #192]
    stp x9, x10, [sp, #128]         // cur_top_key
31: // Value after colon
    add x9, x25, #1
    add x0, x27, x9                 // after_p
    sub x1, x28, x9                 // after_n
    mov x10, #0                     // ws
32: cmp x10, x1
    b.hs 33f
    ldrb w11, [x0, x10]
    cmp w11, #' '
    b.ne 33f
    add x10, x10, #1
    b 32b
33: add x11, x26, x25
    add x11, x11, #1
    add x11, x11, x10
    add x11, x11, #1                // val_col (1-based)
    str x11, [sp, #160]
    add x0, x0, x10
    sub x1, x1, x10
    bl p_strip_comment_line
    cbz x1, 35f
    ldrb w9, [x0]
    cmp w9, #'['
    b.eq 35f
    cmp w9, #'{'
    b.eq 35f
    cmp w9, #'"'
    b.eq 35f
    cmp w9, #'\''
    b.eq 35f
    cmp w9, #'|'
    b.eq 35f
    cmp w9, #'>'
    b.eq 35f
    // Check nested colon in plain value -> "mapping values are not allowed in this context at line L column C"
    bl p_find_colon_line
    tbnz x0, #63, 34f
    ldr x11, [sp, #160]
    add x25, x11, x0                // col2
    mov x0, x21
    ADDR x1, p_ye_mapval1
    bl p_buf_push_c
    mov x0, x21
    mov x1, x22
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    mov x1, x25
    bl p_buf_push_u64
    b .pdy_found
34: str x22, [sp, #152]             // prev_plain = (line_no, val_col)
    b 36f
35: str xzr, [sp, #152]
36: // Duplicate top-level key check (indent == 0 && dup_check)
    cbnz x26, .pdy_line
    ldr x9, [sp, #144]
    cbz x9, .pdy_line
    ldp x0, x1, [sp, #192]
    bl p_is_text_word
    cbz x0, 38f
    ldp x24, x25, [sp, #96]         // seen_top ptr, cnt
    mov x26, #0
37: cmp x26, x25
    b.hs 375f
    add x9, x24, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #192]
    bl p_memeq
    cbz x0, 371f
    mov x0, x21
    ADDR x1, p_ye_dupkey1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [sp, #192]
    bl p_buf_push
    mov x0, x21
    mov w1, #'"'
    bl p_buf_push_b
    b .pdy_found
371: add x26, x26, #1
    b 37b
375: add x0, sp, #96
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0]
    b .pdy_line
38: str xzr, [sp, #144]
    b .pdy_line
39: str xzr, [sp, #152]
    b .pdy_line

.pdy_found:
    mov x0, #1
    b .pdy_ret
.pdy_none:
    mov x0, #0
.pdy_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// p_check_top_lines(x0 = bytes_p, x1 = bytes_n, x2 = PVEC *out_msg, x3 = u64 *line_out) -> 1 found, 0 none
// Checks top-level close_policy / workflow / allow_bypass wrong scalar/seq types.
p_check_top_lines:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    add x20, x0, x1                 // end
    mov x21, x2                     // out_msg
    mov x22, x3                     // line_out
    mov x23, #0                     // line_no
    str xzr, [sp, #120]             // in_workflow (1 if currently under top-level `workflow:`)
1:  cmp x19, x20
    b.hs 9f
    add x23, x23, #1
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x24, x19                    // line_p
    mov x25, x0                     // line_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 11f
    add x19, x19, #1
11: cbz x25, 1b
    sub x9, x25, #1
    ldrb w10, [x24, x9]
    cmp w10, #'\r'
    b.ne 12f
    sub x25, x25, #1
    cbz x25, 1b
12: // Measure leading spaces (indent)
    mov x10, #0
121: cmp x10, x25
    b.hs 1b
    ldrb w9, [x24, x10]
    cmp w9, #' '
    b.ne 122f
    add x10, x10, #1
    b 121b
122: cmp w9, #'#'
    b.eq 1b
    cbz x10, 125f
    // Indented line: check flow-collection key (`[...]:` / `{...}:`) or `strict: <non-bool>` directly under `workflow:`
    ldr x11, [sp, #120]
    cbz x11, 1b
    cmp x10, #2
    b.ne 1b
    cmp w9, #'['
    b.eq 123f
    cmp w9, #'{'
    b.ne 124f
123: // Indented flow key under workflow: if line has `:` after closing bracket -> invalid type: sequence/map, expected field identifier
    add x0, x24, x10
    sub x1, x25, x10
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x26, #3                     // col = indent + 1
    str x26, [sp, #96]
    mov x0, x21
    ADDR x1, p_top_wf_pfx
    bl p_buf_push_c
    ldrb w9, [x24, #2]
    ADDR x1, p_top_flow_seq
    cmp w9, #'['
    b.eq 1231f
    ADDR x1, p_top_flow_map
1231: mov x0, x21
    bl p_buf_push_c
    mov x0, x21
    mov x1, x23
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [sp, #96]
    bl p_buf_push_u64
    str x23, [x22]
    mov x0, #1
    b 10f
124: // Check `workflow.strict: <non-bool>` (indent is always 2 here)
    add x0, x24, #2
    sub x1, x25, #2
    bl p_find_colon_line
    tbnz x0, #63, 1b
    add x26, x0, #2                 // colon pos from line start
    add x0, x24, #2
    sub x1, x26, #2
    bl p_strip_ascii
    ADDR x2, p_lit_strict
    bl p_memeq_c
    cbz x0, 1b
    add x9, x26, #1
    add x0, x24, x9
    sub x1, x25, x9
    mov x10, #0
1241: cmp x10, x1
    b.hs 1b
    ldrb w11, [x0, x10]
    cmp w11, #' '
    b.ne 1242f
    add x10, x10, #1
    b 1241b
1242: add x11, x26, #1
    add x11, x11, x10
    add x11, x11, #1
    str x11, [sp, #96]
    add x0, x0, x10
    sub x1, x1, x10
    bl p_strip_comment_line
    cbz x1, 1b
    mov x27, x0
    mov x28, x1
    bl p_is_yaml_null_tok
    cbnz x0, 1b
    mov x0, x27
    mov x1, x28
    bl p_is_yaml_bool_tok
    cbnz x0, 1b
    ADDR x0, p_lit_wf_strict
    mov x1, #15
    stp x0, x1, [sp, #104]
    ADDR x26, p_top_exp_ab
    b 5f
125: // Top-level (indent 0): check flow-collection key (`[a]: x` / `{a}: x`) if not full flow doc `{...}` without trailing `: `
    str xzr, [sp, #120]
    cmp w9, #'['
    b.eq 126f
    cmp w9, #'{'
    b.ne 127f
126: mov x0, x24
    mov x1, x25
    bl p_find_colon_line
    tbnz x0, #63, 1b
    // Check if the matching `]`/`}` comes BEFORE `:` (flow key!)
    ldrb w9, [x24]
    mov w10, #']'
    cmp w9, #'['
    b.eq 1261f
    mov w10, #'}'
1261: mov x11, #1
    mov x12, #0
1262: cmp x11, x25
    b.hs 1b
    ldrb w13, [x24, x11]
    cmp w13, w10
    b.ne 1263f
    add x12, x11, #1
    b 1264f
1263: add x11, x11, #1
    b 1262b
1264: cmp x12, x25
    b.hs 1b
    ldrb w13, [x24, x12]
    cmp w13, #':'
    b.ne 1b
    ADDR x1, p_top_flow_seq
    cmp w9, #'['
    b.eq 1265f
    ADDR x1, p_top_flow_map
1265: mov x0, x21
    bl p_buf_push_c
    mov x0, x21
    mov x1, x23
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    mov x1, #1
    bl p_buf_push_u64
    str x23, [x22]
    mov x0, #1
    b 10f
127: mov x0, x24
    mov x1, x25
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x26, x0                     // colon pos
    // Track if top-level key is `workflow`
    mov x0, x24
    mov x1, x26
    bl p_strip_ascii
    stp x0, x1, [sp, #104]
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbz x0, 128f
    mov x9, #1
    str x9, [sp, #120]
128: // val after colon
    add x9, x26, #1
    add x0, x24, x9
    sub x1, x25, x9
    mov x10, #0
13: cmp x10, x1
    b.hs 14f
    ldrb w11, [x0, x10]
    cmp w11, #' '
    b.ne 14f
    add x10, x10, #1
    b 13b
14: add x11, x26, #1
    add x11, x11, x10
    add x11, x11, #1                // val_col (1-based)
    str x11, [sp, #96]
    add x0, x0, x10
    sub x1, x1, x10
    bl p_strip_comment_line
    cbz x1, 1b
    mov x27, x0                     // val_p
    mov x28, x1                     // val_n
    ldrb w9, [x27]
    cmp w9, #'{'
    b.eq 1b
    mov x0, x27
    mov x1, x28
    bl p_is_yaml_null_tok
    cbnz x0, 1b
    // Check key
    ldp x0, x1, [sp, #104]
    ADDR x2, p_lit_close_policy
    bl p_memeq_c
    cbz x0, 2f
    ADDR x26, p_top_exp_cp
    b 5f
2:  ldp x0, x1, [sp, #104]
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbz x0, 3f
    ADDR x26, p_top_exp_wf
    b 5f
3:  ldp x0, x1, [sp, #104]
    ADDR x2, p_lit_allow_bypass
    bl p_memeq_c
    cbz x0, 1b
    mov x0, x27
    mov x1, x28
    bl p_is_yaml_bool_tok
    cbnz x0, 1b
    ADDR x26, p_top_exp_ab
5:  // Found top-level type error!
    mov x0, x21
    ldp x1, x2, [sp, #104]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_top_inv
    bl p_buf_push_c
    mov x0, x21
    mov x1, x27
    mov x2, x28
    bl p_push_scalar_desc
    mov x0, x21
    mov x1, x26
    bl p_buf_push_c
    mov x0, x21
    mov x1, x23
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [sp, #96]
    bl p_buf_push_u64
    str x23, [x22]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// p_diagnose_req_fields_fault(x0 = bytes_p, x1 = bytes_n, x2 = PVEC *out_msg, x3 = u64 *line_out) -> 1 found, 0 none
// S101.9: locates first invalid item or non-sequence value inside block workflow.required_fields,
// outputting exact `workflow.required_fields.<key>[<idx>]: <words> at line L column C`.
p_diagnose_req_fields_fault:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = flow_items PVEC (24B items)
    // [sp, #128..143] = cur_key STR
    // [sp, #144..151] = out_msg PVEC*
    // [sp, #152..159] = line_out u64*
    // [sp, #160..167] = state (0=top, 1=in_wf, 2=in_rf, 3=in_rule_block)
    // [sp, #168..175] = wf_child_indent (-1 unset)
    // [sp, #176..183] = rf_entry_indent (-1 unset)
    // [sp, #184..191] = block_seq_indent (-1 unset)
    // [sp, #192..199] = block_seq_idx
    // [sp, #200..231] = tmp YAML_NODE (32B)
    // [sp, #232..239] = tmp save
    mov x19, x0                     // p
    add x20, x0, x1                 // end
    str x2, [sp, #144]
    str x3, [sp, #152]
    // Skip BOM: if BOM at byte 0, return 0 (unsure per yaml_mark)
    cmp x1, #3
    b.lo 0f
    ldrb w9, [x19]
    cmp w9, #0xEF
    b.eq .prff_none
0:  str xzr, [sp, #160]             // state = 0
    mov x9, #-1
    str x9, [sp, #168]
    str x9, [sp, #176]
    str x9, [sp, #184]
    str xzr, [sp, #192]
    mov x21, #0                     // line_no

.prff_loop:
    cmp x19, x20
    b.hs .prff_none
    add x21, x21, #1
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x22, x19                    // raw_p
    mov x23, x0                     // raw_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 1f
    add x19, x19, #1
1:  cbz x23, .prff_loop
    sub x9, x23, #1
    ldrb w10, [x22, x9]
    cmp w10, #'\r'
    b.ne 11f
    sub x23, x23, #1
11: // indent = leading spaces
    mov x24, #0
12: cmp x24, x23
    b.hs .prff_loop
    ldrb w9, [x22, x24]
    cmp w9, #' '
    b.ne 13f
    add x24, x24, #1
    b 12b
13: add x25, x22, x24               // content_p
    sub x26, x23, x24               // content_n
    ldrb w9, [x25]
    cmp w9, #'#'
    b.eq .prff_loop
    mov x0, x25
    mov x1, x26
    bl p_strip_sp_tab
    cbz x1, .prff_loop

    ldr x27, [sp, #160]             // state
    cbnz x27, .prff_st1

    // state 0: find top-level `workflow:`
    cbnz x24, .prff_loop
    mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, .prff_loop
    mov x28, x0
    mov x0, x25
    mov x1, x28
    add x2, sp, #128
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #128]
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbz x0, .prff_loop
    add x0, x25, x28
    add x0, x0, #1
    sub x1, x26, x28
    sub x1, x1, #1
    bl p_strip_comment_line
    cbnz x1, .prff_none             // inline workflow -> not block
    mov x9, #1
    str x9, [sp, #160]
    b .prff_loop

.prff_st1:
    cmp x27, #1
    b.ne .prff_st2
    cbz x24, .prff_none             // left workflow block
    ldr x9, [sp, #168]
    tbnz x9, #63, 21f
    cmp x24, x9
    b.lo .prff_none
    b.hi .prff_loop                 // nested inside another workflow key
    b 22f
21: str x24, [sp, #168]             // wf_child_indent = indent
22: mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, .prff_loop
    mov x28, x0
    mov x0, x25
    mov x1, x28
    add x2, sp, #128
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #128]
    ADDR x2, p_lit_req_fields
    bl p_memeq_c
    cbz x0, .prff_loop
    add x0, x25, x28
    add x0, x0, #1
    sub x1, x26, x28
    sub x1, x1, #1
    bl p_strip_comment_line
    cbnz x1, .prff_none
    mov x9, #2
    str x9, [sp, #160]
    b .prff_loop

.prff_st2:
    // state 2 (reading required_fields entries) or state 3 (reading block value under cur_key)
    ldr x9, [sp, #168]              // wf_child_indent
    cmp x24, x9
    b.ls .prff_none                 // left required_fields block
    cmp x27, #3
    b.ne .prff_entry
    // state 3: block value under cur_key (at rf_entry_indent)
    ldr x9, [sp, #176]              // rf_entry_indent
    cmp x24, x9
    b.lo .prff_none
    ldrb w10, [x25]
    // Check block list item `- ...` at indent >= rf_entry_indent
    cmp w10, #'-'
    b.ne 31f
    cmp x26, #1
    b.eq 30f
    ldrb w11, [x25, #1]
    cmp w11, #' '
    b.eq 30f
    cmp w11, #'\t'
    b.ne 31f
30: // Block sequence item!
    ldr x12, [sp, #184]
    tbnz x12, #63, 301f
    cmp x24, x12
    b.ne 31f
    b 302f
301: str x24, [sp, #184]            // block_seq_indent = indent
302: // Extract item token & byte offset
    mov x13, #1
303: cmp x13, x26
    b.hs .prff_none
    ldrb w14, [x25, x13]
    cmp w14, #' '
    b.eq 304f
    cmp w14, #'\t'
    b.ne 305f
304: add x13, x13, #1
    b 303b
305: add x0, x25, x13
    sub x1, x26, x13
    bl p_strip_comment_line
    cbz x1, .prff_none
    mov x27, x0                     // tok_p
    mov x28, x1                     // tok_n
    add x14, x24, x13               // byte offset in raw line
    str x14, [sp, #232]
    // Parse item via yaml_parse_policy to check if valid field word
    mov x0, x27
    mov x1, x28
    add x2, sp, #200
    bl SYM(yaml_parse_policy)
    cbnz x0, .prff_none
    ldr x9, [sp, #(200 + YN_KIND)]
    cmp x9, #YAML_SCALAR
    b.ne .prff_emit_item
    ldp x0, x1, [sp, #(200 + YN_DATA)]
    bl p_is_field_word
    cbz x0, .prff_emit_item
    // Valid item -> advance index and continue
    ldr x9, [sp, #192]
    add x9, x9, #1
    str x9, [sp, #192]
    b .prff_loop

31: // Not a block seq item: if indent == rf_entry_indent, next key! If indent > rf_entry_indent && seq_idx == 0, non-seq value below!
    ldr x9, [sp, #176]
    cmp x24, x9
    b.eq 32f
    ldr x10, [sp, #192]
    cbnz x10, .prff_none
    // Non-seq value below key (e.g. `closed:\n  a: b` or `closed:\n  signoff`)!
    mov x0, x25
    mov x1, x26
    bl p_strip_comment_line
    mov x27, x0
    mov x28, x1
    str x24, [sp, #232]             // byte offset = indent
    // If line has colon -> map, else scalar!
    mov x0, x27
    mov x1, x28
    bl p_find_colon_line
    tbnz x0, #63, .prff_emit_val
    ADDR x27, p_lit_empty_map       // "{}" -> p_push_scalar_desc emits "map"
    mov x28, #2
    b .prff_emit_val
32: mov x9, #2
    str x9, [sp, #160]
    mov x9, #-1
    str x9, [sp, #184]
    str xzr, [sp, #192]

.prff_entry:
    ldr x9, [sp, #176]
    tbnz x9, #63, 41f
    cmp x24, x9
    b.lo .prff_none
    b.hi .prff_loop
    b 42f
41: str x24, [sp, #176]             // rf_entry_indent = indent
42: mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, .prff_none
    mov x28, x0                     // c
    mov x0, x25
    mov x1, x28
    add x2, sp, #128
    bl p_unquote_key_tok
    // Check value after colon
    add x9, x28, #1
    add x10, x25, x9
    sub x11, x26, x9
    mov x12, #0                     // lead blanks
43: cmp x12, x11
    b.hs 44f
    ldrb w13, [x10, x12]
    cmp w13, #' '
    b.eq 431f
    cmp w13, #'\t'
    b.ne 44f
431: add x12, x12, #1
    b 43b
44: add x0, x10, x12
    sub x1, x11, x12
    bl p_strip_comment_line
    cbnz x1, 45f
    // Empty inline value -> enter state 3 (block value below)
    mov x9, #3
    str x9, [sp, #160]
    mov x9, #-1
    str x9, [sp, #184]
    str xzr, [sp, #192]
    b .prff_loop
45: // Inline value: byte offset = indent + c + 1 + lead
    add x13, x24, x28
    add x13, x13, #1
    add x13, x13, x12
    str x13, [sp, #232]
    mov x27, x0                     // val_p
    mov x28, x1                     // val_n
    ldrb w9, [x27]
    cmp w9, #'['
    b.ne .prff_emit_val
    // Flow list `[...]`
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x27
    mov x1, x28
    mov x2, x9
    bl p_split_flow_items_pos
    cbz x0, .prff_none
    ldp x25, x26, [sp, #96]         // items ptr (24B each), cnt
    mov x24, #0                     // idx
46: cmp x24, x26
    b.hs .prff_loop
    mov x9, #24
    madd x10, x24, x9, x25
    ldp x27, x28, [x10, #8]         // tok_p, tok_n
    mov x0, x27
    mov x1, x28
    add x2, sp, #200
    bl SYM(yaml_parse_policy)
    cbnz x0, .prff_none
    ldr x9, [sp, #(200 + YN_KIND)]
    cmp x9, #YAML_SCALAR
    b.ne 47f
    ldp x0, x1, [sp, #(200 + YN_DATA)]
    bl p_is_field_word
    cbnz x0, 48f
47: // Found faulty flow item at idx = x24!
    str x24, [sp, #192]
    mov x9, #24
    madd x10, x24, x9, x25
    ldr x11, [x10]                  // off within list
    ldr x12, [sp, #232]
    add x12, x12, x11
    str x12, [sp, #232]
    b .prff_emit_item
48: add x24, x24, #1
    b 46b

.prff_emit_item:
    // Compute 1-based char column from raw_p[0..byte_off)
    mov x0, x22
    ldr x1, [sp, #232]
    bl p_utf8_chars
    add x24, x0, #1                 // col
    ldr x25, [sp, #144]             // out_msg
    mov x0, x25
    ADDR x1, p_rf_pfx
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #128]
    bl p_buf_push
    mov x0, x25
    mov w1, #'['
    bl p_buf_push_b
    mov x0, x25
    ldr x1, [sp, #192]
    bl p_buf_push_u64
    mov x0, x25
    ADDR x1, p_rf_rb_col
    bl p_buf_push_c
    // Check if item is seq/map vs scalar/unknown variant
    ldrb w9, [x27]
    cmp w9, #'['
    b.eq 51f
    cmp w9, #'{'
    b.ne 52f
51: mov x0, x25
    ADDR x1, p_ye_inv_type
    bl p_buf_push_c
    ldr x9, [sp, #(200 + YN_KIND)]
    ADDR x1, p_sd_seq
    cmp x9, #YAML_SEQ
    b.eq 511f
    ADDR x1, p_sd_map
511: mov x0, x25
    bl p_buf_push_c
    mov x0, x25
    ADDR x1, p_rf_exp_tag
    bl p_buf_push_c
    b 55f
52: // Unknown variant: quoted -> decoded scalar; plain -> raw token
    cmp w9, #'"'
    b.eq 53f
    cmp w9, #'\''
    b.ne 54f
53: ldp x27, x28, [sp, #(200 + YN_DATA)]
54: mov x0, x25
    ADDR x1, p_rf_unk_var1
    bl p_buf_push_c
    mov x0, x25
    mov x1, x27
    mov x2, x28
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_rf_unk_var2
    bl p_buf_push_c
55: mov x0, x25
    ADDR x1, p_ye_at_line
    bl p_buf_push_c
    mov x0, x25
    mov x1, x21
    bl p_buf_push_u64
    mov x0, x25
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x25
    mov x1, x24
    bl p_buf_push_u64
    ldr x9, [sp, #152]
    str x21, [x9]
    mov x0, #1
    b .prff_ret

.prff_emit_val:
    // Non-sequence value at raw_p + [sp, #232]
    mov x0, x22
    ldr x1, [sp, #232]
    bl p_utf8_chars
    add x24, x0, #1                 // col
    ldr x25, [sp, #144]
    mov x0, x25
    ADDR x1, p_rf_pfx
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #128]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_top_inv
    bl p_buf_push_c
    mov x0, x25
    mov x1, x27
    mov x2, x28
    bl p_push_scalar_desc
    mov x0, x25
    ADDR x1, p_rf_exp_seq
    bl p_buf_push_c
    mov x0, x25
    mov x1, x21
    bl p_buf_push_u64
    mov x0, x25
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x25
    mov x1, x24
    bl p_buf_push_u64
    ldr x9, [sp, #152]
    str x21, [x9]
    mov x0, #1
    b .prff_ret

.prff_none:
    mov x0, #0
.prff_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// p_spec_fault_words(x0 = YAML_NODE *item, x1 = PVEC *out) -> 1 fault written, 0 valid, -1 unsure
// S101.10 GateSpec error words (for require_all & require_if[i].gate)
p_spec_fault_words:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // node
    mov x20, x1                     // out
    ldr x9, [x19, #YN_KIND]
    cmp x9, #YAML_SCALAR
    b.ne 2f
    mov x0, x19
    bl p_is_plain_text_gate_name
    cbnz x0, 8f                     // valid bare gate name!
    mov x0, x20
    ADDR x1, p_gs_untagged
    bl p_buf_push_c
    mov x0, #1
    b 10f
2:  cmp x9, #YAML_MAP
    b.eq 3f
    // Null / Bool / Seq -> untagged enum Raw
    mov x0, x20
    ADDR x1, p_gs_untagged
    bl p_buf_push_c
    mov x0, #1
    b 10f
3:  ldp x21, x22, [x19, #YN_DATA]   // entries*, count
    cbnz x22, 4f
    mov x0, x20
    ADDR x1, p_gs_empty
    bl p_buf_push_c
    mov x0, #1
    b 10f
4:  // Look for min_reviewers key
    mov x23, #0
41: cmp x23, x22
    b.hs 5f
    lsl x9, x23, #6
    add x24, x21, x9
    ldp x0, x1, [x24, #YE_KEY_P]
    ADDR x2, p_lit_min_rev
    bl p_memeq_c
    cbnz x0, 42f
    add x23, x23, #1
    b 41b
42: // Found min_reviewers! Check value
    add x25, x24, #YE_VAL
    ldr x9, [x25, #YN_KIND]
    cmp x9, #YAML_SCALAR
    b.ne 44f
    ldr x10, [x25, #YN_FLAGS]
    cbnz x10, 44f                   // quoted -> must be non-negative int
    ldp x0, x1, [x25, #YN_DATA]
    add x2, sp, #80
    bl p_yaml_u64
    cbz x0, 44f
    ldr x9, [sp, #80]
    mov x10, #0xFFFFFFFF
    cmp x9, x10
    b.ls 8f                         // valid u32!
    mov x0, x20
    ADDR x1, p_gs_too_large
    bl p_buf_push_c
    mov x0, #1
    b 10f
44: mov x0, x20
    ADDR x1, p_gs_nonneg
    bl p_buf_push_c
    mov x0, #1
    b 10f
5:  // No min_reviewers: find lexicographically smallest key!
    ldp x24, x25, [x21, #YE_KEY_P]  // best key
    mov x23, #1
51: cmp x23, x22
    b.hs 52f
    lsl x9, x23, #6
    add x26, x21, x9
    ldp x0, x1, [x26, #YE_KEY_P]
    mov x2, x24
    mov x3, x25
    bl p_cmp_bytes
    cmp x0, #0
    b.ge 511f
    ldp x24, x25, [x26, #YE_KEY_P]
511: add x23, x23, #1
    b 51b
52: mov x0, x20
    ADDR x1, p_gs_unk1
    bl p_buf_push_c
    mov x0, x20
    mov x1, x24
    mov x2, x25
    bl p_buf_push
    mov x0, x20
    ADDR x1, p_gs_unk2
    bl p_buf_push_c
    mov x0, #1
    b 10f
8:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_diagnose_gates_fault(x0 = bytes_p, x1 = bytes_n, x2 = YAML_NODE *doc, x3 = PVEC *out_msg, x4 = u64 *line_out) -> 1 found, 0 none
// S101.10: locates first serde fault in block workflow.gates (require_all / require_if / gate / label / priority).
p_diagnose_gates_fault:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = tmp fault PVEC
    // [sp, #128..143] = cur_trans STR
    // [sp, #144..151] = out_msg
    // [sp, #152..159] = line_out
    // [sp, #160..167] = doc YAML_NODE*
    // [sp, #168..175] = gates_map YAML_NODE* (workflow.gates)
    // [sp, #176..183] = cur_rule YAML_NODE* (inside gates_map)
    // [sp, #184..191] = cur_trans_idx
    // [sp, #192..199] = bytes_p
    // [sp, #200..207] = bytes_n
    // [sp, #208..239] = scratch
    str x0, [sp, #192]
    str x1, [sp, #200]
    str x2, [sp, #160]
    str x3, [sp, #144]
    str x4, [sp, #152]

    // Find workflow.gates map in parsed doc (if doc parsed cleanly!)
    cbz x2, .pgdf_none
    ldr x9, [x2, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne .pgdf_none
    ldp x19, x20, [x2, #YN_DATA]
    mov x21, #0
1:  cmp x21, x20
    b.hs .pgdf_none
    lsl x9, x21, #6
    add x22, x19, x9
    ldp x0, x1, [x22, #YE_KEY_P]
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbnz x0, 2f
    add x21, x21, #1
    b 1b
2:  add x22, x22, #YE_VAL
    ldr x9, [x22, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne .pgdf_none
    ldp x19, x20, [x22, #YN_DATA]
    mov x21, #0
3:  cmp x21, x20
    b.hs .pgdf_none
    lsl x9, x21, #6
    add x22, x19, x9
    ldp x0, x1, [x22, #YE_KEY_P]
    ADDR x2, p_lit_gates
    bl p_memeq_c
    cbnz x0, 4f
    add x21, x21, #1
    b 3b
4:  add x22, x22, #YE_VAL
    ldr x9, [x22, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne .pgdf_none
    str x22, [sp, #168]

    // Walk gates entries in text order; find first transition & rule key that fails
    ldp x19, x20, [x22, #YN_DATA]   // trans entries*, cnt
    mov x21, #0                     // ti
.pgdf_trans:
    cmp x21, x20
    b.hs .pgdf_none
    lsl x9, x21, #6
    add x22, x19, x9                // trans YAML_ENTRY*
    ldp x9, x10, [x22, #YE_KEY_P]
    stp x9, x10, [sp, #128]         // cur_trans
    add x23, x22, #YE_VAL
    ldr x9, [x23, #YN_KIND]
    cmp x9, #YAML_MAP
    b.ne .pgdf_next_t
    ldp x24, x25, [x23, #YN_DATA]   // rule entries*, rcnt
    mov x26, #0                     // ri
.pgdf_rule:
    cmp x26, x25
    b.hs .pgdf_next_t
    lsl x9, x26, #6
    add x27, x24, x9                // rule YAML_ENTRY*
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_require_all
    bl p_memeq_c
    cbz x0, .pgdf_check_if
    // Check require_all items in order
    add x9, x27, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SEQ
    b.ne .pgdf_next_r
    ldp x28, x11, [x9, #YN_DATA]
    str x11, [sp, #208]
    mov x12, #0
.pgdf_ra_loop:
    ldr x11, [sp, #208]
    cmp x12, x11
    b.hs .pgdf_next_r
    str x12, [sp, #216]
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    lsl x10, x12, #5
    add x0, x28, x10
    mov x1, x9
    bl p_spec_fault_words
    cbnz x0, .pgdf_found_ra
    ldr x12, [sp, #216]
    add x12, x12, #1
    b .pgdf_ra_loop

.pgdf_check_if:
    ldp x0, x1, [x27, #YE_KEY_P]
    ADDR x2, p_lit_require_if
    bl p_memeq_c
    cbz x0, .pgdf_next_r
    add x9, x27, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SEQ
    b.ne .pgdf_next_r
    ldp x28, x11, [x9, #YN_DATA]
    str x11, [sp, #208]
    mov x12, #0
.pgdf_ri_loop:
    ldr x11, [sp, #208]
    cmp x12, x11
    b.hs .pgdf_next_r
    str x12, [sp, #216]             // item_idx
    lsl x10, x12, #5
    add x9, x28, x10                // item YAML_NODE*
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_MAP
    b.ne .pgdf_found_ri_nonmap
    // Check fields of ConditionalGate in text order (label, priority, gate)
    ldp x13, x14, [x9, #YN_DATA]
    str x13, [sp, #224]
    str x14, [sp, #232]
    mov x15, #0
.pgdf_rif:
    ldr x14, [sp, #232]
    cmp x15, x14
    b.hs .pgdf_ri_next
    str x15, [sp, #184]
    ldr x13, [sp, #224]
    lsl x10, x15, #6
    add x13, x13, x10               // field YAML_ENTRY*
    str x13, [sp, #176]
    // 1. label: reject YAML_SEQ (`invalid type: sequence, expected a string`)
    ldp x0, x1, [x13, #YE_KEY_P]
    ADDR x2, p_lit_label
    bl p_memeq_c
    cbz x0, .pgdf_rif_prio
    ldr x13, [sp, #176]
    ldr x10, [x13, #(YE_VAL + YN_KIND)]
    cmp x10, #YAML_SEQ
    b.eq .pgdf_found_ri_lbl_seq
    cmp x10, #YAML_MAP
    b.eq .pgdf_none
    b .pgdf_rif_next
.pgdf_rif_prio:
    // 2. priority: reject scalar/int or invalid element in seq
    ldr x13, [sp, #176]
    ldp x0, x1, [x13, #YE_KEY_P]
    ADDR x2, p_lit_priority
    bl p_memeq_c
    cbz x0, .pgdf_rif_gate
    ldr x13, [sp, #176]
    add x9, x13, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq .pgdf_rif_next
    cmp x10, #YAML_SEQ
    b.ne .pgdf_found_ri_prio_nonseq
    ldp x0, x1, [x9, #YN_DATA]      // prio items*, n
    str x0, [sp, #168]
    str x1, [sp, #176]
    mov x10, #0                     // j
.pgdf_rp_loop:
    ldr x1, [sp, #176]
    cmp x10, x1
    b.hs .pgdf_rif_next
    str x10, [sp, #160]             // save j
    ldr x0, [sp, #168]
    lsl x9, x10, #5
    add x0, x0, x9
    add x1, sp, #96                 // scratch u64
    bl p_parse_prio_i32
    cbz x0, .pgdf_found_ri_prio_elem
    ldr x10, [sp, #160]
    add x10, x10, #1
    b .pgdf_rp_loop
.pgdf_rif_gate:
    // 3. gate: check p_spec_fault_words
    ldr x13, [sp, #176]
    ldp x0, x1, [x13, #YE_KEY_P]
    ADDR x2, p_lit_gate
    bl p_memeq_c
    cbz x0, .pgdf_rif_next
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    ldr x13, [sp, #176]
    add x0, x13, #YE_VAL
    mov x1, x9
    bl p_spec_fault_words
    cbnz x0, .pgdf_found_ri_gate
.pgdf_rif_next:
    ldr x15, [sp, #184]
    add x15, x15, #1
    b .pgdf_rif
.pgdf_ri_next:
    ldr x12, [sp, #216]
    add x12, x12, #1
    b .pgdf_ri_loop

.pgdf_next_r:
    add x26, x26, #1
    b .pgdf_rule
.pgdf_next_t:
    add x21, x21, #1
    b .pgdf_trans

.pgdf_found_ra:
    // Locate line/col of `require_all:` list start (`[` or first `-`) under `cur_trans` in raw bytes
    ldp x0, x1, [sp, #192]
    ldp x2, x3, [sp, #128]
    add x4, sp, #208                // line_out, col_out (16B)
    bl p_find_gate_ra_pos
    cbz x0, .pgdf_none
    ldr x25, [sp, #144]             // out_msg
    mov x0, x25
    ADDR x1, p_gf_pfx
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #128]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_ra_sep
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #96]           // fault words
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_ye_at_line
    bl p_buf_push_c
    mov x0, x25
    ldr x1, [sp, #208]
    bl p_buf_push_u64
    mov x0, x25
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x25
    ldr x1, [sp, #216]
    bl p_buf_push_u64
    ldr x9, [sp, #152]
    ldr x10, [sp, #208]
    str x10, [x9]
    mov x0, #1
    b .pgdf_ret

.pgdf_found_ri_nonmap:
    // Non-map scalar item in require_if[idx] -> `invalid type: string "<val>", expected struct ConditionalGate`
    ldr x12, [sp, #216]
    lsl x10, x12, #5
    add x9, x28, x10
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SCALAR
    b.ne .pgdf_none
    add x25, sp, #96
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    mov x0, x25
    ADDR x1, p_gf_inv_str1
    bl p_buf_push_c
    ldr x12, [sp, #216]
    lsl x10, x12, #5
    add x9, x28, x10
    ldp x1, x2, [x9, #YN_DATA]
    mov x0, x25
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_exp_cgate
    bl p_buf_push_c
    // Locate item site (subkind 0 = item start)
    mov x26, #0                     // subkind 0 (no field suffix)
    b .pgdf_emit_ri

.pgdf_found_ri_lbl_seq:
    add x25, sp, #96
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    mov x0, x25
    ADDR x1, p_gf_lbl_seq
    bl p_buf_push_c
    mov x26, #1                     // subkind 1 (.label)
    b .pgdf_emit_ri

.pgdf_found_ri_prio_nonseq:
    ldr x13, [sp, #176]
    add x9, x13, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_SCALAR
    b.ne .pgdf_none
    ldr x10, [x9, #YN_FLAGS]
    cbnz x10, .pgdf_none
    add x25, sp, #96
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    mov x0, x25
    ADDR x1, p_gf_inv_int1
    bl p_buf_push_c
    ldr x13, [sp, #176]
    ldp x1, x2, [x13, #(YE_VAL + YN_DATA)]
    mov x0, x25
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_exp_seq
    bl p_buf_push_c
    mov x26, #2                     // subkind 2 (.priority)
    b .pgdf_emit_ri

.pgdf_found_ri_prio_elem:
    // Priority element j at [sp, #160] failed p_parse_prio_i32
    ldr x10, [sp, #160]
    ldr x0, [sp, #168]
    lsl x9, x10, #5
    add x27, x0, x9                 // elem YAML_NODE*
    ldr x9, [x27, #YN_KIND]
    cmp x9, #YAML_SCALAR
    b.ne .pgdf_none
    add x25, sp, #96
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    ldr x9, [x27, #YN_FLAGS]
    cbnz x9, .pgdf_pe_str           // quoted -> invalid type: string "...", expected i32
    ldp x0, x1, [x27, #YN_DATA]
    bl p_is_decimal_tok
    cbz x0, .pgdf_pe_str
    // Out-of-range decimal integer -> invalid value: integer `...`, expected i32
    mov x0, x25
    ADDR x1, p_gf_inv_vali1
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [x27, #YN_DATA]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_exp_i32_v
    bl p_buf_push_c
    mov x26, #3                     // subkind 3 (.priority[j])
    b .pgdf_emit_ri
.pgdf_pe_str:
    mov x0, x25
    ADDR x1, p_gf_inv_str1
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [x27, #YN_DATA]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_exp_i32_s
    bl p_buf_push_c
    mov x26, #3                     // subkind 3 (.priority[j])
    b .pgdf_emit_ri

.pgdf_found_ri_gate:
    mov x26, #0                     // subkind 0 (item site, fault words already in [sp, #96])
.pgdf_emit_ri:
    // Pack args for p_find_gate_ri_pos into scratch:
    //   [sp, #208] = trans_p, [sp, #216] = item_idx (saved!), need a small 64B param block at [sp, #168]
    // Note: [sp, #160] = prio_j (if subkind==3), [sp, #216] = item_idx
    ldr x27, [sp, #216]             // item_idx
    ldr x28, [sp, #160]             // prio_j
    // Allocate 64B param struct in arena (tiny, cold error path)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x24, x0
    ldp x9, x10, [sp, #128]         // cur_trans
    stp x9, x10, [x24, #0]
    str x27, [x24, #16]             // item_idx
    str x26, [x24, #24]             // subkind (0=item, 1=label, 2=priority, 3=priority[j])
    str x28, [x24, #32]             // prio_j
    ldp x0, x1, [sp, #192]          // bytes_p, bytes_n
    mov x2, x24                     // params*
    add x3, x24, #48                // out {line, col}
    bl p_find_gate_ri_pos
    cbz x0, .pgdf_none
    // Emit `workflow.gates.<trans>.require_if[<item_idx>][.label|.priority|.priority[<j>]]: <words> at line L column C`
    ldr x25, [sp, #144]             // out_msg
    mov x0, x25
    ADDR x1, p_gf_pfx
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #128]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_gf_ri_sep
    bl p_buf_push_c
    mov x0, x25
    mov x1, x27
    bl p_buf_push_u64
    mov x0, x25
    mov w1, #']'
    bl p_buf_push_b
    cmp x26, #1
    b.ne 81f
    mov x0, x25
    ADDR x1, p_gf_dot_lbl
    bl p_buf_push_c
    b 84f
81: cmp x26, #2
    b.ne 82f
    mov x0, x25
    ADDR x1, p_gf_dot_prio
    bl p_buf_push_c
    b 84f
82: cmp x26, #3
    b.ne 84f
    mov x0, x25
    ADDR x1, p_gf_dot_prio
    bl p_buf_push_c
    mov x0, x25
    mov w1, #'['
    bl p_buf_push_b
    mov x0, x25
    mov x1, x28
    bl p_buf_push_u64
    mov x0, x25
    mov w1, #']'
    bl p_buf_push_b
84: mov x0, x25
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
    mov x0, x25
    ldp x1, x2, [sp, #96]
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_ye_at_line
    bl p_buf_push_c
    mov x0, x25
    ldr x1, [x24, #48]
    bl p_buf_push_u64
    mov x0, x25
    ADDR x1, p_ye_col
    bl p_buf_push_c
    mov x0, x25
    ldr x1, [x24, #56]
    bl p_buf_push_u64
    ldr x9, [sp, #152]
    ldr x10, [x24, #48]
    str x10, [x9]
    mov x0, #1
    b .pgdf_ret

.pgdf_none:
    mov x0, #0
.pgdf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// p_find_gate_ri_pos(x0 = bytes_p, x1 = bytes_n, x2 = params*, x3 = u64 out[2]) -> 1 found, 0 none
// params: [0]=trans STR, [16]=item_idx, [24]=subkind (0=item, 1=label, 2=priority, 3=priority[j]), [32]=prio_j
p_find_gate_ri_pos:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = tmp key STR
    // [sp, #112..119] = params*
    // [sp, #120..127] = out[2]
    // [sp, #128..135] = state (0=find trans, 1=find require_if, 2=scan block items, 3=inside target item)
    // [sp, #136..143] = item_cur (current block item index)
    // [sp, #144..151] = ri_indent (indent of `require_if:` line)
    // [sp, #152..159] = item_indent (indent of `-` of target item)
    // [sp, #160..191] = flow items PVEC (for subkind 3)
    mov x19, x0
    add x20, x0, x1
    str x2, [sp, #112]
    str x3, [sp, #120]
    str xzr, [sp, #128]
    str xzr, [sp, #136]
    mov x21, #0                     // line_no
    mov x28, #-1                    // trans_indent
1:  cmp x19, x20
    b.hs 9f
    add x21, x21, #1
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x22, x19                    // raw_p
    mov x23, x0                     // raw_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 11f
    add x19, x19, #1
11: cbz x23, 1b
    sub x9, x23, #1
    ldrb w10, [x22, x9]
    cmp w10, #'\r'
    b.ne 12f
    sub x23, x23, #1
12: mov x24, #0                     // indent
13: cmp x24, x23
    b.hs 1b
    ldrb w9, [x22, x24]
    cmp w9, #' '
    b.ne 14f
    add x24, x24, #1
    b 13b
14: add x25, x22, x24               // content_p
    sub x26, x23, x24               // content_n
    ldrb w9, [x25]
    cmp w9, #'#'
    b.eq 1b
    ldr x27, [sp, #128]
    cbnz x27, 2f
    // state 0: find transition key
    cmp x24, #2
    b.lo 1b
    mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x1, x0
    mov x0, x25
    add x2, sp, #96
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #96]
    ldr x9, [sp, #112]
    ldp x2, x3, [x9, #0]
    bl p_memeq
    cbz x0, 1b
    mov x28, x24
    mov x9, #1
    str x9, [sp, #128]
    b 1b
2:  cmp x27, #1
    b.ne 3f
    // state 1: find `require_if:`
    cmp x24, x28
    b.ls 9f
    mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x27, x0                     // c
    mov x0, x25
    mov x1, x27
    add x2, sp, #96
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #96]
    ADDR x2, p_lit_require_if
    bl p_memeq_c
    cbz x0, 1b
    str x24, [sp, #144]             // ri_indent
    // Check inline `[` vs block items
    add x9, x27, #1
    add x10, x25, x9
    sub x11, x26, x9
    mov x12, #0
21: cmp x12, x11
    b.hs 23f
    ldrb w13, [x10, x12]
    cmp w13, #' '
    b.eq 211f
    cmp w13, #'\t'
    b.ne 22f
211: add x12, x12, #1
    b 21b
22: cmp w13, #'#'
    b.eq 23f
    cmp w13, #'['
    b.ne 9f
    // Inline flow list `require_if: [...]`: split items and locate item_idx
    add x9, x24, x27
    add x9, x9, #1
    add x9, x9, x12                 // byte offset of '[' in raw_p
    add x0, x22, x9
    sub x1, x23, x9
    add x2, sp, #160
    stp xzr, xzr, [x2]
    str xzr, [x2, #16]
    bl p_split_flow_items_pos
    cbz x0, 9f
    ldr x10, [sp, #112]
    ldr x11, [x10, #16]             // item_idx
    ldr x12, [sp, #168]             // count
    cmp x11, x12
    b.hs 9f
    ldr x13, [sp, #160]
    mov x14, #24
    madd x13, x11, x14, x13         // {where in the list, STR}
    ldp x0, x1, [x13, #8]
    sub x15, x0, x22                // byte offset of item in raw_p
    ldr x14, [x10, #24]             // subkind
    cbnz x14, .pfri_flow_sub
    mov x0, x22
    mov x1, x15
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
23: mov x9, #2
    str x9, [sp, #128]
    str xzr, [sp, #136]
    b 1b
3:  cmp x27, #2
    b.ne 4f
    // state 2: scan block `- ` items under require_if
    ldr x9, [sp, #144]
    cmp x24, x9
    b.lo 9f
    ldrb w9, [x25]
    cmp w9, #'-'
    b.ne 1b
    cmp x26, #2
    b.lo 1b
    ldrb w9, [x25, #1]
    cmp w9, #' '
    b.ne 1b
    ldr x10, [sp, #136]             // item_cur
    ldr x11, [sp, #112]
    ldr x12, [x11, #16]             // target item_idx
    cmp x10, x12
    b.eq 32f
    add x10, x10, #1
    str x10, [sp, #136]
    b 1b
32: // Found target item `- <rest>`!
    str x24, [sp, #152]             // item_indent
    // Advance past `-` and spaces to first non-space byte on this line
    mov x10, #1
33: cmp x10, x26
    b.hs 9f
    ldrb w11, [x25, x10]
    cmp w11, #' '
    b.ne 34f
    add x10, x10, #1
    b 33b
34: add x15, x24, x10               // byte offset of item content in raw_p
    ldr x11, [sp, #112]
    ldr x14, [x11, #24]             // subkind
    cbnz x14, 35f
    // subkind 0 (item site)
    mov x0, x22
    mov x1, x15
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
35: // subkind 1/2/3: check if inline flow map `{...}` on this line
    ldrb w9, [x22, x15]
    cmp w9, #'{'
    b.ne 36f
    add x0, x22, x15
    sub x1, x23, x15
.pfri_flow_sub:
    // Search inside flow map x0[0..x1] (inside raw_p at line x21) for `label:` or `priority:`
    // x14 = subkind (1=label, 2=priority, 3=priority[j])
    mov x25, x0                     // map_p
    mov x26, x1                     // map_n
    // Simple scan for field key at depth 1 inside `{...}`
    ldr x11, [sp, #112]
    ldr x27, [x11, #24]             // subkind
    mov x10, #1                     // pos inside `{...}`
    mov x12, #0                     // depth
351: cmp x10, x26
    b.hs 9f
    ldrb w13, [x25, x10]
    cmp w13, #'['
    b.eq 3511f
    cmp w13, #'{'
    b.ne 3512f
3511: add x12, x12, #1
    add x10, x10, #1
    b 351b
3512: cmp w13, #']'
    b.eq 3513f
    cmp w13, #'}'
    b.ne 3514f
3513: cbz x12, 9f
    sub x12, x12, #1
    add x10, x10, #1
    b 351b
3514: cbnz x12, 3519f
    // At depth 0 inside outer `{...}`: check if `label` or `priority` starts at x10
    cmp x27, #1
    b.ne 352f
    add x0, x25, x10
    sub x1, x26, x10
    cmp x1, #6
    b.lo 3519f
    ADDR x2, p_lit_label
    mov x1, #5
    str x10, [sp, #144]
    bl p_memeq_c
    ldr x10, [sp, #144]
    mov x12, #0
    cbz x0, 3519f
    add x10, x10, #5
    b 353f
352: add x0, x25, x10
    sub x1, x26, x10
    cmp x1, #9
    b.lo 3519f
    ADDR x2, p_lit_priority
    mov x1, #8
    str x10, [sp, #144]
    bl p_memeq_c
    ldr x10, [sp, #144]
    mov x12, #0
    cbz x0, 3519f
    add x10, x10, #8
353: // Must be followed by optional spaces + `:`
    cmp x10, x26
    b.hs 9f
    ldrb w13, [x25, x10]
    cmp w13, #' '
    b.ne 354f
    add x10, x10, #1
    b 353b
354: cmp w13, #':'
    b.ne 3519f
    add x10, x10, #1
355: cmp x10, x26
    b.hs 9f
    ldrb w13, [x25, x10]
    cmp w13, #' '
    b.ne 356f
    add x10, x10, #1
    b 355b
356: // Value starts at x25 + x10!
    add x15, x25, x10
    cmp x27, #3
    b.eq 357f
    sub x1, x15, x22
    mov x0, x22
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
357: // subkind 3: split flow list `[...]` starting at x15 and pick prio_j!
    ldrb w13, [x15]
    cmp w13, #'['
    b.ne 9f
    mov x0, x15
    sub x1, x26, x10
    add x2, sp, #160
    stp xzr, xzr, [x2]
    str xzr, [x2, #16]
    bl p_split_flow_items_pos
    cbz x0, 9f
    ldr x11, [sp, #112]
    ldr x12, [x11, #32]             // prio_j
    ldr x13, [sp, #168]
    cmp x12, x13
    b.hs 9f
    ldr x14, [sp, #160]
    mov x9, #24
    madd x14, x12, x9, x14
    ldr x0, [x14, #8]
    sub x1, x0, x22
    mov x0, x22
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
3519: add x10, x10, #1
    b 351b
36: // Block map item: check first field on the `- key: val` line itself, then subsequent lines (state 3)
    mov x9, #3
    str x9, [sp, #128]
    add x25, x22, x15
    sub x26, x23, x15
    b 41f
4:  // state 3: inside block ConditionalGate fields
    ldr x9, [sp, #152]
    cmp x24, x9
    b.ls 9f
41: mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x27, x0                     // c
    mov x0, x25
    mov x1, x27
    add x2, sp, #96
    bl p_unquote_key_tok
    ldr x11, [sp, #112]
    ldr x14, [x11, #24]             // subkind
    ADDR x2, p_lit_label
    cmp x14, #1
    b.eq 42f
    ADDR x2, p_lit_priority
42: ldp x0, x1, [sp, #96]
    bl p_memeq_c
    cbz x0, 1b
    add x9, x27, #1
    add x10, x25, x9
    sub x11, x26, x9
    mov x12, #0
43: cmp x12, x11
    b.hs 9f
    ldrb w13, [x10, x12]
    cmp w13, #' '
    b.ne 44f
    add x12, x12, #1
    b 43b
44: add x15, x10, x12               // val start ptr
    ldr x9, [sp, #112]
    ldr x14, [x9, #24]
    cmp x14, #3
    b.eq 45f
    sub x1, x15, x22
    mov x0, x22
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
45: // subkind 3 on block priority: [...]
    ldrb w13, [x15]
    cmp w13, #'['
    b.ne 9f
    mov x0, x15
    sub x1, x11, x12
    add x2, sp, #160
    stp xzr, xzr, [x2]
    str xzr, [x2, #16]
    bl p_split_flow_items_pos
    cbz x0, 9f
    ldr x11, [sp, #112]
    ldr x12, [x11, #32]
    ldr x13, [sp, #168]
    cmp x12, x13
    b.hs 9f
    ldr x14, [sp, #160]
    mov x9, #24
    madd x14, x12, x9, x14
    ldr x0, [x14, #8]
    sub x1, x0, x22
    mov x0, x22
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #120]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// p_find_gate_ra_pos(x0 = bytes_p, x1 = bytes_n, x2 = trans_p, x3 = trans_n, x4 = u64 out[2] {line, col}) -> 1 found, 0 none
// Finds the 1-based (line, char_col) of the `[` (inline) or `-` (block) of `require_all:` under `trans` in block YAML.
p_find_gate_ra_pos:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = key STR
    // [sp, #112..119] = trans_p
    // [sp, #120..127] = trans_n
    // [sp, #128..135] = out[2]
    // [sp, #136..143] = state (0=find trans, 1=find require_all, 2=find block '-')
    mov x19, x0
    add x20, x0, x1
    stp x2, x3, [sp, #112]
    str x4, [sp, #128]
    str xzr, [sp, #136]
    mov x21, #0                     // line_no
    mov x28, #-1                    // trans_indent
1:  cmp x19, x20
    b.hs 9f
    add x21, x21, #1
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x22, x19                    // raw_p
    mov x23, x0                     // raw_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 11f
    add x19, x19, #1
11: cbz x23, 1b
    sub x9, x23, #1
    ldrb w10, [x22, x9]
    cmp w10, #'\r'
    b.ne 12f
    sub x23, x23, #1
12: mov x24, #0                     // indent
13: cmp x24, x23
    b.hs 1b
    ldrb w9, [x22, x24]
    cmp w9, #' '
    b.ne 14f
    add x24, x24, #1
    b 13b
14: add x25, x22, x24               // content_p
    sub x26, x23, x24               // content_n
    ldrb w9, [x25]
    cmp w9, #'#'
    b.eq 1b
    ldr x27, [sp, #136]
    cbnz x27, 2f
    // state 0: match transition key at indent >= 2
    cmp x24, #2
    b.lo 1b
    mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x1, x0
    mov x0, x25
    add x2, sp, #96
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #112]
    bl p_memeq
    cbz x0, 1b
    mov x28, x24
    mov x9, #1
    str x9, [sp, #136]
    b 1b
2:  cmp x27, #1
    b.ne 3f
    cmp x24, x28
    b.ls 9f
    mov x0, x25
    mov x1, x26
    bl p_find_colon_line
    tbnz x0, #63, 1b
    mov x27, x0                     // c
    mov x0, x25
    mov x1, x27
    add x2, sp, #96
    bl p_unquote_key_tok
    ldp x0, x1, [sp, #96]
    ADDR x2, p_lit_require_all
    bl p_memeq_c
    cbz x0, 1b
    // Check inline `[` vs block below
    add x9, x27, #1
    add x10, x25, x9
    sub x11, x26, x9
    mov x12, #0
21: cmp x12, x11
    b.hs 22f
    ldrb w13, [x10, x12]
    cmp w13, #' '
    b.eq 211f
    cmp w13, #'\t'
    b.ne 22f
211: add x12, x12, #1
    b 21b
22: cmp x12, x11
    b.hs 23f
    ldrb w13, [x10, x12]
    cmp w13, #'#'
    b.eq 23f
    cmp w13, #'['
    b.ne 9f
    add x1, x24, x27
    add x1, x1, #1
    add x1, x1, x12
    mov x0, x22
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #128]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
23: mov x9, #2
    str x9, [sp, #136]
    b 1b
3:  // state 2: first block `-` item
    ldrb w9, [x25]
    cmp w9, #'-'
    b.ne 9f
    mov x0, x22
    mov x1, x24
    bl p_utf8_chars
    add x0, x0, #1
    ldr x9, [sp, #128]
    stp x21, x0, [x9]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_only_open(x0 = p, x1 = n) -> 1 if nothing is wrong in this text but a bracket of its last line that is never closed: lines `key: word` with
// keys that aren't br's, blank lines and comments, and then `key: [..` or `key: {..` of plain words, commas and brackets. Else 0. What br says of
// other broken files depends on what its readers of the policy meet first, and isn't known here. Changes x0-x17
p_only_open:
    add x1, x0, x1                  // the end
    mov x2, x0
1:  cmp x2, x1                      // a line begins
    b.hs 8f
    ldrb w3, [x2]
    cmp w3, #'\n'
    b.ne 2f
    add x2, x2, #1
    b 1b
2:  cmp w3, #'#'
    b.ne 4f
3:  add x2, x2, #1                  // a comment
    cmp x2, x1
    b.hs 8f
    ldrb w3, [x2]
    cmp w3, #'\n'
    b.ne 3b
    b 1b
4:  mov x4, x2                      // the key
41: orr w5, w3, #0x20
    sub w5, w5, #'a'
    cmp w5, #26
    b.hs 42f
    add x2, x2, #1
    cmp x2, x1
    b.hs 8f
    ldrb w3, [x2]
    b 41b
42: cmp w3, #':'
    b.ne 8f
    sub x5, x2, x4
    cbz x5, 8f
    cmp x5, #8                      // "workflow", and the names of the others have a line below in them
    b.eq 8f
    add x2, x2, #1
    cmp x2, x1
    b.hs 8f
    ldrb w3, [x2]
    cmp w3, #' '
    b.ne 8f
    add x2, x2, #1
    cmp x2, x1
    b.hs 8f
    ldrb w3, [x2]
    cmp w3, #'['
    b.eq 6f
    cmp w3, #'{'
    b.eq 6f
5:  orr w5, w3, #0x20               // its word
    sub w5, w5, #'a'
    cmp w5, #26
    b.lo 51f
    sub w5, w3, #'0'
    cmp w5, #10
    b.hs 8f
51: add x2, x2, #1
    cmp x2, x1
    b.hs 8f
    ldrb w3, [x2]
    cmp w3, #'\n'
    b.eq 1b
    b 5b
6:  mov x6, #0                      // how many are open
7:  cmp x2, x1
    b.hs 79f
    ldrb w3, [x2], #1
    cmp w3, #'['
    b.eq 71f
    cmp w3, #'{'
    b.eq 71f
    cmp w3, #']'
    b.eq 72f
    cmp w3, #'}'
    b.eq 72f
    cmp w3, #','
    b.eq 7b
    cmp w3, #' '
    b.eq 7b
    orr w5, w3, #0x20
    sub w5, w5, #'a'
    cmp w5, #26
    b.lo 7b
    sub w5, w3, #'0'
    cmp w5, #10
    b.lo 7b
    cmp w3, #'\n'                   // the last line, but for more line ends
    b.ne 8f
    b 79f
71: add x6, x6, #1
    b 7b
72: subs x6, x6, #1
    b.le 8f
    b 7b
79: cbz x6, 8f
    cmp x2, x1
    b.ne 8f
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// p_diagnose_policy_err(x0 = bytes_p, x1 = bytes_n, x2 = abs_path STR*, x3 = parsed_doc_or_0) -> exit code 7 or NOT_MINE
p_diagnose_policy_err:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = buf1 PVEC (yaml syntax / top)
    // [sp, #128..159] = buf2 PVEC (req_fields fault)
    // [sp, #160..191] = buf3 PVEC (gates fault)
    // [sp, #192..223] = final_msg PVEC
    // [sp, #224..239] = line_top, line_rf, line_g (store 224, 232)
    mov x19, x0                     // bytes_p
    mov x20, x1                     // bytes_n
    mov x21, x2                     // abs_path STR*
    mov x22, x3                     // doc or 0

    add x23, sp, #96
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl p_diagnose_yaml_bytes
    cbnz x0, .pdpe_emit_buf1

    // Collect top-level fault, req_fields fault, gates fault and pick earliest line!
    mov x24, #-1                    // best_line (unsigned max)
    mov x25, #0                     // best_buf PVEC*

    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #224
    bl p_check_top_lines
    cbz x0, 1f
    ldr x24, [sp, #224]
    mov x25, x23
1:  add x26, sp, #128
    stp xzr, xzr, [x26]
    str xzr, [x26, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x26
    add x3, sp, #232
    bl p_diagnose_req_fields_fault
    cbz x0, 2f
    ldr x9, [sp, #232]
    cmp x9, x24
    b.hs 2f
    mov x24, x9
    mov x25, x26
2:  add x27, sp, #160
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x22
    mov x3, x27
    add x4, sp, #232
    bl p_diagnose_gates_fault
    cbz x0, 3f
    ldr x9, [sp, #232]
    cmp x9, x24
    b.hs 3f
    mov x24, x9
    mov x25, x27
3:  cbnz x25, .pdpe_emit
    cbnz x22, 4f
    // Not a YAML file at all: what config.yaml's reader says of such a text, where that is sure
    mov x0, x19
    mov x1, x20
    bl p_only_open
    cbz x0, 4f
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl SYM(yaml_diagnose_error)
    cbnz x0, .pdpe_emit_buf1
4:  mov x0, #NOT_MINE
    b .pdpe_ret

.pdpe_emit_buf1:
    mov x25, x23
.pdpe_emit:
    add x26, sp, #192
    stp xzr, xzr, [x26]
    str xzr, [x26, #16]
    mov x0, x26
    ADDR x1, p_cfg_fail_parse
    bl p_buf_push_c
    mov x0, x26
    ldp x1, x2, [x21]               // abs_path
    bl p_buf_push
    mov x0, x26
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
    mov x0, x26
    ldp x1, x2, [x25, #PV_PTR]
    bl p_buf_push
    ldp x0, x1, [x26, #PV_PTR]
    bl SYM(error_config)
.pdpe_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// ---- Main Policy Loader: policy_load / policy_load_quiet

// p_policy_load_impl(x0 = const SETUP *setup, x1 = emit [0 quiet, 1 emit+warn], x2 = POLICY **out):
// Returns 0 ok, >0 emitted exit status (or 1 in quiet mode), or NOT_MINE.
#define PLI_FRAME (256 + STAT_STRUCT)
p_policy_load_impl:
    sub sp, sp, #PLI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = rel_policy_path STR
    // [sp, #112..127] = abs_policy_path STR
    // [sp, #128..143] = file_bytes STR
    // [sp, #144..175] = doc YAML_NODE (32B)
    // [sp, #176..207] = unk_vec PVEC (32B)
    // [sp, #208..215] = emit
    // [sp, #216..223] = POLICY **out
    // [sp, #224..231] = open_fd
    // [sp, #232..247] = tmp STR
    // [sp, #256..]    = STAT_STRUCT
    mov x19, x0                     // setup
    str x1, [sp, #208]              // emit
    str x2, [sp, #216]              // out

    // Build <SU_DIR>/policy.yaml
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, p_lit_policy_yaml
    mov x3, #11
    add x4, sp, #96
    bl p_path_join

    // Stat policy.yaml (follows symlinks; ENOENT/ENOTDIR -> empty default policy!)
    ldr x0, [sp, #96]
    add x1, sp, #256
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq .pli_empty
    cmn x0, #E_NOTDIR
    b.eq .pli_empty
    tbnz x0, #63, .pli_io_err

    // Resolve canonical path for errors & warnings
    ldr x0, [sp, #96]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbz x0, 0f
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #112]
0:  // Check if directory -> EISDIR (os error 21)
    add x9, sp, #256
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 1f
    mov x0, #-E_ISDIR
    b .pli_io_err
1:  cmp w10, #S_IFREG
    b.ne .pli_nm
    // Open & read/mmap file
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .pli_io_err
    mov x20, x0                     // fd
    str x20, [sp, #224]
    add x1, sp, #256
    bl SYM(sys_fstat)
    tbnz x0, #63, .pli_close_io
    ldr x21, [sp, #(256 + STAT_SIZE_OFF)]
    stp xzr, xzr, [sp, #128]
    cbz x21, 2f
    mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, .pli_close_io
    stp x0, x21, [sp, #128]
2:  mov x0, x20
    bl SYM(sys_close)

    // Validate UTF-8
    ldp x0, x1, [sp, #128]
    cbz x1, .pli_empty
    bl SYM(k_utf8)
    cbnz x0, 3f
    ldr x9, [sp, #208]
    cbz x9, .pli_quiet_err
    ADDR x0, p_io_utf8
    mov x1, #p_io_utf8_len
    bl SYM(error_io)
    b .pli_ret

3:  // Parse YAML with yaml_parse_policy (allows dup keys in BTreeMaps)
    ldp x0, x1, [sp, #128]
    add x2, sp, #144
    bl SYM(yaml_parse_policy)
    cbnz x0, .pli_parse_fail

    // Reject duplicate top-level plain string keys (workflow/close_policy/allow_bypass/etc.)
    ldr x9, [sp, #(144 + YN_KIND)]
    cmp x9, #YAML_NULL
    b.eq .pli_empty
    cmp x9, #YAML_MAP
    b.ne .pli_parse_fail_doc

    // Check duplicate top-level keys in doc
    ldp x20, x21, [sp, #(144 + YN_DATA)]
    mov x22, #0
31: cmp x22, x21
    b.hs 4f
    mov x23, #0
32: cmp x23, x22
    b.hs 33f
    lsl x9, x23, #6
    add x10, x20, x9
    lsl x11, x22, #6
    add x12, x20, x11
    ldp x0, x1, [x10, #YE_KEY_P]
    ldp x2, x3, [x12, #YE_KEY_P]
    bl p_memeq
    cbnz x0, .pli_parse_fail_doc
    add x23, x23, #1
    b 32b
33: add x22, x22, #1
    b 31b

4:  // Allocate POLICY and populate from AST
    bl p_new_empty_policy
    mov x24, x0                     // pol
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x24, #POL_ABS_PATH]
    ldp x20, x21, [sp, #(144 + YN_DATA)]
    mov x22, #0
41: cmp x22, x21
    b.hs 5f
    lsl x9, x22, #6
    add x23, x20, x9                // YAML_ENTRY*
    ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_allow_bypass
    bl p_memeq_c
    cbz x0, 42f
    add x9, x23, #YE_VAL
    ldr x10, [x9, #YN_KIND]
    cmp x10, #YAML_NULL
    b.eq 44f
    cmp x10, #YAML_BOOL
    b.ne .pli_parse_fail_doc
    ldr x11, [x9, #YN_DATA]
    str x11, [x24, #POL_ALLOW_BYPASS]
    b 44f
42: ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_close_policy
    bl p_memeq_c
    cbz x0, 43f
    add x0, x23, #YE_VAL
    mov x1, x24
    bl p_parse_close_policy
    cbz x0, .pli_parse_fail_doc
    b 44f
43: ldp x0, x1, [x23, #YE_KEY_P]
    ADDR x2, p_lit_workflow
    bl p_memeq_c
    cbz x0, 44f
    add x0, x23, #YE_VAL
    mov x1, x24
    bl p_parse_workflow
    cbz x0, .pli_parse_fail_doc
44: add x22, x22, #1
    b 41b

5:  // Post-parse validators in br's exact order:
    // 1. capacity, 2. required_fields, 3. class_transitions, 4. entry_routes
    mov x0, x24
    ldr x1, [sp, #208]
    bl p_validate_workflow_capacity
    cbnz x0, .pli_ret
    mov x0, x24
    ldr x1, [sp, #208]
    bl p_validate_required_fields
    cbnz x0, .pli_ret
    mov x0, x24
    ldr x1, [sp, #208]
    bl p_validate_class_transitions
    cbnz x0, .pli_ret
    mov x0, x24
    ldr x1, [sp, #208]
    bl p_validate_entry_routes
    cbnz x0, .pli_ret

    // Walk unknown keys (GH #515)
    add x25, sp, #176               // unk_vec PVEC
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    add x0, sp, #144
    mov w1, #PN_DOCUMENT
    ADDR x2, p_lit_empty
    mov x3, #0
    mov x4, x25
    bl p_walk_unknown
    ldp x0, x1, [x25, #PV_PTR]
    bl p_sort_dedup_strs
    ldr x9, [x25, #PV_PTR]
    stp x9, x0, [x24, #POL_UNKNOWN]

    // Emit GH #515 warning if emit != 0
    ldr x9, [sp, #208]
    cbz x9, 6f
    mov x0, x24
    bl SYM(policy_warn_unknown)
6:  ldr x9, [sp, #216]
    cbz x9, 61f
    str x24, [x9]
61: mov x0, #0
    b .pli_ret

.pli_empty:
    bl p_new_empty_policy
    ldr x9, [sp, #216]
    cbz x9, 62f
    str x0, [x9]
62: mov x0, #0
    b .pli_ret

.pli_close_io:
    mov x21, x0
    ldr x0, [sp, #224]
    bl SYM(sys_close)
    mov x0, x21
.pli_io_err:
    ldr x9, [sp, #208]
    cbz x9, .pli_quiet_err
    add x1, sp, #232
    bl SYM(error_os)
    cbnz x0, .pli_nm
    ldp x0, x1, [sp, #232]
    bl SYM(error_io)
    b .pli_ret

.pli_parse_fail:
    ldr x9, [sp, #208]
    cbz x9, .pli_quiet_err
    ldp x0, x1, [sp, #128]
    add x2, sp, #112
    mov x3, #0
    bl p_diagnose_policy_err
    b .pli_ret

.pli_parse_fail_doc:
    ldr x9, [sp, #208]
    cbz x9, .pli_quiet_err
    ldp x0, x1, [sp, #128]
    add x2, sp, #112
    add x3, sp, #144
    bl p_diagnose_policy_err
    b .pli_ret

.pli_quiet_err:
    mov x0, #1
    b .pli_ret
.pli_nm:
    mov x0, #NOT_MINE
.pli_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PLI_FRAME
    ret

// int64_t policy_load(const SETUP *setup, POLICY **out)
FN(policy_load)
    mov x2, x1
    mov x1, #1
    b p_policy_load_impl
END(policy_load)

// int64_t policy_load_quiet(const SETUP *setup, POLICY **out)
FN(policy_load_quiet)
    mov x2, x1
    mov x1, #0
    b p_policy_load_impl
END(policy_load_quiet)


// ============================================================================
// Section 5: Status Groups & Workflow Statuses (S41.4, S100.3)
// ============================================================================

// uint64_t policy_is_strict(const POLICY *pol)
FN(policy_is_strict)
    cbz x0, 1f
    ldr x0, [x0, #POL_STRICT]
    ret
1:  mov x0, #0
    ret
END(policy_is_strict)

// uint64_t policy_statuses(const POLICY *pol, const STR **out)
FN(policy_statuses)
    cbz x0, 1f
    ldp x2, x3, [x0, #POL_STATUSES]
    cbz x1, 0f
    str x2, [x1]
0:  mov x0, x3
    ret
1:  cbz x1, 2f
    str xzr, [x1]
2:  mov x0, #0
    ret
END(policy_statuses)

// uint64_t policy_status_stage(const POLICY *pol, const STR *status):
// Rollup rank of status (sqlite.rs::derived_rollup, S4.6):
//   - If pol != NULL && pol->nstatuses > 0:
//       1-based index of first match in pol->statuses after Unicode trim + to_lowercase;
//       0 if unlisted (ranks lowest; ties resolve lexicographically by caller).
//   - Else (pol == NULL or workflow.statuses empty):
//       built-in ladder: draft=1, deferred=2, open=3, blocked=4, in_progress=5, else 0.
FN(policy_status_stage)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = status trimmed STR
    // [sp, #80..95]   = norm_st STR
    // [sp, #96..111]  = cand trimmed STR
    // [sp, #112..127] = cand norm STR
    cbz x1, 8f
    mov x19, x0                     // pol
    ldp x0, x1, [x1]                // status->p, status->n
    add x2, sp, #64
    bl p_trim_uni
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl SYM(policy_uni_lower)        // [sp, #80] = norm_st

    cbz x19, 5f
    ldp x20, x21, [x19, #POL_STATUSES]
    cbz x21, 5f

    // Custom workflow.statuses order: first matching position (1-based), else 0
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl p_trim_uni
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl SYM(policy_uni_lower)
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #80]
    bl p_memeq
    cbnz x0, 2f
    add x22, x22, #1
    b 1b
2:  add x0, x22, #1
    b 9f

5:  // Built-in ladder: draft=1, deferred=2, open=3, blocked=4, in_progress=5, else 0
    ldp x23, x24, [sp, #80]
    mov x0, x23
    mov x1, x24
    ADDR x2, p_lit_draft
    bl p_memeq_c
    cbnz x0, 51f
    mov x0, x23
    mov x1, x24
    ADDR x2, p_lit_deferred
    bl p_memeq_c
    cbnz x0, 52f
    mov x0, x23
    mov x1, x24
    ADDR x2, p_lit_open
    bl p_memeq_c
    cbnz x0, 53f
    mov x0, x23
    mov x1, x24
    ADDR x2, p_lit_blocked
    bl p_memeq_c
    cbnz x0, 54f
    mov x0, x23
    mov x1, x24
    ADDR x2, p_lit_in_progress
    bl p_memeq_c
    cbnz x0, 55f
8:  mov x0, #0
    b 9f
51: mov x0, #1
    b 9f
52: mov x0, #2
    b 9f
53: mov x0, #3
    b 9f
54: mov x0, #4
    b 9f
55: mov x0, #5
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(policy_status_stage)

// uint64_t policy_status_declared(const POLICY *pol, const uint8_t *st, uint64_t n)
FN(policy_status_declared)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    cbz x0, 8f
    ldp x19, x20, [x0, #POL_STATUSES]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x9, x19, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, x21
    mov x3, x22
    bl p_uni_ci_eq
    cbnz x0, 7f
    add x23, x23, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(policy_status_declared)

// uint64_t policy_allows_status(const POLICY *pol, const uint8_t *st, uint64_t n)
FN(policy_allows_status)
    cbz x0, 1f
    ldr x3, [x0, #POL_STRICT]
    cbz x3, 1f
    ldr x3, [x0, #POL_NSTATUSES]
    cbz x3, 1f
    b SYM(policy_status_declared)
1:  mov x0, #1
    ret
END(policy_allows_status)

// p_push_strs_csv(x0 = PVEC *buf, x1 = const STR *items, x2 = count)
p_push_strs_csv:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    mov x0, x19
    ADDR x1, p_lit_comma_sp
    bl p_buf_push_c
2:  mov x0, x19
    add x9, x20, x22, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    add x22, x22, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t policy_validate_status(const POLICY *pol, const uint8_t *st, uint64_t n)
FN(policy_validate_status)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(policy_allows_status)
    cbnz x0, 8f
    add x22, sp, #48                // reason PVEC (32B)
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    mov x0, x22
    ADDR x1, p_st_err1
    bl p_buf_push_c
    mov x0, x22
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x22
    ADDR x1, p_st_err2
    bl p_buf_push_c
    mov x0, x22
    ldp x1, x2, [x19, #POL_STATUSES]
    bl p_push_strs_csv
    mov x0, x22
    mov w1, #'.'
    bl p_buf_push_b
    ADDR x0, p_lit_status
    mov x1, x22
    bl p_err_val
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(policy_validate_status)

// int64_t policy_ready_statuses(const POLICY *pol, const STR **out, uint64_t *count_out, uint64_t *is_default_out)
FN(policy_ready_statuses)
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = group PVEC of STR
    // [sp, #128..159] = unknown PVEC of STR (or err_buf)
    // [sp, #160..175] = tmp trimmed STR
    // [sp, #176..191] = tmp lowered STR
    // [sp, #192..199] = count_out
    // [sp, #200..207] = is_default_out
    mov x19, x0                     // pol
    mov x20, x1                     // out
    str x2, [sp, #192]
    str x3, [sp, #200]

    add x21, sp, #96                // group PVEC
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    cbz x19, .prs_def
    ldp x22, x23, [x19, #POL_READY_GRP]
    cbz x23, .prs_def
    mov x24, #0                     // i
1:  cmp x24, x23
    b.hs 2f
    add x9, x22, x24, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #160
    bl p_trim_uni
    ldp x0, x1, [sp, #160]
    cbz x1, 15f
    add x2, sp, #176
    bl SYM(policy_uni_lower)
    // Dedup against group PVEC
    ldp x25, x26, [x21, #PV_PTR]
    mov x27, #0
11: cmp x27, x26
    b.hs 12f
    add x9, x25, x27, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #176]
    bl p_memeq
    cbnz x0, 15f
    add x27, x27, #1
    b 11b
12: mov x0, x21
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #176]
    stp x9, x10, [x0]
15: add x24, x24, #1
    b 1b

2:  // If pol.ready_group non-empty && strict && statuses non-empty: check every item in group is declared
    ldr x9, [x19, #POL_STRICT]
    cbz x9, 3f
    ldr x9, [x19, #POL_NSTATUSES]
    cbz x9, 3f
    add x28, sp, #128               // unknown PVEC of STR
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    ldp x25, x26, [x21, #PV_PTR]
    mov x24, #0
21: cmp x24, x26
    b.hs 25f
    add x9, x25, x24, lsl #4
    ldp x1, x2, [x9]
    mov x0, x19
    bl SYM(policy_status_declared)
    cbnz x0, 22f
    mov x0, x28
    mov x1, #16
    bl p_vec_push
    add x9, x25, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
22: add x24, x24, #1
    b 21b
25: ldp x25, x26, [x28, #PV_PTR]
    cbz x26, 3f
    // Build error reason into x21 (reuse PVEC safely since we return error)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x0, x21
    ADDR x1, p_rdy_err1
    bl p_buf_push_c
    mov x0, x21
    mov x1, x25
    mov x2, x26
    bl p_push_strs_csv
    mov x0, x21
    ADDR x1, p_rdy_err2
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #POL_STATUSES]
    bl p_push_strs_csv
    mov x0, x21
    mov w1, #'.'
    bl p_buf_push_b
    ADDR x0, p_fld_wf_rdy
    mov x1, x21
    bl p_err_val
    b .prs_ret

3:  ldp x25, x26, [x21, #PV_PTR]
    cbz x26, .prs_def
    // is_default = (count == 1 && group[0] == "open")
    mov x27, #0
    cmp x26, #1
    b.ne 35f
    ldp x0, x1, [x25]
    ADDR x2, p_lit_open
    bl p_memeq_c
    mov x27, x0
35: cbz x20, 36f
    str x25, [x20]
36: ldr x9, [sp, #192]
    cbz x9, 37f
    str x26, [x9]
37: ldr x9, [sp, #200]
    cbz x9, 38f
    str x27, [x9]
38: mov x0, #0
    b .prs_ret

.prs_def:
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, p_lit_open
    mov x10, #4
    stp x9, x10, [x0]
    cbz x20, 41f
    str x0, [x20]
41: ldr x9, [sp, #192]
    cbz x9, 42f
    mov x10, #1
    str x10, [x9]
42: ldr x9, [sp, #200]
    cbz x9, 43f
    mov x10, #1
    str x10, [x9]
43: mov x0, #0
.prs_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret
END(policy_ready_statuses)

// ============================================================================
// Section 6: Transitions, Class Transitions & Entry Routes (S100)
// ============================================================================

// p_has_ascii_str(x0 = p, x1 = n, x2 = const STR *list, x3 = count) -> 1 or 0
p_has_ascii_str:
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
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, x19
    mov x3, x20
    bl p_ascii_ci_eq
    cbnz x0, 7f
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

// p_has_uni_str(x0 = p, x1 = n, x2 = const STR *list, x3 = count) -> 1 or 0
p_has_uni_str:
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
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, x19
    mov x3, x20
    bl p_uni_ci_eq
    cbnz x0, 7f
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

// p_merge_ascii_strs(x0 = PVEC *out, x1 = const STR *src, x2 = count)
p_merge_ascii_strs:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    add x9, x20, x22, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x19, #PV_PTR]
    bl p_has_ascii_str
    cbnz x0, 2f
    mov x0, x19
    mov x1, #16
    bl p_vec_push
    add x9, x20, x22, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
2:  add x22, x22, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t policy_check_transition(const POLICY *pol, const STR *from, const STR *to, const STR *issue_type)
FN(policy_check_transition)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = allowed PVEC of STR
    // [sp, #128..159] = err_buf PVEC of bytes
    // [sp, #160..167] = issue_type STR*
    cbz x0, .pct_ok
    ldr x9, [x0, #POL_STRICT]
    cbz x9, .pct_ok
    ldr x9, [x0, #POL_NTRANS]
    cbz x9, .pct_ok
    mov x19, x0                     // pol
    ldp x20, x21, [x1]              // from
    ldp x22, x23, [x2]              // to
    str x3, [sp, #160]              // issue_type*

    // Same status (ASCII ci) -> allowed
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x23
    bl p_ascii_ci_eq
    cbnz x0, .pct_ok

    // allowed = merged(targets_of(from), targets_of("any"))
    add x24, sp, #96
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl p_trans_has_key
    cbz x0, 1f
    ldp x1, x2, [x0, #PE_TARGETS]
    mov x0, x24
    bl p_merge_ascii_strs
1:  mov x0, x19
    ADDR x1, p_lit_any
    mov x2, #3
    bl p_trans_has_key
    cbz x0, 2f
    ldp x1, x2, [x0, #PE_TARGETS]
    mov x0, x24
    bl p_merge_ascii_strs
2:  mov x0, x22
    mov x1, x23
    ldp x2, x3, [x24, #PV_PTR]
    bl p_has_ascii_str
    cbnz x0, .pct_ok

    // Check class_transitions if issue_type is provided and non-empty
    ldr x9, [sp, #160]
    cbz x9, 5f
    ldp x25, x26, [x9]              // kind_p, kind_n
    cbz x26, 5f
    ldp x27, x28, [x19, #POL_CTRANS]
    str x28, [sp, #168]             // nctrans
    mov x28, #0                     // idx
3:  ldr x9, [sp, #168]
    cmp x28, x9
    b.hs 5f
    mov x9, #PC_SIZE
    madd x10, x28, x9, x27
    ldp x0, x1, [x10, #PC_TYPE]
    mov x2, x25
    mov x3, x26
    bl p_uni_ci_eq
    cbz x0, 4f
    mov x9, #PC_SIZE
    madd x10, x28, x9, x27
    ldp x0, x1, [x10, #PC_FROM]
    mov x2, x20
    mov x3, x21
    bl p_uni_ci_eq
    cbz x0, 4f
    mov x9, #PC_SIZE
    madd x10, x28, x9, x27
    ldp x0, x1, [x10, #PC_TO]
    mov x2, x22
    mov x3, x23
    bl p_uni_ci_eq
    cbnz x0, .pct_ok
    // Add r.to to allowed if not already present (Unicode ci)
    mov x9, #PC_SIZE
    madd x10, x28, x9, x27
    ldp x0, x1, [x10, #PC_TO]
    ldp x2, x3, [x24, #PV_PTR]
    bl p_has_uni_str
    cbnz x0, 4f
    mov x0, x24
    mov x1, #16
    bl p_vec_push
    mov x9, #PC_SIZE
    madd x10, x28, x9, x27
    ldp x11, x12, [x10, #PC_TO]
    stp x11, x12, [x0]
4:  add x28, x28, #1
    b 3b

5:  // Refused! Emit VALIDATION_FAILED("status")
    add x25, sp, #128
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    mov x0, x25
    ADDR x1, p_tr_err1
    bl p_buf_push_c
    mov x0, x25
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_tr_err2
    bl p_buf_push_c
    mov x0, x25
    mov x1, x22
    mov x2, x23
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_tr_err3
    bl p_buf_push_c
    mov x0, x25
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x25
    ADDR x1, p_tr_err4
    bl p_buf_push_c
    ldp x1, x2, [x24, #PV_PTR]
    cbnz x2, 51f
    mov x0, x25
    ADDR x1, p_lit_paren_none
    bl p_buf_push_c
    b 52f
51: mov x0, x25
    bl p_push_strs_csv
52: mov x0, x25
    mov w1, #'.'
    bl p_buf_push_b
    ADDR x0, p_lit_status
    mov x1, x25
    bl p_err_val
    b .pct_ret

.pct_ok:
    mov x0, #0
.pct_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(policy_check_transition)

// int64_t policy_check_initial(const POLICY *pol, const STR *to, const STR *labels, uint64_t nlabels, int64_t has_related)
FN(policy_check_initial)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = err_buf PVEC
    // [sp, #128..135] = has_related
    // [sp, #136..143] = initial POL_EDGE*
    cbz x0, .pci_ok
    mov x19, x0                     // pol
    ldp x20, x21, [x1]              // to_p, to_n
    mov x22, x2                     // labels*
    mov x23, x3                     // nlabels
    str x4, [sp, #128]              // has_related

    // 1. Validate status against workflow.strict + workflow.statuses
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(policy_validate_status)
    cbnz x0, .pci_ret

    // 2. Check workflow.transitions["initial"] under strict
    ldr x9, [x19, #POL_STRICT]
    cbz x9, .pci_ok
    ldr x9, [x19, #POL_NTRANS]
    cbz x9, .pci_ok
    mov x0, x19
    ADDR x1, p_lit_initial
    mov x2, #7
    bl p_trans_has_key
    cbz x0, .pci_ok
    str x0, [sp, #136]              // init edge*
    ldp x2, x3, [x0, #PE_TARGETS]
    mov x0, x20
    mov x1, x21
    bl p_has_ascii_str
    cbnz x0, .pci_ok

    // 3. Entry routes check (S100.6)
    ldp x24, x25, [x19, #POL_EROUTES]
    cbz x25, 5f
    ldr x9, [sp, #128]
    tbnz x9, #63, .pci_ok           // has_related < 0 (missing target -> let caller report missing target!)
    cbz x9, 5f                      // has_related == 0 -> no parent/dep -> not admitted
    mov x26, #0                     // ri
1:  cmp x26, x25
    b.hs 5f
    lsl x9, x26, #5
    add x27, x24, x9                // POL_EROUTE*
    ldp x0, x1, [x27, #PR_TO]
    mov x2, x20
    mov x3, x21
    bl p_ascii_ci_eq
    cbz x0, 2f
    ldp x0, x1, [x27, #PR_LABEL]
    mov x2, x22
    mov x3, x23
    bl p_has_ascii_str
    cbnz x0, .pci_ok
2:  add x26, x26, #1
    b 1b

5:  // Refused! Emit VALIDATION_FAILED("status")
    add x28, sp, #96
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_in_err1
    bl p_buf_push_c
    mov x0, x28
    mov x1, x20
    mov x2, x21
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_in_err2
    bl p_buf_push_c
    ldr x9, [sp, #136]
    ldp x1, x2, [x9, #PE_TARGETS]
    mov x0, x28
    bl p_push_strs_csv
    mov x0, x28
    mov w1, #'.'
    bl p_buf_push_b
    ADDR x0, p_lit_status
    mov x1, x28
    bl p_err_val
    b .pci_ret

.pci_ok:
    mov x0, #0
.pci_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(policy_check_initial)

// ============================================================================
// Section 7: Required Fields & Workflow Gates (S95.2, S95.3, S101)
// ============================================================================

// uint64_t policy_has_gates(const POLICY *pol)
FN(policy_has_gates)
    cbz x0, 1f
    ldr x0, [x0, #POL_HAS_WF_GATES]
    ret
1:  mov x0, #0
    ret
END(policy_has_gates)

// uint64_t policy_has_required_fields(const POLICY *pol)
FN(policy_has_required_fields)
    cbz x0, 1f
    ldr x0, [x0, #POL_NFRULES]
    cmp x0, #0
    cset x0, ne
    ret
1:  mov x0, #0
    ret
END(policy_has_required_fields)

// p_merge_gate_spec(x0 = PVEC *specs [PGS_SIZE=32], x1 = const POLICY_GATE_SPEC *s)
p_merge_gate_spec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // specs PVEC*
    mov x20, x1                     // s
    ldp x21, x22, [x19, #PV_PTR]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    lsl x9, x23, #5
    add x10, x21, x9
    ldp x0, x1, [x10, #PGS_NAME]
    ldp x2, x3, [x20, #PGS_NAME]
    bl p_ascii_ci_eq
    cbnz x0, 15f
    add x23, x23, #1
    b 1b
15: // Found existing spec with same gate_id (ASCII ci): if both min_reviewers, take max
    lsl x9, x23, #5
    add x10, x21, x9
    ldr x11, [x10, #PGS_IS_MIN_REV]
    cbz x11, 9f
    ldr x12, [x20, #PGS_IS_MIN_REV]
    cbz x12, 9f
    ldr x13, [x10, #PGS_MIN_REV]
    ldr x14, [x20, #PGS_MIN_REV]
    cmp x14, x13
    b.ls 9f
    str x14, [x10, #PGS_MIN_REV]
    b 9f
2:  mov x0, x19
    mov x1, #PGS_SIZE
    bl p_vec_push
    ldp x9, x10, [x20, #0]
    ldp x11, x12, [x20, #16]
    stp x9, x10, [x0, #0]
    stp x11, x12, [x0, #16]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cond_matches(x0 = const POL_CGATE *c, x1 = const STR *labels, x2 = nlabels, x3 = prio) -> 1 or 0
p_cond_matches:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // c
    mov x20, x3                     // prio
    ldp x0, x4, [x19, #PCG_LABEL]
    cbz x0, 1f                      // label None -> matches
    mov x9, x1
    mov x1, x4
    mov x3, x2
    mov x2, x9
    bl p_has_ascii_str
    cbz x0, 8f
1:  ldp x9, x10, [x19, #PCG_PRIOS]
    cbz x10, 7f                     // priorities empty -> matches
    mov x11, #0
2:  cmp x11, x10
    b.hs 8f
    ldr x12, [x9, x11, lsl #3]
    cmp x12, x20
    b.eq 7f
    add x11, x11, #1
    b 2b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_required_gates_pair(x0 = pol, x1 = from STR*, x2 = to STR*, x3 = ctx PMC*, x4 = POLICY_GATE_SPEC **out) -> count
p_required_gates_pair:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = specs PVEC
    // [sp, #128..135] = out
    // [sp, #136..143] = ctx
    str x4, [sp, #128]
    str x3, [sp, #136]
    cbz x4, 0f
    str xzr, [x4]
0:  cbz x0, 8f
    ldp x19, x20, [x0, #POL_GRULES]
    ldp x21, x22, [x1]              // from
    ldp x23, x24, [x2]              // to
    mov x25, #0
1:  cmp x25, x20
    b.hs 8f
    mov x9, #PG_SIZE
    madd x26, x25, x9, x19
    ldp x0, x1, [x26, #PG_FROM]
    mov x2, x21
    mov x3, x22
    bl p_ascii_ci_eq
    cbz x0, 15f
    ldp x0, x1, [x26, #PG_TO]
    mov x2, x23
    mov x3, x24
    bl p_ascii_ci_eq
    cbnz x0, 2f
15: add x25, x25, #1
    b 1b
2:  // Matched first rule x26! Merge require_all then matching require_if.
    add x27, sp, #96
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    ldp x21, x22, [x26, #PG_ALL]
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    mov x0, x27
    lsl x9, x23, #5
    add x1, x21, x9
    bl p_merge_gate_spec
    add x23, x23, #1
    b 3b
4:  ldp x21, x22, [x26, #PG_IF]
    mov x23, #0
5:  cmp x23, x22
    b.hs 6f
    lsl x9, x23, #6                 // * PCG_SIZE (64)
    add x28, x21, x9
    ldr x10, [sp, #136]             // ctx
    mov x0, x28
    ldp x1, x2, [x10, #PMC_LABELS]
    ldr x3, [x10, #PMC_PRIO]
    bl p_cond_matches
    cbz x0, 55f
    mov x0, x27
    add x1, x28, #PCG_SPEC
    bl p_merge_gate_spec
55: add x23, x23, #1
    b 5b
6:  ldp x9, x0, [x27, #PV_PTR]
    ldr x10, [sp, #128]
    cbz x10, 9f
    str x9, [x10]
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// uint64_t policy_required_gates(const POLICY *pol, const POLICY_MOVE_CTX *ctx, POLICY_GATE_SPEC **out)
FN(policy_required_gates)
    mov x4, x2
    mov x3, x1
    add x2, x1, #PMC_TO
    add x1, x1, #PMC_FROM
    b p_required_gates_pair
END(policy_required_gates)

// uint64_t policy_gate_rules_for_status(const POLICY *pol, const POLICY_MOVE_CTX *ctx, POLICY_GATE_TRANS **out)
FN(policy_gate_rules_for_status)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = out PVEC of POLICY_GATE_TRANS (48B)
    // [sp, #128..135] = out ptr
    // [sp, #136..143] = tmp specs*
    mov x19, x0                     // pol
    mov x20, x1                     // ctx
    str x2, [sp, #128]
    cbz x2, 0f
    str xzr, [x2]
0:  cbz x19, 8f
    add x21, sp, #96
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x22, x23, [x19, #POL_GRULES]
    mov x24, #0
1:  cmp x24, x23
    b.hs 7f
    mov x9, #PG_SIZE
    madd x25, x24, x9, x22          // POL_GRULE*
    ldp x0, x1, [x25, #PG_FROM]
    ldp x2, x3, [x20, #PMC_FROM]
    bl p_ascii_ci_eq
    cbz x0, 2f
    mov x0, x19
    add x1, x20, #PMC_FROM
    add x2, x25, #PG_TO
    mov x3, x20
    add x4, sp, #136
    bl p_required_gates_pair
    mov x26, x0                     // nspecs
    mov x0, x21
    mov x1, #PGT_SIZE
    bl p_vec_push
    ldp x9, x10, [x20, #PMC_FROM]
    stp x9, x10, [x0, #PGT_FROM]
    ldp x9, x10, [x25, #PG_TO]
    stp x9, x10, [x0, #PGT_TO]
    ldr x9, [sp, #136]
    stp x9, x26, [x0, #PGT_SPECS]
2:  add x24, x24, #1
    b 1b
7:  ldp x9, x0, [x21, #PV_PTR]
    ldr x10, [sp, #128]
    cbz x10, 9f
    str x9, [x10]
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(policy_gate_rules_for_status)

// p_is_reviewer_provider(x0 = p, x1 = n) -> 1 if "reviewer" / "reviewer:*" / "reviewer-*" (ASCII ci), else 0
p_is_reviewer_provider:
    cmp x1, #8
    b.lo 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #8
    ADDR x2, p_lit_reviewer
    bl p_ascii_ci_eq_c
    cbz x0, 8f
    cmp x20, #8
    b.eq 7f
    ldrb w9, [x19, #8]
    cmp w9, #':'
    b.eq 7f
    cmp w9, #'-'
    b.eq 7f
8:  mov x0, #0
    b 10f
7:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
9:  mov x0, #0
    ret

// uint64_t policy_gate_spec_satisfied(const POLICY_GATE_SPEC *spec, const POLICY_GATE_VERDICT *verdicts, uint64_t nverdicts)
FN(policy_gate_spec_satisfied)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #96..127] = distinct reviewer PVEC of STR
    mov x19, x0                     // spec
    mov x20, x1                     // verdicts
    mov x21, x2                     // nverdicts
    ldr x9, [x19, #PGS_IS_MIN_REV]
    cbnz x9, 10f
    // Named gate: any passed verdict with matching gate (ASCII ci)
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    mov x9, #PGV_SIZE
    madd x23, x22, x9, x20
    ldr x9, [x23, #PGV_PASSED]
    cbz x9, 2f
    ldp x0, x1, [x23, #PGV_GATE]
    ldp x2, x3, [x19, #PGS_NAME]
    bl p_ascii_ci_eq
    cbnz x0, 7f
2:  add x22, x22, #1
    b 1b
10: // min_reviewers: count distinct ASCII-ci reviewer providers among passing verdicts
    add x24, sp, #96
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x22, #0
11: cmp x22, x21
    b.hs 15f
    mov x9, #PGV_SIZE
    madd x23, x22, x9, x20
    ldr x9, [x23, #PGV_PASSED]
    cbz x9, 14f
    ldp x0, x1, [x23, #PGV_PROV]
    bl p_is_reviewer_provider
    cbz x0, 14f
    ldp x0, x1, [x23, #PGV_PROV]
    ldp x2, x3, [x24, #PV_PTR]
    bl p_has_ascii_str
    cbnz x0, 14f
    mov x0, x24
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [x23, #PGV_PROV]
    stp x9, x10, [x0]
14: add x22, x22, #1
    b 11b
15: ldr x9, [x24, #PV_LEN]
    ldr x10, [x19, #PGS_MIN_REV]
    cmp x9, x10
    b.hs 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(policy_gate_spec_satisfied)

// ---- Checklist Scanners (Unicode whitespace via plain.S::white / skip_white)

// p_parse_task_line(x0 = p, x1 = n, x2 = STR *text_out, x3 = u64 *done_out) -> 1 if checkbox task, 0 else
// Expects leading whitespace already stripped (`after_white`). Exact match to tasks.rt::task_of.
p_parse_task_line:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'*'
    b.eq 1f
    cmp w9, #'+'
    b.ne 9f
1:  add x19, x0, x1                 // end
    mov x20, x2                     // text_out
    mov x21, x3                     // done_out
    add x0, x0, #1
    mov x1, x19
    bl SYM(skip_white)
    cmp x0, x19
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'['
    b.ne 9f
    add x22, x0, #1                 // inside '['
    cmp x22, x19
    b.hs 9f
    ldrb w9, [x22]
    cmp w9, #'x'
    b.eq 2f
    cmp w9, #'X'
    b.ne 3f
2:  add x23, x22, #1
    cmp x23, x19
    b.hs 9f
    ldrb w9, [x23]
    cmp w9, #']'
    b.ne 9f
    add x0, x23, #1
    sub x1, x19, x0
    mov x2, x20
    bl p_trim_uni
    mov x9, #1
    str x9, [x21]
    mov x0, #1
    b 10f
3:  mov x0, x22
    mov x1, x19
    bl SYM(white)
    cbz x0, 9f
    add x23, x22, x0
    cmp x23, x19
    b.hs 9f
    ldrb w9, [x23]
    cmp w9, #']'
    b.ne 9f
    add x0, x23, #1
    sub x1, x19, x0
    mov x2, x20
    bl p_trim_uni
    str xzr, [x21]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_fence_char_simple(x0 = p, x1 = n) -> '`' or '~' if starts with >=3 of it, else 0 (leaf)
p_fence_char_simple:
    cmp x1, #3
    b.lo 9f
    ldrb w2, [x0]
    cmp w2, #'`'
    b.eq 1f
    cmp w2, #'~'
    b.ne 9f
1:  ldrb w3, [x0, #1]
    cmp w3, w2
    b.ne 9f
    ldrb w3, [x0, #2]
    cmp w3, w2
    b.ne 9f
    uxtw x0, w2
    ret
9:  mov x0, #0
    ret

// p_scan_unchecked_boxes(x0 = body_p, x1 = body_n, x2 = PVEC *out_strs)
// Exact match to setup_more.rt::unchecked_boxes (S101.2).
p_scan_unchecked_boxes:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = tmp text STR
    // [sp, #80..87]  = tmp done u64
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // out_strs
    mov x22, #0                     // fence char (0, '`', '~')
1:  cmp x19, x20
    b.hs 9f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x23, x19                    // line_p
    mov x24, x0                     // line_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 11f
    add x19, x19, #1
11: mov x0, x23
    add x1, x23, x24
    bl SYM(skip_white)
    add x9, x23, x24
    sub x24, x9, x0
    mov x23, x0
    mov x0, x23
    mov x1, x24
    bl p_fence_char_simple
    cbz x0, 2f
    cbnz x22, 12f
    mov x22, x0
    b 1b
12: cmp x22, x0
    b.ne 1b
    mov x22, #0
    b 1b
2:  cbnz x22, 1b
    mov x0, x23
    mov x1, x24
    add x2, sp, #64
    add x3, sp, #80
    bl p_parse_task_line
    cbz x0, 1b
    ldr x9, [sp, #80]
    cbnz x9, 1b                     // checked -> skip
    mov x0, x21
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x0]
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_scan_prereq_tasks(x0 = body_p, x1 = body_n, x2 = PVEC *out_unchecked) -> x0 = total tasks count
// Exact match to tasks.rt::tasks (S4.7 / S101.3).
p_scan_prereq_tasks:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = tmp text STR
    // [sp, #112..119] = tmp done u64
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // out_unchecked
    mov x22, #0                     // fence_mark
    mov x23, #0                     // fence_width
    mov x24, #0                     // total
1:  cmp x19, x20
    b.hs 9f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x25, x19                    // line_p
    mov x26, x0                     // line_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 11f
    add x19, x19, #1
11: // Strip trailing CRs
    cbz x26, 12f
    sub x9, x26, #1
    ldrb w10, [x25, x9]
    cmp w10, #'\r'
    b.ne 12f
    sub x26, x26, #1
    b 11b
12: mov x0, x25
    add x1, x25, x26
    bl SYM(skip_white)
    add x9, x25, x26
    sub x26, x9, x0
    mov x25, x0
    cbz x23, 2f
    // Inside fence: check closing (run_of(fence_mark) >= fence_width, then only spaces/tabs)
    mov x9, #0
13: cmp x9, x26
    b.hs 14f
    ldrb w10, [x25, x9]
    cmp w10, w22
    b.ne 14f
    add x9, x9, #1
    b 13b
14: cmp x9, x23
    b.lo 1b
15: cmp x9, x26
    b.hs 16f
    ldrb w10, [x25, x9]
    cmp w10, #' '
    b.eq 151f
    cmp w10, #'\t'
    b.ne 1b
151: add x9, x9, #1
    b 15b
16: mov x22, #0
    mov x23, #0
    b 1b
2:  // Not in fence: check opening
    cbz x26, 1b
    ldrb w9, [x25]
    cmp w9, #'`'
    b.eq 21f
    cmp w9, #'~'
    b.ne 3f
21: mov x10, #0
22: cmp x10, x26
    b.hs 23f
    ldrb w11, [x25, x10]
    cmp w11, w9
    b.ne 23f
    add x10, x10, #1
    b 22b
23: cmp x10, #3
    b.lo 3f
    cmp w9, #'`'
    b.ne 25f
    // Backtick info string must not contain '`'
    mov x11, x10
24: cmp x11, x26
    b.hs 25f
    ldrb w12, [x25, x11]
    cmp w12, #'`'
    b.eq 3f
    add x11, x11, #1
    b 24b
25: uxtw x22, w9
    mov x23, x10
    b 1b
3:  mov x0, x25
    mov x1, x26
    add x2, sp, #96
    add x3, sp, #112
    bl p_parse_task_line
    cbz x0, 1b
    add x24, x24, #1
    ldr x9, [sp, #112]
    cbnz x9, 1b
    mov x0, x21
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0]
    b 1b
9:  mov x0, x24
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- Compact JSON Helpers for Violations & Capacity

// p_jtexts_str(x0 = const STR *items, x1 = count, x2 = STR *out)
// Formats `["a","b",...]` into arena and writes STR to *out.
p_jtexts_str:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..95]  = PVEC bytebuf
    // [sp, #96..111] = tmp quoted STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x22, sp, #64
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    mov x0, x22
    mov w1, #'['
    bl p_buf_push_b
    mov x23, #0
1:  cmp x23, x20
    b.hs 2f
    cbz x23, 11f
    mov x0, x22
    mov w1, #','
    bl p_buf_push_b
11: add x9, x19, x23, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl SYM(err_jtext)
    mov x0, x22
    ldp x1, x2, [sp, #96]
    bl p_buf_push
    add x23, x23, #1
    b 1b
2:  mov x0, x22
    mov w1, #']'
    bl p_buf_push_b
    mov x0, x22
    mov x1, x21
    bl p_buf_str
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_u64_str(x0 = val, x1 = STR *out): formats decimal digits into arena
p_u64_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x2, sp, #32
    stp xzr, xzr, [x2]
    str xzr, [x2, #16]
    mov x1, x0
    mov x0, x2
    bl p_buf_push_u64
    add x0, sp, #32
    mov x1, x19
    bl p_buf_str
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Internal violation entry (48 bytes):
//   [0..15]  gate STR
//   [16..31] msg STR
//   [32..47] json STR (compact `{"gate":...,"message":...,"detail":...}`)
#define PV_GATE 0
#define PV_MSG  16
#define PV_JSON 32
#define PVIOL_SIZE 48

// p_push_viol(x0 = PVEC *viols, x1 = gate STR*, x2 = msg STR*, x3 = detail_json STR*)
p_push_viol:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]   = keys[3] (24B)
    // [sp, #80..127]  = vals[3] (48B)
    // [sp, #128..143] = obj STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x9, p_lit_gate
    ADDR x10, p_lit_message
    ADDR x11, p_lit_detail
    stp x9, x10, [sp, #48]
    str x11, [sp, #64]
    ldp x0, x1, [x20]
    add x2, sp, #80
    bl SYM(err_jtext)
    ldp x0, x1, [x21]
    add x2, sp, #96
    bl SYM(err_jtext)
    ldp x9, x10, [x22]
    stp x9, x10, [sp, #112]
    add x0, sp, #48
    add x1, sp, #80
    mov x2, #3
    add x3, sp, #128
    bl SYM(err_ctx_object)
    mov x0, x19
    mov x1, #PVIOL_SIZE
    bl p_vec_push
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #PV_GATE]
    ldp x9, x10, [x21]
    stp x9, x10, [x0, #PV_MSG]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0, #PV_JSON]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_emit_policy_violation(x0 = id STR*, x1 = PVEC *viols, x2 = is_close_summary [0=workflow, 1=close]) -> exit 4
p_emit_policy_violation:
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]   = summary PVEC
    // [sp, #96..127]  = viols_json PVEC
    // [sp, #128..151] = keys[3]
    // [sp, #160..207] = vals[3]
    // [sp, #208..223] = ctx_json STR
    // [sp, #224..239] = hint STR
    // [sp, #240..287] = msg_parts[3] (48B)
    mov x19, x0                     // id STR*
    ldp x20, x21, [x1, #PV_PTR]     // viols*, count
    mov x22, x2                     // is_close

    // Build summary
    add x23, sp, #64
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    cmp x21, #1
    b.ne 1f
    mov x0, x23
    ldp x1, x2, [x20, #PV_MSG]
    bl p_buf_push
    b 3f
1:  mov x0, x23
    mov x1, x21
    bl p_buf_push_u64
    cbnz x22, 11f
    mov x0, x23
    ADDR x1, p_pv_wf_sum
    bl p_buf_push_c
    mov x24, #0
10: cmp x24, x21
    b.hs 3f
    mov x0, x23
    ADDR x1, p_lit_nl_dash
    bl p_buf_push_c
    mov x9, #PVIOL_SIZE
    madd x10, x24, x9, x20
    mov x0, x23
    ldp x1, x2, [x10, #PV_MSG]
    bl p_buf_push
    add x24, x24, #1
    b 10b
11: mov x0, x23
    ADDR x1, p_pv_cl_sum
    bl p_buf_push_c
    mov x24, #0
12: cmp x24, x21
    b.hs 3f
    cbz x24, 13f
    mov x0, x23
    mov w1, #'\n'
    bl p_buf_push_b
13: mov x0, x23
    ADDR x1, p_lit_dash_sp
    bl p_buf_push_c
    mov x9, #PVIOL_SIZE
    madd x10, x24, x9, x20
    mov x0, x23
    ldp x1, x2, [x10, #PV_MSG]
    bl p_buf_push
    add x24, x24, #1
    b 12b

3:  // Build `[obj0,obj1,...]`
    add x24, sp, #96
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    mov w1, #'['
    bl p_buf_push_b
    mov x22, #0
31: cmp x22, x21
    b.hs 32f
    cbz x22, 311f
    mov x0, x24
    mov w1, #','
    bl p_buf_push_b
311: mov x9, #PVIOL_SIZE
    madd x10, x22, x9, x20
    mov x0, x24
    ldp x1, x2, [x10, #PV_JSON]
    bl p_buf_push
    add x22, x22, #1
    b 31b
32: mov x0, x24
    mov w1, #']'
    bl p_buf_push_b

    // Build context JSON: {"issue_id":...,"summary":...,"violations":[...]}
    ADDR x9, p_lit_issue_id
    ADDR x10, p_lit_summary
    ADDR x11, p_lit_violations
    stp x9, x10, [sp, #128]
    str x11, [sp, #144]
    ldp x0, x1, [x19]
    add x2, sp, #160
    bl SYM(err_jtext)
    ldp x0, x1, [x23, #PV_PTR]
    add x2, sp, #176
    bl SYM(err_jtext)
    ldp x9, x10, [x24, #PV_PTR]
    stp x9, x10, [sp, #192]
    add x0, sp, #128
    add x1, sp, #160
    mov x2, #3
    add x3, sp, #208
    bl SYM(err_ctx_object)

    // Message parts: ["Policy violation for ", id, ": ", summary] -> combine ": " + summary into 3 parts
    // Wait: combine "Policy violation for " + id + ": " + summary in x24? Even cleaner: 4 parts if we have room,
    // or append ": " + summary to a fresh PVEC! Let's reuse x24 for ": " + summary!
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x23, #PV_PTR]
    bl p_buf_push

    ADDR x9, p_pv_msg_pfx
    mov x10, #21
    stp x9, x10, [sp, #240]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #256]
    ldp x9, x10, [x24, #PV_PTR]
    stp x9, x10, [sp, #272]

    ADDR x9, p_pv_hint
    mov x10, #p_pv_hint_len
    stp x9, x10, [sp, #224]

    ADDR x0, p_code_pol_viol
    add x1, sp, #240
    mov x2, #3
    add x3, sp, #224
    add x4, sp, #208
    bl SYM(error_put)

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #288
    ret

// int64_t policy_check_move(const POLICY *pol, const POLICY_MOVE_CTX *ctx, uint64_t flags,
//                           STR **bypassed_out, uint64_t *nbypassed_out)
#define PCM_FRAME 512
FN(policy_check_move)
    sub sp, sp, #PCM_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = fields PVEC of STR
    // [sp, #128..159] = viols PVEC of PVIOL_SIZE (48B)
    // [sp, #160..191] = unchecked PVEC of STR / tmp PVEC
    // [sp, #192..223] = msg PVEC of bytes
    // [sp, #224..287] = detail keys[7] (56B)
    // [sp, #288..399] = detail vals[7] (112B)
    // [sp, #400..415] = tmp STR 1 (detail_json)
    // [sp, #416..431] = tmp STR 2 (gate / trimmed)
    // [sp, #432..447] = tmp STR 3 (reason / specs*)
    // [sp, #448..455] = flags
    // [sp, #456..463] = bypassed_out
    // [sp, #464..471] = nbypassed_out
    // [sp, #472..479] = guarded_by_gate (0/1)
    // [sp, #480..487] = had_gate_fail (0/1)
    // [sp, #488..495] = total_prereqs
    // [sp, #496..511] = default type STR ("task")
    mov x19, x0                     // pol
    mov x20, x1                     // ctx
    str x2, [sp, #448]
    str x3, [sp, #456]
    str x4, [sp, #464]
    cbz x3, 0f
    str xzr, [x3]
0:  cbz x4, 01f
    str xzr, [x4]
01: cbz x19, .pcm_ok

    // 1. If PMF_CHECK_GRAPH: validate target status against workflow.strict + statuses
    ldr x9, [sp, #448]
    tbz x9, #0, 1f
    mov x0, x19
    ldp x1, x2, [x20, #PMC_TO]
    bl SYM(policy_validate_status)
    cbnz x0, .pcm_ret

1:  // 2. Check same-status move
    ldp x0, x1, [x20, #PMC_FROM]
    ldp x2, x3, [x20, #PMC_TO]
    bl p_memeq
    cbz x0, 2f
    ldr x9, [sp, #448]
    tbz x9, #2, .pcm_ok             // PMF_CHECK_SAME_COMMENT
    ldr x10, [x20, #PMC_HAS_CMT]
    cbz x10, .pcm_ok
    // Reject --transition-comment on same-status update (S101.4)
    add x21, sp, #192
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x0, x21
    ADDR x1, p_same_cmt1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_same_cmt2
    bl p_buf_push_c
    ADDR x0, p_lit_status
    mov x1, x21
    bl p_err_val
    b .pcm_ret

2:  // 3. If PMF_CHECK_GRAPH: check transition graph + class_transitions
    ldr x9, [sp, #448]
    tbz x9, #0, 3f
    add x3, x20, #PMC_TYPE
    ldr x10, [x20, #(PMC_TYPE + 8)]
    cbnz x10, 21f
    ADDR x9, p_lit_task
    mov x10, #4
    stp x9, x10, [sp, #496]
    add x3, sp, #496
21: mov x0, x19
    add x1, x20, #PMC_FROM
    add x2, x20, #PMC_TO
    bl SYM(policy_check_transition)
    cbnz x0, .pcm_ret

3:  // 4. If pol.has_wf_other -> NOT_MINE
    ldr x9, [x19, #POL_HAS_WF_OTHER]
    cbnz x9, .pcm_nm

    // 5. Collect merged required_fields for (from, to) (ASCII ci)
    add x21, sp, #96                // fields PVEC
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x22, x23, [x19, #POL_FRULES]
    mov x24, #0
31: cmp x24, x23
    b.hs 35f
    lsl x9, x24, #6                 // * PF_SIZE (64)
    add x25, x22, x9                // POL_FRULE*
    ldp x0, x1, [x25, #PF_TO]
    ldp x2, x3, [x20, #PMC_TO]
    bl p_ascii_ci_eq
    cbz x0, 34f
    ldp x0, x1, [x25, #PF_FROM]
    cbz x1, 32f
    ldp x2, x3, [x20, #PMC_FROM]
    bl p_ascii_ci_eq
    cbz x0, 34f
32: mov x0, x21
    ldp x1, x2, [x25, #PF_FIELDS]
    bl p_merge_ascii_strs
34: add x24, x24, #1
    b 31b

35: // Check if guarded by workflow.gates (under strict)
    str xzr, [sp, #472]
    ldr x9, [x19, #POL_STRICT]
    cbz x9, 38f
    ldr x9, [x19, #POL_HAS_WF_GATES]
    cbz x9, 38f
    ldp x22, x23, [x19, #POL_GRULES]
    mov x24, #0
36: cmp x24, x23
    b.hs 38f
    mov x9, #PG_SIZE
    madd x25, x24, x9, x22
    ldp x0, x1, [x25, #PG_FROM]
    ldp x2, x3, [x20, #PMC_FROM]
    bl p_ascii_ci_eq
    cbz x0, 37f
    ldp x0, x1, [x25, #PG_TO]
    ldp x2, x3, [x20, #PMC_TO]
    bl p_ascii_ci_eq
    cbz x0, 37f
    mov x9, #1
    str x9, [sp, #472]
    b 38f
37: add x24, x24, #1
    b 36b

38: // Neither fields nor gates guard this move -> ok!
    ldr x9, [x21, #PV_LEN]
    ldr x10, [sp, #472]
    orr x9, x9, x10
    cbz x9, .pcm_ok

    // Initialize viols PVEC
    add x22, sp, #128
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    str xzr, [sp, #480]             // had_gate_fail = 0

    // 6. Evaluate each required field in order
    ldp x23, x24, [x21, #PV_PTR]
    mov x25, #0
.pcm_floop:
    cmp x25, x24
    b.hs .pcm_gates
    add x9, x23, x25, lsl #4
    ldp x26, x27, [x9]              // field STR
    // Prepare common detail keys/vals prefix: issue_id, from, to, required_field, reason
    ADDR x9, p_lit_issue_id
    ADDR x10, p_lit_from
    ADDR x11, p_lit_to
    ADDR x12, p_lit_req_field
    ADDR x13, p_lit_reason
    stp x9, x10, [sp, #224]
    stp x11, x12, [sp, #240]
    str x13, [sp, #256]

    // Branch by field name
    mov x0, x26
    mov x1, x27
    ADDR x2, p_lit_ac
    bl p_memeq_c
    cbnz x0, .pcm_f_ac
    mov x0, x26
    mov x1, x27
    ADDR x2, p_lit_acp
    bl p_memeq_c
    cbnz x0, .pcm_f_acp
    mov x0, x26
    mov x1, x27
    ADDR x2, p_lit_pre
    bl p_memeq_c
    cbnz x0, .pcm_f_pre
    mov x0, x26
    mov x1, x27
    ADDR x2, p_lit_tcmt
    bl p_memeq_c
    cbnz x0, .pcm_f_cmt
    b .pcm_fnext

.pcm_f_ac:
    mov x28, #1                     // require checked boxes too
    b .pcm_f_ac_common
.pcm_f_acp:
    mov x28, #0                     // presence only
.pcm_f_ac_common:
    ldp x0, x1, [x20, #PMC_ACCEPT]
    add x2, sp, #416                // trimmed acceptance
    bl p_trim_uni
    ldp x9, x10, [sp, #416]
    cbnz x10, .pcm_ac_present
    // Missing acceptance criteria!
    add x28, sp, #192               // msg PVEC
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_rf_head1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_head2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_ac_miss
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    // Detail JSON (5 fields)
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #320
    bl SYM(err_jtext)
    mov x0, x26
    mov x1, x27
    add x2, sp, #336
    bl SYM(err_jtext)
    ADDR x0, p_lit_missing
    mov x1, #7
    add x2, sp, #352
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #5
    add x3, sp, #400
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_tac_miss
    mov x10, #38
    stp x9, x10, [sp, #416]
    mov x0, x28
    add x1, sp, #432
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #432
    add x3, sp, #400
    bl p_push_viol
    b .pcm_fnext

.pcm_ac_present:
    cbz x28, .pcm_fnext             // acceptance_criteria_present satisfied!
    add x28, sp, #160               // unchecked PVEC
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    ldp x0, x1, [sp, #416]          // trimmed acceptance
    mov x2, x28
    bl p_scan_unchecked_boxes
    ldr x9, [x28, #PV_LEN]
    cbz x9, .pcm_fnext
    // Unchecked acceptance criteria!
    add x28, sp, #192
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_rf_head1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_head2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_ac_unc1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_lit_semi_sp
    bl p_buf_push_c
    mov x0, x28
    ldr x1, [sp, #(160 + PV_LEN)]
    bl p_buf_push_u64
    mov x0, x28
    ADDR x1, p_rf_ac_unc2
    bl p_buf_push_c
    // Detail JSON (6 fields: + unchecked)
    ADDR x9, p_lit_unchecked
    str x9, [sp, #264]
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #320
    bl SYM(err_jtext)
    mov x0, x26
    mov x1, x27
    add x2, sp, #336
    bl SYM(err_jtext)
    ADDR x0, p_lit_unchecked
    mov x1, #9
    add x2, sp, #352
    bl SYM(err_jtext)
    ldp x0, x1, [sp, #160]
    add x2, sp, #368
    bl p_jtexts_str
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #6
    add x3, sp, #400
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_tac_unc
    mov x10, #40
    stp x9, x10, [sp, #416]
    mov x0, x28
    add x1, sp, #432
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #432
    add x3, sp, #400
    bl p_push_viol
    b .pcm_fnext

.pcm_f_pre:
    add x28, sp, #160               // unchecked PVEC
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    ldp x0, x1, [x20, #PMC_PREREQ]
    mov x2, x28
    bl p_scan_prereq_tasks
    str x0, [sp, #488]              // total
    ldr x9, [x28, #PV_LEN]
    cbz x0, 41f
    cbz x9, .pcm_fnext              // total > 0 && unchecked == 0 -> satisfied!
41: add x28, sp, #192
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_rf_head1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_head2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_pre1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_lit_semi_sp
    bl p_buf_push_c
    mov x0, x28
    ldr x1, [sp, #488]
    bl p_buf_push_u64
    mov x0, x28
    ADDR x1, p_rf_pre2
    bl p_buf_push_c
    mov x0, x28
    ldr x1, [sp, #(160 + PV_LEN)]
    bl p_buf_push_u64
    mov x0, x28
    ADDR x1, p_rf_pre3
    bl p_buf_push_c
    // Detail JSON (7 fields: + total, unchecked)
    ADDR x9, p_lit_total
    ADDR x10, p_lit_unchecked
    stp x9, x10, [sp, #264]
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #320
    bl SYM(err_jtext)
    mov x0, x26
    mov x1, x27
    add x2, sp, #336
    bl SYM(err_jtext)
    ldr x9, [sp, #488]
    cbnz x9, 42f
    ADDR x0, p_lit_no_check
    mov x1, #18
    b 43f
42: ADDR x0, p_lit_unchecked
    mov x1, #9
43: add x2, sp, #352
    bl SYM(err_jtext)
    ldr x0, [sp, #488]
    add x1, sp, #368
    bl p_u64_str
    ldp x0, x1, [sp, #160]
    add x2, sp, #384
    bl p_jtexts_str
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #7
    add x3, sp, #400
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_tpre_inc
    mov x10, #35
    stp x9, x10, [sp, #416]
    mov x0, x28
    add x1, sp, #432
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #432
    add x3, sp, #400
    bl p_push_viol
    b .pcm_fnext

.pcm_f_cmt:
    ldp x0, x1, [x20, #PMC_COMMENT]
    cbz x0, 45f
    add x2, sp, #416
    bl p_trim_uni
    ldr x9, [sp, #424]
    cbnz x9, .pcm_fnext
45: add x28, sp, #192
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_rf_head1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_head2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_rf_cmt_miss
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #320
    bl SYM(err_jtext)
    mov x0, x26
    mov x1, x27
    add x2, sp, #336
    bl SYM(err_jtext)
    ADDR x0, p_lit_missing
    mov x1, #7
    add x2, sp, #352
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #5
    add x3, sp, #400
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_tcmt_miss
    mov x10, #26
    stp x9, x10, [sp, #416]
    mov x0, x28
    add x1, sp, #432
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #432
    add x3, sp, #400
    bl p_push_viol

.pcm_fnext:
    add x25, x25, #1
    b .pcm_floop

.pcm_gates:
    // 7. Evaluate workflow.gates (under strict)
    ldr x9, [sp, #472]
    cbz x9, .pcm_finish
    mov x0, x19
    mov x1, x20
    add x2, sp, #432
    bl SYM(policy_required_gates)
    mov x24, x0                     // nspecs
    ldr x23, [sp, #432]             // specs*
    mov x25, #0
.pcm_gloop:
    cmp x25, x24
    b.hs .pcm_gdone
    lsl x9, x25, #5
    add x26, x23, x9                // POLICY_GATE_SPEC*
    ldr x9, [x26, #PGS_IS_MIN_REV]
    cbnz x9, .pcm_g_minrev
    // Named gate failure
    mov x9, #1
    str x9, [sp, #480]
    add x28, sp, #192
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_tr_err1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_tr_err2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_nam1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x26, #PGS_NAME]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_nam2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_nam3
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_nam4
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x26, #PGS_NAME]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_nam5
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_tail
    bl p_buf_push_c
    // Detail JSON (5 fields): issue_id, gate, from, to, failing_providers: []
    ADDR x9, p_lit_issue_id
    ADDR x10, p_lit_gate
    ADDR x11, p_lit_from
    ADDR x12, p_lit_to
    ADDR x13, p_lit_fail_provs
    stp x9, x10, [sp, #224]
    stp x11, x12, [sp, #240]
    str x13, [sp, #256]
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ldp x0, x1, [x26, #PGS_NAME]
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #320
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #336
    bl SYM(err_jtext)
    ADDR x9, p_lit_empty_arr
    mov x10, #2
    stp x9, x10, [sp, #352]
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #5
    add x3, sp, #400
    bl SYM(err_ctx_object)
    // gate name = "gate_" + spec.name (build into sp+160 PVEC)
    add x27, sp, #160
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x0, x27
    ADDR x1, p_lit_gate_pfx
    bl p_buf_push_c
    mov x0, x27
    ldp x1, x2, [x26, #PGS_NAME]
    bl p_buf_push
    mov x0, x27
    add x1, sp, #416
    bl p_buf_str
    mov x0, x28
    add x1, sp, #496
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #496
    add x3, sp, #400
    bl p_push_viol
    b .pcm_gnext

.pcm_g_minrev:
    ldr x9, [x26, #PGS_MIN_REV]
    cbz x9, .pcm_gnext              // min_reviewers: 0 is trivially satisfied!
    mov x9, #1
    str x9, [sp, #480]
    add x28, sp, #192
    stp xzr, xzr, [x28]
    str xzr, [x28, #16]
    mov x0, x28
    ADDR x1, p_tr_err1
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_FROM]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_tr_err2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_mr1
    bl p_buf_push_c
    mov x0, x28
    ldr x1, [x26, #PGS_MIN_REV]
    bl p_buf_push_u64
    mov x0, x28
    ADDR x1, p_gv_mr2
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_mr3
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_ID]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_mr4
    bl p_buf_push_c
    mov x0, x28
    ldp x1, x2, [x20, #PMC_TO]
    bl p_buf_push
    mov x0, x28
    ADDR x1, p_gv_tail
    bl p_buf_push_c
    // Detail JSON (7 fields): issue_id, gate, from, to, required, actual, reviewers
    ADDR x9, p_lit_issue_id
    ADDR x10, p_lit_gate
    ADDR x11, p_lit_from
    ADDR x12, p_lit_to
    ADDR x13, p_lit_required
    ADDR x14, p_lit_actual
    ADDR x15, p_lit_reviewers
    stp x9, x10, [sp, #224]
    stp x11, x12, [sp, #240]
    stp x13, x14, [sp, #256]
    str x15, [sp, #272]
    ldp x0, x1, [x20, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    ADDR x0, p_lit_min_rev
    mov x1, #13
    add x2, sp, #304
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_FROM]
    add x2, sp, #320
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PMC_TO]
    add x2, sp, #336
    bl SYM(err_jtext)
    ldr x0, [x26, #PGS_MIN_REV]
    add x1, sp, #352
    bl p_u64_str
    ADDR x9, p_lit_zero
    mov x10, #1
    stp x9, x10, [sp, #368]
    ADDR x9, p_lit_empty_arr
    mov x10, #2
    stp x9, x10, [sp, #384]
    add x0, sp, #224
    add x1, sp, #288
    mov x2, #7
    add x3, sp, #400
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_min_rev
    mov x10, #18
    stp x9, x10, [sp, #416]
    mov x0, x28
    add x1, sp, #496
    bl p_buf_str
    mov x0, x22
    add x1, sp, #416
    add x2, sp, #496
    add x3, sp, #400
    bl p_push_viol

.pcm_gnext:
    add x25, x25, #1
    b .pcm_gloop

.pcm_gdone:
    // If any gate failed and DB has gate_result_history rows for this issue -> NOT_MINE!
    ldr x9, [sp, #480]
    cbz x9, .pcm_finish
    ldr x10, [sp, #448]
    tbnz x10, #1, .pcm_nm           // PMF_HAS_DB_GATE_HISTORY

.pcm_finish:
    ldp x23, x24, [x22, #PV_PTR]
    cbz x24, .pcm_ok
    ldr x25, [sp, #456]             // bypassed_out
    cbz x25, .pcm_emit
    // Bypass mode: return array of gate names!
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    mov x26, x0
    mov x27, #0
81: cmp x27, x24
    b.hs 82f
    mov x9, #PVIOL_SIZE
    madd x10, x27, x9, x23
    ldp x11, x12, [x10, #PV_GATE]
    add x13, x26, x27, lsl #4
    stp x11, x12, [x13]
    add x27, x27, #1
    b 81b
82: str x26, [x25]
    ldr x9, [sp, #464]
    cbz x9, .pcm_ok
    str x24, [x9]
    b .pcm_ok

.pcm_emit:
    add x0, x20, #PMC_ID
    mov x1, x22
    mov x2, #0                      // workflow summary
    bl p_emit_policy_violation
    b .pcm_ret

.pcm_ok:
    mov x0, #0
    b .pcm_ret
.pcm_nm:
    mov x0, #NOT_MINE
.pcm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCM_FRAME
    ret
END(policy_check_move)

// ============================================================================
// Section 8: Close Policy (S41.10, S101.7, S101.8)
// ============================================================================

// uint64_t policy_allow_bypass(const POLICY *pol)
FN(policy_allow_bypass)
    cbz x0, 1f
    ldr x0, [x0, #POL_ALLOW_BYPASS]
    ret
1:  mov x0, #1
    ret
END(policy_allow_bypass)

// uint64_t policy_is_capturing(const POLICY *pol)
FN(policy_is_capturing)
    cbz x0, 1f
    ldr x0, [x0, #POL_IS_CAPTURING]
    ret
1:  mov x0, #0
    ret
END(policy_is_capturing)

// uint64_t policy_is_close_recorded(const POLICY *pol)
FN(policy_is_close_recorded)
    cbz x0, 9f
    ldr x1, [x0, #POL_REQ_CLOSE_RSN]
    ldr x2, [x0, #POL_REQ_ACCEPT]
    orr x1, x1, x2
    ldr x2, [x0, #POL_FORBID_SELF]
    orr x1, x1, x2
    ldr x2, [x0, #POL_FORBID_DEF]
    orr x1, x1, x2
    ldr x2, [x0, #POL_REQ_TYPED_REFS]
    orr x1, x1, x2
    ldr x2, [x0, #POL_IS_CAPTURING]
    orr x1, x1, x2
    ldr x2, [x0, #POL_NFRULES]
    orr x1, x1, x2
    ldr x2, [x0, #POL_STRICT]
    ldr x3, [x0, #POL_HAS_WF_GATES]
    and x2, x2, x3
    orr x1, x1, x2
    cmp x1, #0
    cset x0, ne
    ret
9:  mov x0, #0
    ret
END(policy_is_close_recorded)

// uint64_t policy_has_close_regex(const POLICY *pol)
FN(policy_has_close_regex)
    cbz x0, 9f
    ldr x0, [x0, #POL_HAS_CLOSE_RE]
    ret
9:  mov x0, #0
    ret
END(policy_has_close_regex)

// p_heading_text(x0 = p, x1 = n, x2 = STR *out) -> 1 if ATX markdown heading (#..###### + ws/eol), else 0
// Exact match to changing.rt::policy_heading_text (with Unicode whitespace via white()).
p_heading_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1                 // end
    mov x21, x2                     // out
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x22, x0
    mov x9, #0                      // level
1:  cmp x22, x20
    b.hs 2f
    ldrb w10, [x22]
    cmp w10, #'#'
    b.ne 2f
    add x22, x22, #1
    add x9, x9, #1
    b 1b
2:  cbz x9, 8f
    cmp x9, #6
    b.hi 8f
    cmp x22, x20
    b.hs 7f                         // `#` at EOL -> valid empty heading
    mov x0, x22
    mov x1, x20
    bl SYM(white)
    cbz x0, 8f
7:  mov x0, x22
    sub x1, x20, x22
    mov x2, x21
    bl p_trim_uni
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_contains_ac_heading(x0 = p, x1 = n) -> 1 if ASCII-ci contains "acceptance criteria" (19B), else 0 (leaf)
p_contains_ac_heading:
    cmp x1, #19
    b.lo 9f
    sub x2, x1, #19
    mov x3, #0
    ADDR x4, p_lit_ac_hdr
1:  cmp x3, x2
    b.hi 9f
    mov x5, #0
2:  cmp x5, #19
    b.hs 8f
    add x6, x3, x5
    ldrb w7, [x0, x6]
    sub w8, w7, #'A'
    cmp w8, #25
    b.hi 21f
    add w7, w7, #32
21: ldrb w8, [x4, x5]
    cmp w7, w8
    b.ne 3f
    add x5, x5, #1
    b 2b
3:  add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// p_close_scan_ac_body(x0 = body_p, x1 = body_n, x2 = PVEC *out_strs)
// Exact match to changing.rt::policy_find_unchecked_ac (heading-aware + fence-aware + Unicode ws).
p_close_scan_ac_body:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = trimmed body STR
    // [sp, #112..127] = tmp heading/task STR
    // [sp, #128..135] = tmp done u64
    // [sp, #136..143] = out_strs PVEC*
    str x2, [sp, #136]
    add x2, sp, #96
    bl p_trim_uni
    ldp x19, x20, [sp, #96]
    cbz x20, .pcsab_ret
    add x20, x19, x20               // body_end

    // Pass 1: check if body has any markdown heading outside code fences
    mov x21, x19                    // cur
    mov x22, #0                     // fence char
    mov x23, #0                     // has_header
1:  cmp x21, x20
    b.hs 2f
    mov x0, x21
    sub x1, x20, x21
    bl SYM(k_line)
    mov x24, x21
    mov x25, x0
    add x21, x21, x0
    cmp x21, x20
    b.hs 11f
    add x21, x21, #1
11: cbz x25, 12f
    sub x9, x25, #1
    ldrb w10, [x24, x9]
    cmp w10, #'\r'
    b.ne 12f
    sub x25, x25, #1
12: mov x0, x24
    add x1, x24, x25
    bl SYM(skip_white)
    add x9, x24, x25
    sub x25, x9, x0
    mov x24, x0
    mov x0, x24
    mov x1, x25
    bl p_fence_char_simple
    cbz x0, 14f
    cbnz x22, 13f
    mov x22, x0
    b 1b
13: cmp x22, x0
    b.ne 1b
    mov x22, #0
    b 1b
14: cbnz x22, 1b
    mov x0, x24
    mov x1, x25
    add x2, sp, #112
    bl p_heading_text
    cbz x0, 1b
    mov x23, #1

2:  // Pass 2: scan unchecked boxes in matching section
    mov x21, x19                    // cur
    mov x22, #0                     // fence char
    eor x26, x23, #1                // in_section = !has_header
    mov x27, #0                     // found_header = 0
3:  cmp x21, x20
    b.hs .pcsab_ret
    mov x0, x21
    sub x1, x20, x21
    bl SYM(k_line)
    mov x24, x21
    mov x25, x0
    add x21, x21, x0
    cmp x21, x20
    b.hs 31f
    add x21, x21, #1
31: cbz x25, 32f
    sub x9, x25, #1
    ldrb w10, [x24, x9]
    cmp w10, #'\r'
    b.ne 32f
    sub x25, x25, #1
32: mov x0, x24
    add x1, x24, x25
    bl SYM(skip_white)
    add x9, x24, x25
    sub x25, x9, x0
    mov x24, x0
    mov x0, x24
    mov x1, x25
    bl p_fence_char_simple
    cbz x0, 34f
    cbnz x22, 33f
    mov x22, x0
    b 3b
33: cmp x22, x0
    b.ne 3b
    mov x22, #0
    b 3b
34: cbnz x22, 3b
    mov x0, x24
    mov x1, x25
    add x2, sp, #112
    bl p_heading_text
    cbz x0, 36f
    ldp x0, x1, [sp, #112]
    bl p_contains_ac_heading
    cbz x0, 35f
    mov x26, #1
    mov x27, #1
    b 3b
35: cbz x27, 3b
    mov x26, #0
    b 3b
36: cbz x26, 3b
    mov x0, x24
    mov x1, x25
    add x2, sp, #112
    add x3, sp, #128
    bl p_parse_task_line
    cbz x0, 3b
    ldr x9, [sp, #128]
    cbnz x9, 3b
    ldr x0, [sp, #136]
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0]
    b 3b

.pcsab_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// p_extract_typed_ref_kinds(x0 = p, x1 = n, x2 = PVEC *out_strs)
// Exact match to changing.rt::policy_extract_typed_ref_kinds (sorted & deduped).
p_extract_typed_ref_kinds:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // text
    mov x20, x1                     // len
    mov x21, x2                     // out PVEC
    mov x22, #0                     // i
1:  cmp x22, x20
    b.hs 7f
    // prev_ok: i==0 or text[i-1] in { ' ', '\n', '\t', '(', '[', ',' }
    cbz x22, 11f
    sub x9, x22, #1
    ldrb w10, [x19, x9]
    cmp w10, #' '
    b.eq 11f
    cmp w10, #'\n'
    b.eq 11f
    cmp w10, #'\t'
    b.eq 11f
    cmp w10, #'('
    b.eq 11f
    cmp w10, #'['
    b.eq 11f
    cmp w10, #','
    b.ne 6f
11: ldrb w10, [x19, x22]
    sub w11, w10, #'a'
    cmp w11, #25
    b.hi 6f
    mov x23, x22                    // kind_start
2:  cmp x22, x20
    b.hs 3f
    ldrb w10, [x19, x22]
    sub w11, w10, #'a'
    cmp w11, #25
    b.ls 21f
    cmp w10, #'-'
    b.eq 21f
    sub w11, w10, #'0'
    cmp w11, #9
    b.hi 3f
21: add x22, x22, #1
    b 2b
3:  cmp x22, x20
    b.hs 6f
    ldrb w10, [x19, x22]
    cmp w10, #':'
    b.ne 6f
    sub x24, x22, x23               // kind_len
    add x22, x22, #1
    mov x9, x22                     // val_start
4:  cmp x22, x20
    b.hs 5f
    ldrb w10, [x19, x22]
    cmp w10, #' '
    b.eq 5f
    cmp w10, #'\t'
    b.eq 5f
    cmp w10, #'\n'
    b.eq 5f
    cmp w10, #'\r'
    b.eq 5f
    cmp w10, #12
    b.eq 5f
    cmp w10, #','
    b.eq 5f
    add x22, x22, #1
    b 4b
5:  cmp x22, x9
    b.ls 1b
    cmp x24, #2
    b.lo 1b
    mov x0, x21
    mov x1, #16
    bl p_vec_push
    add x9, x19, x23
    stp x9, x24, [x0]
    b 1b
6:  add x22, x22, #1
    b 1b
7:  ldp x0, x1, [x21, #PV_PTR]
    bl p_sort_dedup_strs
    str x0, [x21, #PV_LEN]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_is_builtin_ref_kind(x0 = p, x1 = n) -> 1 or 0
p_is_builtin_ref_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, p_rk_commit
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rk_pr
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rk_reviewer
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rk_invest
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rk_agmail
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rk_dash
    bl p_memeq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t policy_check_close(const POLICY *pol, const POLICY_CLOSE_CTX *ctx,
//                            STR **bypassed_out, uint64_t *nbypassed_out)
#define PCL_FRAME 480
FN(policy_check_close)
    sub sp, sp, #PCL_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = viols PVEC (PVIOL_SIZE=48)
    // [sp, #128..159] = tmp PVEC (unchecked / kinds / def_deps)
    // [sp, #160..191] = msg PVEC
    // [sp, #192..223] = aux PVEC (req_desc / preview)
    // [sp, #224..255] = detail keys[4] (32B)
    // [sp, #256..319] = detail vals[4] (64B)
    // [sp, #320..335] = detail_json STR
    // [sp, #336..351] = gate STR
    // [sp, #352..367] = msg STR
    // [sp, #368..383] = tmp STR (trimmed reason)
    // [sp, #384..391] = bypassed_out
    // [sp, #392..399] = nbypassed_out
    // [sp, #400..407] = move (POLICY_MOVE_CTX*)
    // [sp, #408..415] = actual_len
    mov x19, x0                     // pol
    mov x20, x1                     // ctx
    str x2, [sp, #384]
    str x3, [sp, #392]
    cbz x2, 0f
    str xzr, [x2]
0:  cbz x3, 01f
    str xzr, [x3]
01: cbz x19, .pcl_ok
    ldr x9, [x19, #POL_HAS_CLOSE_RE]
    cbnz x9, .pcl_nm
    ldr x21, [x20, #PLC_MOVE]       // move*
    str x21, [sp, #400]
    add x22, sp, #96                // viols PVEC
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]

    // ---- Gate 1: require_close_reason (min_length)
    ldr x9, [x19, #POL_REQ_CLOSE_RSN]
    cbz x9, .pcl_g2
    ldr x23, [x19, #POL_MIN_CLOSE_LEN]
    cbz x23, .pcl_g2
    ldp x0, x1, [x20, #PLC_REASON]
    stp xzr, xzr, [sp, #368]
    cbz x0, 11f
    add x2, sp, #368
    bl p_trim_uni
11: ldp x0, x1, [sp, #368]
    bl p_utf8_chars
    str x0, [sp, #408]              // actual_len
    cmp x0, x23
    b.hs .pcl_g2
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_rsn1
    bl p_buf_push_c
    mov x0, x24
    mov x1, x23
    bl p_buf_push_u64
    mov x0, x24
    ADDR x1, p_cl_rsn2
    bl p_buf_push_c
    mov x0, x24
    ldr x1, [sp, #408]
    bl p_buf_push_u64
    mov x0, x24
    mov w1, #')'
    bl p_buf_push_b
    ADDR x9, p_lit_min_length
    ADDR x10, p_lit_act_len
    ADDR x11, p_lit_issue_id
    stp x9, x10, [sp, #224]
    str x11, [sp, #240]
    mov x0, x23
    add x1, sp, #256
    bl p_u64_str
    ldr x0, [sp, #408]
    add x1, sp, #272
    bl p_u64_str
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #3
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_rsn
    mov x10, #23
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol

.pcl_g2:
    // ---- Gate 2: require_acceptance_criteria_satisfied (4 fields, sorted & deduped)
    ldr x9, [x19, #POL_REQ_ACCEPT]
    cbz x9, .pcl_g3
    add x23, sp, #128               // unchecked PVEC
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    ldp x0, x1, [x21, #PMC_ACCEPT]
    cbz x1, 21f
    mov x2, x23
    bl p_close_scan_ac_body
21: ldp x0, x1, [x21, #PMC_DESC]
    cbz x1, 22f
    mov x2, x23
    bl p_close_scan_ac_body
22: ldp x0, x1, [x21, #PMC_DESIGN]
    cbz x1, 23f
    mov x2, x23
    bl p_close_scan_ac_body
23: ldp x0, x1, [x21, #PMC_NOTES]
    cbz x1, 24f
    mov x2, x23
    bl p_close_scan_ac_body
24: ldp x0, x1, [x23, #PV_PTR]
    cbz x1, .pcl_g3
    bl p_sort_dedup_strs
    str x0, [x23, #PV_LEN]
    mov x25, x0                     // count
    ldr x26, [x23, #PV_PTR]         // items*
    // Build message: "acceptance criteria policy: <N> unchecked criteria remain: <up to 3 joined by '; '>[ (+M more)]"
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_ac1
    bl p_buf_push_c
    mov x0, x24
    mov x1, x25
    bl p_buf_push_u64
    mov x0, x24
    ADDR x1, p_cl_ac2
    bl p_buf_push_c
    mov x27, #3
    cmp x25, #3
    b.hs 25f
    mov x27, x25
25: mov x28, #0
26: cmp x28, x27
    b.hs 27f
    cbz x28, 261f
    mov x0, x24
    ADDR x1, p_lit_semi_sp
    bl p_buf_push_c
261: mov x0, x24
    add x9, x26, x28, lsl #4
    ldp x1, x2, [x9]
    bl p_buf_push
    add x28, x28, #1
    b 26b
27: cmp x25, x27
    b.ls 28f
    mov x0, x24
    ADDR x1, p_cl_ac_more1
    bl p_buf_push_c
    mov x0, x24
    sub x1, x25, x27
    bl p_buf_push_u64
    mov x0, x24
    ADDR x1, p_cl_ac_more2
    bl p_buf_push_c
28: // Detail: unchecked_count, unchecked_items, issue_id
    ADDR x9, p_lit_unc_cnt
    ADDR x10, p_lit_unc_items
    ADDR x11, p_lit_issue_id
    stp x9, x10, [sp, #224]
    str x11, [sp, #240]
    mov x0, x25
    add x1, sp, #256
    bl p_u64_str
    mov x0, x26
    mov x1, x25
    add x2, sp, #272
    bl p_jtexts_str
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #3
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_ac
    mov x10, #29
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol

.pcl_g3:
    // ---- Gate 3: forbid_self_close_after_in_progress
    ldr x9, [x19, #POL_FORBID_SELF]
    cbz x9, .pcl_g4
    ldp x0, x1, [x20, #PLC_ACTOR]
    cbz x1, .pcl_g4
    ldp x2, x3, [x20, #PLC_IP_ACTOR]
    cbz x2, .pcl_g4
    cbz x3, .pcl_g4
    bl p_memeq
    cbz x0, .pcl_g4
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_self1
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x20, #PLC_ACTOR]
    bl p_buf_push
    mov x0, x24
    ADDR x1, p_cl_self2
    bl p_buf_push_c
    ADDR x9, p_lit_cl_actor
    ADDR x10, p_lit_ip_actor
    ADDR x11, p_lit_issue_id
    stp x9, x10, [sp, #224]
    str x11, [sp, #240]
    ldp x0, x1, [x20, #PLC_ACTOR]
    add x2, sp, #256
    bl SYM(err_jtext)
    ldp x0, x1, [x20, #PLC_IP_ACTOR]
    add x2, sp, #272
    bl SYM(err_jtext)
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #3
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_self
    mov x10, #35
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol

.pcl_g4:
    // ---- Gate 4: require_typed_references
    ldr x9, [x19, #POL_REQ_TYPED_REFS]
    cbz x9, .pcl_g5
    add x23, sp, #128               // found_kinds PVEC
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    ldp x0, x1, [x20, #PLC_REASON]
    cbz x0, 40f
    mov x2, x23
    bl p_extract_typed_ref_kinds
40: // Build req_desc into sp+192 PVEC
    add x25, sp, #192
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    ldp x1, x2, [x19, #POL_REF_KINDS]
    cbnz x2, 41f
    mov x0, x25
    ADDR x1, p_cl_ref_def
    bl p_buf_push_c
    b 42f
41: mov x0, x25
    bl p_push_strs_csv
42: ldp x26, x27, [x23, #PV_PTR]    // found_kinds*, nfound
    cbnz x27, 43f
    // None found -> typed_references_required
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_ref_none
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x25, #PV_PTR]
    bl p_buf_push
    ADDR x9, p_lit_req_kinds
    ADDR x10, p_lit_issue_id
    stp x9, x10, [sp, #224]
    ldp x0, x1, [x19, #POL_REF_KINDS]
    add x2, sp, #256
    bl p_jtexts_str
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #272
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #2
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_ref1
    mov x10, #25
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol
    b .pcl_g5

43: // Check if any found kind satisfies required_ref_kinds (or builtins if empty)
    mov x28, #0
44: cmp x28, x27
    b.hs 47f
    add x9, x26, x28, lsl #4
    ldp x0, x1, [x9]
    ldr x10, [x19, #POL_NREF_KINDS]
    cbnz x10, 45f
    bl p_is_builtin_ref_kind
    cbnz x0, .pcl_g5
    b 46f
45: ldp x2, x3, [x19, #POL_REF_KINDS]
    // Exact byte match (is_among)
    mov x11, #0
    str x28, [sp, #408]
    mov x28, x11
451: cmp x28, x3
    b.hs 452f
    add x9, x2, x28, lsl #4
    ldp x2, x3, [x9]
    str x2, [sp, #368]              // scratch
    // reload properly
    ldr x12, [sp, #408]
    add x9, x26, x12, lsl #4
    ldp x0, x1, [x9]
    ldp x13, x14, [x19, #POL_REF_KINDS]
    add x9, x13, x28, lsl #4
    ldp x2, x3, [x9]
    bl p_memeq
    cbnz x0, .pcl_g5
    add x28, x28, #1
    ldr x3, [x19, #POL_NREF_KINDS]
    ldr x2, [x19, #POL_REF_KINDS]
    b 451b
452: ldr x28, [sp, #408]
46: add x28, x28, #1
    b 44b
47: // Found refs, none matched -> typed_references_required_kind_missing
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_ref_mis1
    bl p_buf_push_c
    mov x0, x24
    mov x1, x26
    mov x2, x27
    bl p_push_strs_csv
    mov x0, x24
    ADDR x1, p_cl_ref_mis2
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x25, #PV_PTR]
    bl p_buf_push
    ADDR x9, p_lit_req_kinds
    ADDR x10, p_lit_fnd_kinds
    ADDR x11, p_lit_issue_id
    stp x9, x10, [sp, #224]
    str x11, [sp, #240]
    ldp x0, x1, [x19, #POL_REF_KINDS]
    add x2, sp, #256
    bl p_jtexts_str
    mov x0, x26
    mov x1, x27
    add x2, sp, #272
    bl p_jtexts_str
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #288
    bl SYM(err_jtext)
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #3
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_ref2
    mov x10, #38
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol

.pcl_g5:
    // ---- Gate 5: forbid_close_with_deferred_dependents
    ldr x9, [x19, #POL_FORBID_DEF]
    cbz x9, .pcl_done
    ldp x26, x27, [x20, #PLC_DEF_DEPS]
    cbz x27, .pcl_done
    // Copy, sort, dedup deferred_dependents into arena
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    mov x23, x0
    lsl x2, x27, #4
    mov x1, x26
    bl p_copy_n
    mov x0, x23
    mov x1, x27
    bl p_sort_dedup_strs
    mov x27, x0                     // deduped count
    cbz x27, .pcl_done
    add x24, sp, #160
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    mov x0, x24
    ADDR x1, p_cl_def1
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x21, #PMC_ID]
    bl p_buf_push
    mov x0, x24
    ADDR x1, p_cl_def2
    bl p_buf_push_c
    mov x0, x24
    mov x1, x27
    bl p_buf_push_u64
    mov x0, x24
    ADDR x1, p_cl_def3
    bl p_buf_push_c
    mov x0, x24
    mov x1, x23
    mov x2, x27
    bl p_push_strs_csv
    mov x0, x24
    ADDR x1, p_cl_def4
    bl p_buf_push_c
    mov x0, x24
    ldp x1, x2, [x21, #PMC_ID]
    bl p_buf_push
    mov x0, x24
    mov w1, #'.'
    bl p_buf_push_b
    ADDR x9, p_lit_issue_id
    ADDR x10, p_lit_def_deps
    ADDR x11, p_lit_def_cnt
    stp x9, x10, [sp, #224]
    str x11, [sp, #240]
    ldp x0, x1, [x21, #PMC_ID]
    add x2, sp, #256
    bl SYM(err_jtext)
    mov x0, x23
    mov x1, x27
    add x2, sp, #272
    bl p_jtexts_str
    mov x0, x27
    add x1, sp, #288
    bl p_u64_str
    add x0, sp, #224
    add x1, sp, #256
    mov x2, #3
    add x3, sp, #320
    bl SYM(err_ctx_object)
    ADDR x9, p_gate_cl_def
    mov x10, #37
    stp x9, x10, [sp, #336]
    mov x0, x24
    add x1, sp, #352
    bl p_buf_str
    mov x0, x22
    add x1, sp, #336
    add x2, sp, #352
    add x3, sp, #320
    bl p_push_viol

.pcl_done:
    ldp x23, x24, [x22, #PV_PTR]
    cbz x24, .pcl_ok
    ldr x25, [sp, #384]             // bypassed_out
    cbz x25, .pcl_emit
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    mov x26, x0
    mov x27, #0
81: cmp x27, x24
    b.hs 82f
    mov x9, #PVIOL_SIZE
    madd x10, x27, x9, x23
    ldp x11, x12, [x10, #PV_GATE]
    add x13, x26, x27, lsl #4
    stp x11, x12, [x13]
    add x27, x27, #1
    b 81b
82: str x26, [x25]
    ldr x9, [sp, #392]
    cbz x9, .pcl_ok
    str x24, [x9]
    b .pcl_ok

.pcl_emit:
    add x0, x21, #PMC_ID
    mov x1, x22
    mov x2, #1                      // close summary ("N gates fired:\n- ...")
    bl p_emit_policy_violation
    b .pcl_ret

.pcl_ok:
    mov x0, #0
    b .pcl_ret
.pcl_nm:
    mov x0, #NOT_MINE
.pcl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCL_FRAME
    ret
END(policy_check_close)


// ============================================================================
// Section 9: Workflow Capacity (S95.5, S99.2)
// ============================================================================

// uint64_t policy_has_capacity(const POLICY *pol)
FN(policy_has_capacity)
    cbz x0, 1f
    ldr x0, [x0, #POL_HAS_WF_CAP]
    ret
1:  mov x0, #0
    ret
END(policy_has_capacity)

// void policy_capacity_info(const POLICY *pol, POLICY_CAP_INFO *out)
FN(policy_capacity_info)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = tmp PVEC of STR (for lowercased group statuses)
    // [sp, #128..135] = dst POLICY_CAP_RULE*
    // [sp, #136..143] = count / len
    // [sp, #144..159] = tmp STR (never overlaps PVEC [96..119]!)
    mov x19, x0                     // pol
    mov x20, x1                     // out
    // Zero out (88 bytes) and set defaults
    mov x9, #0
0:  str xzr, [x20, x9]
    add x9, x9, #8
    cmp x9, #PCI_SIZE
    b.lo 0b
    ADDR x9, p_lit_all
    mov x10, #3
    stp x9, x10, [x20, #PCI_MODE]
    mov x9, #-1
    str x9, [x20, #PCI_MAX_TTL]

    cbz x19, .pci_i_ret
    ldr x21, [x19, #POL_CAP]
    cbz x21, .pci_i_ret
    ldr x9, [x21, #CP_ACTIVE]
    str x9, [x20, #PCI_ACTIVE]
    ldp x9, x10, [x21, #CP_MODE]
    cbz x10, 1f
    stp x9, x10, [x20, #PCI_MODE]
1:  ldp x9, x10, [x21, #CP_EX_PROVS]
    stp x9, x10, [x20, #PCI_PROVS]
    ldr x9, [x21, #CP_EX_REQ_EXP]
    str x9, [x20, #PCI_REQ_EXP]
    ldr x9, [x21, #CP_EX_MAX_TTL]
    str x9, [x20, #PCI_MAX_TTL]

    // Inspect scopes for has_acting_scopes / has_other_scopes
    ldp x22, x23, [x21, #CP_SCOPES]
    mov x24, #0
2:  cmp x24, x23
    b.hs 3f
    lsl x9, x24, #6                 // * CSC_SIZE (64)
    add x25, x22, x9
    ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_actor
    bl p_memeq_c
    cbnz x0, 21f
    ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_harness
    bl p_memeq_c
    cbnz x0, 21f
    ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_session
    bl p_memeq_c
    cbnz x0, 21f
    mov x9, #1
    str x9, [x20, #PCI_HAS_OTHER]
    b 22f
21: mov x9, #1
    str x9, [x20, #PCI_HAS_ACTING]
22: add x24, x24, #1
    b 2b

3:  // Build POLICY_CAP_RULE array: repo statuses then repo groups
    ldr x22, [x21, #CP_NSTATUSES]
    ldr x23, [x21, #CP_NGROUPS]
    add x24, x22, x23
    cbz x24, .pci_i_ret
    mov x9, #PCR_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x25, x0                     // rules*
    stp x25, x24, [x20, #PCI_RULES]

    // Repo statuses
    ldr x26, [x21, #CP_STATUSES]
    mov x27, #0
4:  cmp x27, x22
    b.hs 5f
    lsl x9, x27, #5                 // * CS_SIZE (32)
    add x28, x26, x9
    mov x9, #PCR_SIZE
    madd x10, x27, x9, x25
    str x10, [sp, #128]
    ldp x11, x12, [x28, #CS_NAME]
    stp x11, x12, [x10, #PCR_NAME]
    str xzr, [x10, #PCR_IS_GROUP]
    ldp x11, x12, [x28, #CS_SOFT]
    stp x11, x12, [x10, #PCR_SOFT]
    // Member list: [ascii_lower(trimmed(name))]
    ldp x0, x1, [x28, #CS_NAME]
    bl p_strip_ascii
    cbz x1, 45f
    mov x28, x0
    str x1, [sp, #136]
    mov x0, #16
    bl SYM(arena_alloc)
    mov x10, x0
    str x10, [sp, #112]
    mov x0, x28
    ldr x1, [sp, #136]
    mov x2, x10
    bl p_ascii_lower
    ldr x10, [sp, #128]
    ldr x11, [sp, #112]
    mov x12, #1
    stp x11, x12, [x10, #PCR_STATUSES]
45: add x27, x27, #1
    b 4b

5:  // Repo groups
    ldr x26, [x21, #CP_GROUPS]
    mov x27, #0
6:  cmp x27, x23
    b.hs .pci_i_ret
    mov x9, #CG_SIZE
    madd x28, x27, x9, x26          // CAP_GRP*
    add x9, x22, x27
    mov x10, #PCR_SIZE
    madd x10, x9, x10, x25          // dst POLICY_CAP_RULE*
    str x10, [sp, #128]
    ldp x11, x12, [x28, #CG_NAME]
    stp x11, x12, [x10, #PCR_NAME]
    mov x11, #1
    str x11, [x10, #PCR_IS_GROUP]
    ldp x11, x12, [x28, #CG_SOFT]
    stp x11, x12, [x10, #PCR_SOFT]
    // Deduped ascii-lowered trimmed member statuses
    add x11, sp, #96
    stp xzr, xzr, [x11]
    str xzr, [x11, #16]
    ldp x21, x12, [x28, #CG_STATUSES]
    str x12, [sp, #136]
    mov x28, #0
61: ldr x12, [sp, #136]
    cmp x28, x12
    b.hs 65f
    add x9, x21, x28, lsl #4
    ldp x0, x1, [x9]
    bl p_strip_ascii
    cbz x1, 64f
    add x2, sp, #144
    bl p_ascii_lower
    // Check if already in sp+96 PVEC
    ldp x2, x3, [sp, #96]
    ldp x0, x1, [sp, #144]
    bl p_has_ascii_str
    cbnz x0, 64f
    add x0, sp, #96
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
64: add x28, x28, #1
    b 61b
65: ldr x10, [sp, #128]
    ldp x11, x12, [sp, #96]
    stp x11, x12, [x10, #PCR_STATUSES]
    ldr x21, [x19, #POL_CAP]        // restore x21
    add x27, x27, #1
    b 6b

.pci_i_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(policy_capacity_info)

// ---- Capacity Evaluation Internal Structs & Helpers

// CAP_ROW:
#define CR_ID       0       // STR
#define CR_CUR_ST   16      // STR (p=0 if new issue from move)
#define CR_CUR_TY   32      // STR
#define CR_PROSP_ST 48      // STR
#define CR_PROSP_TY 64      // STR
#define CR_ASGN     80      // STR (as it is in the issue, p=0 if none)
#define CREC_FLAGS  96      // u64: bit0=cur_set, bit1=prosp_set, bit2=exempt, bit3=pop
#define CREC_DOWN   104     // u64: G_TURN when p_cap_reach came by from above
#define CREC_UP     112     // u64: from below
#define CREC_SIZE   128

// CAP_EDGE: from an issue to one of its parents
#define CE_CHILD    0       // u64: its row
#define CE_PARENT   8       // i64: the parent's row, -1 if no issue has this id
#define CE_ID       16      // STR: the parent's id
#define CE_SIZE     32

// CAP_GRAPH: the edges by row. The part of row i in a list begins at its [i] and ends at its [i + 1]
#define G_TURN      0       // u64
#define G_DOWN      8       // u64 *
#define G_KIDS      16      // u64 *: rows
#define G_UP        24      // u64 *
#define G_FOLKS     32      // i64 *: rows, or -1
#define G_LINKS     40      // CAP_EDGE **, beside G_FOLKS
#define G_QUEUE     48      // u64 *: rows
#define G_SIZE      64

// CAP_WORK:
#define CW_CAP      0       // CAP_POL*
#define CW_CTX      8       // const POLICY_CAP_CTX*
#define CW_ROWS     16      // CAP_ROW*
#define CW_NROWS    24      // u64
#define CW_EDGES    32      // CAP_EDGE*
#define CW_NEDGES   40      // u64
#define CW_WARNS    48      // PVEC* of POLICY_CAP_WARN (224B)
#define CW_GRAPH    56      // CAP_GRAPH *, or 0 if there are no edges
#define CW_SIZE     64

// p_cap_status_in(x0 = cand_p, x1 = cand_n, x2 = const STR *members, x3 = nmembers) -> 1 or 0
p_cap_status_in:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz x0, 8f
    mov x21, x2
    mov x22, x3
    bl p_strip_ascii
    mov x19, x0
    mov x20, x1
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    bl p_strip_ascii
    mov x2, x19
    mov x3, x20
    bl p_ascii_ci_eq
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

// p_cap_enters(x0 = const POLICY_CAP_MOVE *tr, x1 = members*, x2 = nmembers) -> 1 or 0
p_cap_enters:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x0, x1, [x19, #PCM_FROM]
    cbz x0, 1f
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in
    cbnz x0, 8f
1:  ldp x0, x1, [x19, #PCM_TO]
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_cap_drains(x0 = const POLICY_CAP_MOVE *tr, x1 = members*, x2 = nmembers) -> 1 or 0
p_cap_drains:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x0, x1, [x19, #PCM_FROM]
    cbz x0, 8f
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in
    cbz x0, 8f
    ldp x0, x1, [x19, #PCM_TO]
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_cap_blamed(x0 = moves*, x1 = nmoves, x2 = members*, x3 = nmembers) -> const POLICY_CAP_MOVE* or 0
p_cap_blamed:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz x1, 8f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x20
    b.hs 7f
    mov x9, #PCM_SIZE
    madd x0, x23, x9, x19
    mov x1, x21
    mov x2, x22
    bl p_cap_enters
    cbnz x0, 6f
    add x23, x23, #1
    b 1b
6:  mov x9, #PCM_SIZE
    madd x0, x23, x9, x19
    b 9f
7:  mov x0, x19                     // fallback: first move
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cap_find_row(x0 = CAP_WORK *, x1 = id_p, x2 = id_n) -> idx or -1. The rows begin with the issues of the set, in its order
p_cap_find_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #CW_ROWS]
    mov x21, x1
    mov x22, x2
    ldr x9, [x0, #CW_CTX]
    ldr x0, [x9, #PCC_SET]
    cbz x0, 0f
    bl SYM(set_find)
    tbz x0, #63, 9f
0:  mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    ldp x0, x1, [x19, #CR_ID]
    mov x2, x21
    mov x3, x22
    bl p_memeq
    cbnz x0, 7f
    add x19, x19, #CREC_SIZE
    add x23, x23, #1
    b 1b
7:  mov x0, x23
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_cap_is_exempt(x0 = CAP_WORK *, x1 = id STR*, x2 = kind_c, x3 = name STR*) -> 1 or 0
p_cap_is_exempt:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // cw
    ldr x20, [x19, #CW_CAP]         // cap
    ldr x9, [x20, #CP_NEX_PROVS]
    cbz x9, 8f                      // no authorized providers -> never exempt
    mov x21, x1                     // id STR*
    mov x22, x2                     // kind_c
    mov x23, x3                     // name STR*
    ldr x24, [x19, #CW_CTX]         // ctx
    ldp x25, x26, [x24, #PCC_EXEMPTS]
    mov x27, #0
1:  cmp x27, x26
    b.hs 8f
    mov x9, #PCE_SIZE
    madd x28, x27, x9, x25          // POLICY_CAP_EXEMPT*
    ldr x9, [x28, #PCE_ENDED]
    cbnz x9, 4f
    // Check expiry: INT64_MIN (0x8000000000000000) means no expiry; else must have expires > now_sec
    ldr x9, [x28, #PCE_EXPIRES]
    mov x10, #1
    lsl x10, x10, #63
    cmp x9, x10
    b.eq 2f
    ldr x11, [x24, #PCC_NOW_SEC]
    cmp x9, x11
    b.le 4f
2:  // Check issue_id match (exact bytes)
    ldp x0, x1, [x28, #PCE_ID]
    ldp x2, x3, [x21]
    bl p_memeq
    cbz x0, 4f
    // Check kind match (trimmed ASCII ci)
    ldp x0, x1, [x28, #PCE_KIND]
    bl p_strip_ascii
    mov x2, x22
    bl p_ascii_ci_eq_c
    cbz x0, 4f
    // Check name match (trimmed ASCII ci)
    ldp x0, x1, [x28, #PCE_NAME]
    bl p_strip_ascii
    mov x2, x0
    mov x3, x1
    ldp x0, x1, [x23]
    str x2, [sp, #96]
    str x3, [sp, #104]
    bl p_strip_ascii
    ldp x2, x3, [sp, #96]
    bl p_ascii_ci_eq
    cbz x0, 4f
    // Check provider authorized (trimmed ASCII ci in cap->ex_provs)
    ldp x0, x1, [x28, #PCE_PROV]
    bl p_strip_ascii
    cbz x1, 4f
    ldp x2, x3, [x20, #CP_EX_PROVS]
    bl p_cap_status_in
    cbnz x0, 7f
4:  add x27, x27, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_cap_weight_for(x0 = CAP_POL *, x1 = id STR*, x2 = type STR*) -> u64 weight
p_cap_weight_for:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cap
    mov x20, x1                     // id STR*
    mov x21, x2                     // type STR*
    // 1. Check weight_issues (exact match)
    ldp x22, x23, [x19, #CP_WT_ISSUES]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #CKV_SIZE
    madd x10, x24, x9, x22
    ldp x0, x1, [x10, #CKV_KEY]
    ldp x2, x3, [x20]
    bl p_memeq
    cbnz x0, 15f
    add x24, x24, #1
    b 1b
15: mov x9, #CKV_SIZE
    madd x10, x24, x9, x22
    ldr x0, [x10, #CKV_VAL]
    b 9f
2:  // 2. Check weight_types (trimmed ASCII ci)
    ldp x22, x23, [x19, #CP_WT_TYPES]
    ldp x0, x1, [x21]
    bl p_strip_ascii
    stp x0, x1, [sp, #64]
    mov x24, #0
3:  cmp x24, x23
    b.hs 4f
    mov x9, #CKV_SIZE
    madd x10, x24, x9, x22
    ldp x0, x1, [x10, #CKV_KEY]
    bl p_strip_ascii
    ldp x2, x3, [sp, #64]
    bl p_ascii_ci_eq
    cbnz x0, 35f
    add x24, x24, #1
    b 3b
35: mov x9, #CKV_SIZE
    madd x10, x24, x9, x22
    ldr x0, [x10, #CKV_VAL]
    b 9f
4:  ldr x0, [x19, #CP_WT_DEF]
    tbnz x0, #63, 41f
    b 9f
41: mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cap_graph(CAP_WORK *): who is above and below whom, from CW_EDGES, for p_cap_reach. No edges: no graph
//   x19 cw  x20 CAP_GRAPH  x21 rows  x22 edges  x23 how many
p_cap_graph:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    str xzr, [x19, #CW_GRAPH]
    ldp x22, x23, [x19, #CW_EDGES]
    cbz x23, 9f
    ldr x21, [x19, #CW_NROWS]
    mov x0, #G_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    str x20, [x19, #CW_GRAPH]
    add x0, x21, #2
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_DOWN]
    add x0, x21, #2
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_UP]
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_KIDS]
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_FOLKS]
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_LINKS]
    add x0, x21, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #G_QUEUE]
    // how many each one has, two places further on: after the sums and the filling, [i] and [i + 1] are where the part of row i begins and ends
    ldr x4, [x20, #G_DOWN]
    ldr x5, [x20, #G_UP]
    mov x9, x22
    mov x10, x23
1:  ldp x11, x12, [x9, #CE_CHILD]
    add x13, x5, x11, lsl #3
    ldr x14, [x13, #16]
    add x14, x14, #1
    str x14, [x13, #16]
    tbnz x12, #63, 2f
    add x13, x4, x12, lsl #3
    ldr x14, [x13, #16]
    add x14, x14, #1
    str x14, [x13, #16]
2:  add x9, x9, #CE_SIZE
    subs x10, x10, #1
    b.ne 1b
    mov x9, #0
    mov x11, #0
    mov x12, #0
3:  add x13, x4, x9, lsl #3
    ldr x14, [x13]
    add x11, x11, x14
    str x11, [x13]
    add x13, x5, x9, lsl #3
    ldr x14, [x13]
    add x12, x12, x14
    str x12, [x13]
    add x9, x9, #1
    add x10, x21, #2
    cmp x9, x10
    b.lo 3b
    ldr x6, [x20, #G_KIDS]
    ldr x7, [x20, #G_FOLKS]
    ldr x8, [x20, #G_LINKS]
    mov x9, x22
    mov x10, x23
4:  ldp x11, x12, [x9, #CE_CHILD]
    add x13, x5, x11, lsl #3
    ldr x14, [x13, #8]
    str x12, [x7, x14, lsl #3]
    str x9, [x8, x14, lsl #3]
    add x14, x14, #1
    str x14, [x13, #8]
    tbnz x12, #63, 5f
    add x13, x4, x12, lsl #3
    ldr x14, [x13, #8]
    str x11, [x6, x14, lsl #3]
    add x14, x14, #1
    str x14, [x13, #8]
5:  add x9, x9, #CE_SIZE
    subs x10, x10, #1
    b.ne 4b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_cap_reach(CAP_WORK *, row, up, mask) -> 1 if there is a row above it (up: 1) or below it (0) with one of these flags that hasn't been
// reached the other way round since the last p_cap_turn. All that it comes by are marked as reached this way, unless it finds one (leaf)
p_cap_reach:
    ldr x4, [x0, #CW_GRAPH]
    cbz x4, 8f
    ldr x5, [x0, #CW_ROWS]
    ldr x6, [x4, #G_TURN]
    ldr x7, [x4, #G_QUEUE]
    cbnz x2, 1f
    ldr x8, [x4, #G_DOWN]
    ldr x9, [x4, #G_KIDS]
    mov x10, #CREC_DOWN
    mov x11, #CREC_UP
    b 2f
1:  ldr x8, [x4, #G_UP]
    ldr x9, [x4, #G_FOLKS]
    mov x10, #CREC_UP
    mov x11, #CREC_DOWN
2:  str x1, [x7]
    add x12, x5, x1, lsl #7         // * CREC_SIZE
    str x6, [x12, x10]
    mov x13, #0
    mov x14, #1
3:  cmp x13, x14
    b.hs 8f
    ldr x1, [x7, x13, lsl #3]
    add x13, x13, #1
    add x15, x8, x1, lsl #3
    ldp x16, x17, [x15]
4:  cmp x16, x17
    b.hs 3b
    ldr x1, [x9, x16, lsl #3]
    add x16, x16, #1
    tbnz x1, #63, 4b                // no issue has this id
    add x12, x5, x1, lsl #7
    ldr x15, [x12, x10]
    cmp x15, x6
    b.eq 4b
    str x6, [x12, x10]
    str x1, [x7, x14, lsl #3]
    add x14, x14, #1
    ldr x15, [x12, #CREC_FLAGS]
    tst x15, x3
    b.eq 4b
    ldr x15, [x12, x11]
    cmp x15, x6
    b.eq 4b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// p_cap_turn(CAP_WORK *): nothing is reached any more (leaf)
p_cap_turn:
    ldr x9, [x0, #CW_GRAPH]
    cbz x9, 9f
    ldr x10, [x9, #G_TURN]
    add x10, x10, #1
    str x10, [x9, #G_TURN]
9:  ret

// p_cap_smaller(STR *best, p, n): the smaller of the two, if there is one yet
p_cap_smaller:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x2, x3, [x19]
    cbz x2, 1f
    mov x0, x20
    mov x1, x21
    bl p_cmp_bytes
    tbz x0, #63, 9f
1:  stp x20, x21, [x19]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_cap_root_of(CAP_WORK *, STR *id, STR *out): CapacitySubtreeIndex::root_of: of all that are above it and have nothing above them, the first
// in the order of bytes, which may be an id that no issue has. In a ring that nothing is above: the first of the ring
//   x19 cw  x20 graph  x21 out  x22 the row  x23 head  x24 tail  x25 the link  x26 where the row's links end
p_cap_root_of:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = STR the first that ends a way up, [sp, #96] = STR the first of all
    mov x19, x0
    mov x21, x2
    ldp x9, x10, [x1]
    stp x9, x10, [x21]
    ldr x20, [x19, #CW_GRAPH]
    cbz x20, 9f
    mov x1, x9
    mov x2, x10
    bl p_cap_find_row
    tbnz x0, #63, 9f
    mov x22, x0
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    mov x0, x19
    bl p_cap_turn
    ldr x9, [x20, #G_QUEUE]
    str x22, [x9]
    ldr x9, [x19, #CW_ROWS]
    add x9, x9, x22, lsl #7
    ldr x10, [x20, #G_TURN]
    str x10, [x9, #CREC_UP]
    mov x23, #0
    mov x24, #1
1:  cmp x23, x24
    b.hs 7f
    ldr x9, [x20, #G_QUEUE]
    ldr x22, [x9, x23, lsl #3]
    add x23, x23, #1
    ldr x9, [x19, #CW_ROWS]
    add x9, x9, x22, lsl #7
    ldp x1, x2, [x9, #CR_ID]
    add x0, sp, #96
    bl p_cap_smaller
    ldr x9, [x20, #G_UP]
    add x9, x9, x22, lsl #3
    ldp x25, x26, [x9]
    cmp x25, x26
    b.lo 2f
    ldr x9, [x19, #CW_ROWS]
    add x9, x9, x22, lsl #7
    ldp x1, x2, [x9, #CR_ID]
    add x0, sp, #80
    bl p_cap_smaller
    b 1b
2:  cmp x25, x26
    b.hs 1b
    ldr x9, [x20, #G_FOLKS]
    ldr x10, [x9, x25, lsl #3]
    ldr x9, [x20, #G_LINKS]
    ldr x11, [x9, x25, lsl #3]
    add x25, x25, #1
    tbnz x10, #63, 3f
    ldr x9, [x19, #CW_ROWS]
    add x9, x9, x10, lsl #7
    ldr x12, [x20, #G_TURN]
    ldr x13, [x9, #CREC_UP]
    cmp x12, x13
    b.eq 2b
    str x12, [x9, #CREC_UP]
    ldr x9, [x20, #G_QUEUE]
    str x10, [x9, x24, lsl #3]
    add x24, x24, #1
    b 2b
3:  ldp x1, x2, [x11, #CE_ID]
    add x0, sp, #80
    bl p_cap_smaller
    b 2b
7:  ldp x9, x10, [sp, #80]
    cbnz x9, 8f
    ldp x9, x10, [sp, #96]
8:  stp x9, x10, [x21]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// p_cap_count_rows(CAP_WORK *, mask, int64_t out[2]) -> how much the rows with this flag (1: as it is, 2: as it will be) take up. out: how many
// don't count since one below them (leaf_work) or above them (roots) does, and what the exempt ones would take up. -1 for none. An exempt issue
// doesn't count, but what is above or below it still sees it. A ring of parents is one place: its members don't take each other's
//   x19 cw  x20 mask  x21 out  x22 the row  x23 its number  x24 how many  x25 the count  x26 exempt  x27 mode: 0 all, 1 weighted, 2 leaf_work,
//   3 roots  x28 left out
p_cap_count_rows:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x27, #1
    ldr x9, [x19, #CW_CAP]
    ldp x0, x1, [x9, #CP_MODE]
    ADDR x2, p_lit_weighted
    bl p_memeq_c
    cbnz x0, 1f
    mov x27, #2
    ldr x9, [x19, #CW_CAP]
    ldp x0, x1, [x9, #CP_MODE]
    ADDR x2, p_lit_leaf_work
    bl p_memeq_c
    cbnz x0, 1f
    mov x27, #3
    ldr x9, [x19, #CW_CAP]
    ldp x0, x1, [x9, #CP_MODE]
    ADDR x2, p_lit_roots
    bl p_memeq_c
    cbnz x0, 1f
    mov x27, #0
1:  ldp x22, x24, [x19, #CW_ROWS]
    mov x23, #0
    mov x25, #0
    mov x26, #0
    mov x28, #0
2:  cmp x23, x24
    b.hs 8f
    ldr x9, [x22, #CREC_FLAGS]
    tst x9, x20
    b.eq 7f
    cmp x27, #1
    b.lo 5f
    b.hi 3f
    ldr x0, [x19, #CW_CAP]
    add x1, x22, #CR_ID
    add x2, x22, #CR_CUR_TY
    add x9, x22, #CR_PROSP_TY
    cmp x20, #2
    csel x2, x9, x2, eq
    bl p_cap_weight_for
    b 6f
3:  mov x0, x19
    bl p_cap_turn
    mov x0, x19
    mov x1, x23
    mov x2, #1
    cmp x27, #2
    csel x2, x2, xzr, eq
    mov x3, #0
    bl p_cap_reach
    mov x0, x19
    mov x1, x23
    mov x2, #1
    cmp x27, #2
    csel x2, x2, xzr, ne
    mov x3, x20
    bl p_cap_reach
    cbz x0, 5f
    add x28, x28, #1
    b 7f
5:  mov x0, #1
6:  ldr x9, [x22, #CREC_FLAGS]
    tbnz x9, #2, 61f
    adds x25, x25, x0
    b.cc 7f
    mov x25, #-1
    b 7f
61: adds x26, x26, x0
    b.cc 7f
    mov x26, #-1
7:  add x22, x22, #CREC_SIZE
    add x23, x23, #1
    b 2b
8:  cbz x21, 9f
    mov x9, #-1
    cmp x27, #2
    csel x28, x28, x9, hs
    cmp x26, #0
    csel x26, x26, x9, ne
    stp x28, x26, [x21]
9:  mov x0, x25
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// p_cap_repo_counts(CAP_WORK *, members, nmembers, params *)
// params: [0]=kind_c, [8]=name STR*, [16]=cur_out, [24]=prosp_out, [32]=agg_out, [40]=exempt_out
//   x19 cw  x20 members  x21 nmembers  x22 params  x23 the row  x24 how many are left  x25 its flags
p_cap_repo_counts:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x23, x24, [x19, #CW_ROWS]
1:  cbz x24, 4f
    mov x25, #0
    ldp x0, x1, [x23, #CR_CUR_ST]
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in              // 0 for a new issue: it hasn't one
    cbz x0, 2f
    orr x25, x25, #1
2:  ldp x0, x1, [x23, #CR_PROSP_ST]
    mov x2, x20
    mov x3, x21
    bl p_cap_status_in
    cbz x0, 3f
    orr x25, x25, #2
3:  cbz x25, 31f
    mov x0, x19
    add x1, x23, #CR_ID
    ldp x2, x3, [x22]
    bl p_cap_is_exempt
    cbz x0, 31f
    orr x25, x25, #4
31: str x25, [x23, #CREC_FLAGS]
    add x23, x23, #CREC_SIZE
    sub x24, x24, #1
    b 1b
4:  mov x0, x19
    mov x1, #1
    mov x2, #0
    bl p_cap_count_rows
    str x0, [x22, #16]
    mov x0, x19
    mov x1, #2
    add x2, x22, #32
    bl p_cap_count_rows
    str x0, [x22, #24]
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cap_format_evidence(x0 = POLICY_CAP_WARN *ev, x1 = is_violation [0=warn, 1=viol])
// Populates ev->warning_text (PCW_TEXT) and ev->warning_json (PCW_JSON).
#define PCFE_FRAME 480
p_cap_format_evidence:
    sub sp, sp, #PCFE_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]   = text PVEC
    // [sp, #96..215]  = json keys[15] (120B)
    // [sp, #224..463] = json vals[15] (240B)
    // [sp, #464..471] = nfields
    mov x19, x0                     // ev
    mov x20, x1                     // is_violation
    add x21, sp, #64
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]

    // 1. Format warning/violation display text (setup_rest.rt:725-820)
    cbnz x20, 10f
    // Soft warning text
    mov x0, x21
    ADDR x1, p_cw_tr1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_ID]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_from
    bl p_buf_push_c
    ldp x1, x2, [x19, #PCW_FROM]
    cbnz x1, 1f
    ADDR x1, p_lit_initial_ang
    mov x2, #9
1:  mov x0, x21
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_to
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_TO]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_lit_semi_sp
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_SCOPE]
    bl p_buf_push
    mov x0, x21
    mov w1, #' '
    bl p_buf_push_b
    mov x0, x21
    ldp x1, x2, [x19, #PCW_KIND]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_cap1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_NAME]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    ldp x1, x2, [x19, #PCW_SKEY]
    cbz x1, 2f
    mov x0, x21
    ADDR x1, p_cw_for
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_SKEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
2:  mov x0, x21
    ADDR x1, p_cw_soft1
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_CUR]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cw_prosp
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_PROSP]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cw_soft2
    bl p_buf_push_c
    ldr x1, [x19, #PCW_SOFT]
    tbnz x1, #63, 21f
    b 22f
21: mov x1, #0
22: mov x0, x21
    bl p_buf_push_u64
    b 25f

10: // Hard violation text
    mov x0, x21
    ADDR x1, p_cv_tr1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_ID]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_from
    bl p_buf_push_c
    ldp x1, x2, [x19, #PCW_FROM]
    cbnz x1, 11f
    ADDR x1, p_lit_initial_ang
    mov x2, #9
11: mov x0, x21
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_to
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_TO]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_SCOPE]
    bl p_buf_push
    // Check if capacity_kind starts with "admission_"
    ldp x0, x1, [x19, #PCW_KIND]
    ADDR x2, p_lit_adm_pfx
    bl p_starts_c
    cbz x0, 15f
    mov x0, x21
    ADDR x1, p_cv_adm1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_NAME]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cv_adm2
    bl p_buf_push_c
    ldr x1, [x19, #PCW_HARD]
    tbnz x1, #63, 12f
    b 13f
12: mov x1, #0
13: mov x0, x21
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cv_adm3
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_CUR]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cw_prosp
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_PROSP]
    bl p_buf_push_u64
    b 25f

15: mov x0, x21
    mov w1, #' '
    bl p_buf_push_b
    mov x0, x21
    ldp x1, x2, [x19, #PCW_KIND]
    bl p_buf_push
    mov x0, x21
    ADDR x1, p_cw_cap1
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_NAME]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
    ldp x1, x2, [x19, #PCW_SKEY]
    cbz x1, 16f
    mov x0, x21
    ADDR x1, p_cw_for
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_SKEY]
    bl p_buf_push
    mov x0, x21
    mov w1, #'\''
    bl p_buf_push_b
16: mov x0, x21
    ADDR x1, p_cv_hard1
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_CUR]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cw_prosp
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_PROSP]
    bl p_buf_push_u64
    mov x0, x21
    ADDR x1, p_cv_hard2
    bl p_buf_push_c
    ldr x1, [x19, #PCW_HARD]
    tbnz x1, #63, 17f
    b 18f
17: mov x1, #0
18: mov x0, x21
    bl p_buf_push_u64

25: // Counting suffix (only when counting_mode != "all")
    ldp x0, x1, [x19, #PCW_MODE]
    ADDR x2, p_lit_all
    bl p_memeq_c
    cbnz x0, 27f
    mov x0, x21
    ADDR x1, p_cw_cnt
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_MODE]
    bl p_buf_push
    ldr x9, [x19, #PCW_AGG]
    tbnz x9, #63, 27f
    mov x0, x21
    ADDR x1, p_cw_agg
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_AGG]
    bl p_buf_push_u64
27: // Exempt suffix
    ldr x9, [x19, #PCW_EXEMPT]
    tbnz x9, #63, 28f
    mov x0, x21
    ADDR x1, p_cw_ex
    bl p_buf_push_c
    mov x0, x21
    ldr x1, [x19, #PCW_EXEMPT]
    bl p_buf_push_u64
28: // Policy path + closing
    mov x0, x21
    ADDR x1, p_cw_pol
    bl p_buf_push_c
    mov x0, x21
    ldp x1, x2, [x19, #PCW_PPATH]
    bl p_buf_push
    cbnz x20, 29f
    mov x0, x21
    ADDR x1, p_cw_tail
    bl p_buf_push_c
    b 30f
29: mov x0, x21
    mov w1, #')'
    bl p_buf_push_b
30: mov x0, x21
    add x1, x19, #PCW_TEXT
    bl p_buf_str

    // 2. Build compact CapEvidence JSON into PCW_JSON (exact field order of setup_rest.rt:900-942)
    mov x22, #0                     // field index
    add x23, sp, #96                // keys base
    add x24, sp, #224               // vals base
    // issue_id
    ADDR x9, p_lit_issue_id
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_ID]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // from_status (string or null)
    ADDR x9, p_lit_from_st
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_FROM]
    cbnz x0, 31f
    ADDR x9, p_lit_null
    mov x10, #4
    add x11, x24, x22, lsl #4
    stp x9, x10, [x11]
    b 32f
31: add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
32: add x22, x22, #1
    // to_status
    ADDR x9, p_lit_to_st
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_TO]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // capacity_kind
    ADDR x9, p_lit_cap_kind
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_KIND]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // capacity_name
    ADDR x9, p_lit_cap_name
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_NAME]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // scope
    ADDR x9, p_lit_scope
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_SCOPE]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // scope_key (skip if p == 0)
    ldp x0, x1, [x19, #PCW_SKEY]
    cbz x0, 33f
    ADDR x9, p_lit_scope_key
    str x9, [x23, x22, lsl #3]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
33: // counting_mode
    ADDR x9, p_lit_cnt_mode
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_MODE]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1
    // aggregate_parents_excluded (skip if < 0)
    ldr x0, [x19, #PCW_AGG]
    tbnz x0, #63, 34f
    ADDR x9, p_lit_agg_excl
    str x9, [x23, x22, lsl #3]
    add x1, x24, x22, lsl #4
    bl p_u64_str
    add x22, x22, #1
34: // exempt (skip if < 0)
    ldr x0, [x19, #PCW_EXEMPT]
    tbnz x0, #63, 35f
    ADDR x9, p_lit_exempt
    str x9, [x23, x22, lsl #3]
    add x1, x24, x22, lsl #4
    bl p_u64_str
    add x22, x22, #1
35: // current
    ADDR x9, p_lit_current
    str x9, [x23, x22, lsl #3]
    ldr x0, [x19, #PCW_CUR]
    add x1, x24, x22, lsl #4
    bl p_u64_str
    add x22, x22, #1
    // prospective
    ADDR x9, p_lit_prosp
    str x9, [x23, x22, lsl #3]
    ldr x0, [x19, #PCW_PROSP]
    add x1, x24, x22, lsl #4
    bl p_u64_str
    add x22, x22, #1
    // soft_limit (number or null)
    ADDR x9, p_lit_soft_lim
    str x9, [x23, x22, lsl #3]
    ldr x0, [x19, #PCW_SOFT]
    tbnz x0, #63, 36f
    add x1, x24, x22, lsl #4
    bl p_u64_str
    b 37f
36: ADDR x9, p_lit_null
    mov x10, #4
    add x11, x24, x22, lsl #4
    stp x9, x10, [x11]
37: add x22, x22, #1
    // hard_limit (number or null)
    ADDR x9, p_lit_hard_lim
    str x9, [x23, x22, lsl #3]
    ldr x0, [x19, #PCW_HARD]
    tbnz x0, #63, 38f
    add x1, x24, x22, lsl #4
    bl p_u64_str
    b 39f
38: ADDR x9, p_lit_null
    mov x10, #4
    add x11, x24, x22, lsl #4
    stp x9, x10, [x11]
39: add x22, x22, #1
    // policy_path
    ADDR x9, p_lit_pol_path
    str x9, [x23, x22, lsl #3]
    ldp x0, x1, [x19, #PCW_PPATH]
    add x2, x24, x22, lsl #4
    bl SYM(err_jtext)
    add x22, x22, #1

    mov x0, x23
    mov x1, x24
    mov x2, x22
    add x3, x19, #PCW_JSON
    bl SYM(err_ctx_object)

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCFE_FRAME
    ret

// p_cap_emit_violation(x0 = POLICY_CAP_WARN *ev) -> exit 4
p_cap_emit_violation:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    bl p_cap_format_evidence
    ADDR x9, p_cap_hint
    mov x10, #p_cap_hint_len
    stp x9, x10, [sp, #32]
    ADDR x0, p_code_cap_exc
    add x1, x19, #PCW_TEXT
    mov x2, #1
    add x3, sp, #32
    add x4, x19, #PCW_JSON
    bl SYM(error_put)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// p_cap_decision(x0 = cur, x1 = prosp, x2 = soft, x3 = hard) -> 0 ok, 1 warn, 2 viol (leaf)
p_cap_decision:
    cmp x0, x1
    b.hs 9f
    tbnz x3, #63, 1f
    cmp x1, x3
    b.hi 8f
1:  tbnz x2, #63, 9f
    cmp x1, x2
    b.hs 7f
9:  mov x0, #0
    ret
7:  mov x0, #1
    ret
8:  mov x0, #2
    ret

// p_cap_occ_field(x0 = const POLICY_CAP_CTX *ctx, x1 = id STR*, x2 = field_off [PCO_ACTOR/HARNESS/SESSION], x3 = STR *out) -> 1 found, 0 none
p_cap_occ_field:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp xzr, xzr, [x3]
    ldp x19, x20, [x0, #PCC_OCC]
    mov x21, x1
    mov x22, x2
    mov x23, x3
    mov x24, #0
1:  cmp x24, x20
    b.hs 8f
    lsl x9, x24, #6                 // * PCO_SIZE (64)
    add x10, x19, x9
    ldp x0, x1, [x10, #PCO_ID]
    ldp x2, x3, [x21]
    bl p_memeq
    cbnz x0, 2f
    add x24, x24, #1
    b 1b
2:  lsl x9, x24, #6
    add x10, x19, x9
    add x10, x10, x22
    ldp x0, x1, [x10]
    cbz x0, 8f
    mov x2, x23
    bl p_trim_uni
    ldr x9, [x23, #8]
    cbz x9, 8f
    mov x0, #1
    b 9f
8:  stp xzr, xzr, [x23]
    mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cap_scope_enter_key(x0 = CAP_WORK *, x1 = scope_kind STR*, x2 = acting_key STR* or 0, x3 = move PCM*, x4 = STR *out) -> 1 has key, 0 none
p_cap_scope_enter_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // cw
    mov x20, x1                     // scope_kind STR*
    mov x21, x2                     // acting_key*
    mov x22, x3                     // move*
    mov x23, x4                     // out*
    stp xzr, xzr, [x23]
    ldp x0, x1, [x20]
    ADDR x2, p_lit_repository
    bl p_memeq_c
    cbnz x0, 7f                     // repository -> empty key (valid!)
    ldp x0, x1, [x20]
    ADDR x2, p_lit_assignee
    bl p_memeq_c
    cbnz x0, 2f
    ldp x0, x1, [x20]
    ADDR x2, p_lit_subtree
    bl p_memeq_c
    cbnz x0, 3f
    // actor / harness / session
    cbz x21, 8f
    ldp x9, x10, [x21]
    cbz x10, 8f
    stp x9, x10, [x23]
    b 7f
2:  ldp x0, x1, [x22, #PCM_PROSP_ASGN]
    cbz x0, 8f
    mov x2, x23
    bl p_trim_uni
    ldr x9, [x23, #8]
    cbz x9, 8f
    b 7f
3:  mov x0, x19
    add x1, x22, #PCM_ID
    mov x2, x23
    bl p_cap_root_of
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// p_cap_scope_drain_key(x0 = CAP_WORK *, x1 = scope_kind STR*, x2 = move PCM*, x3 = STR *out) -> 1 has key, 0 none
p_cap_scope_drain_key:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    stp xzr, xzr, [x22]
    ldp x0, x1, [x20]
    ADDR x2, p_lit_repository
    bl p_memeq_c
    cbnz x0, 7f
    ldp x0, x1, [x20]
    ADDR x2, p_lit_actor
    bl p_memeq_c
    cbz x0, 1f
    ldr x0, [x19, #CW_CTX]
    add x1, x21, #PCM_ID
    mov x2, #PCO_ACTOR
    mov x3, x22
    bl p_cap_occ_field
    b 9f
1:  ldp x0, x1, [x20]
    ADDR x2, p_lit_harness
    bl p_memeq_c
    cbz x0, 2f
    ldr x0, [x19, #CW_CTX]
    add x1, x21, #PCM_ID
    mov x2, #PCO_HARNESS
    mov x3, x22
    bl p_cap_occ_field
    b 9f
2:  ldp x0, x1, [x20]
    ADDR x2, p_lit_session
    bl p_memeq_c
    cbz x0, 3f
    ldr x0, [x19, #CW_CTX]
    add x1, x21, #PCM_ID
    mov x2, #PCO_SESSION
    mov x3, x22
    bl p_cap_occ_field
    b 9f
3:  ldp x0, x1, [x20]
    ADDR x2, p_lit_assignee
    bl p_memeq_c
    cbz x0, 4f
    ldp x0, x1, [x21, #PCM_CUR_ASGN]
    cbz x0, 8f
    mov x2, x22
    bl p_trim_uni
    ldr x9, [x22, #8]
    cbz x9, 8f
    b 7f
4:  ldp x0, x1, [x20]
    ADDR x2, p_lit_subtree
    bl p_memeq_c
    cbz x0, 8f
    mov x0, x19
    add x1, x21, #PCM_ID
    mov x2, x22
    bl p_cap_root_of
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Scoped evaluation parameter block (128 bytes):
// [0]=scope_kind STR (16B), [16]=acting_key STR* (8B), [24]=kind_c (8B), [32]=name STR (16B),
// [48]=members STR* (8B), [56]=nmembers (8B), [64]=soft (8B), [72]=hard (8B), [80]=ppath STR (16B)
#define SP_SKIND    0
#define SP_AKEY     16
#define SP_KINDC    24
#define SP_NAME     32
#define SP_MEMB     48
#define SP_NMEMB    56
#define SP_SOFT     64
#define SP_HARD     72
#define SP_PPATH    80

// p_cap_eval_one_scoped(x0 = CAP_WORK *, x1 = params*) -> 0 ok, 4 violation emitted
#define PCEOS_FRAME 480
p_cap_eval_one_scoped:
    sub sp, sp, #PCEOS_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = cand_keys PVEC of STR
    // [sp, #128..143] = tmp key STR
    // [sp, #144..159] = tmp row_key STR
    // [sp, #160..383] = tmp POLICY_CAP_WARN (224B)
    // [sp, #384..391] = is_repo (0/1)
    // [sp, #392..399] = ki (key loop idx)
    // [sp, #400..407] = pop_count
    // [sp, #408..415] = exempt_count
    // [sp, #416..423] = added
    // [sp, #424..431] = drained
    // [sp, #432..439] = blamed PCM*
    // [sp, #440..447] = current
    // [sp, #448..455] = prospective
    mov x19, x0                     // cw
    mov x20, x1                     // params*
    ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_repository
    bl p_memeq_c
    str x0, [sp, #384]

    // 1. Collect candidate keys from non-exempt entering transitions
    add x21, sp, #96
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldr x9, [x19, #CW_CTX]
    ldp x22, x23, [x9, #PCC_MOVES]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #PCM_SIZE
    madd x25, x24, x9, x22
    mov x0, x19
    add x1, x25, #PCM_ID
    ldr x2, [x20, #SP_KINDC]
    add x3, x20, #SP_NAME
    bl p_cap_is_exempt
    cbnz x0, 15f
    mov x0, x25
    ldp x1, x2, [x20, #SP_MEMB]
    bl p_cap_enters
    cbz x0, 15f
    mov x0, x19
    add x1, x20, #SP_SKIND
    ldr x2, [x20, #SP_AKEY]
    mov x3, x25
    add x4, sp, #128
    bl p_cap_scope_enter_key
    cbz x0, 15f
    // Dedup candidate_keys (exact byte equality)
    ldp x26, x27, [x21, #PV_PTR]
    mov x28, #0
12: cmp x28, x27
    b.hs 13f
    add x9, x26, x28, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #128]
    bl p_memeq
    cbnz x0, 15f
    add x28, x28, #1
    b 12b
13: mov x0, x21
    mov x1, #16
    bl p_vec_push
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x0]
15: add x24, x24, #1
    b 1b

2:  // 2. For each candidate key, compute population, exempt, current, added, drained, prospective
    str xzr, [sp, #392]
.peos_kloop:
    ldr x24, [sp, #392]
    ldp x22, x23, [x21, #PV_PTR]
    cmp x24, x23
    b.hs .peos_ok
    add x9, x22, x24, lsl #4
    ldp x25, x26, [x9]              // key STR (x25=p, x26=n)
    str xzr, [sp, #400]             // pop_count
    str xzr, [sp, #408]             // exempt_count

    ldp x27, x28, [x19, #CW_ROWS]
    mov x22, #0                     // row idx
.peos_rloop:
    cmp x22, x28
    b.hs .peos_moves
    mov x9, #CREC_SIZE
    madd x23, x22, x9, x27          // CAP_ROW*
    ldr x9, [x23, #CREC_FLAGS]
    bic x9, x9, #8                  // clear bit3 (in_pop)
    str x9, [x23, #CREC_FLAGS]
    ldp x0, x1, [x23, #CR_CUR_ST]
    cbz x0, .peos_rnext
    ldp x2, x3, [x20, #SP_MEMB]
    bl p_cap_status_in
    cbz x0, .peos_rnext
    // Check if row matches key under scope_kind
    ldr x9, [sp, #384]
    cbnz x9, .peos_rmatch
    ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_assignee
    bl p_memeq_c
    cbz x0, 21f
    ldp x0, x1, [x23, #CR_ASGN]
    cbz x0, .peos_rnext
    mov x2, x25
    mov x3, x26
    bl p_memeq
    cbz x0, .peos_rnext
    b .peos_rmatch
21: ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_subtree
    bl p_memeq_c
    cbz x0, 22f
    mov x0, x19
    add x1, x23, #CR_ID
    add x2, sp, #144
    bl p_cap_root_of
    ldp x0, x1, [sp, #144]
    mov x2, x25
    mov x3, x26
    bl p_memeq
    cbz x0, .peos_rnext
    b .peos_rmatch
22: // actor / harness / session -> look up in occupancy
    ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_actor
    bl p_memeq_c
    mov x9, #PCO_ACTOR
    cbnz x0, 23f
    ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_harness
    bl p_memeq_c
    mov x9, #PCO_HARNESS
    cbnz x0, 23f
    mov x9, #PCO_SESSION
23: ldr x0, [x19, #CW_CTX]
    add x1, x23, #CR_ID
    mov x2, x9
    add x3, sp, #144
    bl p_cap_occ_field
    cbz x0, .peos_rnext
    ldp x0, x1, [sp, #144]
    mov x2, x25
    mov x3, x26
    bl p_memeq
    cbz x0, .peos_rnext
.peos_rmatch:
    ldr x9, [x23, #CREC_FLAGS]
    orr x9, x9, #8
    str x9, [x23, #CREC_FLAGS]
    ldr x9, [sp, #400]
    add x9, x9, #1
    str x9, [sp, #400]
    mov x0, x19
    add x1, x23, #CR_ID
    ldr x2, [x20, #SP_KINDC]
    add x3, x20, #SP_NAME
    bl p_cap_is_exempt
    cbz x0, .peos_rnext
    ldr x9, [sp, #408]
    add x9, x9, #1
    str x9, [sp, #408]
.peos_rnext:
    add x22, x22, #1
    b .peos_rloop

.peos_moves:
    ldr x9, [sp, #400]              // pop_count
    ldr x10, [sp, #408]             // exempt_count
    subs x9, x9, x10
    csel x9, x9, xzr, hs
    str x9, [sp, #440]              // current
    str xzr, [sp, #416]             // added
    str xzr, [sp, #424]             // drained
    str xzr, [sp, #432]             // blamed
    ldr x9, [x19, #CW_CTX]
    ldp x27, x28, [x9, #PCC_MOVES]
    mov x22, #0
.peos_mloop:
    cmp x22, x28
    b.hs .peos_decide
    mov x9, #PCM_SIZE
    madd x23, x22, x9, x27          // move*
    mov x0, x19
    add x1, x23, #PCM_ID
    ldr x2, [x20, #SP_KINDC]
    add x3, x20, #SP_NAME
    bl p_cap_is_exempt
    cbnz x0, .peos_mnext
    mov x0, x23
    ldp x1, x2, [x20, #SP_MEMB]
    bl p_cap_enters
    cbz x0, 31f
    mov x0, x19
    add x1, x20, #SP_SKIND
    ldr x2, [x20, #SP_AKEY]
    mov x3, x23
    add x4, sp, #144
    bl p_cap_scope_enter_key
    cbz x0, .peos_mnext
    ldp x0, x1, [sp, #144]
    mov x2, x25
    mov x3, x26
    bl p_memeq
    cbz x0, .peos_mnext
    ldr x9, [sp, #416]
    add x9, x9, #1
    str x9, [sp, #416]
    ldr x9, [sp, #432]
    cbnz x9, .peos_mnext
    str x23, [sp, #432]
    b .peos_mnext
31: mov x0, x23
    ldp x1, x2, [x20, #SP_MEMB]
    bl p_cap_drains
    cbz x0, .peos_mnext
    // Check if tr.issue_id is in population (bit3)
    mov x0, x19
    ldp x1, x2, [x23, #PCM_ID]
    bl p_cap_find_row
    tbnz x0, #63, .peos_mnext
    ldr x9, [x19, #CW_ROWS]
    mov x10, #CREC_SIZE
    madd x9, x0, x10, x9
    ldr x10, [x9, #CREC_FLAGS]
    tbz x10, #3, .peos_mnext
    mov x0, x19
    add x1, x20, #SP_SKIND
    mov x2, x23
    add x3, sp, #144
    bl p_cap_scope_drain_key
    cbz x0, .peos_mnext
    ldp x0, x1, [sp, #144]
    mov x2, x25
    mov x3, x26
    bl p_memeq
    cbz x0, .peos_mnext
    ldr x9, [sp, #424]
    add x9, x9, #1
    str x9, [sp, #424]
.peos_mnext:
    add x22, x22, #1
    b .peos_mloop

.peos_decide:
    ldr x9, [sp, #440]              // current
    ldr x10, [sp, #416]             // added
    ldr x11, [sp, #424]             // drained
    add x12, x9, x10
    subs x12, x12, x11
    csel x12, x12, xzr, hs
    str x12, [sp, #448]             // prospective
    ldr x23, [sp, #432]             // blamed
    cbnz x23, 40f
    cbz x28, .peos_knext
    mov x23, x27                    // fallback first move
40: mov x0, x9
    mov x1, x12
    ldp x2, x3, [x20, #SP_SOFT]
    bl p_cap_decision
    cbz x0, .peos_knext
    mov x22, x0                     // 1=warn, 2=viol
    // Fill POLICY_CAP_WARN at [sp, #160]
    add x24, sp, #160
    ldp x9, x10, [x23, #PCM_ID]
    stp x9, x10, [x24, #PCW_ID]
    ldp x9, x10, [x23, #PCM_FROM]
    stp x9, x10, [x24, #PCW_FROM]
    ldp x9, x10, [x23, #PCM_TO]
    stp x9, x10, [x24, #PCW_TO]
    ldr x0, [x20, #SP_KINDC]
    bl p_c_len
    ldr x9, [x20, #SP_KINDC]
    stp x9, x0, [x24, #PCW_KIND]
    ldp x9, x10, [x20, #SP_NAME]
    stp x9, x10, [x24, #PCW_NAME]
    ldp x9, x10, [x20, #SP_SKIND]
    stp x9, x10, [x24, #PCW_SCOPE]
    ldr x9, [sp, #384]
    cbnz x9, 41f
    stp x25, x26, [x24, #PCW_SKEY]
    b 42f
41: stp xzr, xzr, [x24, #PCW_SKEY]
42: ADDR x9, p_lit_all
    mov x10, #3
    stp x9, x10, [x24, #PCW_MODE]
    mov x9, #-1
    str x9, [x24, #PCW_AGG]
    ldr x10, [sp, #408]
    cbz x10, 43f
    mov x9, x10
43: str x9, [x24, #PCW_EXEMPT]
    ldr x9, [sp, #440]
    ldr x10, [sp, #448]
    stp x9, x10, [x24, #PCW_CUR]
    ldp x9, x10, [x20, #SP_SOFT]
    stp x9, x10, [x24, #PCW_SOFT]
    ldp x9, x10, [x20, #SP_PPATH]
    stp x9, x10, [x24, #PCW_PPATH]
    cmp x22, #2
    b.ne 45f
    mov x0, x24
    bl p_cap_emit_violation
    b .peos_ret
45: mov x0, x24
    mov x1, #0
    bl p_cap_format_evidence
    ldr x0, [x19, #CW_WARNS]
    mov x1, #PCW_SIZE
    bl p_vec_push
    mov x1, x24
    mov x2, #PCW_SIZE
    bl p_copy_n

.peos_knext:
    ldr x24, [sp, #392]
    add x24, x24, #1
    str x24, [sp, #392]
    b .peos_kloop

.peos_ok:
    mov x0, #0
.peos_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCEOS_FRAME
    ret

// p_cap_issue_str(x0 = const ISSUE *it, x1 = field_off, x2 = STR *out)
// Reads STR field from ISSUE; if I_RAW bit is set, unescapes via json_unescape.
p_cap_issue_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x9, x0, x1
    ldp x10, x11, [x9]
    stp x10, x11, [x19]
    cbz x10, 9f
    ldr x12, [x0, #I_RAW]
    lsr x13, x1, #4                 // field index = offset / 16
    lsr x12, x12, x13
    tbz x12, #0, 9f
    mov x0, x10
    mov x1, x11
    mov x2, x19
    bl SYM(json_unescape)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_cap_load(CAP_WORK *, PVEC *rows, PVEC *edges): the issues of the context as rows, what the moves make of them, and who is above whom. CW_CAP
// and CW_CTX are set
//   x19 cw  x20 rows  x21 edges  x22 ISSUE, or a move  x23 how many are left  x24 the row  x25 DEP  x26 how many are left  x27 the context
//   x28 the number of the row
p_cap_load:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = the parent's row
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x20]
    str xzr, [x20, #PV_CAP]
    stp xzr, xzr, [x21]
    str xzr, [x21, #PV_CAP]
    stp xzr, xzr, [x19, #CW_ROWS]
    stp xzr, xzr, [x19, #CW_EDGES]
    ldr x27, [x19, #CW_CTX]
    ldr x9, [x27, #PCC_SET]
    cbz x9, 5f
    ldp x22, x23, [x9, #S_ISSUES]
1:  cbz x23, 2f
    mov x0, x20
    mov x1, #CREC_SIZE
    bl p_vec_push
    mov x24, x0
    mov x0, x22
    mov x1, #I_ID
    add x2, x24, #CR_ID
    bl p_cap_issue_str
    mov x0, x22
    mov x1, #I_STATUS
    add x2, x24, #CR_CUR_ST
    bl p_cap_issue_str
    ldr x9, [x24, #(CR_CUR_ST + 8)]
    cbnz x9, 11f
    ADDR x9, p_lit_open
    mov x10, #4
    stp x9, x10, [x24, #CR_CUR_ST]
11: ldp x9, x10, [x24, #CR_CUR_ST]
    stp x9, x10, [x24, #CR_PROSP_ST]
    mov x0, x22
    mov x1, #I_TYPE
    add x2, x24, #CR_CUR_TY
    bl p_cap_issue_str
    ldr x9, [x24, #(CR_CUR_TY + 8)]
    cbnz x9, 12f
    ADDR x9, p_lit_task
    mov x10, #4
    stp x9, x10, [x24, #CR_CUR_TY]
12: ldp x9, x10, [x24, #CR_CUR_TY]
    stp x9, x10, [x24, #CR_PROSP_TY]
    mov x0, x22
    mov x1, #I_ASSIGNEE
    add x2, x24, #CR_ASGN           // `br` compares it as it stands there, so " bob " isn't bob
    bl p_cap_issue_str
    ldr x9, [x24, #(CR_ASGN + 8)]
    cbnz x9, 13f
    stp xzr, xzr, [x24, #CR_ASGN]
13: add x22, x22, #ISSUE_SIZE
    sub x23, x23, #1
    b 1b

2:  ldp x9, x10, [x20, #PV_PTR]
    stp x9, x10, [x19, #CW_ROWS]
    ldr x9, [x27, #PCC_SET]
    ldp x22, x23, [x9, #S_ISSUES]
    mov x28, #0
3:  cmp x28, x23
    b.hs 5f
    ldr x25, [x22, #I_DEPS]
    ldr w26, [x22, #I_NDEPS]
31: cbz w26, 34f
    ldp x0, x1, [x25, #D_TYPE]
    ADDR x2, p_lit_par_ch
    bl p_memeq_c
    cbz x0, 33f
    ldp x0, x1, [x25, #D_TARGET]
    cmp x1, #9
    b.lo 32f
    mov x1, #9
    ADDR x2, p_lit_external
    bl p_ascii_ci_eq_c
    cbnz x0, 33f
32: ldp x1, x2, [x25, #D_TARGET]
    mov x0, x19
    bl p_cap_find_row
    str x0, [sp, #96]
    mov x0, x21
    mov x1, #CE_SIZE
    bl p_vec_push
    ldr x9, [sp, #96]
    stp x28, x9, [x0, #CE_CHILD]
    ldp x9, x10, [x25, #D_TARGET]
    stp x9, x10, [x0, #CE_ID]
33: add x25, x25, #DEP_SIZE
    sub w26, w26, #1
    b 31b
34: add x22, x22, #ISSUE_SIZE
    add x28, x28, #1
    b 3b

5:  ldp x9, x10, [x21, #PV_PTR]
    stp x9, x10, [x19, #CW_EDGES]
    ldp x22, x23, [x27, #PCC_MOVES]
6:  cbz x23, 9f
    mov x0, x19
    ldp x1, x2, [x22, #PCM_ID]
    bl p_cap_find_row
    tbnz x0, #63, 7f
    ldr x9, [x19, #CW_ROWS]
    add x24, x9, x0, lsl #7         // * CREC_SIZE
    ldp x9, x10, [x22, #PCM_TO]
    stp x9, x10, [x24, #CR_PROSP_ST]
    ldp x9, x10, [x22, #PCM_TYPE]
    cbz x9, 8f
    cbz x10, 8f
    stp x9, x10, [x24, #CR_PROSP_TY]
    b 8f
7:  mov x0, x20                     // an issue that is only being made
    mov x1, #CREC_SIZE
    bl p_vec_push
    mov x24, x0
    ldp x9, x10, [x22, #PCM_ID]
    stp x9, x10, [x24, #CR_ID]
    ldp x9, x10, [x22, #PCM_TO]
    stp x9, x10, [x24, #CR_PROSP_ST]
    ldp x9, x10, [x22, #PCM_TYPE]
    cbz x9, 71f
    cbnz x10, 72f
71: ADDR x9, p_lit_task
    mov x10, #4
72: stp x9, x10, [x24, #CR_CUR_TY]
    stp x9, x10, [x24, #CR_PROSP_TY]
    ldp x9, x10, [x20, #PV_PTR]
    stp x9, x10, [x19, #CW_ROWS]
8:  add x22, x22, #PCM_SIZE
    sub x23, x23, #1
    b 6b
9:  mov x0, x19
    bl p_cap_graph
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t policy_check_capacity(const POLICY *pol, const POLICY_CAP_CTX *ctx,
//                               POLICY_CAP_WARN **warns_out, uint64_t *nwarns_out)
#define PCC_FRAME 832
FN(policy_check_capacity)
    sub sp, sp, #PCC_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  = CAP_WORK (64B)
    // [sp, #160..191] = warns PVEC (32B)
    // [sp, #192..223] = rows PVEC (32B)
    // [sp, #224..255] = edges PVEC (32B)
    // [sp, #256..287] = ppath PVEC (32B)
    // [sp, #288..351] = repo_counts params (64B)
    // [sp, #352..447] = scoped params (96B)
    // [sp, #448..671] = tmp POLICY_CAP_WARN (224B)
    // [sp, #672..687] = acting_actor STR
    // [sp, #688..703] = acting_harness STR
    // [sp, #704..719] = acting_session STR
    // [sp, #720..735] = tmp STR 1
    // [sp, #736..751] = tmp STR 2
    // [sp, #752..759] = warns_out
    // [sp, #760..767] = nwarns_out
    // [sp, #768..775] = loop idx / saved
    // [sp, #776..783] = loop count / saved
    // [sp, #784..791] = loop base / saved
    // [sp, #792..799] = inner idx
    // [sp, #800..831] = adm matching moves PVEC
    mov x19, x0                     // pol
    mov x20, x1                     // ctx
    str x2, [sp, #752]
    str x3, [sp, #760]
    cbz x2, 0f
    str xzr, [x2]
0:  cbz x3, 01f
    str xzr, [x3]
01: cbz x19, .pcc_ok
    ldr x21, [x19, #POL_CAP]        // cap
    cbz x21, .pcc_ok
    ldr x9, [x21, #CP_ACTIVE]
    cbz x9, .pcc_ok
    ldr x9, [x20, #PCC_NMOVES]
    cbz x9, .pcc_ok

    add x22, sp, #96                // cw
    str x21, [x22, #CW_CAP]
    str x20, [x22, #CW_CTX]
    add x9, sp, #160
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    str x9, [x22, #CW_WARNS]
    mov x0, x22
    add x1, sp, #192
    add x2, sp, #224
    bl p_cap_load

20: // ---- Step 1: Repository status limits
    ldp x26, x27, [x21, #CP_STATUSES]
    mov x28, #0
210: cmp x28, x27
    b.hs 30f
    lsl x9, x28, #5                 // * CS_SIZE (32)
    add x25, x26, x9                // CAP_STAT*
    // repo_counts(cw, &cs->name, 1, params)
    add x19, sp, #288               // repo params
    ADDR x9, p_lit_status
    str x9, [x19, #0]
    add x9, x25, #CS_NAME
    str x9, [x19, #8]
    mov x0, x22
    add x1, x25, #CS_NAME
    mov x2, #1
    mov x3, x19
    bl p_cap_repo_counts
    ldp x0, x1, [x20, #PCC_MOVES]
    add x2, x25, #CS_NAME
    mov x3, #1
    bl p_cap_blamed
    cbz x0, 219f
    mov x24, x0                     // blamed PCM*
    ldp x0, x1, [x19, #16]          // cur, prosp
    ldp x2, x3, [x25, #CS_SOFT]     // soft, hard
    bl p_cap_decision
    cbz x0, 219f
    mov x23, x0                     // 1=warn, 2=viol
    // Build ppath: "workflow.capacity.statuses.<name>"
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_st
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CS_NAME]
    bl p_buf_push
    // Fill POLICY_CAP_WARN at sp+448
    add x9, sp, #448
    ldp x10, x11, [x24, #PCM_ID]
    stp x10, x11, [x9, #PCW_ID]
    ldp x10, x11, [x24, #PCM_FROM]
    stp x10, x11, [x9, #PCW_FROM]
    ldp x10, x11, [x24, #PCM_TO]
    stp x10, x11, [x9, #PCW_TO]
    ADDR x10, p_lit_status
    mov x11, #6
    stp x10, x11, [x9, #PCW_KIND]
    ldp x10, x11, [x25, #CS_NAME]
    stp x10, x11, [x9, #PCW_NAME]
    ADDR x10, p_lit_repository
    mov x11, #10
    stp x10, x11, [x9, #PCW_SCOPE]
    stp xzr, xzr, [x9, #PCW_SKEY]
    ldp x10, x11, [x21, #CP_MODE]
    stp x10, x11, [x9, #PCW_MODE]
    ldp x10, x11, [x19, #32]        // agg, exempt
    stp x10, x11, [x9, #PCW_AGG]
    ldp x10, x11, [x19, #16]        // cur, prosp
    stp x10, x11, [x9, #PCW_CUR]
    ldp x10, x11, [x25, #CS_SOFT]
    stp x10, x11, [x9, #PCW_SOFT]
    add x0, sp, #256
    add x1, x9, #PCW_PPATH
    bl p_buf_str
    add x0, sp, #448
    cmp x23, #2
    b.ne 215f
    bl p_cap_emit_violation
    b .pcc_ret
215: mov x1, #0
    bl p_cap_format_evidence
    ldr x0, [x22, #CW_WARNS]
    mov x1, #PCW_SIZE
    bl p_vec_push
    add x1, sp, #448
    mov x2, #PCW_SIZE
    bl p_copy_n
219: add x28, x28, #1
    b 210b

30: // ---- Step 2: Repository group limits
    ldp x26, x27, [x21, #CP_GROUPS]
    mov x28, #0
310: cmp x28, x27
    b.hs 40f
    mov x9, #CG_SIZE
    madd x25, x28, x9, x26          // CAP_GRP*
    add x19, sp, #288
    ADDR x9, p_lit_group
    str x9, [x19, #0]
    add x9, x25, #CG_NAME
    str x9, [x19, #8]
    mov x0, x22
    ldp x1, x2, [x25, #CG_STATUSES]
    mov x3, x19
    bl p_cap_repo_counts
    ldp x0, x1, [x20, #PCC_MOVES]
    ldp x2, x3, [x25, #CG_STATUSES]
    bl p_cap_blamed
    cbz x0, 319f
    mov x24, x0
    ldp x0, x1, [x19, #16]
    ldp x2, x3, [x25, #CG_SOFT]
    bl p_cap_decision
    cbz x0, 319f
    mov x23, x0
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_gr
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CG_NAME]
    bl p_buf_push
    add x9, sp, #448
    ldp x10, x11, [x24, #PCM_ID]
    stp x10, x11, [x9, #PCW_ID]
    ldp x10, x11, [x24, #PCM_FROM]
    stp x10, x11, [x9, #PCW_FROM]
    ldp x10, x11, [x24, #PCM_TO]
    stp x10, x11, [x9, #PCW_TO]
    ADDR x10, p_lit_group
    mov x11, #5
    stp x10, x11, [x9, #PCW_KIND]
    ldp x10, x11, [x25, #CG_NAME]
    stp x10, x11, [x9, #PCW_NAME]
    ADDR x10, p_lit_repository
    mov x11, #10
    stp x10, x11, [x9, #PCW_SCOPE]
    stp xzr, xzr, [x9, #PCW_SKEY]
    ldp x10, x11, [x21, #CP_MODE]
    stp x10, x11, [x9, #PCW_MODE]
    ldp x10, x11, [x19, #32]
    stp x10, x11, [x9, #PCW_AGG]
    ldp x10, x11, [x19, #16]
    stp x10, x11, [x9, #PCW_CUR]
    ldp x10, x11, [x25, #CG_SOFT]
    stp x10, x11, [x9, #PCW_SOFT]
    add x0, sp, #256
    add x1, x9, #PCW_PPATH
    bl p_buf_str
    add x0, sp, #448
    cmp x23, #2
    b.ne 315f
    bl p_cap_emit_violation
    b .pcc_ret
315: mov x1, #0
    bl p_cap_format_evidence
    ldr x0, [x22, #CW_WARNS]
    mov x1, #PCW_SIZE
    bl p_vec_push
    add x1, sp, #448
    mov x2, #PCW_SIZE
    bl p_copy_n
319: add x28, x28, #1
    b 310b

40: // ---- Step 3: Admission rules
    ldp x26, x27, [x21, #CP_ADMISSION]
    str x26, [sp, #784]
    str x27, [sp, #776]
    str xzr, [sp, #768]
410: ldr x28, [sp, #768]
    ldr x27, [sp, #776]
    cmp x28, x27
    b.hs 50f
    ldr x26, [sp, #784]
    mov x9, #CA_SIZE
    madd x25, x28, x9, x26          // CAP_ADM*
    // Collect matching moves (from in rule.from && to in rule.to) into sp+800 PVEC of PCM*
    add x24, sp, #800
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]
    ldp x26, x27, [x20, #PCC_MOVES]
    mov x23, #0
411: cmp x23, x27
    b.hs 415f
    mov x9, #PCM_SIZE
    madd x19, x23, x9, x26
    ldp x0, x1, [x19, #PCM_FROM]
    cbz x0, 414f
    ldp x2, x3, [x25, #CA_FROM]
    bl p_cap_status_in
    cbz x0, 414f
    ldp x0, x1, [x19, #PCM_TO]
    ldp x2, x3, [x25, #CA_TO]
    bl p_cap_status_in
    cbz x0, 414f
    mov x0, x24
    mov x1, #8
    bl p_vec_push
    str x19, [x0]
414: add x23, x23, #1
    b 411b
415: ldr x9, [x24, #PV_LEN]
    cbz x9, 449f

    // 3a. require_below.statuses
    ldp x26, x27, [x25, #CA_RST]
    mov x23, #0
420: cmp x23, x27
    b.hs 430f
    mov x9, #CKV_SIZE
    madd x19, x23, x9, x26          // CAP_KV* (st, thr)
    add x9, sp, #288
    ADDR x10, p_lit_status
    str x10, [x9, #0]
    add x10, x19, #CKV_KEY
    str x10, [x9, #8]
    mov x0, x22
    add x1, x19, #CKV_KEY
    mov x2, #1
    mov x3, x9
    bl p_cap_repo_counts
    ldr x9, [sp, #(288 + 24)]       // prospective
    ldr x10, [x19, #CKV_VAL]        // thr
    cmp x9, x10
    b.lo 429f
    // Find first matching move that does NOT drain st
    ldp x28, x9, [x24, #PV_PTR]
    str x9, [sp, #792]
    mov x10, #0
421: ldr x9, [sp, #792]
    cmp x10, x9
    b.hs 429f
    ldr x0, [x28, x10, lsl #3]      // move*
    str x10, [sp, #720]
    add x1, x19, #CKV_KEY
    mov x2, #1
    bl p_cap_drains
    cbz x0, 422f
    ldr x10, [sp, #720]
    add x10, x10, #1
    b 421b
422: ldr x10, [sp, #720]
    ldr x28, [x28, x10, lsl #3]     // blocked move*
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_adm1
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    add x0, sp, #256
    ADDR x1, p_cpp_adm_st
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x19, #CKV_KEY]
    bl p_buf_push
    add x9, sp, #448
    ldp x10, x11, [x28, #PCM_ID]
    stp x10, x11, [x9, #PCW_ID]
    ldp x10, x11, [x28, #PCM_FROM]
    stp x10, x11, [x9, #PCW_FROM]
    ldp x10, x11, [x28, #PCM_TO]
    stp x10, x11, [x9, #PCW_TO]
    ADDR x10, p_lit_adm_st
    mov x11, #16
    stp x10, x11, [x9, #PCW_KIND]
    ldp x10, x11, [x19, #CKV_KEY]
    stp x10, x11, [x9, #PCW_NAME]
    ADDR x10, p_lit_repository
    mov x11, #10
    stp x10, x11, [x9, #PCW_SCOPE]
    stp xzr, xzr, [x9, #PCW_SKEY]
    ldp x10, x11, [x21, #CP_MODE]
    stp x10, x11, [x9, #PCW_MODE]
    ldp x10, x11, [sp, #(288 + 32)]
    stp x10, x11, [x9, #PCW_AGG]
    ldp x10, x11, [sp, #(288 + 16)]
    stp x10, x11, [x9, #PCW_CUR]
    mov x10, #-1
    ldr x11, [x19, #CKV_VAL]
    stp x10, x11, [x9, #PCW_SOFT]
    add x0, sp, #256
    add x1, x9, #PCW_PPATH
    bl p_buf_str
    add x0, sp, #448
    bl p_cap_emit_violation
    b .pcc_ret
429: add x23, x23, #1
    b 420b

430: // 3b. require_below.groups
    ldp x26, x27, [x25, #CA_RGR]
    mov x23, #0
431: cmp x23, x27
    b.hs 449f
    mov x9, #CKV_SIZE
    madd x19, x23, x9, x26          // CAP_KV* (gname, thr)
    // Find matching group in cap->groups (trimmed ASCII ci)
    ldp x0, x1, [x19, #CKV_KEY]
    bl p_strip_ascii
    str x0, [sp, #720]
    str x1, [sp, #728]
    ldp x28, x9, [x21, #CP_GROUPS]
    str x9, [sp, #792]
    mov x10, #0
432: ldr x9, [sp, #792]
    cmp x10, x9
    b.hs 448f
    str x10, [sp, #736]
    mov x11, #CG_SIZE
    madd x12, x10, x11, x28
    ldp x0, x1, [x12, #CG_NAME]
    bl p_strip_ascii
    ldr x2, [sp, #720]
    ldr x3, [sp, #728]
    bl p_ascii_ci_eq
    cbnz x0, 433f
    ldr x10, [sp, #736]
    add x10, x10, #1
    b 432b
433: ldr x10, [sp, #736]
    mov x11, #CG_SIZE
    madd x28, x10, x11, x28         // found CAP_GRP*
    add x9, sp, #288
    ADDR x10, p_lit_group
    str x10, [x9, #0]
    add x10, x28, #CG_NAME
    str x10, [x9, #8]
    mov x0, x22
    ldp x1, x2, [x28, #CG_STATUSES]
    mov x3, x9
    bl p_cap_repo_counts
    ldr x9, [sp, #(288 + 24)]       // prospective
    ldr x10, [x19, #CKV_VAL]        // thr
    cmp x9, x10
    b.lo 448f
    // Find first matching move that does NOT drain group
    ldp x9, x10, [x24, #PV_PTR]
    str x9, [sp, #736]
    str x10, [sp, #792]
    mov x11, #0
434: ldr x10, [sp, #792]
    cmp x11, x10
    b.hs 448f
    str x11, [sp, #744]
    ldr x9, [sp, #736]
    ldr x0, [x9, x11, lsl #3]
    ldp x1, x2, [x28, #CG_STATUSES]
    bl p_cap_drains
    cbz x0, 435f
    ldr x11, [sp, #744]
    add x11, x11, #1
    b 434b
435: ldr x9, [sp, #736]
    ldr x11, [sp, #744]
    ldr x9, [x9, x11, lsl #3]       // blocked move*
    str x9, [sp, #744]
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_adm1
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CA_NAME]
    bl p_buf_push
    add x0, sp, #256
    ADDR x1, p_cpp_adm_gr
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x28, #CG_NAME]
    bl p_buf_push
    ldr x12, [sp, #744]             // blocked move*
    add x9, sp, #448
    ldp x10, x11, [x12, #PCM_ID]
    stp x10, x11, [x9, #PCW_ID]
    ldp x10, x11, [x12, #PCM_FROM]
    stp x10, x11, [x9, #PCW_FROM]
    ldp x10, x11, [x12, #PCM_TO]
    stp x10, x11, [x9, #PCW_TO]
    ADDR x10, p_lit_adm_gr
    mov x11, #15
    stp x10, x11, [x9, #PCW_KIND]
    ldp x10, x11, [x28, #CG_NAME]
    stp x10, x11, [x9, #PCW_NAME]
    ADDR x10, p_lit_repository
    mov x11, #10
    stp x10, x11, [x9, #PCW_SCOPE]
    stp xzr, xzr, [x9, #PCW_SKEY]
    ldp x10, x11, [x21, #CP_MODE]
    stp x10, x11, [x9, #PCW_MODE]
    ldp x10, x11, [sp, #(288 + 32)]
    stp x10, x11, [x9, #PCW_AGG]
    ldp x10, x11, [sp, #(288 + 16)]
    stp x10, x11, [x9, #PCW_CUR]
    mov x10, #-1
    ldr x11, [x19, #CKV_VAL]
    stp x10, x11, [x9, #PCW_SOFT]
    add x0, sp, #256
    add x1, x9, #PCW_PPATH
    bl p_buf_str
    add x0, sp, #448
    bl p_cap_emit_violation
    b .pcc_ret
448: add x23, x23, #1
    b 431b

449: ldr x28, [sp, #768]
    add x28, x28, #1
    str x28, [sp, #768]
    b 410b

50: // ---- Step 4: Scoped capacities
    str xzr, [sp, #672]
    str xzr, [sp, #680]
    str xzr, [sp, #688]
    str xzr, [sp, #696]
    str xzr, [sp, #704]
    str xzr, [sp, #712]
    ldp x0, x1, [x20, #PCC_ACTOR]
    cbz x0, 501f
    add x2, sp, #672
    bl p_trim_uni
501: ldp x0, x1, [x20, #PCC_HARNESS]
    cbz x0, 502f
    add x2, sp, #688
    bl p_trim_uni
502: ldp x0, x1, [x20, #PCC_SESSION]
    cbz x0, 503f
    add x2, sp, #704
    bl p_trim_uni

503: ldp x26, x27, [x21, #CP_SCOPES]
    str x26, [sp, #784]
    str x27, [sp, #776]
    str xzr, [sp, #768]
510: ldr x28, [sp, #768]
    ldr x27, [sp, #776]
    cmp x28, x27
    b.hs 60f
    ldr x26, [sp, #784]
    lsl x9, x28, #6                 // * CSC_SIZE (64)
    add x25, x26, x9                // CAP_SCOPE*
    // Determine acting_key* (or skip scope if actor/harness/session is empty)
    mov x24, #0
    ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_actor
    bl p_memeq_c
    cbz x0, 511f
    ldr x9, [sp, #680]
    cbz x9, 549f
    add x24, sp, #672
    b 515f
511: ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_harness
    bl p_memeq_c
    cbz x0, 512f
    ldr x9, [sp, #696]
    cbz x9, 549f
    add x24, sp, #688
    b 515f
512: ldp x0, x1, [x25, #CSC_KIND]
    ADDR x2, p_lit_session
    bl p_memeq_c
    cbz x0, 515f
    ldr x9, [sp, #712]
    cbz x9, 549f
    add x24, sp, #704
515: // Scoped statuses
    ldp x26, x27, [x25, #CSC_ST]
    mov x23, #0
520: cmp x23, x27
    b.hs 530f
    lsl x9, x23, #5                 // * CS_SIZE (32)
    add x19, x26, x9                // CAP_STAT*
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_sc
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CSC_KIND]
    bl p_buf_push
    add x0, sp, #256
    ADDR x1, p_cpp_sc_st
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x19, #CS_NAME]
    bl p_buf_push
    add x9, sp, #352                // scoped params
    ldp x10, x11, [x25, #CSC_KIND]
    stp x10, x11, [x9, #SP_SKIND]
    str x24, [x9, #SP_AKEY]
    ADDR x10, p_lit_status
    str x10, [x9, #SP_KINDC]
    ldp x10, x11, [x19, #CS_NAME]
    stp x10, x11, [x9, #SP_NAME]
    add x10, x19, #CS_NAME
    mov x11, #1
    stp x10, x11, [x9, #SP_MEMB]
    ldp x10, x11, [x19, #CS_SOFT]
    stp x10, x11, [x9, #SP_SOFT]
    add x0, sp, #256
    add x1, x9, #SP_PPATH
    bl p_buf_str
    mov x0, x22
    add x1, sp, #352
    bl p_cap_eval_one_scoped
    cbnz x0, .pcc_ret
    add x23, x23, #1
    b 520b

530: // Scoped groups
    ldp x26, x27, [x25, #CSC_GR]
    mov x23, #0
531: cmp x23, x27
    b.hs 549f
    mov x9, #CG_SIZE
    madd x19, x23, x9, x26          // CAP_GRP*
    add x9, sp, #256
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x9
    ADDR x1, p_cpp_sc
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x25, #CSC_KIND]
    bl p_buf_push
    add x0, sp, #256
    ADDR x1, p_cpp_sc_gr
    bl p_buf_push_c
    add x0, sp, #256
    ldp x1, x2, [x19, #CG_NAME]
    bl p_buf_push
    add x9, sp, #352
    ldp x10, x11, [x25, #CSC_KIND]
    stp x10, x11, [x9, #SP_SKIND]
    str x24, [x9, #SP_AKEY]
    ADDR x10, p_lit_group
    str x10, [x9, #SP_KINDC]
    ldp x10, x11, [x19, #CG_NAME]
    stp x10, x11, [x9, #SP_NAME]
    ldp x10, x11, [x19, #CG_STATUSES]
    stp x10, x11, [x9, #SP_MEMB]
    ldp x10, x11, [x19, #CG_SOFT]
    stp x10, x11, [x9, #SP_SOFT]
    add x0, sp, #256
    add x1, x9, #SP_PPATH
    bl p_buf_str
    mov x0, x22
    add x1, sp, #352
    bl p_cap_eval_one_scoped
    cbnz x0, .pcc_ret
    add x23, x23, #1
    b 531b

549: ldr x28, [sp, #768]
    add x28, x28, #1
    str x28, [sp, #768]
    b 510b

60: // ---- Step 5: Sort warnings by (request_order, capacity_kind, capacity_name)
    ldr x9, [x22, #CW_WARNS]
    ldp x23, x24, [x9, #PV_PTR]     // warns*, nwarns
    cmp x24, #2
    b.lo 70f
    // Insertion sort
    mov x25, #1                     // i
61: cmp x25, x24
    b.hs 70f
    mov x26, x25                    // j
62: cbz x26, 69f
    sub x9, x26, #1
    mov x10, #PCW_SIZE
    madd x27, x9, x10, x23          // a = warns[j-1]
    madd x28, x26, x10, x23         // b = warns[j]
    // Find first request index of a.issue_id and b.issue_id in ctx->moves
    ldp x19, x21, [x20, #PCC_MOVES]
    mov x9, #0
63: cmp x9, x21
    b.hs 635f
    str x9, [sp, #768]
    mov x10, #PCM_SIZE
    madd x11, x9, x10, x19
    ldp x0, x1, [x11, #PCM_ID]
    ldp x2, x3, [x27, #PCW_ID]
    bl p_memeq
    ldr x9, [sp, #768]
    cbnz x0, 635f
    add x9, x9, #1
    b 63b
635: str x9, [sp, #776]             // oa
    mov x9, #0
64: cmp x9, x21
    b.hs 645f
    str x9, [sp, #768]
    mov x10, #PCM_SIZE
    madd x11, x9, x10, x19
    ldp x0, x1, [x11, #PCM_ID]
    ldp x2, x3, [x28, #PCW_ID]
    bl p_memeq
    ldr x9, [sp, #768]
    cbnz x0, 645f
    add x9, x9, #1
    b 64b
645: ldr x10, [sp, #776]            // oa; x9 = ob
    cmp x10, x9
    b.lo 69f
    b.hi 66f
    ldp x0, x1, [x27, #PCW_KIND]
    ldp x2, x3, [x28, #PCW_KIND]
    bl p_cmp_bytes
    cmp x0, #0
    b.lt 69f
    b.gt 66f
    ldp x0, x1, [x27, #PCW_NAME]
    ldp x2, x3, [x28, #PCW_NAME]
    bl p_cmp_bytes
    cmp x0, #0
    b.le 69f
66: // Swap 224B entries x27 and x28
    mov x9, #0
67: ldr x10, [x27, x9]
    ldr x11, [x28, x9]
    str x11, [x27, x9]
    str x10, [x28, x9]
    add x9, x9, #8
    cmp x9, #PCW_SIZE
    b.lo 67b
    sub x26, x26, #1
    b 62b
69: add x25, x25, #1
    b 61b

70: ldr x9, [sp, #752]
    cbz x9, 71f
    str x23, [x9]
71: ldr x9, [sp, #760]
    cbz x9, .pcc_ok
    str x24, [x9]
.pcc_ok:
    mov x0, #0
.pcc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PCC_FRAME
    ret
END(policy_check_capacity)

// ---- How full each limit is (capacity_snapshot in storage/sqlite.rs), for the commands that only tell of it

// An occupied part of a scoped limit
#define PK_KEY 0           // STR
#define PK_ISSUES 16       // u64: how many issues are in it
#define PK_EXEMPT 24       // u64: how many of these are exempt
#define PK_SIZE 32
#define PARTS_MOST 50      // br shows no more of one limit

// p_cap_part_of(CAP_WORK *, CAP_ROW *, SP *, STR *out) -> 1 and the part of the scope where this issue is, or 0
//   x19 cw  x20 the row  x21 SP  x22 out
p_cap_part_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x0, x1, [x21, #SP_SKIND]
    ADDR x2, p_lit_assignee
    bl p_memeq_c
    cbz x0, 1f
    ldp x0, x1, [x20, #CR_ASGN]
    stp x0, x1, [x22]
    cmp x0, #0
    cset x0, ne
    b 9f
1:  ldp x0, x1, [x21, #SP_SKIND]
    ADDR x2, p_lit_subtree
    bl p_memeq_c
    cbz x0, 2f
    mov x0, x19
    add x1, x20, #CR_ID
    mov x2, x22
    bl p_cap_root_of
    mov x0, #1
    b 9f
2:  ldp x0, x1, [x21, #SP_SKIND]
    ADDR x2, p_lit_actor
    bl p_memeq_c
    mov x2, #PCO_ACTOR
    cbnz x0, 3f
    ldp x0, x1, [x21, #SP_SKIND]
    ADDR x2, p_lit_harness
    bl p_memeq_c
    mov x2, #PCO_HARNESS
    cbnz x0, 3f
    mov x2, #PCO_SESSION
3:  ldr x0, [x19, #CW_CTX]
    add x1, x20, #CR_ID
    mov x3, x22
    bl p_cap_occ_field
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// p_cap_parts(CAP_WORK *, SP *, PVEC *parts): the occupied parts of a scoped limit, PK each, as they come
//   x19 cw  x20 SP  x21 parts  x22 the row  x23 how many are left  x24 PK  x25 how many are left
p_cap_parts:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80] = STR key
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x22, x23, [x19, #CW_ROWS]
1:  cbz x23, 9f
    ldp x0, x1, [x22, #CR_CUR_ST]
    ldp x2, x3, [x20, #SP_MEMB]
    bl p_cap_status_in
    cbz x0, 8f
    mov x0, x19
    mov x1, x22
    mov x2, x20
    add x3, sp, #80
    bl p_cap_part_of
    cbz x0, 8f
    ldp x24, x25, [x21, #PV_PTR]
2:  cbz x25, 3f
    ldp x0, x1, [x24, #PK_KEY]
    ldp x2, x3, [sp, #80]
    bl p_memeq
    cbnz x0, 4f
    add x24, x24, #PK_SIZE
    sub x25, x25, #1
    b 2b
3:  mov x0, x21
    mov x1, #PK_SIZE
    bl p_vec_push
    mov x24, x0
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x24, #PK_KEY]
4:  mov x0, x19
    add x1, x22, #CR_ID
    ldr x2, [x20, #SP_KINDC]
    add x3, x20, #SP_NAME
    bl p_cap_is_exempt
    ldp x9, x10, [x24, #PK_ISSUES]
    add x9, x9, #1
    add x10, x10, x0
    stp x9, x10, [x24, #PK_ISSUES]
8:  add x22, x22, #CREC_SIZE
    sub x23, x23, #1
    b 1b
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// p_cap_tell(PVEC *out, SP *) -> POLICY_CAP_WARN *: another row, with what the limit itself says
//   x19 SP  x20 the row
p_cap_tell:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x1, #PCW_SIZE
    bl p_vec_push
    mov x20, x0
    ldr x0, [x19, #SP_KINDC]
    bl p_c_len
    ldr x9, [x19, #SP_KINDC]
    stp x9, x0, [x20, #PCW_KIND]
    ldp x9, x10, [x19, #SP_NAME]
    stp x9, x10, [x20, #PCW_NAME]
    ldp x9, x10, [x19, #SP_SKIND]
    stp x9, x10, [x20, #PCW_SCOPE]
    ADDR x9, p_lit_all
    mov x10, #3
    stp x9, x10, [x20, #PCW_MODE]
    mov x9, #-1
    stp x9, x9, [x20, #PCW_AGG]
    ldp x9, x10, [x19, #SP_SOFT]
    stp x9, x10, [x20, #PCW_SOFT]
    ldp x9, x10, [x19, #SP_PPATH]
    stp x9, x10, [x20, #PCW_PPATH]
    mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_cap_limit(CAP_WORK *, SP *, uint64_t scoped, PVEC *out): the rows of one limit
//   x19 cw  x20 SP  x21 out  x22 PK, the one that comes first  x23 how many rows it may still be  x24 PK  x25 how many are left
//   x26 the repository's
p_cap_limit:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = the parameters of p_cap_repo_counts, [sp, #128] = PVEC of PK
    mov x19, x0
    mov x20, x1
    mov x21, x3
    cbnz x2, 1f
    add x9, x20, #SP_NAME
    ldr x10, [x20, #SP_KINDC]
    stp x10, x9, [sp, #80]
    ldp x1, x2, [x20, #SP_MEMB]
    add x3, sp, #80
    bl p_cap_repo_counts
    mov x0, x21
    mov x1, x20
    bl p_cap_tell
    ldp x9, x10, [sp, #96]          // as it is, as it will be
    stp x9, x10, [x0, #PCW_CUR]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0, #PCW_AGG]
    ldr x9, [x19, #CW_CAP]
    ldp x9, x10, [x9, #CP_MODE]
    cbz x10, 9f
    stp x9, x10, [x0, #PCW_MODE]
    b 9f
1:  ldp x0, x1, [x20, #SP_SKIND]
    ADDR x2, p_lit_repository
    bl p_memeq_c
    mov x26, x0
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #(128 + PV_CAP)]
    cbz x26, 2f
    // the scope `repository` is one part, which is there if nothing is in it, too
    add x9, x20, #SP_NAME
    ldr x10, [x20, #SP_KINDC]
    stp x10, x9, [sp, #80]
    ldp x9, x10, [x19, #CW_ROWS]
    mov x22, #0
    mov x23, #0
    mov x24, x9
    mov x25, x10
11: cbz x25, 12f
    ldp x0, x1, [x24, #CR_CUR_ST]
    ldp x2, x3, [x20, #SP_MEMB]
    bl p_cap_status_in
    cbz x0, 13f
    add x22, x22, #1
    mov x0, x19
    add x1, x24, #CR_ID
    ldp x2, x3, [sp, #80]
    bl p_cap_is_exempt
    add x23, x23, x0
13: add x24, x24, #CREC_SIZE
    sub x25, x25, #1
    b 11b
12: mov x0, x21
    mov x1, x20
    bl p_cap_tell
    sub x9, x22, x23
    stp x9, x9, [x0, #PCW_CUR]
    cbz x23, 9f
    str x23, [x0, #PCW_EXEMPT]
    b 9f

2:  mov x0, x19
    mov x1, x20
    add x2, sp, #128
    bl p_cap_parts
    mov x23, #PARTS_MOST
3:  cbz x23, 9f                     // the first that is left, in the order of bytes. PK_ISSUES is 0 for one that has been told
    sub x23, x23, #1
    mov x22, #0
    ldp x24, x25, [sp, #128]
4:  cbz x25, 6f
    ldr x9, [x24, #PK_ISSUES]
    cbz x9, 5f
    cbz x22, 41f
    ldp x0, x1, [x24, #PK_KEY]
    ldp x2, x3, [x22, #PK_KEY]
    bl p_cmp_bytes
    tbz x0, #63, 5f
41: mov x22, x24
5:  add x24, x24, #PK_SIZE
    sub x25, x25, #1
    b 4b
6:  cbz x22, 9f
    mov x0, x21
    mov x1, x20
    bl p_cap_tell
    ldp x9, x10, [x22, #PK_KEY]
    stp x9, x10, [x0, #PCW_SKEY]
    ldp x9, x10, [x22, #PK_ISSUES]
    str xzr, [x22, #PK_ISSUES]
    sub x9, x9, x10
    stp x9, x9, [x0, #PCW_CUR]
    cbz x10, 3b
    str x10, [x0, #PCW_EXEMPT]
    b 3b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// p_cap_limits(CAP_WORK *, const {what, how many} *, uint64_t groups, STR *scope or 0, PVEC *out): the rows of the limits for statuses, or those
// for groups of them
//   x19 cw  x20 the limit  x21 how many are left  x22 groups  x23 scope  x24 out
#define PCL_PATH 160
#define PCL_SP 192
p_cap_limits:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x1]
    mov x22, x2
    mov x23, x3
    mov x24, x4
1:  cbz x21, 9f
    stp xzr, xzr, [sp, #PCL_PATH]
    str xzr, [sp, #(PCL_PATH + PV_CAP)]
    cbz x23, 2f
    add x0, sp, #PCL_PATH
    ADDR x1, p_cpp_sc
    bl p_buf_push_c
    add x0, sp, #PCL_PATH
    ldp x1, x2, [x23]
    stp x1, x2, [sp, #(PCL_SP + SP_SKIND)]
    bl p_buf_push
    ADDR x1, p_cpp_sc_st
    ADDR x9, p_cpp_sc_gr
    b 3f
2:  ADDR x9, p_lit_repository
    mov x10, #10
    stp x9, x10, [sp, #(PCL_SP + SP_SKIND)]
    ADDR x1, p_cpp_st
    ADDR x9, p_cpp_gr
3:  cmp x22, #0
    csel x1, x9, x1, ne
    add x0, sp, #PCL_PATH
    bl p_buf_push_c
    ldp x1, x2, [x20]               // CS_NAME and CG_NAME are both 0
    stp x1, x2, [sp, #(PCL_SP + SP_NAME)]
    add x0, sp, #PCL_PATH
    bl p_buf_push
    add x0, sp, #PCL_PATH
    add x1, sp, #(PCL_SP + SP_PPATH)
    bl p_buf_str
    str xzr, [sp, #(PCL_SP + SP_AKEY)]
    cbnz x22, 4f
    ADDR x9, p_lit_status
    str x9, [sp, #(PCL_SP + SP_KINDC)]
    mov x10, #1
    stp x20, x10, [sp, #(PCL_SP + SP_MEMB)]
    ldp x9, x10, [x20, #CS_SOFT]
    stp x9, x10, [sp, #(PCL_SP + SP_SOFT)]
    add x20, x20, #CS_SIZE
    b 5f
4:  ADDR x9, p_lit_group
    str x9, [sp, #(PCL_SP + SP_KINDC)]
    ldp x9, x10, [x20, #CG_STATUSES]
    stp x9, x10, [sp, #(PCL_SP + SP_MEMB)]
    ldp x9, x10, [x20, #CG_SOFT]
    stp x9, x10, [sp, #(PCL_SP + SP_SOFT)]
    add x20, x20, #CG_SIZE
5:  sub x21, x21, #1
    mov x0, x19
    add x1, sp, #PCL_SP
    cmp x23, #0
    cset x2, ne
    mov x3, x24
    bl p_cap_limit
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// uint64_t policy_capacity_rows(const POLICY *pol, const POLICY_CAP_CTX *ctx, POLICY_CAP_WARN **rows) -> how many: one for each limit, or for
// each occupied part of a scoped one. Of a row there are name, kind, scope, scope_key, counting_mode, agg_excluded, exempt, current, both limits
// and policy_path. The context has the set, what capacity_context has read, and no moves
//   x19 cap  x20 cw  x21 the scope  x22 how many are left  x23 rows
FN(policy_capacity_rows)
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64] = CAP_WORK, [sp, #128] = PVEC of what goes out, [sp, #160] = PVEC of the rows, [sp, #192] = PVEC of the edges
    mov x23, x2
    str xzr, [x23]
    cbz x0, 8f
    ldr x19, [x0, #POL_CAP]
    cbz x19, 8f
    ldr x9, [x19, #CP_ACTIVE]
    cbz x9, 8f
    add x20, sp, #64
    stp x19, x1, [x20, #CW_CAP]
    str xzr, [x20, #CW_WARNS]
    stp xzr, xzr, [sp, #128]
    str xzr, [sp, #(128 + PV_CAP)]
    mov x0, x20
    add x1, sp, #160
    add x2, sp, #192
    bl p_cap_load
    mov x0, x20
    add x1, x19, #CP_STATUSES
    mov x2, #0
    mov x3, #0
    add x4, sp, #128
    bl p_cap_limits
    mov x0, x20
    add x1, x19, #CP_GROUPS
    mov x2, #1
    mov x3, #0
    add x4, sp, #128
    bl p_cap_limits
    ldp x21, x22, [x19, #CP_SCOPES]
1:  cbz x22, 2f
    mov x0, x20
    add x1, x21, #CSC_ST
    mov x2, #0
    add x3, x21, #CSC_KIND
    add x4, sp, #128
    bl p_cap_limits
    mov x0, x20
    add x1, x21, #CSC_GR
    mov x2, #1
    add x3, x21, #CSC_KIND
    add x4, sp, #128
    bl p_cap_limits
    add x21, x21, #CSC_SIZE
    sub x22, x22, #1
    b 1b
2:  ldp x9, x0, [sp, #128]
    str x9, [x23]
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret
END(policy_capacity_rows)

// ============================================================================
// Section 10: Cross-Project Routing (routes.jsonl, mayor/town.json) & Setup Compat
// ============================================================================

// p_is_beads_dir_leaf(x0 = p, x1 = n) -> 1 if ".beads" or "_beads", else 0
p_is_beads_dir_leaf:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, p_rt_dot_beads
    bl p_memeq_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, p_rt_und_beads
    bl p_memeq_c
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// p_load_one_routes_file(x0 = path_cstr, x1 = emit, x2 = PVEC *out_entries):
// Parses one routes.jsonl file (skipping blank and '#'-comment lines).
// Missing or non-regular file (e.g. directory) -> 0 routes, returns 0.
// Invalid UTF-8 -> error_io (8), invalid JSON / missing prefix|path -> error_config (7), else NOT_MINE.
#define PLRF_FRAME (272 + STAT_STRUCT)
p_load_one_routes_file:
    sub sp, sp, #PLRF_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = path STR
    // [sp, #112..127] = file STR
    // [sp, #128..143] = trimmed STR
    // [sp, #144..167] = JSONV (24B)
    // [sp, #168..199] = JSONV_ERR (32B)
    // [sp, #200..231] = err_buf PVEC (32B)
    // [sp, #232..239] = emit
    // [sp, #240..247] = out_entries PVEC*
    // [sp, #248..255] = open_fd
    // [sp, #256..263] = raw_n
    // [sp, #272..]    = STAT_STRUCT
    mov x19, x0                     // path_cstr
    str x1, [sp, #232]              // emit
    str x2, [sp, #240]              // out_entries
    bl p_c_len
    stp x19, x0, [sp, #96]

    // Stat path (follows symlinks): ENOENT / ENOTDIR / !S_IFREG -> 0 routes
    mov x0, x19
    add x1, sp, #272
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq .plrf_ok
    cmn x0, #E_NOTDIR
    b.eq .plrf_ok
    tbnz x0, #63, .plrf_io_err
    add x9, sp, #272
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .plrf_ok

    // Open & mmap regular file
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .plrf_io_err
    mov x20, x0
    str x20, [sp, #248]
    add x1, sp, #272
    bl SYM(sys_fstat)
    tbnz x0, #63, .plrf_close_io
    ldr x21, [sp, #(272 + STAT_SIZE_OFF)]
    cbnz x21, 1f
    mov x0, x20
    bl SYM(sys_close)
    b .plrf_ok
1:  mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, .plrf_close_io
    stp x0, x21, [sp, #112]
    mov x0, x20
    bl SYM(sys_close)

    // Validate UTF-8
    ldp x0, x1, [sp, #112]
    bl SYM(k_utf8)
    cbnz x0, 2f
    ldr x9, [sp, #232]
    cbz x9, .plrf_qerr
    ADDR x0, p_io_utf8
    mov x1, #p_io_utf8_len
    bl SYM(error_io)
    b .plrf_ret

2:  // Walk lines (1-based lnum in x24)
    ldp x22, x9, [sp, #112]         // cur
    add x23, x22, x9                // end
    mov x24, #0                     // lnum
.plrf_line:
    cmp x22, x23
    b.hs .plrf_ok
    add x24, x24, #1
    mov x0, x22
    sub x1, x23, x22
    bl SYM(k_line)
    mov x25, x22                    // raw_p
    mov x26, x0                     // raw_n
    add x22, x22, x0
    cmp x22, x23
    b.hs 21f
    add x22, x22, #1                // skip '\n'
21: // Strip trailing '\r'
    cbz x26, .plrf_line
    sub x9, x26, #1
    ldrb w10, [x25, x9]
    cmp w10, #'\r'
    b.ne 22f
    sub x26, x26, #1
    cbz x26, .plrf_line
22: str x26, [sp, #256]
    mov x0, x25
    mov x1, x26
    add x2, sp, #128
    bl p_trim_uni
    ldp x9, x10, [sp, #128]
    cbz x10, .plrf_line
    ldrb w11, [x9]
    cmp w11, #'#'
    b.eq .plrf_line

    // Strict JSON parse via jsonv_parse
    mov x0, x25
    mov x1, x26
    add x2, sp, #144                // JSONV
    add x3, sp, #168                // JSONV_ERR
    bl SYM(jsonv_parse)
    cbnz x0, .plrf_json_err

    // Must be JSON object
    ldr x9, [sp, #(144 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .plrf_type_err

    // Look up "prefix"
    add x0, sp, #144
    ADDR x1, p_rt_k_prefix
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, .plrf_miss_pfx
    mov x27, x0
    ldr x9, [x27, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .plrf_type_err

    // Look up "path"
    add x0, sp, #144
    ADDR x1, p_rt_k_path
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, .plrf_miss_path
    mov x28, x0
    ldr x9, [x28, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .plrf_type_err

    // Push ROUTE_ENTRY { prefix, path }
    ldr x0, [sp, #240]
    mov x1, #RE_SIZE
    bl p_vec_push
    ldp x9, x10, [x27, #JV_A]
    stp x9, x10, [x0, #RE_PFX]
    ldp x9, x10, [x28, #JV_A]
    stp x9, x10, [x0, #RE_PATH]
    b .plrf_line

.plrf_json_err:
    ldr x9, [sp, #232]
    cbz x9, .plrf_qerr
    add x27, sp, #200               // err_buf
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x0, x27
    ADDR x1, p_rt_inv_pfx
    bl p_buf_push_c
    mov x0, x27
    ldp x1, x2, [sp, #96]
    bl p_buf_push
    mov x0, x27
    mov w1, #':'
    bl p_buf_push_b
    mov x0, x27
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x27
    ADDR x1, p_lit_colon_sp
    bl p_buf_push_c
    mov x0, x27
    ldp x1, x2, [sp, #(168 + JVE_MSG_P)]
    bl p_buf_push
    ldp x0, x1, [x27, #PV_PTR]
    bl SYM(error_config)
    b .plrf_ret

.plrf_miss_pfx:
    ADDR x28, p_rt_miss_pfx
    b .plrf_miss_emit
.plrf_miss_path:
    ADDR x28, p_rt_miss_path
.plrf_miss_emit:
    ldr x9, [sp, #232]
    cbz x9, .plrf_qerr
    add x27, sp, #200
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x0, x27
    ADDR x1, p_rt_inv_pfx
    bl p_buf_push_c
    mov x0, x27
    ldp x1, x2, [sp, #96]
    bl p_buf_push
    mov x0, x27
    mov w1, #':'
    bl p_buf_push_b
    mov x0, x27
    mov x1, x24
    bl p_buf_push_u64
    mov x0, x27
    mov x1, x28
    bl p_buf_push_c
    mov x0, x27
    ldr x1, [sp, #256]
    bl p_buf_push_u64
    ldp x0, x1, [x27, #PV_PTR]
    bl SYM(error_config)
    b .plrf_ret

.plrf_type_err:
    ldr x9, [sp, #232]
    cbz x9, .plrf_qerr
    mov x0, #NOT_MINE
    b .plrf_ret

.plrf_close_io:
    mov x21, x0
    ldr x0, [sp, #248]
    bl SYM(sys_close)
    mov x0, x21
.plrf_io_err:
    ldr x9, [sp, #232]
    cbz x9, .plrf_qerr
    add x1, sp, #128
    bl SYM(error_os)
    cbnz x0, .plrf_nm
    ldp x0, x1, [sp, #128]
    bl SYM(error_io)
    b .plrf_ret

.plrf_nm:
    mov x0, #NOT_MINE
    b .plrf_ret
.plrf_qerr:
    mov x0, #1
    b .plrf_ret
.plrf_ok:
    mov x0, #0
.plrf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PLRF_FRAME
    ret

// p_routes_load_impl(x0 = const SETUP *setup, x1 = emit, x2 = ROUTES **out) -> 0 ok, >0 err, NOT_MINE
#define PRLI_FRAME (256 + STAT_STRUCT)
p_routes_load_impl:
    sub sp, sp, #PRLI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = local_vec PVEC
    // [sp, #128..159] = town_vec PVEC
    // [sp, #160..175] = cur STR
    // [sp, #176..191] = tmp1 STR
    // [sp, #192..207] = tmp2 STR
    // [sp, #208..223] = tmp3 STR
    // [sp, #224..231] = emit
    // [sp, #232..239] = out ROUTES**
    // [sp, #240..247] = depth
    // [sp, #256..]    = STAT_STRUCT
    mov x19, x0                     // setup
    str x1, [sp, #224]              // emit
    str x2, [sp, #232]              // out

    mov x0, #RT_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // rt

    // Canonicalize SU_DIR -> RT_LOCAL_BEADS
    ldr x0, [x19, #SU_DIR]
    add x1, x20, #RT_LOCAL_BEADS
    bl SYM(policy_canonical_path)
    cbz x0, 1f
    ldp x0, x1, [x19, #SU_DIR]
    add x2, x20, #RT_LOCAL_BEADS
    bl p_dup_z
1:  // Stat local_beads -> RT_LOCAL_DEV / RT_LOCAL_INO
    ldr x0, [x20, #RT_LOCAL_BEADS]
    add x1, sp, #256
    bl SYM(sys_stat)
    tbnz x0, #63, 15f
    add x9, sp, #256
    P_LOAD_DEV_INO x10, x11, x9
    stp x10, x11, [x20, #RT_LOCAL_DEV]
15: // local_root = parent(local_beads)
    ldp x0, x1, [x20, #RT_LOCAL_BEADS]
    add x2, x20, #RT_LOCAL_ROOT
    add x3, sp, #176
    bl p_split_parent_leaf
    cbnz x0, 2f
    ADDR x0, p_lit_slash
    mov x1, #1
    stp x0, x1, [x20, #RT_LOCAL_ROOT]

2:  // Load local <local_beads>/routes.jsonl
    add x21, sp, #96
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    ldp x0, x1, [x20, #RT_LOCAL_BEADS]
    ADDR x2, p_rt_routes_jsonl
    mov x3, #12
    add x4, sp, #176
    bl p_path_join
    ldr x0, [sp, #176]
    ldr x1, [sp, #224]
    mov x2, x21
    bl p_load_one_routes_file
    cbnz x0, .prli_ret
    ldp x9, x10, [x21, #PV_PTR]
    stp x9, x10, [x20, #RT_LOCAL_LIST]

    // Walk up from local_root looking for mayor/town.json
    ldp x9, x10, [x20, #RT_LOCAL_ROOT]
    stp x9, x10, [sp, #160]         // cur
    str xzr, [sp, #240]             // depth = 0
3:  ldr x9, [sp, #240]
    cmp x9, #MAX_WALK
    b.hs 5f
    ldp x0, x1, [sp, #160]
    ADDR x2, p_rt_town_json
    mov x3, #15
    add x4, sp, #176
    bl p_path_join
    ldr x0, [sp, #176]
    add x1, sp, #256
    bl SYM(sys_stat)
    tbnz x0, #63, 4f
    add x9, sp, #256
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 4f

    // Found town root!
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x20, #RT_TOWN_ROOT]
    // Check <town_root>/.beads
    mov x0, x9
    mov x1, x10
    ADDR x2, p_rt_dot_beads
    mov x3, #6
    add x4, sp, #176
    bl p_path_join
    ldr x0, [sp, #176]
    add x1, sp, #256
    bl SYM(sys_stat)
    tbnz x0, #63, 5f
    add x9, sp, #256
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 5f
    P_LOAD_DEV_INO x10, x11, x9
    ldp x12, x13, [x20, #RT_LOCAL_DEV]
    cmp x10, x12
    b.ne 35f
    cmp x11, x13
    b.eq 5f                         // same tracker as local -> done
35: // Canonicalize town .beads and load its routes.jsonl
    ldr x0, [sp, #176]
    add x1, sp, #192
    bl SYM(policy_canonical_path)
    cbz x0, 36f
    ldp x9, x10, [sp, #176]
    stp x9, x10, [sp, #192]
36: ldp x0, x1, [sp, #192]
    ADDR x2, p_rt_routes_jsonl
    mov x3, #12
    add x4, sp, #208
    bl p_path_join
    add x22, sp, #128
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    ldr x0, [sp, #208]
    ldr x1, [sp, #224]
    mov x2, x22
    bl p_load_one_routes_file
    cbnz x0, .prli_ret
    ldp x9, x10, [x22, #PV_PTR]
    stp x9, x10, [x20, #RT_TOWN_LIST]
    b 5f

4:  // Step up to parent
    ldp x0, x1, [sp, #160]
    cmp x1, #1
    b.ne 41f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.eq 5f
41: add x2, sp, #176
    add x3, sp, #192
    bl p_split_parent_leaf
    cbz x0, 5f
    ldp x0, x1, [sp, #176]
    ldp x2, x3, [sp, #160]
    bl p_memeq
    cbnz x0, 5f
    ldp x9, x10, [sp, #176]
    stp x9, x10, [sp, #160]
    ldr x9, [sp, #240]
    add x9, x9, #1
    str x9, [sp, #240]
    b 3b

5:  ldr x9, [sp, #232]
    cbz x9, 51f
    str x20, [x9]
51: mov x0, #0
.prli_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PRLI_FRAME
    ret

// int64_t routes_load(const SETUP *setup, ROUTES **out)
FN(routes_load)
    mov x2, x1
    mov x1, #1
    b p_routes_load_impl
END(routes_load)

// p_routes_match_entry(x0 = const ROUTES *rt, x1 = id_p, x2 = id_n, x3 = STR *base_out, x4 = STR *rel_out) -> 1 or 0
p_routes_match_entry:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // rt
    mov x20, x1                     // id_p
    mov x21, x2                     // id_n
    mov x22, x3                     // base_out
    mov x23, x4                     // rel_out
    // Find last '-' in id
    mov x9, x21
1:  cbz x9, 8f
    sub x9, x9, #1
    ldrb w10, [x20, x9]
    cmp w10, #'-'
    b.ne 1b
    add x24, x9, #1                 // pfx_n = last_dash + 1

    // 1. Search local routes
    ldp x25, x26, [x19, #RT_LOCAL_LIST]
    mov x27, #0
2:  cmp x27, x26
    b.hs 3f
    lsl x10, x27, #5                // * RE_SIZE (32)
    add x11, x25, x10
    ldp x0, x1, [x11, #RE_PFX]
    mov x2, x20
    mov x3, x24
    bl p_memeq
    cbz x0, 21f
    ldp x10, x11, [x19, #RT_LOCAL_ROOT]
    stp x10, x11, [x22]
    lsl x10, x27, #5
    add x11, x25, x10
    ldp x10, x11, [x11, #RE_PATH]
    stp x10, x11, [x23]
    b 7f
21: add x27, x27, #1
    b 2b

3:  // 2. Search town routes
    ldp x25, x26, [x19, #RT_TOWN_LIST]
    mov x27, #0
4:  cmp x27, x26
    b.hs 8f
    lsl x10, x27, #5
    add x11, x25, x10
    ldp x0, x1, [x11, #RE_PFX]
    mov x2, x20
    mov x3, x24
    bl p_memeq
    cbz x0, 41f
    ldp x10, x11, [x19, #RT_TOWN_ROOT]
    stp x10, x11, [x22]
    lsl x10, x27, #5
    add x11, x25, x10
    ldp x10, x11, [x11, #RE_PATH]
    stp x10, x11, [x23]
    b 7f
41: add x27, x27, #1
    b 4b

7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// p_routes_resolve_one_impl(x0 = const ROUTES *rt, x1 = const STR *id, x2 = emit, x3 = STR *target_out, x4 = u64 *is_local_out)
#define PRRO_FRAME (288 + STAT_STRUCT)
p_routes_resolve_one_impl:
    sub sp, sp, #PRRO_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = base STR
    // [sp, #112..127] = rel STR
    // [sp, #128..143] = target_root STR
    // [sp, #144..159] = cand STR
    // [sp, #160..175] = followed STR
    // [sp, #176..191] = canon STR
    // [sp, #192..207] = tmp_par STR
    // [sp, #208..223] = tmp_leaf STR
    // [sp, #224..255] = err_buf PVEC
    // [sp, #256..263] = emit
    // [sp, #264..271] = target_out
    // [sp, #272..279] = is_local_out
    // [sp, #288..]    = STAT_STRUCT
    cbz x0, .prro_nm
    mov x19, x0                     // rt
    str x2, [sp, #256]              // emit
    str x3, [sp, #264]              // target_out
    str x4, [sp, #272]              // is_local_out

    ldp x1, x2, [x1]                // id.p, id.n
    add x3, sp, #96                 // base_out
    add x4, sp, #112                // rel_out
    bl p_routes_match_entry
    cbnz x0, 1f
    // Unmatched -> local tracker!
    ldp x9, x10, [x19, #RT_LOCAL_BEADS]
    mov x11, #1
    b .prro_store_ok

1:  // Trim rel
    ldp x0, x1, [sp, #112]
    add x2, sp, #112
    bl p_trim_uni
    ldp x20, x21, [sp, #112]        // rel_p, rel_n
    cbz x21, 11f
    cmp x21, #1
    b.ne 12f
    ldrb w9, [x20]
    cmp w9, #'.'
    b.ne 12f
11: // "." or empty -> base
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #128]
    b 2f
12: ldrb w9, [x20]
    cmp w9, #'/'
    b.ne 13f
    mov x0, x20
    mov x1, x21
    add x2, sp, #128
    bl p_dup_z
    b 2f
13: ldp x0, x1, [sp, #96]
    mov x2, x20
    mov x3, x21
    add x4, sp, #128
    bl p_path_join

2:  // Check if leaf of target_root is .beads or _beads
    ldp x0, x1, [sp, #128]
    add x2, sp, #192
    add x3, sp, #208
    bl p_split_parent_leaf
    cbz x0, 22f
    ldp x0, x1, [sp, #208]
    bl p_is_beads_dir_leaf
    cbz x0, 22f
    // Leaf is .beads / _beads: cand = target_root
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #144]
    mov x0, x9
    add x1, sp, #288
    bl SYM(sys_stat)
    tbnz x0, #63, .prro_missing
    add x9, sp, #288
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 3f
    b .prro_missing

22: // Try <target_root>/.beads then <target_root>/_beads
    ldp x0, x1, [sp, #128]
    ADDR x2, p_rt_dot_beads
    mov x3, #6
    add x4, sp, #144                // cand = <target_root>/.beads
    bl p_path_join
    ldr x0, [sp, #144]
    add x1, sp, #288
    bl SYM(sys_stat)
    tbnz x0, #63, 23f
    add x9, sp, #288
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 3f
23: ldp x0, x1, [sp, #128]
    ADDR x2, p_rt_und_beads
    mov x3, #6
    add x4, sp, #160                // tmp = <target_root>/_beads
    bl p_path_join
    ldr x0, [sp, #160]
    add x1, sp, #288
    bl SYM(sys_stat)
    tbnz x0, #63, .prro_missing     // err_target stays [sp, #144] (<target_root>/.beads)!
    add x9, sp, #288
    P_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .prro_missing
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #144]

3:  // Follow .beads/redirect chains
    ldp x0, x1, [sp, #144]
    add x2, sp, #160
    bl SYM(setup_follow_redirects)
    cbz x0, .prro_redir_fail

    // Canonicalize followed dir
    ldr x0, [sp, #160]
    add x1, sp, #176
    bl SYM(policy_canonical_path)
    cbz x0, 35f
    ldp x9, x10, [sp, #160]
    stp x9, x10, [sp, #176]

35: // Check is_local by (dev, ino)
    ldr x0, [sp, #176]
    add x1, sp, #288
    bl SYM(sys_stat)
    tbnz x0, #63, 36f
    mov x11, #0
    add x9, sp, #288
    P_LOAD_DEV_INO x12, x13, x9
    ldp x14, x15, [x19, #RT_LOCAL_DEV]
    cmp x12, x14
    b.ne 37f
    cmp x13, x15
    cset x11, eq
    b 37f
36: ldp x0, x1, [sp, #176]
    ldp x2, x3, [x19, #RT_LOCAL_BEADS]
    bl p_memeq
    mov x11, x0
37: ldp x9, x10, [sp, #176]

.prro_store_ok:
    ldr x12, [sp, #264]
    cbz x12, 41f
    stp x9, x10, [x12]
41: ldr x12, [sp, #272]
    cbz x12, 42f
    str x11, [x12]
42: mov x0, #0
    b .prro_ret

.prro_missing:
    ldr x9, [sp, #256]
    cbz x9, .prro_qerr
    // Canonicalize err_target if it exists as a file/link, else use as-is
    ldr x0, [sp, #144]
    add x1, sp, #176
    bl SYM(policy_canonical_path)
    cbz x0, 51f
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #176]
51: add x20, sp, #224
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    mov x0, x20
    ADDR x1, p_rt_not_found
    bl p_buf_push_c
    mov x0, x20
    ldp x1, x2, [sp, #176]
    bl p_buf_push
    ldp x0, x1, [x20, #PV_PTR]
    bl SYM(error_config)
    b .prro_ret

.prro_redir_fail:
    ldr x9, [sp, #256]
    cbz x9, .prro_qerr
.prro_nm:
    mov x0, #NOT_MINE
    b .prro_ret
.prro_qerr:
    mov x0, #1
.prro_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PRRO_FRAME
    ret

// int64_t routes_resolve_one(const ROUTES *routes, const STR *id, STR *target_beads_dir, uint64_t *is_local_out)
FN(routes_resolve_one)
    mov x4, x3
    mov x3, x2
    mov x2, #1
    b p_routes_resolve_one_impl
END(routes_resolve_one)

// Internal group builder entry (64B): dir(0), is_local(16), idx_vec PVEC(24..55)
#define RGW_DIR     0
#define RGW_LOCAL   16
#define RGW_VEC     24
#define RGW_SIZE    64

// int64_t routes_group_ids(const ROUTES *routes, const STR *ids, uint64_t nids, ROUTE_GROUP **groups_out, uint64_t *ngroups_out)
FN(routes_group_ids)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = groups PVEC of RGW (64B)
    // [sp, #128..143] = tdir STR
    // [sp, #144..151] = is_local
    // [sp, #152..159] = groups_out
    // [sp, #160..167] = ngroups_out
    mov x19, x0                     // routes
    mov x20, x1                     // ids
    mov x21, x2                     // nids
    str x3, [sp, #152]
    str x4, [sp, #160]

    add x22, sp, #96
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    mov x23, #0                     // i
1:  cmp x23, x21
    b.hs 4f
    mov x0, x19
    add x1, x20, x23, lsl #4
    add x2, sp, #128                // tdir
    add x3, sp, #144                // is_local
    bl SYM(routes_resolve_one)
    cbnz x0, .rgi_ret

    // Search existing groups for tdir
    ldp x24, x25, [x22, #PV_PTR]
    mov x26, #0
2:  cmp x26, x25
    b.hs 3f
    lsl x9, x26, #6                 // * RGW_SIZE (64)
    add x27, x24, x9
    ldp x0, x1, [x27, #RGW_DIR]
    ldp x2, x3, [sp, #128]
    bl p_memeq
    cbnz x0, 35f
    add x26, x26, #1
    b 2b
3:  // New group
    mov x0, x22
    mov x1, #RGW_SIZE
    bl p_vec_push
    mov x27, x0
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x27, #RGW_DIR]
    ldr x9, [sp, #144]
    str x9, [x27, #RGW_LOCAL]
    stp xzr, xzr, [x27, #RGW_VEC]
    str xzr, [x27, #(RGW_VEC + 16)]
35: add x0, x27, #RGW_VEC
    mov x1, #8
    bl p_vec_push
    str x23, [x0]
    add x23, x23, #1
    b 1b

4:  // Materialize ROUTE_GROUP[ngroups]
    ldp x24, x25, [x22, #PV_PTR]
    mov x26, #0
    cbz x25, 5f
    mov x9, #RG_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // out array
    mov x23, #0
41: cmp x23, x25
    b.hs 5f
    lsl x9, x23, #6
    add x27, x24, x9                // RGW*
    mov x9, #RG_SIZE
    madd x28, x23, x9, x26          // ROUTE_GROUP*
    ldp x9, x10, [x27, #RGW_DIR]
    stp x9, x10, [x28, #RG_DIR]
    ldr x9, [x27, #RGW_LOCAL]
    str x9, [x28, #RG_IS_LOCAL]
    ldp x9, x10, [x27, #(RGW_VEC + PV_PTR)]
    stp x9, x10, [x28, #RG_INDICES]
    add x23, x23, #1
    b 41b

5:  ldr x9, [sp, #152]
    cbz x9, 51f
    str x26, [x9]
51: ldr x9, [sp, #160]
    cbz x9, 52f
    str x25, [x9]
52: mov x0, #0
.rgi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(routes_group_ids)

// p_policy_is_default_empty(x0 = const POLICY *pol) -> 1 if completely empty/default, 0 if any rule/unknown key present (leaf)
p_policy_is_default_empty:
    cbz x0, 8f
    ldr x9, [x0, #POL_ALLOW_BYPASS]
    cmp x9, #1
    b.ne 9f
    ldr x9, [x0, #POL_STRICT]
    ldr x10, [x0, #POL_REQ_CLOSE_RSN]
    orr x9, x9, x10
    ldr x10, [x0, #POL_REQ_ACCEPT]
    orr x9, x9, x10
    ldr x10, [x0, #POL_FORBID_SELF]
    orr x9, x9, x10
    ldr x10, [x0, #POL_FORBID_DEF]
    orr x9, x9, x10
    ldr x10, [x0, #POL_REQ_TYPED_REFS]
    orr x9, x9, x10
    ldr x10, [x0, #POL_IS_CAPTURING]
    orr x9, x9, x10
    ldr x10, [x0, #POL_HAS_WF_GATES]
    orr x9, x9, x10
    ldr x10, [x0, #POL_HAS_WF_OTHER]
    orr x9, x9, x10
    ldr x10, [x0, #POL_HAS_WF_CAP]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NSTATUSES]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NREADY_GRP]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NTRANS]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NCTRANS]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NEROUTES]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NFRULES]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NGRULES]
    orr x9, x9, x10
    ldr x10, [x0, #POL_NUNKNOWN]
    orr x9, x9, x10
    cbnz x9, 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// int64_t policy_sync(SETUP *setup): policy.yaml for `sync`, whose tracker is open: 0, or br's error with its status (> 0), or NOT_MINE. Before that
// error br has made the database if there was none (with the locks for that), and has else taken its locks, but not for --status and --dry-run.
FN(policy_sync)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x1, sp, #80
    bl SYM(policy_load_quiet)
    cmp x0, #1
    b.eq 1f
    cbnz x0, 9f
    ldr x0, [sp, #80]
    bl SYM(policy_warn_unknown)
    mov x0, #0
    b 9f
1:  ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]       // line_command sets them back to those of the line alone
    mov x0, #CMD_SYNC
    add x1, sp, #48                 // LINE
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    bl SYM(setup_no_db)
    mov x20, x0
    cbnz x20, 2f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 2f
    mov x0, x19
    bl SYM(write_makes_db)
    cbnz x0, 9f
    b 4f
2:  add x0, sp, #48
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbnz x0, 4f
    add x0, sp, #48
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbnz x0, 4f
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x2, x0
    str x0, [sp, #88]
    mov x0, x19
    mov x1, #HOLD_TWO
    mov x9, #(HOLD_TWO | HOLD_JSONL)
    cmp x20, #0
    csel x1, x9, x1, ne
    bl SYM(hold_take)
    cbnz x0, 9f
    ldr x0, [sp, #88]
    bl SYM(hold_drop)
4:  mov x0, x19
    add x1, sp, #80
    bl SYM(policy_load)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(policy_sync)

// int64_t routes_touched(const SETUP *setup): 0 if the issue that was touched last is one of this tracker, or if there is none, else NOT_MINE
FN(routes_touched)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] the id, [sp, #40] ROUTES *, [sp, #48] STR id, [sp, #64] STR folder, [sp, #80] whether it is this tracker's
    mov x19, x0
    add x1, sp, #32
    bl SYM(touched_id)
    tbnz x0, #63, 8f
    cbz x0, 7f
    ldr x0, [sp, #32]
    bl p_c_len
    ldr x9, [sp, #32]
    stp x9, x0, [sp, #48]
    mov x10, #0
1:  cmp x10, x0
    b.hs 7f                         // no '-' in it: no route is asked
    ldrb w11, [x9, x10]
    add x10, x10, #1
    cmp w11, #'-'
    b.ne 1b
    str xzr, [sp, #40]
    mov x0, x19
    mov x1, #0
    add x2, sp, #40
    bl p_routes_load_impl
    cbnz x0, 8f
    ldr x0, [sp, #40]
    cbz x0, 7f
    add x1, sp, #48
    mov x2, #0
    add x3, sp, #64
    add x4, sp, #80
    bl p_routes_resolve_one_impl
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cbz x9, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(routes_touched)

// int64_t policy_setup_compat(const SETUP *setup):
// Compatibility guard called by setup_open for legacy commands not yet calling policy_load / routes_load directly.
// Validates policy.yaml and (if routed) routes.jsonl/town.json; emits exact br errors via fault_keep when safe,
// returns 0 if safe for the command (emitting GH #515 unknown-key stderr warning if any), else NOT_MINE.
FN(policy_setup_compat)
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = LINE (32B)
    // [sp, #128..143] = tmp STR
    // [sp, #144..159] = tmp2 STR
    // [sp, #160..167] = POLICY*
    // [sp, #168..175] = ROUTES*
    // [sp, #176..183] = saved CTX_FLAGS
    // [sp, #184..191] = is_local
    // [sp, #192..207] = w_str STR
    // [sp, #208..223] = tdir STR
    // [sp, #224..231] = can_emit (1 if DB already exists, F_NO_DB, or write_makes_db already ran)
    // [sp, #232..239] = saved out_len
    mov x19, x0                     // setup
    mov x20, #0                     // pol = NULL

    bl SYM(line_cmd_id)
    mov x21, x0                     // cmd_id

    // Determine can_emit: only for commands in s_opens_storage (sync handles locks/policy per sub-mode)
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    str x0, [sp, #224]              // can_emit
    mov x28, #0                     // is_routes_fault = 0

    // br 0.7.6 `show --no-db` skips policy.yaml completely (no load, no error, no warning), while still checking routes.jsonl
    cmp x21, #CMD_SHOW
    b.ne 10f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, .psc_routes        // F_NO_DB -> skip policy.yaml, still validate routes.jsonl

10: cmp x21, #CMD_WHERE             // `br` never reads the policy for these two
    b.eq .psc_routes
    cmp x21, #CMD_INFO
    b.eq .psc_routes
    // 1. Quietly load & validate policy.yaml; on invalid (1) emit via policy_load + fault_keep when can_emit
    mov x0, x19
    add x1, sp, #160
    bl SYM(policy_load_quiet)
    cbz x0, 11f
    cmp x0, #1
    b.ne .psc_nm                    // NOT_MINE -> don't emit
    ldr x9, [sp, #224]
    cbz x9, 105f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #232]
    mov x0, x19
    add x1, sp, #160
    bl SYM(policy_load)
    b .psc_keep_fault
105: cmp x21, #CMD_SYNC
    b.ne .psc_nm
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #232]
    mov x0, x19
    bl SYM(policy_sync)
    cmp x0, #0
    b.le 91f
    ldr x1, [sp, #232]
    bl SYM(fault_keep)
    b .psc_nm
11: ldr x20, [sp, #160]             // pol

    // 2. Check if policy affects this unaware command
    mov x0, x20
    bl p_policy_is_default_empty
    cbnz x0, .psc_routes

    // Those that only read, or ask for the rules themselves where they need them, or don't need them
    ADDR x9, p_readers
21: ldrb w10, [x9], #1
    cmp w10, #0xff
    b.eq 22f
    cmp x10, x21
    b.ne 21b
    b .psc_routes
22:
    // Write commands & any other unaware command -> refuse when policy.yaml is non-empty
    b .psc_nm

.psc_routes:
    // 3. If command is routed, validate local & town routes.jsonl quietly; on invalid (1) emit via routes_load + fault_keep
    mov x0, x21
    bl SYM(setup_cmd_is_routed)
    cbz x0, .psc_ok
    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    str x9, [sp, #176]
    mov x0, x21
    add x1, sp, #96
    bl SYM(line_command)
    ldr x9, [sp, #176]
    str x9, [x23, #CTX_FLAGS]
    cbnz x0, .psc_nm
    ldr w9, [sp, #(96 + L_NWORDS)]
    cbnz w9, 26f
    cmp x21, #CMD_SHOW              // without an id these four mean the issue that was touched last
    b.eq 25f
    cmp x21, #CMD_UPDATE
    b.eq 25f
    cmp x21, #CMD_CLOSE
    b.eq 25f
    cmp x21, #CMD_REOPEN
    b.eq 25f
    cmp x21, #CMD_DELETE            // its ids may stand in a file
    b.eq 27f
    b .psc_ok                       // the others ask no routes then
25: mov x0, x19
    bl SYM(routes_touched)
    cbz x0, .psc_ok
    b .psc_nm
26: cmp x21, #CMD_GRAPH
    b.ne 27f
    add x0, sp, #96                 // `graph --all` asks no routes, whatever id stands beside it
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    cbnz x0, .psc_ok
27: mov x0, x19
    mov x1, #0                      // quiet
    add x2, sp, #168
    bl p_routes_load_impl
    cbz x0, 30f
    cmp x0, #1
    b.ne .psc_nm
    ldr x9, [sp, #224]
    cbz x9, .psc_nm
    // Only emit routes error when word 0 is a prefixed ID (contains '-', matching routing::extract_prefix)
    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    str x9, [sp, #176]
    mov x0, x21
    add x1, sp, #96
    bl SYM(line_command)
    ldr x9, [sp, #176]
    str x9, [x23, #CTX_FLAGS]
    cbnz x0, .psc_nm
    ldr w24, [sp, #(96 + L_NWORDS)]
    cbz w24, .psc_nm
    ldr x25, [sp, #(96 + L_WORDS)]
    ldr x27, [x25]                  // word 0 (issue ID)
    mov x9, #0
28: ldrb w10, [x27, x9]
    cbz w10, .psc_nm                // no '-' in word 0 -> extract_prefix would be None
    cmp w10, #'-'
    b.eq 29f
    add x9, x9, #1
    b 28b
29: mov x28, #1                     // is_routes_fault = 1
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #232]
    mov x0, x19
    add x1, sp, #168
    bl SYM(routes_load)
    b .psc_keep_fault

30: ldr x22, [sp, #168]             // rt
    ldr x9, [x22, #RT_NLOCAL]
    ldr x10, [x22, #RT_NTOWN]
    orr x9, x9, x10
    cbz x9, .psc_ok

    // Non-empty routes exist: check every positional word resolves cleanly to local tracker
    ADDR x23, SYM(g_ctx)
    ldr x9, [x23, #CTX_FLAGS]
    str x9, [sp, #176]
    mov x0, x21
    add x1, sp, #96
    bl SYM(line_command)
    ldr x9, [sp, #176]
    str x9, [x23, #CTX_FLAGS]
    cbnz x0, .psc_nm
    ldr w24, [sp, #(96 + L_NWORDS)]
    cbz w24, .psc_nm                // no positional ID -> could read last-touched which may be routed
    ldr x25, [sp, #(96 + L_WORDS)]
    mov x26, #0
31: cmp x26, x24
    b.hs .psc_ok
    ldr x27, [x25, x26, lsl #3]     // C str word
    mov x0, x27
    bl p_c_len
    stp x27, x0, [sp, #192]
    mov x0, x22                     // rt
    add x1, sp, #192                // &w_str
    mov x2, #0                      // quiet
    add x3, sp, #208                // &tdir
    add x4, sp, #184                // &is_local
    bl p_routes_resolve_one_impl
    cbnz x0, .psc_nm
    ldr x9, [sp, #184]
    cbz x9, .psc_nm                 // external route -> command must handle routing itself
    add x26, x26, #1
    b 31b

.psc_keep_fault:
    cmp x0, #0
    b.le 91f
    mov x25, x0
    // Write commands: !F_NO_DB && !SU_HAS_DB already has locks+DB via pending_settle;
    // F_NO_DB policy fault -> HOLD_THREE (7); existing DB (!F_NO_DB) or F_NO_DB routes fault -> HOLD_TWO (3).
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, 90f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tbnz x10, #1, 88f               // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 90f                     // !F_NO_DB && !SU_HAS_DB -> pending_settle already creates locks + DB
    mov x27, #3                     // HOLD_TWO
    b 89f
88: mov x27, #7                     // HOLD_THREE for F_NO_DB policy fault
    cbz x28, 89f
    mov x27, #3                     // HOLD_TWO for F_NO_DB routes fault
89: mov x0, #128                    // H_SIZE
    bl SYM(arena_alloc)
    mov x26, x0
    mov x0, x19
    mov x1, x27
    mov x2, x26
    bl SYM(hold_take)
    cbnz x0, 91f
    mov x0, x26
    bl SYM(hold_drop)
90: mov x0, x25
    ldr x1, [sp, #232]
    bl SYM(fault_keep)
    b .psc_nm
91: ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #232]
    str x10, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    b .psc_nm

.psc_ok:
    cbz x20, .psc_done
    ldr x9, [x20, #POL_NUNKNOWN]
    cbz x9, .psc_done
.psc_warn:
    mov x0, x20
    bl SYM(policy_warn_unknown)
.psc_done:
    mov x0, #0
    b .psc_ret
.psc_nm:
    mov x0, #NOT_MINE
.psc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret
END(policy_setup_compat)

RODATA
p_readers:
    .byte CMD_LIST, CMD_SEARCH, CMD_SHOW, CMD_BLOCKED, CMD_READY, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES
    .byte CMD_GRAPH, CMD_COUNT, CMD_STALE, CMD_STATS, CMD_STATUS, CMD_LINT, CMD_ORPHANS, CMD_CHANGELOG, CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY, CMD_CAPACITY_EXEMPTIONS
    .byte CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_REMOVE, CMD_DEP_IMPORT       // these change no status, and br asks the policy nothing for them
    .byte CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME, CMD_QUERY_LIST, CMD_QUERY_SAVE, CMD_QUERY_RUN, CMD_QUERY_DELETE, CMD_SYNC, 0xff
p_cap_hint: .asciz "Drain the named queue before admitting fresh work; inspect it with `br list --status <status>`."
p_ce_adm_dup1: .asciz "capacity admission rule name '"
p_ce_adm_empty: .asciz "capacity admission rule name cannot be empty"
p_ce_adm_ft: .asciz "' requires non-empty transitions.from and transitions.to lists"
p_ce_adm_insp: .asciz "' must inspect at least one status or group"
p_ce_adm_pfx: .asciz "capacity admission rule '"
p_ce_adm_rep_gr: .asciz "' repeats required group '"
p_ce_adm_rep_st: .asciz "' repeats required status '"
p_ce_adm_und_gr: .asciz "' references undeclared group '"
p_ce_adm_zero_gr: .asciz "' has zero threshold for group '"
p_ce_adm_zero_st: .asciz "' has zero threshold for status '"
p_ce_cap_pfx: .asciz "capacity "
p_ce_ci_end: .asciz "' case-insensitively"
p_ce_dup_ci_end: .asciz "' is duplicated case-insensitively"
p_ce_grp_dup1: .asciz "capacity group name '"
p_ce_grp_empty: .asciz "capacity group name cannot be empty"
p_ce_grp_need_st: .asciz "' must include at least one status"
p_ce_grp_pfx: .asciz "capacity group '"
p_ce_grp_rep: .asciz "' repeats status '"
p_ce_gt_zero: .asciz " thresholds must be greater than zero"
p_ce_must_cfg: .asciz " must configure soft and/or hard"
p_ce_need_wf_st: .asciz "capacity requires workflow.statuses to declare every status it references"
p_ce_prov_dup: .asciz "exemptions.providers entry '"
p_ce_prov_empty: .asciz "exemptions.providers entries cannot be empty"
p_ce_sc_bad1: .asciz "capacity scope '"
p_ce_sc_bad2: .asciz "' is not recognized; valid scopes are repository, actor, assignee, harness, session, and subtree"
p_ce_sc_empty: .asciz "' must declare at least one status or group limit"
p_ce_sc_pfx: .asciz "scope '"
p_ce_sc_sep: .asciz "': "
p_ce_soft_gt1: .asciz " soft limit ("
p_ce_soft_gt2: .asciz ") cannot exceed hard limit ("
p_ce_st_dup1: .asciz "capacity status '"
p_ce_st_empty: .asciz "capacity status name cannot be empty"
p_ce_ttl_zero: .asciz "exemptions.max_ttl_seconds must be greater than zero when set"
p_ce_undecl1: .asciz "capacity references undeclared workflow status '"
p_ce_wf_st_uniq: .asciz "workflow.statuses must be non-empty and unique (case-insensitive) when capacity is configured"
p_ce_wt_iss_empty: .asciz "counting.weights.issues keys cannot be empty"
p_ce_wt_req: .asciz "counting.weights requires counting.hierarchy: weighted (found '"
p_ce_wt_req2: .asciz "')"
p_ce_wt_type_dup: .asciz "counting.weights.types entry '"
p_ce_wt_type_empty: .asciz "counting.weights.types keys cannot be empty"
p_cfg_fail_parse: .asciz "failed to parse "
p_cl_ac1: .asciz "acceptance criteria policy: "
p_cl_ac2: .asciz " unchecked criteria remain: "
p_cl_ac_more1: .asciz " (+"
p_cl_ac_more2: .asciz " more)"
p_cl_def1: .asciz "deferred-dependents policy: cannot close "
p_cl_def2: .asciz ": it has "
p_cl_def3: .asciz " deferred dependent(s): "
p_cl_def4: .asciz ". Reopen each (`br update <dep> --status=open`) or close-as-superseded with a duplicate_of edge before closing "
p_cl_ref_def: .asciz "commit, pr, reviewer, investigation, agent-mail, dashboard"
p_cl_ref_mis1: .asciz "close_reason has typed refs ("
p_cl_ref_mis2: .asciz ") but none satisfy the required kinds: "
p_cl_ref_none: .asciz "close_reason has no typed references; policy requires at least one of: "
p_cl_rsn1: .asciz "close_reason fails policy: minimum length is "
p_cl_rsn2: .asciz " chars (got "
p_cl_self1: .asciz "actor policy: close.actor '"
p_cl_self2: .asciz "' matches the actor who set in_progress; cross-validation required"
p_code_cap_exc: .asciz "WORKFLOW_CAPACITY_EXCEEDED"
p_code_pol_viol: .asciz "POLICY_VIOLATION"
p_cpp_adm1: .asciz "workflow.capacity.admission."
p_cpp_adm_gr: .asciz ".require_below.groups."
p_cpp_adm_st: .asciz ".require_below.statuses."
p_cpp_gr: .asciz "workflow.capacity.groups."
p_cpp_sc: .asciz "workflow.capacity.scopes."
p_cpp_sc_gr: .asciz ".groups."
p_cpp_sc_st: .asciz ".statuses."
p_cpp_st: .asciz "workflow.capacity.statuses."
p_ct_dup1: .asciz " duplicates class transition '"
p_ct_dup2: .asciz "' '"
p_ct_dup3: .asciz "' -> '"
p_ct_dup4: .asciz "' (case-insensitive)"
p_ct_lit_err: .asciz " must be a non-empty literal name without outer whitespace, control characters, or wildcards"
p_ct_nograph: .asciz "class transitions require a non-empty workflow.transitions graph"
p_ct_res1: .asciz " source '"
p_ct_res2: .asciz "' is reserved for workflow.transitions"
p_ct_und1: .asciz " status '"
p_ct_und2: .asciz "' is not declared in workflow.statuses"
p_cv_adm1: .asciz " admission guard '"
p_cv_adm2: .asciz "' requires the observed queue to remain below "
p_cv_adm3: .asciz " (current: "
p_cv_hard1: .asciz " would exceed its hard limit (current: "
p_cv_hard2: .asciz ", hard: "
p_cv_tr1: .asciz "cannot transition "
p_cw_agg: .asciz ", aggregate-excluded: "
p_cw_cap1: .asciz " capacity '"
p_cw_cnt: .asciz ", counting: "
p_cw_ex: .asciz ", exempt: "
p_cw_for: .asciz " for '"
p_cw_from: .asciz " from "
p_cw_pol: .asciz "; policy: "
p_cw_prosp: .asciz ", prospective: "
p_cw_soft1: .asciz " has reached or exceeded its soft limit (current: "
p_cw_soft2: .asciz ", soft: "
p_cw_tail: .asciz "). Drain existing work before admitting more"
p_cw_to: .asciz " to "
p_cw_tr1: .asciz "transitioned "
p_env_pwd: .asciz "PWD="
p_er_dup: .asciz " duplicates the same label/target pair case-insensitively"
p_er_lit_err: .asciz " must be a non-empty literal without outer whitespace or control characters"
p_er_need_init: .asciz "entry routes require strict workflow transition enforcement and an explicit non-empty transitions.initial rule; without that gate there is no initial admission to narrow"
p_er_und1: .asciz " target '"
p_fld_wf_cap: .asciz "workflow.capacity"
p_fld_wf_ct: .asciz "workflow.class_transitions"
p_fld_wf_er: .asciz "workflow.entry_routes"
p_fld_wf_rdy: .asciz "workflow.status_groups.ready"
p_fld_wf_req: .asciz "workflow.required_fields"
p_gate_cl_ac: .asciz "acceptance_criteria_unchecked"
p_gate_cl_def: .asciz "forbid_close_with_deferred_dependents"
p_gate_cl_ref1: .asciz "typed_references_required"
p_gate_cl_ref2: .asciz "typed_references_required_kind_missing"
p_gate_cl_rsn: .asciz "close_reason_min_length"
p_gate_cl_self: .asciz "forbid_self_close_after_in_progress"
p_gate_min_rev: .asciz "gate_min_reviewers"
p_gate_tac_miss: .asciz "transition_acceptance_criteria_missing"
p_gate_tac_unc: .asciz "transition_acceptance_criteria_unchecked"
p_gate_tcmt_miss: .asciz "transition_comment_missing"
p_gate_tpre_inc: .asciz "transition_prerequisites_incomplete"
p_gf_dot_lbl: .asciz ".label"
p_gf_dot_prio: .asciz ".priority"
p_gf_exp_cgate: .asciz "\", expected struct ConditionalGate"
p_gf_exp_i32_s: .asciz "\", expected i32"
p_gf_exp_i32_v: .asciz "`, expected i32"
p_gf_exp_seq: .asciz "`, expected a sequence"
p_gf_inv_int1: .asciz "invalid type: integer `"
p_gf_inv_str1: .asciz "invalid type: string \""
p_gf_inv_vali1: .asciz "invalid value: integer `"
p_gf_lbl_seq: .asciz "invalid type: sequence, expected a string"
p_gf_pfx: .asciz "workflow.gates."
p_gf_ra_sep: .asciz ".require_all: "
p_gf_ri_sep: .asciz ".require_if["
p_gs_empty: .asciz "empty gate spec (expected a bare gate name or `min_reviewers: N`)"
p_gs_nonneg: .asciz "min_reviewers must be a non-negative integer"
p_gs_too_large: .asciz "min_reviewers is too large"
p_gs_unk1: .asciz "unknown gate spec key '"
p_gs_unk2: .asciz "' (expected a bare gate name or `min_reviewers: N`)"
p_gs_untagged: .asciz "data did not match any variant of untagged enum Raw"
p_gv_mr1: .asciz "' requires at least "
p_gv_mr2: .asciz " reviewer(s) to pass for "
p_gv_mr3: .asciz ", but only 0 distinct reviewer(s) have. Record a review with `br gate report "
p_gv_mr4: .asciz " --gate min_reviewers --provider reviewer:<who> --status pass --to "
p_gv_nam1: .asciz "' requires gate '"
p_gv_nam2: .asciz "' to pass for "
p_gv_nam3: .asciz ", but no provider has reported a pass. Record a result with `br gate report "
p_gv_nam4: .asciz " --gate "
p_gv_nam5: .asciz " --provider <name> --status pass --to "
p_gv_tail: .asciz "`."
p_in_err1: .asciz "initial status '"
p_in_err2: .asciz "' is not permitted by the project workflow policy (.beads/policy.yaml workflow.transitions, key 'initial'). Allowed initial statuses: "
p_io_utf8: .asciz "stream did not contain valid UTF-8"
p_lit_FALSE: .asciz "FALSE"
p_lit_False: .asciz "False"
p_lit_TRUE: .asciz "TRUE"
p_lit_True: .asciz "True"
p_lit_ac: .asciz "acceptance_criteria"
p_lit_ac_hdr: .asciz "acceptance criteria"
p_lit_acp: .asciz "acceptance_criteria_present"
p_lit_act_len: .asciz "actual_length"
p_lit_actor: .asciz "actor"
p_lit_actual: .asciz "actual"
p_lit_adm_gr: .asciz "admission_group"
p_lit_adm_pfx: .asciz "admission_"
p_lit_adm_st: .asciz "admission_status"
p_lit_admission: .asciz "admission"
p_lit_agg_excl: .asciz "aggregate_parents_excluded"
p_lit_all: .asciz "all"
p_lit_allow_bypass: .asciz "allow_bypass"
p_lit_any: .asciz "any"
p_lit_assignee: .asciz "assignee"
p_lit_attribution: .asciz "attribution"
p_lit_blocked: .asciz "blocked"
p_lit_cap_kind: .asciz "capacity_kind"
p_lit_cap_name: .asciz "capacity_name"
p_lit_capacity: .asciz "capacity"
p_lit_capture: .asciz "capture"
p_lit_cl_actor: .asciz "close_actor"
p_lit_class_trans: .asciz "class_transitions"
p_lit_close_policy: .asciz "close_policy"
p_lit_cnt_mode: .asciz "counting_mode"
p_lit_colon_sp: .asciz ": "
p_lit_comma_sp: .asciz ", "
p_lit_counting: .asciz "counting"
p_lit_current: .asciz "current"
p_lit_dash_sp: .asciz "- "
p_lit_def_cnt: .asciz "deferred_dependent_count"
p_lit_def_deps: .asciz "deferred_dependents"
p_lit_default: .asciz "default"
p_lit_deferred: .asciz "deferred"
p_lit_detail: .asciz "detail"
p_lit_docend: .asciz "..."
p_lit_docstart: .asciz "---"
p_lit_dot: .asciz "."
p_lit_dot_q: .asciz ".\""
p_lit_dotdot: .asciz ".."
p_lit_draft: .asciz "draft"
p_lit_empty: .asciz ""
p_lit_empty_arr: .asciz "[]"
p_lit_empty_map: .asciz "{}"
p_lit_enabled: .asciz "enabled"
p_lit_entry_routes: .asciz "entry_routes"
p_lit_exempt: .asciz "exempt"
p_lit_exemptions: .asciz "exemptions"
p_lit_fail_provs: .asciz "failing_providers"
p_lit_false: .asciz "false"
p_lit_fields: .asciz "fields"
p_lit_fnd_kinds: .asciz "found_kinds"
p_lit_forbid_def: .asciz "forbid_close_with_deferred_dependents"
p_lit_forbid_self: .asciz "forbid_self_close_after_in_progress"
p_lit_from: .asciz "from"
p_lit_from_st: .asciz "from_status"
p_lit_gate: .asciz "gate"
p_lit_gate_pfx: .asciz "gate_"
p_lit_gates: .asciz "gates"
p_lit_group: .asciz "group"
p_lit_groups: .asciz "groups"
p_lit_groups_dot: .asciz "groups."
p_lit_hard: .asciz "hard"
p_lit_hard_lim: .asciz "hard_limit"
p_lit_harness: .asciz "harness"
p_lit_hierarchy: .asciz "hierarchy"
p_lit_in_progress: .asciz "in_progress"
p_lit_initial: .asciz "initial"
p_lit_initial_ang: .asciz "<initial>"
p_lit_inprogress: .asciz "inprogress"
p_lit_ip_actor: .asciz "in_progress_actor"
p_lit_issue_id: .asciz "issue_id"
p_lit_issue_type: .asciz "issue_type"
p_lit_issues: .asciz "issues"
p_lit_label: .asciz "label"
p_lit_leaf_work: .asciz "leaf_work"
p_lit_max_ttl: .asciz "max_ttl_seconds"
p_lit_message: .asciz "message"
p_lit_min_length: .asciz "min_length"
p_lit_min_rev: .asciz "min_reviewers"
p_lit_missing: .asciz "missing"
p_lit_name: .asciz "name"
p_lit_nl_dash: .asciz "\n- "
p_lit_no_check: .asciz "no_checklist_items"
p_lit_null: .asciz "null"
p_lit_open: .asciz "open"
p_lit_par_ch: .asciz "parent-child"
p_lit_external: .asciz "external:"
p_lit_paren_none: .asciz "(none)"
p_lit_pol_path: .asciz "policy_path"
p_lit_policy_yaml: .asciz "policy.yaml"
p_lit_pre: .asciz "prerequisites_complete"
p_lit_priority: .asciz "priority"
p_lit_prosp: .asciz "prospective"
p_lit_providers: .asciz "providers"
p_lit_ready: .asciz "ready"
p_lit_reason: .asciz "reason"
p_lit_regex: .asciz "regex"
p_lit_repository: .asciz "repository"
p_lit_req_ac: .asciz "require_acceptance_criteria_satisfied"
p_lit_req_cr: .asciz "require_close_reason"
p_lit_req_expiry: .asciz "require_expiry"
p_lit_req_field: .asciz "required_field"
p_lit_req_fields: .asciz "required_fields"
p_lit_req_kinds: .asciz "required_kinds"
p_lit_req_trefs: .asciz "require_typed_references"
p_lit_require_all: .asciz "require_all"
p_lit_require_below: .asciz "require_below"
p_lit_require_if: .asciz "require_if"
p_lit_required: .asciz "required"
p_lit_reviewer: .asciz "reviewer"
p_lit_reviewers: .asciz "reviewers"
p_lit_roots: .asciz "roots"
p_lit_rule_sp: .asciz "rule "
p_lit_scope: .asciz "scope"
p_lit_scope_key: .asciz "scope_key"
p_lit_scopes: .asciz "scopes"
p_lit_semi_sp: .asciz "; "
p_lit_session: .asciz "session"
p_lit_slash: .asciz "/"
p_lit_soft: .asciz "soft"
p_lit_soft_lim: .asciz "soft_limit"
p_lit_status: .asciz "status"
p_lit_status_groups: .asciz "status_groups"
p_lit_statuses: .asciz "statuses"
p_lit_statuses_dot: .asciz "statuses."
p_lit_strict: .asciz "strict"
p_lit_subtree: .asciz "subtree"
p_lit_summary: .asciz "summary"
p_lit_task: .asciz "task"
p_lit_tcmt: .asciz "transition_comment"
p_lit_tier: .asciz "tier"
p_lit_to: .asciz "to"
p_lit_to_st: .asciz "to_status"
p_lit_total: .asciz "total"
p_lit_transitions: .asciz "transitions"
p_lit_true: .asciz "true"
p_lit_types: .asciz "types"
p_lit_unc_cnt: .asciz "unchecked_count"
p_lit_unc_items: .asciz "unchecked_items"
p_lit_unchecked: .asciz "unchecked"
p_lit_violations: .asciz "violations"
p_lit_weighted: .asciz "weighted"
p_lit_weights: .asciz "weights"
p_lit_wf_strict: .asciz "workflow.strict"
p_lit_workflow: .asciz "workflow"
p_lit_zero: .asciz "0"
p_plain_bad_marks: .asciz "\"'[]{}!&*|>%@`#,"
p_pv_cl_sum: .asciz " gates fired:\n"
p_pv_hint: .asciz "Fix the violation(s) above. For a transition gate, scope the requirement in .beads/policy.yaml: workflow.required_fields takes \"from -> to\" and bare target-status keys, and acceptance_criteria_present requires the field without requiring its checklist to be complete (acceptance_criteria requires both). `br close` additionally accepts --bypass-policy --bypass-reason \"<text>\" when the policy allows bypass; those flags are close-only."
p_pv_msg_pfx: .asciz "Policy violation for "
p_pv_wf_sum: .asciz " workflow requirement(s) failed:"
p_rdy_err1: .asciz "ready status group contains status(es) not permitted by the project workflow policy (.beads/policy.yaml workflow.strict): "
p_rdy_err2: .asciz ". Allowed statuses: "
p_re_empty_key: .asciz "required-field rule keys must not be empty"
p_re_malf1: .asciz "malformed required-field transition '"
p_re_malf_one: .asciz "' (expected 'from -> to' or a bare target status)"
p_re_malf_two: .asciz "' (expected exactly one 'from -> to' separator or a bare target status)"
p_re_need_fld: .asciz "' must name at least one field"
p_re_rule_pfx: .asciz "required-field rule '"
p_re_targ_out1: .asciz "required-field target '"
p_re_targ_out2: .asciz "' is outside the configured workflow: "
p_re_trans_out1: .asciz "required-field transition '"
p_re_trans_out2: .asciz "' references a status outside the configured workflow: "
p_rf_ac_miss: .asciz "' requires non-empty acceptance criteria for "
p_rf_ac_unc1: .asciz "' requires all acceptance criteria to be satisfied for "
p_rf_ac_unc2: .asciz " unchecked item(s) remain"
p_rf_cmt_miss: .asciz "' requires a new non-empty transition comment for "
p_rf_exp_seq: .asciz ", expected a sequence at line "
p_rf_exp_tag: .asciz ", expected a YAML tag starting with '!'"
p_rf_head1: .asciz "transition '"
p_rf_head2: .asciz " -> "
p_rf_pfx: .asciz "workflow.required_fields."
p_rf_pre1: .asciz "' requires a non-empty completed prerequisite checklist for "
p_rf_pre2: .asciz " item(s), "
p_rf_pre3: .asciz " unchecked"
p_rf_rb_col: .asciz "]: "
p_rf_unk_var1: .asciz "unknown variant `"
p_rf_unk_var2: .asciz "`, expected one of `acceptance_criteria`, `acceptance_criteria_present`, `prerequisites_complete`, `transition_comment`"
p_rk_agmail: .asciz "agent-mail"
p_rk_commit: .asciz "commit"
p_rk_dash: .asciz "dashboard"
p_rk_invest: .asciz "investigation"
p_rk_pr: .asciz "pr"
p_rk_reviewer: .asciz "reviewer"
p_rt_dot_beads: .asciz ".beads"
p_rt_inv_pfx: .asciz "Invalid route at "
p_rt_k_path: .asciz "path"
p_rt_k_prefix: .asciz "prefix"
p_rt_miss_path: .asciz ": missing field `path` at line 1 column "
p_rt_miss_pfx: .asciz ": missing field `prefix` at line 1 column "
p_rt_not_found: .asciz "Redirect target not found: "
p_rt_routes_jsonl: .asciz "routes.jsonl"
p_rt_town_json: .asciz "mayor/town.json"
p_rt_und_beads: .asciz "_beads"
p_same_cmt1: .asciz "issue "
p_same_cmt2: .asciz ": transition comments and workflow-policy bypasses cannot be attached to a same-status update"
p_sd_bool: .asciz "boolean `"
p_sd_int: .asciz "integer `"
p_sd_map: .asciz "map"
p_sd_seq: .asciz "sequence"
p_sd_str: .asciz "string "
p_sd_unit: .asciz "unit value"
p_st_err1: .asciz "status '"
p_st_err2: .asciz "' is not permitted by the project workflow policy (.beads/policy.yaml workflow.strict). Allowed statuses: "
p_top_exp_ab: .asciz ", expected a boolean at line "
p_top_exp_cp: .asciz ", expected struct ClosePolicy at line "
p_top_exp_wf: .asciz ", expected struct Workflow at line "
p_top_flow_map: .asciz "invalid type: map, expected field identifier at line "
p_top_flow_seq: .asciz "invalid type: sequence, expected field identifier at line "
p_top_inv: .asciz ": invalid type: "
p_top_wf_pfx: .asciz "workflow: "
p_tr_err1: .asciz "transition '"
p_tr_err2: .asciz "' -> '"
p_tr_err3: .asciz "' is not permitted by the project workflow policy (.beads/policy.yaml workflow.transitions). Valid next statuses from '"
p_tr_err4: .asciz "': "
p_w_pfx1: .asciz "warning: "
p_w_pfx2: .asciz " has "
p_w_pfx3: .asciz " unknown key(s) that br ignores, so the rules they were meant to configure are NOT enforced: "
p_w_suf: .asciz ". Check for typos (run `br doctor` for details).\n"
p_ye_at_line: .asciz " at line "
p_ye_col: .asciz " column "
p_ye_dupkey1: .asciz "duplicate entry with key \""
p_ye_exp_ident: .asciz ", expected field identifier at line "
p_ye_inv_type: .asciz "invalid type: "
p_ye_mapval1: .asciz "mapping values are not allowed in this context at line "
p_ye_tab_plain1: .asciz "found a tab character that violates indentation at line "
p_ye_tab_plain2: .asciz ", while scanning a plain scalar at line "
p_ye_tab_tok1: .asciz "found character that cannot start any token at line "
p_ye_tab_tok2: .asciz ", while scanning for the next token"

NOTE_STACK
